--[[--
Text in older encodings to UTF-8: Western, Central European, Cyrillic, Greek, Turkish, Hebrew,
Arabic, Baltic, Vietnamese, Thai, Japanese, Chinese and Korean.
The tables are in encodings.dat: 2 bytes (big-endian Unicode, 0 = none) per character; only the
one needed is read.

Pure Lua, testable with LuaJIT.

@module wp_charset
--]]

local Charset = {}

local FOLDER = (debug.getinfo(1, "S").source:match("^@(.*[/\\])") or "./")

-- in the order of the file; first, last: lead bytes of the two-byte ones, whose second byte is 0x40-0xFE
local TABLES = {
    { "cp1250" }, { "cp1251" }, { "cp1253" }, { "cp1254" }, { "cp1255" }, { "cp1256" }, { "cp1257" }, { "cp1258" },
    { "cp874" }, { "koi8r" }, { "koi8u" }, { "iso2" }, { "iso5" }, { "iso7" }, { "iso15" }, { "cp866" },
    { "sjis", 0x81, 0xFC }, { "gbk", 0x81, 0xFE }, { "big5", 0x81, 0xFE }, { "euckr", 0x81, 0xFE },
}
local PLACE, at = {}, 0
for _, t in ipairs(TABLES) do
    local size = (t[2] and (t[3] - t[2] + 1) * 191 or 128) * 2
    PLACE[t[1]] = { at = at, size = size, first = t[2], last = t[3] }
    at = at + size
end

local NAMES = {
    ["windows-1250"] = "cp1250", ["cp1250"] = "cp1250", ["windows-1251"] = "cp1251", ["cp1251"] = "cp1251", ["win-1251"] = "cp1251",
    ["windows-1253"] = "cp1253", ["windows-1254"] = "cp1254", ["iso-8859-9"] = "cp1254", ["windows-1255"] = "cp1255",
    ["iso-8859-8"] = "cp1255", ["iso-8859-8-i"] = "cp1255", ["windows-1256"] = "cp1256", ["windows-1257"] = "cp1257",
    ["windows-1258"] = "cp1258", ["windows-874"] = "cp874", ["tis-620"] = "cp874", ["iso-8859-11"] = "cp874",
    ["koi8-r"] = "koi8r", ["koi8-u"] = "koi8u", ["iso-8859-2"] = "iso2", ["iso-8859-5"] = "iso5", ["iso-8859-7"] = "iso7",
    ["iso-8859-15"] = "iso15", ["ibm866"] = "cp866", ["cp866"] = "cp866",
    ["shift_jis"] = "sjis", ["shift-jis"] = "sjis", ["sjis"] = "sjis", ["x-sjis"] = "sjis", ["windows-31j"] = "sjis", ["ms_kanji"] = "sjis",
    ["euc-jp"] = "eucjp", ["x-euc-jp"] = "eucjp", ["gb2312"] = "gbk", ["gbk"] = "gbk", ["gb18030"] = "gbk", ["x-gbk"] = "gbk",
    ["big5"] = "big5", ["big5-hkscs"] = "big5", ["x-x-big5"] = "big5",
    ["euc-kr"] = "euckr", ["ks_c_5601-1987"] = "euckr", ["ksc5601"] = "euckr", ["windows-949"] = "euckr", ["cp949"] = "euckr",
    ["iso-8859-1"] = "cp1252", ["latin1"] = "cp1252", ["windows-1252"] = "cp1252", ["cp1252"] = "cp1252", ["us-ascii"] = "cp1252", ["ascii"] = "cp1252",
}

-- Windows-1252 bytes 0x80-0x9F (the rest maps 1:1 to Unicode)
local CP1252 = {
    [0x80] = 0x20AC, [0x82] = 0x201A, [0x83] = 0x0192, [0x84] = 0x201E, [0x85] = 0x2026, [0x86] = 0x2020,
    [0x87] = 0x2021, [0x88] = 0x02C6, [0x89] = 0x2030, [0x8A] = 0x0160, [0x8B] = 0x2039, [0x8C] = 0x0152,
    [0x8E] = 0x017D, [0x91] = 0x2018, [0x92] = 0x2019, [0x93] = 0x201C, [0x94] = 0x201D, [0x95] = 0x2022,
    [0x96] = 0x2013, [0x97] = 0x2014, [0x98] = 0x02DC, [0x99] = 0x2122, [0x9A] = 0x0161, [0x9B] = 0x203A,
    [0x9C] = 0x0153, [0x9E] = 0x017E, [0x9F] = 0x0178,
}

local UNKNOWN = "\239\191\189" -- U+FFFD

