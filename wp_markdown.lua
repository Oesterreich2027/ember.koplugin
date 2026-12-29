--[[--
Markdown, as Jina AI's Reader writes it, to simple HTML. Pure Lua.

@module wp_markdown
--]]

local C = require("wp_util")

local M = {}

-- Links, bold and so on inside one line or paragraph.
local function inline(s)
    local kept = {}
    local function keep(html)
        table.insert(kept, html)
        return "\1" .. #kept .. "\2"
    end
    s = s:gsub("[\1\2]", "")
    s = s:gsub("`([^`]+)`", function(code) return keep("<code>" .. C.escapeHtml(code) .. "</code>") end)
    s = s:gsub("\\([%p])", function(ch) return keep(C.escapeHtml(ch)) end)
    s = s:gsub("!%b[]%b()", "") -- images
    s = C.escapeHtml(s)
    for _ = 1, 2 do
        s = s:gsub("(%b[])(%b())", function(text, target)
            local url = target:sub(2, -2):match("^%s*(%S+)")
            text = text:sub(2, -2)
            if not url then return text end
            if C.trim(text) == "" then return "" end
            return keep('<a href="' .. url .. '">') .. text .. keep("</a>")
        end)
    end
    s = s:gsub("&lt;(https?://[^%s&]+)&gt;", function(url) return keep('<a href="' .. url .. '">') .. url .. keep("</a>") end)
    s = s:gsub("%*%*(%S.-)%*%*", "<b>%1</b>"):gsub("%f[%w_]__(%S.-)__%f[^%w_]", "<b>%1</b>")
    s = s:gsub("%*(%S[^%*]*)%*", "<i>%1</i>"):gsub("%f[%w_]_(%S[^_]*)_%f[^%w_]", "<i>%1</i>")
    return (s:gsub("\1(%d+)\2", function(n) return kept[tonumber(n)] end))
end

local function cells(line)
    local out = {}
    line = line:gsub("^%s*|", ""):gsub("|%s*$", ""):gsub("\\|", "\3")
    for cell in (line .. "|"):gmatch("(.-)|") do table.insert(out, C.trim((cell:gsub("\3", "|")))) end
    return out
end

-- Long cells make narrow, endless columns on a small screen: such tables become lines.
local function tableHtml(rows)
    local long = false
    for _, row in ipairs(rows) do
        for i, cell in ipairs(row) do
            row[i] = inline(cell)
            long = long or #C.plainText(row[i]) > 80
        end
    end
    local out = {}
    for _, row in ipairs(rows) do
        if long then
            local filled = {}
            for _, cell in ipairs(row) do if C.plainText(cell) ~= "" then table.insert(filled, cell) end end
            if #filled > 0 then table.insert(out, "<p>" .. table.concat(filled, " | ") .. "</p>") end
        else
            table.insert(out, "<tr><td>" .. table.concat(row, "</td><td>") .. "</td></tr>")
        end
    end
    local html = table.concat(out, "\n")
    return long and html or "<table>" .. html .. "</table>"
end

function M.toHtml(text)
    local out, para, lists, code = {}, {}, {}, nil
    local function add(s) table.insert(out, s) end
    local function endPara()
        if #para == 0 then return end
        local html = inline(table.concat(para, " "))
        if C.trim(html) ~= "" then add(#lists > 0 and html or "<p>" .. html .. "</p>") end
        para = {}
    end
    local function endLists(depth) -- close the lists deeper than depth
        endPara()
        while #lists > 0 and lists[#lists].indent > depth do
            add("</li></" .. table.remove(lists).tag .. ">")
        end
    end
    local rows -- of the table we are in
    for line in (text:gsub("\r", "") .. "\n"):gmatch("(.-)\n") do
        local is_row = not code and line:match("^%s*|.*|%s*$")
        if rows and not is_row then add(tableHtml(rows)); rows = nil end
        local level, heading = line:match("^(#+)%s+(.-)%s*#*$")
        local indent, mark, item = line:match("^(%s*)([%*%-%+])%s+(.*)$")
        if not indent then indent, mark, item = line:match("^(%s*)(%d+[%.%)])%s+(.*)$") end
        if code then
            if line:match("^%s*```") then
                add("<pre>" .. C.escapeHtml(table.concat(code, "\n")) .. "</pre>")
                code = nil
            else
                table.insert(code, line)
            end
        elseif line:match("^%s*```") then
            endLists(-1)
            code = {}
        elseif line:match("^%s*$") then
            endPara()
        elseif is_row then
            if not rows then endLists(-1); rows = {} end
            if not line:match("^[%s|:%-]+$") then table.insert(rows, cells(line)) end
        elseif #para > 0 and #lists == 0 and line:match("^%s*[=%-][=%-]+%s*$") then -- underlined heading
            local tag = line:find("=", 1, true) and "h2" or "h3"
            add("<" .. tag .. ">" .. inline(table.concat(para, " ")) .. "</" .. tag .. ">")
            para = {}
        elseif line:match("^%s*[%*%-_]%s*[%*%-_]%s*[%*%-_][%s%*%-_]*$") then
            endLists(-1)
            add("<hr/>")
        elseif level and #level <= 6 then
            endLists(-1)
            level = math.max(2, #level)
            add("<h" .. level .. ">" .. inline(heading) .. "</h" .. level .. ">")
        elseif indent then
            endLists(#indent)
            local list = lists[#lists]
            if list and list.indent == #indent then
                add("</li><li>")
            else
                local tag = mark:match("%d") and "ol" or "ul"
                table.insert(lists, { indent = #indent, tag = tag })
                add("<" .. tag .. "><li>")
            end
            table.insert(para, item)
        elseif line:match("^%s*>") then
            endLists(-1)
            add("<blockquote>" .. inline((line:gsub("^[%s>]+", ""))) .. "</blockquote>")
        else
            if #lists > 0 and #para == 0 and not line:match("^%s") then endLists(-1) end
            table.insert(para, C.trim(line))
        end
    end
    endLists(-1)
    if code then add("<pre>" .. C.escapeHtml(table.concat(code, "\n")) .. "</pre>") end
    if rows then add(tableHtml(rows)) end
    return (table.concat(out, "\n"):gsub("</blockquote>\n<blockquote>", " "))
end

return M
