--[[
Reading Insights - the Tools menu.

Builds the whole *Tools > Reading insights* entry: the "show popup" actions,
WPM graphs & book WPM summaries (delegated to wpmtracker.koplugin), Classic
Statistics views (delegated to KOReader's core statistics plugin), the
Settings submenu, Advanced settings, Updates, and About.
]]--

local UIManager = require("ui/uimanager")

local deps = ...
local Locale = deps.Locale
local _ = Locale._

local M = {}

function M.build(self, deps)
    local popup_entries = {
        { key = "insights",      label = _("Reading insights"),
          text = _("Show Reading insights"),
          open = function() self:onShowReadingInsightsPopup() end },
        { key = "streak",        label = _("Reading streak"),
          text = _("Show Reading streak"),
          open = function() self:onShowReadingStreakPopup() end },
        { key = "heatmap",       label = _("Reading heatmap"),
          text = _("Show Reading heatmap"),
          open = function() self:onShowReadingHeatmapPopup() end },
        { key = "records",       label = _("Records"),
          text = _("Show Records"),
          open = function() self:onShowReadingRecordsPopup() end },
        { key = "achievements",  label = _("Achievements"),
          text = _("Show Achievements"),
          open = function() self:onShowReadingAchievements() end },
        { key = "book_progress", label = _("Book progress"), book = true,
          text = _("Show Book progress"),
          open = function() self:onShowReadingStatsPopup() end },
        { key = "book_info",     label = _("Book info"), book = true,
          text = _("Show Book info"),
          open = function() self:onShowBookInfoPopup() end },
        { key = "book_calendar", label = _("Book progress calendar"), book = true,
          text = _("Show Book progress calendar"),
          open = function() self:onShowBookCalendarPopup() end },
    }

    -- The menu stays open underneath, so closing a page comes back to this list.
    local function buildPopupEntries()
        local items = {}
        local has_open_document = self:_hasOpenDocument()
        for _idx, e in ipairs(popup_entries) do
            if deps.ViewSettings.Opt.readMenuItem(e.key)
                and (has_open_document or not e.book) then
                table.insert(items, {
                    text = e.text,
                    keep_menu_open = true,
                    callback = e.open,
                })
            end
        end

        -- Reading speed (data and pages come from wpmtracker.koplugin)
        local wpm = self.ui.wpmtracker
        if wpm and #items > 0 then items[#items].separator = true end
        if wpm and has_open_document then
            table.insert(items, {
                text_func = function()
                    local book_wpm = wpm.getBookWPM and wpm:getBookWPM()
                    if book_wpm then
                        return _("Show Reading speed graph (WPM)") .. ": " .. book_wpm
                    end
                    return _("Show Reading speed graph (WPM)")
                end,
                keep_menu_open = true,
                callback = function()
                    self:sendEvent("ShowWPMGraph")
                end,
            })
            table.insert(items, {
                text = _("Show Book & chapter WPM"),
                keep_menu_open = true,
                callback = function()
                    self:sendEvent("ShowWPMSummary")
                end,
            })
            if wpm.getStatRows then
                table.insert(items, {
                    text = _("All reading speed stats"),
                    enabled_func = function() return wpm:hasBookStats() end,
                    sub_item_table_func = function()
                        local rows = {}
                        for _idx, row in ipairs(wpm:getStatRows()) do
                            table.insert(rows, {
                                text = row.title .. ": " .. row.value,
                                separator = row.separator,
                                keep_menu_open = true,
                                callback = function() end,
                            })
                        end
                        return rows
                    end,
                })
            end
            table.insert(items, {
                text = _("Show Page-by-page WPM log"),
                keep_menu_open = true,
                callback = function()
                    self:sendEvent("ShowWPMPageLog")
                end,
            })
        end
        if wpm then
            table.insert(items, {
                text = _("Show Reading speed for all books"),
                keep_menu_open = true,
                callback = function()
                    self:sendEvent("ShowWPMLifetime")
                end,
            })
        end
        if wpm and has_open_document then
            table.insert(items, {
                text = _("Export WPM log to CSV"),
                keep_menu_open = true,
                callback = function()
                    self:sendEvent("ExportWPMCSV")
                end,
            })
        end
        if self.ui.groupsync and has_open_document then
            table.insert(items, {
                text = _("Show Reading group"),
                keep_menu_open = true,
                callback = function()
                    self:sendEvent("ShowReadingGroup")
                end,
            })
        end

        -- Separator after the "open a popup" entries, before the submenus below.
        if #items > 0 then items[#items].separator = true end
        return items
    end

    -- Everything below the popup entries (Classic Statistics, Settings, Updates, About).
    local sub_item_table = {}

    -- Bridge to KOReader's built-in Reading Statistics views
    table.insert(sub_item_table, {
        text = _("Classic statistics"),
        separator = true,
        sub_item_table = {
            {
                text = _("Current book (classic)"),
                enabled_func = function() return self:_hasOpenDocument() end,
                keep_menu_open = true,
                callback = function()
                    self:sendEvent("ShowBookStats")
                end,
            },
            {
                text = _("Reading progress (last 7 days)"),
                keep_menu_open = true,
                callback = function()
                    self:sendEvent("ShowReaderProgress")
                end,
            },
            {
                text = _("Time range"),
                keep_menu_open = true,
                callback = function()
                    self:sendEvent("ShowTimeRange")
                end,
            },
            {
                text = _("Calendar view"),
                keep_menu_open = true,
                callback = function()
                    self:sendEvent("ShowCalendarView")
                end,
            },
            {
                text = _("Today's timeline"),
                separator = true,
                keep_menu_open = true,
                callback = function()
                    self:sendEvent("ShowCalendarDayView")
                end,
            },
            {
                text = _("Synchronize database now"),
                callback = function()
                    self:sendEvent("SyncBookStats")
                end,
            },
        },
    })

    local settings_sub_item_table = {}

    table.insert(settings_sub_item_table, {
        text_func = function()
            local label_mode = deps.readScreensaverLabelMode()
            return _("Sleep-screen indicator") .. ": " ..
                ((label_mode == "text") and _("\"(sleeping…)\" after the title") or _("None"))
        end,
        keep_menu_open = true,
        separator = true,
        sub_item_table = {
            {
                text = _("None"),
                keep_menu_open = true,
                radio = true,
                checked_func = function() return deps.readScreensaverLabelMode() == "none" end,
                callback = function() deps.saveScreensaverLabelMode("none") end,
            },
            {
                text = _("\"(sleeping…)\" after the title"),
                keep_menu_open = true,
                radio = true,
                checked_func = function() return deps.readScreensaverLabelMode() == "text" end,
                callback = function() deps.saveScreensaverLabelMode("text") end,
            },
        },
    })

    table.insert(settings_sub_item_table, {
        text = _("Full-screen refresh on open/close"),
        keep_menu_open = true,
        separator = true,
        checked_func = function()
            return deps.ViewSettings.readFullRefreshSetting()
        end,
        callback = function()
            deps.ViewSettings.saveFullRefreshSetting(not deps.ViewSettings.readFullRefreshSetting())
        end,
    })

    local function withSeparator(entry)
        entry.separator = true
        return entry
    end

    local function buildBarHeightMenuEntry(text, read_fn, save_fn, default_value, value_min, value_max, enabled_func)
        return {
            text_func = function()
                return text .. ": " .. tostring(read_fn())
            end,
            enabled_func = enabled_func,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local SpinWidget = require("ui/widget/spinwidget")
                UIManager:show(SpinWidget:new{
                    title_text    = text,
                    value         = read_fn(),
                    value_min     = value_min,
                    value_max     = value_max,
                    value_step    = 1,
                    value_hold_step = 5,
                    default_value = default_value,
                    ok_text       = _("Set"),
                    callback      = function(spin)
                        save_fn(spin.value)
                        if touchmenu_instance then
                            touchmenu_instance:updateItems()
                        end
                    end,
                })
            end,
        }
    end

    table.insert(settings_sub_item_table, {
        text = _("Colors"),
        keep_menu_open = true,
        sub_item_table = deps.Colors.buildMenu(),
    })

    table.insert(settings_sub_item_table, {
        text = _("Fonts"),
        keep_menu_open = true,
        separator = true,
        sub_item_table = deps.Fonts.buildMenu(),
    })

    local advanced_settings_sub_item_table = {}

    local menu_items_sub_item_table = {}
    for _idx, e in ipairs(popup_entries) do
        table.insert(menu_items_sub_item_table, {
            text = e.label,
            keep_menu_open = true,
            checked_func = function()
                return deps.ViewSettings.Opt.readMenuItem(e.key)
            end,
            callback = function()
                deps.ViewSettings.Opt.saveMenuItem(e.key, not deps.ViewSettings.Opt.readMenuItem(e.key))
            end,
        })
    end
    table.insert(advanced_settings_sub_item_table, {
        text = _("Menu items"),
        help_text = _("Tick the popups that should be listed under Tools > Reading insights. The book popups only appear while a book is open."),
        keep_menu_open = true,
        separator = true,
        sub_item_table = menu_items_sub_item_table,
    })

    table.insert(advanced_settings_sub_item_table, {
        text = _("Bar chart height"),
        keep_menu_open = true,
        sub_item_table = {
            {
                text = _("Automatic") .. " (" .. _("Reading insights") .. ")",
                help_text = _("Sizes the Reading insights bar charts so the page fits the screen without a scroll bar."),
                keep_menu_open = true,
                checked_func = function() return deps.ViewSettings.Opt.readBarHeightAuto() end,
                callback = function(touchmenu_instance)
                    deps.ViewSettings.Opt.saveBarHeightAuto(not deps.ViewSettings.Opt.readBarHeightAuto())
                    if touchmenu_instance then touchmenu_instance:updateItems() end
                end,
            },
            buildBarHeightMenuEntry(
                _("Reading insights") .. ": " .. _("Last 7 days"),
                deps.ViewSettings.readWeeklyBarHeightSetting,
                deps.ViewSettings.saveWeeklyBarHeightSetting,
                deps.ViewSettings.DEFAULT_WEEKLY_BAR_HEIGHT,
                10, 200,
                function() return not deps.ViewSettings.Opt.readBarHeightAuto() end
            ),
            withSeparator(buildBarHeightMenuEntry(
                _("Reading insights") .. ": " .. _("Months"),
                deps.ViewSettings.readMonthlyBarHeightSetting,
                deps.ViewSettings.saveMonthlyBarHeightSetting,
                deps.ViewSettings.DEFAULT_MONTHLY_BAR_HEIGHT,
                10, 200,
                function() return not deps.ViewSettings.Opt.readBarHeightAuto() end
            )),
            buildBarHeightMenuEntry(
                _("Book progress") .. ": " .. _("Chapters"),
                deps.ChapterBar.readHeightSetting,
                deps.ChapterBar.saveHeightSetting,
                deps.ChapterBar.DEFAULT_HEIGHT,
                10, 200
            ),
            buildBarHeightMenuEntry(
                _("Book progress") .. ": " .. _("Skim bar"),
                deps.SkimBar.readHeightSetting,
                deps.SkimBar.saveHeightSetting,
                deps.SkimBar.DEFAULT_HEIGHT,
                deps.SkimBar.MIN_HEIGHT, deps.SkimBar.MAX_HEIGHT
            ),
        },
    })

    table.insert(advanced_settings_sub_item_table, {
        text         = _("Show long durations (24h+) as days"),
        separator    = true,
        keep_menu_open = true,
        checked_func = function() return deps.Locale.readDurationDaysSetting() end,
        callback     = function()
            deps.Locale.saveDurationDaysSetting(not deps.Locale.readDurationDaysSetting())
        end,
    })

    local date_time_sub_item_table = {}

    table.insert(date_time_sub_item_table, {
        text_func = function()
            local fmt = deps.ViewSettings.readHeatmapHourFormatSetting() == "12"
                and _("12-hour (AM/PM)")
                or  _("24-hour")
            return _("Time format") .. ": " .. fmt
        end,
        keep_menu_open = true,
        sub_item_table = {
            {
                text = _("24-hour"),
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    return deps.ViewSettings.readHeatmapHourFormatSetting() == "24"
                end,
                callback = function() deps.ViewSettings.saveHeatmapHourFormatSetting("24") end,
            },
            {
                text = _("12-hour (AM/PM)"),
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    return deps.ViewSettings.readHeatmapHourFormatSetting() == "12"
                end,
                callback = function() deps.ViewSettings.saveHeatmapHourFormatSetting("12") end,
            },
        },
    })

    table.insert(date_time_sub_item_table, {
        text_func = function()
            local start_day = deps.ViewSettings.readWeekStartSetting() == "sunday"
                and _("Sunday")
                or  _("Monday")
            return _("First day of week") .. ": " .. start_day
        end,
        keep_menu_open = true,
        sub_item_table = {
            {
                text = _("Monday"),
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    return deps.ViewSettings.readWeekStartSetting() == "monday"
                end,
                callback = function() deps.ViewSettings.saveWeekStartSetting("monday") end,
            },
            {
                text = _("Sunday"),
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    return deps.ViewSettings.readWeekStartSetting() == "sunday"
                end,
                callback = function() deps.ViewSettings.saveWeekStartSetting("sunday") end,
            },
        },
    })

    table.insert(date_time_sub_item_table, {
        text = _("Show week numbers"),
        help_text = _("Add a \"Week\" column with each row's week number to the reading streak and Book progress calendars."),
        keep_menu_open = true,
        checked_func = function() return deps.ViewSettings.readShowWeekNumbers() end,
        callback = function()
            deps.ViewSettings.saveShowWeekNumbers(not deps.ViewSettings.readShowWeekNumbers())
        end,
    })

    local insights_popup_sub_item_table = {}

    do
        local Opt = deps.ViewSettings.Opt
        table.insert(insights_popup_sub_item_table, {
            text = _("Daily / weekly goal"),
            help_text = _("Show the daily and weekly reading time goals above \"Last 7 days\". Long press the section to set the goals."),
            keep_menu_open = true,
            checked_func = function() return deps.ViewSettings.readShowTimeGoals() end,
            callback = function()
                deps.ViewSettings.saveShowTimeGoals(not deps.ViewSettings.readShowTimeGoals())
            end,
        })
        table.insert(insights_popup_sub_item_table, {
            text = _("Reading goal"),
            keep_menu_open = true,
            checked_func = function() return Opt.readShowReadingGoal() end,
            callback = function() Opt.saveShowReadingGoal(not Opt.readShowReadingGoal()) end,
        })
        table.insert(insights_popup_sub_item_table, {
            text = _("Achievements"),
            keep_menu_open = true,
            separator = true,
            checked_func = function() return Opt.readShowAchievements() end,
            callback = function() Opt.saveShowAchievements(not Opt.readShowAchievements()) end,
        })
    end

    table.insert(insights_popup_sub_item_table, {
        text = _("Hamburger menu"),
        help_text = _("Show the hamburger menu (top left of the title bar) with quick access to the streak, heatmap, records and achievements popups."),
        keep_menu_open = true,
        checked_func = function() return deps.ViewSettings.Opt.readShowHamburgerMenu() end,
        callback = function()
            deps.ViewSettings.Opt.saveShowHamburgerMenu(not deps.ViewSettings.Opt.readShowHamburgerMenu())
        end,
    })

    table.insert(insights_popup_sub_item_table, {
        text_func = function()
            local months = deps.ViewSettings.readHeatmapMonthsSetting()
            local label
            if months == 3 then label = _("3 months")
            elseif months == 6 then label = _("6 months")
            elseif months == 12 then label = _("12 months")
            else label = _("4 months") end
            return _("Reading heatmap range") .. ": " .. label
        end,
        keep_menu_open = true,
        sub_item_table = {
            {
                text = _("3 months"),
                keep_menu_open = true,
                radio = true,
                checked_func = function() return deps.ViewSettings.readHeatmapMonthsSetting() == 3 end,
                callback = function() deps.ViewSettings.saveHeatmapMonthsSetting(3) end,
            },
            {
                text = _("4 months"),
                keep_menu_open = true,
                radio = true,
                checked_func = function() return deps.ViewSettings.readHeatmapMonthsSetting() == 4 end,
                callback = function() deps.ViewSettings.saveHeatmapMonthsSetting(4) end,
            },
            {
                text = _("6 months"),
                keep_menu_open = true,
                radio = true,
                checked_func = function() return deps.ViewSettings.readHeatmapMonthsSetting() == 6 end,
                callback = function() deps.ViewSettings.saveHeatmapMonthsSetting(6) end,
            },
            {
                text = _("12 months"),
                keep_menu_open = true,
                radio = true,
                checked_func = function() return deps.ViewSettings.readHeatmapMonthsSetting() == 12 end,
                callback = function() deps.ViewSettings.saveHeatmapMonthsSetting(12) end,
            },
        },
    })

    table.insert(insights_popup_sub_item_table, {
        text_func = function()
            local style = deps.ViewSettings.readTimeOfDayViewSetting() == "heatmap"
                and _("Heatmap")
                or  _("Chart")
            return _("Time of day view") .. ": " .. style
        end,
        keep_menu_open = true,
        sub_item_table = {
            {
                text = _("Chart"),
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    return deps.ViewSettings.readTimeOfDayViewSetting() == "chart"
                end,
                callback = function() deps.ViewSettings.saveTimeOfDayViewSetting("chart") end,
            },
            {
                text = _("Heatmap"),
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    return deps.ViewSettings.readTimeOfDayViewSetting() == "heatmap"
                end,
                callback = function() deps.ViewSettings.saveTimeOfDayViewSetting("heatmap") end,
            },
        },
    })

    table.insert(insights_popup_sub_item_table, {
        text_func = function()
            local order = deps.ViewSettings.readAscendingSetting()
                and _("Oldest first")
                or  _("Newest first")
            return _("8-week chart order") .. ": " .. order
        end,
        keep_menu_open = true,
        sub_item_table = {
            {
                text = _("Newest first (descending)"),
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    return not deps.ViewSettings.readAscendingSetting()
                end,
                callback = function()
                    deps.ViewSettings.saveAscendingSetting(false)
                end,
            },
            {
                text = _("Oldest first (ascending)"),
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    return deps.ViewSettings.readAscendingSetting()
                end,
                callback = function()
                    deps.ViewSettings.saveAscendingSetting(true)
                end,
            },
        },
    })

    do
        local VSet  = deps.ViewSettings
        local FIRST = VSet.WEEKLY_BAR_ORDER_TODAY_FIRST
        local LAST  = VSet.WEEKLY_BAR_ORDER_TODAY_LAST
        local function orderEntry(value, text)
            return {
                text = text,
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    return VSet.readWeeklyBarOrderSetting() == value
                end,
                callback = function() VSet.saveWeeklyBarOrderSetting(value) end,
            }
        end
        table.insert(insights_popup_sub_item_table, {
            text_func = function()
                local side = VSet.readWeeklyBarOrderSetting() == LAST
                    and _("Today on the right")
                    or  _("Today on the left")
                return _("Last 7 days chapter bar order") .. ": " .. side
            end,
            keep_menu_open = true,
            sub_item_table = {
                orderEntry(FIRST, _("Today on the left")),
                orderEntry(LAST,  _("Today on the right")),
            },
        })
    end

    do
        local VSet = deps.ViewSettings
        local BARS = VSet.WEEKLY_STYLE_BARS
        local LINE = VSet.WEEKLY_STYLE_LINE
        local function weeklyStyleEntry(value, text)
            return {
                text = text,
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    return VSet.readWeeklyStyleSetting() == value
                end,
                callback = function() VSet.saveWeeklyStyleSetting(value) end,
            }
        end
        table.insert(insights_popup_sub_item_table, {
            text_func = function()
                local v = VSet.readWeeklyStyleSetting() == LINE
                    and _("Line with dots")
                    or  _("Bars")
                return _("Last 7 days chart style") .. ": " .. v
            end,
            keep_menu_open = true,
            sub_item_table = {
                weeklyStyleEntry(BARS, _("Bars")),
                weeklyStyleEntry(LINE, _("Line with dots")),
            },
        })
    end

    do
        local VSet  = deps.ViewSettings
        local LINE  = VSet.MONTHLY_STYLE_LINE
        local BARS  = VSet.MONTHLY_STYLE_BARS
        local function monthlyStyleEntry(value, text)
            return {
                text = text,
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    return VSet.readMonthlyStyleSetting() == value
                end,
                callback = function() VSet.saveMonthlyStyleSetting(value) end,
            }
        end
        table.insert(insights_popup_sub_item_table, {
            text_func = function()
                local v = VSet.readMonthlyStyleSetting() == BARS
                    and _("Bars")
                    or  _("Line with dots")
                return _("Months chart style") .. ": " .. v
            end,
            keep_menu_open = true,
            sub_item_table = {
                monthlyStyleEntry(LINE, _("Line with dots")),
                monthlyStyleEntry(BARS, _("Bars")),
            },
        })
    end

    do
        local VSet = deps.ViewSettings
        local TWO  = VSet.MONTHLY_LAYOUT_TWO_ROWS
        local ONE  = VSet.MONTHLY_LAYOUT_ONE_ROW
        local function monthlyLayoutEntry(value, text)
            return {
                text = text,
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    return VSet.readMonthlyLayoutSetting() == value
                end,
                callback = function() VSet.saveMonthlyLayoutSetting(value) end,
            }
        end
        table.insert(insights_popup_sub_item_table, {
            text_func = function()
                local v = VSet.readMonthlyLayoutSetting() == ONE
                    and _("12 months in one row")
                    or  _("2 rows of 6 months")
                return _("Months chart layout") .. ": " .. v
            end,
            keep_menu_open = true,
            sub_item_table = {
                monthlyLayoutEntry(TWO, _("2 rows of 6 months")),
                monthlyLayoutEntry(ONE, _("12 months in one row")),
            },
        })
    end

    do
        local VSet    = deps.ViewSettings
        local COMPACT = VSet.WEEKLY_LAYOUT_COMPACT
        local FULL    = VSet.WEEKLY_LAYOUT_FULL
        local function layoutEntry(value, text)
            return {
                text = text,
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    return VSet.readWeeklyLayoutSetting() == value
                end,
                callback = function() VSet.saveWeeklyLayoutSetting(value) end,
            }
        end
        table.insert(insights_popup_sub_item_table, {
            text_func = function()
                local name = VSet.readWeeklyLayoutSetting() == FULL
                    and _("Full") or _("Compact")
                return _("Last 7 days layout") .. ": " .. name
            end,
            keep_menu_open = true,
            sub_item_table = {
                layoutEntry(COMPACT, _("Compact")),
                layoutEntry(FULL,    _("Full")),
            },
        })
    end

    do
        local Opt   = deps.ViewSettings.Opt
        local DAILY = Opt.ACH_REFRESH_DAILY
        local EVERY = Opt.ACH_REFRESH_EVERY
        local function refreshEntry(value, text)
            return {
                text = text,
                keep_menu_open = true,
                radio = true,
                checked_func = function() return Opt.readAchievementRefresh() == value end,
                callback = function() Opt.saveAchievementRefresh(value) end,
            }
        end
        table.insert(insights_popup_sub_item_table, {
            text_func = function()
                local mode = Opt.readAchievementRefresh() == EVERY
                    and _("Every open")
                    or  _("Once a day")
                return _("Achievement refresh") .. ": " .. mode
            end,
            keep_menu_open = true,
            sub_item_table = {
                refreshEntry(DAILY, _("Once a day")),
                refreshEntry(EVERY, _("Every open")),
            },
        })
    end

    do
        local function dateFormatEntry(fmt)
            return {
                text_func = function()
                    return deps.Locale.DATE_FORMAT_HINTS[fmt] .. "  \xE2\x80\x93  " ..
                        deps.Locale.formatDateSample(fmt)
                end,
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    return deps.Locale.readDateFormatSetting() == fmt
                end,
                callback = function() deps.Locale.saveDateFormatSetting(fmt) end,
            }
        end
        local date_format_sub_item_table = {}
        for _idx, fmt in ipairs(deps.Locale.DATE_FORMATS) do
            table.insert(date_format_sub_item_table, dateFormatEntry(fmt))
        end
        table.insert(date_time_sub_item_table, {
            text_func = function()
                return _("Date format") .. ": " ..
                    deps.Locale.DATE_FORMAT_HINTS[deps.Locale.readDateFormatSetting()]
            end,
            keep_menu_open = true,
            sub_item_table = date_format_sub_item_table,
        })
    end

    table.insert(advanced_settings_sub_item_table, {
        text = _("Date & time"),
        keep_menu_open = true,
        sub_item_table = date_time_sub_item_table,
    })

    do
        local t = insights_popup_sub_item_table
        if #t == 13 then
            local order = { 1, 2, 3, 13, 4,   9, 8, 12, 7,   10, 11,   5, 6 }
            local grouped = {}
            for pos, idx in ipairs(order) do
                local item = t[idx]
                item.separator = nil
                grouped[pos] = item
            end
            for _idx, pos in ipairs({ 5, 9, 11 }) do
                grouped[pos].separator = true
            end
            for k = #t, 1, -1 do t[k] = nil end
            for pos, item in ipairs(grouped) do t[pos] = item end
        end
    end

    table.insert(settings_sub_item_table, {
        text = _("Reading insight popup"),
        keep_menu_open = true,
        sub_item_table = insights_popup_sub_item_table,
    })

    local book_progress_sub_item_table = {}

    table.insert(book_progress_sub_item_table, {
        text_func = function()
            local Opt = deps.ViewSettings.Opt
            local pos = (Opt.readBookPopupPosition() == Opt.BOOK_POPUP_POSITION_CENTER)
                and _("Centered") or _("Top of the screen")
            return _("Popup position") .. ": " .. pos
        end,
        keep_menu_open = true,
        separator = true,
        sub_item_table = {
            {
                text = _("Top of the screen"),
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    local Opt = deps.ViewSettings.Opt
                    return Opt.readBookPopupPosition() == Opt.BOOK_POPUP_POSITION_TOP
                end,
                callback = function()
                    local Opt = deps.ViewSettings.Opt
                    Opt.saveBookPopupPosition(Opt.BOOK_POPUP_POSITION_TOP)
                end,
            },
            {
                text = _("Centered"),
                help_text = _("A bordered box in the middle of the screen, as wide as the Book progress calendar."),
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    local Opt = deps.ViewSettings.Opt
                    return Opt.readBookPopupPosition() == Opt.BOOK_POPUP_POSITION_CENTER
                end,
                callback = function()
                    local Opt = deps.ViewSettings.Opt
                    Opt.saveBookPopupPosition(Opt.BOOK_POPUP_POSITION_CENTER)
                end,
            },
        },
    })

    table.insert(book_progress_sub_item_table, {
        text_func = function()
            local Opt = deps.ViewSettings.Opt
            local style = (Opt.readBookSectionStyle() == Opt.BOOK_SECTION_STYLE_DONUT)
                and _("Donut chart") or _("Classic")
            return _("Book section style") .. ": " .. style
        end,
        help_text = _("How the \"This book\" section looks. \"Classic\" keeps the rows and the progress bar. \"Donut chart\" shows a large donut with the read percentage on the left and the pages, the time read and the reading time left stacked on the right (the progress bar is replaced by the donut)."),
        keep_menu_open = true,
        separator = true,
        sub_item_table = {
            {
                text = _("Classic"),
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    local Opt = deps.ViewSettings.Opt
                    return Opt.readBookSectionStyle() == Opt.BOOK_SECTION_STYLE_CLASSIC
                end,
                callback = function()
                    local Opt = deps.ViewSettings.Opt
                    Opt.saveBookSectionStyle(Opt.BOOK_SECTION_STYLE_CLASSIC)
                end,
            },
            {
                text = _("Donut chart"),
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    local Opt = deps.ViewSettings.Opt
                    return Opt.readBookSectionStyle() == Opt.BOOK_SECTION_STYLE_DONUT
                end,
                callback = function()
                    local Opt = deps.ViewSettings.Opt
                    Opt.saveBookSectionStyle(Opt.BOOK_SECTION_STYLE_DONUT)
                end,
            },
        },
    })

    table.insert(book_progress_sub_item_table, {
        text = _("This chapter"),
        help_text = _("Show the \"This chapter\" column (reading time or pages left in the chapter). If this and \"Next chapter\" are both off, the whole chapter section is hidden."),
        keep_menu_open = true,
        checked_func = function() return deps.ViewSettings.Opt.readShowChapterCurrent() end,
        callback = function()
            deps.ViewSettings.Opt.saveShowChapterCurrent(not deps.ViewSettings.Opt.readShowChapterCurrent())
        end,
    })

    table.insert(book_progress_sub_item_table, {
        text = _("Next chapter"),
        help_text = _("Show the \"Next chapter\" column. If this and \"This chapter\" are both off, the whole chapter section is hidden."),
        keep_menu_open = true,
        checked_func = function() return deps.ViewSettings.Opt.readShowChapterNext() end,
        callback = function()
            deps.ViewSettings.Opt.saveShowChapterNext(not deps.ViewSettings.Opt.readShowChapterNext())
        end,
    })

    table.insert(book_progress_sub_item_table, {
        text = _("Next chapters shown"),
        help_text = _("How many upcoming chapters the \"Next chapter\" column's reading-time estimate covers. With \"2\", once a second chapter follows the next one, the header switches to \"Next 2 chapters\" and shows both chapters' times, e.g. \"00:10 | 00:28\". Falls back to a single chapter when there is no chapter after the next one, or no next chapter at all."),
        separator = true,
        sub_item_table = {
            {
                text = _("1 (default)"),
                keep_menu_open = true,
                radio = true,
                checked_func = function() return deps.ViewSettings.Opt.readNextChapterCount() == 1 end,
                callback = function() deps.ViewSettings.Opt.saveNextChapterCount(1) end,
            },
            {
                text = _("2"),
                keep_menu_open = true,
                radio = true,
                checked_func = function() return deps.ViewSettings.Opt.readNextChapterCount() == 2 end,
                callback = function() deps.ViewSettings.Opt.saveNextChapterCount(2) end,
            },
        },
    })

    local function isDonutStyle()
        local Opt = deps.ViewSettings.Opt
        return Opt.readBookSectionStyle() == Opt.BOOK_SECTION_STYLE_DONUT
    end

    table.insert(book_progress_sub_item_table, {
        text = _("Read row"),
        help_text = _("Show the row with the read percentage and page count in the \"This book\" section. If every part of the section is off, its header is hidden too."),
        keep_menu_open = true,
        enabled_func = function() return not isDonutStyle() end,
        checked_func = function() return isDonutStyle() or deps.ViewSettings.Opt.readShowBookReadRow() end,
        callback = function()
            deps.ViewSettings.Opt.saveShowBookReadRow(not deps.ViewSettings.Opt.readShowBookReadRow())
        end,
    })

    table.insert(book_progress_sub_item_table, {
        text = _("Reading time row"),
        help_text = _("Show the row with the time read so far and the reading time left in the \"This book\" section. If every part of the section is off, its header is hidden too."),
        keep_menu_open = true,
        enabled_func = function() return not isDonutStyle() end,
        checked_func = function() return isDonutStyle() or deps.ViewSettings.Opt.readShowBookTimeRow() end,
        callback = function()
            deps.ViewSettings.Opt.saveShowBookTimeRow(not deps.ViewSettings.Opt.readShowBookTimeRow())
        end,
    })

    table.insert(book_progress_sub_item_table, {
        text = _("Chapter bar"),
        help_text = _("Show the chapter bar chart in the \"This book\" section."),
        keep_menu_open = true,
        checked_func = function() return deps.ViewSettings.Opt.readShowChapterBar() end,
        callback = function()
            deps.ViewSettings.Opt.saveShowChapterBar(not deps.ViewSettings.Opt.readShowChapterBar())
        end,
    })

    table.insert(book_progress_sub_item_table, {
        text = _("Chapter count row"),
        help_text = _("Show the number of chapters read and the typical chapter length under the chapter bar chart. Tap the typical chapter length in the popup to switch between time and pages."),
        keep_menu_open = true,
        checked_func = function() return deps.ViewSettings.Opt.readShowChapterCountRow() end,
        callback = function()
            deps.ViewSettings.Opt.saveShowChapterCountRow(not deps.ViewSettings.Opt.readShowChapterCountRow())
        end,
    })

    do
        local function styleEntry(text, help, style)
            return {
                text = text,
                help_text = help,
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    return deps.ViewSettings.Opt.readChapterBarStyle() == style
                end,
                callback = function()
                    deps.ViewSettings.Opt.saveChapterBarStyle(style)
                end,
            }
        end
        local Opt = deps.ViewSettings.Opt
        table.insert(book_progress_sub_item_table, {
            text_func = function()
                local name = (Opt.readChapterBarStyle() == Opt.CHAPTER_BAR_STYLE_SKIM)
                    and _("Skim bar") or _("Chapter bars")
                return _("Chapter bar style") .. ": " .. name
            end,
            help_text = _("Choose how the chapter bar is drawn: one bar per chapter, or a single bar like the one in KOReader's \"Skim to\" dialog."),
            keep_menu_open = true,
            sub_item_table = {
                styleEntry(_("Chapter bars"),
                    _("One bar per chapter, as tall as the chapter is long."),
                    Opt.CHAPTER_BAR_STYLE_BARS),
                styleEntry(_("Skim bar"),
                    _("A single bar like KOReader's \"Skim to\" dialog: filled up to the current page, chapter separators and the position marker. Uses the active and inactive bar colors."),
                    Opt.CHAPTER_BAR_STYLE_SKIM),
            },
        })
    end

    do
        local presets = { 10, 25, 35, 50 }
        local function presetEntry(n)
            return {
                text = tostring(n),
                keep_menu_open = true,
                radio = true,
                checked_func = function() return deps.ChapterBar.readPageSizeSetting() == n end,
                callback = function() deps.ChapterBar.savePageSizeSetting(n) end,
            }
        end
        local page_size_sub_item_table = {}
        table.insert(page_size_sub_item_table, {
            text = _("All chapters"),
            help_text = _("Draw every chapter in one row, without paging."),
            keep_menu_open = true,
            radio = true,
            checked_func = function() return deps.ChapterBar.isAllChapters() end,
            callback = function() deps.ChapterBar.savePageSizeSetting(deps.ChapterBar.PAGE_SIZE_ALL) end,
        })
        for _idx, n in ipairs(presets) do
            table.insert(page_size_sub_item_table, presetEntry(n))
        end
        table.insert(page_size_sub_item_table, {
            text_func = function()
                if deps.ChapterBar.isAllChapters() then return _("Custom value") end
                return _("Custom value") .. ": " .. tostring(deps.ChapterBar.readPageSizeSetting())
            end,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local SpinWidget = require("ui/widget/spinwidget")
                UIManager:show(SpinWidget:new{
                    title_text    = _("Chapters per page"),
                    value         = deps.ChapterBar.isAllChapters() and deps.ChapterBar.DEFAULT_PAGE_SIZE
                                    or deps.ChapterBar.readPageSizeSetting(),
                    value_min     = deps.ChapterBar.MIN_PAGE_SIZE,
                    value_max     = deps.ChapterBar.MAX_PAGE_SIZE,
                    value_step    = 1,
                    value_hold_step = 5,
                    default_value = deps.ChapterBar.DEFAULT_PAGE_SIZE,
                    ok_text       = _("Set"),
                    callback      = function(spin)
                        deps.ChapterBar.savePageSizeSetting(spin.value)
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end,
                })
            end,
        })
        table.insert(book_progress_sub_item_table, {
            text_func = function()
                if deps.ChapterBar.isAllChapters() then
                    return _("Chapters per page") .. ": " .. _("All chapters")
                end
                return _("Chapters per page") .. ": " .. tostring(deps.ChapterBar.readPageSizeSetting())
            end,
            help_text = _("How many chapters the chapter bar shows at once before paging with the arrows."),
            keep_menu_open = true,
            sub_item_table = page_size_sub_item_table,
        })
    end

    do
        local progress_bar_sub_item_table = {}

        table.insert(progress_bar_sub_item_table, {
            text = _("Show progress bar"),
            help_text = _("Show the progress bar in the \"This book\" section."),
            keep_menu_open = true,
            checked_func = function() return deps.ViewSettings.Opt.readShowProgressBar() end,
            callback = function()
                deps.ViewSettings.Opt.saveShowProgressBar(not deps.ViewSettings.Opt.readShowProgressBar())
            end,
        })

        table.insert(progress_bar_sub_item_table, buildBarHeightMenuEntry(
            _("Progress bar height"),
            deps.ProgressBar.readHeightSetting,
            deps.ProgressBar.saveHeightSetting,
            deps.ProgressBar.DEFAULT_HEIGHT,
            1, 200
        ))

        table.insert(book_progress_sub_item_table, {
            text = _("Progress bar"),
            keep_menu_open = true,
            enabled_func = function()
                local Opt = deps.ViewSettings.Opt
                return Opt.readBookSectionStyle() ~= Opt.BOOK_SECTION_STYLE_DONUT
            end,
            sub_item_table = progress_bar_sub_item_table,
        })
    end

    table.insert(book_progress_sub_item_table, {
        text = _("Read today row"),
        help_text = _("Show the row with today's reading time and the average time per day in the \"Pace\" section. If this and the started / expected finish row are both off, the whole \"Pace\" section is hidden."),
        keep_menu_open = true,
        checked_func = function() return deps.ViewSettings.Opt.readShowPaceToday() end,
        callback = function()
            deps.ViewSettings.Opt.saveShowPaceToday(not deps.ViewSettings.Opt.readShowPaceToday())
        end,
    })

    table.insert(book_progress_sub_item_table, {
        text = _("Started / expected finish row"),
        help_text = _("Show the \"started …\" and \"expected finish\" date row in the \"Pace\" section."),
        keep_menu_open = true,
        checked_func = function() return deps.ViewSettings.Opt.readShowPaceDates() end,
        callback = function()
            deps.ViewSettings.Opt.saveShowPaceDates(not deps.ViewSettings.Opt.readShowPaceDates())
        end,
    })

    table.insert(settings_sub_item_table, {
        text = _("Book progress popup"),
        keep_menu_open = true,
        sub_item_table = book_progress_sub_item_table,
    })

    local function bookInfoToggle(name, text, help_text, depends_on_cover, separator)
        return {
            text = text,
            help_text = help_text,
            keep_menu_open = true,
            separator = separator,
            enabled_func = depends_on_cover and function()
                return deps.ViewSettings.Opt.readBookInfo("cover")
            end or nil,
            checked_func = function()
                return deps.ViewSettings.Opt.readBookInfo(name)
            end,
            callback = function()
                deps.ViewSettings.Opt.saveBookInfo(name, not deps.ViewSettings.Opt.readBookInfo(name))
            end,
        }
    end
    local function coverSizeRadio(size, text)
        return {
            text = text,
            keep_menu_open = true,
            radio = true,
            checked_func = function()
                return deps.ViewSettings.Opt.readBookInfoCoverSize() == size
            end,
            callback = function()
                deps.ViewSettings.Opt.saveBookInfoCoverSize(size)
            end,
        }
    end
    local coverSizeItem = {
        text_func = function()
            local Opt = deps.ViewSettings.Opt
            local size = Opt.readBookInfoCoverSize()
            local label = (size == Opt.BOOK_INFO_COVER_SIZE_SMALL and _("Small"))
                or (size == Opt.BOOK_INFO_COVER_SIZE_LARGE and _("Large"))
                or _("Medium")
            return _("Cover size") .. ": " .. label
        end,
        help_text = _("Size of the cover in the Book info popup. Medium is the default size; Small is half of it and Large is one and a half times it."),
        keep_menu_open = true,
        enabled_func = function()
            return deps.ViewSettings.Opt.readBookInfo("cover")
        end,
        sub_item_table = {
            coverSizeRadio(deps.ViewSettings.Opt.BOOK_INFO_COVER_SIZE_SMALL, _("Small")),
            coverSizeRadio(deps.ViewSettings.Opt.BOOK_INFO_COVER_SIZE_MEDIUM, _("Medium")),
            coverSizeRadio(deps.ViewSettings.Opt.BOOK_INFO_COVER_SIZE_LARGE, _("Large")),
        },
    }
    local book_info_sub_item_table = {
        bookInfoToggle("cover", _("Show cover"),
            _("Show the book's cover on the left."),
            false, true),
        coverSizeItem,
        bookInfoToggle("rounded", _("Rounded corners"),
            _("Round the corners of the cover."), true),
        bookInfoToggle("shadow", _("Cover shadow"),
            _("Draw a drop shadow behind the cover."), true),
        bookInfoToggle("border", _("Cover border"),
            _("Draw a thin frame around the cover."), true, true),
        bookInfoToggle("author", _("Show author"),
            _("Show the author line. Several authors are joined with a language-appropriate \"and\"."), false),
        bookInfoToggle("series", _("Show series"),
            _("Show the series line (series name and the book's number in it) when the book is part of a series."), false),
        bookInfoToggle("description", _("Show description"),
            _("Show the book's description under the author / series, as far down as the bottom of the cover, cut with an ellipsis when it does not fit. Tap it to read the full description. While this is on, the popup is as wide as it can be."), false),
    }

    table.insert(settings_sub_item_table, {
        text = _("Book info"),
        keep_menu_open = true,
        sub_item_table = book_info_sub_item_table,
    })

    local book_calendar_sub_item_table = {}

    table.insert(book_calendar_sub_item_table, {
        text_func = function()
            local mode_key = deps.BookCalendar.readCalendarCellModeSetting()
            local mode = (mode_key == "pages" and _("Pages"))
                or (mode_key == "time" and _("Time"))
                or _("Percent")
            return _("Book progress calendar cell content") .. ": " .. mode
        end,
        keep_menu_open = true,
        sub_item_table = {
            {
                text = _("Percent"),
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    return deps.BookCalendar.readCalendarCellModeSetting() == "percent"
                end,
                callback = function() deps.BookCalendar.saveCalendarCellModeSetting("percent") end,
            },
            {
                text = _("Pages"),
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    return deps.BookCalendar.readCalendarCellModeSetting() == "pages"
                end,
                callback = function() deps.BookCalendar.saveCalendarCellModeSetting("pages") end,
            },
            {
                text = _("Time"),
                keep_menu_open = true,
                radio = true,
                checked_func = function()
                    return deps.BookCalendar.readCalendarCellModeSetting() == "time"
                end,
                callback = function() deps.BookCalendar.saveCalendarCellModeSetting("time") end,
            },
        },
    })

    table.insert(settings_sub_item_table, {
        text = _("Book progress calendar"),
        keep_menu_open = true,
        separator = true,
        sub_item_table = book_calendar_sub_item_table,
    })

    table.insert(settings_sub_item_table, {
        text = _("Advanced settings"),
        keep_menu_open = true,
        sub_item_table = advanced_settings_sub_item_table,
    })

    table.insert(sub_item_table, {
        text = _("Settings"),
        keep_menu_open = true,
        sub_item_table = settings_sub_item_table,
    })

    -- No "Updates" entry: this modified copy is updated by pluginupdater.koplugin.

    table.insert(sub_item_table, {
        text = _("About"),
        keep_menu_open = true,
        callback = function()
            deps.About.show()
        end,
    })

    return {
        text = _("Reading insights"),
        sorting_hint = "tools",
        sub_item_table_func = function()
            local items = buildPopupEntries()
            for _idx, item in ipairs(sub_item_table) do
                table.insert(items, item)
            end
            return items
        end,
    }
end

return M