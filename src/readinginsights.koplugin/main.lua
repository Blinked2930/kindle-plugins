--[[
Reading Insights (plugin entry point)

This plugin adds two views, each implemented in its own file:

  insights_view.lua
    "Reading insights" - full-screen, scrollable reading-history popup
    (last week, streaks, yearly/monthly charts, all-time totals). Available
    everywhere (book view and file manager), via the Tools menu and via a
    general gesture/dispatcher action.

  book_stats_view.lua
    "Reading statistics: overview" - compact live overlay for the book
    currently open (chapter/book time left, progress, pace). Book-view only:
    it needs an open document, so it's only offered in the Tools menu while
    reading, and its gesture/dispatcher action only shows up for assignment
    under Reader gestures (not File manager gestures).

  book_info_view.lua
    "Book info" - small centered popup with the open book's cover (framed,
    rounded, with a shadow), title, author(s) and series. Book-view only,
    like the overlay above; also opened by tapping the "This book" header
    of that overlay.
]]--

local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local Device = require("device")
local Screen = Device.screen

local PluginUtil
do
    local src = debug.getinfo(1, "S").source
    local dir = src:match("^@(.*/)") or "./"
    local chunk, err = loadfile(dir .. "pluginutil.lua")
    if not chunk then
        error(("Reading Insights: failed to load pluginutil.lua: %s"):format(tostring(err)))
    end
    PluginUtil = chunk()
end
local loadModule = PluginUtil.load
local Prefs        = loadModule("lib/prefs.lua")
local StatsDb      = loadModule("lib/statsdb.lua")
local PopupUtil    = loadModule("lib/popuputil.lua")
local BookProgress = loadModule("lib/bookprogress.lua")
local ChapterInfo  = loadModule("lib/chapterinfo.lua")
local BookStatsData    = loadModule("lib/book_stats_data.lua",    { StatsDb = StatsDb })
local BookCalendarData = loadModule("lib/book_calendar_data.lua", { StatsDb = StatsDb })

local SCREENSAVER_TYPE_VALUE = "readinginsights"
local SCREENSAVER_LABEL_SETTING = "readinginsights_screensaver_label_mode"

local function readScreensaverLabelMode()
    return Prefs.read(SCREENSAVER_LABEL_SETTING, "none")
end

local function saveScreensaverLabelMode(mode)
    Prefs.save(SCREENSAVER_LABEL_SETTING, mode)
end

local DEV_BRANCH_SETTING          = "readinginsights_dev_branch"
local LAST_INSTALL_SOURCE_SETTING = "readinginsights_last_install_source"
local CHECK_UPDATES_SETTING       = "readinginsights_check_updates"

local function readDevBranch()
    return Prefs.read(DEV_BRANCH_SETTING, "")
end

local function saveDevBranch(branch)
    Prefs.save(DEV_BRANCH_SETTING, branch)
end

local function readLastInstallSource()
    return Prefs.read(LAST_INSTALL_SOURCE_SETTING, "release")
end

local function saveLastInstallSource(source)
    Prefs.save(LAST_INSTALL_SOURCE_SETTING, source)
end

local function readCheckUpdates()
    return Prefs.isTrue(CHECK_UPDATES_SETTING)
end

local function saveCheckUpdates(value)
    if value then
        Prefs.makeTrue(CHECK_UPDATES_SETTING)
    else
        Prefs.makeFalse(CHECK_UPDATES_SETTING)
    end
end

local function patchCoreScreensaver()
    local Screensaver = require("ui/screensaver")
    if Screensaver._readinginsights_patched then return end
    Screensaver._readinginsights_patched = true

    local orig_setup = Screensaver.setup
    Screensaver.setup = function(self, event, event_message)
        if event ~= nil then
            return orig_setup(self, event, event_message)
        end
        local real_type = G_reader_settings:readSetting("screensaver_type")
        if real_type ~= SCREENSAVER_TYPE_VALUE then
            return orig_setup(self, event, event_message)
        end
        G_reader_settings:saveSetting("screensaver_type", "disable")
        local ok, err = pcall(orig_setup, self, event, event_message)
        G_reader_settings:saveSetting("screensaver_type", real_type)
        if not ok then
            error(err)
        end
    end
end

local Locale = loadModule("lib/locale.lua", { PluginUtil = PluginUtil })
local _ = Locale._
local Colors = loadModule("lib/colors.lua", { Locale = Locale, PluginUtil = PluginUtil, Prefs = Prefs })
local Fonts  = loadModule("lib/fonts.lua",  { Locale = Locale, PluginUtil = PluginUtil, Prefs = Prefs })
local UI     = loadModule("lib/uikit.lua",  { Colors = Colors })

