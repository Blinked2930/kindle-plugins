--[[
Puts the clock on whatever sleep screen is showing and keeps it right.

There is one engine for the whole of KOReader (plugins are created again for
every book, this file is loaded once).

Keeping time while asleep: a sleeping Kindle runs nothing, so it is asked to
wake for a moment at each update. Kindles only accept that request in the last
seconds before they sleep ("ready to suspend"), and KOReader drops an alarm
that has already passed by then. So the next alarm is worked out afresh at that
moment, every time, and any wake-up at all brings the clock up to date.
]]
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local ClockLayer = require("sleepclock_widget")
local Composed = require("sleepclock_compose")
local Screen = Device.screen

local CLOCK_TYPE = "sleepclock"   -- our value for KOReader's "screensaver_type"
local EARLY = 30                  -- a wake-up this many seconds early counts as on time
local MIN_BATTERY = 15            -- percent: below this the clock is taken off the screen

local Engine = {
    CLOCK_TYPE = CLOCK_TYPE,
    layer = nil,      -- the clock on screen now
    host = nil,       -- the window it is drawn in
    overlay = nil,    -- set when that window is our own
    waiting = false,  -- awake, showing the time until the screen is tapped
    updates = 0,
}

local DEFAULTS = {
    enabled = false, face = "modern", layout = "framed", card = "none", position = "bottom", size = "medium",
    date = true, interval = 5, tap_to_open = false,
}

function Engine:get(key)
    local all = G_reader_settings:readSetting("sleepclock") or {}
    if all[key] == nil then return DEFAULTS[key] end
    return all[key]
end

function Engine:set(key, value)
    local all = G_reader_settings:readSetting("sleepclock") or {}
    all[key] = value
    G_reader_settings:saveSetting("sleepclock", all)
end

function Engine:isAlone() return G_reader_settings:readSetting("screensaver_type") == CLOCK_TYPE end
function Engine:setAlone(on)
    if on == self:isAlone() then return end
    if on then
        self:set("previous_type", G_reader_settings:readSetting("screensaver_type"))
        G_reader_settings:saveSetting("screensaver_type", CLOCK_TYPE)
    else
        G_reader_settings:saveSetting("screensaver_type", self:get("previous_type") or "cover")
    end
end
function Engine:isOn() return self:get("enabled") or self:isAlone() end

function Engine:config(alone)
    return {
        face = self:get("face"), layout = self:get("layout"), card = self:get("card"), size = self:get("size"), date = self:get("date"),
        position = alone and "middle" or self:get("position"),
        alone = alone, twelve = G_reader_settings:isTrue("twelve_hour_clock"),
        asleep_since = self:get("interval") == 0 or not self:canWake(),
    }
end

-- Time -----------------------------------------------------------------------

function Engine:canWake()
    return Device.wakeup_mgr ~= nil
end

function Engine:step() return self:get("interval") * 60 end

-- The time to show at `now`. While updating, that is the latest full step.
function Engine:shownTime(now)
    local step = self:step()
    if step == 0 then return now end
    if not self.asleep then return now end
    return math.floor((now + EARLY) / step) * step
end

function Engine:nextUpdate(now)
    local step = self:step()
    return math.floor((now + EARLY) / step) * step + step
end

-- Showing and hiding ---------------------------------------------------------

function Engine:newLayer(alone)
    self:stop()
    self.asleep = false
    self.updates = 0
    self.layer = ClockLayer:new{ config = self:config(alone), epoch = os.time() }
    return self.layer
end

-- KOReader's own sleep screens: the clock becomes part of them.
function Engine:attachTo(saver_widget, alone)
    local layer = self:newLayer(alone)
    if layer.config.layout == "card" or alone then
        saver_widget.widget = OverlapGroup:new{
            dimen = Geom:new{ w = Screen:getWidth(), h = Screen:getHeight() },
            allow_mirroring = false,
            saver_widget.widget,
            layer,
        }
    else
        self.composed = Composed:new{ child = saver_widget.widget, layer = layer }
        saver_widget.widget = self.composed
    end
    -- The window's frame was already built around the original. (KOReader has no
    -- function for this any more since 2026.03, so swap the content ourselves.)
    saver_widget[1][1] = saver_widget.widget
    self.host = saver_widget
