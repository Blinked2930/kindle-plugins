-- Sleep screen clock: which time it shows and when it wakes up next.
local test, eq = T.test, T.eq
T.stub("sleepclock_widget", T.anything())
T.stub("sleepclock_compose", T.anything())
local Engine = dofile("src/sleepclock.koplugin/sleepclock_engine.lua")

local function at(text) T.setTime("2026-03-05 " .. text); return T.now end
local function clock(t) return os.date("%H:%M:%S", t) end

test("asleep, it shows the latest full step and plans the next", function()
    Engine:set("interval", 5); Engine.asleep = true
    eq({ clock(Engine:shownTime(at("09:23:10"))), clock(Engine:nextUpdate(T.now)) }, { "09:20:00", "09:25:00" })
end)
test("waking up to 30 seconds early counts as on time", function()
    for _, t in ipairs({ "09:24:30", "09:25:00", "09:25:40" }) do
        eq({ clock(Engine:shownTime(at(t))), clock(Engine:nextUpdate(T.now)) }, { "09:25:00", "09:30:00" }, t)
    end
    eq(clock(Engine:shownTime(at("09:24:29"))), "09:20:00")
end)
test("the next update is always ahead, for every interval and second", function()
    for _, minutes in ipairs({ 1, 5, 10, 15, 30, 60 }) do
        Engine:set("interval", minutes)
        for s = at("23:00:00"), at("23:00:00") + 7200, 7 do
            local wait = Engine:nextUpdate(s) - s
            assert(wait > 0 and wait <= minutes * 60 + 30, minutes .. " min: " .. wait)
        end
    end
end)
test("without updates, or awake, it shows the time as it is", function()
    Engine:set("interval", 0)
    eq(clock(Engine:shownTime(at("09:23:10"))), "09:23:10")
    Engine:set("interval", 5); Engine.asleep = false
    eq(clock(Engine:shownTime(at("09:23:10"))), "09:23:10")
end)
test("an update never turns the clock back", function()
    local redrawn = {}
    Engine.redraw = function(_, t) redrawn[#redrawn + 1] = clock(t) end
    Engine.planNext, Engine.batteryLow = function() end, function() return false end
    Engine.asleep, Engine.layer = true, { epoch = at("09:23:10") }
    at("09:23:40"); Engine:tick()
    eq(redrawn, {})
    at("09:25:01"); Engine:tick()
    eq(redrawn, { "09:25:00" })
end)
test("clock-only sleep screen can be turned off again without losing the old one", function()
    G_reader_settings = T.settings{ screensaver_type = "random_image" }
    Engine:setAlone(true); Engine:setAlone(true)
    eq({ Engine:isAlone(), Engine:isOn() }, { true, true })
    Engine:setAlone(false)
    eq({ G_reader_settings.data.screensaver_type, Engine:isOn() }, { "random_image", false })
end)
T.realTime()
