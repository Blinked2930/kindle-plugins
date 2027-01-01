local Blitbuffer = require("ffi/blitbuffer")
local DataStorage = require("datastorage")
local Device = require("device")
local Dispatcher = require("dispatcher")
local DocSettings = require("docsettings")
local Event = require("ui/event")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local LuaSettings = require("luasettings")
local RenderText = require("ui/rendertext")
local Screen = Device.screen
local SpinWidget = require("ui/widget/spinwidget")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local util = require("util")
local _ = require("gettext")

local function T(str)
    if type(_) == "function" then
        return _(str)
    end
    local ok_g, g = pcall(require, "gettext")
    if ok_g and type(g) == "function" then
        _ = g
        return g(str)
    end
    return tostring(str or "")
end

local ok_sq3, SQ3 = pcall(require, "lua-ljsqlite3/init")

-- Default cutoffs. Pages outside them are kept and shown, marked as skimmed or
-- distracted, but are left out of every average and total.
local DEFAULT_MIN_PAGE_SECONDS = 3
local DEFAULT_MAX_PAGE_SECONDS = 180
local DEFAULT_MIN_WPM          = 50
local DEFAULT_MAX_WPM          = 800

-- Automatic cutoffs: 1.5 times the interquartile range beyond the quartiles of
-- the latest pages in any book.
local AUTO_LATEST_PAGES = 1000
local AUTO_MIN_PAGES    = 30

-- High-contrast E-Ink palette using KOReader's native grayscale constants
local C_BLACK    = Blitbuffer.COLOR_BLACK
local C_WHITE    = Blitbuffer.COLOR_WHITE
local C_CARD_BG  = Blitbuffer.COLOR_GRAY_E or Blitbuffer.COLOR_LIGHT_GRAY
local C_BAND_BG  = Blitbuffer.COLOR_GRAY_E or Blitbuffer.COLOR_LIGHT_GRAY
local C_BAR_FILL = Blitbuffer.COLOR_GRAY_D or Blitbuffer.COLOR_LIGHT_GRAY
local C_BORDER   = Blitbuffer.COLOR_GRAY_9 or Blitbuffer.COLOR_GRAY
local C_RING     = Blitbuffer.COLOR_GRAY_7 or Blitbuffer.COLOR_DARK_GRAY
local C_GRID     = Blitbuffer.COLOR_LIGHT_GRAY or Blitbuffer.COLOR_GRAY

local function round(x)
    return math.floor(x + 0.5)
end

local function utf8Len(text)
    if not text or text == "" then return 0 end
    local _stripped, count = text:gsub("[^\128-\191]", "")
    return count
end

-- Safe font lookup that NEVER returns nil.
local _dummy_face_cache = nil
local function makeDummyFace(size)
    if _dummy_face_cache then return _dummy_face_cache end
    local ok, face = pcall(function() return Font:getFace("smallinfofont", size or 12) end)
    if ok and face then
        _dummy_face_cache = face
        return face
    end
    return nil
end

local function safeGetFace(name, size)
    size = tonumber(size) or 12
    if size < 8 then size = 8 end
    if size > 40 then size = 40 end

    local try_sizes = { size, math.floor(size * 0.85), math.floor(size * 0.7), 12, 10 }
    for _i, sz in ipairs(try_sizes) do
        if sz >= 8 then
            local ok, face = pcall(function() return Font:getFace(name, sz) end)
            if ok and face then return face end
        end
    end

    for _i, fb_name in ipairs({ "smallinfofont", "cfont", "infofont", "tfont" }) do
        for _j, sz in ipairs({ size, 14, 12, 10 }) do
            local ok, face = pcall(function() return Font:getFace(fb_name, sz) end)
            if ok and face then return face end
        end
    end

    return makeDummyFace(12)
end

local function measureText(face, text)
    local sample = tostring(text or "Ag")
    if sample == "" then sample = "Ag" end
    local fsize = (face and face.size) or 12
    if fsize <= 0 then fsize = 12 end

    if not face or not RenderText.sizeUtf8Text then
        local w = math.ceil(utf8Len(sample) * fsize * 0.55)
        local h = math.max(math.floor(fsize * 1.15), 1)
        return w, h, math.floor(fsize * 0.82)
    end

    local ok, sz = pcall(function()
        return RenderText:sizeUtf8Text(0, 2000, face, sample, true)
    end)
    if not ok or type(sz) ~= "table" then
        local w = math.ceil(utf8Len(sample) * fsize * 0.55)
        local h = math.max(math.floor(fsize * 1.15), 1)
        return w, h, math.floor(fsize * 0.82)
    end

    local w = math.max(tonumber(sz.x) or 0, 1)
    local raw_top = tonumber(sz.y_top) or 0
    local raw_bot = tonumber(sz.y_bottom) or 0
    local ascent = math.max(raw_top, math.floor(fsize * 0.82))
    local descent = math.max(raw_bot, math.floor(fsize * 0.24))
    local h = math.max(ascent + descent, math.floor(fsize * 1.15), 1)
    return w, h, ascent
end

local function lineHeight(face)
    local _w, h = measureText(face, "Ag")
    h = tonumber(h) or 14
    if h < 1 then h = 14 end
    return h
end

local function drawTextTop(bb, x, top_y, face, text, color)
    if not text or text == "" then return 0 end
    if not face or not RenderText.renderUtf8Text then return 0 end
    local str = tostring(text)
    local _w, h, ascent = measureText(face, str)
    local baseline_y = math.floor(top_y + ascent + 0.5)
    pcall(function()
        RenderText:renderUtf8Text(bb, math.floor(x + 0.5), baseline_y, face, str, true, false, color or C_BLACK)
    end)
    return h
end

local function fillRoundedRect(bb, x, y, w, h, color, radius)
    if w <= 0 or h <= 0 then return end
    if bb.paintRoundedRect and radius and radius > 0 then
        local r = math.min(radius, math.floor(w / 2), math.floor(h / 2))
        local ok = pcall(function() bb:paintRoundedRect(x, y, w, h, color, r) end)
        if ok then return end
    end
    bb:paintRect(x, y, w, h, color)
end

local function strokeRoundedRect(bb, x, y, w, h, bw, color, radius)
    if w <= 0 or h <= 0 then return end
    if bb.paintBorder then
        local ok = false
        if radius and radius > 0 then
            local r = math.min(radius, math.floor(w / 2), math.floor(h / 2))
            ok = pcall(function() bb:paintBorder(x, y, w, h, bw, color, r, true) end)
            if not ok then
                ok = pcall(function() bb:paintBorder(x, y, w, h, bw, color) end)
            end
        else
            ok = pcall(function() bb:paintBorder(x, y, w, h, bw, color) end)
        end
        if not ok then
            bb:paintRect(x, y, w, bw, color)
            bb:paintRect(x, y + h - bw, w, bw, color)
            bb:paintRect(x, y, bw, h, color)
            bb:paintRect(x + w - bw, y, bw, h, color)
        end
    end
end

local function drawLine(bb, x1, y1, x2, y2, thickness, color)
    x1, y1 = math.floor(x1 + 0.5), math.floor(y1 + 0.5)
    x2, y2 = math.floor(x2 + 0.5), math.floor(y2 + 0.5)
    local half = math.floor(thickness / 2)

    if y1 == y2 then
        local lx = math.min(x1, x2)
        local lw = math.abs(x2 - x1) + thickness
        bb:paintRect(lx - half, y1 - half, lw, thickness, color)
        return
    end
    if x1 == x2 then
        local ty = math.min(y1, y2)
        local th = math.abs(y2 - y1) + thickness
        bb:paintRect(x1 - half, ty - half, thickness, th, color)
        return
    end

    local dx = math.abs(x2 - x1)
    local dy = math.abs(y2 - y1)
    local steps = math.max(dx, dy)
    local stride = math.max(1, math.floor(thickness / 2))
    for i = 0, steps, stride do
        local t = i / steps
        local x = math.floor(x1 + (x2 - x1) * t + 0.5)
        local y = math.floor(y1 + (y2 - y1) * t + 0.5)
        bb:paintRect(x - half, y - half, thickness, thickness, color)
    end
end

local function drawCircle(bb, cx, cy, r, color)
    fillRoundedRect(bb, cx - r, cy - r, r * 2 + 1, r * 2 + 1, color, r)
end

local function pointInRect(px, py, rect)
    if not rect then return false end
    return px >= rect.x and px <= (rect.x + rect.w) and py >= rect.y and py <= (rect.y + rect.h)
end

