--[[
Sleep screen clock: eight clock styles for the sleep screen, by themselves or
on top of the book cover or any other sleep screen.
]]
local Device = require("device")
local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local Engine = require("sleepclock_engine")
local Faces = require("sleepclock_faces")
local Screen = Device.screen

local SleepClock = WidgetContainer:extend{
    name = "sleepclock",
    is_doc_only = false,
}

function SleepClock:init()
    Engine:patchScreensaver()
    Engine:patchMenu(self:wallpaperEntry())
    self.ui.menu:registerToMainMenu(self)
    Dispatcher:registerAction("sleepclock_preview", {
        category = "none", event = "PreviewSleepClock", title = _("Sleep screen clock: preview"), general = true,
    })
end

function SleepClock:onSuspend() Engine:startKeepingTime() end
function SleepClock:onOutOfScreenSaver() Engine.preview = nil; Engine:stop() end
function SleepClock:onResume()
    if Engine.waiting then return end -- it closes with a tap
    -- With a wake-up delay set, the sleep screen (and its clock) stays a little
    -- longer; the event above comes when it closes.
    local saver = require("ui/screensaver").screensaver_widget
    if Engine.host and Engine.host == saver then Engine:freeze() else Engine:stop() end
end

-- Preview --------------------------------------------------------------------

function SleepClock:onPreviewSleepClock()
    if Device.screen_saver_mode then return true end
    local Screensaver = require("ui/screensaver")
    local was_on = Engine:get("enabled")
    Engine:set("enabled", true)
    local ok = pcall(function() Screensaver:setup(); Screensaver:show() end)
    Engine:set("enabled", was_on)
    -- This is only a look: the device isn't asleep.
    Device.screen_saver_mode = false
    if not ok then Screensaver:cleanup(); Engine:stop(); return true end
    if Screensaver.screensaver_lock_widget then UIManager:close(Screensaver.screensaver_lock_widget) end
    Engine.preview = Screensaver.screensaver_widget
    if not Engine.preview then
        -- Nothing below the clock takes taps, so catch the one that ends the preview.
        local catcher
        catcher = InputContainer:new{ modal = true, dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() } }
        local function close() UIManager:close(catcher); return true end
        catcher.onCloseWidget = function() Engine.preview = nil; Engine:stop() end
        Engine.preview = catcher
        if Device:isTouchDevice() then
            catcher.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = catcher.dimen } } }
            catcher.onTap = close
        end
        if Device:hasKeys() then
            catcher.key_events = { AnyKey = { { Device.input.group.Any } } }
            catcher.onAnyKey = close
        end
        UIManager:show(catcher)
    end
    return true
end

-- Menu -----------------------------------------------------------------------

function SleepClock:wallpaperEntry()
    return {
        text = _("Show only a clock on sleep screen"),
        radio = true,
        checked_func = function() return Engine:isAlone() end,
        callback = function() Engine:setAlone(true) end,
    }
end

local function choices(key, list)
    local items = {}
    for _i, c in ipairs(list) do
        items[#items + 1] = {
            text = c[2], help_text = c[3], radio = true, keep_menu_open = true,
            checked_func = function() return Engine:get(key) == c[1] end,
            callback = function() Engine:set(key, c[1]) end,
        }
    end
    return items
end

local function nameOf(key, list)
    for _i, c in ipairs(list) do if c[1] == Engine:get(key) then return c[3] or c[2] end end
    return ""
end

local LAYOUTS = {
    { "framed", _("Framed: the picture gets smaller, clock beside it"), _("Framed") },
    { "fade", _("Fade: the picture melts into the clock"), _("Fade") },
    { "card", _("Card: the clock sits on top of the picture"), _("Card") },
}
local BACKGROUNDS = { { "none", _("Match the picture") }, { "white", _("White") }, { "black", _("Black") } }
local CARDS = { { "white", _("White card") }, { "black", _("Black card") }, { "none", _("No card, outlined clock") } }
local POSITIONS = { { "top", _("Top") }, { "middle", _("Middle (card only)"), _("Middle") }, { "bottom", _("Bottom") } }
local function backgrounds()
    return (Engine:get("layout") == "card" and not Engine:isAlone()) and CARDS or BACKGROUNDS
