--[[--
A small, tolerant HTML tree builder plus a Readability-style main-content
extractor. Elements remember their byte range in the source, so the chosen
content is cut straight out of the original HTML (no re-serialisation).

Pure Lua, testable with LuaJIT.

@module wp_dom (from newsreader.koplugin)
--]]

local D = {}

local VOID = {
    area = true, base = true, br = true, col = true, embed = true, hr = true, img = true, input = true,
    link = true, meta = true, param = true, source = true, track = true, wbr = true, keygen = true,
}
local RAW = { script = true, style = true, textarea = true, title = true, noscript = true, svg = true, template = true }
-- opening one of these closes an open element of the listed kinds
local AUTOCLOSE = {
    p = { p = true },
    li = { li = true },
    dt = { dt = true, dd = true }, dd = { dt = true, dd = true },
    tr = { tr = true, td = true, th = true }, td = { td = true, th = true }, th = { td = true, th = true },
    option = { option = true },
}
local BLOCK_CLOSES_P = {
    div = true, ul = true, ol = true, table = true, h1 = true, h2 = true, h3 = true, h4 = true, h5 = true, h6 = true,
    blockquote = true, pre = true, section = true, article = true, figure = true, header = true, footer = true,
    form = true, hr = true, dl = true, aside = true, nav = true, main = true,
}

local function attrOf(tagstr, name)
    return tagstr:match("[%s]" .. name .. '%s*=%s*"([^"]*)"') or tagstr:match("[%s]" .. name .. "%s*=%s*'([^']*)'")
        or tagstr:match("[%s]" .. name .. "%s*=%s*([^%s>\"']+)")
end
D.attrOf = attrOf

local NONE = {} -- the children of all nodes without any; never written to

-- What the attributes say about hiding: true, "nav" (a menu or dialog, by its role) or nil
local function hiddenBy(attrs)
    if attrs:find('aria%-hidden="true"') or attrs:find("display:%s*none") or attrs:find("%shidden[%s=>]") then return true end
    if attrs:find('role="navigation"') or attrs:find('role="dialog"') then return "nav" end
end

