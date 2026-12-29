--[[--
News feeds: reads RSS and Atom, and finds the feeds a page announces. Pure Lua.

@module wp_feed
--]]

local C = require("wp_util")

local Feed = {}

local MAX_SUMMARY = 220

function Feed.is(text)
    local start = text:sub(1, 2000)
    return start:find("<rss[%s>]") ~= nil or start:find("<feed[%s>]") ~= nil or start:find("<rdf:RDF[%s>]") ~= nil
end

local MONTHS = { jan = 1, feb = 2, mar = 3, apr = 4, may = 5, jun = 6, jul = 7, aug = 8, sep = 9, oct = 10, nov = 11, dec = 12 }
local ZONES = { EST = -5, EDT = -4, CST = -6, CDT = -5, MST = -7, MDT = -6, PST = -8, PDT = -7 }

-- Seconds since 1970, from UTC values
local function epoch(y, m, d, h, min, s)
    if m <= 2 then y, m = y - 1, m + 12 end
    local days = 365 * y + math.floor(y / 4) - math.floor(y / 100) + math.floor(y / 400) + math.floor((153 * (m - 3) + 2) / 5) + d - 719469
    return days * 86400 + h * 3600 + min * 60 + s
end

local function offset(zone)
    local sign, h, m = zone:match("([%+%-])(%d%d):?(%d%d)")
    if sign then return (sign == "-" and -1 or 1) * (h * 3600 + m * 60) end
    return (ZONES[zone:match("%u+") or ""] or 0) * 3600
end

--- "Tue, 29 Dec 2026 10:00:00 +0100" or "2026-12-29T10:00:00Z" -> seconds since 1970, or nil
function Feed.date(text)
    text = C.trim(text or "")
    local y, m, d, rest = text:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)(.*)$")
    if not y then
        local name
        d, name, y, rest = text:match("(%d%d?)%s+(%a%a%a)%a*%s+(%d%d%d?%d?)(.*)$")
        m = name and MONTHS[name:lower()]
        if not m then return nil end
        if #y == 2 then y = "20" .. y end
    end
    local h, min, s, zone = rest:match("(%d%d?):(%d%d):?(%d*)[%.%d]*%s*(.*)$")
    return epoch(tonumber(y), tonumber(m), tonumber(d), tonumber(h) or 0, tonumber(min) or 0, tonumber(s) or 0) - offset(zone or "")
end

local function cut(text)
    if #text <= MAX_SUMMARY then return text end
    return (text:sub(1, MAX_SUMMARY):gsub("[\192-\255][\128-\191]*$", ""):gsub("%s+%S*$", "")) .. "…"
end

local function field(block, ...)
    for _, name in ipairs({ ... }) do
        name = name:gsub("%p", "%%%0")
        local value = block:match("<" .. name .. "[^>]*>(.-)</" .. name .. ">")
        if value and value ~= "" then return value end
    end
end

local function linkOf(block, base)
    local link = C.trim(C.xmlUnescape(block:match("<link>(.-)</link>") or ""))
    if link == "" then
        for tag in block:gmatch("<link(%s[^>]*)>") do
            local a = C.normalizeAttrs(tag)
            local rel, href = C.attr(a, "rel"), C.attr(a, "href")
            if href and (not rel or rel == "alternate") then link = C.decodeEntities(href); break end
        end
    end
    if link == "" then
        local guid = C.trim(C.xmlUnescape(field(block, "guid", "id") or ""))
        if guid:match("^https?://") then link = guid end
    end
    return link ~= "" and C.absolutize(link, base) or nil
end

--- -> { title, items = { { title, url, date, summary } } }
function Feed.parse(text, base)
    text = text:gsub("<!%-%-.-%-%->", "")
    local kind = text:find("<item[%s>]") and "item" or "entry"
    local head = text:sub(1, (text:find("<" .. kind .. "[%s>]") or #text + 1) - 1)
    local feed = { title = C.plainText(field(head, "title") or ""), items = {} }
    for block in text:gmatch("<" .. kind .. "[%s>].-</" .. kind .. ">") do
        local url = linkOf(block, base)
        if url then
            local summary = cut(C.plainText(field(block, "description", "summary", "content") or ""))
            local title = C.plainText(field(block, "title") or "")
            if title == "" then title, summary = summary ~= "" and summary or url, "" end
            table.insert(feed.items, { title = title, url = url, summary = summary ~= title and summary or "",
                date = Feed.date(C.xmlUnescape(field(block, "pubDate", "published", "updated", "dc:date"))) })
        end
    end
    if feed.title == "" then feed.title = C.splitUrl(base) or base end
    return feed
end

--- The feeds a page announces: { { title, url } }, those with comments left out.
function Feed.find(html, base)
    local out = {}
    for tag in html:gmatch("<[Ll][Ii][Nn][Kk](%s[^>]*)>") do
        local a = C.normalizeAttrs(tag)
        local kind, href = (C.attr(a, "type") or ""):lower(), C.attr(a, "href")
        local title = C.decodeEntities(C.attr(a, "title") or "")
        if href and (kind:find("rss+xml", 1, true) or kind:find("atom+xml", 1, true)) and not (title .. href):lower():find("comment", 1, true) then
            table.insert(out, { title = title, url = C.absolutize(C.decodeEntities(href), base) })
        end
    end
    return out
end

--- Headlines as HTML, in the style of search results.
function Feed.toHtml(items)
    local out = {}
    for _, item in ipairs(items) do
        local info = {}
        if item.source then table.insert(info, C.escapeHtml(item.source)) end
        if item.date then table.insert(info, os.date("%d.%m. %H:%M", item.date)) end
        table.insert(out, '<div class="r"><p class="rt"><a href="' .. C.escapeHtml(item.url) .. '">' .. C.escapeHtml(item.title) .. "</a></p>"
            .. (#info > 0 and '<p class="rh">' .. table.concat(info, ", ") .. "</p>" or "")
            .. (item.summary ~= "" and '<p class="rs">' .. C.escapeHtml(item.summary) .. "</p>" or "") .. "</div>")
    end
    return table.concat(out, "\n")
end

return Feed
