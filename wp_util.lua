--[[--
Text, URL, encoding and HTML clean-up helpers (from newsreader.koplugin's nr_core,
minus the feed code). Pure Lua, testable with LuaJIT.

@module wp_util
--]]

local C = {}

-- ------------------------------------------------------------------ text

local function utf8char(cp)
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then
        return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + cp % 0x40)
    end
    if cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 0x1000), 0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
    end
    return string.char(0xF0 + math.floor(cp / 0x40000), 0x80 + math.floor(cp / 0x1000) % 0x40,
        0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
end
C.utf8char = utf8char

local NAMED = {
    amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = utf8char(0xA0),
    hellip = utf8char(0x2026), mdash = utf8char(0x2014), ndash = utf8char(0x2013),
    lsquo = utf8char(0x2018), rsquo = utf8char(0x2019), ldquo = utf8char(0x201C), rdquo = utf8char(0x201D),
    laquo = utf8char(0xAB), raquo = utf8char(0xBB), iexcl = utf8char(0xA1), iquest = utf8char(0xBF),
    aacute = "á", eacute = "é", iacute = "í", oacute = "ó", uacute = "ú", ntilde = "ñ", uuml = "ü",
    Aacute = "Á", Eacute = "É", Iacute = "Í", Oacute = "Ó", Uacute = "Ú", Ntilde = "Ñ", Uuml = "Ü",
    deg = "°", middot = "·", euro = "€", pound = "£", copy = "©", reg = "®", trade = "™",
}

--- Decode HTML entities to UTF-8 (for plain text such as titles).
function C.decodeEntities(s)
    if not s then return "" end
    return (s:gsub("&(#?[xX]?)(%w+);", function(kind, v)
        if kind == "#" then
            local n = tonumber(v)
            return n and utf8char(n) or nil
        elseif kind == "#x" or kind == "#X" then
            local n = tonumber(v, 16)
            return n and utf8char(n) or nil
        end
        return NAMED[v]
    end))
end

local function stripCdata(s)
    return (s:gsub("<!%[CDATA%[(.-)%]%]>", "%1"))
end

--- Undo one level of XML escaping (RSS fields that are not CDATA).
function C.xmlUnescape(s)
    if not s then return "" end
    if s:find("<![CDATA[", 1, true) then return stripCdata(s) end
    s = s:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", '"')
    s = s:gsub("&#0*39;", "'"):gsub("&apos;", "'")
    return (s:gsub("&amp;", "&"))
end

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end
C.trim = trim

--- Plain text from a (possibly escaped / CDATA) feed field or HTML snippet.
function C.plainText(s)
    if not s then return "" end
    s = C.xmlUnescape(s)
    s = s:gsub("<[^>]*>", "")
    s = C.decodeEntities(s)
    s = s:gsub(utf8char(0xA0), " "):gsub("%s+", " ")
    return trim(s)
end

function C.escapeHtml(s)
    return (tostring(s or ""):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"))
end

function C.metaContent(html, prop)
    return html:match('<meta[^>]-property="' .. prop .. '"[^>]-content="([^"]*)"')
        or html:match('<meta[^>]-content="([^"]*)"[^>]-property="' .. prop .. '"')
        or html:match('<meta[^>]-name="' .. prop .. '"[^>]-content="([^"]*)"')
end

--- Inner HTML of the element whose opening tag starts at `start` (balanced by tag name).
function C.innerElement(html, start)
    local name = html:match("^<([%w]+)", start)
    if not name then return nil end
    local open_end = html:find(">", start, true)
    if not open_end then return nil end
    local depth = 1
    local pos = open_end + 1
    local lname = name:lower()
    while true do
        local s, e, slash, tname = html:find("<(/?)(%w+)[^>]*>", pos)
        if not s then return html:sub(open_end + 1), #html end
        if tname:lower() == lname then
            if slash == "/" then
                depth = depth - 1
                if depth == 0 then return html:sub(open_end + 1, s - 1), e end
            elseif html:sub(e - 1, e - 1) ~= "/" then
                depth = depth + 1
            end
        end
        pos = e + 1
    end
end

-- ---------------------------------------------------------------- clean-up

local function attr(tagstr, name)
    tagstr = " " .. tagstr
    return tagstr:match("[%s]" .. name .. '%s*=%s*"([^"]*)"') or tagstr:match("[%s]" .. name .. "%s*=%s*'([^']*)'")
end
C.attr = attr

--- Rewrite the attributes of a tag as name="value" with lower-case names, which is what the
-- patterns here look for. Pages may also write HREF=page.html.
function C.normalizeAttrs(s)
    local out = {}
    local pos = 1
    while true do
        local name, after = s:match("^[%s/]*([^%s/=\"'][^%s/=]*)()", pos)
        if not name then
            -- skip a stray character, if there is anything left at all
            pos = s:match("^[%s/]*[^%s/]()", pos)
            if not pos then break end
        else
            pos = after
            local value_at = s:match("^%s*=%s*()", pos)
            if value_at then
                local quote = s:match("^[\"']", value_at)
                local close = quote and s:find(quote, value_at + 1, true)
                local value
                if close then
                    value, pos = s:sub(value_at + 1, close - 1), close + 1
                else
                    value, pos = s:match("^(%S*)()", value_at)
                end
                if not value:find('"', 1, true) then
                    table.insert(out, " " .. name:lower() .. '="' .. value .. '"')
                else
                    table.insert(out, " " .. name:lower() .. "='" .. value:gsub("'", "&#39;") .. "'")
                end
            else
                table.insert(out, " " .. name:lower())
            end
        end
    end
    return table.concat(out)
end

function C.absolutize(url, base)
    if not url or url == "" then return url end
    url = C.trim(url:gsub("&amp;", "&"))
    if url:match("^%a[%w+.-]*:") then return url end
    base = (base or ""):gsub("#.*$", "")
    if url:sub(1, 2) == "//" then return (base:match("^(https?:)") or "https:") .. url end
    if url:sub(1, 1) == "#" then return url end
    local origin, rest = base:match("^(https?://[^/?#]+)(.*)$")
    if not origin then return url end
    local path = rest:gsub("%?.*$", "")
    if url:sub(1, 1) == "?" then return origin .. (path == "" and "/" or path) .. url end
    if url:sub(1, 1) ~= "/" then url = (path:match("^(.*/)") or "/") .. url end
    local upath, tail = url:match("^([^?#]*)(.*)$")
    if upath:find("/%.") then
        local out = {}
        for seg in upath:gmatch("/([^/]*)") do
            if seg == ".." then table.remove(out) elseif seg ~= "." then table.insert(out, seg) end
        end
        if upath:match("/%.%.?$") then table.insert(out, "") end
        upath = "/" .. table.concat(out, "/")
    end
    return origin .. upath .. tail
end

-- tags kept as-is (attributes stripped); anything else is unwrapped
local KEEP = {
    p = true, br = true, hr = true, h1 = true, h2 = true, h3 = true, h4 = true, h5 = true, h6 = true,
    ul = true, ol = true, li = true, dl = true, dt = true, dd = true,
    blockquote = true, q = true, cite = true, pre = true, code = true,
    strong = true, b = true, em = true, i = true, u = true, s = true, sub = true, sup = true, small = true, mark = true,
    figure = true, figcaption = true, table = true, thead = true, tbody = true, tfoot = true, tr = true, td = true, th = true,
    caption = true, div = true, section = true, abbr = true,
}

-- tags whose attributes are read below
local NORMALIZE = { a = true, img = true, source = true, iframe = true, td = true, th = true }

-- what browsers show when scripts are off is often a "please enable JavaScript" notice
local JS_NOTICE = { "javascript", "java script", "enable js", "js is disabled", "js disabled" }
-- tracking pixels and analytics left in <noscript>
local TRACKERS = { "googletagmanager", "google%-analytics", "facebook%.com/tr", "doubleclick", "scorecardresearch",
    "quantserve", "/pixel", "pixel%.", "analytics", "matomo", "piwik", "bat%.bing", "sb%.scorecard", "chartbeat" }
-- src values that are placeholders for lazy-loaded images
local PLACEHOLDER = { "^data:", "blank%.gif", "spacer%.gif", "transparent%.gif", "placeholder", "lazy%-?load", "/1x1",
    "grey%.gif", "pixel%.gif", "loading%.gif" }

-- small pictures that only decorate forums; of smileys the short text stays
local DECORATION = { "/statusicon/", "/reputation/", "/rating/", "/buttons/", "/mr/misc/", "/images/misc/", "/images/icons/", "/i/icons/", "/mr/attach/", "/avatars/", "/customavatars/" }
local SMILEY = { "/smil[ei]", "/emoticon", "/emoji" }

local function isPlaceholder(src)
    if not src or C.trim(src) == "" then return true end
    local l = src:lower()
    for _, p in ipairs(PLACEHOLDER) do if l:find(p) then return true end end
    return false
end

--- Pick a URL from a srcset: the largest width up to ~1000 px (e-ink screens are small),
-- else the smallest; "x" descriptors: 1x/the lowest density.
function C.pickSrcset(srcset)
    if not srcset then return nil end
    local cands = {}
    local s = srcset
    local pos = 1
    while pos <= #s do
        local us, ue = s:find("[^%s,][^%s]*", pos)
        if not us then break end
        local url = s:sub(us, ue)
        local desc = ""
        local nxt = ue + 1
        if url:sub(-1) == "," then
            url = url:sub(1, -2)
        else
            local ds, de, d = s:find("^%s+([^,]*)", nxt)
            if ds then desc = C.trim(d); nxt = de + 1 end
            local comma = s:find(",", nxt, true)
            nxt = comma and comma + 1 or #s + 1
        end
        pos = nxt
        if not url:match("^data:") then
            local w = tonumber(desc:match("^(%d+)w$"))
            local x = tonumber(desc:match("^([%d%.]+)x$"))
            table.insert(cands, { url = url, w = w, x = x or (not w and 1) or nil })
        end
    end
    if #cands == 0 then return nil end
    local small, big, low
    for _, c in ipairs(cands) do
        if c.w then
            if c.w <= 1000 then
                if not small or c.w > small.w then small = c end
            elseif not big or c.w < big.w then
                big = c
            end
        elseif c.x and (not low or c.x < low.x) then
            low = c
        end
    end
    local best = small or big or low
    return (best or cands[1]).url
end

local function imageSrc(a)
    local src
    for _, k in ipairs({ "data%-src", "data%-lazy%-src", "data%-original", "data%-lazy", "data%-url",
        "data%-hi%-res%-src", "data%-full%-src", "src" }) do
        local v = attr(a, k)
        if v and not isPlaceholder(v) then src = v; break end
    end
    local set = C.pickSrcset(attr(a, "data%-srcset") or attr(a, "data%-lazy%-srcset") or attr(a, "srcset"))
    -- browsers prefer srcset; it also avoids tiny thumbnails in src
    return set or src
end

--- A link that stands for an image.
function C.imageLink(url, alt)
    return string.format('<p class="embed">&#9635; <a href="%s">%s</a></p>', C.escapeHtml(url),
        C.escapeHtml(alt ~= "" and ("Image: " .. (#alt > 80 and (alt:sub(1, 80) .. "…") or alt)) or "Image"))
end

-- Put links in place of the images marked \1N\1. In another link they can't be links of their own:
-- a picture alone in a link leads where that link does, one next to text goes in front of the link.
local function placeImageLinks(b, links)
    if #links == 0 then return b end
    b = b:gsub('<a id="[^"]*">%s*</a>', "") -- anchors would end the link around them; nothing jumps to them
    b = b:gsub('(<a href="([^"]*)"[^>]*>)(.-)</a>', function(open, href, inner)
        if not inner:find("\1", 1, true) then return nil end
        local rest = inner:gsub("\1%d+\1", "")
        if C.plainText(rest) == "" then
            local first = links[tonumber(inner:match("\1(%d+)\1"))]
            -- Wikipedia's page about a picture: rather the picture
            local file_page = href:find("/wiki/[^/]*:.*%.%a+$") and href:find("wiki", 1, true)
            return C.imageLink(file_page and first.url or C.decodeEntities(href), first.alt)
        end
        local marks = {}
        for mark in inner:gmatch("\1%d+\1") do table.insert(marks, mark) end
        return table.concat(marks) .. open .. rest .. "</a>"
    end)
    return (b:gsub("\1(%d+)\1", function(n)
        local link = links[tonumber(n)]
        return link and C.imageLink(link.url, link.alt) or ""
    end))
end

--- Clean article HTML for e-ink: drop scripts/embeds/ads, absolutize links,
-- hand images to image_cb(abs_url) -> local src, or nil to drop it, or nil, "link"
-- to show a link to the image instead (too many / too large images).
function C.cleanBody(body, base, image_cb)
    local b = body or ""
    b = b:gsub("<!%-%-.-%-%->", "")
    -- <A HREF=x> -> <a href="x">
    b = b:gsub("<(/?)(%a%w*)([^>]*)>", function(slash, name, rest)
        local l = name:lower()
        if slash == "/" then return "</" .. l .. ">" end
        if NORMALIZE[l] then return "<" .. l .. C.normalizeAttrs(rest) .. ">" end
        if l ~= name then return "<" .. l .. rest .. ">" end
    end)
    -- <noscript> is what the page shows without JavaScript, which is us: keep it,
    -- minus "enable JavaScript" notices and tracking pixels
    b = b:gsub("<noscript[^>]*>(.-)</noscript>", function(inner)
        local low = inner:lower()
        for _, t in ipairs(TRACKERS) do
            if low:find(t) and #C.plainText(inner) < 200 then return "" end
        end
        for _, t in ipairs(JS_NOTICE) do
            if low:find(t, 1, true) and #C.plainText(inner) < 400 then return "" end
        end
        return inner
    end)
    for _, t in ipairs({ "script", "style", "noscript", "svg", "button", "select", "textarea", "template", "video", "audio", "object" }) do
        b = b:gsub("<" .. t .. "[%s>].-</" .. t .. ">", ""):gsub("<" .. t .. "[^>]-/>", "")
    end
    -- forms can't be filled in; but some hold the page's real content, like the list of threads in a forum
    b = b:gsub("<form[%s>].-</form>", function(form)
        local _, links = form:gsub("<a%s", "")
        if (links < 5 and not form:find("<p[%s>]")) or #C.plainText(form) < 400 then return "" end
    end)
    -- <picture>: the <img> often only has a placeholder; use a <source> the reader can decode
    b = b:gsub("<picture[^>]*>(.-)</picture>", function(inner)
        local img = inner:match("<img(%s.-)/?>")
        if img and imageSrc(img) then return "<img" .. img .. ">" end
        local pick, fallback
        for stag in inner:gmatch("<source(%s[^>]*)>") do
            local ty = (attr(stag, "type") or ""):lower()
            local url = C.pickSrcset(attr(stag, "srcset") or attr(stag, "data%-srcset"))
            if url and not ty:find("avif", 1, true) then
                if ty == "" or ty:find("jpe?g") or ty:find("png") or ty:find("gif") then pick = pick or url
                else fallback = fallback or url end
            end
        end
        local url = pick or fallback
        if not url then return img and ("<img" .. img .. ">") or "" end
        return '<img src="' .. url .. '" alt="' .. (img and attr(img, "alt") or "") .. '"/>'
    end)
    b = b:gsub("<source[^>]*>", ""):gsub("</source>", "")
    -- iframes -> link
    b = b:gsub("<iframe(.-)>.-</iframe>", function(a)
        local src = attr(a, "src") or attr(a, "data%-src")
        if not src or src:find("count.gif", 1, true) then return "" end
        local title = attr(a, "title")
        if not title or title == "" then
            title = src:find("youtube", 1, true) and "YouTube video" or "Embedded content"
        end
        return string.format('<p class="embed">&#9654; <a href="%s">%s</a></p>',
            C.escapeHtml(C.absolutize(C.decodeEntities(src), base)), C.escapeHtml(C.decodeEntities(title)))
    end)
    b = b:gsub("<iframe[^>]*/>", "")
    -- images
    local seen, links = {}, {}
    b = b:gsub("<img(%s.-)/?>", function(a)
        local src = imageSrc(a)
        if not src then return "" end
        local w = tonumber(attr(a, "width") or "")
        local h = tonumber(attr(a, "height") or "")
        local alt = C.decodeEntities(attr(a, "alt") or "")
        local cls = attr(a, "class") or ""
        if cls:find("reaction", 1, true) then return "" end -- "Like", "Love" under forum posts
        -- tracking pixels, emoji and tiny icons: keep a short alt text at most
        if (w and w <= 32) or (h and h <= 2) or cls:find("emoji", 1, true) then
            return (#alt > 0 and #alt <= 12) and C.escapeHtml(alt) or ""
        end
        local low = src:lower()
        for _, p in ipairs(DECORATION) do if low:find(p, 1, true) then return "" end end
        for _, p in ipairs(SMILEY) do
            if low:find(p) then return #alt > 0 and #alt <= 12 and C.escapeHtml(alt) or "" end
        end
        local abs = C.absolutize(C.decodeEntities(src), base)
        -- the same picture twice (lazy <img> + its <noscript> copy)
        if seen[abs] then return "" end
        seen[abs] = true
        if not image_cb then return "" end
        local local_src, how = image_cb(abs)
        if not local_src then
            if how ~= "link" then return "" end
            table.insert(links, { url = abs, alt = alt })
            return "\1" .. #links .. "\1"
        end
        return string.format('<img src="%s" alt="%s"/>', local_src, C.escapeHtml(alt))
    end)
    -- links
    b = b:gsub("<a(%s[^>]*)>", function(a)
        local href = attr(a, "href")
        local id = attr(a, "id") or attr(a, "name")
        local idattr = (id and id:match("^[%w%-_%.:]+$")) and (' id="' .. id .. '"') or ""
        href = href and C.decodeEntities(href) -- some write https:&#x2F;&#x2F;
        if not href or href:match("^%s*[Jj]ava[Ss]cript:") then return "<a" .. idattr .. ">" end
        return string.format('<a href="%s"%s>', C.escapeHtml(C.absolutize(href, base)), idattr)
    end)
    -- tweets and other social embeds keep their text, styled as quotes
    b = b:gsub('<blockquote[^>]-class="[^"]-twitter%-tweet[^"]-"[^>]*>', '<blockquote class="tweet">')
    b = b:gsub('<blockquote[^>]-class="[^"]-instagram%-media[^"]-"[^>]*>', '<blockquote class="tweet">')
    -- titles in XenForo's lists of threads, which would run together
    b = b:gsub('<div[^>]-class="structItem%-title[^"]*"[^>]*>(.-)</div>', "<h4>%1</h4>")
    -- small lists meant to stand in one line (author, date)
    b = b:gsub("<ul(%s[^>]*)>(.-)</ul>", function(attrs, inner)
        local cls = (attr(attrs, "class") or ""):lower()
        if not (cls:find("listinline", 1, true) or cls:find("list-inline", 1, true) or cls:find("inline-list", 1, true)
                or cls:find("structitem-parts", 1, true)) or inner:find("<ul", 1, true) then return nil end
        local items = {}
        for item in inner:gmatch("<li[^>]*>(.-)</li>") do
            if C.plainText(item) ~= "" then table.insert(items, C.trim(item)) end
        end
        return #items > 0 and "<div>" .. table.concat(items, " \194\183 ") .. "</div>" or ""
    end)
    -- strip attributes from everything else; unwrap unknown tags
    b = b:gsub("<(/?)(%w+)([^>]*)>", function(slash, name, rest)
        local l = name:lower()
        -- KOReader breaks the page before <h1> and <section> in HTML files: avoid both
        if l == "h1" then l = "h2" elseif l == "section" then l = "div" end
        if l == "a" or l == "img" then return nil end
        if l == "blockquote" and rest:find('class="tweet"', 1, true) then return nil end
        if l == "p" and (rest:find('class="embed"', 1, true) or rest:find('class="live"', 1, true)) then return nil end
        local id = attr(rest, "id")
        if not KEEP[l] then
            -- keep anchor targets of unwrapped elements (e.g. <span id="History">)
            if id and slash == "" and id:match("^[%w%-_%.:]+$") then return '<a id="' .. id .. '"></a>' end
            return ""
        end
        if slash == "/" then return "</" .. l .. ">" end
        if l == "br" or l == "hr" then return "<" .. l .. "/>" end
        local extra = ""
        if id and id:match("^[%w%-_%.:]+$") then extra = ' id="' .. id .. '"' end
        local cls = attr(rest, "class")
        if cls and cls:match("^nr%-") then extra = extra .. ' class="' .. cls:gsub('"', "") .. '"' end
        if l == "td" or l == "th" then
            local cs = attr(rest, "colspan")
            if cs then extra = extra .. string.format(' colspan="%s"', cs) end
        end
        return "<" .. l .. extra .. ">"
    end)
    b = placeImageLinks(b, links)
    -- figures like "Replies" / "80", each in a list of its own: together in one line
    b = b:gsub("<dl>%s*<dt>([^<]*)</dt>%s*<dd>([^<]*)</dd>%s*</dl>", function(name, value)
        name, value = C.trim(name), C.trim(value)
        if #name + #value > 40 or name == "" or value == "" then return nil end
        return "\2" .. name:gsub(":$", "") .. ": " .. value .. "\2"
    end)
    b = b:gsub("\2%s*\2", " \194\183 "):gsub("\2([^\2]*)\2", "<div>%1</div>")
    -- empty leftovers
    for round = 1, 4 do
        local _, before = b:gsub("<li>%s*<", "")
        b = b:gsub("<a>%s*</a>", ""):gsub('<a href="[^"]*">%s*</a>', "")
        b = b:gsub("<p>%s*</p>", ""):gsub("<p>%s*&nbsp;%s*</p>", ""):gsub("<div>%s*</div>", "")
        b = b:gsub("<figure>%s*</figure>", ""):gsub("<span>%s*</span>", "")
        b = b:gsub("<i>%s*</i>", ""):gsub("<li>%s*</li>", ""):gsub("<([uo]l)>%s*</%1>", "")
        -- twice is enough, but for lists in empty lists
        if round >= 2 and select(2, b:gsub("<li>%s*<", "")) == before then break end
    end
    return b
end

--- Host and path of a URL.
function C.splitUrl(url)
    if type(url) ~= "string" then return nil end
    local host, path = url:match("^https?://([^/?#]+)([^?#]*)")
    if not host then return nil end
    host = host:lower():gsub("^www%.", ""):gsub(":%d+$", "")
    if path == "" then path = "/" end
    return host, path
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local B64_INDEX = {}
for i = 1, 64 do B64_INDEX[B64:sub(i, i)] = i - 1 end
B64_INDEX["-"], B64_INDEX["_"] = 62, 63 -- URL-safe alphabet

--- Base64 (standard or URL-safe) decode.
function C.base64Decode(s)
    s = s:gsub("[^%w%+/%-_]", "")
    local out, bits, nbits = {}, 0, 0
    for i = 1, #s do
        local v = B64_INDEX[s:sub(i, i)]
        if v then
            bits = bits * 64 + v
            nbits = nbits + 6
            if nbits >= 8 then
                nbits = nbits - 8
                local byte = math.floor(bits / 2 ^ nbits)
                table.insert(out, string.char(byte))
                bits = bits - byte * 2 ^ nbits
            end
        end
    end
    return table.concat(out)
end

--- Percent-encode a string for use in a URL query.
function C.urlEncode(s)
    return (s:gsub("[^%w%-_%.~]", function(ch) return string.format("%%%02X", ch:byte()) end))
end

function C.urlDecode(s)
    return (s:gsub("+", " "):gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

return C
