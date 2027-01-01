-- Reading speed: which pages count, and what is made of them.
local test, eq, ok = T.test, T.eq, T.ok
local saved -- the book's own file
T.stub("luasettings", { open = function() return saved end })
T.stub("lua-ljsqlite3/init", nil)
local WPM = dofile("src/wpmtracker.koplugin/main.lua")

-- A 100-page book open on page 1, with no lifetime database.
local function book(opts)
    opts = opts or {}
    G_reader_settings = T.settings(opts.settings)
    saved = opts.saved or T.settings()
    local w = WPM:new{ ui = {
        menu = { registerToMainMenu = function() end },
        document = { getPageCount = function() return 100 end },
        toc = {
            getTocTitleByPage = function(_, p) return p <= 50 and "One" or "Two" end,
            getChapterPagesLeft = function(_, p) return (p <= 50 and 50 or 100) - p end,
        },
    } }
    w.openLifetimeDB = function() end
    w.getStatsFilePath = function() return "x" end
    w.updateFooter = function() end
    w.registerDispatcherActions = function() end
    w:init()
    w:loadStats()
    w.words = 250
    return w
end
-- Reads the current page for some seconds, then turns to another.
local function turn(w, seconds, to)
    w.current_words = w.words
    T.now = T.now + seconds
    w:onPageUpdate(to)
end
local function start(opts, page)
    T.setTime("2026-03-05 21:00:00")
    local w = book(opts)
    w:onPageUpdate((page or 2) - 1)
    turn(w, 5, page or 2) -- the page the book opens on doesn't count
    return w
end
local function totals(w)
    local s = w:getFilteredStats()
    return { s.pages_logged, s.total_words, s.total_seconds }
end