end

-- Everything else (the page left as it is, Reading Insights): a window on top.
local Overlay = InputContainer:extend{ name = "sleepclock_overlay", modal = true }
function Overlay:onCloseWidget() UIManager:setDirty(nil, "ui", self.region) end

-- KOReader's own sleep screens close on a tap or a key. Ours does so only
-- while it waits for one after waking up.
function Overlay:catchTaps()
    if Device:isTouchDevice() then
        self.ges_events.Tap = { GestureRange:new{ ges = "tap", range = self.dimen } }
    end
    if Device:hasKeys() then self.key_events.AnyKey = { { Device.input.group.Any } } end
end
function Overlay:leave()
    if not Engine.waiting then return end
    Engine:stop()
    require("ui/screensaver"):cleanup()
    UIManager:setDirty("all", "full")
    UIManager:broadcastEvent(Event:new("OutOfScreenSaver"))
    return true
end
Overlay.onTap = Overlay.leave
Overlay.onAnyKey = Overlay.leave
Overlay.onExitScreensaver = Overlay.leave

function Engine:showOverlay()
    local layer = self:newLayer(false)
    if layer.config.layout ~= "card" then self.composed = Composed:new{ layer = layer } end
    self.overlay = Overlay:new{ dimen = layer.dimen, self.composed or layer }
    self.overlay.region = self.composed and layer.dimen or layer:region()
    self.host = self.overlay
    UIManager:show(self.overlay, "ui", self.overlay.region)
end

-- The sleep screen is gone, or about to be.
function Engine:stop()
    self.asleep = false
    self.waiting = false
    if self.minute_task then UIManager:unschedule(self.minute_task) end
    if self.tick_task then UIManager:unschedule(self.tick_task) end
    self:cancelAlarm()
    local overlay, layer, composed = self.overlay, self.layer, self.composed
    self.overlay, self.host, self.layer, self.composed = nil, nil, nil, nil
    if overlay then UIManager:close(overlay) end
    if composed then composed:forget() end
    if layer then layer:free() end
end

-- Falling asleep during a preview replaces it.
function Engine:closePreview()
    local preview = self.preview
    self.preview = nil
    if preview then UIManager:close(preview) end
end

-- Awake again, but the sleep screen is still up: no more updates.
function Engine:freeze()
    self.asleep = false
    if self.tick_task then UIManager:unschedule(self.tick_task) end
    self:cancelAlarm()
end

-- Waking up: the time first, the book after a tap ------------------------------

--- Called when the device wakes up, instead of closing the sleep screen.
-- Returns false if the sleep screen should close as usual.
function Engine:waitForTap()
    if not self:get("tap_to_open") or not self.layer or not Device.screen_saver_mode then return false end
    self:freeze()
    self.waiting = true
    if self.overlay then
        self.overlay:catchTaps()
        -- What is below may close now (Reading Insights): keep its picture.
        if self.composed then self.composed.keep = true end
    end
    self:showNow(false)
    self:everyMinute()
    return true
end

-- Redraws the whole sleep screen with the time it is now.
function Engine:showNow(asleep_since)
    local layer = self.layer
    layer.hidden = false
    layer.config.asleep_since = asleep_since
    layer:setTime(os.time())
    -- With or without "Asleep since", the clock needs a different height.
    if self.composed and not self.composed.keep then self.composed:forget() end
    if self.overlay and not self.composed then self.overlay.region = layer.dimen end
    UIManager:setDirty(self.overlay and "all" or self.host, function() return "full", layer.dimen end)
    UIManager:forceRePaint()
end

