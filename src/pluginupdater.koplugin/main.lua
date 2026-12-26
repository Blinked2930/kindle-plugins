--[[
Plugin updates: keeps the shared Kindle plugins current over Wi-Fi.

When Wi-Fi connects (at most once a day) it reads a small signed notice. If
that offers a newer version it asks, and only then downloads, checks and
installs it. Only plugins already on the Kindle are updated; others are added
from "Choose plugins". Reading stats and settings live elsewhere and are never touched.
]]
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Device = require("device")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local Menu = require("ui/widget/menu")
local LuaSettings = require("luasettings")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")

local Config = require("updater_config")
local Core = require("updater_core")
local PublicKey = require("updater_key")

local DAY, HOUR = 24 * 3600, 3600
local WAIT_AFTER_CONNECT = 8 -- seconds: lets the connection settle and other syncs go first

-- KOReader makes a new copy of the plugin for every book opened, so anything
-- that must happen only once at a time is kept here instead of on the plugin.
local Shared = { busy = false, recovered = false }

local Updater = WidgetContainer:extend{
    name = "pluginupdater",
    is_doc_only = false,
}

function Updater:init()
    self.settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/pluginupdater.lua")
    self.core = Core:new{
        plugins_dir = self.path:match("^(.-)/+[^/]+/*$") or "plugins",
        work_dir = DataStorage:getDataDir() .. "/pluginupdater",
        key = PublicKey,
    }
    self.auto_task = function() self:autoCheck() end
    self.show_task = function() self:showPendingOffer() end
    self.ui.menu:registerToMainMenu(self)

    if not Shared.recovered then
        Shared.recovered = true
        local ok, reversed = pcall(self.core.recover, self.core)
        if ok and reversed then
            self:say(_("A plugin update was interrupted, so the previous version was put back. Restart KOReader to finish."))
        end
        self:announceInstalled()
    end
    if NetworkMgr:isConnected() then self:scheduleAutoCheck() end
end

function Updater:say(text, timeout)
    UIManager:nextTick(function()
        UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
    end)
end

