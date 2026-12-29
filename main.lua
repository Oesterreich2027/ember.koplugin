--[[--
Ember: search the web and read pages in a window like the Wikipedia lookup.

Pages are fetched and reduced to their main text on the device, in a subprocess, so a
slow page can be cancelled with a tap and its memory is given back afterwards.

@module koplugin.webpopup
--]]

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Device = require("device")
local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local JSON = require("json")
local LuaSettings = require("luasettings")
local Menu = require("ui/widget/menu")
local NetworkMgr = require("ui/network/manager")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local SpinWidget = require("ui/widget/spinwidget")
local http = require("socket.http")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local ltn12 = require("ltn12")
local socket = require("socket")
local socketutil = require("socketutil")
local util = require("util")
local C = require("wp_util")
local Config = require("wp_config")
local Cookies = require("wp_cookies")
local Engine = require("wp_engine")
local Epub = require("wp_epub")
local Images = require("wp_images")
local Logo = require("wp_logo")
local Memory = require("wp_memory")
local Progress = require("wp_progress")
local Store = require("wp_store")
local Update = require("wp_update")
local WebWindow = require("wp_window")
local _ = require("gettext")
local ffiutil = require("ffi/util")
local T = ffiutil.template

local USER_AGENT = "Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0"
-- Wikipedia and its sister sites refuse programs that pose as a browser and ask for their name
local OWN_AGENT = "ember.koplugin (Ember, web browser for KOReader)"
local MAX_PAGE_BYTES = 4 * 1024 * 1024
local KEEP_IN_MEMORY = 1024 * 1024 -- bytes of pages kept for Back/Forward; others come from their copy on the disk
local MAX_HISTORY = 50
local MAX_SEARCHES = 30
local LINK_COPY_AGE = 30 * 60 -- a link to a page read this recently shows the copy kept of it

local WebPopup = WidgetContainer:extend{
    name = "ember", -- the folder's name; settings and gestures keep the old one, webpopup
    is_doc_only = false,
}

-- Shared by the file manager's and the reader's plugin instances:
-- entries = visited pages { req, res, text_page }, pos = the one shown,
-- home = closing goes back to the search box (not when it all began with text or a link in a book)
local session = { entries = {}, pos = 0, window = nil, home = false }

local settings
local function getSettings()
    if not settings then
        settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/webpopup.lua")
    end
    return settings
end

-- Cookies of the sites visited. Those with an expiry date are also saved.
local jar
local function getJar()
    if not jar then jar = Cookies.new(getSettings():readSetting("cookies")) end
    return jar
end

local function setJar(list)
    jar = Cookies.new(list)
    getSettings():saveSetting("cookies", jar:list(true))
    settings:flush()
end

-- The file for editing by hand; it holds the Brave key.
local function configPath()
    return DataStorage:getSettingsDir() .. "/webpopup_config.txt"
end

-- Earlier versions kept the key in webpopup.lua; it stays there if the file can't be written.
local function getBraveKey()
    return Config.read(configPath()).brave_api_key or getSettings():readSetting("brave_key")
end

local function setBraveKey(key)
    local ok, err = Config.set(configPath(), "brave_api_key", key)
    if ok and getSettings():readSetting("brave_key") then
        getSettings():delSetting("brave_key")
        settings:flush()
    end
    return ok, err
end

-- Change a setting in the file for editing by hand.
local function setOption(name, value)
    local ok, err = Config.set(configPath(), name, value)
    if not ok then UIManager:show(InfoMessage:new{ text = T(_("Can't write %1:\n%2"), configPath(), tostring(err)) }) end
end

local function bigPageMB()
    return Config.bigPage(Config.read(configPath())) / 1024 / 1024
end

-- The text box class for our dialogs: with the Kindle-style keyboard, or KOReader's own (nil).
local function inputClass()
    if getSettings():nilOrTrue("kindle_keyboard") and Device:isTouchDevice() then
        return require("wp_keyboard").InputText
    end
end

