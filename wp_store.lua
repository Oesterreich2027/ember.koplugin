--[[--
Files Ember keeps for itself: copies of the pages read last, so that reopening one needs no
download, and the log of pages that failed.

@module wp_store
--]]

local lfs = require("libs/libkoreader-lfs")

local Store = {}

local MAX_FILES, MAX_BYTES = 40, 12 * 1024 * 1024
local MAX_LOG = 40 * 1024
local FIELDS = { "url", "title", "site", "mode", "lang", "truncated" }

local function nameOf(key)
    local a, b = 5381, 52711
    for i = 1, #key do
        local c = key:byte(i)
        a, b = (a * 33 + c) % 4294967296, (b * 31 + c) % 4294967296
    end
    return string.format("%08x%08x.page", a, b)
end

local function pages(dir)
    local out = {}
    if lfs.attributes(dir, "mode") ~= "directory" then return out end
    for name in lfs.dir(dir) do
        if name:match("^%x+%.page$") then
            local attr = lfs.attributes(dir .. "/" .. name)
            if attr then table.insert(out, { path = dir .. "/" .. name, time = attr.modification, size = attr.size }) end
        end
    end
    table.sort(out, function(x, y) return x.time > y.time end)
    return out
end

--- Remove what is too old (max_age in seconds) or too much.
function Store.purge(dir, max_age)
    local total = 0
    for i, page in ipairs(pages(dir)) do
        total = total + page.size
        if i > MAX_FILES or total > MAX_BYTES or os.time() - page.time > max_age then os.remove(page.path) end
    end
end

function Store.save(dir, key, res)
    if lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
    local lines = { (key:gsub("[\r\n]", " ")), tostring(os.time()) }
    for _, name in ipairs(FIELDS) do table.insert(lines, (tostring(res[name] or ""):gsub("[\r\n]", " "))) end
    for i = 1, 3 do table.insert(lines, res.feeds and res.feeds[i] and res.feeds[i].url or "") end
    local path = dir .. "/" .. nameOf(key)
    local f = io.open(path .. ".new", "wb")
    if not f then return end
    local ok = f:write(table.concat(lines, "\n"), "\n", res.html)
    f:close()
    if not ok then return os.remove(path .. ".new") end -- the disk is full
    os.remove(path)
    os.rename(path .. ".new", path)
end

--- The page kept under this key, unless it is older than max_age seconds.
function Store.load(dir, key, max_age)
    local f = io.open(dir .. "/" .. nameOf(key), "rb")
    if not f then return nil end
    local found, time = f:read("*l"), tonumber(f:read("*l") or "")
    local res
    if found == (key:gsub("[\r\n]", " ")) and time and os.time() - time <= max_age then
        res = { copy_time = time, feeds = {} }
        for _, name in ipairs(FIELDS) do
            local value = f:read("*l")
            if value ~= "" then res[name] = value end
        end
        for _ = 1, 3 do
            local url = f:read("*l")
            if url and url ~= "" then table.insert(res.feeds, { title = "", url = url }) end
        end
        res.truncated = res.truncated == "true"
        res.html = f:read("*a")
        if not res.url or not res.html or res.html == "" then res = nil end
    end
    f:close()
    return res
end

function Store.remove(dir, key)
    os.remove(dir .. "/" .. nameOf(key))
end

function Store.clear(dir)
    for _, page in ipairs(pages(dir)) do os.remove(page.path) end
end

--- Add a line to the log; the oldest ones go when it gets long.
function Store.log(path, line)
    local f = io.open(path, "rb")
    local text = f and f:read("*a") or ""
    if f then f:close() end
    if #text > MAX_LOG then text = text:sub(-math.floor(MAX_LOG / 2)):gsub("^[^\n]*\n", "") end
    f = io.open(path, "wb")
    if not f then return end
    f:write(text, os.date("%Y-%m-%d %H:%M  "), (line:gsub("[\r\n]+", " ")), "\n")
    f:close()
end

return Store
