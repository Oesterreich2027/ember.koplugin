--[[--
The pop-up: laid out like KOReader's Wikipedia window (title bar with a menu, a
headline with an edit button, scrolling text, a row of buttons).

@module wp_window
--]]

local Blitbuffer = require("ffi/blitbuffer")
local ButtonTable = require("ui/widget/buttontable")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local IconButton = require("ui/widget/iconbutton")
local InputContainer = require("ui/widget/container/inputcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local Logo = require("wp_logo")
local ScrollHtmlWidget = require("ui/widget/scrollhtmlwidget")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local TitleBar = require("ui/widget/titlebar")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Screen = Device.screen

local CSS = [[
@page { margin: 0; font-family: 'Noto Sans'; }
body { margin: 0; line-height: 1.3; }
p { margin: 0 0 0.6em 0; }
h1, h2, h3, h4, h5, h6 { margin: 0.8em 0 0.3em 0; line-height: 1.2; }
h2 { font-size: 1.2em; } h3 { font-size: 1.1em; } h4, h5, h6 { font-size: 1em; }
blockquote, dd { margin: 0 1em; }
ol, ul, menu { margin: 0; padding: 0 1.7em; }
pre { white-space: pre-wrap; font-size: 0.85em; }
table { font-size: 0.85em; }
figcaption, p.embed { font-size: 0.85em; font-style: italic; }
p.note { font-size: 0.85em; font-style: italic; }
div.img { margin: 0.4em 0; }
div.r { margin: 0 0 0.8em 0; }
p.rt { margin: 0; font-weight: bold; }
p.rh { margin: 0; font-size: 0.8em; }
p.rs { margin: 0; font-size: 0.9em; }
]]

local WebWindow = InputContainer:extend{
    title = "",           -- title bar: the site or search engine
    headline = "",        -- the page title or the query
    long_headline_html = nil, -- put above the text when the headline doesn't fit on its line
    html = "",
    buttons = nil,        -- rows for ButtonTable
    large = true,         -- pages fill the screen, results leave a margin like Wikipedia's
    font_size = 20,
    start_page = nil,     -- text page to open at
    -- callbacks
    on_link = nil,        -- function(url)
    on_edit = nil,        -- tap on the edit button
    on_menu = nil,        -- tap on the menu icon
    on_text = nil,        -- function(selected text)
    on_link_hold = nil,   -- function(url, the word): long press on a link
    on_close = nil,       -- closed by the user (not replaced by another page)
}

-- How wide the text of a page is, between the frame and the scroll bar.
function WebWindow.getPageTextWidth()
    return Screen:getWidth() - 2 * (Size.margin.default + Size.border.window + Size.padding.large) - Screen:scaleBySize(6 + 12)
end

function WebWindow:init()
    local screen_w, screen_h = Screen:getWidth(), Screen:getHeight()
    local range = Geom:new{ x = 0, y = 0, w = screen_w, h = screen_h }
    self.dimen = range

    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
    end
    if Device:isTouchDevice() then
        local hold_pan_rate = G_reader_settings:readSetting("hold_pan_rate") or (Screen.low_pan_rate and 5.0 or 30.0)
        self.ges_events = {
            Tap = { GestureRange:new{ ges = "tap", range = range } },
            Swipe = { GestureRange:new{ ges = "swipe", range = range } },
            -- handled by HtmlBoxWidget, which calls args() with the selected text
            HoldStartText = { GestureRange:new{ ges = "hold", range = range } },
            HoldPanText = { GestureRange:new{ ges = "hold_pan", range = range, rate = hold_pan_rate } },
            HoldReleaseText = {
                GestureRange:new{ ges = "hold_release", range = range },
                args = function(text) self:onTextHeld(text) end,
            },
        }
    end

    local border = Size.border.window
    local width = self.large and screen_w - 2 * Size.margin.default or screen_w - Screen:scaleBySize(40)
    local height = self.large and screen_h - 2 * Size.margin.default or math.floor(screen_h * 0.85)
    local inner_width = width - 2 * border
    local content_width = inner_width - 2 * Size.padding.large

    local title_bar = TitleBar:new{
        width = inner_width,
        title = self.title,
        align = "center",
        with_bottom_line = true,
        bottom_v_padding = 0,
        left_icon = "appbar.menu",
        left_icon_tap_callback = function() self.on_menu() end,
        close_callback = function() self:onClose() end,
        show_parent = self,
    }
    Logo.add(title_bar)

    local icon_size = Screen:scaleBySize(32)
    local edit_button = IconButton:new{
        icon = "edit",
        width = icon_size,
        height = icon_size,
        padding = 0,
        padding_left = Size.padding.small,
        callback = function() self.on_edit() end,
        overlap_align = "right",
        show_parent = self,
    }
    Logo.onButton(edit_button)
    local headline = TextWidget:new{
        text = self.headline,
        face = Font:getFace("tfont", math.max(18, self.font_size)),
        bold = true,
        max_width = content_width - edit_button:getSize().w,
        padding = 0,
    }
    local html = self.html
    if self.long_headline_html and headline:isTruncated() then html = self.long_headline_html .. html end
    local headline_row = OverlapGroup:new{
        dimen = Geom:new{ w = content_width, h = math.max(headline:getSize().h, icon_size) },
        headline,
        edit_button,
    }

    self.button_width = inner_width - 2 * Size.padding.default
    local button_table = self:makeButtons(self.buttons)

    local gap = Size.padding.large
    local text_height = height - 2 * border - title_bar:getHeight() - headline_row:getSize().h
        - button_table:getSize().h - 3 * gap
    self.text_widget = ScrollHtmlWidget:new{
        html_body = html,
        css = CSS,
        default_font_size = Screen:scaleBySize(self.font_size),
        width = content_width,
        height = text_height,
        dialog = self,
        highlight_text_selection = true,
        html_link_tapped_callback = function(link)
            if link.uri then self.on_link(link.uri) end
        end,
    }

    local function centered(widget)
        return CenterContainer:new{ dimen = Geom:new{ w = inner_width, h = widget:getSize().h }, widget }
    end
    self.button_area = centered(button_table)
    self.frame = FrameContainer:new{
        radius = Size.radius.window,
        bordersize = border,
        padding = 0,
        margin = 0,
        background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new{
            align = "left",
            title_bar,
            VerticalSpan:new{ width = gap },
            centered(headline_row),
            VerticalSpan:new{ width = gap },
            centered(self.text_widget),
            VerticalSpan:new{ width = gap },
            self.button_area,
        },
    }
    self[1] = CenterContainer:new{ dimen = range, self.frame }

    -- come back to where we were, before the first paint
    if self.start_page and self.start_page > 1 then
        local box = self.text_widget.htmlbox_widget
        box:setPageNumber(math.min(self.start_page, box.page_count))
        self.text_widget:_updateScrollBar()
    end
end

function WebWindow:makeButtons(rows)
    return ButtonTable:new{ width = self.button_width, buttons = rows, zero_sep = true, show_parent = self }
end

--- Other buttons in place of the present ones; the same number of rows, please.
function WebWindow:setButtons(rows)
    if self.button_area[1].free then self.button_area[1]:free() end
    self.button_area[1] = self:makeButtons(rows)
    UIManager:setDirty(self, function() return "ui", self.frame.dimen end)
end

-- A long press on one word of a link is about the link; dragging over more words selects text.
function WebWindow:onTextHeld(text)
    local box = self.text_widget.htmlbox_widget
    if self.on_link_hold and box.hold_start_pos and not text:find("%S%s+%S") then
        local ok, link = pcall(box.getLinkByPosition, box, box.hold_start_pos)
        if ok and link and link.uri then return self.on_link_hold(link.uri, text) end
    end
    if self.on_text then self.on_text(text) end
end

--- Go to a page of the text; rects are marked there.
function WebWindow:showTextPage(number, rects)
    local box = self.text_widget.htmlbox_widget
    box:setPageNumber(math.max(1, math.min(box.page_count, number)))
    self.text_widget:_updateScrollBar()
    box.highlight_rects = rects
    box:freeBb()
    UIManager:setDirty(self, function() return "partial", self.frame.dimen end)
end

--- Look for text from the present page on, or from the one after (step 1) or before (-1) it, all the
-- way round. Shows and returns the page, or nil.
function WebWindow:find(text, step)
    local box = self.text_widget.htmlbox_widget
    local count, first = box.page_count, box.page_number + step
    for i = 0, count - 1 do
        local number = (first - 1 + i * (step < 0 and -1 or 1)) % count + 1
        local page = box.document:openPage(number)
        local quads = page:searchPageText(text)
        page:close()
        if quads and #quads > 0 then
            local rects = {}
            for _, q in ipairs(quads) do
                local x, y = math.min(q.ul_x, q.ll_x), math.min(q.ul_y, q.ur_y)
                table.insert(rects, Geom:new{ x = x, y = y, w = math.max(q.ur_x, q.lr_x) - x, h = math.max(q.ll_y, q.lr_y) - y })
            end
            self:showTextPage(number, rects)
            return number
        end
    end
end

--- The headings: { { title, page, depth } }
function WebWindow:getContents()
    local ok, toc = pcall(function() return self.text_widget.htmlbox_widget.document:getToc() end)
    return ok and toc or {}
end

function WebWindow:getTextPage()
    return self.text_widget.htmlbox_widget.page_number
end

function WebWindow:onShow()
    UIManager:setDirty(self, function() return "flashui", self.frame.dimen end)
    return true
end

function WebWindow:onCloseWidget()
    UIManager:setDirty(nil, function() return self.replaced and "ui" or "flashui", self.frame.dimen end)
end

function WebWindow:onClose()
    if self.on_close then self.on_close(self) end
    UIManager:close(self)
    return true
end

-- Links, scrolling and buttons were offered the tap first.
function WebWindow:onTap(_, ges)
    if ges.pos:notIntersectWith(self.frame.dimen) then self:onClose() end
    return true
end

-- North/south swipes are handled by the text; sideways ones turn its pages too.
function WebWindow:onSwipe(_, ges)
    if ges.direction == "west" then
        self.text_widget:scrollText(1)
    elseif ges.direction == "east" then
        self.text_widget:scrollText(-1)
    elseif ges.direction ~= "north" and ges.direction ~= "south" then
        UIManager:setDirty(nil, "full") -- diagonal: clear ghosting
        return false -- may be a screenshot gesture
    end
    return true
end

return WebWindow
