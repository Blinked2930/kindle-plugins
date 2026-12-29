local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local CoverMenu = require("shelfmarkcovers")
local DataStorage = require("datastorage")
local Device = require("device")
local DocSettings = require("docsettings")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local LuaSettings = require("luasettings")
local Menu = require("ui/widget/menu")
local Merge = require("merge")
local MultiInputDialog = require("ui/widget/multiinputdialog")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local SQ3 = require("lua-ljsqlite3/init")
local Trapper = require("ui/trapper")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local http = require("socket.http")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local md5 = require("ffi/sha2").md5
local ltn12 = require("ltn12")
local socket = require("socket")
local socketutil = require("socketutil")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template

local has_rapidjson, rapidjson = pcall(require, "rapidjson")
local json = has_rapidjson and rapidjson or require("json")

local SETTING = "shelfmark_highlights" -- in the book's own settings, saved together with its highlights
local BOOK_TYPES = { epub = true, pdf = true, mobi = true, azw3 = true } -- what Shelfmark takes from a Kindle
local QUIET_TIME = 15 -- seconds after the last change before syncing by itself
local STATUS_WAIT = 10 * 60 -- seconds between going through every book's status by itself

-- Kept while KOReader runs, so going through every book is only slow the first time.
local digests_seen = {}
local statuses_checked = 0

local Shelfmark = WidgetContainer:extend{
    name = "shelfmark",
}

local function titleOf(book)
    if #book.authors > 0 and not book.title:find(book.authors[1], 1, true) then
        return book.title .. " \u{2013} " .. table.concat(book.authors, ", ")
    end
    return book.title
end

function Shelfmark:init()
    self.pending = false
    self.sync_task = function() self:autoSync() end
    self.ui.menu:registerToMainMenu(self)
    if not self.ui.document and self.ui.file_chooser then self:schedule(5) end
end

function Shelfmark:isAutomatic()
    return G_reader_settings:nilOrTrue("shelfmark_auto_sync")
end

-- For the library's owner, KOReader's own Progress sync is part of the same
-- setup, so its settings are shown in here instead of as a second row in Tools.
-- Everyone else may use it with some other server, so theirs stays put.
function Shelfmark:adoptProgressSync(menu_items)
    local kosync = self.ui.kosync
    local account = self:account()
    if not (kosync and kosync.addToMainMenu and account and account.role == "owner") then return end
    if not self.add_progress_menu then
        -- It may be asked for its row after us, so it stops adding one itself.
        self.add_progress_menu = kosync.addToMainMenu
        kosync.addToMainMenu = function() end
    end
    menu_items.progress_sync = nil
end

function Shelfmark:progressSyncItem()
    if not self.add_progress_menu then return end
    local items = {}
    self.add_progress_menu(self.ui.kosync, items)
    return items.progress_sync
end

function Shelfmark:addToMainMenu(menu_items)
    self:adoptProgressSync(menu_items)
    menu_items.shelfmark = {
        text = _("Shelfmark"),
        sorting_hint = "tools",
        sub_item_table_func = function() return self:menuItems() end,
    }
end

function Shelfmark:menuItems()
    local account = self:account()
    local progress_item = self:progressSyncItem()
    if not account then
        return {
            {
                text = _("Connect as a guest"),
                help_text = _("Browse and download books from a library someone shared with you. Nothing from this device is sent."),
                callback = function() self:askGuestLogin() end,
            },
            {
                text = _("Connect with my Progress sync login"),
                help_text = _("For the owner of a Shelfmark library. Gets books, and keeps highlights, notes, status and reading time in step."),
                callback = function() self:connectOwner() end,
            },
            progress_item, -- still here if you disconnect while a book is open
        }
    end
    local items = {
        {
            text = _("Get books"),
            callback = function() self:showBooks() end,
        },
    }
    if account.role == "owner" then
        table.insert(items, {
            text = _("Compare this device with Shelfmark"),
            help_text = _("Shows which books are only here and which are only in Shelfmark, and copies them across when you choose. Nothing is ever deleted."),
            callback = function() self:compare() end,
        })
        table.insert(items, {
            text = _("Send everything from this device"),
            help_text = _("For catching Shelfmark up in one go. Sends highlights, notes, status, reading time and progress for every book here. Where they differ, this device's progress and status win."),
            callback = function() self:sendEverything() end,
        })
        table.insert(items, {
            text = _("Sync now"),
            help_text = _("With a book open, syncs its highlights, notes, status and reading time. In the file browser, syncs the status of every book in both places."),
            callback = function() self:syncNow() end,
        })
        table.insert(items, {
            text = _("Where each device is"),
            enabled_func = function() return self.ui.rolling ~= nil end,
            callback = function() self:showPlaces() end,
        })
        table.insert(items, {
            text = _("Sync automatically"),
            help_text = _("Highlights, notes, status and reading time sync when a book opens or closes, and shortly after you change a highlight, if Wi-Fi is already on. The status of every book syncs while you're in the file browser."),
            checked_func = function() return self:isAutomatic() end,
            callback = function() G_reader_settings:flipNilOrTrue("shelfmark_auto_sync") end,
        })
    end
    if progress_item then table.insert(items, progress_item) end
    table.insert(items, {
        text_func = function() return T(_("Download folder: %1"), self:booksFolder()) end,
        keep_menu_open = true,
        callback = function(touchmenu)
            require("ui/downloadmgr"):new{
                onConfirm = function(path)
                    G_reader_settings:saveSetting("shelfmark_folder", path)
                    if touchmenu then touchmenu:updateItems() end
                end,
            }:chooseDir(self:booksFolder())
        end,
    })
    table.insert(items, {
        text = account.role == "owner" and _("Disconnect") or _("Disconnect (guest)"),
        help_text = _("Books already on this device stay."),
        callback = function()
            G_reader_settings:delSetting("shelfmark_account")
            UIManager:show(InfoMessage:new{ text = _("Disconnected from Shelfmark."), timeout = 3 })
        end,
    })
    return items
end

-- Which library this device was connected to, by hand: { role = "owner" or "guest", server, username, userkey }.
-- This plugin is shared with people who have their own sync servers, so without it nothing is ever sent.
function Shelfmark:account()
    return G_reader_settings:readSetting("shelfmark_account")
end