local ViewSettings  = loadModule("lib/insights_settings.lua", { Prefs = Prefs })
local InsightsCache = loadModule("lib/insights_cache.lua")

local Nav           = loadModule("lib/nav.lua", { Locale = Locale, VS = ViewSettings })

local ManualBooks   = loadModule("lib/manual_books.lua")
local Ratings       = loadModule("lib/ratings.lua")
local RatingDialog = loadModule("widgets/ratingdialog.lua", { Locale = Locale })
local ListWidget = loadModule("widgets/booklistwidget.lua",
    { Locale = Locale, Prefs = Prefs })

local ChapterBar = loadModule("widgets/chapterbarwidget.lua",
    { Colors = Colors, Fonts = Fonts, UI = UI })

local ProgressBar = loadModule("widgets/progressbarwidget.lua",
    { Colors = Colors })

local Donut = loadModule("widgets/donutwidget.lua",
    { Colors = Colors })

local SkimBar = loadModule("widgets/skimbarwidget.lua",
    { Colors = Colors })

local InsightsData = loadModule("lib/insights_data.lua",
    { Locale = Locale, StatsDb = StatsDb, Cache = InsightsCache, VS = ViewSettings,
      Manual = ManualBooks, Prefs = Prefs })

local Trend = loadModule("views/trend_view.lua",
    { Colors = Colors, Locale = Locale, VS = ViewSettings })
local Heatmap = loadModule("views/heatmap_view.lua", {
    Colors = Colors, Fonts = Fonts, Locale = Locale, VS = ViewSettings, UI = UI,
    Data = InsightsData, Cache = InsightsCache, Nav = Nav,
})
local BookList = loadModule("views/booklist_view.lua", {
    Colors = Colors, Locale = Locale, VS = ViewSettings, UI = UI,
    Data = InsightsData, Cache = InsightsCache,
    ListWidget = ListWidget, Manual = ManualBooks, Ratings = Ratings,
    RatingDialog = RatingDialog, BookStatsData = BookStatsData,
})

local RecordsData = loadModule("lib/records_data.lua", { StatsDb = StatsDb })

local Achievements = loadModule("lib/achievements.lua",
    { StatsDb = StatsDb, RecordsData = RecordsData, Data = InsightsData, Locale = Locale })
local AchievementsView = loadModule("views/achievements_view.lua",
    { Achievements = Achievements, Locale = Locale, ListWidget = ListWidget, Nav = Nav })

local StreakCalendar = loadModule("views/streak_calendar_view.lua", {
    Locale = Locale, Colors = Colors, Fonts = Fonts, UI = UI,
    Data = InsightsData, Prefs = Prefs, VS = ViewSettings,
    BookList = BookList, Nav = Nav,
})

local Records = loadModule("views/records_view.lua", {
    Locale = Locale, Colors = Colors, Fonts = Fonts, PopupUtil = PopupUtil,
    RecordsData = RecordsData, Nav = Nav,
})

local Insights = loadModule("views/insights_view.lua", {
    Locale = Locale, Colors = Colors, Fonts = Fonts,
    PopupUtil = PopupUtil, VS = ViewSettings, Cache = InsightsCache, UI = UI,
    Trend = Trend, Heatmap = Heatmap, BookList = BookList, Data = InsightsData,
    Manual = ManualBooks, Achievements = Achievements, AchievementsView = AchievementsView,
    Prefs = Prefs, Streak = StreakCalendar, Records = Records, Nav = Nav,
})
local BookCalendar = loadModule("views/book_calendar_view.lua", {
    Locale = Locale, Colors = Colors, Fonts = Fonts, Prefs = Prefs, VS = ViewSettings,
    BookProgress = BookProgress, UI = UI, CalendarData = BookCalendarData, Nav = Nav,
})
local StatsPopup = loadModule("views/book_stats_view.lua", {
    Locale = Locale, Colors = Colors, Fonts = Fonts, Prefs = Prefs,
    BookProgress = BookProgress, BookCalendar = BookCalendar,
    ChapterInfo = ChapterInfo, ChapterBar = ChapterBar, ProgressBar = ProgressBar,
    Donut = Donut, SkimBar = SkimBar, UI = UI,
    BookStatsData = BookStatsData, VS = ViewSettings, Nav = Nav,
})
local BookInfoData = loadModule("lib/bookinfo_data.lua",
    { Locale = Locale, BookStatsData = BookStatsData })
