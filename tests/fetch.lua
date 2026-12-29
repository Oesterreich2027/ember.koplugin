-- curl-backed fetch for tests run outside KOReader
local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
return function(url)
    local tmp = os.tmpname()
    local p = io.popen("curl -sL --max-time 30 -A 'Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0' -w '%{http_code}|%{content_type}|%{url_effective}' -o " .. q(tmp) .. " " .. q(url))
    local code, ctype, final = p:read("*a"):match("^(%d+)|(.-)|(.*)$"); p:close()
    local f = io.open(tmp, "rb"); local body = f and f:read("*a") or ""; if f then f:close() end; os.remove(tmp)
    if code ~= "200" then return nil, "HTTP " .. tostring(code) end
    return body, { url = final, content_type = ctype }
end