-- The address and login already entered for Progress sync.
function Shelfmark:progressLogin()
    local s = self.ui.kosync and self.ui.kosync.settings
    if not (s and s.userkey) then
        s = LuaSettings:open(DataStorage:getSettingsDir() .. "/kosync.lua"):readSetting("settings")
    end
    if not (s and s.userkey) then s = G_reader_settings:readSetting("kosync") end -- older versions
    if s and s.custom_server and s.custom_server ~= "" and s.username and s.userkey then
        return { server = s.custom_server:gsub("/+$", ""), username = s.username, userkey = s.userkey }
    end
end

-- For getting books. Highlights, status and reading time must use ownerLogin instead.
function Shelfmark:getLogin()
    local account = self:account()
    if account and account.role == "guest" then return account end
    return self:ownerLogin()
end

-- Only while Progress sync still points at the library that was connected.
function Shelfmark:ownerLogin()
    local account = self:account()
    if not account or account.role ~= "owner" then return end
    local login = self:progressLogin()
    if login and login.server == account.server and login.username == account.username then return login end
end

function Shelfmark:connect(login, role)
    local answer, err = self:request(login, "GET", "/syncs/access")
    if not answer or answer.library ~= "shelfmark" then
        return nil, err or _("That isn't a Shelfmark library.")
    end
    if answer.role ~= role then return nil, _("That login is for something else.") end
    G_reader_settings:saveSetting("shelfmark_account", {
        role = role,
        server = login.server,
        username = login.username,
        userkey = role == "guest" and login.userkey or nil, -- the owner's stays with Progress sync
    })
    return true
end

function Shelfmark:connectOwner()
    local login = self:progressLogin()
    if not login then
        UIManager:show(InfoMessage:new{ text = _("Set up Progress sync first: open a book, enter your Shelfmark address under Custom sync server, then log in.") })
        return
    end
    if NetworkMgr:willRerunWhenOnline(function() self:connectOwner() end) then return end
    local ok, err = self:connect(login, "owner")
    UIManager:show(InfoMessage:new{ text = ok and _("Connected. Highlights, notes, status and reading time now sync with Shelfmark.") or err })
    if ok and self.ui.document then self:schedule(3) end
end

-- "books.example.com" is enough to type.
function Shelfmark:serverAddress(text)
    local address = text:gsub("%s+", ""):gsub("/+$", "")
    if address == "" then return end
    if not address:match("^https?://") then address = "https://" .. address end
    if not address:match("/api$") then address = address .. "/api" end
    return address
end

function Shelfmark:connectGuest(address, password)
    local server = self:serverAddress(address)
    password = password:gsub("%s+", "")
    if not server or password == "" then return nil, _("Enter both the address and the password.") end
    return self:connect({ server = server, username = "guest", userkey = md5(password) }, "guest")
end