local CoverFrame   = loadModule("widgets/coverframe.lua")
local BookInfo = loadModule("views/book_info_view.lua", {
    Locale = Locale, Colors = Colors, Fonts = Fonts, VS = ViewSettings,
    Data = BookInfoData, CoverFrame = CoverFrame,
    Ratings = Ratings, RatingDialog = RatingDialog, Nav = Nav,
})
BookList.bindBookInfo(BookInfo)
local Updater = loadModule("lib/updater.lua", { Locale = Locale })
local About   = loadModule("views/about.lua",
    { Locale = Locale, Updater = Updater, PopupUtil = PopupUtil })
local Menu    = loadModule("lib/menu.lua", { Locale = Locale })

local ReadingInsights = WidgetContainer:extend{
    name = "readinginsights",
    is_doc_only = false,
    nav = Nav, -- wpmtracker.koplugin puts the page switcher on its own pages
}

function ReadingInsights:onDispatcherRegisterActions()
    Dispatcher:registerAction("reading_insights_popup", {
        category = "none",
        event    = "ShowReadingInsightsPopup",
        title    = _("Reading insights: all time statistics"),
        general  = true,
    })
    Dispatcher:registerAction("reading_stats_popup", {
        category = "none",
        event    = "ShowReadingStatsPopup",
        title    = _("Reading insights: current book progress"),
        reader   = true,
    })
    Dispatcher:registerAction("reading_calendar_popup", {
        category = "none",
        event    = "ShowBookCalendarPopup",
        title    = _("Reading insights: book progress calendar"),
        reader   = true,
    })
    Dispatcher:registerAction("reading_book_info_popup", {
        category = "none",
        event    = "ShowBookInfoPopup",
        title    = _("Reading insights: book info"),
        reader   = true,
    })
    Dispatcher:registerAction("reading_records_popup", {
        category = "none",
        event    = "ShowReadingRecordsPopup",
        title    = _("Reading insights: records"),
        general  = true,
    })
    Dispatcher:registerAction("reading_achievements_popup", {
        category = "none",
        event    = "ShowReadingAchievements",
        title    = _("Reading insights: achievements"),
        general  = true,
    })
    Dispatcher:registerAction("reading_streak_popup", {
        category = "none",
        event    = "ShowReadingStreakPopup",
        title    = _("Reading insights: reading streak"),
        general  = true,
    })
    Dispatcher:registerAction("reading_heatmap_popup", {
        category = "none",
        event    = "ShowReadingHeatmapPopup",
        title    = _("Reading insights: reading heatmap"),
        general  = true,
    })
end

local function patchScreensaverMenuBuilder()
    if _G._readinginsights_dofile_patched then return end
    _G._readinginsights_dofile_patched = true

    local orig_dofile = dofile
    _G.dofile = function(path, ...)
        local result = orig_dofile(path, ...)
        if type(path) == "string" and path:match("ui/elements/screensaver_menu%.lua$")
                and type(result) == "table" then
            local our_entry = {
                text = _("Reading insights"),
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    return G_reader_settings:readSetting("screensaver_type") == SCREENSAVER_TYPE_VALUE
                end,
                callback = function()
                    G_reader_settings:saveSetting("screensaver_type", SCREENSAVER_TYPE_VALUE)
                end,
            }

            local inserted = false
            for _, entry in ipairs(result) do
                if type(entry) == "table" and type(entry.sub_item_table) == "table" then
                    local items = entry.sub_item_table
                    local insert_at = nil
                    for i, item in ipairs(items) do
                        if type(item) == "table" and item.radio then
                            if item.separator then
                                insert_at = i
                                break
                            end
                        elseif insert_at == nil and i > 1 then
                            insert_at = i
                            break
                        end
                    end
                    if insert_at then
                        table.insert(items, insert_at, our_entry)
                        inserted = true
                        break
                    end
                end
            end

            if not inserted then
                table.insert(result, our_entry)
            end
        end
        return result
    end
end

