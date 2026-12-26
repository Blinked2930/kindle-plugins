--[[
Plugin updates: keeps the shared Kindle plugins current over Wi-Fi.

When Wi-Fi connects (at most once a day) it reads a small signed notice. If
that offers a newer version it asks, and only then downloads, checks and
installs it. Reading stats and settings live elsewhere and are never touched.
]]
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Device = require("device")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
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
        local text = T(done.undone and _("Plugins are back to version %1.") or _("Plugins updated to version %1."), done.version)
        if done.notes and done.notes ~= "" then text = text .. "\n\n" .. done.notes end
        self:say(text)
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

function Updater:checkNow()
    if Shared.busy then return end
    NetworkMgr:runWhenOnline(function()
        local msg = InfoMessage:new{ text = _("Checking for plugin updates…") }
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

function Updater:_install(notice)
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
    if not ok then return nil, err end
    return core:apply(notice)
end

function Updater:install(notice)
    if Shared.busy then return end
    Shared.busy = true
    local msg = InfoMessage:new{ text = _("Installing plugin update…\n\nThis takes a moment.") }
    UIManager:show(msg)
    UIManager:forceRePaint()
    local ran, ok, err = pcall(self._install, self, notice)
    UIManager:close(msg)
    Shared.busy = false
    if not ran or not ok then
        logger.warn("pluginupdater: install failed:", ran and err or ok)
        self:say(err == "storage full"
            and _("There isn't enough free space to install the update. Nothing was changed.")
            or _("The update couldn't be installed. Your current plugins are still in place, and you can try again later."))
        return
    end
    self.settings:saveSetting("just_installed", { version = notice.version, notes = notice.notes })
    self.settings:delSetting("skipped")
    self.settings:flush()
    self:restart()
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

-- Menu ---------------------------------------------------------------------

function Updater:addToMainMenu(menu_items)
    menu_items.pluginupdater = {
        text = _("Plugin updates"),
        sorting_hint = "more_tools",
        sub_item_table_func = function()
            return {
                {
                    text = _("Check for updates now"),
                    keep_menu_open = true,
                    callback = function() self:checkNow() end,
                },
                {
                    text = _("Check when Wi-Fi connects"),
                    help_text = _("Looks for a new version at most once a day. Nothing is installed until you say yes."),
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
