--[[
Everything the updater does that isn't a screen: reading an update notice,
checking the download, and swapping plugin folders with a way back.

Folders used, all beside the plugins folder and never inside it:
  pluginupdater/staging    the new version while it is unpacked and checked
  pluginupdater/previous   the version before the last update, for undo
  pluginupdater/undone     what an undo or a changed choice replaces, until it is done
  pluginupdater/journal    exists only while folders are being swapped
]]
local lfs = require("libs/libkoreader-lfs")
local ffiUtil = require("ffi/util")
local Verify = require("updater_verify")

local Core = {
    FORMAT = 1,
    MAX_NOTICE = 64 * 1024,
    MAX_ZIP = 20 * 1024 * 1024,
    SELF = "pluginupdater.koplugin",
}

local function exists(path) return lfs.attributes(path, "mode") ~= nil end
local function isDir(path) return lfs.attributes(path, "mode") == "directory" end

function Core:new(o)
    -- o.plugins_dir, o.work_dir, o.key
    setmetatable(o, self)
    self.__index = self
    return o
end

function Core:path(...) return table.concat({ self.work_dir, ... }, "/") end

local function purge(path)
    if not exists(path) then return true end
    if not isDir(path) then return os.remove(path) end
    local ok, err = ffiUtil.purgeDir(path)
    if exists(path) then return nil, err or ("could not remove " .. path) end
    return ok
end

local function mkdir(path)
    if isDir(path) then return true end
    return lfs.mkdir(path)
end

local function goodName(name)
    return type(name) == "string" and name:match("^[%w_%-]+%.koplugin$") ~= nil
end

local function sync(path)
    pcall(ffiUtil.fsyncDirectory, path)
end

-- Runs a data-only Lua file (no access to any functions).
local function readData(path)
    local f = io.open(path, "r")
    if not f then return end
    local text = f:read("*a")
    f:close()
    if text:byte(1) == 27 then return end
    local chunk = loadstring(text)
    if not chunk then return end
    setfenv(chunk, {})
    local ok, data = pcall(chunk)
    if ok and type(data) == "table" then return data end
end

--- What is installed now: { version = number, plugins = { names } }
function Core:installed()
    local pack = readData(self.plugins_dir .. "/" .. self.SELF .. "/pack.lua") or {}
    return {
        version = tonumber(pack.version) or 0,
        plugins = type(pack.plugins) == "table" and pack.plugins or {},
    }
end

--- Reads a downloaded update notice. Line 1 is the signature, the rest is JSON.
function Core:parseNotice(text)
    if type(text) ~= "string" or #text > self.MAX_NOTICE then return nil, "bad notice" end
    local sig, body = text:match("^(%x+)\r?\n(.+)$")
    if not sig then return nil, "bad notice" end
    if not Verify.signature(body, sig, self.key) then return nil, "bad signature" end
    local ok, n = pcall(require("json").decode, body)
    if not ok or type(n) ~= "table" then return nil, "bad notice" end
    if n.format ~= self.FORMAT then return nil, "newer format" end
    if type(n.version) ~= "number" or n.version < 1 or n.version % 1 ~= 0
        or type(n.size) ~= "number" or n.size < 1 or n.size > self.MAX_ZIP
        or type(n.sha256) ~= "string" or not n.sha256:match("^%x+$") or #n.sha256 ~= 64
        or type(n.plugins) ~= "table" or #n.plugins == 0 then
        return nil, "bad notice"
    end
    local has_self = false
    for _, name in ipairs(n.plugins) do
        if not goodName(name) then return nil, "bad notice" end
        has_self = has_self or name == self.SELF
    end
    if not has_self then return nil, "bad notice" end
    n.notes = type(n.notes) == "string" and n.notes or ""
    return n
end

function Core:checkZip(path, notice)
    if lfs.attributes(path, "size") ~= notice.size then return nil, "incomplete download" end
    local f = io.open(path, "rb")
    if not f then return nil, "cannot read download" end
    local data = f:read("*a")
    f:close()
    if Verify.sha256(data) ~= notice.sha256:lower() then return nil, "damaged download" end
    return true
end

local function mkdirs(root, rel)
    local path = root
    for part in rel:gmatch("[^/]+") do
        path = path .. "/" .. part
        if not mkdir(path) then return nil end
    end
    return true
end

