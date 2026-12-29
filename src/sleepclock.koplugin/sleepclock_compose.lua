--[[
Builds the clock into a sleep screen instead of laying it on top.

  framed  the whole sleep screen, a little smaller, with the clock above or below
  fade    the sleep screen at full size, melting into black or white at the clock

It works with any sleep screen, because it takes a picture of the finished
screen and arranges that. KOReader's own sleep screens never change, so their
picture is kept and an update only redraws the clock.
]]
local Blitbuffer = require("ffi/blitbuffer")
local Geom = require("ui/geometry")
local RenderImage = require("ui/renderimage")
local Widget = require("ui/widget/widget")
local Screen = require("device").screen

local floor = math.floor

local Composed = Widget:extend{
    child = nil,    -- KOReader's sleep screen, or nil to use what is already painted
    layer = nil,    -- the clock
    keep = nil,     -- set to hold on to the picture although what is below changes
}

function Composed:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
end

function Composed:getSize() return self.dimen end

-- Average gray along one edge of the picture, or around all of it.
local function averageGray(bb, side)
    local w, h, sum, n = bb:getWidth(), bb:getHeight(), 0, 0
    local function add(x, y)
        sum, n = sum + bb:getPixel(floor(x), floor(y)):getColor8().a, n + 1
    end
    for i = 0, 60 do
        for d = 0.01, 0.13, 0.03 do
            local x = i / 60 * (w - 1)
            if side ~= "bottom" then add(x, d * h) end
            if side ~= "top" then add(x, h - 1 - d * h) end
            if not side then
                add(d * w, i / 60 * (h - 1)); add(w - 1 - d * w, i / 60 * (h - 1))
            end
        end
    end
    return sum / n
end

function Composed:compose(bb, x, y)
    local layer, c = self.layer, self.layer.config
    local sw, sh = self.dimen.w, self.dimen.h
    local shot = Blitbuffer.new(sw, sh, bb:getType())
    shot:blitFrom(bb, 0, 0, x, y, sw, sh)
    if self.child then self.child:paintTo(shot, 0, 0) end

    local side = c.position == "top" and "top" or "bottom"
    local dark = c.card == "black"
    if c.card == "none" then dark = averageGray(shot, c.layout == "fade" and side or nil) < 128 end
    layer:setTone(dark)
    local paper = dark and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE
    local box = layer.box

    if c.layout == "fade" then
        -- Solid behind the clock, then an even slope back to the picture.
        local solid = (side == "top" and box.y + box.h or sh - box.y) + floor(sh * 0.02)
        local slope = floor(sh * 0.24)
        for i = 0, math.min(sh, solid + slope) - 1 do
            local t = math.max(0, math.min(1, (solid + slope - i) / slope))
            local amount = t * t * (3 - 2 * t)
            local row = side == "top" and i or sh - 1 - i
            if amount >= 1 then
                shot:paintRect(0, row, sw, 1, paper)
            elseif dark then
                shot:darkenRect(0, row, sw, 1, amount)
            else
                shot:lightenRect(0, row, sw, 1, amount)
            end
        end
        self.picture = shot
        return
    end

    local margin = floor(sh * 0.035)
    local top = side == "top" and box.y + box.h + margin or margin
    local bottom = side == "top" and sh - margin or box.y - margin
    local line = math.max(2, floor(sw * 0.0025))
    local scale = math.min((bottom - top) / sh, 0.9)
    local pw, ph = floor(sw * scale), floor(sh * scale)
    local small = RenderImage:scaleBlitBuffer(shot, pw, ph, true)
    local page = Blitbuffer.new(sw, sh, bb:getType())
    page:fill(paper)
    local px, py = floor((sw - pw) / 2), top + floor((bottom - top - ph) / 2)
    page:paintRect(px - line, py - line, pw + 2 * line, ph + 2 * line, Blitbuffer.Color8(dark and 150 or 60))
    page:blitFrom(small, px, py, 0, 0, pw, ph)
    small:free()
    self.picture = page
end

function Composed:paintTo(bb, x, y)
    if self.layer.hidden then
        -- No clock any more (low battery): the plain sleep screen again.
        if self.child then self.child:paintTo(bb, x, y) end
        return
    end
    -- Over a live screen (Reading Insights fills in its numbers late) the old
    -- picture may be out of date. We are only painted right after what is below.
    if not self.child and not self.keep then self:forget() end
    if not self.picture then self:compose(bb, x, y) end
    bb:blitFrom(self.picture, x, y, 0, 0, self.dimen.w, self.dimen.h)
    self.layer:paintTo(bb, x, y)
end

--- Take the picture again next time, when what is underneath has changed.
function Composed:forget()
    if self.picture then self.picture:free() end
    self.picture = nil
end

-- Events (like closing, which frees the cover) still have to reach the original.
function Composed:handleEvent(event)
    if self.child and self.child.handleEvent then return self.child:handleEvent(event) end
end

function Composed:free()
    self:forget()
    if self.child and self.child.free then self.child:free() end
end

return Composed
