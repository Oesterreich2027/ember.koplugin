--[[--
Keeps loading from using up the device's memory: an e-reader with none left reboots.

@module wp_memory
--]]

local ffi = require("ffi")
local util = require("util")

local Memory = {}

local MB = 1024 * 1024
local RLIMIT_AS = 9
local LEAST, MOST = 16, 120 -- MB for one subprocess

pcall(ffi.cdef, [[
struct ember_rlimit { unsigned long cur; unsigned long max; };
int getrlimit(int, struct ember_rlimit *);
int setrlimit(int, const struct ember_rlimit *);
]])

--- Free memory in MB, or nil when unknown.
function Memory.free()
    local ok, free = pcall(util.calcFreeMem)
    return ok and free and free / MB or nil
end

--- How much a subprocess may use, in MB: a good part of what is free, never all of it.
function Memory.allowance(free)
    return math.max(LEAST, math.min(MOST, (free or 100) * 0.6))
end

local function write(path, text)
    local f = io.open(path, "w")
    if not f then return false end
    local ok = f:write(text)
    return f:close() and ok
end

-- mb: how much more than now. Returns a function that lifts the limit; it needs no memory itself.
local function limit(mb)
    local lift
    pcall(function()
        local now, before = ffi.new("struct ember_rlimit"), ffi.new("struct ember_rlimit")
        local setrlimit = ffi.C.setrlimit
        if ffi.C.getrlimit(RLIMIT_AS, before) ~= 0 then return end
        local f = io.open("/proc/self/status", "r")
        local size = f:read("*a"):match("VmSize:%s*(%d+)")
        f:close()
        now.cur, now.max = tonumber(size) * 1024 + math.floor(mb * MB), before.max
        setrlimit(RLIMIT_AS, before) -- the first call takes some memory, so not when there is none
        setrlimit(RLIMIT_AS, now)
        lift = function() setrlimit(RLIMIT_AS, before) end
    end)
    return lift or function() end
end

--- For the subprocess: run task with a limit -> as pcall(). Going over it raises "not enough memory".
function Memory.guarded(task)
    -- should memory run out all the same, the system shall end this process, not a vital one
    if not write("/proc/self/oom_score_adj", "1000") then write("/proc/self/oom_adj", "15") end
    collectgarbage("setpause", 130) -- tidy up early
    local lift = limit(Memory.allowance(Memory.free()))
    local ok, result, err = pcall(task)
    lift()
    return ok, result, err
end

return Memory