end
local SIZES = { { "small", _("Small") }, { "medium", _("Medium") }, { "large", _("Large") } }
local INTERVALS = {
    { 1, _("Every minute (uses the most battery)"), _("every minute") },
    { 5, _("Every 5 minutes"), _("every 5 minutes") },
    { 10, _("Every 10 minutes"), _("every 10 minutes") },
    { 15, _("Every 15 minutes"), _("every 15 minutes") },
    { 30, _("Every 30 minutes"), _("every 30 minutes") },
    { 0, _("Never: show when it fell asleep"), _("never") },
}

function SleepClock:addToMainMenu(menu_items)
    menu_items.sleepclock = {
        text = _("Sleep screen clock"),
        sorting_hint = "screen",
        checked_func = function() return Engine:isOn() end,
        sub_item_table_func = function() return self:buildMenu() end,
    }
end

function SleepClock:buildMenu()
    local styles = {}
    for _i, f in ipairs(Faces.list) do styles[#styles + 1] = { f.id, f.name } end
    local intervals = choices("interval", INTERVALS)
    table.insert(intervals, 1, {
        text = _("How this affects the battery"),
        keep_menu_open = true, separator = true,
        callback = function()
            UIManager:show(InfoMessage:new{ text = _([[A sleeping Kindle can't move a clock, so it wakes for a moment at each update. More updates use more battery.

Between updates the clock shows the last one, so with "Every 5 minutes" it can be up to 5 minutes behind.

At 15% battery the clock is taken off the screen and the Kindle sleeps normally.]]) })
        end,
    })
    local menu = {
        {
            text = _("Add clock to the sleep screen"),
            help_text = _("Builds the clock into whichever sleep screen you use: book cover, picture, reading progress, Reading insights or the page you were on."),
            checked_func = function() return Engine:get("enabled") end,
            callback = function() Engine:set("enabled", not Engine:get("enabled")) end,
        },
        {
            text = _("Show only a clock"),
            help_text = _("A plain sleep screen with a large clock. Turning this off goes back to the sleep screen you had."),
            checked_func = function() return Engine:isAlone() end,
            callback = function() Engine:setAlone(not Engine:isAlone()) end,
        },
        {
            text = _("Preview"),
            help_text = _("Shows your sleep screen with the clock. Tap to close."),
            separator = true,
            callback = function() UIManager:nextTick(function() self:onPreviewSleepClock() end) end,
        },
        {
            text_func = function() return _("Style: ") .. Faces.get(Engine:get("face")).name:match("^[^:]+") end,
            sub_item_table = choices("face", styles),
        },
        {
            text_func = function() return _("Layout: ") .. nameOf("layout", LAYOUTS) end,
            enabled_func = function() return not Engine:isAlone() end,
            sub_item_table = choices("layout", LAYOUTS),
        },
        {
            text_func = function() return _("Background: ") .. nameOf("card", backgrounds()) end,
            sub_item_table_func = function() return choices("card", backgrounds()) end,
        },
        {
            text_func = function() return _("Position: ") .. nameOf("position", POSITIONS) end,
            sub_item_table = choices("position", POSITIONS),
        },
        {
            text_func = function() return _("Size: ") .. nameOf("size", SIZES) end,
            sub_item_table = choices("size", SIZES),
        },
        {
            text = _("Show the date"),
            checked_func = function() return Engine:get("date") end,
            callback = function() Engine:set("date", not Engine:get("date")) end,
        },
        {
            text_func = function() return _("Update while asleep: ") .. nameOf("interval", INTERVALS) end,
            enabled_func = function() return Engine:canWake() end,
            sub_item_table = intervals,
        },
        {
            text = _("On waking, show the time until I tap"),
            help_text = _("When you turn the Kindle on, the sleep screen stays with the time it is now. Tap the screen to go to your book. Turning it off again without a tap just puts it back to sleep.\n\nThis works well with \"Update while asleep: never\": the clock then uses no battery during sleep and is still right whenever you look."),
            checked_func = function() return Engine:get("tap_to_open") end,
            callback = function() Engine:set("tap_to_open", not Engine:get("tap_to_open")) end,
        },
    }
    if not Device:supportsScreensaver() then
        table.insert(menu, 1, {
            text = _("Won't show on this Kindle: why?"),
            keep_menu_open = true, separator = true,
            callback = function()
                UIManager:show(InfoMessage:new{ text = _([[KOReader sees this as a Kindle with ads on its lock screen. On those, Amazon's software draws the sleep screen, so KOReader can't put a clock on it. Preview still works.

If the ads are removed from the Kindle through Amazon, restart KOReader and the clock will work.]]) })
            end,
        })
    end
    return menu
end

return SleepClock
