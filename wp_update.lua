--[[--
Updates over Wi-Fi: the newest release on GitHub.

Only asks when the user does. Nothing of the installed version is touched before the new one is
complete and checked: the server's certificate, the file's checksum, names and syntax of its files.

@module wp_update
--]]

local Update = {
    REPO = "Oesterreich2027/ember.koplugin", -- "owner/name" on GitHub; empty: no updates
    ASSET = "ember.koplugin.zip",
}

local FOLDER = "ember.koplugin"
local MAX_ZIP = 5 * 1024 * 1024

function Update.address()
    return "https://api.github.com/repos/" .. Update.REPO .. "/releases/latest"
end

--- Is version a newer than b? "1.10" is newer than "1.9.2".
function Update.newer(a, b)
    local function parts(v)
        local out = {}
        for n in tostring(v or ""):gmatch("%d+") do table.insert(out, tonumber(n)) end
        return out
    end
    a, b = parts(a), parts(b)
    for i = 1, math.max(#a, #b) do
        if (a[i] or 0) ~= (b[i] or 0) then return (a[i] or 0) > (b[i] or 0) end
    end
    return false
end

--- GitHub's answer -> { version, url, size, sha256, notes } or nil, error
function Update.parse(data)
    if type(data) ~= "table" or type(data.tag_name) ~= "string" then return nil, "Unexpected answer from GitHub." end
    for _, asset in ipairs(type(data.assets) == "table" and data.assets or {}) do
        if asset.name == Update.ASSET then
            local sha = type(asset.digest) == "string" and asset.digest:lower():match("^sha256:(%x+)$")
            if not sha or #sha ~= 64 then return nil, "The release has no checksum." end
            local url = tostring(asset.browser_download_url)
            local expected = "https://github.com/" .. Update.REPO .. "/"
            if url:sub(1, #expected):lower() ~= expected:lower() then return nil, "The release has an unexpected address." end
            if (tonumber(asset.size) or 0) > MAX_ZIP then return nil, "The release is too large." end
            return { version = (data.tag_name:gsub("^v", "")), url = url, size = tonumber(asset.size) or 0, sha256 = sha,
                notes = type(data.body) == "string" and data.body or "" }
        end
    end
    return nil, "The release has no " .. Update.ASSET .. "."
end

-- "*.github.com" stands for one name in front
local function matches(pattern, host)
    pattern, host = pattern:lower(), host:lower()
    if pattern:sub(1, 2) == "*." then
        local rest = host:match("^[^.]+(%..+)$")
        return rest == pattern:sub(2)
    end
    return pattern == host
end

--- Does the certificate belong to this host? names: its DNS names
function Update.namesHost(names, host)
    for _, name in ipairs(names or {}) do
        if type(name) == "string" and matches(name, host) then return true end
    end
    return false
end

--- For http.request{ create = ... }: a connection that insists on a valid certificate for the host.
-- KOReader's own ones don't check it.
function Update.secureSocket(cafile)
    local make = require("ssl.https").tcp{ verify = "peer", cafile = cafile }
    return function()
        local conn = make()
        local connect = conn.connect
        function conn:connect(host, port)
            local ok, err = connect(self, host, port)
            if not ok then return ok, err end
            local cert = self.sock:getpeercertificate()
            local alt = cert and cert:extensions()["2.5.29.17"]
            if not Update.namesHost(alt and alt.dNSName, host) then
                self.sock:close()
                return nil, "certificate for another site"
            end
            return ok
        end
        return conn
    end
end

--- Check the downloaded file and unpack it into the folder `staged`.
-- env = { read(path) -> data, sha256(data) -> hex, unzip(path) -> { { path, data } }, mkdir(path), write(path, data) -> ok }
function Update.unpack(zip, info, staged, env)
    local data = env.read(zip)
    if not data or env.sha256(data):lower() ~= info.sha256 then return nil, "The download is damaged (wrong checksum)." end
    local files, err = env.unzip(zip)
    if not files then return nil, err or "The download can't be unpacked." end
    local names = {}
    for _, file in ipairs(files) do
        local name = file.path:match("^" .. FOLDER:gsub("%p", "%%%0") .. "/([%w_%-]+%.?%w*)$")
        if not name or names[name] then return nil, "Unexpected file in the download: " .. file.path end
        if name:find("%.lua$") then
            local ok, problem = loadstring(file.data, "@" .. name)
            if not ok then return nil, "Faulty file in the download: " .. tostring(problem) end
        end
        names[name] = file.data
    end
    if not names["main.lua"] or not names["_meta.lua"] then return nil, "The download is incomplete." end
    if names["_meta.lua"]:match('version%s*=%s*"([^"]*)"') ~= info.version then return nil, "The download is another version than announced." end
    env.mkdir(staged)
    for name, content in pairs(names) do
        if not env.write(staged .. "/" .. name, content) then return nil, "Can't write " .. name .. ". Is the storage full?" end
    end
    return true
end

--- Put the checked version in place; the present one stays next to it as `old`.
function Update.swap(dir, staged, old, rename)
    rename = rename or os.rename
    if not rename(dir, old) then return nil, "The installed version can't be moved." end
    if rename(staged, dir) then return true end
    if rename(old, dir) then return nil, "The new version can't be moved into place. The old one is still there." end
    return nil, "Rename the folder " .. old .. " back to " .. dir .. " by hand."
end

return Update