function Updater:announceInstalled()
    local done = self.settings:readSetting("just_installed")
    if not done then return end
    self.settings:delSetting("just_installed")
    self.settings:flush()
    if self.core:installed().version == done.version then
        local parts = {}
        if done.undone then
            parts[#parts + 1] = T(_("Plugins are back to version %1."), done.version)
        elseif not done.same_version then
            parts[#parts + 1] = T(_("Plugins updated to version %1."), done.version)
        end
        if done.notes and done.notes ~= "" then parts[#parts + 1] = done.notes end
        if done.added then parts[#parts + 1] = T(_("Added: %1"), done.added) end
        if done.removed then parts[#parts + 1] = T(_("Removed: %1"), done.removed) end
        if done.available then
            parts[#parts + 1] = T(_("New and not installed: %1. To add it, open Plugin updates, then Choose plugins."), done.available)
        end
        self:say(table.concat(parts, "\n\n"))
    end
end

-- Automatic checks ---------------------------------------------------------

function Updater:onNetworkConnected() self:scheduleAutoCheck() end
function Updater:onResume() if NetworkMgr:isConnected() then self:scheduleAutoCheck() end end

function Updater:onSuspend() self:cancelTasks() end
function Updater:onNetworkDisconnected() UIManager:unschedule(self.auto_task) end
function Updater:onCloseWidget() self:cancelTasks() end

function Updater:cancelTasks()
    UIManager:unschedule(self.auto_task)
    UIManager:unschedule(self.show_task)
end

function Updater:isDue()
    if not self.settings:nilOrTrue("automatic") then return false end
    local now = os.time()
    local next_check = self.settings:readSetting("next_check") or 0
    -- A date far ahead means the clock was wrong when it was saved.
    return now >= next_check or next_check - now > 2 * DAY
end

function Updater:scheduleAutoCheck()
    if not self:isDue() then return end
    UIManager:unschedule(self.auto_task)
    UIManager:scheduleIn(WAIT_AFTER_CONNECT, self.auto_task)
end

function Updater:setNextCheck(seconds)
    self.settings:saveSetting("next_check", os.time() + seconds)
    self.settings:flush()
end

function Updater:autoCheck()
    if Shared.busy or not self:isDue() or not NetworkMgr:isConnected() then return end
    local notice, err = self:fetchNotice()
    if not notice then
        logger.info("pluginupdater: check failed:", err)
        self:setNextCheck(HOUR)
        return
    end
    self:setNextCheck(DAY)
    if self:isNew(notice) and notice.version ~= self.settings:readSetting("skipped") then
        self.offer = notice
        self:showPendingOffer()
    end
end

-- Waits until the reader or file list is in front, so the question never
-- lands on top of a menu, a keyboard or the sleep screen.
function Updater:showPendingOffer()
    if not self.offer then return end
    if UIManager:getTopmostVisibleWidget() ~= self.ui or Device.screen_saver_mode then
        UIManager:unschedule(self.show_task)
        UIManager:scheduleIn(30, self.show_task)
        return
    end
    local notice = self.offer
    self.offer = nil
    self:ask(notice, true)
end

-- Checking -----------------------------------------------------------------

function Updater:isNew(notice)
    return notice.version > self.core:installed().version
end

-- Fetches a url into a string or a file, refusing anything over max bytes.
function Updater:download(url, max, file)
    local http = require("socket/http")
    local socket = require("socket")
    local socketutil = require("socketutil")
    local parts, size = {}, 0
    local function sink(chunk)
        if not chunk then return 1 end
        size = size + #chunk
        if size > max then return nil, "too large" end
        if file then
            local ok, err = file:write(chunk)
            if not ok then return nil, err or "storage full" end
        else
            parts[#parts + 1] = chunk
        end
        return 1
    end
    if file then
        socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, 180)
    else
        socketutil:set_timeout(5, 10)
    end
    local ok, code = pcall(function()
        return socket.skip(1, http.request{
            url = url,
            headers = { ["User-Agent"] = "KOReader-plugin-updates", ["Cache-Control"] = "no-cache" },
            sink = sink,
        })
    end)
    socketutil:reset_timeout()
    if not ok or code ~= 200 then return nil, tostring(code) end
    return file and true or table.concat(parts)
end

function Updater:fetchNotice()
    local which = self.settings:isTrue("testing") and "testing.txt" or "stable.txt"
    local text, err = self:download(Config.base_url .. which, Core.MAX_NOTICE)
    if not text then return nil, err end
    return self.core:parseNotice(text)
end

-- Goes online, reads the notice and hands it to callback, or says what went wrong.
function Updater:withNotice(message, callback)
    if Shared.busy then return end
    NetworkMgr:runWhenOnline(function()
        if Shared.busy then return end
        local msg = InfoMessage:new{ text = message }
        UIManager:show(msg)
        UIManager:forceRePaint()
        local notice, err = self:fetchNotice()
        UIManager:close(msg)
        if not notice then
            logger.info("pluginupdater: check failed:", err)
            local text = _("Couldn't check for updates. Try again in a little while.")
            if err == "bad signature" then
                text = _("The update couldn't be verified, so it was ignored. Try again later. If this keeps happening, tell the person who gave you these plugins.")
            elseif err == "newer format" then
                text = _("This update needs a newer updater. Ask the person who gave you these plugins for a fresh copy.")
            end
            self:say(text)
            return
        end
        callback(notice)
    end)
end

function Updater:checkNow()
    self:withNotice(_("Checking for plugin updates…"), function(notice)
        self:setNextCheck(DAY)
        if self:isNew(notice) then
            self:ask(notice)
        else
            self:say(T(_("Your plugins are up to date (version %1)."), self.core:installed().version), 4)
        end
    end)
end

-- Installing ---------------------------------------------------------------

function Updater:ask(notice, automatic)
    local text = _("Kindle plugins update ready.")
    if notice.notes ~= "" then text = text .. "\n\n" .. notice.notes end
    text = text .. "\n\n" .. (Device:canRestart()
        and _("Install it and restart KOReader? Your place, stats and settings are kept.")
        or _("Install it? Your place, stats and settings are kept."))
    UIManager:show(ConfirmBox:new{
        text = text,
        ok_text = Device:canRestart() and _("Install and restart") or _("Install"),
        cancel_text = _("Later"),
        ok_callback = function()
            NetworkMgr:runWhenOnline(function() self:install(notice) end)
        end,
        other_buttons = automatic and {{
            {
                text = _("Skip this version"),
                callback = function()
                    self.settings:saveSetting("skipped", notice.version)
                    self.settings:flush()
                end,
            },
        }} or nil,
    })
end

-- Downloads, checks and unpacks a version, without installing anything yet.
function Updater:_fetch(notice)
    local core = self.core
    if not core:prepareWorkDir() then return nil, "cannot create folder" end
    -- Room for the download, the unpacked copy and some to spare.
    local ok_df, df = pcall(require("util").diskUsage, core.work_dir)
    if ok_df and df and df.available and df.available < notice.size * 8 + 5 * 1024 * 1024 then
        return nil, "storage full"
    end
    local zip = core:path("download.zip")
    local file, err = io.open(zip, "wb")
    if not file then return nil, err end
    local ok
    ok, err = self:download(Config.base_url .. "zips/v" .. notice.version .. ".zip", notice.size, file)
    file:close()
    if ok then ok, err = core:checkZip(zip, notice) end
    if ok then ok, err = core:stage(zip, notice) end
    os.remove(zip)
    if not ok then
        core:discardStaged()
        return nil, err
    end
    return true
end

-- A comma-separated list of plugin titles, or nil. Needs the staged copy.
function Updater:titles(names)
    if #names == 0 then return end
    local titles = {}
    for i, name in ipairs(names) do titles[i] = self.core:describe(name).title end
    return table.concat(titles, ", ")
end

function Updater:_install(notice)
    local ok, err = self:_fetch(notice)
    if not ok then return nil, err end
    local available = self:titles(self.core:newPlugins(notice))
    ok, err = self.core:apply(notice)
    if not ok then return nil, err end
    return { version = notice.version, notes = notice.notes, available = available }
end

-- Runs one of the slow steps behind a message. Returns its result, or nil and why.
function Updater:work(message, step, ...)
    Shared.busy = true
    local msg = InfoMessage:new{ text = message }
    UIManager:show(msg)
    UIManager:forceRePaint()
    local ran, result, err = pcall(step, self, ...)
    UIManager:close(msg)
    Shared.busy = false
    if not ran then return nil, result end
    return result, err
end

function Updater:finish(done)
    self.settings:saveSetting("just_installed", done)
    self.settings:delSetting("skipped")
    self.settings:flush()
    self:restart()
end

function Updater:install(notice)
    if Shared.busy then return end
    local done, err = self:work(_("Installing plugin update…\n\nThis takes a moment."), self._install, notice)
    if not done then
        logger.warn("pluginupdater: install failed:", err)
        self:say(err == "storage full"
            and _("There isn't enough free space to install the update. Nothing was changed.")
            or _("The update couldn't be installed. Your current plugins are still in place, and you can try again later."))
        return
    end
    self:finish(done)
end

function Updater:restart()
    if Device:canRestart() then
        UIManager:nextTick(function() UIManager:broadcastEvent(Event:new("Restart")) end)
    else
        self:say(_("Done. Close and reopen KOReader to finish."))
    end
end

function Updater:askUndo()
    local target = self.core:undoVersion()
    if not target then return end
    local current = self.core:installed().version
    UIManager:show(ConfirmBox:new{
        text = T(_("Go back to plugins version %1 and restart KOReader?\n\nVersion %2 won't be offered again, but newer ones will."), target, current),
        ok_text = _("Go back"),
        ok_callback = function()
            if Shared.busy then return end
            Shared.busy = true
            local ran, ok, err = pcall(self.core.undo, self.core)
            Shared.busy = false
            if not ran or not ok then
                logger.warn("pluginupdater: undo failed:", ran and err or ok)
                self:say(_("Couldn't go back. Your current plugins are still in place."))
                return
            end
            self.settings:saveSetting("skipped", current)
            self.settings:saveSetting("just_installed", { version = target, undone = true })
            self.settings:flush()
            self:restart()
        end,
    })
end

-- Choosing plugins ----------------------------------------------------------

function Updater:choosePlugins()
    self:withNotice(_("Getting the list of plugins…"), function(notice)
        if notice.version < self.core:installed().version then
            self:say(_("You have a newer test version than the one offered here. Turn on “Get test versions first” to choose plugins."))
            return
        end
        -- Names and descriptions come from the plugins themselves, so the
        -- whole set is fetched and checked first. Installing is then instant.
        local ok, err = self:work(_("Getting the list of plugins…\n\nThis takes a moment."), self._fetch, notice)
        if not ok then
            logger.warn("pluginupdater: list failed:", err)
            self:say(err == "storage full"
                and _("There isn't enough free space to get the plugins. Nothing was changed.")
                or _("Couldn't get the list of plugins. Nothing was changed, and you can try again later."))
            return
        end
        self:showChooser(notice)
    end)
end

function Updater:showChooser(notice)
    local core = self.core
    local entries = {}
    for _i, name in ipairs(notice.plugins) do
        if name ~= core.SELF then
            local info = core:describe(name)
            local here = core:isInstalled(name)
            entries[#entries + 1] = { name = name, title = info.title, about = info.about, here = here, want = here }
        end
    end
    table.sort(entries, function(a, b) return a.title:lower() < b.title:lower() end)

    local function changes()
        local add, remove = {}, {}
        for _i, e in ipairs(entries) do
            if e.want and not e.here then add[#add + 1] = e.name end
            if e.here and not e.want then remove[#remove + 1] = e.name end
        end
        return add, remove
    end

    local function items()
        local add, remove = changes()
        local changed = #add + #remove > 0
        local list = {{
            text = changed and T(_("Tap here to finish: add %1, remove %2"), #add, #remove)
                or _("Tick the plugins you want"),
            bold = changed,
            dim = not changed,
            is_apply = true,
        }}
        for _i, e in ipairs(entries) do
            local status
            if e.want ~= e.here then
                status = e.want and _("will be added") or _("will be removed")
            else
                status = e.here and _("installed") or ""
            end
            list[#list + 1] = {
                text = (e.want and "✓ " or "▢ ") .. e.title .. (e.about ~= "" and ": " .. e.about or ""),
                mandatory = status,
                entry = e,
            }
        end
        return list
    end

    local menu
    menu = Menu:new{
        title = _("Choose plugins"),
        item_table = items(),
        is_borderless = true,
        is_popout = false,
        covers_fullscreen = true,
        items_per_page = 8,
        items_font_size = 20,
        items_max_lines = 5,
        close_callback = function() core:discardStaged() end,
    }
    function menu.onMenuSelect(_menu, item)
        if item.entry then
            item.entry.want = not item.entry.want
            menu:switchItemTable(nil, items(), -1)
        else
            local add, remove = changes()
            if #add + #remove > 0 then self:confirmChoice(notice, add, remove, menu) end
        end
        return true
    end
    UIManager:show(menu)
end

function Updater:confirmChoice(notice, add, remove, menu)
    local added, removed = self:titles(add), self:titles(remove)
    local parts = {}
    if added then parts[#parts + 1] = T(_("Add: %1"), added) end
    if removed then parts[#parts + 1] = T(_("Remove: %1"), removed) end
    if self:isNew(notice) then
        parts[#parts + 1] = T(_("The plugins you keep will also be updated to version %1."), notice.version)
        if notice.notes ~= "" then parts[#parts + 1] = notice.notes end
    end
    parts[#parts + 1] = Device:canRestart()
        and _("Do this and restart KOReader? Your place, stats and settings are kept.")
        or _("Do this? Your place, stats and settings are kept.")
    UIManager:show(ConfirmBox:new{
        text = table.concat(parts, "\n\n"),
        ok_text = Device:canRestart() and _("Apply and restart") or _("Apply"),
        ok_callback = function()
            if Shared.busy then return end
            UIManager:close(menu)
            self:applyChoice(notice, add, remove, added, removed)
        end,
    })
end

function Updater:applyChoice(notice, add, remove, added, removed)
    local core = self.core
    local same_version = not self:isNew(notice)
    local choice = {}
    for _i, name in ipairs(add) do choice[name] = true end
    for _i, name in ipairs(remove) do choice[name] = false end
    local done, err = self:work(_("Changing plugins…"), function()
        return core:apply(notice, choice)
    end)
    if not done then
        logger.warn("pluginupdater: changing plugins failed:", err)
        self:say(_("The plugins couldn't be changed. Your current plugins are still in place, and you can try again later."))
        return
    end
    -- A plugin that was switched off before it was removed should work when added back.
    local disabled = G_reader_settings:readSetting("plugins_disabled")
    if type(disabled) == "table" then
        for _i, name in ipairs(add) do disabled[name:gsub("%.koplugin$", "")] = nil end
    end
    self:finish{
        version = notice.version,
        same_version = same_version,
        notes = not same_version and notice.notes or nil,
        added = added,
        removed = removed,
    }
end

-- Menu ---------------------------------------------------------------------

function Updater:addToMainMenu(menu_items)
    menu_items.pluginupdater = {
        text = _("Plugin updates"),
        sorting_hint = "more_tools",
        sub_item_table_func = function()
            return {
                {
                    text = _("Choose plugins"),
                    help_text = _("Shows every plugin on offer, so you can add the ones you want and remove the ones you don't."),
                    keep_menu_open = true,
                    callback = function() self:choosePlugins() end,
                },
                {
                    text = _("Check for updates now"),
                    keep_menu_open = true,
                    callback = function() self:checkNow() end,
                },
                {
                    text = _("Check when Wi-Fi connects"),
                    help_text = _("Looks for a new version of the plugins you have at most once a day. Nothing is installed until you say yes."),
                    checked_func = function() return self.settings:nilOrTrue("automatic") end,
                    callback = function()
                        self.settings:flipNilOrTrue("automatic")
                        self.settings:flush()
                    end,
                },
                {
                    text = _("Get test versions first"),
                    help_text = _("For the person who makes the updates: get new versions before everyone else."),
                    checked_func = function() return self.settings:isTrue("testing") end,
                    callback = function()
                        self.settings:flipTrue("testing")
                        self.settings:delSetting("next_check")
                        self.settings:flush()
                    end,
                    separator = true,
                },
                {
                    text_func = function()
                        local v = self.core:undoVersion()
                        return v and T(_("Go back to version %1"), v) or _("Go back to previous version")
                    end,
                    enabled_func = function() return self.core:undoVersion() ~= nil end,
                    keep_menu_open = true,
                    callback = function() self:askUndo() end,
                },
                {
                    text = T(_("Installed: version %1"), self.core:installed().version),
                    enabled_func = function() return false end,
                },
            }
        end,
    }
end

return Updater
