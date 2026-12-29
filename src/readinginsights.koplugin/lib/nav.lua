--[[
Page switcher: the bar at the bottom of every reading insights page.

The first row has the pages about all books, the second (only with a book
open) the pages about that book. Tapping one replaces the current page with it.
Reading insights itself stays open underneath, so closing a page opened from
there goes back to it.

A page calls Nav.attach(page, key) when it is built, and lays itself out in
Nav.pageHeight() instead of the full screen height. The reading speed pages
belong to wpmtracker.koplugin, which reaches this through ui.readinginsights.nav.
]]--

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local Screen = Device.screen

local deps = ...
local _ = deps.Locale._
local Opt = deps.VS.Opt

local M = {
    host = nil,        -- the running ReadingInsights plugin
    switching = false, -- true while a page is closed only to make room for another
}

-- `late` pages may appear a moment after they are asked for, behind a
-- "Loading" message. The others are there at once, or explain why not.
local ROWS = {
    {
        title = _("All books"),
        { key = "insights",     label = _("Insights"),     open = function(host) host:onShowReadingInsightsPopup() end },
        { key = "streak",       label = _("Streak"),       open = function(host) host:onShowReadingStreakPopup() end },
        { key = "heatmap",      label = _("Heatmap"),      open = function(host) host:onShowReadingHeatmapPopup() end, late = true },
        { key = "records",      label = _("Records"),      open = function(host) host:onShowReadingRecordsPopup() end },
        { key = "achievements", label = _("Achievements"), open = function(host) host:onShowReadingAchievements() end },
        { key = "speed_all",    label = _("Speed"),        open = function(host) host.ui.wpmtracker:showLifetimeLedger("all") end, wpm = true },
    },
    {
        title = _("This book"),
        { key = "book_progress", label = _("Progress"),  open = function(host) host:onShowReadingStatsPopup() end },
        { key = "speed",         label = _("Speed"),     open = function(host) host.ui.wpmtracker:showDashboard(1) end, wpm = true },
        { key = "book_calendar", label = _("Calendar"),  open = function(host) host:onShowBookCalendarPopup() end },
        { key = "book_info",     label = _("Book info"), open = function(host) host:onShowBookInfoPopup() end },
    },
}

function M.enabled()
    return M.host ~= nil and Device:isTouchDevice()
end