-- While it waits, the device is awake and can keep the time itself.
function Engine:everyMinute()
    self.minute_task = self.minute_task or function()
        if not self.waiting or not self.layer then return end
        self:redraw(os.time())
        self:everyMinute()
    end
    UIManager:unschedule(self.minute_task)
    UIManager:scheduleIn(60 - os.time() % 60, self.minute_task)
end

-- Going back to sleep without a tap: an ordinary sleep screen again.
function Engine:stopWaiting()
    self.waiting = false
    UIManager:unschedule(self.minute_task)
    if self.composed then self.composed.keep = nil end
    self:showNow(self:step() == 0 or not self:canWake())
end

function Engine:redraw(epoch)
    local layer = self.layer
    local before = layer:region()
    if epoch then layer:setTime(epoch) else layer.hidden = true end
    local region = before:combine(layer:region())
    if self.composed and layer.hidden then region = layer.dimen end -- the picture grows back
    self.updates = self.updates + 1
    -- A light refresh usually, and a flash now and then to clear leftover ink.
    local mode = (self.updates % 6 == 0 or not epoch) and "flashui" or "ui"
    if self.overlay then
        -- "all": what is below has to be painted afresh before the clock.
        if not self.composed then self.overlay.region = region end
        UIManager:setDirty("all", function() return mode, region end)
    else
        UIManager:setDirty(self.host, function() return mode, region end)
    end
end

-- Keeping it right -----------------------------------------------------------

function Engine:batteryLow()
    local powerd = Device:getPowerDevice()
    local ok, low = pcall(function()
        powerd:invalidateCapacityCache()
        return powerd:getCapacity() <= MIN_BATTERY and not powerd:isCharging()
    end)
    return ok and low
end

-- Some sleep screens (Reading Insights) only open once the device says it is
-- going to sleep, and would cover the clock.
function Engine:raise()
    local overlay = self.overlay
    if not overlay or UIManager:getTopmostVisibleWidget() == overlay then return end
    UIManager:close(overlay)
    if self.composed then self.composed:forget() end
    UIManager:show(overlay, "ui", overlay.region)
end

--- Called when the device starts to sleep.
function Engine:startKeepingTime()
    if self.waiting then self:stopWaiting() end
    if self.overlay then UIManager:nextTick(function() self:raise() end) end
    if not self.layer or self:step() == 0 or not self:canWake() then return end
    self:hookKindle()
    self.asleep = true
    self:tick()
end

--- Shows the right time now and plans the next update. Safe to call at any moment.
function Engine:tick()
    if not self.asleep or not self.layer or not Device.screen_saver_mode then return end
    if self.tick_task then UIManager:unschedule(self.tick_task) end
    if self:batteryLow() then
        logger.info("sleepclock: battery low, clock removed")
        self:cancelAlarm()
        self.asleep = false
        self:redraw(nil)
        return
    end
    local now = os.time()
    -- Never step backwards: put down at 9:23, it says 9:23 until 9:25.
    local shown = math.max(self:shownTime(now), self.layer.epoch)
    if os.date("%H:%M", shown) ~= os.date("%H:%M", self.layer.epoch) then self:redraw(shown) end
    self:planNext(now)
end

function Engine:planNext(now)
    local at = self:nextUpdate(now)
    -- One timer for when the device is still awake...
    self.tick_task = self.tick_task or function() self:tick() end
    UIManager:unschedule(self.tick_task)
    UIManager:scheduleIn(math.max(1, at - now), self.tick_task)
    -- ...and an alarm for when it isn't.
    self:cancelAlarm()
    self.alarm = function() self:tick() end
    Device.wakeup_mgr:addTask(at - now, self.alarm)
end

function Engine:cancelAlarm()
    if not self.alarm or not Device.wakeup_mgr then return end
    local mgr = Device.wakeup_mgr
    mgr:removeTasks(nil, self.alarm)
    self.alarm = nil
    -- With nothing left to do, don't leave a stray wake-up behind.
    if mgr._task_queue and #mgr._task_queue == 0 and mgr:isWakeupAlarmScheduled() then
        mgr:unsetWakeupAlarm()
    end