function Shelfmark:askGuestLogin()
    local dialog
    dialog = MultiInputDialog:new{
        title = _("Connect to a shared library"),
        fields = {
            { hint = _("Address, like books.example.com") },
            { hint = _("Guest password") },
        },
        buttons = {{
            {
                text = _("Cancel"),
                id = "close",
                callback = function() UIManager:close(dialog) end,
            },
            {
                text = _("Connect"),
                callback = function()
                    local fields = dialog:getFields()
                    local function go()
                        local ok, err = self:connectGuest(fields[1], fields[2])
                        if ok then UIManager:close(dialog) end
                        UIManager:show(InfoMessage:new{ text = ok and _("Connected. Choose Get books to browse the library.") or err })
                    end
                    if not NetworkMgr:willRerunWhenOnline(go) then go() end
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Shelfmark:post(login, path, body, patience)
    local ok, payload = pcall(json.encode, body)
    if not ok or not payload then return nil, _("The highlights couldn't be prepared for sending.") end
    return self:request(login, "POST", path, payload, patience)
end

-- patience: seconds to wait for an answer, for the few things that take a while.
function Shelfmark:request(login, method, path, payload, patience)
    local sink = {}
    socketutil:set_timeout(patience or 5, patience or 20)
    local called, code = pcall(function()
        return socket.skip(1, http.request{
            url = login.server .. path,
            method = method,
            source = payload and ltn12.source.string(payload),
            sink = ltn12.sink.table(sink),
            headers = {
                ["Content-Type"] = payload and "application/json",
                ["Content-Length"] = payload and tostring(#payload),
                ["x-auth-user"] = login.username,
                ["x-auth-key"] = login.userkey,
            },
        })
    end)
    socketutil:reset_timeout()
    if not called or type(code) ~= "number" then
        logger.warn("Shelfmark: request failed:", code)
        return nil, _("Shelfmark couldn't be reached. Check Wi-Fi and try again.")
    end
    local text = table.concat(sink)
    local decoded, answer = pcall(json.decode, text)
    if code == 200 and decoded and type(answer) == "table" then
        return answer
    elseif code == 401 then
        return nil, login.username == "guest" and _("Shelfmark didn't accept the guest password. Ask for the current one.")
            or _("Shelfmark didn't accept the login. Log in again under Progress sync.")
    elseif code == 404 then
        return nil, decoded and type(answer) == "table" and answer.message
            or _("That address isn't a Shelfmark library."), 404
    end
    logger.warn("Shelfmark: unexpected answer", code)
    return nil, T(_("Shelfmark couldn't do that (error %1)."), code)
end

-- What a book calls itself, without opening it. Falls back to a file name like "Title - Author".
function Shelfmark:describe(path, digest, props)
    if not props and self.ui.bookinfo then
        local ok, found = pcall(self.ui.bookinfo.getDocProps, self.ui.bookinfo, path, nil, true)
        props = ok and found
    end
    local title, authors = props and props.title, props and props.authors
    if not title or title == "" or not authors or authors == "" then
        local name = path:match("([^/]+)%.[^.]+$") or ""
        local before, after = name:match("^(.+) %- (.-)$")
        title = title and title ~= "" and title or before or name
        authors = authors and authors ~= "" and authors or after
    end
    return { document = digest, title = title, authors = authors }
end

-- Tells Shelfmark which of its books these copies are. Returns document id -> its file there.
function Shelfmark:match(login, copies)
    local linked = {}
    for first = 1, #copies, 300 do
        local answer, err = self:post(login, "/syncs/match", { copies = { unpack(copies, first, math.min(first + 299, #copies)) } })
        if not answer then return nil, err end
        for document, file in pairs(answer.linked or {}) do linked[document] = file end
    end
    return linked
end

-- Asks for something about the open book. If this copy is new to Shelfmark, links it first.
function Shelfmark:askAboutBook(login, digest, ask)
    local answer, err, code = ask()
    if code ~= 404 then return answer, err end
    local linked, why = self:match(login, { self:describe(self.document.file, digest, self.ui.doc_props) })
    if not linked then return nil, why end
    if linked[digest] then return ask() end
    return nil, _("Shelfmark isn't sure which book this is."), 404
end

function Shelfmark:digest()
    return self.ui.doc_settings:readSetting("partial_md5_checksum") or util.partialMD5(self.document.file)
end

-- For a copy that title and author couldn't settle.
function Shelfmark:askWhichBook(again)
    local dialog
    local function run(action)
        return function()
            UIManager:close(dialog)
            UIManager:nextTick(function()
                local login = self:ownerLogin()
                if login then action(login) end
            end)
        end
    end
    dialog = ButtonDialog:new{
        title = _("Shelfmark isn't sure which book this is. Is it already in your library?"),
        buttons = {
            { { text = _("Yes, choose it"), callback = run(function(login) self:chooseMatch(login, again) end) } },
            { { text = _("No, add this copy"), callback = run(function(login)
                local path = self.document.file
                local result, err = self:upload(login, { digest = self:digest(), path = path, name = path:match("[^/]+$"),
                                                         size = lfs.attributes(path, "size") })
                if result then again() else UIManager:show(InfoMessage:new{ text = err }) end
            end) } },
            { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } },
        },
    }
    self.which_dialog = dialog
    UIManager:show(dialog)
end

function Shelfmark:chooseMatch(login, again)
    local answer, err = self:request(login, "GET", "/syncs/books")
    if not answer then
        UIManager:show(InfoMessage:new{ text = err })
        return
    end
    local items = {}
    for i, b in ipairs(answer.books or {}) do table.insert(items, { text = titleOf(b), book = b }) end
    table.sort(items, function(a, b) return a.text:lower() < b.text:lower() end)
    self.match_menu = self:showList(_("Which book is this?"), self.ui.doc_props and self.ui.doc_props.display_title, items, function(item, menu)
        UIManager:close(menu)
        local digest = self:digest()
        local copy = self:describe(self.document.file, digest, self.ui.doc_props)
        copy.chosen = item.book.id
        local linked, why = self:match(login, { copy })
        if linked and linked[digest] then again() else
            UIManager:show(InfoMessage:new{ text = why or _("That book is no longer in Shelfmark.") })
        end
    end)
end

-- Is this the same passage here as where it was highlighted? Copies of a book can differ.
function Shelfmark:fits(item)
    if not (self.document:isXPointerInDocument(item.pos0) and self.document:isXPointerInDocument(item.pos1)) then
        return false
    end
    if not item.text or item.text == "" then return true end
    local function letters(s) return (s:gsub("%s+", ""):gsub("\194\160", ""):gsub("\194\173", "")) end
    local found = self.document:getTextFromXPointers(item.pos0, item.pos1)
    return found ~= nil and letters(found) == letters(item.text)
end

function Shelfmark:apply(plan)
    local annotation = self.ui.annotation
    local count, misfits = 0, 0
    local function indexOf(item)
        for i, v in ipairs(annotation.annotations) do
            if v == item then return i end
        end
    end
    for _, item in ipairs(plan.remove) do
        local index = indexOf(item)
        if index then
            self.ui.bookmark:removeItemByIndex(index)
            count = count + 1
        end
    end
    for _, change in ipairs(plan.update) do
        local item = change.item
        item.note, item.color, item.drawer = change.note, change.color, change.drawer
        item.datetime_updated = change.datetime_updated
        count = count + 1
    end
    for _, item in ipairs(plan.add) do
        if self.ui.rolling and self:fits(item) then
            local datetime, datetime_updated = item.datetime, item.datetime_updated
            local index = annotation:addItem(item)
            self.ui:handleEvent(Event:new("AnnotationsModified",
                { item, nb_highlights_added = 1, index_modified = index }))
            -- Some versions stamp both with the current time.
            item.datetime, item.datetime_updated = datetime, datetime_updated
            count = count + 1
        elseif self.ui.rolling then
            misfits = misfits + 1
        end
    end
    if count > 0 then
        if self.view.resetHighlightBoxesCache then self.view:resetHighlightBoxesCache() end
        UIManager:setDirty(self.dialog, "ui")
    end
    return count, misfits
end

-- closing: the highlights are already saved by then, so only send ours. Theirs arrive on next open.
function Shelfmark:sync(closing)
    local login = self:ownerLogin()
    if not login then return nil, _("The Progress sync login has changed. Disconnect Shelfmark, then connect again.") end
    local settings = self.ui.doc_settings
    local digest = self:digest()
    local annotations = self.ui.annotation and self.ui.annotation.annotations
    if not digest or not annotations then return nil, _("This book's highlights can't be synced.") end

    local last = settings:readSetting(SETTING) or {}
    local changed, deleted = Merge.changes(annotations, last.base or {})
    local summary = settings:readSetting("summary") or {}
    local status = Merge.statusToSend(summary.status, last.status)
    if closing and #changed == 0 and #deleted == 0 and not status then return { sent = 0, received = 0, misfits = 0 } end
    local answer, err, code = self:askAboutBook(login, digest, function()
        return self:post(login, "/syncs/annotations", {
            document = digest,
            device = Device.model,
            now = os.time(),
            changed = changed,
            deleted = deleted,
            status = status,
        })
    end)
    if not answer then return nil, err, code end

    local received, misfits = 0, 0
    if not closing then
        self.applying = true
        local ok, a, b = pcall(self.apply, self, Merge.plan(annotations, answer))
        self.applying = false
        if not ok then
            logger.err("Shelfmark: couldn't apply highlights:", a)
            return nil, _("Shelfmark couldn't update the highlights in this book.")
        end
        received, misfits = a, b
        -- "new" means nothing here: KOReader counts any open book as being read.
        if answer.status and answer.status ~= "new" and answer.status ~= summary.status then
            summary.status = answer.status
            summary.modified = os.date("%Y-%m-%d")
            settings:saveSetting("summary", summary)
            local ok_list, BookList = pcall(require, "ui/widget/booklist")
            if ok_list and BookList.setBookInfoCacheProperty then
                BookList.setBookInfoCacheProperty(self.document.file, "status", summary.status)
            end
            received = received + 1
        end
    end
    -- Kept in the same file as the highlights, so the two can't disagree after a crash or a reset.
    settings:saveSetting(SETTING, { base = Merge.base(annotations, answer), status = summary.status })
    if closing then settings:flush() else self.ui:saveSettings() end
    self.pending = false
    return { sent = #changed + #deleted + (status and 1 or 0), received = received, misfits = misfits }
end

-- Books read on this device, so that time spent in other copies counts too.
function Shelfmark:matchStatistics()
    local path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    local login = self:ownerLogin()
    if not login or lfs.attributes(path, "mode") ~= "file" then return end
    local conn = SQ3.open(path, "ro")
    local ok, rows = pcall(conn.exec, conn, "SELECT md5, title, authors FROM book WHERE md5 <> '' AND title <> '' AND total_read_time > 0;")
    conn:close()
    local copies = {}
    for i = 1, ok and rows and #rows[1] or 0 do
        table.insert(copies, { document = rows[1][i], title = rows[2][i], authors = rows[3][i] })
    end
    self:match(login, copies)
end

-- Reading time per book and day, from KOReader's own statistics. everything: start over,
-- for books that weren't in Shelfmark the last time.
function Shelfmark:syncStatistics(everything)
    local path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    if lfs.attributes(path, "mode") ~= "file" then return end
    local login = self:ownerLogin()
    if not login then return end
    local last = G_reader_settings:readSetting("shelfmark_statistics") or {}
    local since = not everything and last.server == login.server and last.since or 0
    local now = os.date("*t")
    local today = os.time{ year = now.year, month = now.month, day = now.day, hour = 0 }

    local conn = SQ3.open(path, "ro")
    local ok, rows = pcall(conn.exec, conn, string.format([[
        SELECT md5, day, SUM(seconds), SUM(1.0 / total_pages), MIN(first), MAX(last) FROM (
            SELECT id_book, strftime('%%Y-%%m-%%d', start_time, 'unixepoch', 'localtime') AS day, page, total_pages,
                   SUM(duration) AS seconds, MIN(start_time) AS first, MAX(start_time + duration) AS last
            FROM page_stat_data WHERE start_time >= %d AND total_pages > 0
            GROUP BY id_book, day, page, total_pages
        ) JOIN book ON book.id = id_book
        WHERE md5 IS NOT NULL AND md5 <> '' GROUP BY md5, day ORDER BY day;]], since))
    conn:close()
    if not ok then
        logger.warn("Shelfmark: couldn't read the statistics:", rows)
        return
    end

    local batch = {}
    local function send()
        if #batch == 0 then return true end
        local answer = self:post(login, "/syncs/statistics", {
            device_id = G_reader_settings:readSetting("device_id") or "koreader",
            days = batch,
        })
        batch = {}
        return answer ~= nil
    end
    for i = 1, rows and #rows[1] or 0 do
        table.insert(batch, { document = rows[1][i], day = rows[2][i], seconds = tonumber(rows[3][i]),
                              fraction = tonumber(rows[4][i]), first = tonumber(rows[5][i]), last = tonumber(rows[6][i]) })
        if #batch == 500 and not send() then return end
    end
    if send() then
        G_reader_settings:saveSetting("shelfmark_statistics", { server = login.server, since = today })
    end
end

function Shelfmark:booksFolder()
    return G_reader_settings:readSetting("shelfmark_folder")
        or G_reader_settings:readSetting("home_dir") or Device.home_dir or lfs.currentdir()
end

-- Calls visit(path, attributes) for every file in the books folder and the home folder.
function Shelfmark:eachFile(visit)
    local seen = {}
    local function look(dir, depth)
        if seen[dir] or depth > 8 then return end
        seen[dir] = true
        local ok, iter, state = pcall(lfs.dir, dir)
        if not ok then return end
        for name in iter, state do
            if name:sub(1, 1) ~= "." and not name:match("%.sdr$") then
                local path = dir .. "/" .. name
                local attr = lfs.attributes(path)
                if attr and attr.mode == "directory" then
                    look(path, depth + 1)
                elseif attr and attr.mode == "file" then
                    visit(path, attr)
                end
            end
        end
    end
    look(self:booksFolder(), 0)
    local home = G_reader_settings:readSetting("home_dir")
    if home then look(home, 0) end
end

-- With several copies of a book, the one being read: opened, and furthest along.
local function preferred(paths)
    local best, furthest = paths[1], -1
    for i, path in ipairs(paths) do
        local ok, read = pcall(function()
            return DocSettings:hasSidecarFile(path) and (DocSettings:open(path):readSetting("percent_finished") or 0)
        end)
        if ok and read and read > furthest then best, furthest = path, read end
    end
    return best
end

-- Like difference, but also recognises other copies of the same books, by title and author.
function Shelfmark:reconcile(login, books)
    local diff = self:difference(books)
    if login.username == "guest" or #diff.mine == 0 then return diff end
    local copies, by_file = {}, {}
    for i, item in ipairs(diff.mine) do table.insert(copies, self:describe(item.path, item.digest)) end
    for i, b in ipairs(books) do by_file[b.id] = b end
    local found = false
    for document, file in pairs(self:match(login, copies) or {}) do
        if by_file[file] then
            table.insert(by_file[file].documents, document)
            found = true
        end
    end
    return found and self:difference(books) or diff
end

-- What's only here, what's only there, how many are in both, and where those are (book -> path).
function Shelfmark:difference(books)
    local owner = {} -- document id -> book
    for _, b in ipairs(books) do
        for _, d in ipairs(b.documents) do owner[d] = b end
    end
    local present, mine, both = {}, {}, 0
    local digests = {}
    self:eachFile(function(path, attr)
        local name = path:match("[^/]+$")
        if attr.size == 0 or not BOOK_TYPES[(name:match("%.([^.]+)$") or ""):lower()] then return end
        local version = path .. "|" .. attr.size .. "|" .. tostring(attr.modification)
        local digest = digests_seen[version] or util.partialMD5(path)
        if not digest then return end
        digests_seen[version] = digest
        if digests[digest] then return end -- the same file twice
        digests[digest] = true
        if not owner[digest] then
            table.insert(mine, { text = name, path = path, name = name, digest = digest, size = attr.size,
                                 mandatory = util.getFriendlySize(attr.size) })
        elseif not present[owner[digest]] then
            present[owner[digest]] = { path }
            both = both + 1
        else
            table.insert(present[owner[digest]], path)
        end
    end)
    table.sort(mine, function(a, b) return a.name:lower() < b.name:lower() end)
    local theirs = {}
    for _, b in ipairs(books) do
        if not present[b] then
            table.insert(theirs, { text = titleOf(b), book = b, size = b.size, mandatory = util.getFriendlySize(b.size) })
        end
    end
    local here = {}
    for b, paths in pairs(present) do here[b] = preferred(paths) end
    return { mine = mine, theirs = theirs, both = both, here = here, copies = present }
end

function Shelfmark:showList(title, subtitle, items, select, with_covers)
    local menu
    menu = (with_covers and CoverMenu or Menu):new{
        view = with_covers and (G_reader_settings:readSetting("shelfmark_view") or "covers") or nil,
        fetch = with_covers and function(url, path) return self:fetchCover(url, path) end,
        title_bar_left_icon = with_covers and "appbar.menu",
        onLeftButtonTap = with_covers and function() self:chooseView(menu) end,
        title = title,
        subtitle = subtitle,
        item_table = items,
        is_borderless = true,
        is_popout = false,
        title_bar_fm_style = true,
        width = Device.screen:getWidth(),
        height = Device.screen:getHeight(),
        onMenuSelect = function(this, item)
            select(item, this)
            return true
        end,
    }
    menu.close_callback = function() UIManager:close(menu) end
    UIManager:show(menu)
    return menu
end

function Shelfmark:chooseView(menu)
    local dialog
    local buttons = {}
    for i, choice in ipairs{ { "list", _("Detailed list with metadata, no images") }, { "details", _("Detailed list with cover images and metadata") }, { "covers", _("Mosaic with cover images") } } do
        table.insert(buttons, { {
            text = choice[2] .. (menu.view == choice[1] and "  \u{2713}" or ""),
            callback = function()
                UIManager:close(dialog)
                G_reader_settings:saveSetting("shelfmark_view", choice[1])
                menu:setView(choice[1])
            end,
        } })
    end
    dialog = ButtonDialog:new{ title = _("Display mode"), buttons = buttons }
    self.view_dialog = dialog
    UIManager:show(dialog)
end

function Shelfmark:fetchCover(url, path)
    local file = io.open(path .. ".part", "wb")
    if not file then return false end
    socketutil:set_timeout(5, 15)
    local called, code = pcall(function()
        return socket.skip(1, http.request{ url = url, sink = ltn12.sink.file(file) })
    end)
    socketutil:reset_timeout()
    pcall(file.close, file)
    if called and code == 200 and os.rename(path .. ".part", path) then return true end
    os.remove(path .. ".part")
    return false
end

function Shelfmark:compare()
    if NetworkMgr:willRerunWhenOnline(function() self:compare() end) then return end
    local login = self:ownerLogin()
    if not login then
        UIManager:show(InfoMessage:new{ text = _("The Progress sync login has changed. Disconnect Shelfmark, then connect again.") })
        return
    end
    local busy = InfoMessage:new{ text = _("Comparing books\u{2026}") }
    UIManager:show(busy)
    UIManager:forceRePaint()
    local answer, err = self:request(login, "GET", "/syncs/books")
    local diff = answer and self:reconcile(login, answer.books or {})
    UIManager:close(busy)
    if not diff then
        UIManager:show(InfoMessage:new{ text = err })
        return
    end
    self.compare_menu = self:showList(_("This device and Shelfmark"), T(_("%1 books in both"), diff.both), {
        { text = _("Only in Shelfmark"), mandatory = tostring(#diff.theirs), books = diff.theirs, all = _("Download all %1 (%2)"), copy = "download" },
        { text = _("Only on this device"), mandatory = tostring(#diff.mine), books = diff.mine, all = _("Add all %1 to Shelfmark (%2)"), copy = "upload" },
    }, function(side, parent)
        if #side.books == 0 then
            UIManager:show(InfoMessage:new{ text = _("None. This side is complete."), timeout = 3 })
            return
        end
        local size = 0
        for i, b in ipairs(side.books) do size = size + b.size end
        local items = { { text = T(side.all, #side.books, util.getFriendlySize(size)), bold = true, everything = true } }
        for i, b in ipairs(side.books) do table.insert(items, b) end
        self:showList(side.text, _("Tap one to copy it across"), items, function(item, menu)
            local chosen = item.everything and side.books or { item }
            UIManager:show(ConfirmBox:new{
                text = item.everything and (item.text .. "?")
                    or T(side.copy == "upload" and _("Add %1 to Shelfmark?") or _("Download %1?"), item.text),
                ok_text = side.copy == "upload" and _("Add") or _("Download"),
                ok_callback = function()
                    UIManager:close(menu)
                    UIManager:close(parent)
                    Trapper:wrap(function() self:copyAcross(login, side.copy, chosen) end)
                end,
            })
        end)
    end)
end

-- One book at a time; tapping the message offers to stop. Whatever is done by then stays done.
function Shelfmark:copyAcross(login, direction, items, quiet)
    local done, copies, failed = 0, 0, {}
    for i, item in ipairs(items) do
        local go_on = Trapper:info(T(direction == "upload" and _("Adding %1 of %2 to Shelfmark:\n%3") or _("Downloading %1 of %2:\n%3"), i, #items, item.text))
        if not go_on then break end
        local result, err
        if direction == "upload" then
            result, err = self:upload(login, item)
        else
            result, err = self:download(login, item.book)
        end
        if result then
            done = done + 1
            if result == "copy" then copies = copies + 1 end
        else
            table.insert(failed, item.text .. "\n" .. err)
        end
    end
    if quiet then return done, failed end
    Trapper:clear()
    if self.ui.file_chooser then self.ui.file_chooser:refreshPath() end
    local text = T(_("%1 of %2 copied."), done, #items)
    if copies > 0 then text = text .. "\n\n" .. T(_("%1 were another copy of a book already in Shelfmark, and were added to that book."), copies) end
    if #failed > 0 then
        text = text .. "\n\n" .. T(_("%1 didn't work:"), #failed) .. "\n" .. table.concat(failed, "\n", 1, math.min(#failed, 3))
    end
    UIManager:show(InfoMessage:new{ text = text })
    return done, failed
end

function Shelfmark:sendEverything()
    if NetworkMgr:willRerunWhenOnline(function() self:sendEverything() end) then return end
    local login = self:ownerLogin()
    local busy = InfoMessage:new{ text = _("Comparing books\u{2026}") }
    UIManager:show(busy)
    UIManager:forceRePaint()
    local answer, err
    if login then
        answer, err = self:request(login, "GET", "/syncs/books")
    else
        err = _("The Progress sync login has changed. Disconnect Shelfmark, then connect again.")
    end
    local diff = answer and self:reconcile(login, answer.books or {})
    UIManager:close(busy)
    if not diff then
        UIManager:show(InfoMessage:new{ text = err })
        return
    end
    local dialog
    local function choice(text, add)
        return { {
            text = text,
            callback = function()
                UIManager:close(dialog)
                Trapper:wrap(function() self:sendAll(login, diff, add) end)
            end,
        } }
    end
    local size = 0
    for i, b in ipairs(diff.mine) do size = size + b.size end
    local buttons = { choice(T(_("Send, for books in both (%1)"), diff.both)) }
    if #diff.mine > 0 then
        table.insert(buttons, 1, choice(T(_("Send, and add missing books (%1, %2)"), #diff.mine, util.getFriendlySize(size)), true))
    end
    table.insert(buttons, { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } })
    dialog = ButtonDialog:new{
        title = _("Send highlights, notes, status, reading time and progress from this device? Its progress and status replace the ones in Shelfmark."),
        buttons = buttons,
    }
    self.send_dialog = dialog
    UIManager:show(dialog)
end

function Shelfmark:sendAll(login, diff, add)
    local failed = {}
    if add then
        local done
        done, failed = self:copyAcross(login, "upload", diff.mine, true)
        local answer = self:request(login, "GET", "/syncs/books")
        if answer then diff = self:reconcile(login, answer.books or {}) end
    end
    if self.ui.document then self.ui:saveSettings() end
    local list = {}
    for book, paths in pairs(diff.copies) do table.insert(list, { book = book, paths = paths }) end
    table.sort(list, function(a, b) return a.book.title < b.book.title end)
    local books, highlights, old, stopped = 0, 0, 0, false
    for i, entry in ipairs(list) do
        if not Trapper:info(T(_("Sending %1 of %2:\n%3"), i, #list, entry.book.title)) then
            stopped = true
            break
        end
        local sent_any, problem = false, nil
        for j, path in ipairs(entry.paths) do
            local sent, err, outdated = self:sendBook(login, path, path == diff.here[entry.book])
            if sent then
                sent_any = true
                highlights = highlights + sent
            end
            problem = problem or err
            if outdated then old = old + 1 end
        end
        if sent_any then books = books + 1 end
        if problem then table.insert(failed, entry.book.title .. "\n" .. problem) end
    end
    if not stopped then
        self:matchStatistics()
        self:syncStatistics(true)
    end
    Trapper:clear()
    local text = T(_("Books sent: %1\nNew or changed highlights and notes: %2\n\nBooks you've never opened here have nothing to send."), books, highlights)
    if stopped then text = text .. "\n\n" .. _("You stopped before the end. Sending again carries on without duplicates.") end
    if old > 0 then
        text = text .. "\n\n" .. T(_("%1 have highlights from an older KOReader. Open each of those once, then send again."), old)
    end
    if #failed > 0 then
        text = text .. "\n\n" .. T(_("%1 didn't work:"), #failed) .. "\n" .. table.concat(failed, "\n", 1, math.min(#failed, 3))
    end
    UIManager:show(InfoMessage:new{ text = text })
    self.sent_summary = text
end

local function lastRead(path)
    local ok, time = pcall(function()
        for i, item in ipairs(require("readhistory").hist) do
            if item.file == path then return item.time end
        end
    end)
    return ok and time or nil
end

-- One book from its saved settings, without opening it. Returns how many highlights changed,
-- or nil if it was never opened; then an error; then whether its highlights are in an old format.
function Shelfmark:sendBook(login, path, is_main)
    local open_now = self.ui.document and self.document.file == path
    if not open_now and not DocSettings:hasSidecarFile(path) then return end
    local settings = open_now and self.ui.doc_settings or DocSettings:open(path)
    local digest = util.partialMD5(path)
    local annotations = settings:readSetting("annotations")
    local before = settings:readSetting("bookmarks")
    local outdated = not annotations and type(before) == "table" and #before > 0
    annotations = annotations or {}
    local last = settings:readSetting(SETTING) or {}
    local changed, deleted = Merge.changes(annotations, last.base or {})
    local summary = settings:readSetting("summary") or {}
    local percent = settings:readSetting("percent_finished")
    if not percent and #changed == 0 and #deleted == 0 and not summary.status then return nil, nil, outdated end
    local read_at = lastRead(path)
    local answer, err = self:post(login, "/syncs/annotations", {
        document = digest,
        device = Device.model,
        now = os.time(),
        changed = changed,
        deleted = deleted,
        status = is_main and summary.status or nil,
        read_at = read_at,
    })
    if not answer then return nil, err, outdated end
    settings:saveSetting(SETTING, { base = Merge.base(annotations, answer), status = is_main and summary.status or last.status })
    settings:flush()
    -- After the status, because marking a book as being read again starts it from the beginning.
    if is_main and percent and percent > 0 then
        local ok, payload = pcall(json.encode, {
            document = digest,
            progress = tostring(settings:readSetting("last_xpointer") or settings:readSetting("last_page") or ""),
            percentage = percent,
            device = Device.model,
            device_id = G_reader_settings:readSetting("device_id"),
            read_at = read_at,
        })
        if ok then answer, err = self:request(login, "PUT", "/syncs/progress", payload) end
        if not ok or not answer then return #changed, err or _("Its progress couldn't be sent."), outdated end
    end
    return #changed + #deleted, nil, outdated
end

-- Brings the status of every book that's in both places in step, without opening them.
-- By itself it goes by exact copies only; asked to, it also looks for other copies by title and author.
function Shelfmark:syncStatuses(login, thorough)
    local answer, err = self:request(login, "GET", "/syncs/books")
    if not answer then return nil, err end
    local books = answer.books or {}
    local diff = thorough and self:reconcile(login, books) or self:difference(books)
    local ok_list, BookList = pcall(require, "ui/widget/booklist")
    local result = { sent = 0, received = 0 }
    for book, path in pairs(diff.here) do
        local opened = DocSettings:hasSidecarFile(path)
        if opened or (book.status and book.status ~= "new") then
            local settings = DocSettings:open(path)
            local summary = settings:readSetting("summary") or {}
            local last = settings:readSetting(SETTING) or {}
            local step = Merge.settleStatus(summary.status, last.status, book.status, summary.modified,
                book.status_at and os.date("%Y-%m-%d", book.status_at))
            if step == "send" then
                local digest = util.partialMD5(path)
                local reply, problem = self:post(login, "/syncs/annotations", {
                    document = digest,
                    device = Device.model,
                    now = os.time(),
                    changed = {},
                    deleted = {},
                    status = summary.status,
                    read_at = lastRead(path),
                })
                if not reply then return nil, problem end
                result.sent = result.sent + 1
            elseif step == "take" then
                summary.status = book.status
                summary.modified = os.date("%Y-%m-%d")
                settings:saveSetting("summary", summary)
                result.received = result.received + 1
            end
            -- Remember what both sides agree on, so a later change on either is recognised.
            if step or (summary.status == book.status and last.status ~= summary.status) then
                last.status = summary.status
                settings:saveSetting(SETTING, last)
                settings:flush()
            end
            if step == "take" and ok_list and BookList.setBookInfoCacheProperty then
                BookList.setBookInfoCacheProperty(path, "status", summary.status)
            end
        end
    end
    statuses_checked = os.time()
    if result.received > 0 and self.ui.file_chooser then self.ui.file_chooser:refreshPath() end
    return result
end

function Shelfmark:syncStatusesNow()
    local login = self:ownerLogin()
    if not login then
        UIManager:show(InfoMessage:new{ text = _("The Progress sync login has changed. Disconnect Shelfmark, then connect again.") })
        return
    end
    local busy = InfoMessage:new{ text = _("Syncing the status of every book\u{2026}") }
    UIManager:show(busy)
    UIManager:forceRePaint()
    local ok, result, err = pcall(self.syncStatuses, self, login, true)
    UIManager:close(busy)
    if not ok then
        logger.err("Shelfmark: couldn't sync statuses:", result)
        result, err = nil, _("Shelfmark couldn't sync the status of your books.")
    end
    UIManager:show(InfoMessage:new{
        text = not result and err
            or result.sent + result.received == 0 and _("The status of every book is up to date.")
            or T(_("Book status synced: %1 sent, %2 received."), result.sent, result.received),
    })
end

-- Returns "added", "copy" (another file of a book that's there) or "known".
function Shelfmark:upload(login, item)
    local answer, err = self:post(login, "/syncs/upload", { document = item.digest })
    if not answer then return nil, err end
    if not answer.url then return answer.result end
    local file = io.open(item.path, "rb")
    if not file then return nil, _("The file can't be read.") end
    local sink = {}
    socketutil:set_timeout(30, 600)
    local called, code = pcall(function()
        return socket.skip(1, http.request{
            url = answer.url,
            method = "POST",
            source = ltn12.source.file(file), -- closes the file at the end
            sink = ltn12.sink.table(sink),
            headers = { ["Content-Type"] = "application/octet-stream", ["Content-Length"] = tostring(item.size) },
        })
    end)
    socketutil:reset_timeout()
    pcall(file.close, file)
    local decoded, stored = pcall(json.decode, table.concat(sink))
    if not called or code ~= 200 or not decoded or type(stored) ~= "table" or not stored.storageId then
        logger.warn("Shelfmark: upload failed:", code)
        return nil, _("The upload didn't finish. Check Wi-Fi and try again.")
    end
    answer, err = self:post(login, "/syncs/books", { document = item.digest, storageId = stored.storageId, name = item.name }, 90)
    return answer and answer.result, err
end

function Shelfmark:showBooks()
    if NetworkMgr:willRerunWhenOnline(function() self:showBooks() end) then return end
    local login = self:getLogin()
    local answer, err, here
    if login then
        local busy = InfoMessage:new{ text = _("Opening your library\u{2026}") }
        UIManager:show(busy)
        UIManager:forceRePaint()
        answer, err = self:request(login, "GET", "/syncs/books")
        here = answer and self:reconcile(login, answer.books or {}).here
        UIManager:close(busy)
    else
        err = _("The Progress sync login has changed. Disconnect Shelfmark, then connect again.")
    end
    if not answer then
        UIManager:show(InfoMessage:new{ text = err })
        return
    end
    local books = answer.books or {}
    local items = {}
    for i, b in ipairs(books) do -- not "_", which would hide the translation function
        local path = here[b]
        local item = { text = titleOf(b), book = b, path = path }
        item.mandatory = path and _("On this device") or util.getFriendlySize(b.size)
        table.insert(items, item)
    end
    if #items == 0 then
        UIManager:show(InfoMessage:new{ text = _("This Shelfmark library is empty.") })
        return
    end
    CoverMenu.tidy(books)
    -- The list stays open, to get several books in a row.
    self.books_menu = self:showList(_("Shelfmark library"), T(_("%1 books, newest first"), #items), items,
        function(item, menu) self:chooseBook(login, item, menu) end, true)
end

function Shelfmark:chooseBook(login, item, menu)
    if item.path then return self:openBook(item, menu) end
    local busy = InfoMessage:new{ text = T(_("Downloading %1\u{2026}"), item.book.title) }
    UIManager:show(busy)
    UIManager:forceRePaint()
    local path, err = self:download(login, item.book)
    UIManager:close(busy)
    if not path then
        UIManager:show(InfoMessage:new{ text = err })
        return
    end
    item.path = path
    item.mandatory = _("On this device")
    menu:updateItems()
    if self.ui.file_chooser then self.ui.file_chooser:refreshPath() end
    self:openBook(item, menu)
end

function Shelfmark:openBook(item, menu)
    UIManager:show(ConfirmBox:new{
        text = T(_("%1 is on this device. Would you like to read the downloaded book now?"), item.book.title),
        ok_text = _("Read now"),
        cancel_text = _("Read later"),
        ok_callback = function()
            UIManager:close(menu)
            if self.ui.document then
                self.ui:switchDocument(item.path)
            else
                self.ui:openFile(item.path)
            end
        end,
    })
end

-- Downloads beside the final name and only renames once the file is known to be whole.
function Shelfmark:download(login, book)
    local answer, err = self:request(login, "GET", "/syncs/books/" .. book.id)
    if not answer then return nil, err end
    local folder = self:booksFolder()
    local name = book.title
    if book.authors[1] and not name:find(book.authors[1], 1, true) then name = name .. " - " .. book.authors[1] end
    -- Titles come from metadata, so keep anything path-like out of the file name.
    name = util.getSafeFilename((name:gsub("[/\\%c]", " ")), folder, 180):gsub("^[%s%.]+", "")
    if name == "" then name = "Book" end
    local ext = book.format:lower():gsub("[^%w]", "")
    local path = folder .. "/" .. name .. "." .. ext
    local n = 1
    while lfs.attributes(path, "mode") do -- a different book or edition with the same name
        n = n + 1
        path = string.format("%s/%s (%d).%s", folder, name, n, ext)
    end
    local part = path .. ".part"
    local file, why = io.open(part, "wb")
    if not file then
        logger.warn("Shelfmark: can't write", part, why)
        return nil, T(_("Can't save to %1. Choose another download folder."), folder)
    end
    socketutil:set_timeout(15, 600)
    local called, code = pcall(function()
        return socket.skip(1, http.request{ url = answer.url, sink = ltn12.sink.file(file) })
    end)
    socketutil:reset_timeout()
    pcall(file.close, file)
    if not called or code ~= 200 or lfs.attributes(part, "size") ~= book.size then
        logger.warn("Shelfmark: download failed:", code)
        os.remove(part)
        return nil, _("The book didn't download completely. Check Wi-Fi and free space, then try again.")
    end
    if not os.rename(part, path) then
        os.remove(part)
        return nil, T(_("Can't save to %1. Choose another download folder."), folder)
    end
    return path
end

-- Every device's place in the open book. Tapping one goes there.
function Shelfmark:showPlaces()
    if NetworkMgr:willRerunWhenOnline(function() self:showPlaces() end) then return end
    local login = self:ownerLogin()
    local answer, err, code
    if login then
        local digest = self:digest()
        answer, err, code = self:askAboutBook(login, digest, function() return self:request(login, "GET", "/syncs/places/" .. digest) end)
    else
        err = _("The Progress sync login has changed. Disconnect Shelfmark, then connect again.")
    end
    if code == 404 then return self:askWhichBook(function() self:showPlaces() end) end
    if not answer or #answer.places == 0 then
        UIManager:show(InfoMessage:new{ text = err or _("No device has synced progress for this book yet. For this one, use Progress sync.") })
        return
    end
    local items = {}
    for i, p in ipairs(answer.places) do
        local name = p.deviceId == G_reader_settings:readSetting("device_id") and T(_("%1 (this one)"), p.name) or p.name
        table.insert(items, {
            text = name .. "  " .. os.date("%Y-%m-%d %H:%M", p.timestamp),
            mandatory = string.format("%d%%", math.floor(p.percentage * 100 + 0.5)),
            place = p,
        })
    end
    self.places_menu = self:showList(_("Where each device is"), _("Tap one to go there"), items, function(item, menu)
        UIManager:close(menu)
        self:goToPlace(item.place)
    end)
end

function Shelfmark:goToPlace(place)
    if self.ui.link then self.ui.link:addCurrentLocationToStack() end -- so Back returns here
    -- Another copy of the book can have the same address on a different page.
    local page = self.document:isXPointerInDocument(place.progress) and self.document:getPageFromXPointer(place.progress)
    if page and math.abs(page / self.document:getPageCount() - place.percentage) < 0.03 then
        self.ui:handleEvent(Event:new("GotoXPointer", place.progress))
    else
        self.ui:handleEvent(Event:new("GotoPercent", place.percentage * 100))
    end
end

function Shelfmark:syncNow()
    if NetworkMgr:willRerunWhenOnline(function() self:syncNow() end) then return end
    if not self.ui.document then return self:syncStatusesNow() end
    local result, err, code = self:sync()
    if code == 404 then return self:askWhichBook(function() self:syncNow() end) end
    if result then
        self:matchStatistics()
        self:syncStatistics(true)
    end
    local text = err
    if result then
        text = result.sent + result.received == 0 and _("Everything is up to date.")
            or T(_("Synced: %1 changes sent, %2 received."), result.sent, result.received)
        if result.misfits > 0 then
            text = text .. "\n\n" .. T(_("%1 couldn't be placed, because this copy of the book is different. They're still in Shelfmark."), result.misfits)
        end
    end
    UIManager:show(InfoMessage:new{ text = text })
end

-- Never turns Wi-Fi on and never interrupts: whatever is missed goes with the next sync.
function Shelfmark:autoSync(closing)
    UIManager:unschedule(self.sync_task)
    if not self:isAutomatic() or not self:ownerLogin() or not NetworkMgr:isOnline() then return end
    if not self.ui.document then
        if not self.ui.file_chooser or os.time() - statuses_checked < STATUS_WAIT then return end
        statuses_checked = os.time() -- even if it fails, so it isn't tried over and over
        local ok, result, err = pcall(self.syncStatuses, self, self:ownerLogin())
        if not ok or err then logger.info("Shelfmark: automatic status sync skipped:", ok and err or result) end
        return
    end
    local ok, result, err = pcall(self.sync, self, closing)
    if ok and not closing then pcall(self.syncStatistics, self) end
    if not ok or err then logger.info("Shelfmark: automatic sync skipped:", ok and err or result) end
end

function Shelfmark:schedule(delay)
    UIManager:unschedule(self.sync_task)
    UIManager:scheduleIn(delay, self.sync_task)
end

function Shelfmark:onReaderReady()
    self:schedule(3)
end

function Shelfmark:onAnnotationsModified()
    if self.applying or not self.ui.document then return end
    self.pending = true
    self:schedule(QUIET_TIME)
end

function Shelfmark:onNetworkConnected()
    if self.ui.document or self.ui.file_chooser then self:schedule(3) end
end

function Shelfmark:onSuspend()
    if self.pending then self:autoSync() end
end

function Shelfmark:onCloseDocument()
    self:autoSync(true)
end

function Shelfmark:onCloseWidget()
    UIManager:unschedule(self.sync_task)
end

return Shelfmark