local function truncateTextToWidth(text, face, max_w)
    if not text or text == "" then return "" end
    local str = tostring(text)
    if max_w <= 12 then return "" end
    if measureText(face, str) <= max_w then
        return str
    end

    local chars = {}
    for ch in str:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        chars[#chars + 1] = ch
    end

    for len = #chars - 1, 1, -1 do
        local candidate = table.concat(chars, "", 1, len) .. "…"
        if measureText(face, candidate) <= max_w then
            return candidate
        end
    end
    return "…"
end

-- Draws text in a space max_w wide without cutting words off. Give several
-- wordings, longest first: the first that fits is used. If none does, the
-- shortest is drawn in a smaller size, and only as a last resort cut.
-- Returns the width drawn. align: "center" centres it in the space.
local function drawTextFit(bb, x, top_y, face, texts, max_w, color, align)
    if type(texts) ~= "table" then texts = { texts } end
    local use_text, use_face
    for _i, text in ipairs(texts) do
        if measureText(face, text) <= max_w then
            use_text, use_face = text, face
            break
        end
    end
    if not use_text then
        use_text, use_face = texts[#texts], face
        local size = face and face.orig_size
        if size and face.orig_font then
            for smaller = size - 1, math.max(8, math.floor(size * 0.75)), -1 do
                use_face = safeGetFace(face.orig_font, smaller)
                if measureText(use_face, use_text) <= max_w then break end
            end
        end
        use_text = truncateTextToWidth(use_text, use_face, max_w)
    end
    local w = measureText(use_face, use_text)
    if use_face ~= face then
        -- Keep the text on the line the full size would sit on.
        local _w, _h, ascent = measureText(face, "Ag")
        local _w2, _h2, small_ascent = measureText(use_face, "Ag")
        top_y = top_y + ascent - small_ascent
    end
    if align == "center" then x = x + math.floor((max_w - w) / 2) end
    drawTextTop(bb, x, top_y, use_face, use_text, color)
    return w
end

local function formatCommaInt(n)
    local s = tostring(math.floor(n + 0.5))
    local formatted = s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
    return formatted
end

local function formatDurationShort(minutes)
    if minutes <= 0 then
        return "0m"
    end
    if minutes < 1 then
        return "<1m"
    end
    minutes = math.floor(minutes + 0.5)
    if minutes < 60 then
        return string.format("%dm", minutes)
    end
    local h = math.floor(minutes / 60)
    local m = minutes % 60
    if m == 0 then
        return string.format("%dh", h)
    end
    return string.format("%dh %dm", h, m)
end

local MONTH_NAMES = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local function formatShortDay(day_str)
    if type(day_str) ~= "string" then return "" end
    local y, m, d = day_str:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    if not y then return day_str end
    local m_idx = tonumber(m) or 1
    local d_num = tonumber(d) or 1
    return string.format("%s %d", MONTH_NAMES[m_idx] or m, d_num)
end

-- 5-point centered triangular moving average for smooth trend line
local function computeSmoothedWPM(points)
    local n = #points
    local weights = { 1, 2, 3, 2, 1 }
    local smoothed = {}
    for i = 1, n do
        local weighted_sum = 0
        local weight_total = 0
        for offset = -2, 2 do
            local idx = i + offset
            if idx >= 1 and idx <= n then
                local w = weights[offset + 3]
                weighted_sum = weighted_sum + points[idx].wpm * w
                weight_total = weight_total + w
            end
        end
        smoothed[i] = weight_total > 0 and (weighted_sum / weight_total) or points[i].wpm
    end
    return smoothed
end

local function medianSlice(sorted, lo, hi)
    local len = hi - lo + 1
    if len <= 0 then
        return nil
    end
    if len % 2 == 1 then
        return sorted[lo + (len - 1) / 2]
    end
    local mid = lo + len / 2 - 1
    return (sorted[mid] + sorted[mid + 1]) / 2
end

local function quartilesOf(list)
    local n = #list
    if n == 0 then
        return nil, nil, nil
    end
    local copy = {}
    for i = 1, n do
        copy[i] = list[i]
    end
    table.sort(copy)
    local med = medianSlice(copy, 1, n)
    if n < 2 then
        return med, med, med
    end
    local q25 = medianSlice(copy, 1, math.floor(n / 2))
    local q75 = medianSlice(copy, math.ceil(n / 2) + 1, n)
    return q25, med, q75
end

-- ---------------------------------------------------------------------
-- Circadian Time-of-Day Velocity Windows
-- ---------------------------------------------------------------------
local CIRCADIAN_SLOTS = {
    { id = "morning",   label = T("Morning"),   short = "AM",   range = "05–11h" },
    { id = "afternoon", label = T("Afternoon"), short = "PM",   range = "12–16h" },
    { id = "evening",   label = T("Evening"),   short = "EVE",  range = "17–20h" },
    { id = "night",     label = T("Night"),     short = "NITE", range = "21–04h" },
}

local CIRCADIAN_BY_ID = {}
for _i, slot in ipairs(CIRCADIAN_SLOTS) do
    CIRCADIAN_BY_ID[slot.id] = slot
end

local function getCircadianSlotForHour(hour)
    if not hour then return nil end
    if hour >= 5 and hour < 12 then
        return "morning"
    elseif hour >= 12 and hour < 17 then
        return "afternoon"
    elseif hour >= 17 and hour < 21 then
        return "evening"
    else
        return "night"
    end
end

local function parseHourFromTimestamp(ts)
    if type(ts) ~= "string" then return nil end
    local h_str = ts:match("%d%d%d%d%-%d%d%-%d%d%s+(%d%d):")
    return h_str and tonumber(h_str) or nil
end

local function parseDayFromTimestamp(ts)
    if type(ts) ~= "string" then return nil end
    return ts:match("^(%d%d%d%d%-%d%d%-%d%d)")
end

local function getCurrentCircadianSlot()
    local hour = tonumber(os.date("%H")) or 12
    return getCircadianSlotForHour(hour)
end

-- The two tab buttons left of the close button. Returns their tap areas.
local function drawHeaderTabs(bb, close_x, top_y, block_h, scale, faces, heights, lbl1, lbl2, active_tab, wide)
    local gap = math.floor((wide and 6 or 4) * scale)
    local pad_h = math.floor((wide and 10 or 7) * scale)
    local h = math.max(math.floor(28 * scale), heights.label + math.floor(12 * scale))
    local y = top_y + math.floor((block_h - h) / 2)
    local w1 = measureText(faces.label, lbl1) + pad_h * 2
    local w2 = measureText(faces.label, lbl2) + pad_h * 2
    local x2 = close_x - math.floor(8 * scale) - w2
    local x1 = x2 - gap - w1

    local function drawTabPill(x, w, lbl, is_active)
        fillRoundedRect(bb, x, y, w, h, is_active and C_BLACK or C_CARD_BG, math.floor(7 * scale))
        strokeRoundedRect(bb, x, y, w, h, 1, is_active and C_BLACK or C_BORDER, math.floor(7 * scale))
        drawTextTop(bb, x + pad_h, y + math.floor((h - heights.label) / 2),
            faces.label, lbl, is_active and C_WHITE or C_BLACK)
    end
    drawTabPill(x1, w1, lbl1, active_tab == 1)
    drawTabPill(x2, w2, lbl2, active_tab == 2)

    return { x = x1, y = top_y, w = w1, h = block_h }, { x = x2, y = top_y, w = w2, h = block_h }
end

-- Which rows of a table to show. The tables remember this as self.table_view,
-- so that swiping up and down can page through them (see pageTable).
local function tableWindow(widget, count, max_visible, default_start)
    local last_start = math.max(1, count - max_visible + 1)
    local first = math.max(1, math.min(last_start, widget.table_start or default_start))
    widget.table_view = count > max_visible and { first = first, size = max_visible, last_start = last_start } or nil
    return first, math.min(count, first + max_visible - 1)
end

-- Places the two panels between a page's top cards and its bottom ones, on any
-- screen: the main one (a chart or table, which takes what is left) above or
-- below the other when there is height for both, else side by side if the
-- screen is wide. If even that is too tight, the bottom cards make room.
--   other_h: the second panel's height across the page
--   side_h:  its height at half the width
--   above:   the second panel goes above the main one
-- Returns the main panel's and the other's rectangle, whether they are side by
-- side, and the bottom cards' top and height (nil when left out).
local function layoutPanels(cx, cw, top_y, bottom_limit, scale, heights, gap, other_h, side_h, above)
    local est_card_h = math.floor(8 * scale) * 2 + heights.micro + heights.est_val + math.floor(4 * scale)
    local note_top = bottom_limit - heights.micro - math.floor(2 * scale)
    local est_card_y = note_top - gap - est_card_h
    local avail = est_card_y - gap - top_y
    local main_h = avail - other_h - gap
    local wide = Screen:getWidth() > Screen:getHeight()
    if not wide and main_h < math.floor(110 * scale) then
        est_card_y, est_card_h = nil, nil
        main_h = note_top - gap - top_y - other_h - gap
    end
    if not wide or main_h >= math.floor(190 * scale) then
        local main_y = above and top_y + other_h + gap or top_y
        local other_y = above and top_y or top_y + main_h + gap
        return { x = cx, y = main_y, w = cw, h = main_h },
            { x = cx, y = other_y, w = cw, h = other_h }, false, est_card_y, est_card_h
    end
    if avail < side_h then
        est_card_y, est_card_h = nil, nil
        avail = note_top - gap - top_y
    end
    local main_w = math.floor((cw - gap) * 0.55)
    local h = math.max(avail, side_h)
    return { x = cx, y = top_y, w = main_w, h = h },
        { x = cx + main_w + gap, y = top_y, w = cw - gap - main_w, h = h }, true, est_card_y, est_card_h
end

local function pageTable(widget, direction)
    local view = widget.table_view
    if not view then return end
    local first = view.first + (direction == "north" and view.size or -view.size)
    first = math.max(1, math.min(view.last_start, first))
    if first == view.first then return end
    widget.table_start = first
    UIManager:setDirty(widget, function() return "ui", widget.dimen end)
end

-- ---------------------------------------------------------------------
-- Full-screen 2-tab native E-Ink Analytics Dashboard (Current Book)
-- Tab 1: Speed Curve, KPIs, Chapter Extremes & Lifetime / Time Left
-- Tab 2: Session/Today, Circadian Velocity Profile, Fresh/Re-read & Chapter Table
-- ---------------------------------------------------------------------
local WPMGraphWidget = InputContainer:extend{
    title = "",
    author = "",
    stats = nil,
    metrics = nil,
    lifetime = nil,
    session = nil,
    reread = nil,
    time_left = nil,
    cutoffs = nil,
    current_chapter = "",
    current_page = nil,
    current_words = 0,
    total_pages = nil,
    active_tab = 1,
    covers_fullscreen = true,
}

function WPMGraphWidget:init()
    self.dimen = Geom:new{
        x = 0,
        y = 0,
        w = Screen:getWidth(),
        h = self.nav and self.nav.pageHeight() or Screen:getHeight(),
    }
    self.close_rect = { x = self.dimen.w - 60, y = 0, w = 60, h = 60 }
    self.render_failed = false
    self.ges_events = {
        TapAction = {
            GestureRange:new{
                ges = "tap",
                range = self.dimen,
            },
        },
        SwipeAction = {
            GestureRange:new{
                ges = "swipe",
                range = self.dimen,
            },
        },
    }
    if Device:hasKeys() then
        self.key_events = {
            Close = { { Device.input.group.Back } },
        }
    end
    if self.nav then self.nav.attach(self, "speed") end
end

function WPMGraphWidget:getSize()
    return self.dimen
end

function WPMGraphWidget:onShow()
    UIManager:setDirty(self, function()
        return "ui", self.dimen
    end)
    return true
end

function WPMGraphWidget:switchTab(tab_idx)
    if self.active_tab ~= tab_idx then
        self.active_tab = tab_idx
        self.table_view = nil -- set again when a table is drawn
        UIManager:setDirty(self, function()
            return "ui", self.dimen
        end)
    end
end

function WPMGraphWidget:onTapAction(_arg, ges)
    if self.render_failed then
        return self:onClose()
    end
    if ges and ges.pos then
        local px, py = ges.pos.x, ges.pos.y
        if pointInRect(px, py, self.close_rect) then
            return self:onClose()
        end
        if pointInRect(px, py, self.tab1_rect) then
            self:switchTab(1)
            return true
        end
        if pointInRect(px, py, self.tab2_rect) then
            self:switchTab(2)
            return true
        end
    end
    self:switchTab(self.active_tab == 1 and 2 or 1)
    return true
end

function WPMGraphWidget:onSwipeAction(_arg, ges)
    if self.render_failed then
        return self:onClose()
    end
    if ges and ges.direction then
        if ges.direction == "west" then
            self:switchTab(2)
            return true
        elseif ges.direction == "east" then
            self:switchTab(1)
            return true
        end
        pageTable(self, ges.direction)
    end
    return true
end

function WPMGraphWidget:onClose()
    UIManager:close(self)
    UIManager:setDirty("all", "ui")
    return true
end

function WPMGraphWidget:buildChapterHighlights(chap_list)
    if #chap_list == 0 then
        return {}
    end

    local sorted = {}
    for i, ch in ipairs(chap_list) do
        sorted[i] = ch
    end
    table.sort(sorted, function(a, b) return a.wpm > b.wpm end)

    local fastest = sorted[1]
    local slowest = sorted[#sorted]
    local current = nil
    for _i, ch in ipairs(sorted) do
        if ch.is_current then
            current = ch
            break
        end
    end

    local picked = {}
    local seen = {}

    local function addRole(ch, role)
        if not ch then return end
        if seen[ch.title] then
            seen[ch.title].role = seen[ch.title].role .. " · " .. role
            return
        end
        local item = {
            title = ch.title,
            wpm = ch.wpm,
            pages = ch.pages,
            is_current = ch.is_current,
            role = role,
        }
        seen[ch.title] = item
        picked[#picked + 1] = item
    end

    addRole(current, T("CURRENT"))
    addRole(fastest, T("FASTEST"))
    if #sorted > 1 then
        addRole(slowest, T("SLOWEST"))
    end

    if #picked < 3 and #sorted >= 3 then
        local middle = sorted[math.ceil(#sorted / 2)]
        if not seen[middle.title] then
            addRole(middle, T("MEDIAN PACE"))
        end
    end

    return picked
end

function WPMGraphWidget:renderSpeedKPIs(bb, cx, kpi_y, cw, scale, faces, heights, book_wpm, avg_wpp, recent_wpm, recent_delta, recent_count, peak_wpm, peak_page)
    local micro_face   = faces.micro
    local kpi_val_face = faces.kpi_val
    local micro_h      = heights.micro
    local kpi_val_h    = heights.kpi_val

    local kpi_pad_v = math.floor(9 * scale)
    local kpi_pad_h = math.floor(8 * scale)
    local kpi_line_gap = math.floor(4 * scale)
    local kpi_h = kpi_pad_v * 2 + micro_h + kpi_val_h + micro_h + kpi_line_gap * 2
    local kpi_gap = math.floor(8 * scale)
    local card_w = math.floor((cw - 3 * kpi_gap) / 4)

    local delta_str
    if recent_delta > 0 then
        delta_str = string.format("+%d vs book avg", recent_delta)
    elseif recent_delta < 0 then
        delta_str = string.format("%d vs book avg", recent_delta)
    else
        delta_str = T("On book avg")
    end

    local lt = self.lifetime
    local book_sub = string.format("%d words / pg", avg_wpp)
    if lt and lt.lifetime_wpm and lt.lifetime_wpm > 0 and (lt.books_count or 0) > 1 then
        local lt_pct = round((book_wpm / lt.lifetime_wpm - 1) * 100)
        local sign = lt_pct >= 0 and "+" or ""
        book_sub = {
            string.format("All-time %d (%s%d%%)", lt.lifetime_wpm, sign, lt_pct),
            string.format("%s%d%% vs all-time", sign, lt_pct),
        }
    end

    local s = self.stats
    local kpis = {
        { label = T("BOOK AVERAGE"), value = string.format("%d WPM", book_wpm), sub = book_sub },
        { label = string.format(T("LAST %d PAGES"), recent_count),
          value = string.format("%d WPM", recent_wpm), sub = delta_str },
        { label = T("FASTEST PAGE"), value = string.format("%d WPM", peak_wpm),
          sub = string.format(T("Page %d"), peak_page) },
        { label = T("WORDS READ"), value = formatCommaInt(s.total_words),
          sub = string.format("%d pgs · %s", s.pages_logged, formatDurationShort(s.total_seconds / 60)) },
    }

    for idx, kpi in ipairs(kpis) do
        local kx = cx + (idx - 1) * (card_w + kpi_gap)
        fillRoundedRect(bb, kx, kpi_y, card_w, kpi_h, C_CARD_BG, math.floor(8 * scale))
        strokeRoundedRect(bb, kx, kpi_y, card_w, kpi_h, 1, C_BORDER, math.floor(8 * scale))

        local max_text_w = card_w - kpi_pad_h * 2
        local y1 = kpi_y + kpi_pad_v
        local y2 = y1 + micro_h + kpi_line_gap
        local y3 = y2 + kpi_val_h + kpi_line_gap
        drawTextFit(bb, kx + kpi_pad_h, y1, micro_face, kpi.label, max_text_w, C_BLACK)
        drawTextFit(bb, kx + kpi_pad_h, y2, kpi_val_face, kpi.value, max_text_w, C_BLACK)
        drawTextFit(bb, kx + kpi_pad_h, y3, micro_face, kpi.sub, max_text_w, C_BLACK)
    end

    return kpi_h
end

function WPMGraphWidget:renderSpeedChart(bb, cx, chart_card_y, cw, chart_card_h, scale, faces, heights, history, book_wpm, peak_wpm, low_wpm)
    local label_face = faces.label
    local micro_face = faces.micro
    local label_h    = heights.label
    local micro_h    = heights.micro
    local micro_ascent = heights.micro_ascent

    fillRoundedRect(bb, cx, chart_card_y, cw, chart_card_h, C_WHITE, math.floor(10 * scale))
    strokeRoundedRect(bb, cx, chart_card_y, cw, chart_card_h, 1, C_BORDER, math.floor(10 * scale))

    local chart_pad = math.floor(12 * scale)
    local title_row_y = chart_card_y + chart_pad
    drawTextTop(bb, cx + chart_pad, title_row_y, label_face, T("SPEED OVER PAGES"), C_BLACK)

    -- Pages that don't count: a ring each, between the counted pages they were read between.
    local rings, skimmed, distracted, counted = {}, 0, 0, 0
    for _i, entry in ipairs(self.all_pages or {}) do
        if entry.excluded then
            rings[#rings + 1] = { after = counted, wpm = entry.wpm }
            if entry.excluded == "skimmed" then skimmed = skimmed + 1 else distracted = distracted + 1 end
        else
            counted = counted + 1
        end
    end
    local ring_r = math.max(4, math.floor(4 * scale))
    local function drawRing(x, y)
        drawCircle(bb, x, y, ring_r, C_RING)
        drawCircle(bb, x, y, ring_r - math.max(1, math.floor(1.5 * scale)), C_WHITE)
    end
    if #rings > 0 then
        local title_w = measureText(label_face, T("SPEED OVER PAGES"))
        local room = cw - chart_pad * 2 - title_w - math.floor(24 * scale) - ring_r * 2
        local texts = {
            string.format(T("%d skimmed · %d distracted, not in averages"), skimmed, distracted),
            string.format(T("%d skimmed · %d distracted"), skimmed, distracted),
            string.format(T("%d not counted"), #rings),
        }
        local text = texts[#texts]
        for _i, option in ipairs(texts) do
            if measureText(micro_face, option) <= room then text = option; break end
        end
        local text_x = cx + cw - chart_pad - measureText(micro_face, text)
        local text_y = title_row_y + math.floor((label_h - micro_h) / 2)
        drawTextTop(bb, text_x, text_y, micro_face, text, C_BLACK)
        drawRing(text_x - ring_r - math.floor(6 * scale), text_y + math.floor(micro_ascent * 0.56))
    end

    local legend_row_y = title_row_y + label_h + math.floor(8 * scale)
    local leg_items = {
        { kind = "trend", text = { T("Smoothed trend"), T("Trend") } },
        { kind = "bar",   text = { T("Page WPM"), T("Page") } },
        { kind = "avg",   text = { string.format(T("Book avg (%d WPM)"), book_wpm), T("Book avg") } },
    }
    local leg_area_x = cx + chart_pad
    local leg_area_w = cw - chart_pad * 2
    local leg_col_w = math.floor(leg_area_w / #leg_items)
    local cap_mid_y = legend_row_y + math.floor(micro_ascent * 0.56)
    local swatch_w = math.floor(22 * scale)
    local swatch_text_gap = math.floor(7 * scale)

    for idx, item in ipairs(leg_items) do
        local col_x = leg_area_x + (idx - 1) * leg_col_w
        if item.kind == "trend" then
            local line_t = math.max(3, math.floor(2.5 * scale))
            local dot_r = math.max(3, math.floor(3.5 * scale))
            bb:paintRect(col_x, cap_mid_y - math.floor(line_t / 2), swatch_w, line_t, C_BLACK)
            drawCircle(bb, col_x + math.floor(swatch_w / 2), cap_mid_y, dot_r, C_BLACK)
            drawCircle(bb, col_x + math.floor(swatch_w / 2), cap_mid_y, math.max(1, math.floor(1.2 * scale)), C_WHITE)
        elseif item.kind == "bar" then
            local bw = math.floor(12 * scale)
            local bh = math.floor(11 * scale)
            local bx = col_x + math.floor((swatch_w - bw) / 2)
            local by = cap_mid_y - math.floor(bh / 2)
            fillRoundedRect(bb, bx, by, bw, bh, C_BAR_FILL, 2)
            strokeRoundedRect(bb, bx, by, bw, bh, 1, C_BLACK, 2)
        else
            local dash_t = math.max(2, math.floor(2 * scale))
            local dash_w = math.floor(8 * scale)
            bb:paintRect(col_x, cap_mid_y - math.floor(dash_t / 2), dash_w, dash_t, C_BLACK)
            bb:paintRect(col_x + swatch_w - dash_w, cap_mid_y - math.floor(dash_t / 2), dash_w, dash_t, C_BLACK)
        end
        local text_x = col_x + swatch_w + swatch_text_gap
        local max_leg_txt_w = leg_col_w - swatch_w - swatch_text_gap - math.floor(6 * scale)
        drawTextFit(bb, text_x, legend_row_y, micro_face, item.text, max_leg_txt_w, C_BLACK)
    end

    local max_points = 80
    local points = {}
    if #history <= max_points then
        for _i, entry in ipairs(history) do
            points[#points + 1] = { page = entry.page, wpm = entry.wpm, chapter = entry.chapter }
        end
    else
        local bin_size = math.ceil(#history / max_points)
        for i = 1, #history, bin_size do
            local sum_w, sum_s = 0, 0
            local last_idx = math.min(i + bin_size - 1, #history)
            for j = i, last_idx do
                sum_w = sum_w + history[j].words
                sum_s = sum_s + history[j].seconds
            end
            local bin_wpm = sum_s > 0 and round((sum_w / sum_s) * 60) or 0
            points[#points + 1] = { page = history[last_idx].page, wpm = bin_wpm, chapter = history[last_idx].chapter }
        end
    end

    local smoothed = computeSmoothedWPM(points)

    local y_min = math.max(0, math.floor((low_wpm - 20) / 25) * 25)
    local y_max = math.ceil((peak_wpm + 20) / 25) * 25
    if y_max - y_min < 50 then y_max = y_min + 50 end
    local y_range = y_max - y_min

    local max_y_lbl_w = measureText(micro_face, tostring(y_max))
    local y_label_gap = math.floor(14 * scale)
    local y_axis_w = max_y_lbl_w + y_label_gap + math.floor(4 * scale)
    local x_axis_h = micro_h + math.floor(10 * scale)

    local plot_x = cx + chart_pad + y_axis_w
    local plot_y = legend_row_y + micro_h + math.floor(12 * scale)
    local plot_w = cw - chart_pad * 2 - y_axis_w
    local plot_h = math.max(40, chart_card_h - (plot_y - chart_card_y) - chart_pad - x_axis_h)

    local n = #points
    local side_inset = math.floor(12 * scale)
    local step_x = n > 1 and ((plot_w - side_inset * 2) / (n - 1)) or 0
    local bar_w = n > 1 and math.max(4, math.min(math.floor(18 * scale), math.floor(step_x * 0.58))) or math.floor(20 * scale)

    local coords = {}
    for i, pt in ipairs(points) do
        local px = n > 1 and (plot_x + side_inset + round((i - 1) * step_x)) or (plot_x + math.floor(plot_w / 2))
        coords[i] = { x = px, wpm = pt.wpm, smooth = smoothed[i], chapter = pt.chapter, page = pt.page }
    end

    local bands = {}
    for i, c in ipairs(coords) do
        local left_edge = (i == 1) and plot_x or math.floor((coords[i - 1].x + c.x) / 2)
        local right_edge = (i == n) and (plot_x + plot_w) or math.floor((c.x + coords[i + 1].x) / 2)
        local last_band = bands[#bands]
        if last_band and last_band.chapter == c.chapter then
            last_band.x2 = right_edge
        else
            bands[#bands + 1] = { chapter = c.chapter, x1 = left_edge, x2 = right_edge, index = #bands + 1 }
        end
    end

    local show_band_headers = (#bands >= 2 and #bands <= 6)
    for _i, band in ipairs(bands) do
        local bw = band.x2 - band.x1
        if band.index % 2 == 0 and bw > 0 then
            bb:paintRect(band.x1, plot_y, bw, plot_h, C_BAND_BG)
        end
        if band.index > 1 then
            bb:paintRect(band.x1, plot_y + 4, 1, plot_h - 8, C_BORDER)
        end
        if show_band_headers and bw >= math.floor(42 * scale) then
            local band_lbl = truncateTextToWidth(band.chapter, micro_face, bw - math.floor(10 * scale))
            drawTextTop(bb, band.x1 + math.floor(5 * scale), plot_y + math.floor(3 * scale), micro_face, band_lbl, C_BLACK)
        end
    end

    for step_idx = 0, 4 do
        local ratio = step_idx / 4
        local val = round(y_min + y_range * (1 - ratio))
        local gy = plot_y + round(plot_h * ratio)
        bb:paintRect(plot_x, gy, plot_w, 1, step_idx == 4 and C_BLACK or C_GRID)
        local val_str = tostring(val)
        local val_w = measureText(micro_face, val_str)
        local lbl_x = math.max(cx + 4, plot_x - val_w - y_label_gap)
        drawTextTop(bb, lbl_x, gy - math.floor(micro_ascent * 0.56), micro_face, val_str, C_BLACK)
    end
    bb:paintRect(plot_x, plot_y, 1, plot_h, C_BLACK)

    local top_headroom = show_band_headers and (micro_h + math.floor(14 * scale)) or (micro_h + math.floor(8 * scale))
    local usable_h = math.max(20, plot_h - top_headroom - 4)
    local function wpmToY(val)
        local clamped = math.max(y_min, math.min(y_max, val))
        return plot_y + plot_h - math.floor(((clamped - y_min) / y_range) * usable_h + 3)
    end

    local peak_coord = coords[1]
    for i = 1, n do
        local c = coords[i]
        c.raw_y = wpmToY(c.wpm)
        c.smooth_y = wpmToY(c.smooth)
        if c.wpm > peak_coord.wpm then peak_coord = c end
        local bh = (plot_y + plot_h) - c.raw_y
        if bh > 1 then
            local bx = c.x - math.floor(bar_w / 2)
            fillRoundedRect(bb, bx, c.raw_y, bar_w, bh, C_BAR_FILL, 2)
            if bar_w >= 6 and bh >= 4 then
                strokeRoundedRect(bb, bx, c.raw_y, bar_w, bh, 1, C_BORDER, 2)
            end
        end
    end

    local avg_y = wpmToY(book_wpm)
    local avg_lbl = string.format("Avg %d", book_wpm)
    local aw, ah = measureText(micro_face, avg_lbl)
    local badge_pad_x = math.floor(5 * scale)
    local badge_pad_y = math.floor(2 * scale)
    local badge_w = aw + badge_pad_x * 2
    local badge_h = ah + badge_pad_y * 2
    local badge_x = plot_x + plot_w - badge_w - math.floor(4 * scale)
    local badge_y = math.max(plot_y + 2, math.min(plot_y + plot_h - badge_h - 2, avg_y - math.floor(badge_h / 2)))
    local avg_dash_w = math.max(6, math.floor(10 * scale))
    local avg_dash_step = math.max(12, math.floor(18 * scale))
    local avg_dash_t = math.max(2, math.floor(2 * scale))
    local dash_limit_x = badge_x - math.floor(4 * scale) - avg_dash_w
    for dash_x = plot_x + 2, dash_limit_x, avg_dash_step do
        bb:paintRect(dash_x, avg_y - math.floor(avg_dash_t / 2), avg_dash_w, avg_dash_t, C_BLACK)
    end

    local trend_t = math.max(3, math.floor(2.5 * scale))
    for i = 1, n - 1 do
        drawLine(bb, coords[i].x, coords[i].smooth_y, coords[i + 1].x, coords[i + 1].smooth_y, trend_t, C_BLACK)
    end
    if n <= 45 then
        local dot_r = math.max(3, math.floor(3.5 * scale))
        local inner_r = math.max(1, math.floor(1.2 * scale))
        for i = 1, n do
            drawCircle(bb, coords[i].x, coords[i].smooth_y, dot_r, C_BLACK)
            drawCircle(bb, coords[i].x, coords[i].smooth_y, inner_r, C_WHITE)
        end
    end

    local per_point = #history > max_points and math.ceil(#history / max_points) or 1
    for _i, ring in ipairs(rings) do
        local at = math.max(1, math.min(n, (ring.after + 0.5) / per_point + 0.5))
        local left = coords[math.floor(at)]
        local right = coords[math.ceil(at)]
        drawRing(round(left.x + (right.x - left.x) * (at - math.floor(at))), wpmToY(ring.wpm))
    end

    fillRoundedRect(bb, badge_x, badge_y, badge_w, badge_h, C_WHITE, 4)
    strokeRoundedRect(bb, badge_x, badge_y, badge_w, badge_h, 1, C_BLACK, 4)
    drawTextTop(bb, badge_x + badge_pad_x, badge_y + badge_pad_y, micro_face, avg_lbl, C_BLACK)

    if peak_coord and n >= 2 then
        local peak_lbl = string.format("▲ %d", peak_coord.wpm)
        local pw, ph = measureText(micro_face, peak_lbl)
        local p_pad_x = math.floor(4 * scale)
        local p_pad_y = math.floor(1 * scale)
        local p_box_w = pw + p_pad_x * 2
        local p_box_h = ph + p_pad_y * 2
        local px = math.max(plot_x + 4, math.min(plot_x + plot_w - p_box_w - 4, peak_coord.x - math.floor(p_box_w / 2)))
        local min_py = show_band_headers and (plot_y + micro_h + math.floor(5 * scale)) or (plot_y + 3)
        local py = math.max(min_py, peak_coord.raw_y - p_box_h - math.floor(3 * scale))
        fillRoundedRect(bb, px, py, p_box_w, p_box_h, C_WHITE, 3)
        drawTextTop(bb, px + p_pad_x, py + p_pad_y, micro_face, peak_lbl, C_BLACK)
    end

    local x_lbl_y = plot_y + plot_h + math.floor(7 * scale)
    local tick_count = math.min(5, n)
    local drawn_x = -999
    for t = 1, tick_count do
        local idx = (tick_count == 1) and 1 or round(1 + (t - 1) * (n - 1) / (tick_count - 1))
        local c = coords[idx]
        local lbl = "Page " .. tostring(c.page)
        local lbl_w = measureText(micro_face, lbl)
        local lx = math.max(plot_x, math.min(plot_x + plot_w - lbl_w, c.x - math.floor(lbl_w / 2)))
        if lx - drawn_x >= math.floor(14 * scale) then
            bb:paintRect(c.x, plot_y + plot_h, 1, math.floor(5 * scale), C_BLACK)
            drawTextTop(bb, lx, x_lbl_y, micro_face, lbl, C_BLACK)
            drawn_x = lx + lbl_w
        end
    end
end

function WPMGraphWidget:renderSpeedChapters(bb, cx, chap_card_y, cw, chap_card_h, scale, faces, heights, display_chaps, max_chap_wpm)
    local body_face  = faces.body
    local label_face = faces.label
    local micro_face = faces.micro
    local body_h  = heights.body
    local label_h = heights.label
    local micro_h = heights.micro

    fillRoundedRect(bb, cx, chap_card_y, cw, chap_card_h, C_CARD_BG, math.floor(10 * scale))
    strokeRoundedRect(bb, cx, chap_card_y, cw, chap_card_h, 1, C_BORDER, math.floor(10 * scale))

    local chap_pad = math.floor(11 * scale)
    local bar_h = math.max(6, math.floor(6 * scale))
    local text_to_bar_gap = math.floor(4 * scale)
    local row_gap = math.floor(8 * scale)
    local chap_row_h = body_h + text_to_bar_gap + bar_h + row_gap

    local ch_x = cx + chap_pad
    local ch_w = cw - chap_pad * 2
    local ch_title_y = chap_card_y + chap_pad
    drawTextTop(bb, ch_x, ch_title_y, label_face, T("CHAPTER PACE HIGHLIGHTS"), C_BLACK)

    local ch_rows_y = ch_title_y + label_h + math.floor(8 * scale)
    for idx, ch in ipairs(display_chaps) do
        local row_top = ch_rows_y + (idx - 1) * chap_row_h
        local metric_txt = string.format("[%s]  %d WPM  (%d pgs)", ch.role, ch.wpm, ch.pages)
        local prefix = ch.is_current and "▸ " or ""
        if measureText(body_face, prefix .. ch.title) + measureText(micro_face, metric_txt) > ch_w - math.floor(18 * scale) then
            metric_txt = string.format("[%s]  %d WPM", ch.role, ch.wpm) -- leave more room for the title
        end
        local metric_w = measureText(micro_face, metric_txt) + math.floor(6 * scale)
        local name_txt = truncateTextToWidth(prefix .. ch.title, body_face, ch_w - metric_w - math.floor(12 * scale))
        drawTextTop(bb, ch_x, row_top, body_face, name_txt, C_BLACK)
        drawTextTop(bb, ch_x + ch_w - metric_w, row_top + math.floor((body_h - micro_h) / 2), micro_face, metric_txt, C_BLACK)

        local track_y = row_top + body_h + text_to_bar_gap
        fillRoundedRect(bb, ch_x, track_y, ch_w, bar_h, C_WHITE, 3)
        strokeRoundedRect(bb, ch_x, track_y, ch_w, bar_h, 1, C_BORDER, 3)
        local fill_w = math.max(8, math.floor(ch_w * (ch.wpm / max_chap_wpm)))
        fillRoundedRect(bb, ch_x, track_y, fill_w, bar_h, C_BLACK, 3)
    end
end

function WPMGraphWidget:renderSpeedFooter(bb, cx, est_card_y, cw, bottom_limit, scale, faces, heights, est_card_h, avg_wpp, low_wpm, peak_wpm, chap_list, history_count, bin_size)
    local micro_face   = faces.micro
    local est_val_face = faces.est_val
    local micro_h      = heights.micro

    local est_pad_v = math.floor(8 * scale)
    local est_pad_h = math.floor(10 * scale)
    local est_line_gap = math.floor(4 * scale)
    local est_gap = math.floor(8 * scale)
    local est_col_w = math.floor((cw - 2 * est_gap) / 3)

    local tl = self.time_left or {}
    local third_lbl = tl.circadian_slot
        and string.format(T("TIME LEFT (%s PACE)"), tl.circadian_slot)
        or T("TIME LEFT (CH / BOOK)")
    local third_col
    if tl.chap and tl.book then
        third_col = { label = third_lbl,
            value = string.format("Ch %s · Bk %s", formatDurationShort(tl.chap / 60), formatDurationShort(tl.book / 60)) }
    elseif tl.book then
        local rem_pages = (self.total_pages and self.current_page) and math.max(0, self.total_pages - self.current_page) or 0
        third_col = { label = third_lbl,
            value = string.format("~%s (%d pgs)", formatDurationShort(tl.book / 60), rem_pages) }
    elseif tl.chap then
        third_col = { label = third_lbl,
            value = string.format("~%s", formatDurationShort(tl.chap / 60)) }
    else
        third_col = { label = T("CHAPTERS LOGGED"), value = string.format("%d chapters", #chap_list) }
    end

    local lt = self.lifetime
    local second_col
    if lt and lt.lifetime_wpm and lt.lifetime_wpm > 0 then
        second_col = {
            label = string.format(T("LIFETIME (%d BKS)"), lt.books_count or 1),
            value = string.format("%d WPM · %s", lt.lifetime_wpm, formatDurationShort((lt.total_seconds or 0) / 60)),
        }
    else
        second_col = { label = T("WORDS PER PAGE"), value = string.format("~%d words", avg_wpp) }
    end

    local est_cols = {
        { label = T("SPEED RANGE"), value = string.format("%d–%d WPM", low_wpm, peak_wpm) },
        second_col,
        third_col,
    }

    for idx, col in ipairs(est_card_y and est_cols or {}) do
        local ex = cx + (idx - 1) * (est_col_w + est_gap)
        fillRoundedRect(bb, ex, est_card_y, est_col_w, est_card_h, C_CARD_BG, math.floor(8 * scale))
        strokeRoundedRect(bb, ex, est_card_y, est_col_w, est_card_h, 1, C_BORDER, math.floor(8 * scale))
        local max_col_w = est_col_w - est_pad_h * 2
        local ey1 = est_card_y + est_pad_v
        local ey2 = ey1 + micro_h + est_line_gap
        drawTextFit(bb, ex + est_pad_h, ey1, micro_face, col.label, max_col_w, C_BLACK)
        drawTextFit(bb, ex + est_pad_h, ey2, est_val_face, col.value, max_col_w, C_BLACK)
    end

    local shown = bin_size > 1
        and string.format(T("Grouped in %d-page intervals (%d counted pages)"), bin_size, history_count)
        or string.format(T("Showing all %d counted pages"), history_count)
    local note = {
        shown .. "  ·  " .. T("Tap screen for Circadian & Chapters") .. "  ·  " .. T("Tap ✕ to close"),
        shown .. "  ·  " .. T("Tap for Details") .. "  ·  " .. T("✕ to close"),
        T("Tap for Details") .. "  ·  " .. T("✕ to close"),
    }
    drawTextFit(bb, cx, bottom_limit - micro_h, micro_face, note, cw, C_BLACK, "center")
end

function WPMGraphWidget:renderSpeedTab(bb, cx, top_y, cw, bottom_limit, scale, faces, heights)
    local section_gap = math.floor(10 * scale)
    local s = self.stats
    local history = s.page_history
    local book_wpm = s.total_seconds > 0 and round((s.total_words / s.total_seconds) * 60) or 0
    local avg_wpp  = s.pages_logged > 0 and round(s.total_words / s.pages_logged) or 0

    local recent_count = math.min(10, #history)
    local recent_words, recent_seconds = 0, 0
    for i = #history - recent_count + 1, #history do
        recent_words = recent_words + history[i].words
        recent_seconds = recent_seconds + history[i].seconds
    end
    local recent_wpm = recent_seconds > 0 and round((recent_words / recent_seconds) * 60) or book_wpm
    local recent_delta = recent_wpm - book_wpm

    local peak_wpm, peak_page = history[1].wpm, history[1].page
    local low_wpm = history[1].wpm
    for _i, entry in ipairs(history) do
        if entry.wpm > peak_wpm then peak_wpm = entry.wpm; peak_page = entry.page end
        if entry.wpm < low_wpm then low_wpm = entry.wpm end
    end

    local kpi_h = self:renderSpeedKPIs(bb, cx, top_y, cw, scale, faces, heights,
        book_wpm, avg_wpp, recent_wpm, recent_delta, recent_count, peak_wpm, peak_page)

    local chap_list = {}
    local max_chap_wpm = 1
    for title, cstat in pairs(s.chapters or {}) do
        if cstat.seconds and cstat.seconds > 0 then
            local cwpm = round((cstat.words / cstat.seconds) * 60)
            if cwpm > max_chap_wpm then max_chap_wpm = cwpm end
            chap_list[#chap_list + 1] = { title = title, wpm = cwpm, pages = cstat.pages or 0,
                is_current = (title == self.current_chapter) }
        end
    end
    local display_chaps = self:buildChapterHighlights(chap_list)
    local num_chap_rows = math.max(1, #display_chaps)

    local chap_pad = math.floor(11 * scale)
    local bar_h = math.max(6, math.floor(6 * scale))
    local text_to_bar_gap = math.floor(4 * scale)
    local row_gap = math.floor(8 * scale)
    local chap_row_h = heights.body + text_to_bar_gap + bar_h + row_gap
    local chap_card_h = chap_pad * 2 + heights.label + math.floor(8 * scale) + (chap_row_h * num_chap_rows) - row_gap

    local chart, chap, _side, est_card_y, est_card_h = layoutPanels(cx, cw, top_y + kpi_h + section_gap,
        bottom_limit, scale, heights, section_gap, chap_card_h, chap_card_h)

    self:renderSpeedChart(bb, chart.x, chart.y, chart.w, chart.h, scale, faces, heights,
        history, book_wpm, peak_wpm, low_wpm)

    self:renderSpeedChapters(bb, chap.x, chap.y, chap.w, chap.h, scale, faces, heights,
        display_chaps, max_chap_wpm)

    local max_points = 80
    local bin_size = #history > max_points and math.ceil(#history / max_points) or 1

    self:renderSpeedFooter(bb, cx, est_card_y, cw, bottom_limit, scale, faces, heights,
        est_card_h, avg_wpp, low_wpm, peak_wpm, chap_list, #history, bin_size)
end

function WPMGraphWidget:renderDetailsKPIs(bb, cx, kpi_y, cw, scale, faces, heights)
    local micro_face   = faces.micro
    local kpi_val_face = faces.kpi_val
    local micro_h      = heights.micro
    local kpi_val_h    = heights.kpi_val

    local kpi_pad_v = math.floor(9 * scale)
    local kpi_pad_h = math.floor(8 * scale)
    local kpi_line_gap = math.floor(4 * scale)
    local kpi_h = kpi_pad_v * 2 + micro_h + kpi_val_h + micro_h + kpi_line_gap * 2
    local kpi_gap = math.floor(8 * scale)
    local card_w = math.floor((cw - 3 * kpi_gap) / 4)

    local s = self.stats
    local m = self.metrics
    local ss = self.session or { words = 0, seconds = 0, pages = 0 }
    local rr = self.reread or { pages = 0, seconds = 0 }

    local today_val = (m.today and m.today.wpm_agg) and string.format("%d WPM", m.today.wpm_agg) or "--"
    local today_sub = (m.today and m.today.n > 0)
        and string.format("%d pgs · %s", m.today.n, formatDurationShort(m.today.seconds / 60))
        or T("No pages today")

    local ses_wpm = (ss.seconds and ss.seconds > 0) and round((ss.words / ss.seconds) * 60) or nil
    local ses_val = ses_wpm and string.format("%d WPM", ses_wpm) or "--"
    local ses_sub = (ss.pages and ss.pages > 0)
        and string.format("%d pgs · %s", ss.pages, formatDurationShort(ss.seconds / 60))
        or T("No pages this session")

    local bk = m.book or {}
    local iqr_val = bk.wpm_spread and string.format("±%d WPM", bk.wpm_spread) or "--"
    local iqr_sub = (bk.wpm_q25 and bk.wpm_q75)
        and {
            string.format("IQR %d–%d · Med %d", bk.wpm_q25, bk.wpm_q75, bk.wpm_med or 0),
            string.format("%d–%d · Med %d", bk.wpm_q25, bk.wpm_q75, bk.wpm_med or 0),
        }
        or T("Need more pages")

    local total_visits = s.pages_logged + (rr.pages or 0)
    local fresh_pct = total_visits > 0 and round((s.pages_logged / total_visits) * 100) or 100
    local rr_val = string.format("%d%% Fresh", fresh_pct)
    local rr_sub = string.format("%d new · %d re-read", s.pages_logged, rr.pages or 0)

    local kpis = {
        { label = T("TODAY"),            value = today_val, sub = today_sub },
        { label = T("THIS SESSION"),     value = ses_val,   sub = ses_sub },
        { label = T("PACE CONSISTENCY"), value = iqr_val,   sub = iqr_sub },
        { label = T("FRESH VS RE-READ"), value = rr_val,    sub = rr_sub },
    }

    for idx, kpi in ipairs(kpis) do
        local kx = cx + (idx - 1) * (card_w + kpi_gap)
        fillRoundedRect(bb, kx, kpi_y, card_w, kpi_h, C_CARD_BG, math.floor(8 * scale))
        strokeRoundedRect(bb, kx, kpi_y, card_w, kpi_h, 1, C_BORDER, math.floor(8 * scale))

        local max_text_w = card_w - kpi_pad_h * 2
        local y1 = kpi_y + kpi_pad_v
        local y2 = y1 + micro_h + kpi_line_gap
        local y3 = y2 + kpi_val_h + kpi_line_gap
        drawTextFit(bb, kx + kpi_pad_h, y1, micro_face, kpi.label, max_text_w, C_BLACK)
        drawTextFit(bb, kx + kpi_pad_h, y2, kpi_val_face, kpi.value, max_text_w, C_BLACK)
        drawTextFit(bb, kx + kpi_pad_h, y3, micro_face, kpi.sub, max_text_w, C_BLACK)
    end

    return kpi_h
end

-- Reusable 4-slot Circadian Time-of-Day Velocity Strip
local function circadianSlotHeight(scale, heights)
    return math.floor(7 * scale) * 2 + heights.micro * 2 + heights.est_val
        + math.max(5, math.floor(5 * scale)) + math.floor(3 * scale) * 3
end

-- Its height with the four slots in one row, or in two rows of two.
local function circadianHeight(scale, heights, rows)
    return math.floor(10 * scale) * 2 + heights.label + math.floor(7 * scale) * rows
        + circadianSlotHeight(scale, heights) * rows
end

-- rows and card_h are for when it stands beside another panel.
local function renderCircadianStrip(bb, cx, circ_y, cw, scale, faces, heights, circ_map, peak_slot, header_prefix, rows, card_h)
    local label_face   = faces.label
    local micro_face   = faces.micro
    local est_val_face = faces.est_val
    local label_h      = heights.label
    local micro_h      = heights.micro
    local est_val_h    = heights.est_val

    local pad = math.floor(10 * scale)
    local inner_pad_v = math.floor(7 * scale)
    local inner_pad_h = math.floor(8 * scale)
    local line_gap = math.floor(3 * scale)
    local bar_h = math.max(5, math.floor(5 * scale))

    rows = rows or 1
    local cols = 4 / rows
    local sub_card_h = circadianSlotHeight(scale, heights)
    card_h = card_h or circadianHeight(scale, heights, rows)

    fillRoundedRect(bb, cx, circ_y, cw, card_h, C_CARD_BG, math.floor(10 * scale))
    strokeRoundedRect(bb, cx, circ_y, cw, card_h, 1, C_BORDER, math.floor(10 * scale))

    local cur_slot_id = getCurrentCircadianSlot()
    local prefix = header_prefix or T("CIRCADIAN VELOCITY PROFILE")
    local hdr_txt = peak_slot
        and {
            string.format("%s  ·  PEAK: %s (%d WPM)", prefix, string.upper(peak_slot.label), peak_slot.wpm),
            string.format("%s  ·  PEAK: %s", prefix, string.upper(peak_slot.label)),
            prefix,
        }
        or prefix
    drawTextFit(bb, cx + pad, circ_y + pad, label_face, hdr_txt, cw - pad * 2, C_BLACK)

    local max_slot_wpm = 1
    for _i, slot in ipairs(CIRCADIAN_SLOTS) do
        local g = circ_map[slot.id]
        local wpm = g and (g.wpm_med or g.wpm_agg) or 0
        if wpm > max_slot_wpm then max_slot_wpm = wpm end
    end

    local slot_gap = math.floor(7 * scale)
    local inner_x = cx + pad
    local inner_w = cw - pad * 2
    local slot_w = math.floor((inner_w - (cols - 1) * slot_gap) / cols)
    local first_row_y = circ_y + pad + label_h + math.floor(7 * scale)

    for idx, slot in ipairs(CIRCADIAN_SLOTS) do
        local sx = inner_x + (idx - 1) % cols * (slot_w + slot_gap)
        local row_y = first_row_y + math.floor((idx - 1) / cols) * (sub_card_h + slot_gap)
        local g = circ_map[slot.id]
        local is_now = (slot.id == cur_slot_id)
        local count = g and (g.n or g.pages or 0) or 0
        local has_data = count > 0

        fillRoundedRect(bb, sx, row_y, slot_w, sub_card_h, C_WHITE, math.floor(7 * scale))
        strokeRoundedRect(bb, sx, row_y, slot_w, sub_card_h, is_now and 2 or 1,
            is_now and C_BLACK or C_BORDER, math.floor(7 * scale))

        local max_tw = slot_w - inner_pad_h * 2
        local hdr = is_now
            and string.format("%s · NOW", string.upper(slot.short))
            or { string.format("%s %s", slot.label, slot.range), slot.label }
        local wpm_val = has_data and (g.wpm_med or g.wpm_agg or 0) or 0
        local val_str = has_data and string.format("%d WPM", wpm_val) or "--"
        local sub_str = has_data
            and string.format("±%d · %d pgs", g.wpm_spread or 0, count)
            or T("No pages yet")

        local y1 = row_y + inner_pad_v
        local y2 = y1 + micro_h + line_gap
        local y3 = y2 + est_val_h + line_gap
        local bar_y = y3 + micro_h + line_gap

        drawTextFit(bb, sx + inner_pad_h, y1, micro_face, hdr, max_tw, C_BLACK)
        drawTextFit(bb, sx + inner_pad_h, y2, est_val_face, val_str, max_tw, C_BLACK)
        drawTextFit(bb, sx + inner_pad_h, y3, micro_face, sub_str, max_tw, C_BLACK)

        fillRoundedRect(bb, sx + inner_pad_h, bar_y, max_tw, bar_h, C_CARD_BG, 2)
        if has_data and max_slot_wpm > 0 then
            local fill_w = math.max(4, math.floor(max_tw * (wpm_val / max_slot_wpm)))
            fillRoundedRect(bb, sx + inner_pad_h, bar_y, fill_w, bar_h, C_BLACK, 2)
        end
    end

    return card_h
end

function WPMGraphWidget:renderDetailsCircadian(bb, cx, circ_y, cw, scale, faces, heights, rows, card_h)
    local m = self.metrics or {}
    return renderCircadianStrip(bb, cx, circ_y, cw, scale, faces, heights,
        m.circadian or {}, m.peak_circadian, T("CIRCADIAN VELOCITY PROFILE"), rows, card_h)
end

function WPMGraphWidget:renderDetailsTable(bb, cx, table_card_y, cw, table_card_h, scale, faces, heights)
    local body_face  = faces.body
    local label_face = faces.label
    local body_h = heights.body
    local label_h = heights.label

    fillRoundedRect(bb, cx, table_card_y, cw, table_card_h, C_WHITE, math.floor(10 * scale))
    strokeRoundedRect(bb, cx, table_card_y, cw, table_card_h, 1, C_BORDER, math.floor(10 * scale))

    local t_pad = math.floor(12 * scale)
    local tx = cx + t_pad
    local tw = cw - t_pad * 2
    local ty = table_card_y + t_pad

    local m = self.metrics
    local rows = {}
    local max_wpm = 1
    local current_row_idx = 1
    for _i, ch_name in ipairs(m.chapter_order or {}) do
        local g = m.chapters[ch_name]
        if g and g.wpm_agg then
            if g.wpm_agg > max_wpm then max_wpm = g.wpm_agg end
            local is_curr = (ch_name == self.current_chapter)
            rows[#rows + 1] = {
                title = ch_name,
                wpm_agg = g.wpm_agg,
                wpm_med = g.wpm_med or g.wpm_agg,
                wpp_avg = g.wpp_avg or 0,
                pages = g.n or 0,
                is_current = is_curr,
            }
            if is_curr then
                current_row_idx = #rows
            end
        end
    end

    local hdr_chap = T("CHAPTER")
    local hdr_pace = T("PACE")
    local hdr_wpm  = T("WPM")
    local hdr_med  = T("MED")
    local hdr_wpp  = T("W/PG")
    local hdr_pgs  = T("PGS")

    local col_gap   = math.max(6, math.floor(8 * scale))
    local col_wpm_w = math.max(measureText(label_face, hdr_wpm), measureText(body_face, "999")) + math.floor(4 * scale)
    local col_med_w = math.max(measureText(label_face, hdr_med), measureText(body_face, "999")) + math.floor(4 * scale)
    local col_wpp_w = math.max(measureText(label_face, hdr_wpp), measureText(body_face, "999")) + math.floor(4 * scale)
    local col_pgs_w = math.max(measureText(label_face, hdr_pgs), measureText(body_face, "999")) + math.floor(4 * scale)
    local min_bar_w = measureText(label_face, hdr_pace) + math.floor(6 * scale)
    local pref_bar_w = (tw >= math.floor(420 * scale)) and math.floor(72 * scale) or math.floor(46 * scale)
    local col_bar_w = math.max(min_bar_w, pref_bar_w)

    local right_cols_w = col_bar_w + col_wpm_w + col_med_w + col_wpp_w + col_pgs_w + col_gap * 5
    local col_title_w = math.max(math.floor(70 * scale), tw - right_cols_w)

    local col_x_title = tx
    local col_x_bar   = tx + col_title_w + col_gap
    local col_x_wpm   = col_x_bar + col_bar_w + col_gap
    local col_x_med   = col_x_wpm + col_wpm_w + col_gap
    local col_x_wpp   = col_x_med + col_med_w + col_gap
    local col_x_pgs   = col_x_wpp + col_wpp_w + col_gap

    local title_row_h = label_h + math.floor(6 * scale)
    local col_hdr_y = ty + title_row_h
    local col_hdr_h = label_h + math.floor(5 * scale)
    local div_y = col_hdr_y + col_hdr_h
    local list_top_y = div_y + math.floor(6 * scale)
    local avail_list_h = (table_card_y + table_card_h - t_pad) - list_top_y
    local row_step_h = body_h + math.floor(8 * scale)
    local max_visible = math.max(1, math.floor(avail_list_h / row_step_h))

    local start_idx, end_idx = tableWindow(self, #rows, max_visible,
        current_row_idx - math.floor(max_visible / 2))

    local tbl_hdr
    if #rows > max_visible then
        tbl_hdr = string.format(T("CHAPTER BREAKDOWN (%d–%d OF %d)"), start_idx, end_idx, #rows)
    elseif #rows == 1 then
        tbl_hdr = T("CHAPTER BREAKDOWN (1 CHAPTER)")
    else
        tbl_hdr = string.format(T("CHAPTER BREAKDOWN (%d CHAPTERS)"), #rows)
    end
    drawTextFit(bb, tx, ty, label_face, tbl_hdr, tw, C_BLACK)

    local function drawRightAligned(x_left, col_w, top, face, str)
        local text_w = measureText(face, str)
        local draw_x = math.max(x_left, x_left + col_w - text_w)
        drawTextTop(bb, draw_x, top, face, str, C_BLACK)
    end

    drawTextTop(bb, col_x_title, col_hdr_y, label_face, truncateTextToWidth(hdr_chap, label_face, col_title_w), C_BLACK)
    drawTextTop(bb, col_x_bar,   col_hdr_y, label_face, hdr_pace, C_BLACK)
    drawRightAligned(col_x_wpm, col_wpm_w, col_hdr_y, label_face, hdr_wpm)
    drawRightAligned(col_x_med, col_med_w, col_hdr_y, label_face, hdr_med)
    drawRightAligned(col_x_wpp, col_wpp_w, col_hdr_y, label_face, hdr_wpp)
    drawRightAligned(col_x_pgs, col_pgs_w, col_hdr_y, label_face, hdr_pgs)

    bb:paintRect(tx, div_y, tw, 1, C_BORDER)

    for r_idx = start_idx, end_idx do
        local row = rows[r_idx]
        local vis_i = r_idx - start_idx
        local ry = list_top_y + vis_i * row_step_h

        if row.is_current then
            fillRoundedRect(bb, tx - math.floor(4 * scale), ry - math.floor(3 * scale),
                tw + math.floor(8 * scale), body_h + math.floor(6 * scale), C_CARD_BG, 4)
            strokeRoundedRect(bb, tx - math.floor(4 * scale), ry - math.floor(3 * scale),
                tw + math.floor(8 * scale), body_h + math.floor(6 * scale), 1, C_BORDER, 4)
        elseif vis_i % 2 == 1 then
            fillRoundedRect(bb, tx - math.floor(4 * scale), ry - math.floor(3 * scale),
                tw + math.floor(8 * scale), body_h + math.floor(6 * scale), C_CARD_BG, 4)
        end

        local prefix = row.is_current and "▸ " or ""
        local title_str = truncateTextToWidth(prefix .. row.title, body_face, col_title_w)
        drawTextTop(bb, col_x_title, ry, body_face, title_str, C_BLACK)

        local bar_h = math.max(6, math.floor(7 * scale))
        local bar_y = ry + math.floor((body_h - bar_h) / 2)
        fillRoundedRect(bb, col_x_bar, bar_y, col_bar_w, bar_h, C_WHITE, 3)
        strokeRoundedRect(bb, col_x_bar, bar_y, col_bar_w, bar_h, 1, C_BORDER, 3)
        local fill_w = math.max(4, math.floor(col_bar_w * (row.wpm_agg / max_wpm)))
        fillRoundedRect(bb, col_x_bar, bar_y, fill_w, bar_h, C_BLACK, 3)

        drawRightAligned(col_x_wpm, col_wpm_w, ry, body_face, tostring(row.wpm_agg))
        drawRightAligned(col_x_med, col_med_w, ry, body_face, tostring(row.wpm_med))
        drawRightAligned(col_x_wpp, col_wpp_w, ry, body_face, tostring(row.wpp_avg))
        drawRightAligned(col_x_pgs, col_pgs_w, ry, body_face, tostring(row.pages))
    end
end

function WPMGraphWidget:renderDetailsFooter(bb, cx, est_card_y, cw, bottom_limit, scale, faces, heights, est_card_h)
    local micro_face   = faces.micro
    local est_val_face = faces.est_val
    local micro_h      = heights.micro

    local est_pad_v = math.floor(8 * scale)
    local est_pad_h = math.floor(10 * scale)
    local est_line_gap = math.floor(4 * scale)
    local est_gap = math.floor(8 * scale)
    local est_col_w = math.floor((cw - 2 * est_gap) / 3)

    local rr = self.reread or { pages = 0, seconds = 0 }
    local cut = self.cutoffs or { min_s = 3, max_s = 180, min_wpm = 50, max_wpm = 800 }

    local est_cols = {
        { label = T("CURRENT SCREEN"),
          value = string.format("Pg %d · %dw", self.current_page or 0, self.current_words or 0) },
        { label = T("RE-READ TIME (EXCLUDED)"),
          value = string.format("%d pgs · %s", rr.pages or 0, formatDurationShort((rr.seconds or 0) / 60)) },
        { label = cut.auto and { T("AUTOMATIC CUTOFFS"), T("AUTO CUTOFFS") } or T("ACTIVE CUTOFFS"),
          value = {
              string.format("%ds–%ds · %d–%d WPM", cut.min_s, cut.max_s, cut.min_wpm, cut.max_wpm),
              string.format("%d–%ds · %d–%d WPM", cut.min_s, cut.max_s, cut.min_wpm, cut.max_wpm),
          } },
    }

    for idx, col in ipairs(est_card_y and est_cols or {}) do
        local ex = cx + (idx - 1) * (est_col_w + est_gap)
        fillRoundedRect(bb, ex, est_card_y, est_col_w, est_card_h, C_CARD_BG, math.floor(8 * scale))
        strokeRoundedRect(bb, ex, est_card_y, est_col_w, est_card_h, 1, C_BORDER, math.floor(8 * scale))
        local max_col_w = est_col_w - est_pad_h * 2
        local ey1 = est_card_y + est_pad_v
        local ey2 = ey1 + micro_h + est_line_gap
        drawTextFit(bb, ex + est_pad_h, ey1, micro_face, col.label, max_col_w, C_BLACK)
        drawTextFit(bb, ex + est_pad_h, ey2, est_val_face, col.value, max_col_w, C_BLACK)
    end

    local note = {
        T("Showing circadian profile & chapter analytics  ·  Tap screen for Speed Curve  ·  Tap ✕ to close"),
        T("Tap for Speed") .. "  ·  " .. T("✕ to close"),
    }
    if self.table_view then
        note = {
            T("Swipe up or down for more chapters") .. "  ·  " .. T("Tap screen for Speed Curve") .. "  ·  " .. T("Tap ✕ to close"),
            T("Swipe up or down for more chapters") .. "  ·  " .. T("✕ to close"),
        }
    end
    drawTextFit(bb, cx, bottom_limit - micro_h, micro_face, note, cw, C_BLACK, "center")
end

function WPMGraphWidget:renderDetailsTab(bb, cx, top_y, cw, bottom_limit, scale, faces, heights)
    local section_gap = math.floor(10 * scale)

    local kpi_h = self:renderDetailsKPIs(bb, cx, top_y, cw, scale, faces, heights)
    local tbl, circ, side, est_card_y, est_card_h = layoutPanels(cx, cw, top_y + kpi_h + section_gap,
        bottom_limit, scale, heights, section_gap,
        circadianHeight(scale, heights, 1), circadianHeight(scale, heights, 2), true)

    self:renderDetailsCircadian(bb, circ.x, circ.y, circ.w, scale, faces, heights, side and 2 or 1, circ.h)
    self:renderDetailsTable(bb, tbl.x, tbl.y, tbl.w, tbl.h, scale, faces, heights)
    self:renderDetailsFooter(bb, cx, est_card_y, cw, bottom_limit, scale, faces, heights, est_card_h)
end

function WPMGraphWidget:renderGraph(bb, x, y)
    local sw = self.dimen.w
    local sh = self.dimen.h
    local scale = Screen:scaleBySize(100) / 100

    local outer_margin = math.floor(8 * scale)
    local pad = math.floor(14 * scale)
    local section_gap = math.floor(10 * scale)

    bb:paintRect(x, y, sw, sh, C_WHITE)
    strokeRoundedRect(bb, x + outer_margin, y + outer_margin,
        sw - outer_margin * 2, sh - outer_margin * 2, 2, C_BLACK, math.floor(10 * scale))

    local cx = x + outer_margin + pad
    local cw = sw - 2 * (outer_margin + pad)
    local cy = y + outer_margin + pad
    local bottom_limit = y + sh - outer_margin - pad

    local faces = {
        title   = safeGetFace("tfont", 20),
        kpi_val = safeGetFace("tfont", 17),
        est_val = safeGetFace("tfont", 15),
        sub     = safeGetFace("smallinfofont", 14),
        body    = safeGetFace("smallinfofont", 13),
        label   = safeGetFace("smallinfofont", 11),
        micro   = safeGetFace("smallinfofont", 10),
    }

    local _mw, micro_h, micro_ascent = measureText(faces.micro, "Ag")
    local heights = {
        title        = lineHeight(faces.title),
        sub          = lineHeight(faces.sub),
        kpi_val      = lineHeight(faces.kpi_val),
        est_val      = lineHeight(faces.est_val),
        body         = lineHeight(faces.body),
        label        = lineHeight(faces.label),
        micro        = micro_h,
        micro_ascent = micro_ascent,
    }

    local header_gap = math.floor(3 * scale)
    local header_text_block_h = heights.title + header_gap + heights.sub
    local close_btn_size = math.max(math.floor(34 * scale), header_text_block_h)
    local close_x = cx + cw - close_btn_size
    local close_y = cy

    self.close_rect = {
        x = close_x - math.floor(6 * scale),
        y = close_y - math.floor(6 * scale),
        w = close_btn_size + math.floor(12 * scale),
        h = close_btn_size + math.floor(12 * scale),
    }

    fillRoundedRect(bb, close_x, close_y, close_btn_size, close_btn_size, C_CARD_BG, math.floor(8 * scale))
    strokeRoundedRect(bb, close_x, close_y, close_btn_size, close_btn_size, 1, C_BORDER, math.floor(8 * scale))

    local btn_cx = close_x + math.floor(close_btn_size / 2)
    local btn_cy = close_y + math.floor(close_btn_size / 2)
    local arm = math.max(5, math.floor(close_btn_size * 0.22))
    local x_thick = math.max(2, math.floor(2 * scale))
    drawLine(bb, btn_cx - arm, btn_cy - arm, btn_cx + arm, btn_cy + arm, x_thick, C_BLACK)
    drawLine(bb, btn_cx - arm, btn_cy + arm, btn_cx + arm, btn_cy - arm, x_thick, C_BLACK)

    local wide_header = cw >= math.floor(460 * scale)
    self.tab1_rect, self.tab2_rect = drawHeaderTabs(bb, close_x, cy, close_btn_size, scale, faces, heights,
        wide_header and T("1 · Speed Curve") or T("1 · Speed"),
        wide_header and T("2 · Circadian & Chapters") or T("2 · Details"),
        self.active_tab, wide_header)

    local header_max_w = math.max(60, self.tab1_rect.x - cx - math.floor(10 * scale))
    drawTextFit(bb, cx, cy, faces.title, T("Reading Analytics"), header_max_w, C_BLACK)

    local subtitle_raw = (self.title ~= "" and self.title or T("Current Book"))
    if self.author and self.author ~= "" then
        subtitle_raw = subtitle_raw .. "  ·  " .. self.author
    end
    drawTextFit(bb, cx, cy + heights.title + header_gap, faces.sub, subtitle_raw, header_max_w, C_BLACK)

    local header_bottom = cy + close_btn_size + math.floor(8 * scale)
    bb:paintRect(cx, header_bottom, cw, 1, C_BORDER)

    local content_top_y = header_bottom + section_gap
    if self.active_tab == 2 then
        self:renderDetailsTab(bb, cx, content_top_y, cw, bottom_limit, scale, faces, heights)
    else
        self:renderSpeedTab(bb, cx, content_top_y, cw, bottom_limit, scale, faces, heights)
    end
end

function WPMGraphWidget:paintTo(bb, x, y)
    local ok, err = pcall(function()
        self:renderGraph(bb, x, y)
    end)
    if not ok then
        self.render_failed = true
        bb:paintRect(x, y, self.dimen.w, self.dimen.h, C_WHITE)
        local face = safeGetFace("smallinfofont", 14)
        if face and RenderText.renderUtf8Text then
            local msg = "Graph render error (tap to close): " .. tostring(err)
            local line_y = y + 60
            for idx = 1, #msg, 52 do
                local chunk = msg:sub(idx, idx + 51)
                pcall(function()
                    RenderText:renderUtf8Text(bb, x + 24, line_y, face, chunk, true, false, C_BLACK)
                end)
                line_y = line_y + 26
            end
        end
    else
        self.render_failed = false
    end
end

-- ---------------------------------------------------------------------
-- Full-screen Cross-Book Lifetime Ledger Dashboard with Timeframe Filters
-- Timeframes: All Time, Last Year, Last 6 Months, Last 3 Months, Last Month, Last 10 Days
-- ---------------------------------------------------------------------
local LIFETIME_TIMEFRAMES = {
    { id = "all",  days = nil, label = T("All Time"),  short = T("All") },
    { id = "365d", days = 365, label = T("1 Year"),    short = T("1Y") },
    { id = "180d", days = 180, label = T("6 Months"),  short = T("6M") },
    { id = "90d",  days = 90,  label = T("3 Months"),  short = T("3M") },
    { id = "30d",  days = 30,  label = T("30 Days"),   short = T("30D") },
    { id = "10d",  days = 10,  label = T("10 Days"),   short = T("10D") },
}

local WPMLifetimeWidget = InputContainer:extend{
    plugin = nil,
    current_book_key = "",
    active_tf = "all",
    active_tab = 1,
    data = nil,
    covers_fullscreen = true,
}

function WPMLifetimeWidget:init()
    self.dimen = Geom:new{
        x = 0,
        y = 0,
        w = Screen:getWidth(),
        h = self.nav and self.nav.pageHeight() or Screen:getHeight(),
    }
    self.close_rect = { x = self.dimen.w - 60, y = 0, w = 60, h = 60 }
    self.render_failed = false
    self.ges_events = {
        TapAction = {
            GestureRange:new{
                ges = "tap",
                range = self.dimen,
            },
        },
        SwipeAction = {
            GestureRange:new{
                ges = "swipe",
                range = self.dimen,
            },
        },
    }
    if Device:hasKeys() then
        self.key_events = {
            Close = { { Device.input.group.Back } },
        }
    end
    if not self.data and self.plugin then
        self:loadTimeframe(self.active_tf)
    end
    if self.nav then self.nav.attach(self, "speed_all") end
end

function WPMLifetimeWidget:getSize()
    return self.dimen
end

function WPMLifetimeWidget:onShow()
    UIManager:setDirty(self, function()
        return "ui", self.dimen
    end)
    return true
end

function WPMLifetimeWidget:getDaysForTf(tf_id)
    for _i, tf in ipairs(LIFETIME_TIMEFRAMES) do
        if tf.id == tf_id then
            return tf.days, tf.label
        end
    end
    return nil, T("All Time")
end

function WPMLifetimeWidget:loadTimeframe(tf_id)
    self.active_tf = tf_id or "all"
    self.table_start = nil
    local days = self:getDaysForTf(self.active_tf)
    if self.plugin then
        self.data = self.plugin:queryLifetimeWindow(days)
    end
end

function WPMLifetimeWidget:selectTimeframe(tf_id)
    if self.active_tf ~= tf_id then
        self:loadTimeframe(tf_id)
        UIManager:setDirty(self, function()
            return "ui", self.dimen
        end)
    end
end

function WPMLifetimeWidget:stepTimeframe(delta)
    local cur_idx = 1
    for i, tf in ipairs(LIFETIME_TIMEFRAMES) do
        if tf.id == self.active_tf then
            cur_idx = i
            break
        end
    end
    local next_idx = ((cur_idx - 1 + delta) % #LIFETIME_TIMEFRAMES) + 1
    self:selectTimeframe(LIFETIME_TIMEFRAMES[next_idx].id)
end

function WPMLifetimeWidget:switchTab(tab_idx)
    if self.active_tab ~= tab_idx then
        self.active_tab = tab_idx
        self.table_view = nil -- set again when a table is drawn
        UIManager:setDirty(self, function()
            return "ui", self.dimen
        end)
    end
end

function WPMLifetimeWidget:onTapAction(_arg, ges)
    if self.render_failed then
        return self:onClose()
    end
    if ges and ges.pos then
        local px, py = ges.pos.x, ges.pos.y
        if pointInRect(px, py, self.close_rect) then
            return self:onClose()
        end
        if pointInRect(px, py, self.tab1_rect) then
            self:switchTab(1)
            return true
        end
        if pointInRect(px, py, self.tab2_rect) then
            self:switchTab(2)
            return true
        end
        if self.tf_rects then
            for tf_id, rect in pairs(self.tf_rects) do
                if pointInRect(px, py, rect) then
                    self:selectTimeframe(tf_id)
                    return true
                end
            end
        end
    end
    self:switchTab(self.active_tab == 1 and 2 or 1)
    return true
end

function WPMLifetimeWidget:onSwipeAction(_arg, ges)
    if self.render_failed then
        return self:onClose()
    end
    if ges and ges.direction then
        if ges.direction == "west" then
            self:stepTimeframe(1)
            return true
        elseif ges.direction == "east" then
            self:stepTimeframe(-1)
            return true
        end
        pageTable(self, ges.direction)
    end
    return true
end

function WPMLifetimeWidget:onClose()
    UIManager:close(self)
    UIManager:setDirty("all", "ui")
    return true
end

function WPMLifetimeWidget:renderKPIs(bb, cx, kpi_y, cw, scale, faces, heights, d)
    local micro_face   = faces.micro
    local kpi_val_face = faces.kpi_val
    local micro_h      = heights.micro
    local kpi_val_h    = heights.kpi_val

    local kpi_pad_v = math.floor(9 * scale)
    local kpi_pad_h = math.floor(8 * scale)
    local kpi_line_gap = math.floor(4 * scale)
    local kpi_h = kpi_pad_v * 2 + micro_h + kpi_val_h + micro_h + kpi_line_gap * 2
    local kpi_gap = math.floor(8 * scale)
    local card_w = math.floor((cw - 3 * kpi_gap) / 4)

    local _days, tf_label = self:getDaysForTf(self.active_tf)
    local wpm_lbl = (self.active_tf == "all") and T("LIFETIME WPM") or (string.upper(tf_label) .. " WPM")
    local wpm_val = d.wpm_agg > 0 and string.format("%d WPM", d.wpm_agg) or "--"
    local wpm_sub = d.wpm_med
        and string.format("Med %d · IQR ±%d", d.wpm_med, d.wpm_spread or 0)
        or T("No pages in window")

    local vol_val = formatCommaInt(d.total_words or 0)
    local vol_sub = string.format("%s pgs · %d %s",
        formatCommaInt(d.total_pages or 0),
        d.books_count or 0,
        (d.books_count == 1) and T("book") or T("books"))

    local avg_daily_min = (d.active_days and d.active_days > 0)
        and ((d.total_seconds / 60) / d.active_days)
        or 0
    local time_val = formatDurationShort((d.total_seconds or 0) / 60)
    local time_sub = (d.active_days and d.active_days > 0)
        and string.format("%d %s · ~%s/day",
            d.active_days,
            d.active_days == 1 and T("day") or T("days"),
            formatDurationShort(avg_daily_min))
        or T("0 active days")

    local peak_val = (d.peak_day and d.peak_day.wpm > 0)
        and string.format("%d WPM", d.peak_day.wpm)
        or "--"
    local peak_sub = d.peak_day
        and string.format("%s (%d pgs)", formatShortDay(d.peak_day.day), d.peak_day.pages)
        or T("No peak day yet")

    local kpis = {
        { label = wpm_lbl,              value = wpm_val,  sub = wpm_sub },
        { label = T("WORDS READ"),      value = vol_val,  sub = vol_sub },
        { label = T("ACTIVE TIME"),     value = time_val, sub = time_sub },
        { label = T("PEAK DAY PACE"),   value = peak_val, sub = peak_sub },
    }

    for idx, kpi in ipairs(kpis) do
        local kx = cx + (idx - 1) * (card_w + kpi_gap)
        fillRoundedRect(bb, kx, kpi_y, card_w, kpi_h, C_CARD_BG, math.floor(8 * scale))
        strokeRoundedRect(bb, kx, kpi_y, card_w, kpi_h, 1, C_BORDER, math.floor(8 * scale))

        local max_text_w = card_w - kpi_pad_h * 2
        local y1 = kpi_y + kpi_pad_v
        local y2 = y1 + micro_h + kpi_line_gap
        local y3 = y2 + kpi_val_h + kpi_line_gap
        drawTextFit(bb, kx + kpi_pad_h, y1, micro_face, kpi.label, max_text_w, C_BLACK)
        drawTextFit(bb, kx + kpi_pad_h, y2, kpi_val_face, kpi.value, max_text_w, C_BLACK)
        drawTextFit(bb, kx + kpi_pad_h, y3, micro_face, kpi.sub, max_text_w, C_BLACK)
    end

    return kpi_h
end

function WPMLifetimeWidget:renderVelocityChart(bb, cx, chart_y, cw, chart_h, scale, faces, heights, d)
    local label_face = faces.label
    local micro_face = faces.micro
    local label_h    = heights.label
    local micro_h    = heights.micro
    local micro_ascent = heights.micro_ascent

    fillRoundedRect(bb, cx, chart_y, cw, chart_h, C_WHITE, math.floor(10 * scale))
    strokeRoundedRect(bb, cx, chart_y, cw, chart_h, 1, C_BORDER, math.floor(10 * scale))

    local chart_pad = math.floor(12 * scale)
    local title_y = chart_y + chart_pad
    local daily = d.daily_series or {}

    local title_txt = string.format(T("READING VELOCITY TIMELINE (%d ACTIVE %s)"),
        #daily, #daily == 1 and T("DAY") or T("DAYS"))
    drawTextFit(bb, cx + chart_pad, title_y, label_face, title_txt, cw - chart_pad * 2, C_BLACK)

    if #daily == 0 then
        local empty_msg = T("No pages logged in this timeframe. Tap another period pill above to view history.")
        drawTextFit(bb, cx + chart_pad, chart_y + math.floor((chart_h - heights.body) / 2),
            faces.body, { empty_msg, T("No pages logged in this timeframe.") }, cw - chart_pad * 2, C_BLACK, "center")
        return
    end

    local legend_y = title_y + label_h + math.floor(7 * scale)
    local leg_items = {
        { kind = "trend", text = { T("Smoothed WPM trend"), T("Trend") } },
        { kind = "bar",   text = { T("Daily / bucket WPM"), T("Daily") } },
        { kind = "avg",   text = { string.format(T("Period avg (%d WPM)"), d.wpm_agg or 0), T("Average") } },
    }
    local leg_area_x = cx + chart_pad
    local leg_area_w = cw - chart_pad * 2
    local leg_col_w = math.floor(leg_area_w / #leg_items)
    local cap_mid_y = legend_y + math.floor(micro_ascent * 0.56)
    local swatch_w = math.floor(22 * scale)
    local swatch_text_gap = math.floor(7 * scale)

    for idx, item in ipairs(leg_items) do
        local col_x = leg_area_x + (idx - 1) * leg_col_w
        if item.kind == "trend" then
            local line_t = math.max(3, math.floor(2.5 * scale))
            local dot_r = math.max(3, math.floor(3.5 * scale))
            bb:paintRect(col_x, cap_mid_y - math.floor(line_t / 2), swatch_w, line_t, C_BLACK)
            drawCircle(bb, col_x + math.floor(swatch_w / 2), cap_mid_y, dot_r, C_BLACK)
            drawCircle(bb, col_x + math.floor(swatch_w / 2), cap_mid_y, math.max(1, math.floor(1.2 * scale)), C_WHITE)
        elseif item.kind == "bar" then
            local bw = math.floor(12 * scale)
            local bh = math.floor(11 * scale)
            local bx = col_x + math.floor((swatch_w - bw) / 2)
            local by = cap_mid_y - math.floor(bh / 2)
            fillRoundedRect(bb, bx, by, bw, bh, C_BAR_FILL, 2)
            strokeRoundedRect(bb, bx, by, bw, bh, 1, C_BLACK, 2)
        else
            local dash_t = math.max(2, math.floor(2 * scale))
            local dash_w = math.floor(8 * scale)
            bb:paintRect(col_x, cap_mid_y - math.floor(dash_t / 2), dash_w, dash_t, C_BLACK)
            bb:paintRect(col_x + swatch_w - dash_w, cap_mid_y - math.floor(dash_t / 2), dash_w, dash_t, C_BLACK)
        end
        local text_x = col_x + swatch_w + swatch_text_gap
        local max_leg_txt_w = leg_col_w - swatch_w - swatch_text_gap - math.floor(6 * scale)
        drawTextFit(bb, text_x, legend_y, micro_face, item.text, max_leg_txt_w, C_BLACK)
    end

    -- Downsample into up to 50 chronological day buckets if needed
    local max_points = 50
    local points = {}
    if #daily <= max_points then
        for _i, item in ipairs(daily) do
            points[#points + 1] = {
                day = item.day,
                wpm = item.wpm,
                words = item.words,
                pages = item.pages,
            }
        end
    else
        local bin_size = math.ceil(#daily / max_points)
        for i = 1, #daily, bin_size do
            local sum_w, sum_s, sum_p = 0, 0, 0
            local last_idx = math.min(i + bin_size - 1, #daily)
            for j = i, last_idx do
                sum_w = sum_w + daily[j].words
                sum_s = sum_s + daily[j].seconds
                sum_p = sum_p + daily[j].pages
            end
            local bin_wpm = sum_s > 0 and round((sum_w / sum_s) * 60) or 0
            points[#points + 1] = {
                day = daily[last_idx].day,
                wpm = bin_wpm,
                words = sum_w,
                pages = sum_p,
            }
        end
    end

    local smoothed = computeSmoothedWPM(points)

    local low_wpm, high_wpm = points[1].wpm, points[1].wpm
    for _i, pt in ipairs(points) do
        if pt.wpm < low_wpm then low_wpm = pt.wpm end
        if pt.wpm > high_wpm then high_wpm = pt.wpm end
    end

    local y_min = math.max(0, math.floor((low_wpm - 20) / 25) * 25)
    local y_max = math.ceil((high_wpm + 20) / 25) * 25
    if y_max - y_min < 50 then y_max = y_min + 50 end
    local y_range = y_max - y_min

    local max_y_lbl_w = measureText(micro_face, tostring(y_max))
    local y_label_gap = math.floor(14 * scale)
    local y_axis_w = max_y_lbl_w + y_label_gap + math.floor(4 * scale)
    local x_axis_h = micro_h + math.floor(10 * scale)

    local plot_x = cx + chart_pad + y_axis_w
    local plot_y = legend_y + micro_h + math.floor(10 * scale)
    local plot_w = cw - chart_pad * 2 - y_axis_w
    local plot_h = math.max(36, chart_h - (plot_y - chart_y) - chart_pad - x_axis_h)

    local n = #points
    local side_inset = math.floor(14 * scale)
    local step_x = n > 1 and ((plot_w - side_inset * 2) / (n - 1)) or 0
    local bar_w = n > 1 and math.max(5, math.min(math.floor(22 * scale), math.floor(step_x * 0.56))) or math.floor(24 * scale)

    local coords = {}
    for i, pt in ipairs(points) do
        local px = n > 1 and (plot_x + side_inset + round((i - 1) * step_x)) or (plot_x + math.floor(plot_w / 2))
        coords[i] = { x = px, wpm = pt.wpm, smooth = smoothed[i], day = pt.day, words = pt.words, pages = pt.pages }
    end

    -- Month bands when spanning multiple months
    local bands = {}
    for i, c in ipairs(coords) do
        local ym = c.day:sub(1, 7)
        local left_edge = (i == 1) and plot_x or math.floor((coords[i - 1].x + c.x) / 2)
        local right_edge = (i == n) and (plot_x + plot_w) or math.floor((c.x + coords[i + 1].x) / 2)
        local last_band = bands[#bands]
        if last_band and last_band.ym == ym then
            last_band.x2 = right_edge
        else
            bands[#bands + 1] = { ym = ym, x1 = left_edge, x2 = right_edge, index = #bands + 1 }
        end
    end

    local show_month_bands = (#bands >= 2 and #bands <= 12)
    for _i, band in ipairs(bands) do
        local bw = band.x2 - band.x1
        if band.index % 2 == 0 and bw > 0 then
            bb:paintRect(band.x1, plot_y, bw, plot_h, C_BAND_BG)
        end
        if band.index > 1 then
            bb:paintRect(band.x1, plot_y + 4, 1, plot_h - 8, C_BORDER)
        end
        if show_month_bands and bw >= math.floor(42 * scale) then
            local m_num = tonumber(band.ym:sub(6, 7)) or 1
            local m_lbl = string.format("%s '%s", MONTH_NAMES[m_num] or "", band.ym:sub(3, 4))
            drawTextTop(bb, band.x1 + math.floor(5 * scale), plot_y + math.floor(3 * scale), micro_face, m_lbl, C_BLACK)
        end
    end

    for step_idx = 0, 4 do
        local ratio = step_idx / 4
        local val = round(y_min + y_range * (1 - ratio))
        local gy = plot_y + round(plot_h * ratio)
        bb:paintRect(plot_x, gy, plot_w, 1, step_idx == 4 and C_BLACK or C_GRID)
        local val_str = tostring(val)
        local val_w = measureText(micro_face, val_str)
        local lbl_x = math.max(cx + 4, plot_x - val_w - y_label_gap)
        drawTextTop(bb, lbl_x, gy - math.floor(micro_ascent * 0.56), micro_face, val_str, C_BLACK)
    end
    bb:paintRect(plot_x, plot_y, 1, plot_h, C_BLACK)

    local top_headroom = show_month_bands and (micro_h + math.floor(14 * scale)) or (micro_h + math.floor(8 * scale))
    local usable_h = math.max(20, plot_h - top_headroom - 4)
    local function wpmToY(val)
        local clamped = math.max(y_min, math.min(y_max, val))
        return plot_y + plot_h - math.floor(((clamped - y_min) / y_range) * usable_h + 3)
    end

    local peak_coord = coords[1]
    for i = 1, n do
        local c = coords[i]
        c.raw_y = wpmToY(c.wpm)
        c.smooth_y = wpmToY(c.smooth)
        if c.wpm > peak_coord.wpm then peak_coord = c end
        local bh = (plot_y + plot_h) - c.raw_y
        if bh > 1 then
            local bx = c.x - math.floor(bar_w / 2)
            fillRoundedRect(bb, bx, c.raw_y, bar_w, bh, C_BAR_FILL, 2)
            if bar_w >= 6 and bh >= 4 then
                strokeRoundedRect(bb, bx, c.raw_y, bar_w, bh, 1, C_BORDER, 2)
            end
        end
    end

    local period_avg = d.wpm_agg or 0
    if period_avg > 0 then
        local avg_y = wpmToY(period_avg)
        local avg_lbl = string.format("Avg %d", period_avg)
        local aw, ah = measureText(micro_face, avg_lbl)
        local badge_pad_x = math.floor(5 * scale)
        local badge_pad_y = math.floor(2 * scale)
        local badge_w = aw + badge_pad_x * 2
        local badge_h = ah + badge_pad_y * 2
        local badge_x = plot_x + plot_w - badge_w - math.floor(4 * scale)
        local badge_y = math.max(plot_y + 2, math.min(plot_y + plot_h - badge_h - 2, avg_y - math.floor(badge_h / 2)))
        local avg_dash_w = math.max(6, math.floor(10 * scale))
        local avg_dash_step = math.max(12, math.floor(18 * scale))
        local avg_dash_t = math.max(2, math.floor(2 * scale))
        local dash_limit_x = badge_x - math.floor(4 * scale) - avg_dash_w
        for dash_x = plot_x + 2, dash_limit_x, avg_dash_step do
            bb:paintRect(dash_x, avg_y - math.floor(avg_dash_t / 2), avg_dash_w, avg_dash_t, C_BLACK)
        end

        local trend_t = math.max(3, math.floor(2.5 * scale))
        for i = 1, n - 1 do
            drawLine(bb, coords[i].x, coords[i].smooth_y, coords[i + 1].x, coords[i + 1].smooth_y, trend_t, C_BLACK)
        end
        if n <= 40 then
            local dot_r = math.max(3, math.floor(3.5 * scale))
            local inner_r = math.max(1, math.floor(1.2 * scale))
            for i = 1, n do
                drawCircle(bb, coords[i].x, coords[i].smooth_y, dot_r, C_BLACK)
                drawCircle(bb, coords[i].x, coords[i].smooth_y, inner_r, C_WHITE)
            end
        end

        fillRoundedRect(bb, badge_x, badge_y, badge_w, badge_h, C_WHITE, 4)
        strokeRoundedRect(bb, badge_x, badge_y, badge_w, badge_h, 1, C_BLACK, 4)
        drawTextTop(bb, badge_x + badge_pad_x, badge_y + badge_pad_y, micro_face, avg_lbl, C_BLACK)
    end

    if peak_coord and n >= 2 then
        local peak_lbl = string.format("▲ %d (%s)", peak_coord.wpm, formatShortDay(peak_coord.day))
        local pw, ph = measureText(micro_face, peak_lbl)
        local p_pad_x = math.floor(4 * scale)
        local p_pad_y = math.floor(1 * scale)
        local p_box_w = pw + p_pad_x * 2
        local p_box_h = ph + p_pad_y * 2
        local px = math.max(plot_x + 4, math.min(plot_x + plot_w - p_box_w - 4, peak_coord.x - math.floor(p_box_w / 2)))
        local min_py = show_month_bands and (plot_y + micro_h + math.floor(5 * scale)) or (plot_y + 3)
        local py = math.max(min_py, peak_coord.raw_y - p_box_h - math.floor(3 * scale))
        fillRoundedRect(bb, px, py, p_box_w, p_box_h, C_WHITE, 3)
        drawTextTop(bb, px + p_pad_x, py + p_pad_y, micro_face, peak_lbl, C_BLACK)
    end

    local x_lbl_y = plot_y + plot_h + math.floor(7 * scale)
    local tick_count = math.min(5, n)
    local drawn_x = -999
    for t = 1, tick_count do
        local idx = (tick_count == 1) and 1 or round(1 + (t - 1) * (n - 1) / (tick_count - 1))
        local c = coords[idx]
        local lbl = formatShortDay(c.day)
        local lbl_w = measureText(micro_face, lbl)
        local lx = math.max(plot_x, math.min(plot_x + plot_w - lbl_w, c.x - math.floor(lbl_w / 2)))
        if lx - drawn_x >= math.floor(14 * scale) then
            bb:paintRect(c.x, plot_y + plot_h, 1, math.floor(5 * scale), C_BLACK)
            drawTextTop(bb, lx, x_lbl_y, micro_face, lbl, C_BLACK)
            drawn_x = lx + lbl_w
        end
    end
end

function WPMLifetimeWidget:renderBooksTable(bb, cx, tbl_y, cw, tbl_h, scale, faces, heights, d)
    local body_face  = faces.body
    local label_face = faces.label
    local body_h = heights.body
    local label_h = heights.label

    fillRoundedRect(bb, cx, tbl_y, cw, tbl_h, C_WHITE, math.floor(10 * scale))
    strokeRoundedRect(bb, cx, tbl_y, cw, tbl_h, 1, C_BORDER, math.floor(10 * scale))

    local t_pad = math.floor(11 * scale)
    local tx = cx + t_pad
    local tw = cw - t_pad * 2
    local ty = tbl_y + t_pad

    local books = d.books or {}
    local max_wpm = 1
    for _i, bk in ipairs(books) do
        if bk.wpm_agg > max_wpm then max_wpm = bk.wpm_agg end
    end

    local hdr_book  = T("BOOK")
    local hdr_pace  = T("PACE")
    local hdr_wpm   = T("WPM")
    local hdr_words = T("WORDS")
    local hdr_pgs   = T("PGS")
    local hdr_time  = T("TIME")

    local col_gap     = math.max(6, math.floor(8 * scale))
    local col_wpm_w   = math.max(measureText(label_face, hdr_wpm), measureText(body_face, "999")) + math.floor(4 * scale)
    local col_words_w = math.max(measureText(label_face, hdr_words), measureText(body_face, "999,999")) + math.floor(4 * scale)
    local col_pgs_w   = math.max(measureText(label_face, hdr_pgs), measureText(body_face, "9999")) + math.floor(4 * scale)
    local col_time_w  = math.max(measureText(label_face, hdr_time), measureText(body_face, "99h 59m")) + math.floor(4 * scale)
    local min_bar_w   = measureText(label_face, hdr_pace) + math.floor(6 * scale)
    local pref_bar_w  = (tw >= math.floor(440 * scale)) and math.floor(68 * scale) or math.floor(44 * scale)
    local col_bar_w   = math.max(min_bar_w, pref_bar_w)

    local right_cols_w = col_bar_w + col_wpm_w + col_words_w + col_pgs_w + col_time_w + col_gap * 5
    local col_title_w  = math.max(math.floor(70 * scale), tw - right_cols_w)

    local col_x_title = tx
    local col_x_bar   = tx + col_title_w + col_gap
    local col_x_wpm   = col_x_bar + col_bar_w + col_gap
    local col_x_words = col_x_wpm + col_wpm_w + col_gap
    local col_x_pgs   = col_x_words + col_words_w + col_gap
    local col_x_time  = col_x_pgs + col_pgs_w + col_gap

    local title_row_h = label_h + math.floor(5 * scale)
    local col_hdr_y   = ty + title_row_h
    local col_hdr_h   = label_h + math.floor(5 * scale)
    local div_y       = col_hdr_y + col_hdr_h
    local list_top_y  = div_y + math.floor(6 * scale)
    local avail_h     = (tbl_y + tbl_h - t_pad) - list_top_y
    local row_step_h  = body_h + math.floor(7 * scale)
    local max_visible = math.max(1, math.floor(avail_h / row_step_h))

    local start_idx, end_idx = tableWindow(self, #books, max_visible, 1)
    local tbl_hdr
    if #books == 0 then
        tbl_hdr = T("BOOKS IN PERIOD (0 BOOKS)")
    elseif #books > max_visible then
        tbl_hdr = string.format(T("BOOKS IN PERIOD (%d–%d OF %d, NEWEST FIRST)"), start_idx, end_idx, #books)
    elseif #books == 1 then
        tbl_hdr = T("BOOKS IN PERIOD (1 BOOK)")
    else
        tbl_hdr = string.format(T("BOOKS IN PERIOD (%d BOOKS)"), #books)
    end
    drawTextFit(bb, tx, ty, label_face, tbl_hdr, tw, C_BLACK)

    local function drawRightAligned(x_left, col_w, top, face, str)
        local text_w = measureText(face, str)
        local draw_x = math.max(x_left, x_left + col_w - text_w)
        drawTextTop(bb, draw_x, top, face, str, C_BLACK)
    end

    drawTextTop(bb, col_x_title, col_hdr_y, label_face, truncateTextToWidth(hdr_book, label_face, col_title_w), C_BLACK)
    drawTextTop(bb, col_x_bar,   col_hdr_y, label_face, hdr_pace, C_BLACK)
    drawRightAligned(col_x_wpm,   col_wpm_w,   col_hdr_y, label_face, hdr_wpm)
    drawRightAligned(col_x_words, col_words_w, col_hdr_y, label_face, hdr_words)
    drawRightAligned(col_x_pgs,   col_pgs_w,   col_hdr_y, label_face, hdr_pgs)
    drawRightAligned(col_x_time,  col_time_w,  col_hdr_y, label_face, hdr_time)

    bb:paintRect(tx, div_y, tw, 1, C_BORDER)

    if #books == 0 then
        drawTextTop(bb, tx, list_top_y + math.floor(4 * scale), body_face,
            T("No books recorded in this timeframe."), C_BLACK)
        return
    end

    for idx = start_idx, end_idx do
        local bk = books[idx]
        local vis_i = idx - start_idx
        local ry = list_top_y + vis_i * row_step_h
        local is_curr = (bk.book_key == self.current_book_key)

        if is_curr then
            fillRoundedRect(bb, tx - math.floor(4 * scale), ry - math.floor(3 * scale),
                tw + math.floor(8 * scale), body_h + math.floor(5 * scale), C_CARD_BG, 4)
            strokeRoundedRect(bb, tx - math.floor(4 * scale), ry - math.floor(3 * scale),
                tw + math.floor(8 * scale), body_h + math.floor(5 * scale), 1, C_BORDER, 4)
        elseif vis_i % 2 == 1 then
            fillRoundedRect(bb, tx - math.floor(4 * scale), ry - math.floor(3 * scale),
                tw + math.floor(8 * scale), body_h + math.floor(5 * scale), C_CARD_BG, 4)
        end

        local prefix = is_curr and "▸ " or ""
        local label_title = bk.title
        if bk.author and bk.author ~= "" then
            label_title = label_title .. " · " .. bk.author
        end
        drawTextTop(bb, col_x_title, ry, body_face,
            truncateTextToWidth(prefix .. label_title, body_face, col_title_w), C_BLACK)

        local bar_h = math.max(6, math.floor(7 * scale))
        local bar_y = ry + math.floor((body_h - bar_h) / 2)
        fillRoundedRect(bb, col_x_bar, bar_y, col_bar_w, bar_h, C_WHITE, 3)
        strokeRoundedRect(bb, col_x_bar, bar_y, col_bar_w, bar_h, 1, C_BORDER, 3)
        local fill_w = math.max(4, math.floor(col_bar_w * (bk.wpm_agg / max_wpm)))
        fillRoundedRect(bb, col_x_bar, bar_y, fill_w, bar_h, C_BLACK, 3)

        drawRightAligned(col_x_wpm,   col_wpm_w,   ry, body_face, tostring(bk.wpm_agg))
        drawRightAligned(col_x_words, col_words_w, ry, body_face, formatCommaInt(bk.words))
        drawRightAligned(col_x_pgs,   col_pgs_w,   ry, body_face, tostring(bk.pages))
        drawRightAligned(col_x_time,  col_time_w,  ry, body_face, formatDurationShort(bk.seconds / 60))
    end
end

-- The height of a row of small cards, and the row itself: each a label above a value.
local function cardRowHeight(scale, heights)
    return math.floor(8 * scale) * 2 + heights.micro + math.floor(4 * scale) + heights.est_val
end
local function drawCardRow(bb, cx, top_y, cw, scale, faces, heights, cards)
    local pad_v, pad_h = math.floor(8 * scale), math.floor(10 * scale)
    local gap = math.floor(8 * scale)
    local card_w = math.floor((cw - (#cards - 1) * gap) / #cards)
    local card_h = cardRowHeight(scale, heights)
    for idx, card in ipairs(cards) do
        local x = cx + (idx - 1) * (card_w + gap)
        fillRoundedRect(bb, x, top_y, card_w, card_h, C_CARD_BG, math.floor(8 * scale))
        strokeRoundedRect(bb, x, top_y, card_w, card_h, 1, C_BORDER, math.floor(8 * scale))
        local max_w = card_w - pad_h * 2
        drawTextFit(bb, x + pad_h, top_y + pad_v, faces.micro, card.label, max_w, C_BLACK)
        drawTextFit(bb, x + pad_h, top_y + pad_v + heights.micro + math.floor(4 * scale), faces.est_val, card.value, max_w, C_BLACK)
    end
end

-- Speed for fiction and non-fiction, and how many books are neither yet.
local function kindCards(kinds)
    local function booksText(n) return string.format("%d %s", n, n == 1 and T("book") or T("books")) end
    local function card(label, g)
        if g.books == 0 then return { label = label, value = "--" } end
        return {
            label = {
                string.format("%s · %s · %s", label, booksText(g.books), formatDurationShort(g.seconds / 60)),
                string.format("%s · %s", label, booksText(g.books)),
                label,
            },
            value = g.wpm_agg and string.format("%d WPM", g.wpm_agg) or { T("Under 10 minutes read"), T("Under 10 min") },
        }
    end
    local cards = { card(T("FICTION"), kinds.fiction), card(T("NON-FICTION"), kinds.nonfiction) }
    if kinds.unsorted > 0 then
        cards[3] = {
            label = { T("NOT SORTED IN SHELFMARK"), T("NOT SORTED") },
            value = booksText(kinds.unsorted),
        }
    end
    return cards
end

function WPMLifetimeWidget:renderFooterStrip(bb, cx, est_card_y, cw, bottom_limit, scale, faces, heights, d)
    local micro_face   = faces.micro
    local micro_h      = heights.micro

    local streak_val = string.format("%d %s", d.current_streak or 0,
        (d.current_streak == 1) and T("day streak") or T("days streak"))
    if (d.longest_streak or 0) > (d.current_streak or 0) then
        streak_val = string.format("%dd now · %dd best", d.current_streak or 0, d.longest_streak or 0)
    end

    local peak_c = d.peak_circadian
    local circ_val = peak_c
        and string.format("%s · %d WPM", peak_c.label, peak_c.wpm)
        or "--"

    local third_col
    if (d.books_count or 0) > 1 and d.slowest_book_wpm and d.fastest_book_wpm then
        third_col = {
            label = T("BOOK PACE RANGE"),
            value = string.format("%d–%d WPM", d.slowest_book_wpm, d.fastest_book_wpm),
        }
    else
        local avg_wpp = (d.total_pages and d.total_pages > 0) and round(d.total_words / d.total_pages) or 0
        third_col = {
            label = T("AVG WORDS / PAGE"),
            value = string.format("~%d words", avg_wpp),
        }
    end

    local est_cols = {
        { label = T("READING CONSISTENCY"), value = streak_val },
        { label = T("PEAK TIME OF DAY"),    value = circ_val },
        third_col,
    }

    if est_card_y then drawCardRow(bb, cx, est_card_y, cw, scale, faces, heights, est_cols) end

    local note = {
        T("Tap a timeframe pill or swipe left/right to switch range  ·  Tap ✕ to close"),
        T("Swipe left/right to switch range") .. "  ·  " .. T("✕ to close"),
    }
    if self.table_view then
        note = {
            T("Swipe up or down for more books") .. "  ·  " .. T("Swipe left/right to switch range") .. "  ·  " .. T("Tap ✕ to close"),
            T("Swipe up or down for more books") .. "  ·  " .. T("✕ to close"),
        }
    end
    drawTextFit(bb, cx, bottom_limit - micro_h, micro_face, note, cw, C_BLACK, "center")
end

function WPMLifetimeWidget:renderDashboard(bb, x, y)
    local sw = self.dimen.w
    local sh = self.dimen.h
    local scale = Screen:scaleBySize(100) / 100

    local outer_margin = math.floor(8 * scale)
    local pad = math.floor(14 * scale)
    local section_gap = math.floor(9 * scale)

    bb:paintRect(x, y, sw, sh, C_WHITE)
    strokeRoundedRect(bb, x + outer_margin, y + outer_margin,
        sw - outer_margin * 2, sh - outer_margin * 2, 2, C_BLACK, math.floor(10 * scale))

    local cx = x + outer_margin + pad
    local cw = sw - 2 * (outer_margin + pad)
    local cy = y + outer_margin + pad
    local bottom_limit = y + sh - outer_margin - pad

    local faces = {
        title   = safeGetFace("tfont", 20),
        kpi_val = safeGetFace("tfont", 17),
        est_val = safeGetFace("tfont", 15),
        sub     = safeGetFace("smallinfofont", 14),
        body    = safeGetFace("smallinfofont", 13),
        label   = safeGetFace("smallinfofont", 11),
        micro   = safeGetFace("smallinfofont", 10),
    }

    local _mw, micro_h, micro_ascent = measureText(faces.micro, "Ag")
    local heights = {
        title        = lineHeight(faces.title),
        sub          = lineHeight(faces.sub),
        kpi_val      = lineHeight(faces.kpi_val),
        est_val      = lineHeight(faces.est_val),
        body         = lineHeight(faces.body),
        label        = lineHeight(faces.label),
        micro        = micro_h,
        micro_ascent = micro_ascent,
    }

    -- Top Header + Close Button
    local header_gap = math.floor(3 * scale)
    local header_text_block_h = heights.title + header_gap + heights.sub
    local close_btn_size = math.max(math.floor(34 * scale), header_text_block_h)
    local close_x = cx + cw - close_btn_size
    local close_y = cy

    self.close_rect = {
        x = close_x - math.floor(6 * scale),
        y = close_y - math.floor(6 * scale),
        w = close_btn_size + math.floor(12 * scale),
        h = close_btn_size + math.floor(12 * scale),
    }

    fillRoundedRect(bb, close_x, close_y, close_btn_size, close_btn_size, C_CARD_BG, math.floor(8 * scale))
    strokeRoundedRect(bb, close_x, close_y, close_btn_size, close_btn_size, 1, C_BORDER, math.floor(8 * scale))

    local btn_cx = close_x + math.floor(close_btn_size / 2)
    local btn_cy = close_y + math.floor(close_btn_size / 2)
    local arm = math.max(5, math.floor(close_btn_size * 0.22))
    local x_thick = math.max(2, math.floor(2 * scale))
    drawLine(bb, btn_cx - arm, btn_cy - arm, btn_cx + arm, btn_cy + arm, x_thick, C_BLACK)
    drawLine(bb, btn_cx - arm, btn_cy + arm, btn_cx + arm, btn_cy - arm, x_thick, C_BLACK)

    local d = self.data or {
        books_count = 0, total_words = 0, total_seconds = 0, total_pages = 0,
        wpm_agg = 0, daily_series = {}, circadian = {}, books = {},
    }
    local _days, tf_label = self:getDaysForTf(self.active_tf)
    self.tab1_rect, self.tab2_rect = drawHeaderTabs(bb, close_x, cy, close_btn_size, scale, faces, heights,
        T("1 · Speed"), T("2 · Books"), self.active_tab, false)
    local header_max_w = math.max(80, self.tab1_rect.x - cx - math.floor(12 * scale))
    drawTextFit(bb, cx, cy, faces.title, T("Cross-Book Lifetime Ledger"), header_max_w, C_BLACK)

    local sub_text
    if self.active_tf == "all" then
        local books_txt = string.format("%d %s", d.books_count or 0, d.books_count == 1 and T("book") or T("books"))
        local words_txt = formatCommaInt(d.total_words or 0)
        sub_text = {
            string.format(T("All-Time Library  ·  %s  ·  %s words logged"), books_txt, words_txt),
            string.format(T("%s  ·  %s words"), books_txt, words_txt),
        }
    else
        local books_txt = string.format("%d %s", d.books_count or 0, d.books_count == 1 and T("book") or T("books"))
        local words_txt = formatCommaInt(d.total_words or 0)
        sub_text = {
            string.format(T("Window: Last %s (since %s)  ·  %s  ·  %s words"), tf_label, d.cutoff_day or "", books_txt, words_txt),
            string.format(T("Last %s  ·  %s  ·  %s words"), tf_label, books_txt, words_txt),
            string.format(T("%s  ·  %s words"), books_txt, words_txt),
        }
    end
    drawTextFit(bb, cx, cy + heights.title + header_gap, faces.sub, sub_text, header_max_w, C_BLACK)

    -- Interactive 6-Pill Timeframe Selector Strip
    local pill_bar_y = cy + close_btn_size + math.floor(8 * scale)
    local pill_gap = math.floor(6 * scale)
    local pill_count = #LIFETIME_TIMEFRAMES
    local pill_w = math.floor((cw - (pill_count - 1) * pill_gap) / pill_count)
    local pill_h = math.max(math.floor(28 * scale), heights.label + math.floor(11 * scale))
    local use_short = (pill_w < math.floor(82 * scale))

    self.tf_rects = {}
    for idx, tf in ipairs(LIFETIME_TIMEFRAMES) do
        local px = cx + (idx - 1) * (pill_w + pill_gap)
        local is_active = (self.active_tf == tf.id)
        self.tf_rects[tf.id] = { x = px, y = pill_bar_y, w = pill_w, h = pill_h }

        fillRoundedRect(bb, px, pill_bar_y, pill_w, pill_h,
            is_active and C_BLACK or C_CARD_BG, math.floor(7 * scale))
        strokeRoundedRect(bb, px, pill_bar_y, pill_w, pill_h, 1,
            is_active and C_BLACK or C_BORDER, math.floor(7 * scale))

        local lbl = use_short and tf.short or tf.label
        local lw = measureText(faces.label, lbl)
        drawTextTop(bb, px + math.floor((pill_w - lw) / 2),
            pill_bar_y + math.floor((pill_h - heights.label) / 2),
            faces.label, lbl, is_active and C_WHITE or C_BLACK)
    end

    local top_y = pill_bar_y + pill_h + section_gap

    -- 1. Top 4-Card KPI Strip
    local kpi_h = self:renderKPIs(bb, cx, top_y, cw, scale, faces, heights, d)

    -- 2. The space below them: books on one tab, charts on the other
    local mid_y = top_y + kpi_h + section_gap
    if d.kinds then
        drawCardRow(bb, cx, mid_y, cw, scale, faces, heights, kindCards(d.kinds))
        mid_y = mid_y + cardRowHeight(scale, heights) + section_gap
    end
    local tbl, _none, side, est_card_y
    if self.active_tab == 2 then
        tbl, _none, side, est_card_y = layoutPanels(cx, cw, mid_y,
            bottom_limit, scale, heights, section_gap, -section_gap, math.floor(150 * scale))
        self:renderBooksTable(bb, cx, mid_y, cw, tbl.h, scale, faces, heights, d)
    else
        local circ_hdr = (self.active_tf == "all")
            and T("ALL-TIME CIRCADIAN VELOCITY")
            or string.format(T("%s CIRCADIAN VELOCITY"), string.upper(tf_label))
        local chart, circ
        chart, circ, side, est_card_y = layoutPanels(cx, cw, mid_y,
            bottom_limit, scale, heights, section_gap,
            circadianHeight(scale, heights, 1), circadianHeight(scale, heights, 2))
        self:renderVelocityChart(bb, chart.x, chart.y, chart.w, chart.h, scale, faces, heights, d)
        renderCircadianStrip(bb, circ.x, circ.y, circ.w, scale, faces, heights,
            d.circadian or {}, d.peak_circadian, circ_hdr, side and 2 or 1, circ.h)
    end

    -- 3. Bottom cards, if there is room, and the note
    self:renderFooterStrip(bb, cx, est_card_y, cw, bottom_limit, scale, faces, heights, d)
end

function WPMLifetimeWidget:paintTo(bb, x, y)
    local ok, err = pcall(function()
        self:renderDashboard(bb, x, y)
    end)
    if not ok then
        self.render_failed = true
        bb:paintRect(x, y, self.dimen.w, self.dimen.h, C_WHITE)
        local face = safeGetFace("smallinfofont", 14)
        if face and RenderText.renderUtf8Text then
            local msg = "Lifetime ledger error (tap to close): " .. tostring(err)
            local line_y = y + 60
            for idx = 1, #msg, 52 do
                local chunk = msg:sub(idx, idx + 51)
                pcall(function()
                    RenderText:renderUtf8Text(bb, x + 24, line_y, face, chunk, true, false, C_BLACK)
                end)
                line_y = line_y + 26
            end
        end
    else
        self.render_failed = false
    end
end

-- ---------------------------------------------------------------------
-- Reading-position bookkeeping and statistics helpers
-- ---------------------------------------------------------------------
local BIN_COUNT = 4000
local REREAD_OVERLAP = 0.5
local MAX_PENDING = 40
local SPARK_BLOCKS = { "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" }

local function binRange(a, b)
    if not a or not b then
        return nil
    end
    local first = math.floor(a * BIN_COUNT) + 1
    local last = math.ceil(b * BIN_COUNT)
    if first < 1 then first = 1 end
    if first > BIN_COUNT then first = BIN_COUNT end
    if last < first then last = first end
    if last > BIN_COUNT then last = BIN_COUNT end
    return first, last
end

local function newGroup()
    return { n = 0, words = 0, seconds = 0, wpms = {}, wpps = {} }
end

local function addToGroup(g, e)
    g.n = g.n + 1
    g.words = g.words + e.words
    g.seconds = g.seconds + e.seconds
    g.wpms[#g.wpms + 1] = e.wpm
    g.wpps[#g.wpps + 1] = e.words
end

local function finishGroup(g)
    local out = { n = g.n, words = g.words, seconds = g.seconds }
    if g.n > 0 and g.seconds > 0 then
        local wsum, psum = 0, 0
        for _i, v in ipairs(g.wpms) do wsum = wsum + v end
        for _i, v in ipairs(g.wpps) do psum = psum + v end
        local q25, med, q75 = quartilesOf(g.wpms)
        local _pq25, pmed, _pq75 = quartilesOf(g.wpps)
        out.wpm_agg    = round(g.words / g.seconds * 60)
        out.wpm_avg    = round(wsum / g.n)
        out.wpm_q25    = round(q25)
        out.wpm_med    = round(med)
        out.wpm_q75    = round(q75)
        out.wpm_iqr    = round(q75 - q25)
        out.wpm_spread = round((q75 - q25) / 2)
        out.wpp_avg    = round(psum / g.n)
        out.wpp_med    = round(pmed)
    end
    return out
end

local function computeMetrics(history, today)
    local book, today_g = newGroup(), newGroup()
    local by_chap, order, last_idx = {}, {}, {}
    local circ_groups = {
        morning   = newGroup(),
        afternoon = newGroup(),
        evening   = newGroup(),
        night     = newGroup(),
    }
    local fastest, slowest
    for i, e in ipairs(history) do
        addToGroup(book, e)
        local ch = e.chapter
        if not by_chap[ch] then
            by_chap[ch] = newGroup()
            order[#order + 1] = ch
        end
        addToGroup(by_chap[ch], e)
        last_idx[ch] = i
        if today and e.timestamp and e.timestamp:sub(1, 10) == today then
            addToGroup(today_g, e)
        end
        local hr = parseHourFromTimestamp(e.timestamp)
        local slot_id = getCircadianSlotForHour(hr)
        if slot_id and circ_groups[slot_id] then
            addToGroup(circ_groups[slot_id], e)
        end
        if not fastest or e.wpm > fastest.wpm then fastest = e end
        if not slowest or e.wpm < slowest.wpm then slowest = e end
    end
    local m = {
        book = finishGroup(book),
        today = finishGroup(today_g),
        chapters = {},
        chapter_order = order,
        last_idx = last_idx,
        circadian = {},
        peak_circadian = nil,
        last = history[#history],
        recent = {},
        fastest = fastest,
        slowest = slowest,
    }
    for ch, g in pairs(by_chap) do
        m.chapters[ch] = finishGroup(g)
    end
    local best_circ_wpm = 0
    for _i, slot in ipairs(CIRCADIAN_SLOTS) do
        local fg = finishGroup(circ_groups[slot.id])
        m.circadian[slot.id] = fg
        local slot_wpm = fg.wpm_med or fg.wpm_agg or 0
        if fg.n > 0 and slot_wpm > best_circ_wpm then
            best_circ_wpm = slot_wpm
            m.peak_circadian = { id = slot.id, label = slot.label, short = slot.short, wpm = slot_wpm, n = fg.n }
        end
    end
    for i = math.max(1, #history - 9), #history do
        m.recent[#m.recent + 1] = history[i].wpm
    end
    return m
end

local function pickChapters(m, current)
    local lastname, best = nil, 0
    for ch, idx in pairs(m.last_idx) do
        if ch ~= current and idx > best then
            best = idx
            lastname = ch
        end
    end
    return m.chapters[current], lastname and m.chapters[lastname] or nil, lastname
end

local function fmtDuration(secs)
    local mins = math.floor(math.max(0, secs) / 60 + 0.5)
    if mins < 60 then
        return string.format("%dm", mins)
    end
    return string.format("%dh%02dm", math.floor(mins / 60), mins % 60)
end

local function sparkline(values)
    if #values < 2 then
        return nil
    end
    local lo, hi = math.huge, -math.huge
    for _i, v in ipairs(values) do
        if v < lo then lo = v end
        if v > hi then hi = v end
    end
    local out = {}
    for _i, v in ipairs(values) do
        local idx = 4
        if hi > lo then
            idx = 1 + math.floor((v - lo) / (hi - lo) * 7 + 0.5)
        end
        out[#out + 1] = SPARK_BLOCKS[idx]
    end
    return table.concat(out)
end

local METRICS = {}

local function addMetric(id, group, unit, title, fn)
    METRICS[#METRICS + 1] = { id = id, group = group, unit = unit, title = title, fn = fn }
end

local function fmtVal(label, v)
    if v == nil then
        return nil
    end
    return string.format("%s %d", label, v)
end

local STYLE_ORDER = { "minimal", "full", "set_a", "set_b", "set_c", "set_d", "set_e", "set_f", "set_g" }
local STYLE_NAMES = {
    minimal = T("Minimal:  Ch 281 · Bk 265 wpm"),
    full    = T("Full text:  Ch med 281 · Bk avg 265 wpm"),
    set_a   = T("Set A (Editorial):  § 281  Σ 265 wpm  »§ 12m"),
    set_b   = T("Set B (Arrows):  » 281  Σ 265 wpm  →Σ 1h 20m"),
    set_c   = T("Set C (Shapes):  ■ 281  ● 265 wpm  ▲12%"),
    set_d   = T("Set D (Blocks):  ▅ 281  █ 265 wpm  ▃ 290"),
    set_e   = T("Set E (Stars & Suits):  ★ 281  ♥ 265 wpm  ♦ 310"),
    set_f   = T("Set F (Time & Energy):  ☀ 281  ⚡ 265 wpm  ⏱ 12m"),
    set_g   = T("Set G (Phases & Gems):  ◑ 281  ◕ 265 wpm  ◆ 310"),
}
local STYLE_SEPARATOR = {
    minimal = " · ",
    full    = " · ",
    set_a   = "  ",
    set_b   = "  ",
    set_c   = "  ",
    set_d   = "  ",
    set_e   = "  ",
    set_f   = "  ",
    set_g   = "  ",
}
local LABELS = {
    full = {
        page = "Pg", chap = "Ch", lchap = "LCh", book = "Bk", ses = "Ses", today = "Today",
        lifetime = "All-time", this = "This", last = "Last",
        chleft = "Ch left %s", bookleft = "Book left %s",
        pace_up = "Pace +%d%%", pace_down = "Pace -%d%%",
        lt_up = "All +%d%%", lt_down = "All -%d%%", read = "Read %dw",
    },
    minimal = {
        page = "Pg", chap = "Ch", lchap = "LCh", book = "Bk", ses = "Ses", today = "Today",
        lifetime = "All", this = "Now", last = "Last",
        chleft = "Ch left %s", bookleft = "Bk left %s",
        pace_up = "Pace +%d%%", pace_down = "Pace -%d%%",
        lt_up = "All +%d%%", lt_down = "All -%d%%", read = "Read %dw",
    },
    set_a = {
        page = "¶", chap = "§", lchap = "‹§", book = "Σ", ses = "°", today = "×",
        lifetime = "∞", this = "°", last = "«",
        chleft = "»§ %s", bookleft = "»Σ %s",
        pace_up = "»%d%%", pace_down = "«%d%%",
        lt_up = "∞+%d%%", lt_down = "∞-%d%%", read = "§%dw",
    },
    set_b = {
        page = "›", chap = "»", lchap = "‹", book = "Σ", ses = "→", today = "←",
        lifetime = "∞", this = "›", last = "‹",
        chleft = "→» %s", bookleft = "→Σ %s",
        pace_up = "→+%d%%", pace_down = "←-%d%%",
        lt_up = "∞+%d%%", lt_down = "∞-%d%%", read = "Σ%dw",
    },
    set_c = {
        page = "►", chap = "■", lchap = "‹■", book = "●", ses = "▲", today = "●",
        lifetime = "◆", this = "►", last = "‹►",
        chleft = "→■ %s", bookleft = "→● %s",
        pace_up = "▲%d%%", pace_down = "▼%d%%",
        lt_up = "◆+%d%%", lt_down = "◆-%d%%", read = "■%dw",
    },
    set_d = {
        page = "▃", chap = "▅", lchap = "▂", book = "█", ses = "▇", today = "▁",
        lifetime = "▉", this = "▄", last = "▂",
        chleft = "→▅ %s", bookleft = "→█ %s",
        pace_up = "▇+%d%%", pace_down = "▁-%d%%",
        lt_up = "▉+%d%%", lt_down = "▉-%d%%", read = "█%dw",
    },
    set_e = {
        page = "☆", chap = "★", lchap = "‹★", book = "♥", ses = "♦", today = "✓",
        lifetime = "♠", this = "☆", last = "‹☆",
        chleft = "✔★ %s", bookleft = "✔♥ %s",
        pace_up = "★+%d%%", pace_down = "☆-%d%%",
        lt_up = "♠+%d%%", lt_down = "♠-%d%%", read = "♦%dw",
    },
    set_f = {
        page = "☾", chap = "☀", lchap = "‹☀", book = "⚡", ses = "⏱", today = "⌛",
        lifetime = "✦", this = "☾", last = "‹☾",
        chleft = "⏱☀ %s", bookleft = "⌛⚡ %s",
        pace_up = "⚡+%d%%", pace_down = "☾-%d%%",
        lt_up = "✦+%d%%", lt_down = "✦-%d%%", read = "☀%dw",
    },
    set_g = {
        page = "◔", chap = "◑", lchap = "‹◑", book = "◕", ses = "◆", today = "◐",
        lifetime = "◉", this = "◔", last = "○",
        chleft = "○◑ %s", bookleft = "○◕ %s",
        pace_up = "◆+%d%%", pace_down = "○-%d%%",
        lt_up = "◉+%d%%", lt_down = "◉-%d%%", read = "◆%dw",
    },
}

local SCOPES = {
    { key = "chap",  label = "Ch",  name = T("This chapter"), sel = function(c) return c.cur end },
    { key = "lchap", label = "LCh", name = T("Last chapter"), sel = function(c) return c.lastc end },
    { key = "book",  label = "Bk",  name = T("Whole book"),   sel = function(c) return c.m.book end },
}
local WPM_VARIANTS = {
    { suffix = "",     tag = "",    field = "wpm_agg", title = T("total words / total time") },
    { suffix = "_avg", tag = "avg", field = "wpm_avg", title = T("average of pages") },
    { suffix = "_med", tag = "med", field = "wpm_med", title = T("median of pages") },
}
local WPP_VARIANTS = {
    { suffix = "_avg", tag = "avg", field = "wpp_avg", title = T("average") },
    { suffix = "_med", tag = "med", field = "wpp_med", title = T("median") },
}

local function scopedLabel(c, sc, v)
    local label = c.lab[sc.key]
    if c.full and v.tag ~= "" then
        return label .. " " .. v.tag
    end
    return label
end

addMetric("wpm_last", "wpm", "wpm", T("Last page"), function(c)
    local last = c.plugin:getLastPage(c.m)
    return last and fmtVal(c.lab.page, last.wpm) or nil
end)
for _i, sc in ipairs(SCOPES) do
    for _j, v in ipairs(WPM_VARIANTS) do
        addMetric("wpm_" .. sc.key .. v.suffix, "wpm", "wpm", sc.name .. " - " .. v.title, function(c)
            local g = sc.sel(c)
            return g and fmtVal(scopedLabel(c, sc, v), g[v.field]) or nil
        end)
    end
end
addMetric("wpm_session", "wpm", "wpm", T("This reading session"), function(c)
    local ss = c.plugin.session
    if ss and ss.seconds > 0 then
        return fmtVal(c.lab.ses, round(ss.words / ss.seconds * 60))
    end
end)
addMetric("wpm_today", "wpm", "wpm", T("Today (all sessions, total words / time)"), function(c)
    return fmtVal(c.lab.today, c.m.today.wpm_agg)
end)
addMetric("wpm_circadian", "wpm", "wpm", T("Current time-of-day window (Circadian)"), function(c)
    local slot_id = getCurrentCircadianSlot()
    local slot = CIRCADIAN_BY_ID[slot_id]
    local g = c.m.circadian and c.m.circadian[slot_id]
    local wpm = g and (g.wpm_med or g.wpm_agg) or nil
    if not wpm then
        local lt = c.plugin:getLifetimeStats()
        local lt_g = lt and lt.circadian and lt.circadian[slot_id]
        wpm = lt_g and lt_g.wpm_agg or nil
    end
    return (slot and wpm) and fmtVal(slot.short, wpm) or nil
end)
addMetric("wpm_lifetime", "wpm", "wpm", T("All-time cross-book average"), function(c)
    local lt = c.plugin:getLifetimeStats()
    return (lt and lt.lifetime_wpm and lt.lifetime_wpm > 0) and fmtVal(c.lab.lifetime, lt.lifetime_wpm) or nil
end)

addMetric("wpp_this", "wpp", "w/p", T("This page (words on screen now)"), function(c)
    local w = c.plugin.current_words
    if w and w > 0 then
        return fmtVal(c.lab.this, w)
    end
end)
addMetric("wpp_last", "wpp", "w/p", T("Last page"), function(c)
    local last = c.plugin:getLastPage(c.m)
    return last and fmtVal(c.lab.last, last.words) or nil
end)
for _i, sc in ipairs(SCOPES) do
    for _j, v in ipairs(WPP_VARIANTS) do
        addMetric("wpp_" .. sc.key .. v.suffix, "wpp", "w/p", sc.name .. " - " .. v.title, function(c)
            local g = sc.sel(c)
            return g and fmtVal(scopedLabel(c, sc, v), g[v.field]) or nil
        end)
    end
end

addMetric("left_chap", "time", nil, T("Estimated time left in chapter (circadian-weighted)"), function(c)
    local t = c.times()
    return t.chap and string.format(c.lab.chleft, fmtDuration(t.chap)) or nil
end)
addMetric("left_book", "time", nil, T("Estimated time left in book (circadian-weighted)"), function(c)
    local t = c.times()
    return t.book and string.format(c.lab.bookleft, fmtDuration(t.book)) or nil
end)
addMetric("pace", "time", nil, T("Pace: last page vs book average"), function(c)
    local last, bk = c.plugin:getLastPage(c.m), c.m.book.wpm_agg
    if last and bk and bk > 0 then
        local pct = round((last.wpm / bk - 1) * 100)
        return string.format(pct >= 0 and c.lab.pace_up or c.lab.pace_down, math.abs(pct))
    end
end)
addMetric("pace_lifetime", "time", nil, T("Pace: book average vs all-time average"), function(c)
    local bk = c.m.book.wpm_agg
    local lt = c.plugin:getLifetimeStats()
    if bk and bk > 0 and lt and lt.lifetime_wpm and lt.lifetime_wpm > 0 then
        local pct = round((bk / lt.lifetime_wpm - 1) * 100)
        return string.format(pct >= 0 and c.lab.lt_up or c.lab.lt_down, math.abs(pct))
    end
end)
addMetric("trend", "time", nil, T("Trend: last 10 pages (bar graph)"), function(c)
    return sparkline(c.m.recent)
end)
addMetric("ses_words", "time", nil, T("Words read this session"), function(c)
    local ss = c.plugin.session
    if ss and ss.words > 0 then
        return string.format(c.lab.read, ss.words)
    end
end)

local GROUPS = {
    { id = "wpm",  title = T("Words per minute") },
    { id = "wpp",  title = T("Words per page") },
    { id = "time", title = T("Time left, pace & trend") },
}

local PRESETS = {
    book_and_wpp     = { "wpm_book", "wpp_book_avg" },
    page_and_book    = { "wpm_last", "wpm_book" },
    chapter_and_book = { "wpm_chap", "wpm_book" },
    circadian        = { "wpm_circadian", "wpm_book", "wpm_lifetime", "left_chap" },
    detailed         = { "wpm_last", "wpm_chap", "wpm_book", "left_chap" },
    pace             = { "wpm_last", "pace", "trend" },
}
local MODE_ORDER = { "book_and_wpp", "page_and_book", "chapter_and_book", "circadian", "detailed", "pace", "custom" }
local MODE_NAMES = {
    book_and_wpp     = T("Classic: Book WPM + Avg Words/Page"),
    page_and_book    = T("Last Page WPM + Book WPM"),
    chapter_and_book = T("Chapter WPM + Book WPM"),
    circadian        = T("Circadian: Window WPM + Book + Lifetime + Time left"),
    detailed         = T("Detailed: Last page, chapter, book, time left"),
    pace             = T("Pace: Last page, pace vs book, trend"),
    custom           = T("Custom (your checkboxes)"),
    hidden           = T("Hidden"),
}

local function toast(text)
    local ok, Notification = pcall(require, "ui/widget/notification")
    if ok and Notification then
        pcall(function() Notification:notify(text) end)
    end
end

local WPMTracker = WidgetContainer:extend{
    name = "wpmtracker",
    -- Also loaded in the file manager, so Reading insights can offer the
    -- cross-book speed page without a book being open.
    is_doc_only = false,
}

function WPMTracker:init()
    self.ui.menu:registerToMainMenu(self)
    self:registerDispatcherActions()
    self.current_page = nil
    self.current_words = 0
    self.current_chapter = "Unknown Chapter"
    self.page_start_time = nil
    self.paused_elapsed = 0
    self.is_suspended = false
    self.footer_registered = false

    self.footer_mode = G_reader_settings:readSetting("wpmtracker_footer_mode") or "book_and_wpp"
    if self.footer_mode ~= "hidden" and self.footer_mode ~= "custom" and not PRESETS[self.footer_mode] then
        self.footer_mode = "book_and_wpp"
    end
    self.custom_items = {}
    local saved_items = G_reader_settings:readSetting("wpmtracker_custom_items")
    if type(saved_items) == "table" then
        for _i, id in ipairs(saved_items) do
            self.custom_items[id] = true
        end
    end
    self.toast_enabled = G_reader_settings:readSetting("wpmtracker_toast") == true
    self.style = G_reader_settings:readSetting("wpmtracker_style")
    if self.style == "icons" then
        self.style = "set_a"
    elseif self.style == "shapes" then
        self.style = "set_c"
    end
    if not LABELS[self.style or ""] then
        self.style = "minimal"
    end
    self.pending = {}
    self.flips = {}
    self.pending_count = 0
    self.session = { words = 0, seconds = 0, pages = 0 }
    self.landing_skip = true
    self.min_page_seconds = tonumber(G_reader_settings:readSetting("wpmtracker_min_page_seconds")) or DEFAULT_MIN_PAGE_SECONDS
    self.max_page_seconds = tonumber(G_reader_settings:readSetting("wpmtracker_max_page_seconds")) or DEFAULT_MAX_PAGE_SECONDS
    self.min_wpm = tonumber(G_reader_settings:readSetting("wpmtracker_min_wpm")) or DEFAULT_MIN_WPM
    self.max_wpm = tonumber(G_reader_settings:readSetting("wpmtracker_max_wpm")) or DEFAULT_MAX_WPM

    self.additional_footer_content_func = function()
        return self:getFooterText()
    end
end

-- ---------------------------------------------------------------------
-- Cross-Book Lifetime SQLite Ledger (wpm_lifetime.sqlite3)
-- ---------------------------------------------------------------------
function WPMTracker:getLifetimeDBPath()
    return DataStorage:getSettingsDir() .. "/wpm_lifetime.sqlite3"
end

function WPMTracker:getBookLedgerKey()
    if self.ui and self.ui.document and self.ui.document.file then
        return self.ui.document.file
    end
    return self:getStatsFilePath()
end

function WPMTracker:openLifetimeDB()
    if not ok_sq3 or not SQ3 then
        return nil
    end
    local ok, conn = pcall(function()
        return SQ3.open(self:getLifetimeDBPath())
    end)
    if not ok or not conn then
        return nil
    end
    local schema_ok = pcall(function()
        conn:exec([[
            CREATE TABLE IF NOT EXISTS books (
                book_key TEXT PRIMARY KEY,
                title TEXT,
                author TEXT,
                words INTEGER NOT NULL DEFAULT 0,
                seconds INTEGER NOT NULL DEFAULT 0,
                pages INTEGER NOT NULL DEFAULT 0,
                wpm_agg INTEGER NOT NULL DEFAULT 0,
                wpm_med INTEGER NOT NULL DEFAULT 0,
                wpm_iqr INTEGER NOT NULL DEFAULT 0,
                reread_pages INTEGER NOT NULL DEFAULT 0,
                reread_seconds INTEGER NOT NULL DEFAULT 0,
                updated_at TEXT
            );
            CREATE TABLE IF NOT EXISTS book_circadian (
                book_key TEXT NOT NULL,
                slot TEXT NOT NULL,
                words INTEGER NOT NULL DEFAULT 0,
                seconds INTEGER NOT NULL DEFAULT 0,
                pages INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (book_key, slot)
            );
            CREATE TABLE IF NOT EXISTS page_logs (
                book_key TEXT NOT NULL,
                seq INTEGER NOT NULL,
                page INTEGER NOT NULL,
                chapter TEXT,
                words INTEGER NOT NULL,
                seconds INTEGER NOT NULL,
                wpm INTEGER NOT NULL,
                day TEXT NOT NULL,
                slot TEXT NOT NULL,
                timestamp TEXT NOT NULL,
                PRIMARY KEY (book_key, seq)
            );
            CREATE INDEX IF NOT EXISTS idx_page_logs_day ON page_logs(day);
        ]])
    end)
    if not schema_ok then
        pcall(function() conn:close() end)
        return nil
    end
    return conn
end

function WPMTracker:syncLifetimeLedger()
    if not self.stats then return end
    local conn = self:openLifetimeDB()
    if not conn then return end

    local s = self:getFilteredStats()
    local all_pages = self:getAllPages()
    local m = self:getMetrics()
    local bk = m.book or {}
    local rr = self.stats.reread or { pages = 0, seconds = 0 }
    local key = self:getBookLedgerKey()
    local title = self:getBookTitle()
    local author = self:getBookAuthor()
    local now_str = os.date("%Y-%m-%d %H:%M")
    local fallback_day = os.date("%Y-%m-%d")

    local tx_ok = pcall(function()
        conn:exec("BEGIN IMMEDIATE TRANSACTION;")

        local stmt = conn:prepare([[
            INSERT OR REPLACE INTO books
            (book_key, title, author, words, seconds, pages, wpm_agg, wpm_med, wpm_iqr, reread_pages, reread_seconds, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ]])
        stmt:reset():bind(
            key,
            title,
            author,
            s.total_words or 0,
            s.total_seconds or 0,
            s.pages_logged or 0,
            bk.wpm_agg or 0,
            bk.wpm_med or 0,
            bk.wpm_iqr or 0,
            rr.pages or 0,
            rr.seconds or 0,
            now_str
        ):step()
        stmt:close()

        local c_stmt = conn:prepare([[
            INSERT OR REPLACE INTO book_circadian (book_key, slot, words, seconds, pages)
            VALUES (?, ?, ?, ?, ?)
        ]])
        for _i, slot in ipairs(CIRCADIAN_SLOTS) do
            local cg = (m.circadian and m.circadian[slot.id]) or { words = 0, seconds = 0, n = 0 }
            c_stmt:reset():bind(
                key,
                slot.id,
                cg.words or 0,
                cg.seconds or 0,
                cg.n or 0
            ):step()
        end
        c_stmt:close()

        local del_stmt = conn:prepare("DELETE FROM page_logs WHERE book_key = ?")
        del_stmt:reset():bind(key):step()
        del_stmt:close()

        local p_stmt = conn:prepare([[
            INSERT INTO page_logs (book_key, seq, page, chapter, words, seconds, wpm, day, slot, timestamp)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ]])
        for idx, entry in ipairs(all_pages) do
            local ts = entry.timestamp or now_str
            local day = parseDayFromTimestamp(ts) or fallback_day
            local slot_id = getCircadianSlotForHour(parseHourFromTimestamp(ts)) or "afternoon"
            p_stmt:reset():bind(
                key,
                idx,
                entry.page or idx,
                entry.chapter or "",
                entry.words or 0,
                entry.seconds or 0,
                entry.wpm or 0,
                day,
                slot_id,
                ts
            ):step()
        end
        p_stmt:close()

        conn:exec("COMMIT;")
    end)

    if not tx_ok then
        pcall(function() conn:exec("ROLLBACK;") end)
    end

    pcall(function() conn:close() end)
    self._lifetime_cache = nil
    self:updateAutoCutoffs()
end

-- One-time backfill for older books already in the books table that lack page_logs rows,
-- and for the pages outside the cutoffs, which were once left out of page_logs.
function WPMTracker:backfillLifetimeFromSidecars()
    local conn = self:openLifetimeDB()
    if not conn then return end

    local missing_keys = {}
    local every_book = not G_reader_settings:isTrue("wpmtracker_ledger_has_all_pages")
    pcall(function()
        local stmt = conn:prepare(every_book and "SELECT book_key FROM books" or [[
            SELECT b.book_key
            FROM books b
            LEFT JOIN (SELECT DISTINCT book_key FROM page_logs) p ON b.book_key = p.book_key
            WHERE b.pages > 0 AND p.book_key IS NULL
        ]])
        while true do
            local row = stmt:step()
            if not row then break end
            missing_keys[#missing_keys + 1] = tostring(row[1])
        end
        stmt:close()
    end)

    if #missing_keys == 0 then
        G_reader_settings:makeTrue("wpmtracker_ledger_has_all_pages")
        pcall(function() conn:close() end)
        return
    end

    local fallback_day = os.date("%Y-%m-%d")
    local tx_ok = pcall(function()
        conn:exec("BEGIN IMMEDIATE TRANSACTION;")
        local p_stmt = conn:prepare([[
            INSERT OR REPLACE INTO page_logs (book_key, seq, page, chapter, words, seconds, wpm, day, slot, timestamp)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ]])
        for _i, bkey in ipairs(missing_keys) do
            local ok_sc, sidecar_dir = pcall(function()
                return DocSettings:getSidecarDir(bkey)
            end)
            if ok_sc and sidecar_dir then
                local stats_path = sidecar_dir .. "/wpm_stats.lua"
                local ls = LuaSettings:open(stats_path)
                local raw_stats = ls and ls:readSetting("stats")
                if raw_stats and type(raw_stats.page_history) == "table" then
                    local seq = 0
                    for _j, entry in ipairs(raw_stats.page_history) do
                        local wpm = entry.wpm
                        if (not wpm or wpm <= 0) and entry.seconds and entry.seconds > 0 then
                            wpm = round((entry.words / entry.seconds) * 60)
                        end
                        if entry.words and entry.words > 0 and entry.seconds and entry.seconds > 0 then
                            seq = seq + 1
                            local ts = entry.timestamp or (fallback_day .. " 12:00")
                            local day = parseDayFromTimestamp(ts) or fallback_day
                            local slot_id = getCircadianSlotForHour(parseHourFromTimestamp(ts)) or "afternoon"
                            p_stmt:reset():bind(
                                bkey,
                                seq,
                                entry.page or seq,
                                entry.chapter or "",
                                entry.words or 0,
                                entry.seconds or 0,
                                wpm or 0,
                                day,
                                slot_id,
                                ts
                            ):step()
                        end
                    end
                end
            end
        end
        p_stmt:close()
        conn:exec("COMMIT;")
    end)

    if not tx_ok then
        pcall(function() conn:exec("ROLLBACK;") end)
    else
        G_reader_settings:makeTrue("wpmtracker_ledger_has_all_pages")
    end
    pcall(function() conn:close() end)
end

-- Queries page_logs for a rolling day window (or nil for All Time) and computes full metrics
function WPMTracker:queryLifetimeWindow(days)
    local conn = self:openLifetimeDB()
    if not conn then
        return nil
    end

    local cutoff_day = nil
    if days and days > 0 then
        cutoff_day = os.date("%Y-%m-%d", os.time() - (days - 1) * 86400)
    end

    local book_meta = {}
    pcall(function()
        local b_stmt = conn:prepare("SELECT book_key, title, author, updated_at FROM books")
        while true do
            local row = b_stmt:step()
            if not row then break end
            book_meta[tostring(row[1])] = {
                title = tostring(row[2] or "Book"),
                author = tostring(row[3] or ""),
                updated_at = tostring(row[4] or ""),
            }
        end
        b_stmt:close()
    end)

    local total_words, total_seconds, total_pages = 0, 0, 0
    local all_wpms = {}
    local by_day = {}
    local by_slot = {
        morning   = { words = 0, seconds = 0, pages = 0, wpms = {} },
        afternoon = { words = 0, seconds = 0, pages = 0, wpms = {} },
        evening   = { words = 0, seconds = 0, pages = 0, wpms = {} },
        night     = { words = 0, seconds = 0, pages = 0, wpms = {} },
    }
    local by_book = {}

    pcall(function()
        local sql = cutoff_day
            and "SELECT book_key, words, seconds, wpm, day, slot, timestamp FROM page_logs WHERE day >= ? ORDER BY day ASC, timestamp ASC, seq ASC"
            or "SELECT book_key, words, seconds, wpm, day, slot, timestamp FROM page_logs ORDER BY day ASC, timestamp ASC, seq ASC"
        local stmt = conn:prepare(sql)
        if cutoff_day then
            stmt:reset():bind(cutoff_day)
        else
            stmt:reset()
        end

        while true do
            local row = stmt:step()
            if not row then break end
            local bkey = tostring(row[1])
            local w = tonumber(row[2]) or 0
            local sec = tonumber(row[3]) or 0
            local wpm = tonumber(row[4]) or 0
            local day = tostring(row[5] or "")
            local slot = tostring(row[6] or "afternoon")
            local ts = tostring(row[7] or day)

            if self:isEntryValid(w, sec, wpm) then
                total_words = total_words + w
                total_seconds = total_seconds + sec
                total_pages = total_pages + 1
                all_wpms[#all_wpms + 1] = wpm

                if day ~= "" then
                    local dg = by_day[day]
                    if not dg then
                        dg = { day = day, words = 0, seconds = 0, pages = 0 }
                        by_day[day] = dg
                    end
                    dg.words = dg.words + w
                    dg.seconds = dg.seconds + sec
                    dg.pages = dg.pages + 1
                end

                local sg = by_slot[slot]
                if sg then
                    sg.words = sg.words + w
                    sg.seconds = sg.seconds + sec
                    sg.pages = sg.pages + 1
                    sg.wpms[#sg.wpms + 1] = wpm
                end

                local bg = by_book[bkey]
                if not bg then
                    local meta = book_meta[bkey] or {}
                    local fallback_title = bkey:match("([^/]+)%.[^%.]+$") or "Book"
                    bg = {
                        book_key = bkey,
                        title = (meta.title and meta.title ~= "") and meta.title or fallback_title,
                        author = meta.author or "",
                        words = 0,
                        seconds = 0,
                        pages = 0,
                        last_ts = ts,
                    }
                    by_book[bkey] = bg
                end
                bg.words = bg.words + w
                bg.seconds = bg.seconds + sec
                bg.pages = bg.pages + 1
                if ts > bg.last_ts then
                    bg.last_ts = ts
                end
            end
        end
        stmt:close()
    end)

    pcall(function() conn:close() end)

    local wpm_agg = total_seconds > 0 and round((total_words / total_seconds) * 60) or 0
    local q25, med, q75 = quartilesOf(all_wpms)

    -- Daily chronological series + peak day + reading streak
    local daily_series = {}
    local day_set = {}
    for day, dg in pairs(by_day) do
        dg.wpm = dg.seconds > 0 and round((dg.words / dg.seconds) * 60) or 0
        daily_series[#daily_series + 1] = dg
        day_set[day] = true
    end
    table.sort(daily_series, function(a, b) return a.day < b.day end)

    local peak_day = nil
    for _i, dg in ipairs(daily_series) do
        if dg.pages >= 3 then
            if not peak_day or dg.wpm > peak_day.wpm then
                peak_day = dg
            end
        end
    end
    if not peak_day and #daily_series > 0 then
        for _i, dg in ipairs(daily_series) do
            if not peak_day or dg.wpm > peak_day.wpm then
                peak_day = dg
            end
        end
    end

    -- Calculate current & longest consecutive day streaks
    local now_t = os.time()
    local today_s = os.date("%Y-%m-%d", now_t)
    local yest_s = os.date("%Y-%m-%d", now_t - 86400)
    local current_streak = 0
    local probe_offset = day_set[today_s] and 0 or (day_set[yest_s] and 1 or nil)
    if probe_offset then
        while true do
            local check_d = os.date("%Y-%m-%d", now_t - (probe_offset + current_streak) * 86400)
            if day_set[check_d] then
                current_streak = current_streak + 1
            else
                break
            end
        end
    end

    local longest_streak = current_streak
    if #daily_series > 0 then
        local run = 1
        for i = 2, #daily_series do
            local y1, m1, d1 = daily_series[i - 1].day:match("^(%d+)%-(%d+)%-(%d+)$")
            local y2, m2, d2 = daily_series[i].day:match("^(%d+)%-(%d+)%-(%d+)$")
            if y1 and y2 then
                local t1 = os.time{ year = tonumber(y1), month = tonumber(m1), day = tonumber(d1), hour = 12 }
                local t2 = os.time{ year = tonumber(y2), month = tonumber(m2), day = tonumber(d2), hour = 12 }
                if round((t2 - t1) / 86400) == 1 then
                    run = run + 1
                    if run > longest_streak then longest_streak = run end
                else
                    run = 1
                end
            end
        end
    end

    -- Circadian summary for this window
    local circadian = {}
    local peak_circadian = nil
    local best_circ_wpm = 0
    for _i, slot in ipairs(CIRCADIAN_SLOTS) do
        local sg = by_slot[slot.id]
        local cq25, cmed, cq75 = quartilesOf(sg.wpms)
        local agg = sg.seconds > 0 and round((sg.words / sg.seconds) * 60) or 0
        local med_r = cmed and round(cmed) or agg
        circadian[slot.id] = {
            n = sg.pages,
            pages = sg.pages,
            words = sg.words,
            seconds = sg.seconds,
            wpm_agg = agg,
            wpm_med = med_r,
            wpm_spread = (cq25 and cq75) and round((cq75 - cq25) / 2) or 0,
        }
        if sg.pages > 0 and med_r > best_circ_wpm then
            best_circ_wpm = med_r
            peak_circadian = { id = slot.id, label = slot.label, short = slot.short, wpm = med_r, n = sg.pages }
        end
    end

    -- Books list for this window
    local books = {}
    local slowest_book_wpm, fastest_book_wpm = nil, nil
    for _k, bg in pairs(by_book) do
        bg.wpm_agg = bg.seconds > 0 and round((bg.words / bg.seconds) * 60) or 0
        books[#books + 1] = bg
        if not slowest_book_wpm or bg.wpm_agg < slowest_book_wpm then slowest_book_wpm = bg.wpm_agg end
        if not fastest_book_wpm or bg.wpm_agg > fastest_book_wpm then fastest_book_wpm = bg.wpm_agg end
    end
    table.sort(books, function(a, b) return a.last_ts > b.last_ts end)

    return {
        kinds = self:splitByKind(books),
        cutoff_day = cutoff_day,
        books_count = #books,
        total_words = total_words,
        total_seconds = total_seconds,
        total_pages = total_pages,
        active_days = #daily_series,
        wpm_agg = wpm_agg,
        wpm_med = med and round(med) or nil,
        wpm_spread = (q25 and q75) and round((q75 - q25) / 2) or 0,
        daily_series = daily_series,
        peak_day = peak_day,
        current_streak = current_streak,
        longest_streak = longest_streak,
        circadian = circadian,
        peak_circadian = peak_circadian,
        books = books,
        slowest_book_wpm = slowest_book_wpm,
        fastest_book_wpm = fastest_book_wpm,
    }
end

-- Fiction and non-fiction apart. Shelfmark's plugin saves which is which, by file.
-- Without it there is nothing to split, and this returns nil.
function WPMTracker:splitByKind(books)
    local kinds = G_reader_settings:readSetting("shelfmark_kinds")
    if type(kinds) ~= "table" or next(kinds) == nil then return nil end
    local split = {
        fiction    = { words = 0, seconds = 0, books = 0 },
        nonfiction = { words = 0, seconds = 0, books = 0 },
        unsorted   = 0,
    }
    for _i, bk in ipairs(books) do
        local kind = kinds[bk.book_key]
        if kind == "fiction" or kind == "nonfiction" then
            local g = split[kind]
            g.words = g.words + bk.words
            g.seconds = g.seconds + bk.seconds
            g.books = g.books + 1
        else
            split.unsorted = split.unsorted + 1
        end
    end
    for _i, g in ipairs({ split.fiction, split.nonfiction }) do
        -- A few pages say little about a whole kind of book. Shelfmark waits for ten minutes too.
        if g.seconds >= 600 then g.wpm_agg = round((g.words / g.seconds) * 60) end
    end
    return split
end

function WPMTracker:getLifetimeStats(force_refresh)
    if self._lifetime_cache and not force_refresh then
        return self._lifetime_cache
    end
    local conn = self:openLifetimeDB()
    if not conn then
        return nil
    end

    local result = {
        books_count = 0,
        total_words = 0,
        total_seconds = 0,
        total_pages = 0,
        lifetime_wpm = 0,
        circadian = {},
    }

    pcall(function()
        local counted = string.format("words > 0 AND seconds BETWEEN %d AND %d AND wpm BETWEEN %d AND %d",
            math.max(1, self.min_page_seconds), self.max_page_seconds, self.min_wpm, self.max_wpm)
        local b_cnt, t_words, t_secs, t_pages = conn:rowexec([[
            SELECT
                COUNT(DISTINCT book_key),
                COALESCE(SUM(words), 0),
                COALESCE(SUM(seconds), 0),
                COUNT(*)
            FROM page_logs
            WHERE ]] .. counted)
        result.books_count = tonumber(b_cnt) or 0
        result.total_words = tonumber(t_words) or 0
        result.total_seconds = tonumber(t_secs) or 0
        result.total_pages = tonumber(t_pages) or 0
        if result.total_seconds > 0 then
            result.lifetime_wpm = round((result.total_words / result.total_seconds) * 60)
        end

        local c_stmt = conn:prepare([[
            SELECT slot, COALESCE(SUM(words), 0), COALESCE(SUM(seconds), 0), COUNT(*)
            FROM page_logs
            WHERE ]] .. counted .. " GROUP BY slot")
        while true do
            local row = c_stmt:step()
            if not row then break end
            local slot_id = tostring(row[1])
            local w = tonumber(row[2]) or 0
            local sec = tonumber(row[3]) or 0
            local pgs = tonumber(row[4]) or 0
            result.circadian[slot_id] = {
                words = w,
                seconds = sec,
                pages = pgs,
                wpm_agg = sec > 0 and round((w / sec) * 60) or 0,
            }
        end
        c_stmt:close()
    end)

    pcall(function() conn:close() end)
    self._lifetime_cache = result
    return result
end

-- Shelfmark reads these settings too, so automatic cutoffs are saved in them as well.
function WPMTracker:applyCutoffs(min_sec, max_sec, min_wpm, max_wpm)
    min_sec = math.max(0, math.floor(min_sec))
    max_sec = math.max(min_sec + 1, math.floor(max_sec))
    min_wpm = math.max(0, math.floor(min_wpm))
    max_wpm = math.max(min_wpm + 10, math.floor(max_wpm))
    if min_sec == self.min_page_seconds and max_sec == self.max_page_seconds
            and min_wpm == self.min_wpm and max_wpm == self.max_wpm then
        return false
    end

    self.min_page_seconds = min_sec
    self.max_page_seconds = max_sec
    self.min_wpm = min_wpm
    self.max_wpm = max_wpm

    G_reader_settings:saveSetting("wpmtracker_min_page_seconds", min_sec)
    G_reader_settings:saveSetting("wpmtracker_max_page_seconds", max_sec)
    G_reader_settings:saveSetting("wpmtracker_min_wpm", min_wpm)
    G_reader_settings:saveSetting("wpmtracker_max_wpm", max_wpm)
    self:invalidateStatsCache()
    self._lifetime_cache = nil
    return true
end

function WPMTracker:setCutoffs(min_sec, max_sec, min_wpm, max_wpm)
    self:applyCutoffs(min_sec, max_sec, min_wpm, max_wpm)
    if self.stats then
        self:syncLifetimeLedger()
    else
        self:updateAutoCutoffs()
    end
    self:updateFooter()
end

function WPMTracker:hasAutoCutoffs()
    return G_reader_settings:isTrue("wpmtracker_auto_cutoffs")
end

-- Turning it off brings back the cutoffs chosen by hand.
function WPMTracker:setAutoCutoffs(on)
    if on then
        G_reader_settings:saveSetting("wpmtracker_manual_cutoffs", {
            max_s = self.max_page_seconds, min_wpm = self.min_wpm, max_wpm = self.max_wpm,
        })
    end
    G_reader_settings:saveSetting("wpmtracker_auto_cutoffs", on)
    local manual = not on and G_reader_settings:readSetting("wpmtracker_manual_cutoffs") or {}
    self:setCutoffs(self.min_page_seconds, manual.max_s or self.max_page_seconds,
        manual.min_wpm or self.min_wpm, manual.max_wpm or self.max_wpm)
end

-- Works from every page, also those outside the current cutoffs, or each update
-- would cut a little more. Accidental flips are the exception: they aren't reading.
function WPMTracker:updateAutoCutoffs()
    if not self:hasAutoCutoffs() then return end
    local conn = self:openLifetimeDB()
    if not conn then return end
    local speeds, times = {}, {}
    pcall(function()
        local stmt = conn:prepare(string.format([[
            SELECT wpm, seconds FROM page_logs WHERE words > 0 AND seconds >= %d
            ORDER BY timestamp DESC, seq DESC LIMIT %d]],
            math.max(1, self.min_page_seconds), AUTO_LATEST_PAGES))
        while true do
            local row = stmt:step()
            if not row then break end
            speeds[#speeds + 1] = tonumber(row[1])
            times[#times + 1] = tonumber(row[2])
        end
        stmt:close()
    end)
    pcall(function() conn:close() end)
    self.auto_pages = #speeds
    if #speeds < AUTO_MIN_PAGES then return end

    local s25, _smed, s75 = quartilesOf(speeds)
    local t25, _tmed, t75 = quartilesOf(times)
    local reach_s, reach_t = 1.5 * (s75 - s25), 1.5 * (t75 - t25)
    -- To the next 5, so they don't shift a little with every page. When speeds vary a
    -- lot the low one can reach zero, and then nothing would be too slow.
    self:applyCutoffs(self.min_page_seconds,
        math.ceil((t75 + reach_t) / 5) * 5,
        math.max(DEFAULT_MIN_WPM, math.floor((s25 - reach_s) / 5) * 5),
        math.ceil((s75 + reach_s) / 5) * 5)
end

-- Why a page doesn't count: "skimmed" or "distracted". nil when it does.
function WPMTracker:whyExcluded(words, seconds, wpm)
    if not words or words <= 0 or not seconds or not wpm
            or seconds < self.min_page_seconds or wpm > self.max_wpm then
        return "skimmed"
    end
    if seconds > self.max_page_seconds or wpm < self.min_wpm then
        return "distracted"
    end
end

function WPMTracker:isEntryValid(words, seconds, wpm)
    return self:whyExcluded(words, seconds, wpm) == nil
end

-- Every page of this book as it was read, with why it doesn't count, if it doesn't.
function WPMTracker:getAllPages()
    local pages, skimmed, distracted = {}, 0, 0
    for _i, entry in ipairs(self.stats and self.stats.page_history or {}) do
        if entry.words and entry.words > 0 and entry.seconds and entry.seconds > 0 then
            local wpm = entry.wpm
            if not wpm or wpm <= 0 then
                wpm = round((entry.words / entry.seconds) * 60)
            end
            local why = self:whyExcluded(entry.words, entry.seconds, wpm)
            if why == "skimmed" then skimmed = skimmed + 1 end
            if why == "distracted" then distracted = distracted + 1 end
            pages[#pages + 1] = {
                page = entry.page,
                chapter = entry.chapter or T("Main Text"),
                words = entry.words,
                seconds = entry.seconds,
                wpm = wpm,
                timestamp = entry.timestamp,
                a = entry.a,
                b = entry.b,
                excluded = why,
            }
        end
    end
    return pages, skimmed, distracted
end

function WPMTracker:getFilteredStats()
    if self._filtered_cache then
        return self._filtered_cache
    end
    local filtered = {
        total_words = 0,
        total_seconds = 0,
        pages_logged = 0,
        chapters = {},
        page_history = {},
    }
    if not self.stats or not self.stats.page_history then
        return filtered
    end

    for _i, entry in ipairs(self.stats.page_history) do
        local wpm = entry.wpm
        if (not wpm or wpm <= 0) and entry.seconds and entry.seconds > 0 then
            wpm = round((entry.words / entry.seconds) * 60)
        end
        if self:isEntryValid(entry.words, entry.seconds, wpm) then
            local chap = entry.chapter or T("Main Text")
            filtered.total_words = filtered.total_words + entry.words
            filtered.total_seconds = filtered.total_seconds + entry.seconds
            filtered.pages_logged = filtered.pages_logged + 1

            if not filtered.chapters[chap] then
                filtered.chapters[chap] = { words = 0, seconds = 0, pages = 0 }
            end
            local c_stat = filtered.chapters[chap]
            c_stat.words = c_stat.words + entry.words
            c_stat.seconds = c_stat.seconds + entry.seconds
            c_stat.pages = c_stat.pages + 1

            table.insert(filtered.page_history, {
                page = entry.page,
                chapter = chap,
                words = entry.words,
                seconds = entry.seconds,
                wpm = wpm,
                timestamp = entry.timestamp,
                a = entry.a,
                b = entry.b,
            })
        end
    end

    self._filtered_cache = filtered
    return filtered
end

function WPMTracker:invalidateStatsCache()
    self._filtered_cache = nil
    self._metrics = nil
end

function WPMTracker:getMetrics()
    if not self._metrics then
        local s = self:getFilteredStats()
        self._metrics = computeMetrics(s.page_history, os.date("%Y-%m-%d"))
    end
    return self._metrics
end

function WPMTracker:getPageCountSafe()
    if self.ui and self.ui.document and self.ui.document.getPageCount then
        local ok, n = pcall(function()
            return self.ui.document:getPageCount()
        end)
        if ok and type(n) == "number" and n > 0 then
            return n
        end
    end
    return nil
end

function WPMTracker:getPageSpan(pageno)
    local total = self:getPageCountSafe()
    if not total or not pageno then
        return nil, nil
    end
    return (pageno - 1) / total, pageno / total
end

function WPMTracker:binOverlap(first, last)
    local marked = 0
    for i = first, last do
        if self.bins[i] then
            marked = marked + 1
        end
    end
    return marked / (last - first + 1)
end

function WPMTracker:markBins(first, last)
    for i = first, last do
        self.bins[i] = true
    end
    self.bins_dirty = true
end

function WPMTracker:loadReadMap()
    self.bins = {}
    self.bins_dirty = false
    local map = self.stats and self.stats.readmap
    if type(map) == "string" and #map == BIN_COUNT then
        for i = 1, BIN_COUNT do
            if map:byte(i) == 49 then
                self.bins[i] = true
            end
        end
    elseif self.stats and self.stats.page_history and #self.stats.page_history > 0 then
        local total = self:getPageCountSafe()
        for _i, e in ipairs(self.stats.page_history) do
            local a, b = e.a, e.b
            if not a and total and e.page then
                a, b = (e.page - 1) / total, e.page / total
            end
            local first, last = binRange(a, b)
            if first and self:isEntryValid(e.words, e.seconds, e.wpm) then
                for i = first, last do
                    self.bins[i] = true
                end
            end
        end
        self.bins_dirty = true
    end
end

function WPMTracker:serializeReadMap()
    local chars = {}
    for i = 1, BIN_COUNT do
        chars[i] = self.bins[i] and "1" or "0"
    end
    return table.concat(chars)
end

function WPMTracker:rememberPending(page, seconds)
    if self.pending[page] == nil then
        self.pending_count = (self.pending_count or 0) + 1
        if self.pending_count > MAX_PENDING then
            self.pending = {}
            self.flips = {}
            self.pending_count = 1
        end
    end
    self.pending[page] = seconds
end

-- Circadian-weighted time remaining estimator
function WPMTracker:getTimeLeft(m)
    local wpm, wpp = m.book.wpm_agg, m.book.wpp_avg
    if not wpm or wpm <= 0 or not wpp then
        return {}
    end

    local effective_wpm = wpm
    local used_circadian_short = nil
    local cur_slot_id = getCurrentCircadianSlot()
    local cur_slot_meta = CIRCADIAN_BY_ID[cur_slot_id]

    local book_cg = m.circadian and m.circadian[cur_slot_id]
    if book_cg and (book_cg.n or 0) >= 5 and (book_cg.wpm_agg or 0) > 0 then
        effective_wpm = book_cg.wpm_agg
        used_circadian_short = cur_slot_meta and cur_slot_meta.short or nil
    else
        local lt = self:getLifetimeStats()
        local lt_cg = lt and lt.circadian and lt.circadian[cur_slot_id]
        if lt_cg and (lt_cg.pages or 0) >= 15 and (lt_cg.wpm_agg or 0) > 0 and (lt.lifetime_wpm or 0) > 0 then
            local ratio = lt_cg.wpm_agg / lt.lifetime_wpm
            effective_wpm = math.max(self.min_wpm, round(wpm * ratio))
            used_circadian_short = cur_slot_meta and cur_slot_meta.short or nil
        end
    end

    local pageno = self.current_page
    local chap_pages, book_pages
    if pageno and self.ui and self.ui.toc and self.ui.toc.getChapterPagesLeft then
        local ok, n = pcall(function()
            return self.ui.toc:getChapterPagesLeft(pageno)
        end)
        if ok and type(n) == "number" then
            chap_pages = math.max(0, n)
        end
    end
    local total = self:getPageCountSafe()
    if pageno and total then
        book_pages = math.max(0, total - pageno)
    end
    local function secs(pages)
        return pages and (pages * wpp / effective_wpm * 60) or nil
    end
    return {
        chap = secs(chap_pages),
        book = secs(book_pages),
        circadian_slot = used_circadian_short,
        effective_wpm = effective_wpm,
    }
end

function WPMTracker:getActiveItems()
    if self.footer_mode == "hidden" then
        return nil
    end
    if self.footer_mode == "custom" then
        return self.custom_items
    end
    local set = {}
    for _i, id in ipairs(PRESETS[self.footer_mode] or PRESETS.book_and_wpp) do
        set[id] = true
    end
    return set
end

function WPMTracker:isItemActive(id)
    local set = self:getActiveItems()
    return set ~= nil and set[id] == true
end

function WPMTracker:saveCustomItems()
    local list = {}
    for _i, def in ipairs(METRICS) do
        if self.custom_items[def.id] then
            list[#list + 1] = def.id
        end
    end
    G_reader_settings:saveSetting("wpmtracker_custom_items", list)
end

function WPMTracker:toggleItem(id)
    if self.footer_mode ~= "custom" then
        local current = self:getActiveItems() or {}
        self.custom_items = {}
        for k, v in pairs(current) do
            self.custom_items[k] = v
        end
        self.footer_mode = "custom"
        G_reader_settings:saveSetting("wpmtracker_footer_mode", "custom")
    end
    if self.custom_items[id] then
        self.custom_items[id] = nil
    else
        self.custom_items[id] = true
    end
    self:saveCustomItems()
    self:registerFooter()
    self:updateFooter()
end

function WPMTracker:setFooterMode(mode)
    if mode == "custom" and next(self.custom_items) == nil then
        for _i, id in ipairs(PRESETS.book_and_wpp) do
            self.custom_items[id] = true
        end
        self:saveCustomItems()
    end
    self.footer_mode = mode
    G_reader_settings:saveSetting("wpmtracker_footer_mode", mode)
    if mode == "hidden" then
        self:unregisterFooter()
    else
        self:registerFooter()
    end
    self:updateFooter()
end

function WPMTracker:onCycleWPMFooter()
    local idx = 0
    for i, mode in ipairs(MODE_ORDER) do
        if mode == self.footer_mode then
            idx = i
        end
    end
    local nxt
    for step = 1, #MODE_ORDER do
        local cand = MODE_ORDER[(idx + step - 1) % #MODE_ORDER + 1]
        if cand ~= "custom" or next(self.custom_items) ~= nil then
            nxt = cand
            break
        end
    end
    self:setFooterMode(nxt or "book_and_wpp")
    toast(T("WPM status bar: ") .. MODE_NAMES[self.footer_mode])
    return true
end

function WPMTracker:getFooterText()
    if self.footer_mode == "hidden" or not self.stats then
        return nil
    end
    local active = self:getActiveItems()
    if not active or next(active) == nil then
        return nil
    end

    local s = self:getFilteredStats()
    if (s.pages_logged == 0 or s.total_seconds == 0)
        and not (active.wpm_last and self:getLastPage()) then
        return string.format("-- wpm · %dw", self.current_words or 0)
    end

    local m = self:getMetrics()
    local cur, lastc = pickChapters(m, self.current_chapter)
    local times
    local style = LABELS[self.style] and self.style or "minimal"
    local ctx = {
        m = m, cur = cur, lastc = lastc, plugin = self,
        lab = LABELS[style], full = (style == "full"),
        times = function()
            if not times then
                times = self:getTimeLeft(m)
            end
            return times
        end,
    }

    local segs = {}
    for _i, def in ipairs(METRICS) do
        if active[def.id] then
            local ok, text = pcall(def.fn, ctx)
            if ok and text then
                local dup = false
                if style ~= "full" then
                    for _j, sg in ipairs(segs) do
                        if sg.text == text then
                            dup = true
                        end
                    end
                end
                if not dup then
                    segs[#segs + 1] = { text = text, unit = def.unit }
                end
            end
        end
    end
    if #segs == 0 then
        return "-- wpm"
    end

    local last_of = {}
    for i, sg in ipairs(segs) do
        if sg.unit then
            last_of[sg.unit] = i
        end
    end
    local parts = {}
    for i, sg in ipairs(segs) do
        local t = sg.text
        if sg.unit and last_of[sg.unit] == i then
            t = t .. " " .. sg.unit
        end
        parts[#parts + 1] = t
    end
    return table.concat(parts, STYLE_SEPARATOR[style] or " · ")
end

function WPMTracker:setStyle(style)
    if not LABELS[style] then
        return
    end
    self.style = style
    G_reader_settings:saveSetting("wpmtracker_style", style)
    self:updateFooter()
end

function WPMTracker:buildStatusBarMenu()
    local items = {}
    local style_items = {}
    for _i, st in ipairs(STYLE_ORDER) do
        style_items[#style_items + 1] = {
            text = STYLE_NAMES[st],
            keep_menu_open = true,
            radio = true,
            checked_func = function()
                return self.style == st
            end,
            callback = function(touchmenu_instance)
                self:setStyle(st)
                if touchmenu_instance then
                    touchmenu_instance:updateItems()
                end
            end,
        }
    end
    items[#items + 1] = {
        text = T("Label style"),
        keep_menu_open = true,
        separator = true,
        sub_item_table = style_items,
    }
    local radio_modes = { "book_and_wpp", "page_and_book", "chapter_and_book", "circadian", "detailed", "pace", "custom", "hidden" }
    for _i, mode in ipairs(radio_modes) do
        items[#items + 1] = {
            text = MODE_NAMES[mode],
            keep_menu_open = true,
            radio = true,
            checked_func = function()
                return self.footer_mode == mode
            end,
            callback = function(touchmenu_instance)
                self:setFooterMode(mode)
                if touchmenu_instance then
                    touchmenu_instance:updateItems()
                end
            end,
        }
    end
    items[#items].separator = true

    for _i, grp in ipairs(GROUPS) do
        local sub = {}
        for _j, def in ipairs(METRICS) do
            if def.group == grp.id then
                sub[#sub + 1] = {
                    text = def.title,
                    keep_menu_open = true,
                    checked_func = function()
                        return self:isItemActive(def.id)
                    end,
                    callback = function(touchmenu_instance)
                        self:toggleItem(def.id)
                        if touchmenu_instance then
                            touchmenu_instance:updateItems()
                        end
                    end,
                }
            end
        end
        items[#items + 1] = {
            text = grp.title,
            keep_menu_open = true,
            sub_item_table = sub,
        }
    end
    items[#items].separator = true

    items[#items + 1] = {
        text = T("Toast after each counted page (last page + book WPM)"),
        keep_menu_open = true,
        checked_func = function()
            return self.toast_enabled
        end,
        callback = function()
            self.toast_enabled = not self.toast_enabled
            G_reader_settings:saveSetting("wpmtracker_toast", self.toast_enabled)
        end,
    }
    return items
end

function WPMTracker:registerDispatcherActions()
    Dispatcher:registerAction("wpmtracker_show_summary", {
        category = "none",
        event = "ShowWPMSummary",
        title = T("WPM Tracker: Circadian & Chapters Breakdown"),
        reader = true,
    })
    Dispatcher:registerAction("wpmtracker_cycle_footer", {
        category = "none",
        event = "CycleWPMFooter",
        title = T("WPM Tracker: Cycle status bar display"),
        reader = true,
    })
    Dispatcher:registerAction("wpmtracker_show_graph", {
        category = "none",
        event = "ShowWPMGraph",
        title = T("WPM Tracker: Show Reading Analytics"),
        reader = true,
    })
    Dispatcher:registerAction("wpmtracker_show_lifetime", {
        category = "none",
        event = "ShowWPMLifetime",
        title = T("WPM Tracker: Cross-Book Lifetime Ledger"),
        general = true,
    })
end

-- ---------------------------------------------------------------------
-- API for other plugins (Reading insights, Reading Group Sync)
-- ---------------------------------------------------------------------
local SHARE_RECENT_PAGES = 24
local STRETCH_PAGES = 10

-- Labels that leave only the value, for "title: value" lists
local VALUE_LABELS = setmetatable({
    chleft = "%s", bookleft = "%s",
    pace_up = "+%d%%", pace_down = "-%d%%",
    lt_up = "+%d%%", lt_down = "-%d%%",
    read = "%d",
}, { __index = function() return "" end })

function WPMTracker:hasBookStats()
    return self.stats ~= nil and self:getFilteredStats().pages_logged > 0
end

function WPMTracker:getBookWPM()
    if not self:hasBookStats() then return nil end
    return self:getMetrics().book.wpm_agg
end

-- Compact summary of this book for the reading group. nil when nothing is logged.
function WPMTracker:getShareStats()
    if not self:hasBookStats() then return nil end
    local s = self:getFilteredStats()
    local m = self:getMetrics()
    local hist = s.page_history

    -- Speed over each run of STRETCH_PAGES pages: the latest one and the best one
    local recent_wpm, best_wpm
    local words, seconds = 0, 0
    for i, e in ipairs(hist) do
        words, seconds = words + e.words, seconds + e.seconds
        local out = hist[i - STRETCH_PAGES]
        if out then
            words, seconds = words - out.words, seconds - out.seconds
        end
        if i >= math.min(STRETCH_PAGES, #hist) and seconds > 0 then
            recent_wpm = round(words / seconds * 60)
            best_wpm = math.max(best_wpm or 0, recent_wpm)
        end
    end

    local recent = {}
    for i = math.max(1, #hist - SHARE_RECENT_PAGES + 1), #hist do
        recent[#recent + 1] = round(hist[i].wpm)
    end

    local left = self:getTimeLeft(m).book
    return {
        wpm = m.book.wpm_agg,
        recentWpm = recent_wpm,
        bestWpm = best_wpm,
        todayWpm = m.today.wpm_agg,
        todaySeconds = m.today.seconds,
        day = os.date("%Y-%m-%d"),
        words = s.total_words,
        seconds = s.total_seconds,
        pages = s.pages_logged,
        secondsLeft = left and round(left) or nil,
        recent = recent,
    }
end

-- Every statistic for the open book as { title, value, separator } rows.
function WPMTracker:getStatRows()
    if not self:hasBookStats() then return {} end
    local s = self:getFilteredStats()
    local m = self:getMetrics()
    local cur, lastc = pickChapters(m, self.current_chapter)
    local times
    local ctx = {
        m = m, cur = cur, lastc = lastc, plugin = self,
        lab = VALUE_LABELS, full = false,
        times = function()
            times = times or self:getTimeLeft(m)
            return times
        end,
    }
    local suffix = { wpm = " " .. T("WPM"), wpp = " " .. T("words") }
    local rows = {}
    local function add(title, value)
        rows[#rows + 1] = { title = title, value = value }
    end
    for _i, grp in ipairs(GROUPS) do
        for _j, def in ipairs(METRICS) do
            if def.group == grp.id then
                local ok, text = pcall(def.fn, ctx)
                if ok and text then
                    text = text:gsub("^%s+", "")
                    add(def.title, text .. (suffix[grp.id] or ""))
                end
            end
        end
        if #rows > 0 then rows[#rows].separator = true end
    end
    if m.fastest then
        add(T("Fastest page"), string.format("%d %s (p. %d)", m.fastest.wpm, T("WPM"), m.fastest.page))
    end
    if m.slowest then
        add(T("Slowest page"), string.format("%d %s (p. %d)", m.slowest.wpm, T("WPM"), m.slowest.page))
    end
    if m.peak_circadian then
        add(T("Best time of day"), string.format("%s, %d %s", m.peak_circadian.label, m.peak_circadian.wpm, T("WPM")))
    end
    add(T("Words read in this book"), formatCommaInt(s.total_words))
    add(T("Time measured in this book"), fmtDuration(s.total_seconds))
    add(T("Pages measured in this book"), formatCommaInt(s.pages_logged))
    local rr = self.stats.reread
    if rr and rr.pages > 0 then
        add(T("Re-read pages (not counted)"), string.format("%d, %s", rr.pages, fmtDuration(rr.seconds)))
    end
    local _pages, skimmed, distracted = self:getAllPages()
    if skimmed > 0 then add(T("Skimmed pages (not counted)"), formatCommaInt(skimmed)) end
    if distracted > 0 then add(T("Distracted pages (not counted)"), formatCommaInt(distracted)) end
    return rows
end

function WPMTracker:onShowWPMSummary()
    self:showDashboard(2)
    return true
end

function WPMTracker:onShowWPMGraph()
    self:showDashboard(1)
    return true
end

function WPMTracker:onShowWPMLifetime()
    self:showLifetimeLedger("all")
    return true
end

function WPMTracker:onShowWPMPageLog()
    self:showPageLog()
    return true
end

function WPMTracker:onExportWPMCSV()
    self:exportCSV()
    return true
end

-- The statistics pages live in the Reading insights menu. They are only listed
-- here when that plugin is turned off, so they never become unreachable.
function WPMTracker:buildViewsMenu()
    if self.ui.readinginsights then return {} end
    local items = {}
    if self.ui.document then
        items = {
            {
                text = T("Reading speed graph"),
                callback = function() self:showDashboard(1) end,
            },
            {
                text = T("Circadian & chapters breakdown"),
                callback = function() self:showDashboard(2) end,
            },
            {
                text = T("Page-by-page log"),
                callback = function() self:showPageLog() end,
            },
            {
                text = T("Export CSV"),
                callback = function() self:exportCSV() end,
            },
        }
    end
    items[#items + 1] = {
        text = T("Cross-book lifetime ledger"),
        separator = true,
        callback = function() self:showLifetimeLedger("all") end,
    }
    return items
end

function WPMTracker:addToMainMenu(menu_items)
    local items = self:buildViewsMenu()
    for _i, item in ipairs(self:buildSettingsMenu()) do
        items[#items + 1] = item
    end
    menu_items.wpm_tracker = {
        text = T("WPM Tracker settings"),
        sorting_hint = "tools",
        sub_item_table = items,
    }
end

function WPMTracker:buildSettingsMenu()
    return {
            {
                text = T("Status bar display"),
                keep_menu_open = true,
                sub_item_table = self:buildStatusBarMenu(),
            },
            {
                text = T("Speed & time cutoffs"),
                keep_menu_open = true,
                separator = true,
                sub_item_table = {
                    {
                        text_func = function()
                            if self:hasAutoCutoffs() and (self.auto_pages or AUTO_MIN_PAGES) < AUTO_MIN_PAGES then
                                return string.format(T("Set automatically (after %d more pages)"), AUTO_MIN_PAGES - self.auto_pages)
                            end
                            return T("Set automatically")
                        end,
                        help_text = T("Leaves out statistical outliers: pages more than 1.5 times the interquartile range beyond the usual speeds and times of your latest 1000 pages, in any book. Pages under 50 WPM never count. Updates as you read. The minimum page time stays as you set it."),
                        checked_func = function() return self:hasAutoCutoffs() end,
                        keep_menu_open = true,
                        separator = true,
                        callback = function(touchmenu_instance)
                            self:setAutoCutoffs(not self:hasAutoCutoffs())
                            if touchmenu_instance then
                                touchmenu_instance:updateItems()
                            end
                        end,
                    },
                    {
                        text_func = function()
                            return string.format(T("Min page time: %ds"), self.min_page_seconds)
                        end,
                        keep_menu_open = true,
                        callback = function(touchmenu_instance)
                            UIManager:show(SpinWidget:new{
                                title_text = T("Minimum page time"),
                                info_text = T("Pages turned faster than this are marked as skimmed and left out of averages."),
                                value = self.min_page_seconds,
                                value_min = 0,
                                value_max = 60,
                                value_step = 1,
                                value_hold_step = 5,
                                unit = T("s"),
                                callback = function(spin)
                                    self:setCutoffs(spin.value, self.max_page_seconds, self.min_wpm, self.max_wpm)
                                    if touchmenu_instance then
                                        touchmenu_instance:updateItems()
                                    end
                                end,
                            })
                        end,
                    },
                    {
                        text_func = function()
                            return string.format(T("Max page time: %ds"), self.max_page_seconds)
                        end,
                        enabled_func = function() return not self:hasAutoCutoffs() end,
                        keep_menu_open = true,
                        callback = function(touchmenu_instance)
                            UIManager:show(SpinWidget:new{
                                title_text = T("Maximum page time"),
                                info_text = T("Pages left open longer than this are marked as distracted and left out of averages."),
                                value = self.max_page_seconds,
                                value_min = 30,
                                value_max = 900,
                                value_step = 10,
                                value_hold_step = 30,
                                unit = T("s"),
                                callback = function(spin)
                                    self:setCutoffs(self.min_page_seconds, spin.value, self.min_wpm, self.max_wpm)
                                    if touchmenu_instance then
                                        touchmenu_instance:updateItems()
                                    end
                                end,
                            })
                        end,
                    },
                    {
                        text_func = function()
                            return string.format(T("Min speed cutoff: %d WPM"), self.min_wpm)
                        end,
                        enabled_func = function() return not self:hasAutoCutoffs() end,
                        keep_menu_open = true,
                        callback = function(touchmenu_instance)
                            UIManager:show(SpinWidget:new{
                                title_text = T("Minimum speed cutoff"),
                                info_text = T("Pages slower than this are marked as distracted and left out of averages."),
                                value = self.min_wpm,
                                value_min = 0,
                                value_max = 300,
                                value_step = 10,
                                value_hold_step = 25,
                                unit = T("WPM"),
                                callback = function(spin)
                                    self:setCutoffs(self.min_page_seconds, self.max_page_seconds, spin.value, self.max_wpm)
                                    if touchmenu_instance then
                                        touchmenu_instance:updateItems()
                                    end
                                end,
                            })
                        end,
                    },
                    {
                        text_func = function()
                            return string.format(T("Max speed cutoff: %d WPM"), self.max_wpm)
                        end,
                        enabled_func = function() return not self:hasAutoCutoffs() end,
                        keep_menu_open = true,
                        separator = true,
                        callback = function(touchmenu_instance)
                            UIManager:show(SpinWidget:new{
                                title_text = T("Maximum speed cutoff"),
                                info_text = T("Pages faster than this are marked as skimmed and left out of averages."),
                                value = self.max_wpm,
                                value_min = 200,
                                value_max = 2000,
                                value_step = 25,
                                value_hold_step = 100,
                                unit = T("WPM"),
                                callback = function(spin)
                                    self:setCutoffs(self.min_page_seconds, self.max_page_seconds, self.min_wpm, spin.value)
                                    if touchmenu_instance then
                                        touchmenu_instance:updateItems()
                                    end
                                end,
                            })
                        end,
                    },
                    {
                        text = T("Reset cutoffs to defaults"),
                        keep_menu_open = true,
                        callback = function(touchmenu_instance)
                            G_reader_settings:saveSetting("wpmtracker_auto_cutoffs", false)
                            self:setCutoffs(
                                DEFAULT_MIN_PAGE_SECONDS,
                                DEFAULT_MAX_PAGE_SECONDS,
                                DEFAULT_MIN_WPM,
                                DEFAULT_MAX_WPM
                            )
                            if touchmenu_instance then
                                touchmenu_instance:updateItems()
                            end
                            UIManager:show(InfoMessage:new{
                                text = T("Cutoffs reset to 3s–180s and 50–800 WPM."),
                                timeout = 2,
                            })
                        end,
                    },
                },
            },
            {
                text = T("Reset WPM data for this book"),
                enabled_func = function() return self.stats ~= nil end,
                callback = function()
                    self:resetBookStats()
                end,
            },
    }
end

function WPMTracker:registerFooter()
    if self.footer_mode == "hidden" or self.footer_registered then
        return
    end
    if self.ui and self.ui.view and self.ui.view.footer then
        self.ui.view.footer:addAdditionalFooterContent(self.additional_footer_content_func)
        self.footer_registered = true
    end
end

function WPMTracker:unregisterFooter()
    if not self.footer_registered then
        return
    end
    if self.ui and self.ui.view and self.ui.view.footer then
        self.ui.view.footer:removeAdditionalFooterContent(self.additional_footer_content_func)
    end
    self.footer_registered = false
end

function WPMTracker:updateFooter()
    if self.ui then
        self.ui:handleEvent(Event:new("UpdateFooter", true))
    end
end

function WPMTracker:onReaderReady()
    self:loadStats()
    self:syncLifetimeLedger()
    local pageno = self.ui:getCurrentPage()
    self:startTrackingPage(pageno)
    self:registerFooter()
    self:updateFooter()
end

function WPMTracker:getStatsFilePath()
    if self.ui and self.ui.document and self.ui.document.file then
        local sidecar_dir = DocSettings:getSidecarDir(self.ui.document.file)
        return sidecar_dir .. "/wpm_stats.lua"
    end
    return DataStorage:getSettingsDir() .. "/wpm_stats_fallback.lua"
end

function WPMTracker:getBookTitle()
    if self.ui and self.ui.doc_props and self.ui.doc_props.title and self.ui.doc_props.title ~= "" then
        return self.ui.doc_props.title
    end
    if self.ui and self.ui.document and self.ui.document.file then
        return self.ui.document.file:match("([^/]+)%.[^%.]+$") or "Book"
    end
    return "Book"
end

function WPMTracker:getBookAuthor()
    if self.ui and self.ui.doc_props and self.ui.doc_props.authors and self.ui.doc_props.authors ~= "" then
        return self.ui.doc_props.authors:gsub("\n", ", ")
    end
    return ""
end

function WPMTracker:loadStats()
    self.unsaved_pages = 0
    self:invalidateStatsCache()
    self.settings = LuaSettings:open(self:getStatsFilePath())
    self.stats = self.settings:readSetting("stats") or {
        total_words = 0,
        total_seconds = 0,
        pages_logged = 0,
        chapters = {},
        page_history = {},
    }
    self.stats.reread = self.stats.reread or { pages = 0, seconds = 0 }
    self.pending = {}
    self.flips = {}
    self.pending_count = 0
    self.session = { words = 0, seconds = 0, pages = 0 }
    self:loadReadMap()
end

local SAVE_EVERY_N_PAGES = 10

function WPMTracker:saveStats(force)
    if not (self.settings and self.stats) then
        return
    end
    self.unsaved_pages = (self.unsaved_pages or 0) + 1
    if force or self.unsaved_pages >= SAVE_EVERY_N_PAGES then
        if self.bins and self.bins_dirty then
            self.stats.readmap = self:serializeReadMap()
            self.bins_dirty = false
        end
        self.settings:saveSetting("stats", self.stats)
        self.settings:flush()
        self.unsaved_pages = 0
        self:syncLifetimeLedger()
    end
end

function WPMTracker:flushStats()
    if (self.unsaved_pages or 0) > 0 then
        self:saveStats(true)
    else
        self:syncLifetimeLedger()
    end
end

function WPMTracker:countWordsOnCurrentScreen()
    if not self.ui or not self.ui.document then
        return 0
    end

    local text = ""
    local doc = self.ui.document

    if doc.getTextFromPositions then
        local w = Screen:getWidth()
        local h = Screen:getHeight()
        local ok, res = pcall(function()
            return doc:getTextFromPositions(
                { x = 0, y = 0 },
                { x = w, y = h },
                true
            )
        end)
        if ok and res then
            if type(res) == "table" and res.text then
                text = res.text
            elseif type(res) == "string" then
                text = res
            end
        end
    end

    if (not text or text == "") and doc.getPageText and self.current_page then
        local ok, page_text = pcall(function()
            return doc:getPageText(self.current_page)
        end)
        if ok and type(page_text) == "string" then
            text = page_text
        end
    end

    if not text or text == "" then
        return 0
    end

    local count = 0
    for word in string.gmatch(text, "%S+") do
        count = count + 1
    end
    return count
end

function WPMTracker:getChapterTitle(pageno)
    if self.ui and self.ui.toc and self.ui.toc.getTocTitleByPage then
        local title = self.ui.toc:getTocTitleByPage(pageno)
        if title and title ~= "" then
            return title
        end
    end
    return T("Main Text")
end

function WPMTracker:logPage(words, seconds, wpm, a, b)
    local entry = {
        page = self.current_page,
        chapter = self.current_chapter,
        words = words,
        seconds = seconds,
        wpm = wpm,
        timestamp = os.date("%Y-%m-%d %H:%M"),
        a = a and tonumber(string.format("%.5f", a)) or nil,
        b = b and tonumber(string.format("%.5f", b)) or nil,
    }
    table.insert(self.stats.page_history, entry)
    return entry
end

-- A page flipped past and then returned to becomes one page, with both times added up.
function WPMTracker:dropFlip(page)
    local flip = self.flips[page]
    self.flips[page] = nil
    if not flip then return end
    local history = self.stats.page_history
    for i = #history, 1, -1 do
        if history[i] == flip then
            table.remove(history, i)
            return
        end
    end
end

-- The page read just before this one. Slow and re-read pages are left out of
-- the averages, but they still count here; otherwise an older, faster page
-- would go on being shown as the last one.
function WPMTracker:noteLastPage(words, seconds)
    local wpm = round((words / seconds) * 60)
    if seconds < self.min_page_seconds or wpm > self.max_wpm then return end
    self.stats.last_page = { words = words, seconds = seconds, wpm = wpm }
end

function WPMTracker:getLastPage(metrics)
    return self.stats and self.stats.last_page or metrics and metrics.last
end

function WPMTracker:finalizePreviousPage()
    if not self.page_start_time or not self.current_page then
        return
    end
    if not self.stats or not self.bins then
        return
    end

    local elapsed = self.paused_elapsed
    if not self.is_suspended then
        elapsed = elapsed + (os.time() - self.page_start_time)
    end
    local page = self.current_page
    local words = self.current_words or 0

    if self.landing_skip then
        return
    end
    if elapsed <= 0 or words <= 0 then
        return
    end

    local a, b = self:getPageSpan(page)
    local first, last = binRange(a, b)

    if first and self:binOverlap(first, last) >= REREAD_OVERLAP then
        local rr = self.stats.reread
        rr.pages = rr.pages + 1
        rr.seconds = rr.seconds + math.min(elapsed, self.max_page_seconds)
        self.pending[page] = nil
        self:noteLastPage(words, elapsed)
        self:saveStats()
        return
    end

    local total = elapsed + (self.pending[page] or 0)
    if total < self.min_page_seconds then
        self:rememberPending(page, total)
        self:dropFlip(page)
        self.flips[page] = self:logPage(words, total, round((words / total) * 60), a, b)
        -- Saved with the rest, not right away: leafing through a book should stay quick.
        self.unsaved_pages = math.max(1, self.unsaved_pages or 0)
        return
    end
    self.pending[page] = nil
    self:dropFlip(page)
    self:noteLastPage(words, total)

    local wpm = round((words / total) * 60)
    if not self:isEntryValid(words, total, wpm) then
        self:logPage(words, total, wpm, a, b)
        self:saveStats()
        return
    end

    local chap = self.current_chapter
    self.stats.total_words = self.stats.total_words + words
    self.stats.total_seconds = self.stats.total_seconds + total
    self.stats.pages_logged = self.stats.pages_logged + 1

    if not self.stats.chapters[chap] then
        self.stats.chapters[chap] = { words = 0, seconds = 0, pages = 0 }
    end
    local c_stat = self.stats.chapters[chap]
    c_stat.words = c_stat.words + words
    c_stat.seconds = c_stat.seconds + total
    c_stat.pages = c_stat.pages + 1

    self:logPage(words, total, wpm, a, b)
    if first then
        self:markBins(first, last)
    end

    if self.session then
        self.session.words = self.session.words + words
        self.session.seconds = self.session.seconds + total
        self.session.pages = self.session.pages + 1
    end

    self:invalidateStatsCache()
    self:saveStats()

    if self.toast_enabled then
        local s = self:getFilteredStats()
        if s.total_seconds > 0 then
            toast(string.format("Last page %d wpm · Book %d wpm",
                wpm, round(s.total_words / s.total_seconds * 60)))
        end
    end
end

function WPMTracker:startTrackingPage(pageno, from)
    self.current_page = pageno
    self.current_chapter = self:getChapterTitle(pageno)
    self.current_words = 0
    self.page_start_time = os.time()
    self.paused_elapsed = 0
    self.is_suspended = false

    self.landing_skip = (from == nil) or math.abs(pageno - from) > 1

    if self._count_task then
        UIManager:unschedule(self._count_task)
    end
    self._count_task = function()
        self._count_task = nil
        if self.current_page == pageno then
            self.current_words = self:countWordsOnCurrentScreen()
            self:updateFooter()
        end
    end
    UIManager:scheduleIn(0.3, self._count_task)
end

function WPMTracker:onPageUpdate(pageno)
    if pageno == self.current_page then
        return
    end
    local from = self.current_page
    self:finalizePreviousPage()
    self:startTrackingPage(pageno, from)
    self:updateFooter()
end

function WPMTracker:onSuspend()
    self:flushStats()
    if self.page_start_time and not self.is_suspended then
        self.paused_elapsed = self.paused_elapsed + (os.time() - self.page_start_time)
        self.is_suspended = true
    end
end

function WPMTracker:onResume()
    if self.is_suspended then
        self.page_start_time = os.time()
        self.is_suspended = false
        self.behind_sleep_screen = Device.screen_saver_mode
    end
end

-- The sleep screen can stay up after waking: looking at that isn't reading.
function WPMTracker:onOutOfScreenSaver()
    if self.behind_sleep_screen and self.page_start_time and not self.is_suspended then
        self.page_start_time = os.time()
    end
    self.behind_sleep_screen = false
end

function WPMTracker:onCloseDocument()
    if self._count_task then
        UIManager:unschedule(self._count_task)
        self._count_task = nil
    end
    self:finalizePreviousPage()
    self:flushStats()
    self:unregisterFooter()
    self.current_page = nil
    self.page_start_time = nil
end

-- The page switcher shared with the Reading insights pages, if that plugin is on.
function WPMTracker:getNav()
    return self.ui.readinginsights and self.ui.readinginsights.nav
end

function WPMTracker:showDashboard(initial_tab)
    self:syncLifetimeLedger()
    local s = self:getFilteredStats()
    if not s or #s.page_history == 0 then
        UIManager:show(InfoMessage:new{
            text = string.format(
                T("No logged pages match your active cutoffs (%ds–%ds, %d–%d WPM). Turn a few pages while reading or adjust your cutoffs in WPM Tracker settings. The page-by-page log shows every page."),
                self.min_page_seconds, self.max_page_seconds, self.min_wpm, self.max_wpm
            ),
        })
        return
    end

    local m = self:getMetrics()
    local lt = self:getLifetimeStats(true)
    local total_pages = self:getPageCountSafe()

    local graph_widget = WPMGraphWidget:new{
        nav = self:getNav(),
        title = self:getBookTitle(),
        author = self:getBookAuthor(),
        stats = s,
        all_pages = self:getAllPages(),
        metrics = m,
        lifetime = lt,
        session = self.session,
        reread = (self.stats and self.stats.reread) or { pages = 0, seconds = 0 },
        time_left = self:getTimeLeft(m),
        cutoffs = {
            min_s = self.min_page_seconds,
            max_s = self.max_page_seconds,
            min_wpm = self.min_wpm,
            max_wpm = self.max_wpm,
            auto = self:hasAutoCutoffs(),
        },
        current_chapter = self.current_chapter or "",
        current_page = self.current_page,
        current_words = self.current_words or 0,
        total_pages = total_pages,
        active_tab = initial_tab or 1,
    }
    UIManager:show(graph_widget)
end

function WPMTracker:showGraph()
    self:showDashboard(1)
end

function WPMTracker:showSummary()
    self:showDashboard(2)
end

function WPMTracker:showChapterTable()
    self:showDashboard(2)
end

function WPMTracker:showLifetimeLedger(initial_tf)
    self:syncLifetimeLedger()
    self:backfillLifetimeFromSidecars()
    local tf = initial_tf or "all"
    local data = self:queryLifetimeWindow(nil)
    if not data or data.total_pages == 0 then
        UIManager:show(InfoMessage:new{
            text = T("No books recorded in the lifetime ledger yet. Turn a few pages while reading to populate wpm_lifetime.sqlite3."),
        })
        return
    end

    local lifetime_widget = WPMLifetimeWidget:new{
        nav = self:getNav(),
        plugin = self,
        current_book_key = self:getBookLedgerKey(),
        active_tf = tf,
        data = (tf == "all") and data or nil,
    }
    UIManager:show(lifetime_widget)
end

function WPMTracker:exportCSV()
    local pages = self:getAllPages()
    if #pages == 0 then
        UIManager:show(InfoMessage:new{
            text = T("No pages logged yet to export."),
        })
        return
    end

    local export_dir = DataStorage:getDataDir() .. "/wpm_exports"
    pcall(function()
        util.makePath(export_dir)
    end)

    local safe_title = self:getBookTitle():gsub("[^%w%-_]+", "_"):gsub("^_+", ""):gsub("_+$", "")
    if safe_title == "" then
        safe_title = "book"
    end
    local filename = string.format("%s_wpm_%s.csv", safe_title, os.date("%Y%m%d_%H%M%S"))
    local filepath = export_dir .. "/" .. filename

    local file, err = io.open(filepath, "w")
    if not file then
        UIManager:show(InfoMessage:new{
            text = T("Failed to write CSV file: ") .. tostring(err),
        })
        return
    end

    file:write("page,chapter,words,seconds,page_wpm,cumulative_words,cumulative_seconds,cumulative_book_wpm,timestamp,circadian_window,book_progress_pct,rolling_10p_wpm,status\n")

    local total_pages = self:getPageCountSafe()
    local cum_words = 0
    local cum_seconds = 0
    local hist = {} -- the counted pages so far, for the running figures

    for _i, entry in ipairs(pages) do
        if not entry.excluded then
            hist[#hist + 1] = entry
            cum_words = cum_words + entry.words
            cum_seconds = cum_seconds + entry.seconds
        end
        local cum_wpm = cum_seconds > 0 and round((cum_words / cum_seconds) * 60) or 0
        local escaped_chap = '"' .. tostring(entry.chapter):gsub('"', '""') .. '"'
        local slot_id = getCircadianSlotForHour(parseHourFromTimestamp(entry.timestamp)) or ""

        local pct = 0
        if entry.a and entry.b then
            pct = ((entry.a + entry.b) / 2) * 100
        elseif total_pages and total_pages > 0 then
            pct = (entry.page / total_pages) * 100
        end

        local win_w, win_s = 0, 0
        for w_i = math.max(1, #hist - 9), #hist do
            win_w = win_w + hist[w_i].words
            win_s = win_s + hist[w_i].seconds
        end
        local rolling_wpm = win_s > 0 and round((win_w / win_s) * 60) or 0

        file:write(string.format(
            "%d,%s,%d,%d,%d,%d,%d,%d,%s,%s,%.2f,%d,%s\n",
            entry.page,
            escaped_chap,
            entry.words,
            entry.seconds,
            entry.wpm,
            cum_words,
            cum_seconds,
            cum_wpm,
            entry.timestamp or "",
            slot_id,
            pct,
            rolling_wpm,
            entry.excluded or "counted"
        ))
    end
    file:close()

    UIManager:show(InfoMessage:new{
        text = T("Exported WPM log to:\n") .. filepath,
    })
end

function WPMTracker:showPageLog()
    local pages, skimmed, distracted = self:getAllPages()
    if #pages == 0 then
        UIManager:show(InfoMessage:new{
            text = T("No individual page records logged yet."),
        })
        return
    end

    local names = { skimmed = T("skimmed"), distracted = T("distracted") }
    local lines = {}
    if skimmed + distracted > 0 then
        lines[1] = string.format(T("%d pages count. %d skimmed and %d distracted pages are shown, but left out of averages."),
            #pages - skimmed - distracted, skimmed, distracted)
        lines[2] = ""
    end
    for i = #pages, 1, -1 do
        local entry = pages[i]
        table.insert(lines, string.format(
            "Pg %-4d | %s%3d WPM | %3d words | %3ds | %s",
            entry.page, entry.excluded and names[entry.excluded] .. " | " or "",
            entry.wpm, entry.words, entry.seconds, entry.chapter
        ))
    end

    UIManager:show(TextViewer:new{
        title = T("Page-by-Page WPM Log (Newest First)"),
        text = table.concat(lines, "\n"),
    })
end

function WPMTracker:resetBookStats()
    self.stats = {
        total_words = 0,
        total_seconds = 0,
        pages_logged = 0,
        chapters = {},
        page_history = {},
        reread = { pages = 0, seconds = 0 },
    }
    self.bins = {}
    self.bins_dirty = true
    self.pending = {}
    self.flips = {}
    self.pending_count = 0
    self.session = { words = 0, seconds = 0, pages = 0 }
    self:invalidateStatsCache()
    self:saveStats(true)
    self:updateFooter()
    UIManager:show(InfoMessage:new{
        text = T("WPM tracking data has been reset for this book."),
    })
end

return WPMTracker