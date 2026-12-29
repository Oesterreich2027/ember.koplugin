-- luajit tests/browse.lua <address> [full]                      -- converts one page and prints it
-- luajit tests/browse.lua <words> [offset] [ddg|startpage|brave|wikipedia]
local T = arg[0]:match("^(.*)/[^/]*$") or "."
package.path = T .. "/../?.lua;" .. T .. "/?.lua;" .. package.path
local E, fetch = require("wp_engine"), require("fetch")
local req = assert(E.parseInput(arg[1]), "nothing to load")
local t, net = os.clock(), 0
local r, err
if req.kind == "search" then r, err = E.search(req.query, tonumber(arg[2]) or 0, { fetch = fetch, decode = require("minijson").decode }, arg[3]) else r, err = E.load(req.url, arg[2], fetch) end
if not r then print("ERROR", err) os.exit(1) end
io.stderr:write(string.format("%s | %s | mode=%s | %d bytes | cpu %.3fs | doc=%s img=%s\n", r.title or "", r.site or "", tostring(r.mode or r.engine), #(r.html or ""), os.clock() - t, tostring(r.document), tostring(r.image and #r.image)))
print(r.html or "")
