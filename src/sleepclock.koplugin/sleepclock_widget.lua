--[[
The clock as it appears on the sleep screen: a face, an optional date and an
optional card behind them, placed on a full-screen transparent layer.
]]
local Blitbuffer = require("ffi/blitbuffer")
local Geom = require("ui/geometry")
local Size = require("ui/size")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local Draw = require("sleepclock_draw")
local Faces = require("sleepclock_faces")
local Screen = require("device").screen
local _ = require("gettext")

local floor = math.floor
local SCALE = { small = 0.75, medium = 1, large = 1.3 }

local ClockLayer = WidgetContainer:extend{
    config = nil,   -- see Engine:config()
    epoch = nil,    -- the time to show
    hidden = false,
}

function ClockLayer:init()
    self:setTime(self.epoch)
end

function ClockLayer:setTime(epoch)
    self.epoch = epoch
    self:build()
end

function ClockLayer:build()
    if self.group then self.group:free() end
    local c = self.config
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    local alone = c.alone
    local built_in = c.layout ~= "card" and not alone -- part of the picture, see sleepclock_compose
    local dark
    if built_in then
        dark = self.dark
    else
        dark = c.card == "black" or (c.card == "none" and not alone and self.light_letters)
    end
    self.card = not alone and not built_in and c.card ~= "none"
    local o = {
        unit = math.min(sw, sh) * (alone and 0.27 or 0.19) * SCALE[c.size],
        fg = dark and 255 or 0, bg = dark and 0 or 255,
        faint = dark and 40 or 228,
        halo = not alone and not built_in and c.card == "none",
        twelve = c.twelve,
        max_width = floor(sw * 0.84),
    }
    -- A wide face at a large size must still fit across a narrow screen.
    local t = os.date("*t", self.epoch)
    local face = Faces.get(c.face).build
    local clock = face(t, o)
    local w = clock:getSize().w
    -- Built in, it may take up to a quarter of the height (a bit more when large).
    local fit = math.min(1, o.max_width / w,
        built_in and sh * 0.21 * math.max(1, SCALE[c.size]) / clock:getSize().h or 1)
    if fit < 1 then
        clock:free()
        o.unit = o.unit * fit
        clock = face(t, o)
    end
    self.group = VerticalGroup:new{ align = "center" }
    local gap = VerticalSpan:new{ width = floor(o.unit * 0.12) }
    if c.asleep_since then
        self.group[#self.group + 1] = Faces.label(o, _("Asleep since"), 0.2)
        self.group[#self.group + 1] = gap
    end
    self.group[#self.group + 1] = clock
    if c.date then
        self.group[#self.group + 1] = gap
        self.group[#self.group + 1] = Faces.label(o, os.date("%A, %B ", self.epoch) .. t.day, 0.2)
    end
    local s = self.group:getSize()
    local pad = self.card and floor(o.unit * 0.28) or 0
    self.pad, self.o = pad, o
    local bw, bh = s.w + 2 * pad, s.h + 2 * pad
    local margin = floor(sh * (built_in and 0.035 or 0.06))
    if built_in and c.position ~= "top" then c.position = "bottom" end
    local y = (c.position == "top" and margin) or (c.position == "bottom" and sh - bh - margin) or floor((sh - bh) / 2)
    self.box = Geom:new{ x = floor((sw - bw) / 2), y = y, w = bw, h = bh }
end

--- The part of the screen the clock covers, with a little room for its edge.
function ClockLayer:region()
    local b, e = self.box, Size.line.thick * 2
    return Geom:new{ x = b.x - e, y = b.y - e, w = b.w + 2 * e, h = b.h + 2 * e }:intersect(self.dimen)
end

function ClockLayer:getSize() return self.dimen end

function ClockLayer:setTone(dark)
    if dark ~= self.dark then
        self.dark = dark
        self:build()
    end
end

-- Without a card, dark letters go on a light picture and light ones on a dark one.
function ClockLayer:matchPicture(bb, x, y)
    local b, sum, n = self.box, 0, 0
    for i = 1, 24 do
        for j = 1, 24 do
            local px, py = floor(x + b.x + b.w * i / 25), floor(y + b.y + b.h * j / 25)
            if px >= 0 and py >= 0 and px < bb:getWidth() and py < bb:getHeight() then
                sum, n = sum + bb:getPixel(px, py):getColor8().a, n + 1
            end
        end
    end
    local light_letters = n > 0 and sum / n < 128
    if light_letters ~= (self.light_letters or false) then
        self.light_letters = light_letters
        self:build()
    end
end

function ClockLayer:paintTo(bb, x, y)
    if self.hidden then return end
    if self.o.halo then self:matchPicture(bb, x, y) end
    local b, o = self.box, self.o
    if self.card then
        local r, e = floor(o.unit * 0.16), Size.line.thick
        Draw.roundRect(bb, x + b.x - e, y + b.y - e, b.w + 2 * e, b.h + 2 * e, r + e, o.fg)
        Draw.roundRect(bb, x + b.x, y + b.y, b.w, b.h, r, o.bg)
    end
    self.group:paintTo(bb, x + b.x + self.pad, y + b.y + self.pad)
end

function ClockLayer:free()
    if self.group then self.group:free() end
end

--- A tiny plain picture: stretched, it is the background when the clock is alone.
function ClockLayer.plainBackground(dark)
    local bb = Blitbuffer.new(3, 4, Blitbuffer.TYPE_BB8)
    bb:fill(dark and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE)
    return bb
end

return ClockLayer