--- Unpacks into the staging folder and makes sure it is a complete, loadable set.
function Core:stage(zip_path, notice)
    local staging = self:path("staging")
    local ok, err = purge(staging)
    if not ok then return nil, err end
    if not mkdir(staging) then return nil, "cannot create folder" end

    local allowed = {}
    for _, name in ipairs(notice.plugins) do allowed[name] = true end

    local Archiver = require("ffi/archiver")
    local arc = Archiver.Reader:new()
    if not arc:open(zip_path) then return nil, "cannot open download" end
    local function fail(msg) arc:close(); return nil, msg end
    local lua_files = {}
    for entry in arc:iterate() do
        local p = entry.path
        if p:find("\\", 1, true) or p:sub(1, 1) == "/" then return fail("unexpected file " .. p) end
        for part in p:gmatch("[^/]+") do
            if part == ".." or part == "." then return fail("unexpected file " .. p) end
        end
        if not allowed[p:match("^[^/]+") or ""] then return fail("unexpected file " .. p) end
        if entry.mode == "file" then
            local dir = p:match("^(.+)/[^/]+$")
            if not dir or not mkdirs(staging, dir) then return fail("cannot create folder") end
            if not arc:extractToPath(p, staging .. "/" .. p) then return fail("cannot unpack " .. p) end
            local size = lfs.attributes(staging .. "/" .. p, "size")
            if size ~= tonumber(entry.size) then return fail("cannot unpack " .. p) end
            if p:match("%.lua$") then lua_files[#lua_files + 1] = p end
        elseif entry.mode ~= "directory" then
            return fail("unexpected file " .. p)
        end
    end
    if arc.err then return fail("damaged download") end
    arc:close()

    for _, name in ipairs(notice.plugins) do
        for _, file in ipairs({ "main.lua", "_meta.lua" }) do
            if lfs.attributes(staging .. "/" .. name .. "/" .. file, "mode") ~= "file" then
                return nil, name .. " is incomplete"
            end
        end
    end
    for _, p in ipairs(lua_files) do
        -- Compiles without running: catches a broken file before it replaces a working one.
        if not loadfile(staging .. "/" .. p) then return nil, "broken file " .. p end
    end
    local pack = readData(staging .. "/" .. self.SELF .. "/pack.lua")
    if not pack or pack.version ~= notice.version then return nil, "version mismatch" end
    return true
end

function Core:_writeJournal(j)
    local tmp = self:path("journal.tmp")
    local f = io.open(tmp, "w")
    if not f then return nil end
    f:write("return ", require("dump")(j), "\n")
    pcall(ffiUtil.fsyncOpenedFile, f)
    f:close()
    os.remove(self:path("journal"))
    if not os.rename(tmp, self:path("journal")) then return nil end
    sync(self.work_dir)
    return true
end

-- Reverses a half-finished swap. Only ever moves folders, so neither version is lost.
function Core:_rollback(j)
    local all_ok = true
    for i = #j.steps, 1, -1 do
        local s = j.steps[i]
        local live = self.plugins_dir .. "/" .. s.name
        local kept, source = self:path(j.keep, s.name), self:path(j.from, s.name)
        local swapped = exists(kept) or not s.had_old
        if swapped and exists(live) then
            all_ok = not exists(source) and os.rename(live, source) and all_ok
        end
        if exists(kept) then
            all_ok = os.rename(kept, live) and all_ok
        end
    end
    sync(self.plugins_dir)
    if all_ok then os.remove(self:path("journal")) end
    return all_ok and true or false
end

--- Called at startup. Returns true if a swap was cut short and has been reversed.
function Core:recover()
    if not exists(self:path("journal")) then return false end
    local j = readData(self:path("journal"))
    if not j or type(j.steps) ~= "table" or not ((j.keep == "previous" and j.from == "staging")
                or (j.keep == "undone" and j.from == "staging")
                or (j.keep == "undone" and j.from == "previous")) then
        os.remove(self:path("journal"))
        return false
    end
    for _, s in ipairs(j.steps) do
        if not goodName(s.name) then os.remove(self:path("journal")); return false end
    end
    return self:_rollback(j)
end

-- Moves folders from work/<from> into the plugins folder, keeping what they
-- replace in work/<keep>. All of them move, or none do.
function Core:_swap(names, from, keep, remove)
    -- The undo marker goes first, so a half-deleted version is never offered.
    os.remove(self:path(keep, "undo.lua"))
    local ok, err = purge(self:path(keep))
    if not ok then return nil, err end
    if not mkdir(self:path(keep)) then return nil, "cannot create folder" end
    local steps = {}
    for _, name in ipairs(names) do
        steps[#steps + 1] = { name = name, had_old = exists(self.plugins_dir .. "/" .. name) }
    end
    for _, name in ipairs(remove or {}) do
        if exists(self.plugins_dir .. "/" .. name) then
            steps[#steps + 1] = { name = name, had_old = true, only_remove = true }
        end
    end
    -- The updater goes last: its pack.lua is what records the new version.
    table.sort(steps, function(a, b)
        local sa, sb = a.name == self.SELF, b.name == self.SELF
        if sa ~= sb then return sb end
        return a.name < b.name
    end)
    local j = { from = from, keep = keep, steps = steps }
    if not self:_writeJournal(j) then return nil, "cannot write to storage" end
    for _, s in ipairs(steps) do
        local live = self.plugins_dir .. "/" .. s.name
        if s.had_old then ok, err = os.rename(live, self:path(keep, s.name)) end
        if ok and not s.only_remove then ok, err = os.rename(self:path(from, s.name), live) end
        if not ok then
            self:_rollback(j)
            return nil, err or "cannot move folder"
        end
    end
    sync(self.plugins_dir)
    os.remove(self:path("journal"))
    sync(self.work_dir)
    return true
end

--- What a staged plugin calls itself: { title = string, about = string }
function Core:describe(name)
    local info = { title = name:gsub("%.koplugin$", ""), about = "" }
    local ok, meta = pcall(dofile, self:path("staging", name, "_meta.lua"))
    if ok and type(meta) == "table" then
        if type(meta.fullname) == "string" then info.title = meta.fullname end
        if type(meta.description) == "string" then info.about = meta.description end
    end
    return info
end

function Core:isInstalled(name)
    return exists(self.plugins_dir .. "/" .. name)
end

--- Plugins this notice offers that the installed version didn't know about.
function Core:newPlugins(notice)
    local known, new = {}, {}
    for _, name in ipairs(self:installed().plugins) do known[name] = true end
    for _, name in ipairs(notice.plugins) do
        if name ~= self.SELF and not known[name] and not self:isInstalled(name) then
            new[#new + 1] = name
        end
    end
    return new
end

function Core:discardStaged()
    return purge(self:path("staging"))
end

--- Installs what is staged. Without a choice only plugins already here are
--- updated. choice maps plugin names to true (have it) or false (remove it).
function Core:apply(notice, choice)
    choice = choice or {}
    local before = self:installed()
    if notice.version < before.version then return nil, "older version" end
    local same_version = notice.version == before.version
    local names, added, remove = {}, {}, {}
    for _, name in ipairs(notice.plugins) do
        local here = self:isInstalled(name)
        local want = here
        if choice[name] ~= nil then want = choice[name] end
        if name == self.SELF then want = true end
        if not want then
            if here then remove[#remove + 1] = name end
        elseif not (same_version and here) then
            names[#names + 1] = name
            if not here then added[#added + 1] = name end
        end
    end
    if same_version then
        -- Only the choice changed, so the version kept for undo stays as it is.
        local ok, err = true, nil
        if #names + #remove > 0 then
            ok, err = self:_swap(names, "staging", "undone", remove)
        end
        purge(self:path("staging"))
        if not ok then return nil, err end
        purge(self:path("undone"))
        -- Going back a version shouldn't bring back what was just removed.
        for _, name in ipairs(remove) do purge(self:path("previous", name)) end
        return true
    end
    local ok, err = self:_swap(names, "staging", "previous", remove)
    purge(self:path("staging"))
    if not ok then return nil, err end
    local f = io.open(self:path("previous", "undo.lua"), "w")
    if f then
        f:write("return ", require("dump")({ version = before.version, added = added }), "\n")
        f:close()
    end
    return true
end

--- The version undo would go back to, or nil.
function Core:undoVersion()
    local u = readData(self:path("previous", "undo.lua"))
    if u and isDir(self:path("previous", self.SELF)) then return tonumber(u.version) or 0 end
end

function Core:undo()
    if not self:undoVersion() then return nil, "nothing to undo" end
    local u = readData(self:path("previous", "undo.lua"))
    local names, remove = {}, {}
    for f in lfs.dir(self:path("previous")) do
        if goodName(f) then names[#names + 1] = f end
    end
    for _, name in ipairs(u.added or {}) do
        if goodName(name) then remove[#remove + 1] = name end
    end
    local ok, err = self:_swap(names, "previous", "undone", remove)
    if not ok then return nil, err end
    os.remove(self:path("previous", "undo.lua"))
    purge(self:path("previous"))
    purge(self:path("undone"))
    return true
end

function Core:prepareWorkDir()
    return mkdir(self.work_dir)
end

return Core
