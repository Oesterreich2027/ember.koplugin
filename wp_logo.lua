--[[--
Ember's logo in front of the text of a title bar or a menu entry.

@module wp_logo
--]]

local Font = require("ui/font")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local IconWidget = require("ui/widget/iconwidget")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local logger = require("logger")

local DIR = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."

local Logo = {
    file = DIR .. "/ember.svg",
    -- For menus, which only show text: in our own font the smiling flame, in KOReader's symbols a plain one
    char = "\u{F06D}",
}

local font_missing

--- For a menu entry's font_func: our font has nothing but the logo, the letters come from KOReader's.
function Logo.menuFace(size)
    if font_missing then return end
    -- KOReader looks for fonts from its fonts folder
    local ok, face = pcall(Font.getFace, Font, (DIR:sub(1, 1) == "/" and DIR or "../" .. DIR) .. "/ember.ttf", size)
    if ok and face then return face end
    font_missing = true
end

local function add(title_bar)
    local group, old = title_bar.title_group, title_bar.title_widget
    local size = old:getSize()
    local gap = Size.padding.default
    local text = TextWidget:new{ text = title_bar.title, face = old.face, bold = old.bold, padding = 0,
        max_width = (old.max_width or old.width or size.w) - size.h - gap }
    -- as high as the text, so that the title bar keeps its height
    local row = HorizontalGroup:new{
        IconWidget:new{ file = Logo.file, width = size.h, height = size.h },
        HorizontalSpan:new{ width = gap },
        text,
    }
    local parent = title_bar.inner_title_group or group
    for i, widget in ipairs(parent) do
        if widget == old then
            parent[i] = row
            title_bar.title_widget = text
            old:free(true)
            break
        end
    end
    parent:resetLayout()
    group:resetLayout()
end

--- title_bar: a TitleBar with a title. Without the logo if this KOReader builds them differently.
function Logo.add(title_bar)
    local ok, err = pcall(add, title_bar)
    if not ok then logger.warn("Ember: no logo:", err) end
end

--- Show the logo on an IconButton, which only knows KOReader's own icons. It keeps its icon if that fails.
function Logo.onButton(button)
    local ok, err = pcall(function()
        local image = IconWidget:new{ file = Logo.file, width = button.width, height = button.height }
        for i, widget in ipairs(button.horizontal_group) do
            if widget == button.image then
                button.horizontal_group[i], button.image = image, image
                widget:free()
                break
            end
        end
    end)
    if not ok then logger.warn("Ember: no logo:", err) end
end

return Logo
