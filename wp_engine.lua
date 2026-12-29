--[[--
Turns a search or an address into a small HTML body for the pop-up.
Pure Lua: the network comes in as fetch(url, headers) -> body, info{url, content_type} | nil, err

@module wp_engine
--]]

local C = require("wp_util")
local Charset = require("wp_charset")
local D = require("wp_dom")
local Feed = require("wp_feed")
local Markdown = require("wp_markdown")

local E = {}

local esc = C.escapeHtml
local MAX_BODY = 250 * 1024 -- of cleaned HTML; MuPDF lays the whole page out at once
local MAX_IMAGE_LINKS = 40
local MAX_IMAGES = 20 -- shown in a page; more become links

local DOC_TYPES = {
    ["application/pdf"] = "pdf", ["application/epub+zip"] = "epub", ["application/x-mobipocket-ebook"] = "mobi",
    ["application/x-fictionbook+xml"] = "fb2", ["image/vnd.djvu"] = "djvu", ["application/vnd.comicbook+zip"] = "cbz",
}
local DOC_EXT = { pdf = true, epub = true, mobi = true, azw3 = true, fb2 = true, djvu = true, cbz = true }
local IMAGE_EXT = { jpg = true, jpeg = true, png = true, gif = true, webp = true }

local function extension(url)
    local path = url:gsub("^https?://[^/?#]*", ""):gsub("[?#].*$", "")
    local ext = path:match("%.(%w+)$")
    return ext and ext:lower()
end

--- "pdf", "epub"… when the address is plainly a document.
function E.docExtension(url)
    local ext = extension(url)
    return DOC_EXT[ext or ""] and ext or nil
end

--- What the user typed -> request {kind = "page", url} or {kind = "search", query}, or nil.
function E.parseInput(input)
    input = C.trim(input or "")
    if input == "" then return nil end
    if input:match("^[Hh][Tt][Tt][Pp][Ss]?://[^%s/]") then
        return { kind = "page", url = (input:gsub("^%a+", string.lower):gsub("%s", "%%20")) }
    end
    -- host.tld, optionally with port and path; the last label must be letters (so "3.14" is a search)
    local host = not input:find("%s") and input:match("^([%w%-%.]+)[/:?#]") or input:match("^([%w%-%.]+)$")
    if host and host:match("^%w[%w%-]*%.[%w%-%.]*%a%a$") and not host:find("..", 1, true) then
        return { kind = "page", url = "https://" .. input }
    end
    -- a bare IP address, e.g. a server at home; those rarely have https
    local d1, d2, d3, d4, rest = input:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)(%S*)$")
    if d1 and tonumber(d1) < 256 and tonumber(d2) < 256 and tonumber(d3) < 256 and tonumber(d4) < 256
        and (rest == "" or rest:match("^[:/?#]")) then
        return { kind = "page", url = "http://" .. input }
    end
    return { kind = "search", query = input }
end

-- ------------------------------------------------------------------- search

local function ddgResults(html)
    local out = {}
    local pos = 1
    while true do
        local s, e, attrs, title = html:find('<a([^>]-class="result__a"[^>]*)>(.-)</a>', pos)
        if not s then break end
        local nxt = html:find('class="result__a"', e, true) or #html
        local href = C.attr(attrs, "href") or ""
        local target = href:match("[?&]uddg=([^&]+)")
        target = target and C.urlDecode(target) or C.absolutize(href, "https://duckduckgo.com/")
        -- ads go through duckduckgo.com/y.js
        if target:match("^https?://") and not target:find("duckduckgo.com/y.js", 1, true) then
            local snippet = html:sub(e, nxt):match('class="result__snippet"[^>]*>(.-)</a>')
            table.insert(out, { title = C.plainText(title), url = target, snippet = C.plainText(snippet or "") })
        end
        pos = e + 1
    end
    return out
end

