-- tiny JSON decoder for tests only
local M = {}
-- like KOReader's json module, null decodes to a function (not nil)
M.null = function() end
function M.decode(s)
  local i = 1
  local function ws() i = s:find("[^ \t\r\n]", i) or #s + 1 end
  local val
  local function str()
    i = i + 1; local out = {}
    while true do
      local c = s:sub(i, i)
      if c == '"' then i = i + 1; return table.concat(out) end
      if c == "\\" then
        local e = s:sub(i + 1, i + 1)
        if e == "u" then
          local cp = tonumber(s:sub(i + 2, i + 5), 16); i = i + 6
          if cp >= 0xD800 and cp <= 0xDBFF and s:sub(i, i + 1) == "\\u" then
            local lo = tonumber(s:sub(i + 2, i + 5), 16); i = i + 6
            cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
          end
          if cp < 0x80 then out[#out+1] = string.char(cp)
          elseif cp < 0x800 then out[#out+1] = string.char(0xC0 + math.floor(cp/64), 0x80 + cp%64)
          elseif cp < 0x10000 then out[#out+1] = string.char(0xE0 + math.floor(cp/4096), 0x80 + math.floor(cp/64)%64, 0x80 + cp%64)
          else out[#out+1] = string.char(0xF0 + math.floor(cp/262144), 0x80 + math.floor(cp/4096)%64, 0x80 + math.floor(cp/64)%64, 0x80 + cp%64) end
        else
          local map = { n="\n", t="\t", r="\r", b="\b", f="\f" }
          out[#out+1] = map[e] or e; i = i + 2
        end
      else
        local j = s:find('["\\]', i); out[#out+1] = s:sub(i, j - 1); i = j
      end
    end
  end
  function val()
    ws(); local c = s:sub(i, i)
    if c == "{" then
      i = i + 1; local t = {}; ws()
      if s:sub(i, i) == "}" then i = i + 1; return t end
      while true do ws(); local k = str(); ws(); i = i + 1; t[k] = val(); ws()
        local d = s:sub(i, i); i = i + 1; if d == "}" then return t end end
    elseif c == "[" then
      i = i + 1; local t = {}; ws()
      if s:sub(i, i) == "]" then i = i + 1; return t end
      while true do t[#t+1] = val(); ws(); local d = s:sub(i, i); i = i + 1; if d == "]" then return t end end
    elseif c == '"' then return str()
    elseif s:sub(i, i + 3) == "true" then i = i + 4; return true
    elseif s:sub(i, i + 4) == "false" then i = i + 5; return false
    elseif s:sub(i, i + 3) == "null" then i = i + 4; return M.null
    else local n = s:match("^-?[%d.eE+-]+", i); i = i + #n; return tonumber(n) end
  end
  return val()
end
-- test-only encoder (arrays = tables with [1]; keys sorted for stable output)
function M.encode(v)
    local t = type(v)
    if t == "string" then
        return '"' .. v:gsub('[%c"\\]', function(c)
            local m = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
            return m[c] or string.format("\\u%04x", c:byte())
        end) .. '"'
    elseif t == "number" or t == "boolean" then
        return tostring(v)
    elseif t == "table" then
        local parts = {}
        if v[1] ~= nil then
            for _, x in ipairs(v) do table.insert(parts, M.encode(x)) end
            return "[" .. table.concat(parts, ",") .. "]"
        end
        local keys = {}
        for k in pairs(v) do table.insert(keys, k) end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        for _, k in ipairs(keys) do table.insert(parts, M.encode(tostring(k)) .. ":" .. M.encode(v[k])) end
        return "{" .. table.concat(parts, ",") .. "}"
    end
    return "null"
end

return M
