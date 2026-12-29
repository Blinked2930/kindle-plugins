--[[
The clock styles. Each one builds a small widget from:
  t       { hour = 0-23, min = 0-59 }
  o.unit  the size everything is measured from, in pixels
  o.fg / o.bg / o.mid   gray levels 0-255 (mid is for quiet details)
  o.halo  true when there is no card behind the clock, so shapes need an outline
  o.twelve, o.max_width
]]
local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local TextWidget = require("ui/widget/textwidget")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local Draw = require("sleepclock_draw")
local Screen = require("device").screen
local _ = require("gettext")

local floor = math.floor
local Faces = {}

local SANS, SANS_BOLD = "NotoSans-Regular.ttf", "NotoSans-Bold.ttf"
local SERIF, SERIF_BOLD, SERIF_ITALIC = "NotoSerif-Regular.ttf", "NotoSerif-Bold.ttf", "NotoSerif-Italic.ttf"

local function face(name, pixels)
    -- Font:getFace scales by screen density; undo that, sizes here are real pixels.
    return Font:getFace(name, math.max(6, pixels / (Screen:scaleBySize(1000) / 1000)))
end

-- Text in one gray level, with an outline when it sits straight on a picture.
local Label = Widget:extend{}
function Label:init()
    self.text_widget = TextWidget:new{ text = self.text, face = self.face, padding = 0,
        fgcolor = Blitbuffer.Color8(self.o.fg) }
    self.edge = self.o.halo and math.max(2, floor(math.min(self.o.unit * 0.022, self.pixels * 0.07) + 0.5)) or 0
    -- Shrinks long text to fit instead of cutting it off.
    local w = self.text_widget:getSize().w
    local room = self.o.max_width - 2 * self.edge
    if w > room and not self.shrunk then
        self.text_widget:free()
        self.shrunk = true
        self.face = face(self.font, self.pixels * room / w * 0.98)
        return self:init()
    end
end
function Label:getSize()
    local s = self.text_widget:getSize()
    return Geom:new{ w = s.w + 2 * self.edge, h = s.h + 2 * self.edge }
end
function Label:paintTo(bb, x, y)
    local e, tw = self.edge, self.text_widget
    x, y = floor(x), floor(y)
    if e > 0 then
        tw.fgcolor = Blitbuffer.Color8(self.o.bg)
        for i = 0, 15 do
            local a = i * math.pi / 8
            tw:paintTo(bb, x + e + floor(e * math.cos(a) + 0.5), y + e + floor(e * math.sin(a) + 0.5))
        end
        tw.fgcolor = Blitbuffer.Color8(self.o.fg)
    end
    tw:paintTo(bb, x + e, y + e)
end
function Label:free() self.text_widget:free() end

local function label(o, text, font, pixels)
    return Label:new{ o = o, text = text, font = font, pixels = pixels, face = face(font, pixels) }
end
Faces.label = function(o, text, scale, italic)
    return label(o, text, italic and SERIF_ITALIC or SANS, o.unit * scale)
end

-- A widget drawn by a function.
local Canvas = Widget:extend{}
function Canvas:getSize() return Geom:new{ w = self.width, h = self.height } end
function Canvas:paintTo(bb, x, y) self.draw(bb, floor(x), floor(y)) end

local function hourOf(t, o)
    if not o.twelve then return t.hour end
    return t.hour % 12 == 0 and 12 or t.hour % 12
end
local function digits(t, o)
    return string.format(o.twelve and "%d:%02d" or "%02d:%02d", hourOf(t, o), t.min)
end

-- Big and plain --------------------------------------------------------------
local function modern(t, o)
    return label(o, digits(t, o), SANS_BOLD, o.unit * 0.95)
end

-- Book type ------------------------------------------------------------------
local function classic(t, o)
    return label(o, digits(t, o), SERIF, o.unit * 0.95)
end