-- The rows to show now, without pages that are hidden from the menu or
-- need a plugin that is off.
local function visibleRows()
    local rows = {}
    for i, row in ipairs(ROWS) do
        if i == 1 or M.host:_hasOpenDocument() then
            local items = { title = row.title }
            for _i, item in ipairs(row) do
                local shown
                if item.wpm then
                    shown = M.host.ui.wpmtracker ~= nil
                else
                    shown = item.key == "insights" or Opt.readMenuItem(item.key)
                end
                if shown then items[#items + 1] = item end
            end
            if #items > 0 then rows[#rows + 1] = items end
        end
    end
    return rows
end

-- What goes on each line of the bar: one row, or both rows side by side on a
-- screen held sideways, where height is scarce.
local function barLines()
    local rows = visibleRows()
    if Screen:getWidth() > Screen:getHeight() then return { rows } end
    local lines = {}
    for i, row in ipairs(rows) do lines[i] = { row } end
    return lines
end

local function rowHeight() return Screen:scaleBySize(38) end
local function topGap() return Screen:scaleBySize(3) end

function M.barHeight()
    if not M.enabled() then return 0 end
    return topGap() + #barLines() * rowHeight()
end

--- The height a page has to itself, above the bar.
function M.pageHeight()
    return Screen:getHeight() - M.barHeight()
end

local function textWidget(text, size, inverted, bold)
    return TextWidget:new{
        text = text,
        face = Font:getFace("smallinfofont", size),
        bold = bold,
        fgcolor = inverted and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK,
        padding = 0,
    }
end

-- Lays out the bar at the largest text size at which every line fits.
local function buildBar(current)
    local lines = barLines()
    local screen_w = Screen:getWidth()
    local margin = Screen:scaleBySize(6)
    local bar = {
        dimen = Geom:new{ x = 0, y = Screen:getHeight() - M.barHeight(), w = screen_w, h = M.barHeight() },
        texts = {},
        cells = {},
    }

    local function layOut(size)
        local fits = true
        local titles, title_w = {}, 0
        for i, line in ipairs(lines) do
            titles[i] = {}
            for g, row in ipairs(line) do
                titles[i][g] = textWidget(row.title, size, false, true)
                title_w = math.max(title_w, titles[i][g]:getSize().w)
            end
        end
        for i, line in ipairs(lines) do
            local y = bar.dimen.y + topGap() + (i - 1) * rowHeight()
            local function add(widget, x)
                bar.texts[#bar.texts + 1] = {
                    widget = widget, x = x,
                    y = y + math.floor((rowHeight() - widget:getSize().h) / 2),
                }
            end
            local used, count, labels = margin, 0, {}
            for g, row in ipairs(line) do
                used = used + title_w + 2 * margin
                labels[g] = {}
                for j, item in ipairs(row) do
                    labels[g][j] = textWidget(item.label, size, item.key == current)
                    used = used + labels[g][j]:getSize().w
                    count = count + 1
                end
            end
            -- What is left over is shared out as padding around the labels.
            local pad = math.floor((screen_w - used) / (2 * count))
            if pad < Screen:scaleBySize(4) then fits = false end
            pad = math.max(0, math.min(pad, Screen:scaleBySize(24)))
            local x = margin
            for g, row in ipairs(line) do
                add(titles[i][g], x)
                x = x + title_w + margin
                for j, item in ipairs(row) do
                    local w = labels[g][j]:getSize().w + 2 * pad
                    add(labels[g][j], x + pad)
                    bar.cells[#bar.cells + 1] = {
                        item = item,
                        active = item.key == current,
                        dimen = Geom:new{ x = x, y = y, w = w, h = rowHeight() },
                    }
                    x = x + w
                end
                x = x + margin
            end
        end
        return fits
    end

    for size = 15, 8, -1 do
        for _i, t in ipairs(bar.texts) do t.widget:free() end
        bar.texts, bar.cells = {}, {}
        if layOut(size) then break end
    end
    return bar
end

local function paintBar(bar, bb)
    local d = bar.dimen
    bb:paintRect(d.x, d.y, d.w, d.h, Blitbuffer.COLOR_WHITE)
    bb:paintRect(d.x, d.y, d.w, Screen:scaleBySize(1), Blitbuffer.COLOR_DARK_GRAY)
    local inset = Screen:scaleBySize(4)
    for _i, cell in ipairs(bar.cells) do
        if cell.active then
            local c = cell.dimen
            bb:paintRoundedRect(c.x, c.y + inset, c.w, c.h - 2 * inset,
                Blitbuffer.COLOR_BLACK, Screen:scaleBySize(6))
        end
    end
    for _i, t in ipairs(bar.texts) do t.widget:paintTo(bb, t.x, t.y) end
end

-- Every open page that has the bar, topmost first.
local function openPages()
    local pages = {}
    for i = #UIManager._window_stack, 1, -1 do
        local widget = UIManager._window_stack[i].widget
        if widget.nav_key then pages[#pages + 1] = widget end
    end
    return pages
end

local function openItem(item)
    local before = openPages()
    local base
    for _i, page in ipairs(before) do
        if page.nav_key == "insights" then base = page end
    end

    if item.key == "achievements" and base then
        base:openAchievementsList() -- also clears the "new" star there on closing
    elseif not (item.key == "insights" and base) then
        item.open(M.host)
    end

    -- A page with nothing to show only says so; then stay where we are.
    local arrived = item.late or (item.key == "insights" and base ~= nil)
    local known = {}
    for _i, page in ipairs(before) do known[page] = true end
    for _i, page in ipairs(openPages()) do
        if not known[page] then arrived = true end
    end
    if not arrived then return end

    M.switching = true
    for _i, page in ipairs(before) do
        if page ~= base then
            if page.nav_key == "achievements" then
                page:onClose()
            else
                UIManager:close(page)
            end
        end
    end
    M.switching = false
end

-- Pages are laid out when they open, so when the screen has been turned, open
-- them again to fit it. Scheduled by the first page that notices.
local relayout_pending = false
local function relayout()
    if relayout_pending then return end
    relayout_pending = true
    UIManager:nextTick(function()
        relayout_pending = false
        local pages, keys = openPages(), {}
        M.switching = true
        for i, page in ipairs(pages) do
            keys[i] = page.nav_key
            if page.nav_key == "achievements" then page:onClose() else UIManager:close(page) end
        end
        M.switching = false
        for i = #keys, 1, -1 do
            for _i, row in ipairs(visibleRows()) do
                for _j, item in ipairs(row) do
                    if item.key == keys[i] then openItem(item) end
                end
            end
        end
    end)
end

--- Gives a page the bar. Call it once, when the page has been set up.
function M.attach(page, key)
    if not M.enabled() then return end
    page.nav_key = key
    page.modal = true -- or it would open underneath Reading insights
    local bar = buildBar(key)

    local paintTo, handleEvent = page.paintTo, page.handleEvent
    local onShow, onCloseWidget = page.onShow, page.onCloseWidget

    function page.paintTo(self, bb, x, y)
        if Screen:getWidth() ~= bar.dimen.w then
            relayout()
            return
        end
        paintTo(self, bb, x, y)
        paintBar(bar, bb)
    end

    function page.handleEvent(self, event)
        local ges = event.handler == "onGesture" and event.args[1]
        if ges and ges.pos and (ges.ges == "tap" or ges.ges == "hold")
            and ges.pos:intersectWith(bar.dimen) then
            if ges.ges == "tap" then
                for _i, cell in ipairs(bar.cells) do
                    if not cell.active and ges.pos:intersectWith(cell.dimen) then
                        openItem(cell.item)
                        break
                    end
                end
            end
            return true
        end
        if event.handler:find("Rotat") then
            -- KOReader turns the screen after this, and would not repaint a
            -- page that covers all of it.
            UIManager:nextTick(function()
                if Screen:getWidth() ~= bar.dimen.w then relayout() end
            end)
        end
        return handleEvent(self, event)
    end

    function page.onShow(self, ...)
        UIManager:setDirty(self, function() return "ui", bar.dimen end)
        if onShow then return onShow(self, ...) end
    end

    function page.onCloseWidget(self, ...)
        for _i, t in ipairs(bar.texts) do t.widget:free() end
        UIManager:setDirty(nil, function() return "ui", bar.dimen end)
        if onCloseWidget then return onCloseWidget(self, ...) end
    end
end

return M