local function utf8char(c)
    if c < 0x80 then return string.char(c) end
    if c < 0x800 then return string.char(0xC0 + math.floor(c / 64), 0x80 + c % 64) end
    return string.char(0xE0 + math.floor(c / 4096), 0x80 + math.floor(c / 64) % 64, 0x80 + c % 64)
end

local function load(name)
    local place = PLACE[name]
    local file = io.open(FOLDER .. "encodings.dat", "rb")
    if not file then return nil end
    file:seek("set", place.at)
    local data = file:read(place.size)
    file:close()
    if not data or #data < place.size then return nil end
    return function(index) -- the character number `index` (from 0) of the table, or nil
        local hi, lo = data:byte(index * 2 + 1, index * 2 + 2)
        local code = hi and hi * 256 + lo or 0
        return code > 0 and utf8char(code) or nil
    end, place
end

local function single(s, char)
    local map = {}
    for b = 128, 255 do map[string.char(b)] = char(b) or UNKNOWN end
    return (s:gsub("[\128-\255]", map))
end

-- pair(lead, second) -> character or nil; alone(lead) -> character, for bytes that stand alone
local function double(s, pair, alone)
    local out, seen, done = {}, {}, {}
    local pos = 1
    while true do
        local p = s:find("[\128-\255]", pos)
        if not p then break end
        if p > pos then out[#out + 1] = s:sub(pos, p - 1) end
        -- one run at a time: most of a page in these languages is one
        while true do
            local a, b = s:byte(p, p + 1)
            if not a or a < 128 then break end
            local char = alone and alone(a)
            if char then
                p = p + 1
            else
                local key = a * 256 + (b or 0)
                char = seen[key]
                if char == nil then
                    char = b and pair(a, b) or false
                    seen[key] = char
                end
                -- a broken pair: never swallow the ASCII character after it, it may be a "<"
                p = p + ((char or b and b >= 128) and 2 or 1)
            end
            out[#out + 1] = char or UNKNOWN
            if #out >= 4096 then done[#done + 1] = table.concat(out); out = {} end -- memory
        end
        pos = p
    end
    out[#out + 1] = s:sub(pos)
    done[#done + 1] = table.concat(out)
    return table.concat(done)
end

local function halfKana(a) return a >= 0xA1 and a <= 0xDF and utf8char(0xFF61 + a - 0xA1) or nil end

-- does it hold characters written the UTF-8 way?
local function looksUtf8(s)
    local _, high = s:gsub("[\128-\255]+", "")
    if high == 0 then return true end
    local _, good = s:gsub("[\194-\244][\128-\191]+", "")
    return good >= high * 0.5
end

--- Charset declared by a Content-Type header value or the page's <meta> tags.
function Charset.detect(content_type, html)
    local cs = content_type and content_type:lower():match("charset%s*=%s*[\"']?([%w%-_]+)")
    if not cs and html then
        local head = html:sub(1, 4096):lower()
        cs = head:match('<meta[^>]-charset%s*=%s*["\']?([%w%-_]+)') or head:match('^%s*<%?xml[^>]-encoding%s*=%s*["\']([%w%-_]+)')
    end
    return cs
end

--- Convert to UTF-8 (no-op for UTF-8 and unknown encodings).
function Charset.toUtf8(s, charset)
    local name = NAMES[charset or ""]
    if not charset and not looksUtf8(s:sub(1, 200000)) then name = "cp1252" end
    if not name then return s end
    if name == "cp1252" then
        return single(s, function(b) return utf8char(CP1252[b] or b) end)
    end
    local char, place = load(name == "eucjp" and "sjis" or name)
    if not char then return s end
    if not place.first then return single(s, function(b) return char(b - 128) end) end
    local first, last = place.first, place.last
    local function pair(a, b)
        if a < first or a > last or b < 0x40 or b == 0xFF then return nil end
        return char((a - first) * 191 + b - 0x40)
    end
    if name == "sjis" then return double(s, pair, halfKana) end
    if name ~= "eucjp" then return double(s, pair) end
    return double(s, function(a, b)
        if a == 0x8E then return halfKana(b) end
        if a < 0xA1 or b < 0xA1 or b == 0xFF then return nil end
        -- the same characters as in Shift JIS, two rows to a lead byte
        local row, cell = a - 0xA1, b - 0xA1
        local lead = math.floor(row / 2)
        lead = lead + (lead < 31 and 0x81 or 0xC1)
        local second
        if row % 2 == 1 then second = cell + 0x9F else second = cell + (cell < 63 and 0x40 or 0x41) end
        return pair(lead, second)
    end)
end

return Charset