-- Clock with hands -----------------------------------------------------------
local function analog(numerals)
    return function(t, o)
        local size = floor(o.unit * 2.1)
        local labels = {}
        if numerals then
            local roman = { "I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X", "XI", "XII" }
            local plain = { fg = o.fg, bg = o.bg, unit = o.unit, max_width = size }
            for h = 1, 12 do labels[h] = label(plain, roman[h], SERIF_BOLD, size * 0.085) end
        end
        return Canvas:new{
            width = size, height = size,
            draw = function(bb, x, y)
                local r = size / 2
                local cx, cy = x + r, y + r
                Draw.disc(bb, cx, cy, r, o.fg)
                Draw.disc(bb, cx, cy, r - size * (numerals and 0.014 or 0.025), o.bg)
                if numerals then Draw.ring(bb, cx, cy, r - size * 0.03, size * 0.005, o.fg) end
                for i = 0, 59 do
                    local a = i * math.pi / 30
                    local s, c = math.sin(a), -math.cos(a)
                    if i % 5 == 0 then
                        if numerals then
                            local lb = labels[i == 0 and 12 or i / 5]
                            local d, ls = r * 0.77, lb:getSize()
                            lb:paintTo(bb, cx + s * d - ls.w / 2 + 0.5, cy + c * d - ls.h / 2 + 0.5)
                        else
                            local major = i % 15 == 0
                            Draw.line(bb, cx + s * r * 0.86, cy + c * r * 0.86,
                                cx + s * r * (major and 0.70 or 0.77), cy + c * r * (major and 0.70 or 0.77),
                                size * (major and 0.024 or 0.012), o.fg)
                        end
                    elseif numerals then
                        Draw.disc(bb, cx + s * r * 0.90, cy + c * r * 0.90, size * 0.004, o.fg)
                    end
                end
                local function hand(turn, length, width)
                    local a = turn * 2 * math.pi
                    local s, c = math.sin(a), -math.cos(a)
                    Draw.line(bb, cx - s * r * 0.12, cy - c * r * 0.12, cx + s * r * length, cy + c * r * length, width, o.fg)
                end
                hand((t.hour % 12 + t.min / 60) / 12, 0.46, size * (numerals and 0.026 or 0.036))
                hand(t.min / 60, numerals and 0.64 or 0.70, size * (numerals and 0.014 or 0.022))
                Draw.disc(bb, cx, cy, size * 0.032, o.fg)
                Draw.disc(bb, cx, cy, size * 0.012, o.bg)
            end,
            free = function() for _i, l in ipairs(labels) do l:free() end end,
        }
    end
end

-- Flip clock -----------------------------------------------------------------
local function flip(t, o)
    local h, w, gap = floor(o.unit * 1.15), floor(o.unit * 1.25), floor(o.unit * 0.12)
    local card = { fg = o.bg, bg = o.fg, unit = o.unit, max_width = floor(w * 0.86) }
    local hh = label(card, string.format(o.twelve and "%d" or "%02d", hourOf(t, o)), SANS_BOLD, o.unit * 0.86)
    local mm = label(card, string.format("%02d", t.min), SANS_BOLD, o.unit * 0.86)
    return Canvas:new{
        width = 2 * w + gap, height = h,
        draw = function(bb, x, y)
            for i, lb in ipairs({ hh, mm }) do
                local cx = x + (i - 1) * (w + gap)
                -- a thin edge keeps the cards visible on a dark picture
                if o.halo then Draw.roundRect(bb, cx, y, w, h, h * 0.12, o.bg) end
                local e = o.halo and math.max(2, o.unit * 0.018) or 0
                Draw.roundRect(bb, cx + e, y + e, w - 2 * e, h - 2 * e, h * 0.12, o.fg)
                local s = lb:getSize()
                lb:paintTo(bb, cx + (w - s.w) / 2, y + (h - s.h) / 2)
                bb:paintRect(cx, floor(y + h / 2 - o.unit * 0.008), w, math.max(2, floor(o.unit * 0.016)),
                    Blitbuffer.Color8(o.bg))
            end
        end,
        free = function() hh:free(); mm:free() end,
    }
end

-- Alarm clock digits ---------------------------------------------------------
--  a
-- f b      segments as x1,y1,x2,y2 on a 1 x 2 grid
--  g
-- e c
--  d
local SEG = { a = { 0, 0, 1, 0 }, b = { 1, 0, 1, 1 }, c = { 1, 1, 1, 2 }, d = { 0, 2, 1, 2 },
              e = { 0, 1, 0, 2 }, f = { 0, 0, 0, 1 }, g = { 0, 1, 1, 1 } }
local LIT = { [0] = "abcdef", "bc", "abged", "abgcd", "fgbc", "afgcd", "afgedc", "abc", "abcdefg", "abcdfg" }
local function segments(t, o)
    local th = o.unit * 0.105
    local dw, dh, gap = o.unit * 0.42, o.unit * 0.84, o.unit * 0.24
    local edge = o.halo and math.max(2, o.unit * 0.02) or 0
    local str = string.format("%02d%02d", hourOf(t, o), t.min)
    local colon = o.unit * 0.26
    local pad = th / 2 + edge
    return Canvas:new{
        width = floor(4 * dw + 2 * gap + colon + gap + 2 * pad), height = floor(dh + 2 * pad),
        draw = function(bb, x, y)
            local ox, oy = x + pad, y + pad
            local function each(fn)
                for i = 1, 4 do
                    local dx = ox + (i - 1) * dw + ({ 0, gap, gap + colon + gap, 2 * gap + colon + gap })[i]
                    local n = tonumber(str:sub(i, i))
                    if i == 1 and n == 0 and o.twelve then n = nil end
                    for name, s in pairs(SEG) do
                        fn(dx, s, n ~= nil and LIT[n]:find(name, 1, true) ~= nil)
                    end
                end
            end
            local function seg(dx, s, width, lum)
                local x1, y1 = dx + s[1] * dw, oy + s[2] * dh / 2
                local x2, y2 = dx + s[3] * dw, oy + s[4] * dh / 2
                local cut = th * 0.62 -- the small gaps where segments meet
                if y1 == y2 then x1, x2 = x1 + cut, x2 - cut else y1, y2 = y1 + cut, y2 - cut end
                Draw.line(bb, x1, y1, x2, y2, width, lum)
            end
            local mid = ox + 2 * dw + gap + (gap + colon) / 2
            local function dots(r, lum)
                Draw.disc(bb, mid, oy + dh * 0.29, r, lum)
                Draw.disc(bb, mid, oy + dh * 0.71, r, lum)
            end
            if o.halo then
                each(function(dx, s, on) if on then seg(dx, s, th + 2 * edge, o.bg) end end)
                dots(th * 0.62 + edge, o.bg)
            else
                each(function(dx, s, on) if not on then seg(dx, s, th, o.faint) end end)
            end
            each(function(dx, s, on) if on then seg(dx, s, th, o.fg) end end)
            dots(th * 0.62, o.fg)
        end,
    }