--- Parse HTML into a tree. Nodes: {tag, id, class, hidden, s (start), e (end), children, parent,
-- text (own+descendant text length), link (text length inside <a>), commas}. What is 0 or false is left out:
-- big pages have over 100,000 nodes, and an old Kindle little memory.
function D.parse(html)
    local root = { tag = "#root", s = 1, children = {}, text = 0, link = 0, commas = 0 }
    local stack = { root }
    local pos = 1
    local len = #html
    local in_a = 0

    local function addText(t)
        if t == "" then return end
        local _, n = t:gsub("[%w\128-\255]", "")
        if n == 0 then return end
        local node = stack[#stack]
        node.own = (node.own or 0) + n
        local _, c = t:gsub(",", "")
        if c > 0 then node.owncommas = (node.owncommas or 0) + c end
        if in_a > 0 then node.ownlink = (node.ownlink or 0) + n end
    end

    local function close(idx, at)
        -- close everything above and including stack[idx]
        for k = #stack, idx, -1 do
            local n = stack[k]
            n.e = at
            if n.tag == "a" then in_a = math.max(0, in_a - 1) end
            stack[k] = nil
        end
    end

    while pos <= len do
        local lt = html:find("<", pos, true)
        if not lt then addText(html:sub(pos)); break end
        if lt > pos then addText(html:sub(pos, lt - 1)) end
        local c2 = html:sub(lt + 1, lt + 1)
        if html:sub(lt, lt + 3) == "<!--" then
            local ce = html:find("-->", lt + 4, true)
            pos = ce and ce + 3 or len + 1
        elseif c2 == "!" or c2 == "?" then
            local ge = html:find(">", lt, true)
            pos = ge and ge + 1 or len + 1
        elseif c2 == "/" then
            local name, ge = html:match("^</%s*([%w:%-]+)[^>]*()>", lt)
            if not name then
                pos = lt + 1
            else
                name = name:lower()
                for k = #stack, 2, -1 do
                    if stack[k].tag == name then close(k, ge); break end
                end
                pos = ge + 1
            end
        else
            local name, rest, ge = html:match("^<([%a][%w:%-]*)([^>]*)()>", lt)
            if not name then
                addText("<")
                pos = lt + 1
            else
                name = name:lower()
                local top = stack[#stack]
                local ac = AUTOCLOSE[name]
                if ac and ac[top.tag] then close(#stack, lt - 1); top = stack[#stack] end
                if BLOCK_CLOSES_P[name] and top.tag == "p" then close(#stack, lt - 1); top = stack[#stack] end
                local node = {
                    tag = name, s = lt, e = 0, children = NONE, parent = top, text = nil,
                }
                if rest ~= "" then
                    node.id, node.class, node.hidden = attrOf(" " .. rest, "id"), attrOf(" " .. rest, "class"), hiddenBy(rest)
                end
                if top.children == NONE then top.children = { node } else table.insert(top.children, node) end
                if RAW[name] then
                    local ce = html:find("</" .. name .. "%s*>", ge + 1) or html:find("</" .. name:upper() .. "%s*>", ge + 1)
                    local ce_end = ce and html:find(">", ce, true) or len
                    node.e = ce_end
                    node.raw = true
                    pos = ce_end + 1
                elseif VOID[name] or (rest:sub(-1) == "/" and not rest:find("=%s*[^%s\"']+$")) then
                    -- (in <a href=/news/> the slash belongs to the address)
                    node.e = ge
                    pos = ge + 1
                else
                    table.insert(stack, node)
                    if name == "a" then in_a = in_a + 1 end
                    pos = ge + 1
                end
            end
        end
    end
    close(2, len)
    root.e = len

    -- aggregate text statistics bottom-up
    local function agg(n)
        local text, link, commas = n.own or 0, n.ownlink or 0, n.owncommas or 0
        for _, ch in ipairs(n.children) do
            if not ch.raw then
                agg(ch)
                text = text + (ch.text or 0)
                link = link + (ch.link or 0)
                commas = commas + (ch.commas or 0)
            end
        end
        if text > 0 then n.text = text end
        if link > 0 then n.link = link end
        if commas > 0 then n.commas = commas end
    end
    agg(root)
    return root
end

--- Depth-first iterator over nodes.
function D.walk(node, fn)
    if fn(node) == false then return end
    for _, ch in ipairs(node.children) do D.walk(ch, fn) end
end

function D.find(node, pred)
    local found
    D.walk(node, function(n)
        if found then return false end
        if pred(n) then found = n; return false end
    end)
    return found
end

function D.findAll(node, pred)
    local out = {}
    D.walk(node, function(n) if pred(n) then table.insert(out, n) end end)
    return out
end

function D.hasClass(n, cls)
    if not n.class then return false end
    return (" " .. n.class .. " "):find(" " .. cls .. " ", 1, true) ~= nil
end

-- ---------------------------------------------------------------- readability

local UNLIKELY = { "banner", "breadcrumb", "combx", "comment", "community", "cover%-wrap", "disqus", "extra",
    "footer", "gdpr", "header", "legends", "menu", "related", "remark", "replies", "rss", "shoutbox", "sidebar",
    "skyscraper", "social", "sponsor", "supplemental", "ad%-break", "agegate", "pagination", "pager", "popup",
    "yom%-remote", "cookie", "consent", "newsletter", "subscribe", "share", "promo", "modal", "signup",
    "nav", "masthead", "outbrain", "taboola", "recommend", "trending", "most%-read", "byline%-bio" }
local MAYBE = { "node%-extra", "nodeextra", "and", "article", "body", "column", "content", "main", "shadow", "post", "entry", "story", "text" }
local POSITIVE = { "article", "body", "content", "entry", "hentry", "h%-entry", "main", "page", "post", "text",
    "blog", "story", "prose", "markup", "rich%-text" }
local NEGATIVE = { "%-ad%-", "^ad%-", "%-ad$", "hidden", "banner", "combx", "comment", "com%-", "contact", "foot",
    "footer", "footnote", "gdpr", "masthead", "media", "meta", "outbrain", "promo", "related", "scroll", "share",
    "shoutbox", "sidebar", "skyscraper", "sponsor", "shopping", "tags", "tool", "widget", "cookie", "newsletter",
    "subscribe", "nav", "menu", "popup", "modal", "recirc", "taboola" }
local NEVER_TAGS = { nav = true, header = true, footer = true, aside = true, form = true, button = true,
    select = true, input = true, iframe = true, dialog = true, menu = true }

-- never part of the text, whatever else the class says
local ALWAYS_DROP = { "breadcrumb", "catlinks", "navbox", "mw%-editsection", "mw%-jump", "noprint", "printfooter",
    "comments%-area", "comment%-list", "commentlist", "^comments", "%scomments", "disqus", "related%-posts",
    "share%-buttons", "sharedaddy", "bbcodeblock%-expandlink", "node%-statsmeta", "avatar%-%-", "newsletter%-signup", "cookie%-banner", "skip%-link" }

local function matchAny(s, list)
    for _, p in ipairs(list) do if s:find(p) then return true end end
    return false
end

local function classId(n)
    return ((n.class or "") .. " " .. (n.id or "")):lower()
end

local HEADING = { h1 = true, h2 = true, h3 = true, h4 = true }

local function contains(n, pred)
    for _, ch in ipairs(n.children) do
        if pred(ch) or contains(ch, pred) then return true end
    end
    return false
end
local function isHeading(n) return HEADING[n.tag] end
local function isMain(n) return n.tag == "main" end

-- Forums and some old sites wrap their lists or the whole page in a form.
local function holdsContent(form)
    if (form.text or 0) < 400 then return false end
    local links = 0
    return contains(form, function(n)
        if n.tag == "a" then links = links + 1 end
        return links >= 5 or n.tag == "p" and (n.text or 0) >= 100
    end)
end

local function isUnlikely(n, page_text)
    if NEVER_TAGS[n.tag] and not (n.tag == "form" and holdsContent(n)) then return true end
    if n.tag == "body" or n.tag == "article" or n.tag == "main" or n.tag == "#root" then return false end
    local ci = classId(n)
    if ci == " " then return false end
    if n.hidden then return true end
    -- on Hacker News the comments are the page
    if n.class == "comment" then
        local p = n.parent
        while p do
            if p.class == "comment-tree" then return false end
            p = p.parent
        end
    end
    -- the main part may be in something called "layout-with-sidebar"
    if (n.text or 0) >= 0.3 * page_text and contains(n, isMain) then return false end
    -- a wrapper around nearly the whole page (say "touchnav-wrapper") isn't a menu, whatever its name
    if (n.text or 0) >= 0.9 * page_text and page_text > 0 then return false end
    if matchAny(ci, ALWAYS_DROP) then return true end
    return matchAny(ci, UNLIKELY) and not matchAny(ci, MAYBE)
end

local function isTime(n) return n.tag == "time" end

-- Lists of posts have each title in a <header>: keep the headings there, not the rest of it.
local function keepOnly(n, wanted)
    for _, ch in ipairs(n.children) do
        if not wanted(ch) then
            if contains(ch, wanted) then keepOnly(ch, wanted) else ch.unlikely = true end
        end
    end
end

-- Titles in a forum's list of threads: XenForo, phpBB, vBulletin
local function isThreadTitle(n)
    return n.class and (n.class:find("structItem%-title") or n.class:find("topictitle", 1, true))
        or n.id and n.id:find("^thread_title_%d")
end

local function classWeight(n)
    local w = 0
    local ci = classId(n)
    if ci == " " then return 0 end
    if matchAny(ci, NEGATIVE) then w = w - 25 end
    if matchAny(ci, POSITIVE) then w = w + 25 end
    return w
end

local TAG_INIT = {
    div = 5, article = 10, main = 5, section = 3, pre = 3, td = 3, blockquote = 3,
    address = -3, ol = -3, ul = -3, dl = -3, dd = -3, dt = -3, li = -3, form = -3,
    h1 = -5, h2 = -5, h3 = -5, h4 = -5, h5 = -5, h6 = -5, th = -5,
}

-- text length of a node excluding unlikely subtrees
local function cleanText(n)
    if n.raw or n.unlikely then return 0, 0 end
    local t, l = n.own or 0, n.ownlink or 0
    for _, ch in ipairs(n.children) do
        local a, b = cleanText(ch)
        t, l = t + a, l + b
    end
    return t, l
end

--- How much text is left without the unlikely parts.
function D.visibleText(root)
    return (cleanText(root))
end

--- The page's <main>, if there is just one and it has some text. After mainContent().
function D.onlyMain(root)
    local mains = D.findAll(root, function(n) return n.tag == "main" end)
    if #mains == 1 and not mains[1].unlikely and cleanText(mains[1]) >= 400 then return mains[1] end
end

--- Choose the main-content nodes.
-- @return list of nodes (in document order), and the top score
function D.mainContent(root)
    -- mark unlikely subtrees
    local post_headers = {}
    D.walk(root, function(n)
        if n.tag ~= "#root" and isUnlikely(n, root.text) then
            n.unlikely = true
            if n.tag == "header" and not n.hidden and contains(n, isHeading) then table.insert(post_headers, n) end
            return false
        end
    end)
    -- one is the page's own (its title is shown anyway), several belong to posts
    local in_article = 0
    for _, n in ipairs(post_headers) do
        local p = n.parent
        while p and p.tag ~= "article" do p = p.parent end
        n.in_article = p and true or nil
        if p then in_article = in_article + 1 end
    end
    for _, n in ipairs(post_headers) do
        if n.in_article and in_article >= 3 then
            n.unlikely = nil
            keepOnly(n, isHeading)
        end
    end
    local candidates = {}
    local function score(n)
        if not n.score then
            n.score = (TAG_INIT[n.tag] or 0) + classWeight(n)
            table.insert(candidates, n)
        end
    end
    D.walk(root, function(n)
        if n.unlikely or n.raw then return false end
        if n.tag == "p" or n.tag == "pre" or n.tag == "td" or (n.tag == "div" and (n.own or 0) > 100) then
            local tlen = cleanText(n)
            if tlen >= 25 and n.parent then
                local add = 1 + (n.commas or 0) + math.min(math.floor(tlen / 100), 3)
                local p = n.parent
                score(p); p.score = p.score + add
                if p.parent then
                    score(p.parent); p.parent.score = p.parent.score + add / 2
                    if p.parent.parent then
                        score(p.parent.parent); p.parent.parent.score = p.parent.parent.score + add / 3
                    end
                end
            end
        end
    end)
    local best
    for _, c in ipairs(candidates) do
        local t, l = cleanText(c)
        local density = t > 0 and l / t or 1
        c.final = c.score * (1 - density)
        if c.tag ~= "#root" and c.tag ~= "body" and c.tag ~= "html" and (not best or c.final > best.final) then best = c end
    end
    if not best then return {}, 0 end
    -- a parent that holds much more of the same content is often the better pick
    local p = best.parent
    while p and p.final and p.tag ~= "body" and p.tag ~= "#root" and p.final >= best.final * 0.9 do
        best = p
        p = best.parent
    end
    -- siblings that look like continuation
    local out = {}
    local threshold = math.max(10, best.final * 0.2)
    local parent = best.parent
    for _, sib in ipairs(parent and parent.children or { best }) do
        local take = sib == best
        if not take and not sib.unlikely and not sib.raw then
            if sib.final and sib.final >= threshold then
                take = true
            elseif sib.tag == "p" then
                local t, l = cleanText(sib)
                local density = t > 0 and l / t or 1
                if (t > 80 and density < 0.25) or (t > 0 and t <= 80 and density == 0 and (sib.commas or 0) > 0) then
                    take = true
                end
            end
        end
        if take then table.insert(out, sib) end
    end
    return out, best.final
end

-- The smallest element with at least `share` of the nodes; nil if that is the whole document
local function commonParent(root, nodes, share)
    local count = {}
    for _, n in ipairs(nodes) do
        local p = n.parent
        while p do count[p] = (count[p] or 0) + 1; p = p.parent end
    end
    local best = root
    while true do
        local inner
        for _, ch in ipairs(best.children) do
            if (count[ch] or 0) >= share * #nodes then inner = ch end
        end
        if not inner then break end
        best = inner
    end
    return best ~= root and best or nil
end

-- How forums number their posts: vBulletin and Discourse, phpBB, SMF, XenForo. Not "post-1", which
-- WordPress also gives to teasers of other articles.
-- Also the entries of Merriam-Webster's dictionary, of which one is enough.
local ENTRY_ID = "^dictionary%-entry%-%d+$"
local POST_IDS = { ENTRY_ID, "^post_?%d+$", "^post_message_%d+$", "^p%d+$", "^msg_?%d+$", "^js%-post%-%d+$" }

--- The part of a forum page with all posts of the thread, or nil if there are none, or if `chosen`
-- (the nodes that would be shown otherwise) has them all. After mainContent().
function D.thread(root, chosen)
    for _, pattern in ipairs(POST_IDS) do
        local posts, missing = {}, false
        local function collect(n, inside)
            if n.unlikely or n.raw then return end
            for _, c in ipairs(chosen or {}) do if c == n then inside = true end end
            if n.id and n.id:find(pattern) and (n.text or 0) > 0 then
                table.insert(posts, n)
                if not inside then missing = true end
                return
            end
            for _, ch in ipairs(n.children) do collect(ch, inside) end
        end
        collect(root, false)
        -- the date of a post is in its <header>
        for _, post in ipairs(posts) do
            D.walk(post, function(n)
                if n.tag == "header" and n.unlikely and not n.hidden and contains(n, isTime) then
                    n.unlikely, missing = nil, true
                    keepOnly(n, isTime)
                    return false
                end
            end)
        end
        if #posts == 1 and pattern == ENTRY_ID then return posts[1] end
        if #posts >= 2 then return missing and commonParent(root, posts, 1) or nil end
    end
end

-- Menus as long lists of short links before the first headline
local function dropMenus(node)
    local first
    D.walk(node, function(n)
        if n.unlikely or n.raw then return false end
        if not first and HEADING[n.tag] and (n.link or 0) > 0 then first = n.s end
    end)
    D.walk(node, function(n)
        if n.unlikely or n.raw or not first or n.s > first then return false end
        if (n.tag == "ul" or n.tag == "ol") and n.e < first and (n.text or 0) > 0 and (n.link or 0) >= 0.95 * n.text then
            local links = #D.findAll(n, function(x) return x.tag == "a" end)
            if links >= 6 and n.text / links < 25 then n.unlikely = true; return false end
        end
    end)
end

--- The part of a front page with its headlines, or nil if it isn't one. After mainContent().
-- chosen: the nodes that would be shown otherwise, length: how much text they have
-- home: whether it is the site's first page
function D.frontPage(root, chosen, length, home)
    local heads = {}
    local function collect(n, inside, link)
        if n.unlikely or n.raw then return end
        for _, c in ipairs(chosen or {}) do if c == n then inside = true end end
        link = link or n.tag == "a"
        if (n.text or 0) >= 12 and (HEADING[n.tag] and (link or (n.link or 0) > 0)
                or (n.tag == "strong" or n.tag == "b") and (link or n.link == n.text) or isThreadTitle(n)) then
            table.insert(heads, { node = n, inside = inside })
            return
        end
        for _, ch in ipairs(n.children) do collect(ch, inside, link) end
    end
    collect(root, false, false)
    if #heads < 8 then return nil end
    if chosen then
        local inside = 0
        for _, h in ipairs(heads) do if h.inside then inside = inside + 1 end end
        -- none inside: an article, with other headlines around it
        if inside == 0 and not home or inside * 2 >= #heads or length > 5000 then return nil end
    end
    local nodes = {}
    for i, h in ipairs(heads) do nodes[i] = h.node end
    local best = commonParent(root, nodes, 0.9)
    if not best then return nil end
    dropMenus(best)
    return best
end

--- HTML of the given nodes, with unlikely descendants cut out.
function D.htmlOf(html, nodes)
    local parts = {}
    for _, n in ipairs(nodes) do
        local cuts = {}
        D.walk(n, function(x)
            if x ~= n and (x.unlikely or (x.raw and x.tag ~= "noscript")) then
                table.insert(cuts, { x.s, x.e })
                return false
            end
        end)
        local pos = n.s
        for _, c in ipairs(cuts) do
            if c[1] > pos then table.insert(parts, html:sub(pos, c[1] - 1)) end
            pos = math.max(pos, c[2] + 1)
        end
        if pos <= n.e then table.insert(parts, html:sub(pos, n.e)) end
    end
    return table.concat(parts, "\n")
end

--- Inner HTML of <body> (or the whole document), minus scripts/styles.
function D.bodyOf(html, root)
    local body = D.find(root, function(n) return n.tag == "body" end)
    if not body then return html end
    return D.htmlOf(html, { body })
end

return D