local function say(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
end

local function readConfig() return Config.read(configPath()) end

local function hostOf(url) return url:match("^%a+://([^/?#]+)") or url end

local function shorten(text, bytes)
    return #text > bytes and util.fixUtf8(text:sub(1, bytes), "") .. "…" or text
end

-- Pages kept for reopening: where, and under which name.
local function copyDir() return DataStorage:getDataDir() .. "/cache/ember" end

local function copyKey(url, mode)
    return table.concat({ url:gsub("#.*$", ""), mode or "article", mode ~= "text" and Config.imageSize(readConfig()) or 0 }, " ")
end

local function logFailure(what, problem, seconds, stage)
    if not what or not Config.logs(readConfig()) then return end
    Store.log(DataStorage:getSettingsDir() .. "/webpopup_log.txt", string.format("%s  after %d s%s  %s", problem, seconds,
        stage and stage:find("%S") and " (" .. stage .. ")" or "", what))
end

-- ---------------------------------------------------------------- integration

function WebPopup:onDispatcherRegisterActions()
    Dispatcher:registerAction("webpopup_search", {
        category = "none", event = "WebPopupSearch", title = _("Ember: search or go to address"), general = true })
    Dispatcher:registerAction("webpopup_reopen", {
        category = "none", event = "WebPopupReopen", title = _("Ember: reopen last page"), general = true })
    Dispatcher:registerAction("webpopup_later", {
        category = "none", event = "WebPopupLater", title = _("Ember: saved pages"), general = true })
    Dispatcher:registerAction("webpopup_news", {
        category = "none", event = "WebPopupNews", title = _("Ember: news"), general = true })
end

-- A note that something is loading, gone when it's done. If one is found at the start, the device
-- went down meanwhile, and the log should say so. Returns the function that removes it.
local function loadingNote() return DataStorage:getSettingsDir() .. "/webpopup_loading.txt" end

local function noteLoading(what)
    local f = what and Config.logs(readConfig()) and io.open(loadingNote(), "wb")
    if not f then return function() end end
    f:write(string.format("%s  %.0f MB free  %s", os.date("%Y-%m-%d %H:%M"), Memory.free() or 0, (what:gsub("[\r\n]", " "))))
    pcall(ffiutil.fsyncOpenedFile, f)
    f:close()
    return function() os.remove(loadingNote()) end
end

local note_checked = false
local function checkLoadingNote()
    if note_checked then return end
    note_checked = true
    local f = io.open(loadingNote(), "rb")
    if not f then return end
    local text = f:read("*a")
    f:close()
    os.remove(loadingNote())
    if text ~= "" and Config.logs(readConfig()) then
        Store.log(DataStorage:getSettingsDir() .. "/webpopup_log.txt", "STOPPED: KOReader or the device went down while loading this, begun " .. text)
    end
end

function WebPopup:init()
    self:onDispatcherRegisterActions()
    if not lfs.attributes(configPath(), "mode") then
        local ok, err = setBraveKey(getSettings():readSetting("brave_key") or "")
        if not ok then logger.warn("Ember: can't write", configPath(), err) end
    end
    Config.complete(configPath()) -- settings that are new in this version
    checkLoadingNote()
    Store.purge(copyDir(), Config.keepHours(readConfig()) * 3600)
    self.ui.menu:registerToMainMenu(self)
    if self.ui.highlight then
        self.ui.highlight:addToHighlightDialog("13_webpopup", function(this)
            return {
                text = _("Search web"),
                callback = function()
                    local text = util.cleanupSelectedText(this.selected_text.text)
                    this:onClose()
                    session.home = false
                    self:askEngine(text)
                end,
            }
        end)
    end
    if self.ui.link then
        self.ui.link:addToExternalLinkDialog("23_webpopup", function(this, link_url)
            return {
                text = _("Open in Ember"),
                callback = function()
                    UIManager:close(this.external_link_dialog)
                    session.home = false
                    self:openUrl(link_url)
                end,
                show_in_dialog_func = function(url)
                    return (url or link_url or ""):match("^https?://") ~= nil
                end,
            }
        end)
    end
end

function WebPopup:addToMainMenu(menu_items)
    menu_items.webpopup = {
        text = Logo.char .. " " .. _("Ember"),
        font_func = Logo.menuFace,
        sorting_hint = "tools",
        sub_item_table = {
            { text = _("Search or go to address…"), callback = function() self:onWebPopupSearch() end },
            {
                text = _("Reopen last page"),
                enabled_func = function() return session.pos > 0 end,
                callback = function() self:onWebPopupReopen() end,
            },
            { text = _("Saved Pages"), callback = function() self:onWebPopupLater() end },
            { text = _("News"), callback = function() self:onWebPopupNews() end },
            { text = _("Bookmarks"), callback = function() session.home = true; self:showList("bookmarks") end },
            { text = _("History"), callback = function() session.home = true; self:showList("history") end, separator = true },
            {
                text_func = function()
                    return getBraveKey() and _("Brave Search key: set") or _("Brave Search key: not set")
                end,
                callback = function(touchmenu_instance) self:askBraveKey(touchmenu_instance) end,
                keep_menu_open = true,
            },
            {
                text_func = function()
                    local size = Config.imageSize(Config.read(configPath()))
                    return size and T(_("Images in pages: up to %1 % of the screen"), size) or _("Images in pages: links only")
                end,
                sub_item_table = {
                    {
                        text = _("Links only"),
                        radio = true,
                        checked_func = function() return not Config.imageSize(Config.read(configPath())) end,
                        callback = function() setOption("show_images", "no") end,
                    },
                    {
                        text = _("Show images"),
                        radio = true,
                        checked_func = function() return Config.imageSize(Config.read(configPath())) ~= nil end,
                        callback = function() setOption("show_images", "yes") end,
                        separator = true,
                    },
                    {
                        text_func = function() return T(_("Largest size: %1 % of the screen"), Config.imagePercent(Config.read(configPath()))) end,
                        callback = function(touchmenu_instance) self:askImageSize(touchmenu_instance) end,
                        keep_menu_open = true,
                    },
                },
            },
            {
                text_func = function() return T(_("Ask before loading pages over %1 MB"), string.format("%.3g", bigPageMB())) end,
                callback = function(touchmenu_instance) self:askBigPageLimit(touchmenu_instance) end,
                keep_menu_open = true,
            },
            {
                text_func = function()
                    return Config.saveAs(readConfig()) == "epub" and _("Save pages as: EPUB book") or _("Save pages as: web page file")
                end,
                sub_item_table = {
                    {
                        text = _("Web page file (HTML)"),
                        radio = true,
                        checked_func = function() return Config.saveAs(readConfig()) == "html" end,
                        callback = function() setOption("save_as", "html") end,
                    },
                    {
                        text = _("EPUB book"),
                        radio = true,
                        checked_func = function() return Config.saveAs(readConfig()) == "epub" end,
                        callback = function() setOption("save_as", "epub") end,
                    },
                },
            },
            { text = _("More settings"), sub_item_table = self:moreSettings() },
            {
                text = _("Kindle-style keyboard"),
                checked_func = function() return getSettings():nilOrTrue("kindle_keyboard") end,
                callback = function()
                    getSettings():flipNilOrTrue("kindle_keyboard")
                    settings:flush()
                end,
            },
            {
                text = _("Clear cookies"),
                enabled_func = function() return #getJar():list() > 0 end,
                callback = function(touchmenu_instance)
                    setJar({})
                    UIManager:show(InfoMessage:new{ text = _("Cookies cleared."), timeout = 2 })
                    if touchmenu_instance then touchmenu_instance:updateItems() end
                end,
                keep_menu_open = true,
            },
        },
    }
end

function WebPopup:onWebPopupSearch()
    session.home = true
    self:askAddress()
    return true
end

function WebPopup:onWebPopupReopen()
    session.home = true
    if session.pos > 0 then self:showEntry(session.pos) else self:askAddress() end
    return true
end

function WebPopup:onWebPopupLater()
    session.home = true
    self:showLater()
    return true
end

function WebPopup:onWebPopupNews()
    session.home = true
    self:showNews()
    return true
end

local PLUGIN_DIR = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."
local function pluginVersion()
    local ok, meta = pcall(dofile, PLUGIN_DIR .. "/_meta.lua")
    return ok and type(meta) == "table" and meta.version or "0"
end

function WebPopup:moreSettings()
    -- a number from the settings file, with a picker
    local function numberItem(text, option, get, max, info, unit, after)
        return {
            text_func = function() return T(text, get(readConfig())) end,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                UIManager:show(SpinWidget:new{
                    title_text = text:gsub("%s*:?%s*%%1.*$", ""),
                    info_text = info,
                    value = get(readConfig()), value_min = 0, value_max = max, value_step = 1, value_hold_step = 6,
                    default_value = get({}),
                    unit = unit,
                    callback = function(spin)
                        setOption(option, tostring(spin.value))
                        if after then after(spin.value) end
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end,
                })
            end,
        }
    end
    return {
        numberItem(_("Bookmarks in the search box: %1"), "start_bookmarks", Config.startBookmarks, 6,
            _("How many of your bookmarks are buttons in the search box.")),
        numberItem(_("Keep pages for reopening: %1 hours"), "keep_pages_hours", Config.keepHours, 72,
            _("Pages you have read open from the history without loading again. 0 keeps none."), "h",
            function(hours) Store.purge(copyDir(), hours * 3600); if hours == 0 then Store.clear(copyDir()) end end),
        {
            text = _("Sites always loaded as text only"),
            keep_menu_open = true,
            callback = function() self:showTextSites() end,
        },
        {
            text = _("Log pages that fail"),
            checked_func = function() return Config.logs(readConfig()) end,
            callback = function() setOption("log_failures", Config.logs(readConfig()) and "no" or "yes") end,
            separator = true,
        },
        {
            text = T(_("Check for updates (this is %1)"), pluginVersion()),
            enabled_func = function() return Update.REPO ~= "" end,
            callback = function() self:checkForUpdate() end,
        },
    }
end

-- ----------------------------------------------------------------- networking

local function isWikimedia(host)
    host = "." .. host:lower():gsub(":%d+$", "")
    for _, name in ipairs({ "wikipedia", "wikimedia", "wiktionary", "wikisource", "wikibooks", "wikiquote", "wikivoyage", "wikinews" }) do
        if host:find("%." .. name .. "%.org$") then return true end
    end
    return false
end

-- Set in the subprocess only: tells the progress window how far we are.
local report
local function reportBytes(size)
    -- the full size is seldom known, so the bar only approaches the end of this part
    report(0.1 + 0.5 * size / (size + 300 * 1024),
        size < 1024 * 1024 and string.format("%d KB received", size / 1024) or string.format("%.1f MB received", size / 1024 / 1024))
end

local function looksLikePage(chunks)
    local start = table.concat(chunks, "", 1, math.min(5, #chunks)):sub(1, 4000):lower()
    return start:find("<!doctype html", 1, true) ~= nil or start:find("<html", 1, true) ~= nil
end

-- GET with manual redirects, so the final address is known. Runs in the subprocess.
-- file: write there instead of returning the body.
-- limits, all optional: bytes; block and total, both in seconds; ask = from how many bytes on a web
-- page is so big that the user has to choose; quiet = don't report progress;
-- post = send this form (its fields, encoded) instead of just asking for the page;
-- secure = insist on a valid certificate (for updates), and send no cookies.
local function fetch(url, extra_headers, file, limits)
    -- typed or sloppy addresses: encode spaces and non-ASCII characters
    url = url:gsub("[%s\128-\255]", function(ch) return string.format("%%%02X", ch:byte()) end)
    local post = limits and limits.post
    for _hop = 1, 8 do
        local host = url:match("^https?://([^/?#]+)") or ""
        local headers = {
            ["User-Agent"] = (isWikimedia(host) or limits and limits.secure) and OWN_AGENT or USER_AGENT,
            ["Accept"] = "text/html,application/xhtml+xml,*/*;q=0.8",
            ["Accept-Language"] = (G_reader_settings:readSetting("language") or "en"):gsub("_", "-"):gsub("^C$", "en") .. ",en;q=0.8",
            ["Cookie"] = not (limits and limits.secure) and getJar():header(url) or nil,
        }
        for k, v in pairs(extra_headers or {}) do headers[k] = v end
        if post then headers["Content-Length"] = tostring(#post) end
        local chunks, size, too_large = {}, 0, false
        local quiet = not report or limits and limits.quiet
        if not quiet then report(0.05, "Connecting to " .. host) end
        local fh
        if file then
            fh = io.open(file, "wb")
            if not fh then return nil, "Can't write " .. file end
            socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, 600)
        elseif limits and limits.block then
            socketutil:set_timeout(limits.block, limits.total)
        else
            socketutil:set_timeout(socketutil.LARGE_BLOCK_TIMEOUT, 60)
        end
        if limits and limits.secure and not url:match("^https://") then return nil, "Not a secure address." end
        local inner = fh and socketutil.file_sink(fh) or socketutil.table_sink(chunks)
        local code, resp, status = socket.skip(1, http.request{
            url = (url:gsub("#.*$", "")),
            method = post and "POST" or "GET",
            source = post and ltn12.source.string(post) or nil,
            headers = headers,
            redirect = false,
            create = limits and limits.secure and Update.secureSocket("data/ca-bundle.crt") or nil,
            sink = function(chunk, err)
                if chunk then
                    size = size + #chunk
                    if not quiet then reportBytes(size) end
                    if not file and (size > (limits and limits.bytes or MAX_PAGE_BYTES)
                        or limits and limits.ask and size > limits.ask and looksLikePage(chunks)) then
                        too_large = true
                        return nil, "too large"
                    end
                end
                return inner(chunk, err)
            end,
        })
        socketutil:reset_timeout()
        if fh and io.type(fh) == "file" then fh:close() end
        if too_large then
            if (chunks[1] or ""):sub(1, 5) == "%PDF-" then return "", { url = url, content_type = "application/pdf" } end
            if limits and limits.ask and looksLikePage(chunks) then
                return nil, { too_big = true, url = url, can_load = limits.ask < MAX_PAGE_BYTES }
            end
            return nil, "This page is too large."
        end
        if not resp then
            logger.warn("Ember: network error", url, code, status)
            return nil, "Connection failed: " .. tostring(status or code)
        end
        if not (limits and limits.secure) then getJar():receive(resp["set-cookie"], url) end
        if (code == 301 or code == 302 or code == 303 or code == 307 or code == 308) and resp.location then
            local target = C.absolutize(resp.location, url)
            if not target:match("^https?://") then return nil, "Unsupported redirect." end
            if post then post, extra_headers = nil, nil end -- like browsers: the answer is fetched normally
            -- don't hand an API key to another site
            if target:match("^https?://([^/?#]+)") ~= host then extra_headers = nil end
            url = target:gsub("[%s\128-\255]", function(ch) return string.format("%%%02X", ch:byte()) end)
        elseif code == 200 then
            return file and true or table.concat(chunks), { url = url, content_type = resp["content-type"] }
        elseif code == 202 or code == 403 or code == 429 or code == 503 then
            return nil, "The site refused the request (HTTP " .. code .. ")."
        elseif code == 404 or code == 410 then
            return nil, "Page not found (HTTP " .. code .. ")."
        else
            return nil, "HTTP error " .. tostring(code) .. "."
        end
    end
    return nil, "Too many redirects."
end
WebPopup.fetch = fetch

-- Run task() in a subprocess behind a "tap to cancel" message; then on_done(result), on success only.
-- task returns one table, or nil and an error message, which is shown (or given to on_error
-- with true after it when the subprocess died). what: named in the log if it fails.
function WebPopup:inBackground(message, task, on_done, on_cancel, on_error, what)
    NetworkMgr:runWhenOnline(function()
        Trapper:wrap(function()
            getJar().changed = false
            local window = Progress:new{ message = message, hint = _("(tap to cancel)"), file = os.tmpname() }
            UIManager:show(window)
            UIManager:forceRePaint()
            local start = os.time()
            local function log(problem) logFailure(what, problem, os.time() - start, window and window.status) end
            collectgarbage() -- the subprocess starts with a copy of our memory, rubbish included
            collectgarbage()
            local running = noteLoading(what)
            local completed, res = Trapper:dismissableRunInSubprocess(function()
                report = Progress.reporter(window.file, socket.gettime)
                Images.tmp = window.file .. ".jpg"
                local ok, result, err = Memory.guarded(task)
                if not ok then
                    result = tostring(result)
                    local no_memory = result:find("not enough memory", 1, true) ~= nil
                    result = { error = no_memory and "Not enough free memory." or result, no_memory = no_memory }
                    collectgarbage()
                end
                result = result or { error = err or "Unknown error." }
                -- this process has its own copy of the jar: hand new cookies back
                if getJar().changed then result.cookies = getJar():list() end
                return result
            end, window)
            window.dismiss_callback = function() end
            if not completed then
                if os.time() - start >= 10 then log("cancelled") end
            elseif type(res) ~= "table" then
                log("DIED, out of memory perhaps")
            elseif res.error then
                log(res.error)
            elseif os.time() - start >= 30 then
                log("slow")
            end
            if completed and type(res) == "table" and res.html then
                -- done here, in the main process: it can't be cancelled, but at least it's announced
                window.hint = ""
                window:set(1, _("Laying out the page"))
                UIManager:forceRePaint()
            else
                UIManager:close(window)
                window = nil
            end
            if not completed then
                running()
                if on_cancel then on_cancel() end
                return
            end
            -- the subprocess died, out of memory perhaps
            if type(res) ~= "table" or res.no_memory then
                running()
                return (on_error or say)(_("Loading failed: not enough free memory, probably."), true)
            end
            if res.cookies then
                setJar(res.cookies)
                res.cookies = nil
            end
            if res.error then running(); return (on_error or say)(res.error) end
            on_done(res)
            running()
            if window then UIManager:close(window) end
        end)
    end)
end

-- -------------------------------------------------------------------- updates

function WebPopup:checkForUpdate()
    self:inBackground(_("Looking for a new version of Ember"), function()
        local body, err = fetch(Update.address(), { ["Accept"] = "application/vnd.github+json" }, nil, { secure = true, block = 15, total = 30 })
        if not body then return nil, err end
        local ok, data = pcall(JSON.decode, body)
        return Update.parse(ok and data)
    end, function(info)
        if not Update.newer(info.version, pluginVersion()) then
            return say(T(_("Ember %1 is the newest version."), pluginVersion()), 4)
        end
        local notes = C.trim(info.notes:gsub("\r", ""))
        if #notes > 600 then notes = util.fixUtf8(notes:sub(1, 600), "") .. "…" end
        UIManager:show(ConfirmBox:new{
            text = T(_("Ember %1 is available (%2 KB). You have %3."), info.version, math.ceil(info.size / 1024), pluginVersion())
                .. (notes ~= "" and "\n\n" .. notes or ""),
            ok_text = _("Update"),
            ok_callback = function() self:installUpdate(info) end,
        })
    end, nil, function(err) say(T(_("Looking for updates failed:\n%1"), err)) end)
end

function WebPopup:installUpdate(info)
    local staged, old = PLUGIN_DIR .. ".new", PLUGIN_DIR .. ".old"
    local zip = DataStorage:getDataDir() .. "/cache/ember-update.zip"
    local function clean()
        os.remove(zip)
        if lfs.attributes(staged, "mode") == "directory" then ffiutil.purgeDir(staged) end
    end
    local function failed(err) clean(); say(T(_("The update failed, nothing was changed:\n%1"), err)) end
    clean()
    self:inBackground(T(_("Loading Ember %1"), info.version), function()
        local ok, err = fetch(info.url, { ["Accept"] = "application/octet-stream" }, zip, { secure = true })
        if not ok then return nil, err end
        report(0.9, "Checking the files")
        ok, err = Update.unpack(zip, info, staged, {
            read = function(path) local f = io.open(path, "rb"); local data = f and f:read("*a"); if f then f:close() end; return data end,
            sha256 = require("ffi/sha2").sha256,
            unzip = function(path)
                local archive = require("ffi/archiver").Reader:new()
                if not archive:open(path) then return nil, archive.err end
                local entries, files = {}, {}
                for entry in archive:iterate() do table.insert(entries, entry) end
                for _i, entry in ipairs(entries) do
                    if entry.mode == "file" then
                        local data = entry.size == 0 and "" or archive:extractToMemory(entry.index)
                        if not data then return nil, archive.err end
                        table.insert(files, { path = entry.path, data = data })
                    elseif entry.mode ~= "directory" then
                        return nil, "Unexpected entry: " .. entry.path
                    end
                end
                archive:close()
                return files
            end,
            mkdir = lfs.mkdir,
            write = function(path, data)
                local f = io.open(path, "wb")
                if not f then return false end
                local written = f:write(data)
                pcall(ffiutil.fsyncOpenedFile, f)
                return f:close() and written and lfs.attributes(path, "size") == #data
            end,
        })
        return ok and { done = true } or nil, err
    end, function()
        if lfs.attributes(old, "mode") == "directory" then ffiutil.purgeDir(old) end
        local ok, err = Update.swap(PLUGIN_DIR, staged, old)
        if not ok then return failed(err) end
        os.remove(zip)
        UIManager:askForRestart(T(_("Ember %1 is installed. It starts working when KOReader restarts."), info.version))
    end, clean, failed)
end

-- ------------------------------------------------------------------- browsing

-- Something was closed: back to the search box, unless a page is still open below.
function WebPopup:goHome(text)
    if session.home and not session.window then self:askAddress(text) end
end

function WebPopup:loadRequest(req, on_done, on_error, without_images)
    local message, task, load_image
    if req.kind == "search" then
        local env = {
            fetch = fetch,
            decode = JSON.decode,
            brave_key = getBraveKey(),
            lang = (G_reader_settings:readSetting("language") or "en"):match("^(%l%l)") or "en",
        }
        message = T(_("Searching %1 for:\n%2"), Engine.name(req.engine), req.query)
        task = function() return Engine.search(req.query, req.offset, env, req.engine, req.form) end
    elseif req.kind == "feeds" then
        local feeds = self:getList("feeds")
        message = _("Loading the headlines")
        task = function()
            return Engine.loadFeeds(feeds, function(url) return fetch(url, nil, nil, { block = 10, total = 20, quiet = true }) end, report)
        end
    else
        message = T(_("Loading:\n%1"), #req.url > 120 and req.url:sub(1, 120) .. "…" or req.url)
        local percent = not without_images and Config.imageSize(Config.read(configPath()))
        if percent then
            load_image = Images.loader{ fetch = fetch, color = Device:hasColorScreen(),
                max_w = WebWindow.getPageTextWidth(), max_h = math.floor(Device.screen:getHeight() * percent / 100) }
        end
        task = function()
            local limits = req.mode == "text" and { block = 45, total = 90 }
                or { ask = req.big and MAX_PAGE_BYTES or Config.bigPage(Config.read(configPath())) }
            return Engine.load(req.url, req.mode, function(url, headers)
                headers = headers or {}
                headers["Referer"] = req.referer
                return fetch(url, headers, nil, limits)
            end, load_image, report)
        end
    end
    self:inBackground(message, task, on_done, function() self:goHome(req.query or req.url) end, function(err, died)
        if died and load_image then -- an image may have been too much: the page is worth more
            return UIManager:nextTick(function() self:loadRequest(req, on_done, on_error, true) end)
        end
        if died and req.kind == "page" and req.mode ~= "text" then
            return on_done({ too_big = true, no_memory = true, url = req.url })
        end
        if on_error then return on_error(err) end
        self:goHome(req.query or req.url)
        say(err)
    end, req.url or req.engine or req.kind)
end

-- Sites the user always wants as text only.
local function chooseMode(req)
    if req.kind == "page" and not req.mode and not Engine.docExtension(req.url)
        and Config.isTextSite(readConfig(), hostOf(req.url)) then
        req.mode, req.auto_text = "text", true
    end
end

function WebPopup:keepCopy(req, res)
    if req.kind ~= "page" or res.mode == "feed" or not res.html or res.copy_time then return end
    local hours = Config.keepHours(readConfig())
    if hours == 0 then return end
    util.makePath(copyDir())
    Store.save(copyDir(), copyKey(res.url, req.mode), res)
    Store.purge(copyDir(), hours * 3600)
end

-- max_age in seconds; never older than the setting allows
function WebPopup:getCopy(req, max_age)
    if req.kind ~= "page" then return nil end
    return Store.load(copyDir(), copyKey(req.url, req.mode), math.min(max_age, Config.keepHours(readConfig()) * 3600))
end

-- Load something new and put it after the current entry (or in its place).
-- req.copy_age: a copy kept of the page is good enough if it isn't older than this many seconds.
function WebPopup:go(req, replace)
    local copy_age = req.copy_age
    req.copy_age = nil -- reloading really loads
    chooseMode(req)
    local function done(res)
        if res.document then return self:offerDocument(res) end
        if res.too_big then return self:askBigPage(req, res, replace) end
        if res.image then return self:showImage(res) end
        self:rememberTextPage()
        if replace and session.pos > 0 then
            session.entries[session.pos] = { req = req, res = res }
        else
            for i = #session.entries, session.pos + 1, -1 do session.entries[i] = nil end
            table.insert(session.entries, { req = req, res = res })
            if #session.entries > MAX_HISTORY then table.remove(session.entries, 1) end
            session.pos = #session.entries
        end
        -- a search engine's link may stop working later: remember where it led
        if req.referer and res.url then req.url, req.referer = res.url, nil end
        if req.kind == "page" then self:addToList("history", res.title, res.url) end
        self:keepCopy(req, res)
        self:showEntry(session.pos)
    end
    local copy = copy_age and self:getCopy(req, copy_age)
    if copy then return done(copy) end
    local on_error
    if req.kind == "search" and not req.offset then
        on_error = function(err) -- back to the words, to try another search engine
            self:askAddress(req.query)
            say(err)
        end
    elseif req.auto_text then
        on_error = function(err)
            UIManager:show(ConfirmBox:new{
                text = T(_("%1\n\nLoad the page itself instead?"), err),
                ok_text = _("Load"),
                ok_callback = function() self:go({ kind = "page", url = req.url, mode = "article" }, replace) end,
                cancel_callback = function() self:goHome(req.url) end,
            })
        end
    end
    self:loadRequest(req, done, on_error)
end

-- engine: an id from Engine.ENGINES; without one, the engine used last
function WebPopup:search(query, engine)
    query = query and C.trim(query) or ""
    if query == "" then return end
    self:rememberSearch(query)
    if engine then
        getSettings():saveSetting("engine", engine)
        settings:flush()
    end
    self:go({ kind = "search", query = query, engine = engine or getSettings():readSetting("engine") or Engine.ENGINES[1].id })
end

-- A page too big to load without asking. Cancel leaves everything as it was.
-- load: function(request), if not to show it.
function WebPopup:askBigPage(req, res, replace, load_it)
    local dialog
    local function item(label, callback)
        return { { text = label, callback = function() UIManager:close(dialog); callback() end } }
    end
    local function load(mode, big)
        local new = { kind = "page", url = res.url, mode = mode, big = big }
        if load_it then load_it(new) else self:go(new, replace) end
    end
    local buttons = {
        item(_("Text only, by Jina AI"), function() load("text") end),
        item(_("Always text only for this site"), function()
            self:setTextSite(hostOf(res.url), true)
            load("text")
        end),
    }
    if res.can_load then table.insert(buttons, item(_("Load it anyway"), function() load(req.mode, true) end)) end
    table.insert(buttons, item(_("Cancel"), function() self:goHome(req.url) end))
    local limit = res.can_load and bigPageMB() or MAX_PAGE_BYTES / 1024 / 1024
    dialog = ButtonDialog:new{
        title = T(res.no_memory and _("There is too little free memory for this page.")
                or res.can_load and _("This page is big: more than %1 MB. It may load slowly or not at all.")
                or _("This page is too big for this device: more than %1 MB."), string.format("%.3g", limit))
            .. "\n\n" .. _("Jina AI Reader, an outside service, can fetch it and send back only the text. Ember will only send the page's address for processing."),
        buttons = buttons,
        tap_close_callback = function() self:goHome(req.url) end,
    }
    UIManager:show(dialog)
end

-- from: the address of the page the link was on
-- copy_age: see go()
function WebPopup:openUrl(url, mode, from, copy_age)
    if not url:match("^https?://") then return say(T(_("This link can't be opened here:\n%1"), url)) end
    self:go({ kind = "page", url = url, mode = mode, referer = from and Engine.referer(url, from), copy_age = copy_age })
end

function WebPopup:rememberTextPage()
    local entry = session.entries[session.pos]
    if session.window and entry then entry.text_page = session.window:getTextPage() end
end

function WebPopup:move(step)
    local target = session.pos + step
    if not session.entries[target] then return end
    self:rememberTextPage()
    self:showEntry(target)
end

function WebPopup:showEntry(index)
    local entry = session.entries[index]
    if not entry.res then -- its text was dropped to save memory
        entry.res = self:getCopy(entry.req, 72 * 3600)
    end
    if not entry.res then
        return self:loadRequest(entry.req, function(res)
            if not res.html then return say(_("Loading failed.")) end
            entry.res = res
            self:showEntry(index)
        end)
    end
    session.pos = index
    -- the nearest pages stay, as far as they fit
    local kept = 0
    for distance = 0, #session.entries do
        for i = index - distance, index + distance, math.max(1, 2 * distance) do
            local e = session.entries[i]
            if e and e.res then
                kept = kept + #(e.res.html or "")
                if distance > 0 and kept > KEEP_IN_MEMORY then e.res = nil end
            end
        end
    end

    local res = entry.res
    local is_search = entry.req.kind == "search"
    local is_feed = res.mode == "feed"
    local html = res.html
    if res.copy_time and os.time() - res.copy_time > 5 * 60 then
        html = '<p class="note">' .. T(_("As it was on %1. The menu's Reload gets it anew."), os.date("%d.%m. %H:%M", res.copy_time)) .. "</p>" .. html
    end
    if res.truncated then
        html = html .. '<p class="note">' .. _("This page is very long; the rest is not shown.") .. "</p>"
    end

    local buttons = { {
        { text = "◁ " .. _("Back"), enabled = index > 1, callback = function() self:move(-1) end },
        { text = _("Search"), callback = function() self:askAddress() end },
        is_search
            and { text = _("More results"), enabled = res.next_offset ~= nil, callback = function()
                self:go({ kind = "search", query = entry.req.query, offset = res.next_offset, engine = res.engine, form = res.next_form })
            end }
            or is_feed and { text = _("Reload"), callback = function() self:go(entry.req, true) end }
            or { text = _("Save"), callback = function() self:savePage(res) end },
        { text = _("Close"), callback = function() session.window:onClose() end },
    } }

    -- the old page goes first: both together would need twice the memory
    if session.window then
        session.window.replaced = true
        UIManager:close(session.window)
        session.window = nil
    end
    session.window = WebWindow:new{
        title = res.site,
        headline = res.title,
        long_headline_html = not is_search and not is_feed and "<h2>" .. C.escapeHtml(res.title) .. "</h2>" or nil,
        html = html,
        buttons = buttons,
        large = not is_search,
        font_size = self:fontSize(),
        start_page = entry.text_page,
        on_link = function(url) self:openUrl(url, nil, res.url, LINK_COPY_AGE) end,
        on_link_hold = function(url, word) self:showLinkMenu(url, word, res) end,
        on_edit = function() self:askAddress(is_search and entry.req.query or res.url or "") end,
        on_menu = function() self:showPageMenu(entry) end,
        on_text = function(text) self:showTextMenu(text) end,
        on_close = function()
            self:rememberTextPage()
            session.window = nil
            UIManager:nextTick(function() self:goHome() end)
        end,
    }
    UIManager:show(session.window)
end

-- The window belongs to the screen it was opened from; don't keep a dead one around.
function WebPopup:onCloseWidget()
    session.home = false
    if session.window then session.window:onClose() end
end

-- -------------------------------------------------------------------- dialogs

-- Buttons, three in a row, one for each search engine.
local function engineRows(callback)
    local rows = {}
    for i, eng in ipairs(Engine.ENGINES) do
        if i % 3 == 1 then table.insert(rows, {}) end
        table.insert(rows[#rows], { text = eng.name, callback = function() callback(eng.id) end })
    end
    return rows
end

-- Selected text: which search engine?
function WebPopup:askEngine(text)
    text = C.trim(text or "")
    if text == "" then return end
    local dialog
    dialog = ButtonDialog:new{
        title = T(_("Search the web for:\n%1"), #text > 200 and util.fixUtf8(text:sub(1, 200), "") .. "…" or text),
        title_align = "center",
        buttons = engineRows(function(engine)
            UIManager:close(dialog)
            self:search(text, engine)
        end),
    }
    UIManager:show(dialog)
end

-- The search box, with the logo
local SearchDialog = InputDialog:extend{}

function SearchDialog:init()
    InputDialog.init(self)
    Logo.add(self.title_bar)
end

-- The search history: words only, newest first, each search once.
function WebPopup:rememberSearch(query)
    local list = self:getList("searches")
    for i = #list, 1, -1 do if list[i] == query then table.remove(list, i) end end
    table.insert(list, 1, query)
    for i = #list, MAX_SEARCHES + 1, -1 do list[i] = nil end
    self:saveList("searches", list)
end

function WebPopup:showSearches()
    self:showMenu{
        title = _("Previous searches"),
        subtitle = _("Tap to edit, long-press to delete"),
        items = function()
            local out = {}
            for _i, query in ipairs(self:getList("searches")) do table.insert(out, { text = query, query = query }) end
            if #out > 0 then table.insert(out, { text = _("Delete all…"), all = true }) end
            return out
        end,
        on_select = function(item)
            if not item.all then return self:askAddress(item.query) end
            UIManager:show(ConfirmBox:new{
                text = _("Delete all previous searches?"),
                ok_text = _("Delete"),
                ok_callback = function() self:saveList("searches", {}); self:askAddress() end,
                cancel_callback = function() self:askAddress() end,
            })
        end,
        on_hold = function(item, refresh)
            if item.all then return end
            local list = self:getList("searches")
            for i = #list, 1, -1 do if list[i] == item.query then table.remove(list, i) end end
            self:saveList("searches", list)
            refresh()
        end,
        on_close = function() self:askAddress() end,
    }
end

-- The row under the text field that steps through them. get_dialog: function giving the search box.
-- What was typed before stepping back is kept, one step below the newest search.
function WebPopup:searchesRow(text, get_dialog)
    local list = self:getList("searches")
    if #list == 0 then return nil end
    local pos, draft = list[1] == text and 1 or 0, list[1] == text and "" or text or ""
    local function label()
        return pos == 0 and _("Previous searches") or T(_("Search %1 of %2"), pos, #list)
    end
    local function step(by)
        local dialog, target = get_dialog(), pos + by
        if target < 0 or target > #list then return end
        if pos == 0 then draft = dialog:getInputText() end
        pos = target
        local words = pos == 0 and draft or list[pos]
        -- the cursor goes to the end, but to the start (true) of long ones, which would only show their last line
        dialog:setInputText(words, nil, #words > 35)
        local middle = dialog.button_table:getButtonById("searches")
        middle:setText(label(), middle.width)
        UIManager:setDirty(dialog, "ui")
    end
    local width = Device.screen:scaleBySize(90)
    return {
        { text = "▲", width = width, enabled_func = function() return pos < #list end, callback = function() step(1) end },
        { text = label(), id = "searches", font_bold = false, callback = function()
            UIManager:close(get_dialog())
            self:showSearches()
        end },
        { text = "▼", width = width, enabled_func = function() return pos > 0 end, callback = function() step(-1) end },
    }
end

function WebPopup:askAddress(text)
    local dialog
    local function button(label, callback, extra)
        local b = { text = label, callback = callback }
        for k, v in pairs(extra or {}) do b[k] = v end
        return b
    end
    local buttons = engineRows(function(engine)
        local query = C.trim(dialog:getInputText())
        if query == "" then return end
        UIManager:close(dialog)
        self:search(query, engine)
    end)
    local searches = self:searchesRow(text, function() return dialog end)
    if searches then table.insert(buttons, 1, searches) end
    table.insert(buttons, {
        button(_("Bookmarks"), function() UIManager:close(dialog); self:showList("bookmarks") end),
        button(_("History"), function() UIManager:close(dialog); self:showList("history") end),
        button(_("Saved Pages"), function() UIManager:close(dialog); self:showLater() end),
        button(_("News"), function() UIManager:close(dialog); self:showNews() end),
    })
    table.insert(buttons, {
        -- over a page it only leads back to that page
        button(session.window and _("Cancel") or _("Quit"), function() UIManager:close(dialog) end, { id = "close" }),
        -- an address is opened, words go to the search engine used last
        button(_("Go"), function()
            local req = Engine.parseInput(dialog:getInputText())
            if not req then return end
            UIManager:close(dialog)
            if req.kind == "search" then self:search(req.query) else self:go(req) end
        end, { is_enter_default = true }),
    })
    -- the first bookmarks, as far as they fit above the keyboard
    local screen = Device.screen
    local room = math.floor((screen:getHeight() * 0.68 - screen:scaleBySize(searches and 376 or 330)) / screen:scaleBySize(46))
    local bookmarks = self:getList("bookmarks")
    for i = 1, math.min(#bookmarks, Config.startBookmarks(readConfig()), math.max(0, room) * 2) do
        local bookmark = bookmarks[i]
        if i % 2 == 1 then table.insert(buttons, {}) end
        table.insert(buttons[#buttons], button("★ " .. shorten(bookmark.title, 40), function()
            UIManager:close(dialog)
            self:openUrl(bookmark.url)
        end, { font_bold = false }))
    end
    dialog = SearchDialog:new{
        title = _("Ember"),
        description = _("Search the web or enter an address"),
        input = text or "",
        inputtext_class = inputClass(),
        buttons = buttons,
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function WebPopup:fontSize()
    return getSettings():readSetting("font_size") or G_reader_settings:readSetting("dict_font_size") or 20
end

function WebPopup:changeFontSize(delta)
    local size = math.max(10, math.min(40, self:fontSize() + delta))
    getSettings():saveSetting("font_size", size)
    settings:flush()
    -- the text pages differ now: go back to about the same place
    local box = session.window.text_widget.htmlbox_widget
    local ratio = (box.page_number - 1) / box.page_count
    self:showEntry(session.pos)
    session.window.text_widget:scrollToRatio(ratio)
end

function WebPopup:showPageMenu(entry)
    local dialog
    local res = entry.res
    local function item(label, callback, enabled)
        return { text = label, enabled = enabled ~= false, callback = function() UIManager:close(dialog); callback() end }
    end
    local rows = {
        { item(_("Forward") .. " ▷", function() self:move(1) end, session.entries[session.pos + 1] ~= nil),
          item(_("Reload"), function() self:go(entry.req, true) end) },
    }
    local feed = res.feeds and res.feeds[1]
    local function followItem()
        local followed = feed and self:isListed("feeds", feed.url)
        return item(followed and _("Unfollow news") or _("Follow news"), function()
            if followed then
                self:removeFromList("feeds", feed.url)
                say(_("No longer followed."), 2)
            else
                self:follow(feed.url, res.mode == "feed" and feed.title or nil)
            end
        end, feed ~= nil)
    end
    if res.mode == "feed" then
        if feed then table.insert(rows, { followItem() }) end
    elseif entry.req.kind == "page" then
        local full, host = res.mode == "full", hostOf(res.url)
        local always = Config.isTextSite(readConfig(), host)
        local shown = Config.imageSize(readConfig())
        table.insert(rows, {
            item(full and _("Main text only") or _("Whole page"), function()
                self:go({ kind = "page", url = res.url, mode = full and "article" or "full", big = entry.req.big }, true)
            end),
            item(self:isBookmarked(res.url) and _("Remove bookmark") or _("Add bookmark"), function()
                self:toggleBookmark(res.title, res.url)
            end),
        })
        table.insert(rows, {
            item(shown and _("Images as links") or _("Show images"), function()
                setOption("show_images", shown and "no" or "yes")
                self:go({ kind = "page", url = res.url, mode = res.mode, big = entry.req.big }, true)
            end),
            item(_("Text only, by Jina AI"), function()
                self:go({ kind = "page", url = res.url, mode = "text" }, true)
            end, res.mode ~= "text"),
        })
        table.insert(rows, {
            item(always and _("Not always text only") or _("Site always text only"), function() self:askTextSite(host, not always, res.url) end),
            followItem(),
        })
        table.insert(rows, {
            item(_("Contents"), function() self:showContents() end),
            item(_("Find in page"), function() self:askFind(res) end),
        })
    end
    if entry.req.kind ~= "page" or res.mode == "feed" then
        table.insert(rows, { item(_("Find in page"), function() self:askFind(res) end) })
    end
    table.insert(rows, { item(_("Smaller text"), function() self:changeFontSize(-2) end),
          item(_("Larger text"), function() self:changeFontSize(2) end) })
    table.insert(rows, { item(_("Bookmarks"), function() self:showList("bookmarks") end),
          item(_("History"), function() self:showList("history") end) })
    table.insert(rows, { item(_("Saved Pages"), function() self:showLater() end),
          item(_("News"), function() self:showNews() end) })
    dialog = ButtonDialog:new{ title = res.url or res.title, title_align = "center", buttons = rows }
    UIManager:show(dialog)
end

function WebPopup:showTextMenu(text)
    text = util.cleanupSelectedText(text)
    if text == "" then return end
    local dialog
    local function item(label, callback)
        return { text = label, callback = function() UIManager:close(dialog); callback() end }
    end
    dialog = ButtonDialog:new{
        title = #text > 200 and util.fixUtf8(text:sub(1, 200), "") .. "…" or text,
        buttons = {
            { item(_("Dictionary"), function() self.ui:handleEvent(Event:new("LookupWord", text)) end),
              item(_("Wikipedia"), function() self.ui:handleEvent(Event:new("LookupWikipedia", text)) end) },
            { item(_("Search web"), function() self:askEngine(text) end) },
        },
    }
    UIManager:show(dialog)
end

-- A link was long-pressed on a page (from).
function WebPopup:showLinkMenu(url, word, from)
    local dialog
    local function item(label, callback)
        return { text = label, callback = function() UIManager:close(dialog); callback() end }
    end
    local title = url
    for href, text in from.html:gmatch('<a href="([^"]*)"[^>]*>(.-)</a>') do
        if C.decodeEntities(href) == url and C.plainText(text) ~= "" then title = C.plainText(text); break end
    end
    word = util.cleanupSelectedText(word)
    local rows = {
        { item(_("Open"), function() self:openUrl(url, nil, from.url, LINK_COPY_AGE) end),
          item(_("Save for later"), function() self:saveLink({ kind = "page", url = url, referer = from.url and Engine.referer(url, from.url) }) end) },
        { item(self:isBookmarked(url) and _("Remove bookmark") or _("Add bookmark"), function() self:toggleBookmark(title, url) end) },
    }
    if word ~= "" then
        table.insert(rows, { item(T(_("Look up “%1”…"), shorten(word, 30)), function() self:showTextMenu(word) end) })
    end
    dialog = ButtonDialog:new{ title = shorten(title, 160) .. (title ~= url and "\n" .. shorten(url, 120) or ""), title_align = "center", buttons = rows }
    UIManager:show(dialog)
end

-- ----------------------------------------------- finding and contents of a page

function WebPopup:askFind(res)
    local window = session.window
    if not window then return end
    local dialog
    local function find(step)
        local text = session.find
        -- quick answer: looking through all pages takes a while
        if not text:find("[%s\128-\255]") and not C.plainText(res.html):lower():find(text:lower(), 1, true) then return false end
        local info = InfoMessage:new{ text = _("Searching…") }
        UIManager:show(info)
        UIManager:forceRePaint()
        local ok, page = pcall(window.find, window, text, step)
        UIManager:close(info)
        if not ok then logger.warn("Ember: finding failed:", page) end
        return ok and page or false
    end
    local function start()
        local text = C.trim(dialog:getInputText())
        if text == "" then return end
        UIManager:close(dialog)
        session.find = text
        if not find(0) then return say(T(_("“%1” isn't on this page."), text)) end
        window:setButtons({ {
            { text = "◁ " .. _("Previous"), callback = function() find(-1) end },
            { text = _("Next") .. " ▷", callback = function() find(1) end },
            { text = _("Done"), callback = function()
                window:setButtons(window.buttons)
                window:showTextPage(window:getTextPage())
            end },
        } })
    end
    dialog = InputDialog:new{
        title = _("Find in page"),
        input = session.find or "",
        inputtext_class = inputClass(),
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Find"), is_enter_default = true, callback = start },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function WebPopup:showContents()
    local window = session.window
    local items = {}
    for _i, entry in ipairs(window and window:getContents() or {}) do
        table.insert(items, { text = ("   "):rep(entry.depth - 1) .. C.trim(entry.title), mandatory = entry.page, page = entry.page })
    end
    if #items == 0 then return say(_("This page has no headings.")) end
    self:showMenu{
        title = _("Contents"),
        items = function() return items end,
        on_select = function(item) window:showTextPage(item.page) end,
        on_close = function() end,
    }
end

-- ------------------------------------------------------------- text-only sites

function WebPopup:setTextSite(host, on)
    host = host:lower():gsub("^www%.", "")
    local sites = {}
    for _i, site in ipairs(Config.textSites(readConfig())) do
        -- switching off also means the entry above it (example.com for m.example.com)
        local covers = site == host or not on and ("." .. host):sub(-#site - 1) == "." .. site
        if not covers then table.insert(sites, site) end
    end
    if on then table.insert(sites, host) end
    setOption("text_only_sites", table.concat(sites, ", "))
end

function WebPopup:askTextSite(host, on, url)
    if not on then
        self:setTextSite(host, false)
        return self:go({ kind = "page", url = url }, true)
    end
    UIManager:show(ConfirmBox:new{
        text = T(_("Always load %1 as text only?\n\nJina AI Reader, an outside service, will then get the address of every page you open there, without asking."), host),
        ok_text = _("Always"),
        ok_callback = function()
            self:setTextSite(host, true)
            self:go({ kind = "page", url = url }, true)
        end,
    })
end

function WebPopup:showTextSites()
    local function items()
        local out = {}
        for _i, site in ipairs(Config.textSites(readConfig())) do table.insert(out, { text = site }) end
        return out
    end
    if #items() == 0 then return say(_("No sites yet. Add one from a page's menu: Site always text only.")) end
    self:showMenu{
        title = _("Always text only"),
        subtitle = _("Long-press to remove"),
        items = items,
        keep_open = true,
        on_hold = function(item, refresh)
            self:setTextSite(item.text, false)
            refresh()
        end,
        on_close = function() end,
    }
end

function WebPopup:askImageSize(touchmenu_instance)
    UIManager:show(SpinWidget:new{
        title_text = _("Largest image size"),
        info_text = _("The most of the screen's height an image may take. Images are never wider than the text."),
        value = Config.imagePercent(Config.read(configPath())),
        value_min = 5, value_max = 75, value_step = 5, value_hold_step = 10,
        default_value = 25,
        unit = "%",
        ok_text = _("Set size"),
        callback = function(spin)
            setOption("image_size", tostring(spin.value))
            if touchmenu_instance then touchmenu_instance:updateItems() end
        end,
    })
end

function WebPopup:askBigPageLimit(touchmenu_instance)
    UIManager:show(SpinWidget:new{
        title_text = _("Page size limit"),
        info_text = _("Bigger pages aren't loaded without asking. Lower it if big pages are too slow."),
        value = bigPageMB(),
        value_min = 0.5, value_max = 4, value_step = 0.1, value_hold_step = 0.5,
        precision = "%.1f",
        default_value = 1.5,
        unit = "MB",
        ok_text = _("Set limit"),
        callback = function(spin)
            setOption("big_page_mb", string.format("%.1f", spin.value))
            if touchmenu_instance then touchmenu_instance:updateItems() end
        end,
    })
end

function WebPopup:askBraveKey(touchmenu_instance)
    local dialog
    local function save(key)
        local ok, err = setBraveKey(key)
        if not ok then return say(T(_("Can't write %1:\n%2"), configPath(), tostring(err))) end
        UIManager:close(dialog)
        if touchmenu_instance then touchmenu_instance:updateItems() end
    end
    dialog = InputDialog:new{
        title = _("Brave Search API key"),
        description = T(_("Optional. Without a key, the Brave button uses Brave's web page, which often refuses. The key can also be edited in this file:\n%1"), configPath()),
        input = getBraveKey() or "",
        inputtext_class = inputClass(),
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Save"), is_enter_default = true, callback = function() save(C.trim(dialog:getInputText())) end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- ------------------------------------------------------- bookmarks and history

function WebPopup:getList(which)
    return getSettings():readSetting(which) or {}
end

function WebPopup:saveList(which, list)
    getSettings():saveSetting(which, list)
    settings:flush()
end

function WebPopup:removeFromList(which, url)
    local list = self:getList(which)
    for i = #list, 1, -1 do
        if list[i].url == url then table.remove(list, i) end
    end
    self:saveList(which, list)
end

-- newest first, each address once
function WebPopup:addToList(which, title, url)
    self:removeFromList(which, url)
    local list = self:getList(which)
    table.insert(list, 1, { title = title, url = url })
    if which == "history" then
        for i = #list, MAX_HISTORY + 1, -1 do list[i] = nil end
    end
    self:saveList(which, list)
end

function WebPopup:isListed(which, url)
    for _i, b in ipairs(self:getList(which)) do
        if b.url == url then return true end
    end
    return false
end

function WebPopup:isBookmarked(url) return self:isListed("bookmarks", url) end

function WebPopup:toggleBookmark(title, url)
    if self:isBookmarked(url) then
        self:removeFromList("bookmarks", url)
        UIManager:show(InfoMessage:new{ text = _("Bookmark removed."), timeout = 2 })
    else
        self:addToList("bookmarks", title, url)
        UIManager:show(InfoMessage:new{ text = _("Bookmark added."), timeout = 2 })
    end
end

-- A full-screen list. o: title, subtitle, items() -> table, on_select(item), on_hold(item, refresh),
-- on_close() when closed without choosing, keep_open: tapping does nothing
function WebPopup:showMenu(o)
    local menu
    local function refresh() menu:switchItemTable(nil, o.items(), -1) end
    menu = Menu:new{
        title = o.title,
        subtitle = o.subtitle,
        item_table = o.items(),
        is_borderless = true,
        is_popout = false,
        title_bar_fm_style = true,
        onMenuSelect = function(_menu, item)
            if o.keep_open then return true end
            UIManager:close(menu)
            o.on_select(item)
            return true
        end,
        onMenuHold = function(_menu, item)
            if o.on_hold then o.on_hold(item, refresh) end
            return true
        end,
        close_callback = function()
            UIManager:close(menu)
            if o.on_close then o.on_close() else self:goHome() end
        end,
    }
    UIManager:show(menu)
end

function WebPopup:showList(which)
    if #self:getList(which) == 0 then
        self:goHome()
        return say(which == "bookmarks" and _("No bookmarks yet. Add one from a page's menu.") or _("No pages visited yet."))
    end
    self:showMenu{
        title = which == "bookmarks" and _("Bookmarks") or _("History"),
        subtitle = which == "bookmarks" and _("Long-press to rename or delete") or _("Long-press to delete"),
        items = function()
            local out = {}
            for _i, b in ipairs(self:getList(which)) do
                table.insert(out, { text = b.title, mandatory = C.splitUrl(b.url), url = b.url })
            end
            return out
        end,
        -- bookmarks are often front pages, which should be fresh
        on_select = function(item) self:openUrl(item.url, nil, nil, which == "history" and 72 * 3600 or nil) end,
        on_hold = function(item, refresh)
            if which == "bookmarks" then
                local dialog
                dialog = ButtonDialog:new{ title = item.text, title_align = "center", buttons = {
                    { { text = _("Rename"), callback = function() UIManager:close(dialog); self:renameBookmark(item, refresh) end } },
                    { { text = _("Delete"), callback = function() UIManager:close(dialog); self:removeFromList(which, item.url); refresh() end } },
                    { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } },
                } }
                return UIManager:show(dialog)
            end
            UIManager:show(ConfirmBox:new{
                text = T(_("Delete this entry?\n\n%1"), item.text),
                ok_text = _("Delete"),
                ok_callback = function()
                    self:removeFromList(which, item.url)
                    if which == "history" then
                        for _i, mode in ipairs({ "article", "full", "text" }) do Store.remove(copyDir(), copyKey(item.url, mode)) end
                    end
                    refresh()
                end,
            })
        end,
    }
end

function WebPopup:renameBookmark(item, refresh)
    local dialog
    dialog = InputDialog:new{
        title = _("Rename bookmark"),
        input = item.text,
        inputtext_class = inputClass(),
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Rename"), is_enter_default = true, callback = function()
                local name = C.trim(dialog:getInputText())
                if name == "" then return end
                UIManager:close(dialog)
                local list = self:getList("bookmarks")
                for _i, b in ipairs(list) do if b.url == item.url then b.title = name end end
                self:saveList("bookmarks", list)
                refresh()
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- ------------------------------------------------------------------ read later

function WebPopup:showLater()
    if #self:getList("later") == 0 then
        self:goHome()
        return say(_("Nothing saved yet. Long-press a link and choose “Save for later”, or tap Save on a page."))
    end
    self:showMenu{
        title = _("Saved Pages"),
        subtitle = _("Long-press to remove"),
        items = function()
            local out = {}
            for _i, b in ipairs(self:getList("later")) do
                table.insert(out, { text = b.title, bold = not b.opened, mandatory = b.opened and _("opened") or C.splitUrl(b.url), entry = b })
            end
            return out
        end,
        on_select = function(item)
            local entry = item.entry
            if lfs.attributes(entry.file, "mode") == "file" then
                self:markOpened(entry.file)
                return self:openFile(entry.file)
            end
            UIManager:show(ConfirmBox:new{
                text = T(_("The saved file is gone:\n%1\n\nOpen the page on the web?"), entry.file),
                ok_text = _("Open"),
                ok_callback = function() self:openUrl(entry.url) end,
                cancel_callback = function() self:goHome() end,
            })
        end,
        on_hold = function(item, refresh)
            local entry, dialog = item.entry, nil
            local function row(label, callback)
                return { { text = label, callback = function() UIManager:close(dialog); callback(); refresh() end } }
            end
            local function remove()
                local list = self:getList("later")
                for i = #list, 1, -1 do if list[i].file == entry.file then table.remove(list, i) end end
                self:saveList("later", list)
            end
            dialog = ButtonDialog:new{ title = entry.title, title_align = "center", buttons = {
                row(_("Remove from the list, keep the file"), remove),
                row(_("Remove and delete the file"), function()
                    if self.ui.document and self.ui.document.file == entry.file then return say(_("This file is open just now.")) end
                    if lfs.attributes(entry.file, "mode") ~= "file"
                        or require("apps/filemanager/filemanager"):deleteFile(entry.file, true) then remove() end
                end),
                row(_("Cancel"), function() end),
            } }
            UIManager:show(dialog)
        end,
    }
end

function WebPopup:markOpened(file)
    local list = self:getList("later")
    for _i, b in ipairs(list) do if b.file == file then b.opened = true end end
    self:saveList("later", list)
end

-- Load a page and save it without showing it.
function WebPopup:saveLink(req)
    if not req.url:match("^https?://") then return say(T(_("This link can't be opened here:\n%1"), req.url)) end
    chooseMode(req)
    self:loadRequest(req, function(res)
        if res.document then return self:offerDocument(res) end
        if res.too_big then return self:askBigPage(req, res, nil, function(new) self:saveLink(new) end) end
        if res.image then return self:showImage(res) end
        if res.mode == "feed" then return say(_("This is a news feed; open it to follow it.")) end
        local file, err = self:saveFile(res)
        if not file then return say(T(_("Saving failed:\n%1"), err)) end
        say(T(_("Saved for later:\n%1"), res.title), 3)
    end, say)
end

-- ------------------------------------------------------------------------ news

function WebPopup:showNews()
    local feeds = self:getList("feeds")
    self:showMenu{
        title = _("News"),
        subtitle = #feeds > 0 and _("Long-press to remove") or _("Add a feed, or use Follow news in a page's menu"),
        items = function()
            local out = {}
            local list = self:getList("feeds")
            if #list > 1 then table.insert(out, { text = _("All headlines"), bold = true, all = true }) end
            for _i, b in ipairs(list) do
                table.insert(out, { text = b.title, mandatory = C.splitUrl(b.url), url = b.url })
            end
            table.insert(out, { text = "+ " .. _("Add a feed…"), add = true })
            return out
        end,
        on_select = function(item)
            if item.add then return self:askFeed() end
            if item.all then return self:go({ kind = "feeds" }) end
            self:openUrl(item.url, "article")
        end,
        on_hold = function(item, refresh)
            if not item.url then return end
            UIManager:show(ConfirmBox:new{
                text = T(_("Stop following this?\n\n%1"), item.text),
                ok_text = _("Remove"),
                ok_callback = function() self:removeFromList("feeds", item.url); refresh() end,
            })
        end,
    }
end

function WebPopup:askFeed(text)
    local dialog
    dialog = InputDialog:new{
        title = _("Add a news feed"),
        description = _("The address of a feed, or of a site that has one"),
        input = text or "",
        inputtext_class = inputClass(),
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog); self:goHome() end },
            { text = _("Add"), is_enter_default = true, callback = function()
                local typed = C.trim(dialog:getInputText())
                if typed == "" then return end
                UIManager:close(dialog)
                if not typed:match("^https?://") then typed = "https://" .. typed end
                self:follow(typed)
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- Without a title, the feed is looked up first.
function WebPopup:follow(url, title)
    local function add(feed, show_list)
        self:addToList("feeds", feed.title, feed.url)
        if show_list then self:showNews() end -- after adding, so that it's in there
        say(T(_("Followed:\n%1"), feed.title), 3)
    end
    if title then return add({ title = title, url = url }) end
    self:inBackground(T(_("Looking for the news feed:\n%1"), url), function() return Engine.findFeed(url, fetch) end,
        function(res) add(res.feed, true) end,
        function() self:goHome() end,
        function(err) self:goHome(); say(err) end, url)
end

-- ------------------------------------------------- images, documents and saving

function WebPopup:showImage(res)
    local RenderImage = require("ui/renderimage")
    local ok, bb = pcall(RenderImage.renderImageData, RenderImage, res.image, #res.image)
    if not ok or not bb then return say(_("This image can't be shown.")) end
    local ImageViewer = require("ui/widget/imageviewer")
    UIManager:show(ImageViewer:new{ image = bb, image_disposable = true, fullscreen = true, with_title_bar = false })
end

function WebPopup:saveDir()
    local base = G_reader_settings:readSetting("home_dir")
    if not base or lfs.attributes(base, "mode") ~= "directory" then base = DataStorage:getFullDataDir() end
    local dir = base .. "/Web pages"
    util.makePath(dir)
    return dir
end

-- A free file name in the save folder.
function WebPopup:newFile(title, ext)
    local name = util.getSafeFilename(title:gsub("[%c/]", " "), nil, 80)
    if name == "" then name = "page" end
    local dir = self:saveDir()
    local file = string.format("%s/%s.%s", dir, name, ext)
    local n = 1
    while lfs.attributes(file, "mode") do
        n = n + 1
        file = string.format("%s/%s (%d).%s", dir, name, n, ext)
    end
    return file
end

function WebPopup:openFile(file)
    session.home = false
    if session.window then session.window:onClose() end
    if self.ui.document then
        self.ui:switchDocument(file)
    else
        require("apps/reader/readerui"):showReader(file)
    end
end

function WebPopup:offerToOpen(file)
    UIManager:show(ConfirmBox:new{
        text = T(_("Saved as:\n%1\n\nOpen it now?"), file),
        ok_text = _("Open"),
        cancel_text = _("Not now"),
        ok_callback = function() self:markOpened(file); self:openFile(file) end,
        cancel_callback = function() self:goHome() end,
    })
end

-- Write a page to the save folder and put it on the read later list -> file, or nil and an error
function WebPopup:saveFile(res)
    local page = { title = res.title, url = res.url, site = res.site, lang = res.lang, html = res.html }
    if res.truncated then
        page.html = page.html .. '\n<p class="note">' .. _("This page is very long; the rest is not shown.") .. "</p>"
    end
    local file
    if Config.saveAs(readConfig()) == "epub" then
        file = self:newFile(res.title, "epub")
        local zip = Epub.zip(file .. ".part")
        if not zip then return nil, file end
        if not Epub.write(zip, page, os.date("%Y-%m-%d")) or not os.rename(file .. ".part", file) then
            os.remove(file .. ".part")
            return nil, file
        end
    else
        file = self:newFile(res.title, "html")
        local fh, err = io.open(file, "wb")
        if not fh then return nil, err end
        local title = C.escapeHtml(res.title)
        fh:write('<!DOCTYPE html>\n<html><head><meta charset="utf-8"/><title>', title, "</title></head><body>\n<h2>", title,
            '</h2>\n<p><a href="', C.escapeHtml(res.url), '">', C.escapeHtml(res.site), "</a></p>\n", page.html, "\n</body></html>\n")
        fh:close()
    end
    local list = self:getList("later")
    table.insert(list, 1, { title = res.title, url = res.url, file = file })
    self:saveList("later", list)
    return file
end

function WebPopup:savePage(res)
    local file, err = self:saveFile(res)
    if not file then return say(T(_("Saving failed:\n%1"), err)) end
    self:offerToOpen(file)
end

function WebPopup:offerDocument(res)
    local name = C.urlDecode((res.url:gsub("[?#].*$", ""):match("([^/]+)/*$") or "document"):gsub("+", "%%2B"))
    UIManager:show(ConfirmBox:new{
        text = T(_("This link is a document:\n%1\n\nDownload it?"), name),
        ok_text = _("Download"),
        cancel_callback = function() self:goHome() end,
        ok_callback = function()
            local file = self:newFile((name:gsub("%." .. res.document .. "$", "")), res.document)
            local part = file .. ".part"
            self:inBackground(T(_("Downloading:\n%1"), name), function()
                local ok, err = fetch(res.url, nil, part)
                if not ok then os.remove(part); return nil, err end
                if not os.rename(part, file) then return nil, "Saving failed." end
                return { file = file }
            end, function(done) self:offerToOpen(done.file) end, function()
                os.remove(part)
                self:goHome()
            end, function(err)
                self:goHome()
                say(err)
            end)
        end,
    })
end

return WebPopup
