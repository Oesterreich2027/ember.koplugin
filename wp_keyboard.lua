--[[--
A keyboard that looks like the Kindle Touch's own: white rounded keys on black,
four rows, numbers and signs behind "123". Used by the pop-up's dialogs only.

The keys themselves are KOReader's, so holding a letter for its accents, caps lock
(hold shift) and deleting to the start of the line (hold backspace) work as usual.

@module wp_keyboard
--]]

local Blitbuffer = require("ffi/blitbuffer")
local BottomContainer = require("ui/widget/container/bottomcontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local CenterContainer = require("ui/widget/container/centercontainer")
local InputText = require("ui/widget/inputtext")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local VirtualKeyboard = require("ui/widget/virtualkeyboard")
local logger = require("logger")
local time = require("ui/time")
local Screen = Device.screen

-- the names KOReader's keyboard knows these two keys by (glyphs of its symbol font)
local SHIFT = "\238\180\181"     -- U+ED35
local BACKSPACE = "\238\157\173" -- U+E76D
local ENTER = "⮠"

local WIDE = 1.4 -- the keys at the ends of the lower rows, in letter keys

-- One row of single-character keys. Each string: the row in one layer.
local function charRow(shifted, normal, sym_shifted, sym, popups)
    local util = require("util")
    local layers = {}
    for i, s in ipairs({ shifted, normal, sym_shifted, sym }) do layers[i] = util.splitToChars(s) end
    local row = {}
    for i = 1, #layers[2] do
        local upper, lower = layers[1][i], layers[2][i]
        -- the accents behind a letter, where this KOReader has them
        row[i] = { popups["_" .. upper .. "_"] or upper, popups["_" .. lower .. "_"] or lower, layers[3][i], layers[4][i] }
    end
    return row
end

local function buildKeys()
    local ok, popups = pcall(dofile, "frontend/ui/data/keyboardlayouts/keypopup/en_popup.lua")
    if not ok or type(popups) ~= "table" then popups = {} end
    local dot = popups.pco or "."
    local third = charRow("ZXCVBNM", "zxcvbnm", "°«»“”…–", ",?!'_#=", popups)
    table.insert(third, 1, { label = SHIFT, width = WIDE })
    table.insert(third, { label = BACKSPACE, width = WIDE })
    return {
        charRow("QWERTYUIOP", "qwertyuiop", "[]{}<>^|\\~", "1234567890", popups),
        charRow("ASDFGHJKL", "asdfghjkl", "¿+*€£$§`;", "-/:&@()\"%", popups),
        third,
        {
            { "123", "123", "ABC", "ABC", width = WIDE },
            { label = "space", " ", " ", " ", " ", width = 6.4 },
            { dot, dot, dot, dot, width = WIDE },
            { label = ENTER, "\n", "\n", "\n", "\n", width = WIDE },
        },
    }
end

local KindleKeyboard = VirtualKeyboard:extend{}

function KindleKeyboard:init()
    self.KEYS = buildKeys()
    self.shiftmode_keys = { [SHIFT] = true }
    self.symbolmode_keys = { ["123"] = true, ["ABC"] = true }
    self.utf8mode_keys = {}
    self.umlautmode_keys = {}
    self.min_layer, self.max_layer = 1, 4

    -- Sizes measured from photos of the Kindle Touch. The parent works the key size out from these.
    self.width = Screen:getWidth()
    self.key_padding = Screen:scaleBySize(11)
    self.side_padding = math.floor(self.width * 0.03)
    local row_height = Screen:scaleBySize(G_reader_settings:isTrue("keyboard_key_compact") and 48 or 58)
    self.board_height = #self.KEYS * row_height + self.key_padding
    self.height = self.board_height + 2 * self.side_padding

    self:initLayer(self.keyboard_layer)
    self.tap_interval_override = time.ms(G_reader_settings:readSetting("ges_tap_interval_on_keyboard_ms", 0))
    if Device:hasKeys() then
        self.key_events.Close = { { "Back" } }
    end
end

local function restyle(key, shift_on)
    local frame = key[1]
    frame.radius = Screen:scaleBySize(7)
    frame.background = shift_on and Blitbuffer.COLOR_LIGHT_GRAY or Blitbuffer.COLOR_WHITE
    key.focused_bordersize = Size.border.thick -- shown while a key is pressed
    -- bold label, without the little sign KOReader puts in the corner of some keys
    local center = frame[1]
    local size = #key.label > 1 and key.label:match("^%w+$") and 18 or 22
    if center[1].free then center[1]:free() end
    center[1] = TextWidget:new{
        text = key.label,
        face = Font:getFace("tfont", size),
        bold = true,
    }
end

-- Going to the signs and back starts without shift.
function KindleKeyboard:setLayer(key)
    if key == "Sym" then self.shiftmode, self.release_shift = false, nil end
    VirtualKeyboard.setLayer(self, key)
end

--- Let KOReader make the keys, then lay them out the Kindle's way.
function KindleKeyboard:addKeys()
    self.padding = self.side_padding
    VirtualKeyboard.addKeys(self)
    self.padding = 0 -- the accents popup uses it too

    local function gap(width) return HorizontalSpan:new{ width = width } end
    local function rowWidth(row, first, last)
        local width = (last - first) * self.key_padding
        for i = first, last do width = width + row[i].width end
        return width
    end
    local board_width = rowWidth(self.layout[4], 1, #self.layout[4])

    local rows = VerticalGroup:new{ allow_mirroring = false }
    for r, row in ipairs(self.layout) do
        local group = HorizontalGroup:new{ allow_mirroring = false }
        -- shift and backspace sit at the edges, the letters between them in the middle
        local side_gap = r == 3 and math.floor(
            (board_width - rowWidth(row, 2, #row - 1) - row[1].width - row[#row].width) / 2)
        for i, key in ipairs(row) do
            restyle(key, key.label ~= "ABC" and key[1].background == Blitbuffer.COLOR_LIGHT_GRAY)
            if i > 1 then
                table.insert(group, gap(side_gap and (i == 2 or i == #row) and side_gap or self.key_padding))
            end
            table.insert(group, key)
        end
        if r > 1 then table.insert(rows, VerticalSpan:new{ width = self.key_padding }) end
        table.insert(rows, group)
    end

    local frame = FrameContainer:new{
        margin = 0,
        bordersize = 0,
        padding = 0,
        radius = 0,
        background = Blitbuffer.COLOR_BLACK,
        allow_mirroring = false,
        CenterContainer:new{
            dimen = Geom:new{ w = self.width, h = self.board_height },
            rows,
        },
    }
    self[1] = BottomContainer:new{ dimen = Screen:getSize(), frame }
    frame.dimen = frame:getSize()
    self.dimen = frame.dimen
end

--- For InputDialog's inputtext_class: a text box that brings up this keyboard.
local KindleInputText = InputText:extend{}

function KindleInputText:initKeyboard()
    local ok, keyboard = pcall(KindleKeyboard.new, KindleKeyboard, {
        keyboard_layer = self.input_type == "number" and 4 or 2,
        inputbox = self,
    })
    if ok then
        self.key_events = {}
        self.keyboard = keyboard
    else
        -- a KOReader version whose keyboard is built differently: use its own
        logger.warn("Ember: Kindle keyboard failed:", keyboard)
        InputText.initKeyboard(self)
    end
end

return { Keyboard = KindleKeyboard, InputText = KindleInputText }