-- Every result is a <div class="result ...">. One of them is a trap for bots, which browsers
-- hide (class "h", link to startpage.com itself): it is no real result, so leave it out too.
local function startpageResults(html)
    local out = {}
    local box = html:find('<div class="result[ "]')
    while box do
        local nxt = html:find('<div class="result[ "]', box + 1)
        local part = html:sub(box, (nxt or #html + 1) - 1):gsub("<style.->.-</style>", "")
        local class = part:match('^<div class="([^"]*)"')
        local attrs, title = part:match('<a([^>]-class="result%-title[^>]*)>(.-)</a>')
        local url = attrs and C.decodeEntities(C.attr(attrs, "href") or "") or ""
        if not (" " .. class .. " "):find(" h ", 1, true) and url:match("^https?://")
            and not url:match("^https?://[^/]*startpage%.com[/:]") then
            table.insert(out, { title = C.plainText(title), url = url,
                snippet = C.plainText(part:match('<p class="description[^>]*>(.-)</p>') or "") })
        end
        box = nxt
    end
    return out
end

-- Startpage's page buttons are small forms with hidden fields. -> { url, body, page } of the one for that page, if any
local function startpageForm(html, page)
    for attrs, inner in html:gmatch("<form([^>]*)>(.-)</form>") do
        if inner:find('"pagination-button"', 1, true) then
            local fields, number = {}, nil
            for tag in inner:gmatch("<input([^>]*)>") do
                local name, value = C.attr(tag, "name"), C.decodeEntities(C.attr(tag, "value") or "")
                if name then table.insert(fields, C.urlEncode(C.decodeEntities(name)) .. "=" .. C.urlEncode(value)) end
                if name == "page" then number = tonumber(value) end
            end
            local url = C.absolutize(C.decodeEntities(C.attr(attrs, "action") or ""), "https://www.startpage.com/")
            if number == page and url:match("^https://[%w.]*startpage%.com/") then
                return { url = url, body = table.concat(fields, "&"), page = page }
            end
        end
    end
end

-- Ecosia marks what each part of its page is: "web" are the results, others are ads, videos...
local function ecosiaResults(html)
    local out = {}
    local mark = 'data-test-id="mainline-result-'
    local box = html:find(mark, 1, true)
    while box do
        local nxt = html:find(mark, box + 1, true)
        local part = html:sub(box, (nxt or #html + 1) - 1)
        if part:find('^data%-test%-id="mainline%-result%-web"') then
            local url = C.decodeEntities(part:match('data%-test%-id="result%-link"[^>]-href="([^"]*)"') or "")
            local title = C.plainText(part:match('data%-test%-id="result%-title"[^>]*>(.-)</h%d>') or "")
            if url:match("^https?://") and title ~= "" then
                table.insert(out, { title = title, url = url,
                    snippet = C.plainText(part:match('data%-test%-id="result%-description".-<p[^>]*>(.-)</p>') or "") })
            end
        end
        box = nxt
    end
    local more = html:match('data%-test%-id="next%-button"[^>]-href="(/search%?[^"]*)"')
    return out, more and { url = "https://www.ecosia.org" .. C.decodeEntities(more) }
end

-- Brave's own page. Its links go through search.brave.com/go/..., which leads on to the site
-- when told which page the link was on (see E.referer). The site's name is in <cite>.
local function braveResults(html)
    local out = {}
    local box = html:find('<div class="snippet[ "]')
    while box do
        local nxt = html:find('<div class="snippet[ "]', box + 1)
        local part = html:sub(box, (nxt or #html + 1) - 1)
        if part:match("^<div[^>]*"):find('data-type="web"', 1, true) then -- others are ads, videos...
            local url = C.absolutize(C.decodeEntities(part:match('<a href="([^"]*)"') or ""), "https://search.brave.com/")
            local title, rest = part:match('<div class="title[^>]*>(.-)</div>(.*)$')
            title = C.plainText(title or "")
            if url:match("^https?://") and title ~= "" then
                local cite = C.plainText(part:match("<cite[^>]*>(.-)</cite>") or "")
                table.insert(out, { title = title, url = url, host = C.splitUrl(cite:match("^%S+")),
                    snippet = C.plainText(rest:match('<div class="[^"]*line%-clamp[^>]*>(.-)</div>') or "") })
            end
        end
        box = nxt
    end
    return out
end

--- The page to name as the one a link was on; only Brave's result links need it.
function E.referer(url, from)
    return url:match("^https://search%.brave%.com/go/") and from or nil
end

local function braveApi(q, offset, env)
    local body, err = env.fetch("https://api.search.brave.com/res/v1/web/search?count=20&q=" .. C.urlEncode(q)
        .. "&offset=" .. math.floor(offset / 20),
        { ["X-Subscription-Token"] = env.brave_key, ["Accept"] = "application/json" })
    if not body then return nil, err .. " Your API key was used; is it right?" end
    local ok, data = pcall(env.decode, body)
    local list = ok and type(data) == "table" and type(data.web) == "table" and data.web.results
    local out = {}
    for _, r in ipairs(type(list) == "table" and list or {}) do
        table.insert(out, { title = C.plainText(r.title), url = r.url,
            snippet = type(r.description) == "string" and C.plainText(r.description) or "" })
    end
    return out
end

-- Each engine, in the order of their buttons:
-- run(query, offset, env, form) -> results, nil, url of the page, form for the next page | nil, err
-- forms: further pages need the form (or link) that came with the page before.
local ENGINES = {
    { id = "ddg", name = "DuckDuckGo",
      run = function(q, offset, env)
        local html, err = env.fetch("https://html.duckduckgo.com/html/?q=" .. C.urlEncode(q)
            .. (offset > 0 and ("&s=" .. offset .. "&dc=" .. (offset + 1)) or ""))
        if not html then return nil, err end
        if html:find("anomaly", 1, true) and not html:find("result__a", 1, true) then
            return nil, "refusing automatic searches for now."
        end
        return ddgResults(html)
    end },
    -- Google-like results. Asking for the second page by address gives a bot check; its own buttons work.
    { id = "startpage", name = "Startpage", forms = true,
      run = function(q, _offset, env, form)
        local html, err
        if form then
            html, err = env.fetch(form.url, { ["Content-Type"] = "application/x-www-form-urlencoded" }, nil, { post = form.body })
        else
            html, err = env.fetch("https://www.startpage.com/do/search?q=" .. C.urlEncode(q))
        end
        if not html then return nil, err end
        local out = startpageResults(html)
        if #out == 0 and (html:find("Anubis", 1, true) or html:find("/sp/captcha", 1, true)) then
            return nil, "refusing automatic searches for now."
        end
        return out, nil, nil, startpageForm(html, (form and form.page or 1) + 1)
    end },
    { id = "ecosia", name = "Ecosia", forms = true,
      run = function(q, _offset, env, form)
        local html, err = env.fetch(form and form.url or "https://www.ecosia.org/search?method=index&q=" .. C.urlEncode(q))
        if not html then return nil, err end
        local out, more = ecosiaResults(html)
        return out, nil, nil, more
    end },
    -- with the user's own key the API, without one the ordinary page, which refuses (HTTP 429)
    -- after many searches in a short time
    { id = "brave", name = "Brave", page = 20,
      run = function(q, offset, env)
        if env.brave_key and env.brave_key ~= "" then return braveApi(q, offset, env) end
        local url = "https://search.brave.com/search?q=" .. C.urlEncode(q)
            .. (offset > 0 and "&offset=" .. math.floor(offset / 20) or "")
        local html, err = env.fetch(url)
        if not html then return nil, err end
        return braveResults(html), nil, url
    end },
    -- official API, always answers; only knows Wikipedia
    { id = "wikipedia", name = "Wikipedia",
      run = function(q, offset, env)
        local host = "https://" .. (env.lang or "en") .. ".wikipedia.org"
        local body, err = env.fetch(host .. "/w/api.php?action=query&list=search&format=json&formatversion=2&srlimit=15&srsearch="
            .. C.urlEncode(q) .. "&sroffset=" .. offset)
        if not body then return nil, err end
        local ok, data = pcall(env.decode, body)
        local list = ok and type(data) == "table" and type(data.query) == "table" and data.query.search
        local out = {}
        for _, r in ipairs(type(list) == "table" and list or {}) do
            table.insert(out, { title = r.title, url = host .. "/wiki/" .. C.urlEncode((r.title:gsub(" ", "_"))),
                snippet = C.plainText(r.snippet or "") })
        end
        return out
    end },
}

E.ENGINES = ENGINES

function E.name(id)
    for _, e in ipairs(ENGINES) do if e.id == id then return e.name end end
    return ENGINES[1].name
end

--- Search results as a page. env = { fetch, decode, brave_key, lang }; engine = one of the ids above;
-- form = the next_form of the page before, if it had one.
function E.search(query, offset, env, engine, form)
    offset = offset or 0
    local eng = ENGINES[1]
    for _, e in ipairs(ENGINES) do if e.id == engine then eng = e end end
    local results, err, url, next_form = eng.run(query, offset, env, form)
    if not results then return nil, eng.name .. ": " .. (err or "no answer.") end
    if #results == 0 then return nil, offset > 0 and "No more results." or eng.name .. " found nothing." end
    local parts = {}
    for i, r in ipairs(results) do
        table.insert(parts, string.format(
            '<div class="r"><p class="rt"><a href="%s">%d. %s</a></p><p class="rh">%s</p><p class="rs">%s</p></div>',
            esc(r.url), offset + i, esc(r.title), esc(r.host or C.splitUrl(r.url) or r.url), esc(r.snippet)))
    end
    return { title = query, site = eng.name, html = table.concat(parts), engine = eng.id, url = url,
        next_form = next_form,
        next_offset = (not eng.forms or next_form) and offset + (eng.page or #results) or nil }
end

-- -------------------------------------------------------------------- pages

local function pageTitle(html, root)
    local t = C.plainText(C.metaContent(html, "og:title") or "")
    if t == "" then t = C.plainText(html:match("<[Tt][Ii][Tt][Ll][Ee][^>]*>(.-)</[Tt][Ii][Tt][Ll][Ee]>") or "") end
    if t == "" then
        local h1 = D.find(root, function(n) return n.tag == "h1" end)
        if h1 then t = C.plainText(html:sub(h1.s, h1.e)) end
    end
    return t
end

local MAX_RAW = 5 * MAX_BODY -- before the clean-up, which leaves far less of it

local function capped(body, max)
    max = max or MAX_BODY
    if #body <= max then return body end
    local cut = body:sub(1, max)
    local last
    for p in cut:gmatch("()</p>") do last = p end
    if last and last > max / 2 then
        cut = cut:sub(1, last + 3)
    else
        cut = cut:gsub("<[^>]*$", "") -- never end inside a tag
    end
    return cut, true
end

-- Escape < and > inside quoted attributes (Wikipedia has them), so that everything
-- after this can take the next ">" as the end of a tag.
local function escapeAttributes(html)
    local out = {}
    local done, pos = 1, 1
    while true do
        local lt = html:find("<[%a!]", pos)
        if not lt then break end
        if html:sub(lt, lt + 3) == "<!--" then
            local _, e = html:find("-->", lt + 4, true)
            pos = (e or #html) + 1
        else
            local name = html:match("^<(%a[%w]*)", lt)
            local i, tag_end = lt + 1, nil
            while true do
                local p = html:find("[>=]", i)
                if not p then break end
                if html:sub(p, p) == ">" then tag_end = p; break end
                local q = html:match("^=%s*()[\"']", p)
                local close = q and html:find(html:sub(q, q), q + 1, true)
                if close then
                    local value = html:sub(q + 1, close - 1)
                    if value:find("[<>]") then
                        table.insert(out, html:sub(done, q))
                        table.insert(out, (value:gsub("<", "&lt;"):gsub(">", "&gt;")))
                        done = close
                    end
                    i = close + 1
                else
                    i = p + 1
                end
            end
            if not tag_end then break end
            pos = tag_end + 1
            name = name and name:lower()
            if name == "script" or name == "style" then
                local e = html:find("</" .. name, pos, true) or html:find("</" .. name:upper(), pos, true)
                pos = e or #html + 1
            end
        end
    end
    table.insert(out, html:sub(done))
    return table.concat(out)
end

-- Tables used for layout (they hold other tables, or a lot of text in one cell) become plain
-- blocks: a table row can't be split over screens, so a big one leaves a blank page before it.
local MAX_CELL = 1500
local function flattenLayoutTables(html)
    local stack, tags = {}, {}
    for s, slash, name, e in html:gmatch("()<(/?)(t%a+)[^>]*>()") do
        local top = stack[#stack]
        if name == "table" and slash == "" then
            if top then top.layout = true end
            table.insert(stack, {})
            table.insert(tags, { s = s, e = e, name = name, table = stack[#stack] })
        elseif top and (name == "table" or name == "tr" or name == "td" or name == "th"
                or name == "tbody" or name == "thead" or name == "tfoot") then
            table.insert(tags, { s = s, e = e, name = name, close = slash == "/", table = top })
            if name == "td" or name == "th" then
                if slash == "" then top.cell = e elseif top.cell and s - top.cell > MAX_CELL
                    and #C.plainText(html:sub(top.cell, s - 1)) > MAX_CELL then top.layout = true end
            elseif name == "table" then
                table.remove(stack)
            end
        end
    end
    local out, pos = {}, 1
    for _, t in ipairs(tags) do
        if t.table.layout then
            table.insert(out, html:sub(pos, t.s - 1))
            if t.name == "tr" or t.name == "td" or t.name == "th" then table.insert(out, t.close and "</div>" or "<div>") end
            pos = t.e
        end
    end
    table.insert(out, html:sub(pos))
    return table.concat(out)
end

--- Reduce a page to readable HTML. mode: "article" (default) or "full".
-- Put the images in place of their marks <img src="wpimg:N" alt="...">, urls[N] = address.
-- Outside other links, tapping one opens the image itself.
local function placeImages(body, urls, load, progress)
    local total, done = select(2, body:gsub('src="wpimg:%d+"', "")), 0
    -- a link that only leads to the picture (or Wikipedia's page about it)
    body = body:gsub('<a href="([^"]*)"[^>]*>%s*(<img src="wpimg:%d+"[^>]*>)%s*</a>', function(href, img)
        local ext = extension(C.decodeEntities(href))
        if IMAGE_EXT[ext or ""] or ext == "svg" then return img end
    end)
    local out, pos, in_link = {}, 1, false
    while true do
        local s, e, slash, name, attrs = body:find("<(/?)(%a+)([^>]*)>", pos)
        if not s then break end
        local n = name == "img" and tonumber(attrs:match('src="wpimg:(%d+)"'))
        if n then
            table.insert(out, body:sub(pos, s - 1))
            local url, alt = urls[n], C.decodeEntities(C.attr(attrs, "alt") or "")
            done = done + 1
            if progress then progress(0.65 + 0.35 * (done - 1) / total, string.format("Image %d of %d", done, total)) end
            local image = load(url)
            if not image then
                table.insert(out, in_link and esc(alt) or C.imageLink(url, alt))
            elseif image.src ~= "" then
                local tag = string.format('<img src="%s" alt="%s" style="width:%dpx;height:%dpx"/>', image.src, esc(alt), image.w, image.h)
                if not in_link then tag = '<a href="' .. esc(url) .. '">' .. tag .. "</a>" end
                -- small ones (formulas, icons) stay in their line
                table.insert(out, image.h > 40 and '<div class="img">' .. tag .. "</div>" or tag)
            end
        else
            if name == "a" then in_link = slash == "" and attrs:find("href=", 1, true) ~= nil end
            table.insert(out, body:sub(pos, e))
        end
        pos = e + 1
    end
    table.insert(out, body:sub(pos))
    return table.concat(out)
end

-- Links to the next and previous page of a list or a forum thread, as the page announces them (rel="next").
-- Blogs also call their neighbouring articles that: only addresses with a page number count.
local PAGED = { "[?&;]page=%d", "[?&;]p=%d", "[?&;]pg=%d", "[?&;]start=%d", "[?&;]offset=%d", "[?&;]paged=%d", "/page[/%-_]?%d", "/p%d+/?$" }
local function pageLinks(html, base)
    local found = {}
    local function take(which, href)
        if not href or found[which] then return end
        href = C.absolutize(C.decodeEntities(href), base)
        -- (the first page often has no number)
        for _, p in ipairs(PAGED) do if href:find(p) or which == "prev" and base:find(p) then found[which] = href; return end end
    end
    for name, attrs in html:gmatch("<(%a+)(%s[^>]*)>") do
        if name == "a" or name == "A" or name:lower() == "link" then
            if attrs:find("[Rr][Ee][Ll]%s*=") then
                local a = C.normalizeAttrs(attrs)
                local rel = " " .. (C.attr(a, "rel") or ""):lower() .. " "
                if rel:find(" next ", 1, true) then take("next", C.attr(a, "href")) end
                if rel:find(" prev ", 1, true) or rel:find(" previous ", 1, true) then take("prev", C.attr(a, "href")) end
            elseif attrs:find('title="Last Page', 1, true) or attrs:find("pageNavSimple-el--last", 1, true) then
                take("last", C.attr(C.normalizeAttrs(attrs), "href"))
            end
        end
    end
    if not (found.next or found.prev) then return "" end
    local out = {}
    local function add(which, label)
        if found[which] then table.insert(out, '<a href="' .. esc(found[which]) .. '">' .. label .. "</a>") end
    end
    add("prev", "&#9665; Previous page")
    local place = html:match(">%s*(Page %d+ of [%d,]+)%s*<")
    local simple = not place and html:match('pageNavSimple%-el%-%-current["\'][^>]*>%s*(%d+ of %d+)')
    if place or simple then table.insert(out, place or "Page " .. simple) end
    add("next", "Next page &#9655;")
    add("last", "Last page")
    return '<hr/><p class="pages">' .. table.concat(out, " &nbsp; ") .. "</p>"
end

--- load_image(url) -> { src, w, h } or nil: show images; without it they become links.
-- progress(0..1, text) is optional.
function E.convert(html, url, mode, load_image, progress)
    if progress then progress(0.6, "Preparing the text") end
    html = escapeAttributes(html)
    local base_tag = html:match("<[Bb][Aa][Ss][Ee](%s[^>]*)>")
    local base = C.absolutize(base_tag and C.attr(C.normalizeAttrs(base_tag), "href") or url, url)
    local feeds = Feed.find(html, base)
    local lang = html:sub(1, 5000):match("<[Hh][Tt][Mm][Ll][^>]-%s[Ll][Aa][Nn][Gg]=[\"']?(%a[%w%-]*)")
    local root = D.parse(html)
    local title = pageTitle(html, root)
    local body
    local shown = "full"
    if mode ~= "full" then
        local nodes, score = D.mainContent(root)
        local candidate = D.htmlOf(html, nodes)
        local length = #C.plainText(candidate)
        local good = score >= 15 and length >= 400
        -- a front page: many headlines, of which the best "article" only holds a few
        local _host, path = C.splitUrl(url)
        local front = D.thread(root, good and nodes or nil) or C.metaContent(html, "og:type") ~= "article"
            and D.frontPage(root, good and nodes or nil, length, path == "/")
        if front then
            body, shown = D.htmlOf(html, { front }), "article"
        elseif good then
            body, shown = candidate, "article"
        else
            local main = D.onlyMain(root)
            if main then body, shown = D.htmlOf(html, { main }), "article" end
        end
    end
    body = body or D.bodyOf(html, root)
    -- everything looked like menus: better all of it than nothing
    if mode ~= "full" and D.visibleText(root) < 200 and (root.text or 0) > 1000 then
        D.walk(root, function(n) n.unlikely = nil end)
        body, shown = D.bodyOf(html, root), "full"
    end
    local pages = pageLinks(html, base)
    root, html = nil, nil -- memory
    local truncated
    if #body > MAX_RAW then -- the end would be cut off after all the work
        body, truncated = capped(body, MAX_RAW)
        body = body:gsub("<[^>]*$", "")
    end
    collectgarbage()
    local nimg = 0
    local image_urls = {}
    body = C.cleanBody(body, base, function(image_url)
        nimg = nimg + 1
        if load_image and nimg <= MAX_IMAGES and extension(image_url) ~= "svg" then
            image_urls[nimg] = image_url
            return "wpimg:" .. nimg
        end
        return nil, nimg <= MAX_IMAGE_LINKS and "link" or nil
    end)
    body = flattenLayoutTables(body)
    -- the pop-up has no anchors to jump to
    body = body:gsub('<a href="#[^"]*"[^>]*>(.-)</a>', "%1"):gsub('<a id="[^"]*">%s*</a>', "")
    -- the headline is already shown above
    body = body:gsub("^%s*<h2[^>]*>(.-)</h2>", function(h) if C.plainText(h) == title then return "" end end)
    if C.plainText(body) == "" and not next(image_urls) then
        return nil, "This page has no readable text. It probably needs JavaScript."
    end
    local cut
    body, cut = capped(body)
    truncated = truncated or cut
    if load_image then body = placeImages(body, image_urls, load_image, progress) end
    body = body .. pages
    return { title = title ~= "" and title or url, site = C.splitUrl(url) or url, url = url, html = body,
        mode = shown, truncated = truncated, feeds = feeds, lang = lang }
end

-- Without a login Reddit shows nothing but its login page, old.reddit.com and Jina AI included (29 Dec 2026).
-- Its pictures (i.redd.it) still load.
local function needsLogin(url)
    local host = C.splitUrl(url)
    return host and (host == "redd.it" or host == "reddit.com" or host:find("%.reddit%.com$") ~= nil)
end

local LOGIN_PATHS = { "/login", "/log%-in", "/signin", "/sign%-in" }
local function isLoginPage(url)
    local _, path = C.splitUrl(url)
    for _, p in ipairs(LOGIN_PATHS) do
        if path and (path:lower() .. "/"):find(p .. "[/.]") then return true end
    end
    return false
end

--- Load an address: a page (see convert), or { document = ext, url }, or { image = data, url }.
-- mode "text": from Jina AI's Reader (see loadText).
-- When fetch gives { too_big = true, ... } as its error, that table is the result: the user has to choose.
function E.load(url, mode, fetch, load_image, progress)
    if needsLogin(url) then return nil, "Reddit only shows its pages after a login, which Ember can't do." end
    if mode == "text" then return E.loadText(url, fetch) end
    local ext = E.docExtension(url)
    if ext then return { document = ext, url = url } end
    local body, info = fetch(url)
    if not body and type(info) == "table" and info.too_big then return info end
    if not body then return nil, info end
    info = info or {}
    local final = info.url or url
    local ctype = (info.content_type or ""):lower():match("^%s*([^;%s]+)") or ""
    if DOC_TYPES[ctype] then return { document = DOC_TYPES[ctype], url = final } end
    if ctype:match("^image/") or (ctype == "" and IMAGE_EXT[extension(final) or ""]) then
        return { image = body, url = final }
    end
    body = Charset.toUtf8(body, Charset.detect(info.content_type, body))
    if Feed.is(body) then return E.feedPage(Feed.parse(body, final), final) end
    if ctype == "text/plain" or ctype == "application/json" then
        local text, truncated = capped(esc(body))
        return { title = final:match("([^/]+)/*$") or final, site = C.splitUrl(final), url = final,
            html = "<pre>" .. text .. "</pre>", mode = "full", truncated = truncated }
    end
    if ctype ~= "" and not ctype:find("html", 1, true) and not ctype:find("xml", 1, true) then
        return nil, "This type of file can't be shown: " .. ctype
    end
    local page, err = E.convert(body, final, mode, load_image, progress)
    -- sent to a login page instead
    if isLoginPage(final) and not isLoginPage(url) and (not page or #C.plainText(page.html) < 1500) then
        return nil, "This site only shows the page after a login, which Ember can't do."
    end
    return page, err
end

local MAX_HEADLINES, MAX_EACH = 60, 25

--- A feed as a page of headlines.
function E.feedPage(feed, url)
    for i = #feed.items, MAX_HEADLINES + 1, -1 do feed.items[i] = nil end
    if #feed.items == 0 then return nil, "This feed has no headlines." end
    return { title = feed.title, site = C.splitUrl(url) or url, url = url, mode = "feed", feeds = { { title = feed.title, url = url } },
        html = Feed.toHtml(feed.items) }
end

--- The newest headlines of several feeds { title, url } together.
function E.loadFeeds(list, fetch, progress)
    local items, failed, seen = {}, {}, {}
    for i, source in ipairs(list) do
        if progress then progress(0.95 * (i - 1) / #list, string.format("Feed %d of %d: %s", i, #list, source.title)) end
        local body, info = fetch(source.url)
        body = body and Charset.toUtf8(body, Charset.detect(info and info.content_type, body))
        if body and Feed.is(body) then
            for n, item in ipairs(Feed.parse(body, info and info.url or source.url).items) do
                if n > MAX_EACH then break end
                if not seen[item.url] then
                    seen[item.url] = true
                    item.source, item.order = source.title, #items
                    table.insert(items, item)
                end
            end
        else
            table.insert(failed, source.title)
        end
    end
    if #items == 0 then return nil, "No headlines. Failed: " .. table.concat(failed, ", ") end
    table.sort(items, function(a, b)
        if (a.date or 0) ~= (b.date or 0) then return (a.date or 0) > (b.date or 0) end
        return a.order < b.order
    end)
    for i = #items, MAX_HEADLINES + 1, -1 do items[i] = nil end
    local note = #failed > 0 and '<p class="note">Not loaded: ' .. esc(table.concat(failed, ", ")) .. "</p>" or ""
    return { title = "All headlines", site = "News", mode = "feed", html = note .. Feed.toHtml(items) }
end

--- The feed at an address, or the one the page there announces -> { feed = { title, url } }
function E.findFeed(url, fetch)
    local tried
    while true do
        local body, info = fetch(url)
        if not body then return nil, info end
        url = info and info.url or url
        body = Charset.toUtf8(body, Charset.detect(info and info.content_type, body))
        if Feed.is(body) then return { feed = { title = Feed.parse(body, url).title, url = url } } end
        local found = not tried and Feed.find(body, url)[1]
        if not found then return nil, "No news feed found there." end
        tried, url = true, found.url
    end
end

--- The bare text of a page, made by Jina AI's Reader: an outside service, which gets to know the address.
function E.loadText(url, fetch)
    local answer, err = fetch("https://r.jina.ai/" .. url:gsub("#.*$", ""), { ["Accept"] = "text/plain", ["X-Retain-Images"] = "none" })
    if not answer then return nil, "Jina AI Reader: " .. tostring(err) end
    local head, text = answer:match("^(.-)\nMarkdown Content:\r?\n(.*)$")
    if not head then return nil, "Jina AI Reader: unexpected answer." end
    local title = C.trim(head:match("^Title:%s*([^\r\n]*)") or "")
    -- links within the page lead nowhere here; footnote marks are only in the way
    local own = "(" .. url:gsub("#.*$", "") .. "#"
    text = text:gsub("(%b[])(%b())", function(label, target)
        if target:sub(1, #own) == own then return #label <= 10 and label:find("%[", 2) and "" or label:sub(2, -2) end
    end)
    local cut = #text > MAX_BODY
    if cut then text = text:sub(1, MAX_BODY):gsub("\n[^\n]*$", "") end
    local body = flattenLayoutTables(C.cleanBody(Markdown.toHtml(text), url))
    body = body:gsub('<a href="#[^"]*"[^>]*>(.-)</a>', "%1")
    if C.plainText(body) == "" then return nil, "Jina AI Reader found no text on this page." end
    local truncated
    body, truncated = capped(body)
    return { title = title ~= "" and title or url, site = C.splitUrl(url) or url, url = url, mode = "text", truncated = truncated or cut,
        html = '<p class="note">Text only, made by Jina AI Reader.</p>' .. body }
end

return E