function ReadingInsights:init()
    Nav.host = self
    if not _G._readinginsights_legacy_cleaned then
        _G._readinginsights_legacy_cleaned = true
        Updater.cleanupLegacyFiles()
    end

    patchCoreScreensaver()
    patchScreensaverMenuBuilder()

    -- Hook setUpdateItemTable so that after ALL plugins finish adding their
    -- items to menu tabs, the built-in "statistics" entry is stripped out
    -- (its views remain accessible under Classic statistics inside Reading insights).
    if self.ui and self.ui.menu and self.ui.menu.setUpdateItemTable
            and not self.ui.menu._readinginsights_menu_hooked then
        self.ui.menu._readinginsights_menu_hooked = true
        local orig_setUpdateItemTable = self.ui.menu.setUpdateItemTable
        self.ui.menu.setUpdateItemTable = function(menu_self, ...)
            orig_setUpdateItemTable(menu_self, ...)
            if menu_self.tab_item_table then
                for _, tab in ipairs(menu_self.tab_item_table) do
                    if type(tab) == "table" then
                        for i = #tab, 1, -1 do
                            if tab[i] and tab[i].id == "statistics" then
                                table.remove(tab, i)
                            end
                        end
                    end
                end
            end
        end
    end

    self.ui.menu:registerToMainMenu(self)
    self:onDispatcherRegisterActions()
    self:backgroundUpdateCheck()

    UIManager:scheduleIn(1, function()
        local function forceFirst(module_path_new, module_path_old)
            local ok_new, order_module = pcall(require, module_path_new)
            if not ok_new then
                local ok_old, res_old = pcall(require, module_path_old)
                if ok_old then order_module = res_old end
            end
            if order_module then
                if order_module.insertSorted then
                    order_module.insertSorted("tools", "reading_insights_popup", 1)
                elseif order_module.tools then
                    for i, v in ipairs(order_module.tools) do
                        if v == "reading_insights_popup" then
                            table.remove(order_module.tools, i)
                            break
                        end
                    end
                    table.insert(order_module.tools, 1, "reading_insights_popup")
                end
            end
        end

        forceFirst("ui/elements/reader_menu_order", "apps/reader/modules/readermenuorder")
        forceFirst("ui/elements/filemanager_menu_order", "apps/filemanager/modules/filemanagermenuorder")
    end)
end

function ReadingInsights:sendEvent(event_name)
    if self.ui then
        self.ui:handleEvent(Event:new(event_name))
    end
end

function ReadingInsights:_hasOpenDocument()
    return self.ui ~= nil and self.ui.document ~= nil
end

function ReadingInsights:_screensaverShouldShow()
    return G_reader_settings:readSetting("screensaver_type") == SCREENSAVER_TYPE_VALUE
end

function ReadingInsights:onSuspend()
    if not self:_screensaverShouldShow() then return end
    if self._screensaver_widget then return end
    if Device:hasEinkScreen() then
        Screen:clear()
        Screen:refreshFull(0, 0, Screen:getWidth(), Screen:getHeight())
    end
    local label_mode = readScreensaverLabelMode()
    local screensaver_label = (label_mode == "text") and _("sleeping…") or nil
    local popup = Insights.Popup:new{
        ui = self.ui,
        readonly = true,
        screensaver_label = screensaver_label,
    }
    local orig_on_close_widget = popup.onCloseWidget
    popup.onCloseWidget = function(popup_self, ...)
        if orig_on_close_widget then orig_on_close_widget(popup_self, ...) end
        if self._screensaver_widget == popup_self then
            self._screensaver_widget = nil
        end
    end
    self._screensaver_widget = popup
    UIManager:show(popup, "full")
end

function ReadingInsights:onResume()
    if self._screensaver_widget then
        UIManager:close(self._screensaver_widget)
        self._screensaver_widget = nil
    end
    self:backgroundUpdateCheck()
end

function ReadingInsights:checkForUpdates()
    local branch = readDevBranch()
    if branch ~= "" then
        Updater.installBranch(branch, function()
            saveLastInstallSource("branch:" .. branch)
        end)
    else
        Updater.check(function()
            saveLastInstallSource("release")
        end)
    end
end

