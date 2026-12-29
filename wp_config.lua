--[[--
The settings file meant for editing by hand: `webpopup_config.txt` in KOReader's settings
folder, so that replacing the plugin's folder doesn't lose it. Lines are "name = value".
--]]

local Config = {}

local HEAD = [[
# Ember: settings you can edit by hand.
# Changes work from the next search or page on; no restart needed.
# Lines starting with # are only notes.
]]

-- Each setting with its explanation, in the order of the file
local OPTIONS = {
    { "brave_api_key", [[
# Your own Brave Search API key (optional). Put it after the = sign.
# With a key, the Brave button uses Brave's API. Without one, it uses Brave's ordinary
# web page, which often refuses automatic searches.
# Get a key at https://brave.com/search/api/
brave_api_key =
]] },
    { "show_images", [[
# Images in pages: yes shows them, no shows only a link to each one.
# Pages with images take longer to load.
show_images = no
]] },
    { "image_size", [[
# The most of the screen's height an image may take, in percent (5 to 75).
# Images are never wider than the text and never enlarged.
image_size = 25
]] },
    { "big_page_mb", [[
# Ask before loading a page bigger than this many megabytes (0.5 to 4).
big_page_mb = 1.5
]] },
    { "save_as", [[
# How pages are saved: html (a web page file) or epub (a book).
save_as = html
]] },
    { "text_only_sites", [[
# Sites always loaded as text only, through Jina AI Reader, an outside service that gets
# the addresses of the pages you open there. Example: example.com, news.example.org
text_only_sites =
]] },
    { "start_bookmarks", [[
# How many bookmarks to show as buttons in the search box (0 to 6).
start_bookmarks = 4
]] },
    { "keep_pages_hours", [[
# How long pages are kept, to reopen them from the history without loading (0 to 72 hours).
# 0 keeps none.
keep_pages_hours = 24
]] },
    { "log_failures", [[
# Write pages that failed, with their addresses, to webpopup_log.txt next to this file: yes or no.
log_failures = yes
]] },
}

local function readFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    return text
end

local function writeFile(path, text)
    local f, err = io.open(path, "wb")
    if not f then return nil, err end
    local ok, werr = f:write(text)
    f:close()
    if not ok then return nil, werr end
    return true
end

--- All values in the file, by name. Empty ones are left out; no file gives an empty table.
function Config.read(path)
    local out = {}
    -- Notepad may add a byte order mark and Windows line ends
    local text = (readFile(path) or ""):gsub("^\239\187\191", "")
    for line in text:gmatch("[^\r\n]+") do
        local name, value = line:match("^%s*([%w_]+)%s*[=:]%s*(.-)%s*$")
        if name then
            value = value:match('^"(.*)"$') or value:match("^'(.*)'$") or value
            if value ~= "" then out[name:lower()] = value end
        end
    end
    return out
end

--- Add the settings the file doesn't have yet, with their notes. Creates the file if needed.
function Config.complete(path)
    local text = readFile(path)
    local new = text or HEAD
    local eol = new:find("\r\n", 1, true) and "\r\n" or "\n"
    for _, option in ipairs(OPTIONS) do
        if not ("\n" .. new):find("[\r\n\191]%s*" .. option[1] .. "%s*[=:]") then
            if new:sub(-1) ~= "\n" then new = new .. eol end
            new = new .. eol .. option[2]:gsub("\n", eol)
        end
    end
    if new == text then return true end
    return writeFile(path, new)
end

--- The largest image height in percent of the screen's, or nil when images are only links.
function Config.imageSize(values)
    local on = (values.show_images or ""):lower()
    if on ~= "yes" and on ~= "true" and on ~= "on" and on ~= "1" then return nil end
    return Config.imagePercent(values)
end

--- From how many bytes on a page is so big that the user is asked.
function Config.bigPage(values)
    local mb = tonumber(((values.big_page_mb or ""):gsub(",", "."))) or 1.5
    return math.floor(math.max(0.5, math.min(4, mb)) * 1024 * 1024)
end

function Config.imagePercent(values)
    local percent = tonumber(((values.image_size or ""):gsub("%s*%%$", ""))) or 25
    return math.max(5, math.min(75, math.floor(percent + 0.5)))
end

local function number(value, default, max)
    return math.max(0, math.min(max, math.floor((tonumber(value) or default) + 0.5)))
end

function Config.startBookmarks(values) return number(values.start_bookmarks, 4, 6) end

function Config.keepHours(values) return number(values.keep_pages_hours, 24, 72) end

function Config.logs(values) return not (values.log_failures or ""):lower():match("^no$") end

--- "epub" or "html"
function Config.saveAs(values) return (values.save_as or ""):lower() == "epub" and "epub" or "html" end

local function siteName(host) return (host:lower():gsub("^www%.", "")) end

--- The sites always loaded as text: { "example.com", ... }
function Config.textSites(values)
    local out = {}
    for site in (values.text_only_sites or ""):gmatch("[^%s,;]+") do
        table.insert(out, siteName(site:gsub("^%a+://", ""):gsub("/.*$", "")))
    end
    return out
end

--- Is this host one of them, or below one of them (m.example.com)?
function Config.isTextSite(values, host)
    host = "." .. siteName(host)
    for _, site in ipairs(Config.textSites(values)) do
        if host:sub(-#site - 1) == "." .. site then return true end
    end
    return false
end

--- Change one value and leave the rest of the file as it is. Creates the file if needed.
function Config.set(path, name, value)
    Config.complete(path)
    local text = readFile(path) or ""
    local done
    local out = {}
    for line, eol in text:gmatch("([^\r\n]*)(\r?\n?)") do
        local indent, found = line:match("^([\239\187\191%s]*)([%w_]+)%s*[=:]")
        if found and found:lower() == name then
            line = not done and indent .. name .. " = " .. value or nil
            done = true
        end
        if line then table.insert(out, line .. eol) end
    end
    text = table.concat(out)
    if not done then
        if text ~= "" and text:sub(-1) ~= "\n" then text = text .. "\n" end
        text = text .. name .. " = " .. value .. "\n"
    end
    return writeFile(path, text)
end

return Config
