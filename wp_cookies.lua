--[[--
A small cookie jar. Pure Lua, testable with LuaJIT.

Cookies are plain tables { name, value, domain, host_only, path, secure, expires },
oldest first, so the list can be handed between processes and saved as it is.
A cookie without `expires` lasts until KOReader is closed.

@module wp_cookies
--]]

local Jar = {}
Jar.__index = Jar

local MAX_COOKIES = 200
local MAX_PER_DOMAIN = 30
local MAX_SIZE = 4096

local MONTHS = { jan = 1, feb = 2, mar = 3, apr = 4, may = 5, jun = 6, jul = 7, aug = 8, sep = 9, oct = 10, nov = 11, dec = 12 }

-- "Sat, 26-Jun-2027 20:45:38 GMT" -> seconds since 1970, without os.time's time zone
local function parseDate(s)
    local d, mon, y, h, mi, sec = s:match("(%d+)[%s%-](%a%a%a)%a*[%s%-](%d+)%s+(%d+):(%d+):(%d+)")
    local m = mon and MONTHS[mon:lower()]
    if not m then return nil end
    d, y = tonumber(d), tonumber(y)
    if y < 70 then y = y + 2000 elseif y < 100 then y = y + 1900 end
    -- count years from March, so that a leap day comes last
    if m <= 2 then y = y - 1; m = m + 12 end
    local days = 365 * y + math.floor(y / 4) - math.floor(y / 100) + math.floor(y / 400)
        + math.floor((153 * (m - 3) + 2) / 5) + d - 1 - 719468
    return days * 86400 + h * 3600 + mi * 60 + sec
end

local function splitUrl(url)
    local scheme, authority, path = url:match("^(https?)://([^/?#]+)([^?#]*)")
    if not scheme then return nil end
    local host = authority:gsub("^.*@", ""):gsub(":%d+$", ""):lower()
    return host, path == "" and "/" or path, scheme == "https"
end

local function domainMatch(host, domain)
    return host == domain or (host:sub(-#domain - 1) == "." .. domain and not host:match("^[%d%.]+$"))
end

local function pathMatch(path, prefix)
    return path == prefix or (path:sub(1, #prefix) == prefix
        and (prefix:sub(-1) == "/" or path:sub(#prefix + 1, #prefix + 1) == "/"))
end

-- "com" or "co.uk": a cookie for those would go to unrelated sites
local SECOND_LEVEL = { co = true, com = true, org = true, net = true, ac = true, gov = true, edu = true }
local function isPublicSuffix(domain)
    if not domain:find(".", 1, true) then return true end
    local second = domain:match("^(%w+)%.%a%a$")
    return second ~= nil and SECOND_LEVEL[second] == true
end

-- LuaSocket joins several Set-Cookie headers with ", ", and dates contain commas too:
-- a new cookie starts where a comma is followed by "name=".
local function splitHeader(header)
    local out, start, pos = {}, 1, 1
    while true do
        local comma = header:find(",%s*[^%s;,=]+=", pos)
        if not comma then break end
        table.insert(out, header:sub(start, comma - 1))
        start, pos = comma + 1, comma + 1
    end
    table.insert(out, header:sub(start))
    return out
end

--- A jar holding `list` (from Jar:list), minus what has expired.
function Jar.new(list, now)
    now = now or os.time()
    local self = setmetatable({ cookies = {}, changed = false }, Jar)
    for _, c in ipairs(list or {}) do
        if not c.expires or c.expires > now then table.insert(self.cookies, c) end
    end
    return self
end

--- All cookies, or only those to keep on disk.
function Jar:list(only_persistent)
    local out = {}
    for _, c in ipairs(self.cookies) do
        if c.expires or not only_persistent then table.insert(out, c) end
    end
    return out
end

function Jar:_removeOldest(domain)
    for i, c in ipairs(self.cookies) do
        if not domain or c.domain == domain then return table.remove(self.cookies, i) end
    end
end

function Jar:_setOne(text, host, request_path, https, now)
    local pair, rest = text:match("^([^;]*)(.*)$")
    local name, value = pair:match("^%s*([^=]-)%s*=%s*(.-)%s*$")
    if not name or name == "" or #name + #value > MAX_SIZE or pair:find("%c") then return end
    local c = { name = name, value = value, domain = host, host_only = true,
        path = request_path:match("^(/.*)/[^/]*$") or "/" }
    local max_age
    for item in rest:gmatch("[^;]+") do
        local k, v = item:match("^%s*([^=]-)%s*=%s*(.-)%s*$")
        k = (k or item:match("^%s*(.-)%s*$")):lower()
        if k == "domain" and v and v ~= "" then
            local domain = v:lower():gsub("^%.", "")
            if domain ~= host then
                if isPublicSuffix(domain) or not domainMatch(host, domain) then return end
            end
            c.domain, c.host_only = domain, domain == host and isPublicSuffix(domain)
        elseif k == "path" and v and v:sub(1, 1) == "/" then
            c.path = v
        elseif k == "secure" then
            c.secure = true
        elseif k == "max-age" and v then
            max_age = tonumber(v)
        elseif k == "expires" and v then
            c.expires = parseDate(v)
        end
    end
    if max_age then c.expires = now + max_age end
    if c.secure and not https then return end

    local expired = c.expires and c.expires <= now
    for i, old in ipairs(self.cookies) do
        if old.name == c.name and old.domain == c.domain and old.path == c.path then
            self.changed = true
            if expired then table.remove(self.cookies, i) else self.cookies[i] = c end
            return
        end
    end
    if expired then return end
    local same_domain = 0
    for _, old in ipairs(self.cookies) do
        if old.domain == c.domain then same_domain = same_domain + 1 end
    end
    if same_domain >= MAX_PER_DOMAIN then self:_removeOldest(c.domain) end
    if #self.cookies >= MAX_COOKIES then self:_removeOldest() end
    table.insert(self.cookies, c)
    self.changed = true
end

--- Take in a Set-Cookie header received from `url`.
function Jar:receive(header, url, now)
    local host, path, https = splitUrl(url)
    if not header or not host then return end
    for _, text in ipairs(splitHeader(header)) do
        self:_setOne(text, host, path, https, now or os.time())
    end
end

--- The Cookie header to send to `url`, or nil.
function Jar:header(url, now)
    local host, path, https = splitUrl(url)
    if not host then return nil end
    now = now or os.time()
    local found = {}
    for i, c in ipairs(self.cookies) do
        if (c.host_only and host == c.domain or not c.host_only and domainMatch(host, c.domain))
            and pathMatch(path, c.path) and (https or not c.secure) and (not c.expires or c.expires > now) then
            table.insert(found, { i = i, c = c })
        end
    end
    if #found == 0 then return nil end
    -- the most specific path goes first
    table.sort(found, function(a, b)
        if #a.c.path ~= #b.c.path then return #a.c.path > #b.c.path end
        return a.i < b.i
    end)
    local out = {}
    for _, f in ipairs(found) do table.insert(out, f.c.name .. "=" .. f.c.value) end
    return table.concat(out, "; ")
end

return Jar