test("pages read in a row are counted, but not the one the book opened on", function()
    local w = start()
    turn(w, 60, 3); turn(w, 60, 4)
    eq(totals(w), { 2, 500, 120 })
    eq(w:getMetrics().book.wpm_agg, 250)
end)
test("the page you jump to is not counted, as you may land mid-page", function()
    local w = start()
    turn(w, 60, 30); turn(w, 60, 31); turn(w, 60, 32)
    eq(totals(w), { 2, 500, 120 })
end)
test("skimmed and distracted pages are kept but left out of the averages", function()
    local w = start()
    turn(w, 60, 3); turn(w, 10, 4); turn(w, 170, 5); turn(w, 181, 6); turn(w, 60, 7)
    eq(totals(w), { 3, 750, 290 })
    local pages, skimmed, distracted = w:getAllPages()
    eq({ #pages, skimmed, distracted }, { 5, 1, 1 })
end)
test("the limits themselves still count", function()
    local w = book()
    eq(w:whyExcluded(40, 3, 800), nil)
    eq(w:whyExcluded(150, 180, 50), nil)
    eq(w:whyExcluded(40, 2, 800), "skimmed")
    eq(w:whyExcluded(40, 3, 801), "skimmed")
    eq(w:whyExcluded(150, 181, 50), "distracted")
    eq(w:whyExcluded(150, 180, 49), "distracted")
    eq(w:whyExcluded(0, 60, 0), "skimmed")
end)
test("reading a page again counts as re-reading, not as progress", function()
    local w = start()
    turn(w, 60, 3); turn(w, 60, 2); turn(w, 60, 3)
    eq(totals(w), { 2, 500, 120 })
    eq(w.stats.reread, { pages = 1, seconds = 60 })
end)
test("a page flipped past and returned to becomes one page with both times", function()
    local w = start()
    turn(w, 2, 3); turn(w, 60, 2)
    eq(#w:getAllPages(), 2)
    turn(w, 58, 3)
    eq(totals(w), { 2, 500, 120 })
    eq(#w:getAllPages(), 2)
end)
test("time asleep is not reading time", function()
    local w = start()
    T.now = T.now + 20; w:onSuspend()
    T.now = T.now + 3600; w:onResume()
    turn(w, 40, 3)
    eq(totals(w), { 1, 250, 60 })
end)
test("what was read is still there after closing the book", function()
    local w = start()
    turn(w, 60, 3); turn(w, 60, 4)
    w.current_words = 0
    w:onCloseDocument()
    local again = book{ saved = saved }
    eq(totals(again), { 2, 500, 120 })
    again:onPageUpdate(1); turn(again, 5, 2); turn(again, 60, 3)
    eq(again.stats.reread.pages, 1)
end)

local function withPages(list, settings)
    local w = book{ settings = settings }
    for i, p in ipairs(list) do
        w.stats.page_history[i] = { page = i, chapter = p.chapter or "One", words = p.words, seconds = 60, wpm = p.words, timestamp = p.at }
    end
    w:invalidateStatsCache()
    return w
end
test("averages, medians, chapters and times of day are worked out", function()
    T.setTime("2026-03-05 21:00:00")
    local w = withPages({
        { words = 100, at = "2026-03-04 08:00" }, { words = 200, at = "2026-03-04 11:59" },
        { words = 300, at = "2026-03-05 12:00", chapter = "Two" }, { words = 600, at = "2026-03-05 04:59", chapter = "Two" },
    })
    local m = w:getMetrics()
    eq({ m.book.n, m.book.wpm_agg, m.book.wpm_med, m.book.wpm_q25, m.book.wpm_q75 }, { 4, 300, 250, 150, 450 })
    eq({ m.today.n, m.chapters.One.wpm_agg, m.chapters.Two.wpm_agg }, { 2, 150, 450 })
    eq({ m.circadian.morning.n, m.circadian.afternoon.n, m.circadian.evening.n, m.circadian.night.n }, { 2, 1, 0, 1 })
    eq({ m.fastest.wpm, m.slowest.wpm, m.last.wpm, m.peak_circadian.id }, { 600, 100, 600, "night" })
end)
test("time left uses pages left, words a page and your speed", function()
    T.setTime("2026-03-05 21:00:00")
    local w = withPages({ { words = 200 }, { words = 200 } })
    w.current_page = 40
    w.getLifetimeStats = function() end
    local left = w:getTimeLeft(w:getMetrics())
    eq({ left.chap, left.book }, { 10 * 60, 60 * 60 })
end)
test("time left uses your speed at this time of day once there are five pages", function()
    T.setTime("2026-03-05 21:00:00")
    local pages = { { words = 400, at = "2026-03-05 08:00" } }
    for i = 1, 5 do pages[#pages + 1] = { words = 100, at = "2026-03-04 22:00" } end
    local w = withPages(pages)
    w.current_page = 40
    eq(w:getTimeLeft(w:getMetrics()).effective_wpm, 100)
end)
test("changing the cutoffs changes what counts, and can be undone", function()
    local w = withPages({ { words = 100 }, { words = 300 } })
    eq(totals(w)[1], 2)
    w:setCutoffs(3, 180, 200, 800)
    eq(totals(w)[1], 1)
    w:setCutoffs(3, 180, 50, 800)
    eq(totals(w)[1], 2)
    w:setCutoffs(10, 5, 500, 100) -- the wrong way round
    ok(w.max_page_seconds > w.min_page_seconds and w.max_wpm > w.min_wpm)
end)

-- Automatic cutoffs, with a pretend database of pages.
local function auto(pages)
    local w = book()
    w.openLifetimeDB = function()
        local i = 0
        return { close = function() end, prepare = function()
            return { close = function() end, step = function() i = i + 1; return pages[i] end }
        end }
    end
    w.stats = nil
    return w
end
test("automatic cutoffs need 30 pages, and turning them off brings yours back", function()
    local pages = {}
    for i = 1, 29 do pages[i] = { 200 + i, 60 + i } end
    local w = auto(pages)
    w:setCutoffs(3, 150, 60, 700)
    w:setAutoCutoffs(true)
    eq({ w.max_page_seconds, w.min_wpm, w.max_wpm }, { 150, 60, 700 })
    pages[30] = { 230, 90 }
    w = auto(pages)
    w:setCutoffs(3, 150, 60, 700)
    w:setAutoCutoffs(true)
    -- speeds 201-230: quartiles 208 and 223; times 61-90: quartiles 68 and 83
    eq({ w.min_page_seconds, w.max_page_seconds, w.min_wpm, w.max_wpm }, { 3, 110, 185, 250 })
    w:setAutoCutoffs(false)
    eq({ w.max_page_seconds, w.min_wpm, w.max_wpm }, { 150, 60, 700 })
end)
test("automatic cutoffs always leave out very slow pages", function()
    local pages = {}
    for i = 1, 40 do pages[i] = { i * 20, 60 } end
    local w = auto(pages)
    w:setAutoCutoffs(true)
    eq(w.min_wpm, 50)
end)
test("lifetime speed is split into fiction and non-fiction, by what Shelfmark said", function()
    local function bk(key, words, minutes) return { book_key = key, words = words, seconds = minutes * 60 } end
    local books = { bk("/a", 3000, 10), bk("/b", 9000, 50), bk("/c", 1000, 5), bk("/d", 500, 20) }
    local s = book{ settings = { shelfmark_kinds = { ["/a"] = "fiction", ["/b"] = "fiction", ["/c"] = "nonfiction" } } }:splitByKind(books)
    -- All the words over all the time, not the average of 300 and 180
    eq({ s.fiction.wpm_agg, s.fiction.books, s.fiction.seconds }, { 200, 2, 3600 })
    eq({ s.nonfiction.books, s.nonfiction.wpm_agg }, { 1, nil })
    eq(s.unsorted, 1)
end)
test("without Shelfmark there is no split", function()
    eq(book():splitByKind({}), nil)
    eq(book{ settings = { shelfmark_kinds = {} } }:splitByKind({}), nil)
end)
T.realTime()
