-- Reading insights: streaks, weeks, the hand-kept book list and chapters.
local test, eq, ok = T.test, T.eq, T.ok
local LIB = "src/readinginsights.koplugin/lib/"
local Data
Data = assert(loadfile(LIB .. "insights_data.lua"))({
    Locale = { _ = function(s) return s end }, VS = T.anything(),
    Cache = { _cache = {}, todayDateStr = function() return os.date("%Y-%m-%d") end, currentMinute = function() return 0 end },
    -- The statistics database, which here only knows the days in `read_days`.
    StatsDb = {
        withShared = function(_, _, fn) return fn("db") end,
        withStatement = function(_, sql, fn)
            local seen, rows = {}, {}
            for _, day in ipairs(T.read_days) do
                local d = sql:find("%w", 1, true) and Data.weekStartDate(day, 1) or day
                if not seen[d] then seen[d] = true; rows[#rows + 1] = { d } end
            end
            fn({ rows = function() local i = 0; return function() i = i + 1; return rows[i] end end })
            return true
        end,
    },
})

local function noon(d) local y, m, day = Data.parseDateYMD(d); return os.time{ year = y, month = m, day = day, hour = 12 } end
local function dayBefore(a, b) return noon(a) - noon(b) == 86400 end
local function streaks(days, today)
    local cur, best, cd, bd = Data.computeStreaksWithDates(days, dayBefore, function(d) return d == today end)
    return { cur, best, cd and cd.start, bd and bd.start, bd and bd.end_ }
end
test("the current and best streak, with their dates", function()
    local days = { "2026-01-20", "2026-01-19", "2026-01-15", "2026-01-14", "2026-01-13", "2026-01-01" }
    eq(streaks(days, "2026-01-20"), { 2, 3, "2026-01-19", "2026-01-13", "2026-01-15" })
end)
test("no current streak once a day was missed, and none at all without reading", function()
    local cur, best, dates = Data.computeStreaksWithDates({ "2026-01-18", "2026-01-17" }, dayBefore, function() return false end)
    eq({ cur, best, dates }, { 0, 2 })
    eq({ Data.computeStreaksWithDates({}, dayBefore, dayBefore) }, { 0, 0 })
end)

test("a day runs from midnight to midnight, also when the clocks change", function()
    local function hours(d) local lo, hi = Data.dayBounds(d); return os.date("%H:%M", lo) .. " " .. (hi - lo) / 3600 end
    eq({ hours("2026-01-31"), hours("2026-12-31"), hours("2026-03-29"), hours("2026-10-25") },
        { "00:00 24", "00:00 24", "00:00 23", "00:00 25" })
end)
test("reading every day keeps the streak through both clock changes", function()
    for _, last in ipairs({ "2026-04-05", "2026-11-01" }) do
        T.setTime(last .. " 21:00:00")
        T.read_days = {}
        for i = 0, 13 do T.read_days[i + 1] = os.date("%Y-%m-%d", noon(last) - i * 86400) end
        local s = Data.calculateStreaks()
        eq({ s.current_days, s.best_days, s.current_weeks }, { 14, 14, 2 }, last)
        table.remove(T.read_days, 1) -- not read yet today: the streak still stands
        eq(Data.calculateStreaks().current_days, 13)
        table.remove(T.read_days, 1)
        eq(Data.calculateStreaks().current_days, 0)
        T.realTime()
    end
end)
test("weeks start on the day you chose", function()
    -- 5 March 2026 is a Thursday.
    eq({ Data.weekStartDate("2026-03-05", 1), Data.weekStartDate("2026-03-05", 0) }, { "2026-03-02", "2026-03-01" })
    eq({ Data.weekStartDate("2026-03-01", 1), Data.weekStartDate("2026-03-01", 0) }, { "2026-02-23", "2026-03-01" })
    eq(Data.weekStartDate("2026-01-01", 1), "2025-12-29")
end)
test("weeks follow each other across clock changes and new year", function()
    ok(Data.isConsecutiveWeekDate("2026-03-30", "2026-03-23"))
    ok(Data.isConsecutiveWeekDate("2026-10-26", "2026-10-19"))
    ok(Data.isConsecutiveWeekDate("2026-01-05", "2025-12-29"))
    ok(not Data.isConsecutiveWeekDate("2026-01-12", "2025-12-29"))
end)
test("numbered weeks match the calendar for every day of ten years", function()
    local last
    for day = 0, 3652 do
        local t = os.time{ year = 2020, month = 1, day = 1 + day, hour = 12 }
        local week, date = os.date("%Y-%W", t), os.date("%Y-%m-%d", t)
        eq(Data.weekStrToMondayDate(week), Data.weekStartDate(date, 1), date)
        if last and last ~= week and week:sub(1, 4) == last:sub(1, 4) then ok(Data.isConsecutiveWeek(week, last), week) end
        last = week
    end
end)
test("a year and a month end where the next begins", function()
    for _, p in ipairs({ { "%Y", "2025", "2026" }, { "%Y-%m", "2025-12", "2026-01" }, { "%Y-%m", "2026-02", "2026-03" } }) do
        eq({ (select(2, Data._periodBounds(p[1], p[2]))) }, { (Data._periodBounds(p[1], p[3])) })
    end
    eq({ Data._periodBounds("%Y-%m", "soon") }, {})
end)

-- Books added by hand ------------------------------------------------------------------
local file = T.settings()
T.stub("luasettings", { open = function() return file end })
T.stub("datastorage", { getSettingsDir = function() return "/tmp" end })
local Manual = assert(loadfile(LIB .. "manual_books.lua"))()

test("only real dates are accepted", function()
    eq({ select(2, Manual.parseDate(" 2026-3-5 ")) }, { "2026-03-05" })
    eq({ select(2, Manual.parseDate("2028-02-29")) }, { "2028-02-29" })
    for _, bad in ipairs({ "2026-02-29", "2026-04-31", "2026-13-01", "5/3/2026", "", "soon" }) do eq(Manual.parseDate(bad), nil, bad) end
    eq(Manual.parseDate(nil), nil)
end)
test("ratings are whole stars from 0 to 5, and series numbers can have a comma", function()
    eq({ Manual.normaliseRating("4"), Manual.normaliseRating(""), Manual.normaliseRating(0) }, { 4, 0, 0 })
    for _, bad in ipairs({ 6, -1, 2.5, "x" }) do eq(Manual.normaliseRating(bad), nil) end
    eq({ Manual.normaliseSeriesIndex("2,5"), Manual.normaliseSeriesIndex(" 2.0 "), Manual.normaliseSeriesIndex(nil) }, { "2.5", "2", "" })
    eq(Manual.normaliseSeriesIndex("two"), nil)
end)
test("books are listed by the date they were read, per year", function()
    Manual.add(2026, { title = "March", date = "2026-03-05", rating = 5 })
    Manual.add(2026, { title = "May", date = "2026-05-01" })
    Manual.add(2025, { title = "Old", date = "2025-05-01" })
    eq(Manual.add(2026, { title = "" }), nil)
    local titles = {}
    for i, b in ipairs(Manual.list(2026)) do titles[i] = b.title end
    eq(titles, { "May", "March" })
    eq({ Manual.count(2026), Manual.count(2025), Manual.count(2024) }, { 2, 1, 0 })
end)
test("editing keeps what you didn't change, and deleting removes only that book", function()
    local march = Manual.list(2026)[2]
    ok(Manual.update(2026, march.id, { title = "", authors = "Kadare", rating = 9 }))
    local b = Manual.list(2026)[2]
    eq({ b.title, b.authors, b.rating, b.date }, { "March", "Kadare", 5, "2026-03-05" })
    ok(Manual.remove(2026, b.id))
    eq({ Manual.remove(2026, b.id), Manual.count(2026) }, { false, 1 })
end)

-- Chapters and progress --------------------------------------------------------------------
local Chapter = assert(loadfile(LIB .. "chapterinfo.lua"))()
test("finds the chapter a page is in, and how far through it is", function()
    local function at(page) local r = Chapter.computeChapterResult({ 1, 11, 21 }, false, 3, { 10, 10, 10 }, page); return { r.current, r.chapter_progress_ratio } end
    eq({ at(1), at(10), at(11), at(30) }, { { 1, 0.05 }, { 1, 0.95 }, { 2, 0.05 }, { 3, 0.95 } })
    eq(Chapter.computeChapterResult({ { page = 5 } }, true, 1, { 10 }, 2).current, 1)
end)
local Progress = assert(loadfile(LIB .. "bookprogress.lua"))()
test("book progress, with and without printed page numbers", function()
    local ui = { getCurrentPage = function() return 50 end, document = { getPageCount = function() return 200 end, hasHiddenFlows = function() return false end } }
    eq({ Progress.percent(ui), Progress.pagesLeft(ui) }, { 25, 150 })
    ui.pagemap = { wantsPageLabels = function() return true end, getCurrentPageLabel = function() return "x", 30, 40 end }
    eq({ Progress.percent(ui), Progress.counts(ui) }, { 75, 30, 40 })
    eq(Progress.percent({}), nil)
end)