end

function Engine:hookKindle()
    local powerd = Device.powerd
    if self.hooked or not powerd or not Device:isKindle() then return end
    self.hooked = true
    local ready, woke = powerd.readyToSuspend, powerd.wakeupFromSuspend
    powerd.readyToSuspend = function(this, ...)
        local ok, err = pcall(self.tick, self)
        if not ok then logger.warn("sleepclock:", err) end
        return ready(this, ...)
    end
    powerd.wakeupFromSuspend = function(this, ...)
        -- A moment's wait tells a timed wake-up from someone picking it up.
        if self.asleep then UIManager:scheduleIn(2, function() self:tick() end) end
        return woke(this, ...)
    end
end

-- Hooking into KOReader's sleep screen ---------------------------------------

function Engine:patchScreensaver()
    local Screensaver = require("ui/screensaver")
    if Screensaver._sleepclock_patched then return end
    Screensaver._sleepclock_patched = true

    local setup, show = Screensaver.setup, Screensaver.show
    Screensaver.setup = function(this, event, message)
        Engine:closePreview()
        -- event is set when turning off or rebooting: no clock then, it would be wrong all night.
        this._sleepclock = event == nil and Engine:isOn() or nil
        if not Engine:isAlone() then return setup(this, event, message) end
        G_reader_settings:saveSetting("screensaver_type", "disable")
        local ok, err = pcall(setup, this, event, message)
        G_reader_settings:saveSetting("screensaver_type", CLOCK_TYPE)
        if not ok then error(err) end
        if event == nil then
            this._sleepclock = "alone"
            this.screensaver_type = "cover"
            this.image_file = nil
            this.image = ClockLayer.plainBackground(Engine:get("card") == "black")
            this.screensaver_background = Engine:get("card") == "black" and "black" or "white"
            if Screen.night_mode then
                -- KOReader keeps pictures as they are in night mode, but the clock
                -- is drawn in flipped colors. Flip this one so the two still contrast.
                this.image:invertRect(0, 0, 3, 4)
            end
        end
    end

    local close = Screensaver.close
    Screensaver.close = function(this, ...)
        -- With KOReader's own unlock gesture, that gesture opens the book, not a tap.
        local lock = this.screensaver_lock_widget ~= nil
        if not (lock and Engine.overlay) then
            local ok, waits = pcall(Engine.waitForTap, Engine)
            if ok and waits and not lock then return end
            if not ok then
                logger.warn("sleepclock: could not show the time:", waits)
                pcall(Engine.stop, Engine)
            end
        end
        return close(this, ...)
    end

    Screensaver.show = function(this, ...)
        local wanted = this._sleepclock
        this._sleepclock = nil
        show(this, ...)
        if not wanted then return end
        -- Whatever goes wrong with the clock, the device must still go to sleep normally.
        local ok, err = pcall(function()
            if this.screensaver_widget then
                Engine:attachTo(this.screensaver_widget, wanted == "alone")
            else
                Engine:showOverlay()
            end
        end)
        if not ok then
            logger.warn("sleepclock: could not show the clock:", err)
            pcall(Engine.stop, Engine)
        end
    end
end

-- Adds "only a clock" to KOReader's own list of sleep screens.
function Engine:patchMenu(entry)
    self.wallpaper_entry = entry
    if self.menu_patched then return end
    self.menu_patched = true
    local original = dofile
    _G.dofile = function(path, ...)
        local result = original(path, ...)
        if type(path) == "string" and path:match("ui/elements/screensaver_menu%.lua$") and type(result) == "table" then
            local items = result[1] and result[1].sub_item_table
            if items then
                local at = #items + 1
                for i, item in ipairs(items) do
                    if not item.radio or item.separator then at = i; break end
                end
                table.insert(items, at, self.wallpaper_entry)
            end
        end
        return result
    end
end

return Engine
