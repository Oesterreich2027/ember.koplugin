--[[--
The window shown while something loads: what, how far, and a bar. A tap cancels.
The loading runs in a subprocess, which reports through a small file.

@module wp_progress
--]]

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local ProgressWidget = require("ui/widget/progresswidget")
local Screen = require("device").screen
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TrapWidget = require("ui/widget/trapwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")

local POLL_SECONDS = 1 -- e-ink: no more updates than that

local Progress = TrapWidget:extend{
    message = "",
    status = " ",
    hint = "",
    percentage = 0,
    file = nil, -- written by reporter()
}

function Progress:init()
    TrapWidget.init(self) -- catches taps, swipes and keys; without text it draws nothing itself
    self.invisible = nil
    self.poll = function() self:update() end
    self:build()
end

function Progress:build()
    if self.box then self.box:free() end
    local width = math.floor(Screen:getWidth() * 0.8)
    local function text(s, face, size)
        return TextBoxWidget:new{ text = s, face = Font:getFace(face, size), width = width, alignment = "center" }
    end
    self.box = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = Size.border.window,
        radius = Size.radius.window,
        padding = Size.padding.large,
        VerticalGroup:new{
            align = "center",
            text(self.message, "infofont", 20),
            VerticalSpan:new{ width = Size.padding.large },
            ProgressWidget:new{ width = width, height = Screen:scaleBySize(16), percentage = self.percentage,
                fillcolor = Blitbuffer.COLOR_BLACK },
            VerticalSpan:new{ width = Size.padding.default },
            text(self.status, "smallinfofont", 18),
            text(self.hint, "smallinfofont", 14),
        },
    }
    self[1] = CenterContainer:new{ dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }, self.box }
end

function Progress:onShow()
    UIManager:setDirty(self, function() return "ui", self.box.dimen end)
    UIManager:scheduleIn(POLL_SECONDS, self.poll)
    return true
end

-- The bar never goes back.
function Progress:set(percentage, status)
    self.percentage, self.status = math.max(self.percentage, math.min(1, percentage)), status
    self:build()
    UIManager:setDirty(self, function() return "ui", self.box.dimen end)
end

function Progress:update()
    local f = io.open(self.file, "rb")
    local percentage, status
    if f then
        percentage, status = (f:read("*a") or ""):match("^([%d%.]+)\t(.*)$")
        f:close()
    end
    percentage = tonumber(percentage)
    if percentage and (status ~= self.status or percentage ~= self.percentage) then
        self:set(percentage, status)
    end
    UIManager:scheduleIn(POLL_SECONDS, self.poll)
end

function Progress:onCloseWidget()
    UIManager:unschedule(self.poll)
    os.remove(self.file)
    os.remove(self.file .. ".new")
    os.remove(self.file .. ".jpg") -- see wp_images
    UIManager:setDirty(nil, function() return "ui", self.box.dimen end)
end

--- For the subprocess: a function(percentage 0..1, status).
function Progress.reporter(file, now)
    local last, last_stage = 0, nil
    return function(percentage, status)
        local t = now()
        local stage = status:gsub("[%d%.]+", "") -- a new stage is always told
        if t - last < 0.4 and stage == last_stage then return end
        last, last_stage = t, stage
        -- renamed when complete, so that nobody reads half a line
        local f = io.open(file .. ".new", "wb")
        if not f then return end
        f:write(string.format("%.3f\t%s", percentage, status))
        f:close()
        os.rename(file .. ".new", file)
    end
end

return Progress