end

-- The time in words ----------------------------------------------------------
local HOURS = { "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven" }
local PAST = { [5] = "five past", [10] = "ten past", [15] = "quarter past", [20] = "twenty past",
    [25] = "twenty-five past", [30] = "half past" }
local TO = { [35] = "twenty-five to", [40] = "twenty to", [45] = "quarter to", [50] = "ten to", [55] = "five to" }

function Faces.inWords(t)
    local minutes = floor((t.hour * 60 + t.min + 2.5) / 5) * 5
    local m, h = minutes % 60, floor(minutes / 60)
    if TO[m] then h = h + 1 end
    h = h % 24
    local hour = h == 0 and "midnight" or h == 12 and "noon" or HOURS[h % 12]
    if m == 0 then
        if h == 0 or h == 12 then return hour, "" end
        return hour, "o'clock"
    end
    return PAST[m] or TO[m], hour
end

local function stack(...)
    local group = VerticalGroup:new{ align = "center" }
    for _i, w in ipairs({ ... }) do group[#group + 1] = w end
    return group
end

local function words(t, o)
    local first, second = Faces.inWords(t)
    if second == "" then return label(o, first, SERIF_ITALIC, o.unit * 0.62) end
    return stack(label(o, first, SERIF_ITALIC, o.unit * 0.42), label(o, second, SERIF_ITALIC, o.unit * 0.62))
end

-- The time as a place in a book ----------------------------------------------
local NUMBER = { "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten", "Eleven", "Twelve",
    "Thirteen", "Fourteen", "Fifteen", "Sixteen", "Seventeen", "Eighteen", "Nineteen", "Twenty",
    "Twenty-One", "Twenty-Two", "Twenty-Three" }
local function storybook(t, o)
    local h = hourOf(t, o)
    local rule = floor(o.unit * 0.9)
    return stack(
        label(o, h == 0 and "Prologue" or "Chapter " .. NUMBER[h], SERIF_BOLD, o.unit * 0.40),
        VerticalSpan:new{ width = floor(o.unit * 0.06) },
        Canvas:new{ width = rule, height = floor(o.unit * 0.12), draw = function(bb, x, y)
            local cy, r = y + o.unit * 0.06, o.unit * 0.028
            if o.halo then
                Draw.line(bb, x + r, cy, x + rule - r, cy, o.unit * 0.05, o.bg)
                Draw.disc(bb, x + rule / 2, cy, r * 2, o.bg)
            end
            Draw.line(bb, x + r, cy, x + rule / 2 - r * 3, cy, math.max(2, o.unit * 0.012), o.fg)
            Draw.line(bb, x + rule / 2 + r * 3, cy, x + rule - r, cy, math.max(2, o.unit * 0.012), o.fg)
            Draw.disc(bb, x + rule / 2, cy, r, o.fg)
        end },
        VerticalSpan:new{ width = floor(o.unit * 0.06) },
        label(o, t.min == 0 and "the first page" or "page " .. t.min, SERIF_ITALIC, o.unit * 0.34))
end

Faces.list = {
    { id = "modern",    name = _("Modern: 9:20, big and bold"), build = modern },
    { id = "classic",   name = _("Classic: 9:20 in book type"), build = classic },
    { id = "analog",    name = _("Analog: simple dial with hands"), build = analog(false) },
    { id = "roman",     name = _("Roman: dial with Roman numerals"), build = analog(true) },
    { id = "flip",      name = _("Flip clock: two cards"), build = flip },
    { id = "segments",  name = _("Alarm clock: digital segments"), build = segments },
    { id = "words",     name = _("Words: twenty past nine"), build = words },
    { id = "storybook", name = _("Storybook: Chapter Nine, page 20"), build = storybook },
}
function Faces.get(id)
    for _i, f in ipairs(Faces.list) do if f.id == id then return f end end
    return Faces.list[1]
end

return Faces