function ReadingInsights:editDevBranch(touchmenu_instance)
    local InputDialog = require("ui/widget/inputdialog")
    local dlg
    dlg = InputDialog:new{
        title       = _("Development branch"),
        input       = readDevBranch(),
        input_hint  = _("Branch name (leave empty for stable)"),
        buttons = {{
            {
                text     = _("Cancel"),
                id       = "close",
                callback = function() UIManager:close(dlg) end,
            },
            {
                text             = _("Save"),
                is_enter_default = true,
                callback         = function()
                    local raw = dlg:getInputText() or ""
                    local trimmed = raw:gsub("^%s+", ""):gsub("%s+$", "")
                    saveDevBranch(trimmed)
                    UIManager:close(dlg)
                    if touchmenu_instance and touchmenu_instance.updateItems then
                        touchmenu_instance:updateItems()
                    end
                end,
            },
        }},
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

function ReadingInsights:resetToStableRelease()
    local ConfirmBox = require("ui/widget/confirmbox")
    UIManager:show(ConfirmBox:new{
        text = _("This will clear the development branch setting and install the latest stable release of Reading insights, then restart KOReader. Continue?"),
        ok_text = _("Reset"),
        ok_callback = function()
            saveDevBranch("")
            Updater.installLatestStable(function()
                saveLastInstallSource("release")
            end)
        end,
    })
end

-- This is a modified copy: installing an original release over it would remove
-- the reading speed pages. Updates come from pluginupdater.koplugin instead.
local BUILT_IN_UPDATES = false

function ReadingInsights:backgroundUpdateCheck()
    if not BUILT_IN_UPDATES or not readCheckUpdates() then return end
    Updater.checkBackground(function(ver)
        local Notification = require("ui/widget/notification")
        Notification:notify(_("Reading insights update available: v") .. ver,
            Notification.SOURCE_ALWAYS_SHOW)
    end)
end

function ReadingInsights:_updateSubItems()
    local outer = self
    return {
        {
            text         = _("Notify on wake when update available"),
            checked_func = function() return readCheckUpdates() end,
            callback     = function()
                saveCheckUpdates(not readCheckUpdates())
            end,
        },
        {
            text_func = function()
                local current   = Updater.getInstalledVersion()
                local available = Updater.getAvailableUpdate()
                local source    = readLastInstallSource()
                local source_suffix = ""
                local branch_inner  = ""
                if source ~= "release" then
                    local branch = source:match("^branch:(.+)$") or source
                    source_suffix = " (branch: " .. branch .. ")"
                    branch_inner  = ", branch: " .. branch
                end
                if available then
                    return _("Update available") .. ": v" .. current .. source_suffix
                        .. " \xE2\x86\x92 v" .. available
                end
                return _("Check for updates") .. " (v" .. current .. branch_inner .. ")"
            end,
            keep_menu_open = true,
            callback = function() outer:checkForUpdates() end,
        },
        {
            text = _("Developer updates"),
            sub_item_table = {
                {
                    text_func = function()
                        local b = readDevBranch()
                        if b == "" then return _("Development branch") end
                        return _("Development branch") .. ": " .. b
                    end,
                    keep_menu_open = true,
                    callback = function(touchmenu_instance)
                        outer:editDevBranch(touchmenu_instance)
                    end,
                },
                {
                    text_func = function()
                        local b = readDevBranch()
                        if b == "" then return _("Check for updates") end
                        return _("Install branch") .. ": " .. b
                    end,
                    keep_menu_open = true,
                    callback = function() outer:checkForUpdates() end,
                },
                {
                    text           = _("Reset to latest stable release"),
                    keep_menu_open = true,
                    callback       = function() outer:resetToStableRelease() end,
                },
                {
                    text_func = function()
                        local current = Updater.getInstalledVersion()
                        local source  = readLastInstallSource()
                        if source == "release" then
                            return _("Installed: v") .. current .. " (release)"
                        end
                        local branch = source:match("^branch:(.+)$") or source
                        return _("Installed: v") .. current .. " (branch: " .. branch .. ")"
                    end,
                    enabled_func   = function() return false end,
                    keep_menu_open = true,
                },
            },
        },
    }
end

function ReadingInsights:onShowReadingInsightsPopup()
    local popup = Insights.Popup:new{ ui = self.ui }
    UIManager:show(popup)
    return true
end

function ReadingInsights:deletePluginSettings()
    local DataStorage = require("datastorage")
    local settings_dir = DataStorage:getSettingsDir()
    for _idx, name in ipairs({
        "reading_insights_manual_books.lua",
        "reading_insights_cache.lua",
        "reading_insights_achievements.lua",
        "readinginsights_records_cache.lua",
    }) do
        os.remove(settings_dir .. "/" .. name)
        os.remove(settings_dir .. "/" .. name .. ".old")
    end

    pcall(require("ffi/util").purgeDir, settings_dir .. "/readinginsights_cache")

    if G_reader_settings and G_reader_settings.delSetting then
        local to_delete = {}
        for key in pairs(G_reader_settings.data or {}) do
            if type(key) == "string"
               and (key:find("^reading_insights") or key:find("^readinginsights")) then
                to_delete[#to_delete + 1] = key
            end
        end
        for _idx, key in ipairs(to_delete) do
            G_reader_settings:delSetting(key)
        end

        if G_reader_settings:readSetting("screensaver_type") == SCREENSAVER_TYPE_VALUE then
            G_reader_settings:saveSetting("screensaver_type", "disable")
        end
    end
end

function ReadingInsights:onShowReadingRecordsPopup()
    local popup = Records.Popup:new{ ui = self.ui }
    UIManager:show(popup)
    return true
end

function ReadingInsights:onShowReadingStreakPopup()
    Insights.showStreaks()
    return true
end

local function heatmapGetDailyReadingDataForRange(_self, start_t, end_t, shared_conn)
    local year_start = tonumber(os.date("%Y", start_t))
    local year_end   = tonumber(os.date("%Y", end_t))
    local start_str  = os.date("%Y-%m-%d", start_t)
    local end_str    = os.date("%Y-%m-%d", end_t)

    local merged = {}
    for year = year_start, year_end do
        local year_map = InsightsData.getDailyReadingData(year, shared_conn)
        for dstr, seconds in pairs(year_map) do
            if dstr >= start_str and dstr <= end_str then
                merged[dstr] = seconds
            end
        end
    end
    return merged
end

function ReadingInsights:onShowReadingHeatmapPopup()
    local start_t, end_t = Heatmap.getHeatmapPeriodRange(0)
    local key = os.date("%Y-%m-%d", start_t) .. ".." .. os.date("%Y-%m-%d", end_t)
    local cache_hit = InsightsCache.ENABLE_CACHE
        and InsightsCache._stale_daily_map[key] and InsightsCache._stale_weekday_hour_map[key]

    local popup_self = { getDailyReadingDataForRange = heatmapGetDailyReadingDataForRange }

    if cache_hit then
        UIManager:show(Heatmap.Popup:new{ popup_self = popup_self, periods_back = 0 })
        return true
    end

    local msg = InfoMessage:new{ text = _("Loading data…") }
    UIManager:show(msg)
    UIManager:scheduleIn(0.1, function()
        UIManager:show(Heatmap.Popup:new{ popup_self = popup_self, periods_back = 0 })
        UIManager:close(msg)
    end)
    return true
end

function ReadingInsights:onShowReadingAchievements()
    local closed = false
    local widget = AchievementsView.show(function() closed = true end)
    if Achievements then
        UIManager:scheduleIn(0.1, function()
            local ok, changed = pcall(Achievements.refreshIfChanged, ViewSettings.Opt.readAchievementRefresh())
            if ok and changed and not closed then
                UIManager:close(widget)
                AchievementsView.show()
            end
        end)
    end
    return true
end

function ReadingInsights:onShowReadingStatsPopup()
    if not self:_hasOpenDocument() then return true end
    local popup = StatsPopup:new{ ui = self.ui }
    UIManager:show(popup)
    return true
end

function ReadingInsights:onShowBookInfoPopup(on_close)
    if not self:_hasOpenDocument() then return true end
    UIManager:show(BookInfo:new{
        ui       = self.ui,
        on_close = type(on_close) == "function" and on_close or nil,
    })
    return true
end

function ReadingInsights:onShowBookCalendarPopup()
    if not self:_hasOpenDocument() then return true end
    local stats = StatsPopup.gatherStats{ ui = self.ui }
    BookCalendar.show{
        ui                = self.ui,
        book_id           = stats.book_id,
        total_pages       = stats.total_pages_for_calendar,
        finish_timestamp  = stats.finish_timestamp,
        started_timestamp = stats.started_timestamp,
    }
    return true
end

function ReadingInsights:_menuDeps()
    return {
        BookCalendar                = BookCalendar,
        About                       = About,
        Colors                      = Colors,
        Fonts                       = Fonts,
        Locale                      = Locale,
        ViewSettings                = ViewSettings,
        ChapterBar                  = ChapterBar,
        ProgressBar                 = ProgressBar,
        SkimBar                     = SkimBar,
        SCREENSAVER_TYPE_VALUE      = SCREENSAVER_TYPE_VALUE,
        patchScreensaverMenuBuilder = patchScreensaverMenuBuilder,
        readScreensaverLabelMode    = readScreensaverLabelMode,
        saveScreensaverLabelMode    = saveScreensaverLabelMode,
    }
end

function ReadingInsights:addToMainMenu(menu_items)
    menu_items.statistics = nil
    menu_items.reading_insights_popup = Menu.build(self, self:_menuDeps())
end

return ReadingInsights