-- The plugin updater: what it accepts, and that a failed update never loses a version.
package.path = "./src/pluginupdater.koplugin/?.lua;" .. package.path
local test, eq, ok = T.test, T.eq, T.ok
local Verify = require("updater_verify")
local Core = require("updater_core")
local SELF = "pluginupdater.koplugin"

test("sha256 matches known answers", function()
    eq(T.sha256(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    eq(T.sha256("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    eq(T.sha256(("a"):rep(1000)), "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3")
end)

-- Notices -------------------------------------------------------------------------

local function notice(over)
    local n = { format = 1, version = 2, size = 10, sha256 = ("a"):rep(64), plugins = { SELF, "demo.koplugin" } }
    for k, v in pairs(over or {}) do n[k] = v end
    return n
end
-- Signatures are tested on the real releases, so here they are simply trusted.
local function parse(n, text)
    local real = Verify.signature
    Verify.signature = function() return true end
    T.stub("json", { decode = function() return n end })
    local got, err = Core:new{}:parseNotice(text or "ab\n{}")
    Verify.signature = real
    return got, err
end

test("a complete notice is accepted, with or without notes", function()
    eq(parse(notice()).notes, "")
    eq(parse(notice{ notes = "New" }).notes, "New")
end)
test("a notice with a wrong or missing part is refused", function()
    for _, bad in ipairs({
        { version = 0 }, { version = 1.5 }, { version = "2" }, { size = 0 }, { size = Core.MAX_ZIP + 1 },
        { sha256 = "abc" }, { sha256 = ("z"):rep(64) }, { plugins = {} }, { plugins = { "demo.koplugin" } },
        { plugins = { SELF, "../evil.koplugin" } }, { plugins = { SELF, "evil" } }, { plugins = { SELF, "a/b.koplugin" } },
    }) do
        local got, err = parse(notice(bad))
        eq(got, nil); eq(err, "bad notice")
    end
end)
test("a newer format, a huge text and a text without a signature are refused", function()
    eq({ select(2, parse(notice{ format = 2 })) }, { "newer format" })
    eq({ select(2, parse(notice(), "ab\n" .. ("x"):rep(Core.MAX_NOTICE))) }, { "bad notice" })
    eq({ select(2, parse(notice(), "{}")) }, { "bad notice" })
end)

-- Installing ------------------------------------------------------------------------

local function files(version, body)
    return { ["main.lua"] = body or ("return " .. version), ["_meta.lua"] = "return { fullname = 'Demo' }" }
end
-- A plugins folder at version 1 with the updater and one plugin.
local function setup()
    local root = T.tmp()
    local core = Core:new{ plugins_dir = root .. "/plugins", work_dir = root .. "/pluginupdater" }
    local put = function(folder, version, plugins)
        for _, name in ipairs(plugins) do
            for f, text in pairs(files(version)) do T.write(folder .. "/" .. name .. "/" .. f, text) end
        end
        T.write(folder .. "/" .. SELF .. "/pack.lua",
            "return { version = " .. version .. ", plugins = { '" .. table.concat(plugins, "', '") .. "' } }")
    end
    put(core.plugins_dir, 1, { SELF, "demo.koplugin" })
    T.write(core.plugins_dir .. "/mine.koplugin/main.lua", "return 'not ours'")
    ok(core:prepareWorkDir())
    local function version(name) return (T.read(core.plugins_dir .. "/" .. name .. "/main.lua") or "gone"):gsub("return ", "") .. "" end
    return core, put, version
end
local NEW = { SELF, "demo.koplugin", "extra.koplugin" }
local function state(version) return { version(SELF), version("demo.koplugin"), version("extra.koplugin"), version("mine.koplugin") } end
local OLD_STATE = { "1", "1", "gone", "'not ours'" }

test("an update replaces what is installed and leaves the rest alone", function()
    local core, put, version = setup()
    put(core:path("staging"), 2, NEW)
    local n = notice{ plugins = NEW }
    eq(core:newPlugins(n), { "extra.koplugin" })
    ok(core:apply(n))
    eq(state(version), { "2", "2", "gone", "'not ours'" })
    eq(core:installed().version, 2)
    eq(core:recover(), false)
end)
test("undo brings the old version back and removes what the update added", function()
    local core, put, version = setup()
    put(core:path("staging"), 2, NEW)
    ok(core:apply(notice{ plugins = NEW }, { ["extra.koplugin"] = true }))
    eq(state(version), { "2", "2", "2", "'not ours'" })
    eq(core:undoVersion(), 1)
    ok(core:undo())
    eq(state(version), OLD_STATE)
    eq(core:undoVersion(), nil)
    eq({ core:undo() }, { nil, "nothing to undo" })
end)
test("a plugin you turned off is removed, but never the updater itself", function()
    local core, put, version = setup()
    put(core:path("staging"), 2, NEW)
    ok(core:apply(notice{ plugins = NEW }, { ["demo.koplugin"] = false, [SELF] = false }))
    eq(state(version), { "2", "gone", "gone", "'not ours'" })
end)
test("changing the choice at the same version keeps the version for undo", function()
    local core, put, version = setup()
    put(core:path("staging"), 2, NEW)
    ok(core:apply(notice{ plugins = NEW }))
    put(core:path("staging"), 2, NEW)
    ok(core:apply(notice{ plugins = NEW }, { ["extra.koplugin"] = true, ["demo.koplugin"] = false }))
    eq(state(version), { "2", "gone", "2", "'not ours'" })
    eq(core:undoVersion(), 1)
end)
test("an older version is refused", function()
    local core, put, version = setup()
    put(core:path("staging"), 0, NEW)
    eq({ core:apply(notice{ version = 0, plugins = NEW }) }, { nil, "older version" })
    eq(state(version), OLD_STATE)
end)

-- However far an update gets before it fails, the old version must come back whole.
local rename = os.rename
local function failAt(n, how)
    local count = 0
    os.rename = function(a, b)
        count = count + 1
        if count == n then return how() end
        return rename(a, b)
    end
    return function() os.rename = rename; return count end
end
test("a folder that can't be moved puts everything back", function()
    for step = 2, 6 do
        local core, put, version = setup()
        put(core:path("staging"), 2, NEW)
        local restore = failAt(step, function() return nil, "disk error" end)
        local done = core:apply(notice{ plugins = NEW }, { ["extra.koplugin"] = true })
        restore()
        eq(done, nil, "move " .. step)
        eq(state(version), OLD_STATE, "move " .. step)
    end
end)
test("the battery dying mid-update is put right at the next start", function()
    for step = 2, 6 do
        local core, put, version = setup()
        put(core:path("staging"), 2, NEW)
        local restore = failAt(step, function() error("power off") end)
        ok(not pcall(core.apply, core, notice{ plugins = NEW }, { ["extra.koplugin"] = true }))
        restore()
        eq(core:recover(), true, "move " .. step)
        eq(state(version), OLD_STATE, "move " .. step)
        eq(core:recover(), false)
    end
end)
test("the battery dying during undo leaves the newer version whole", function()
    for step = 2, 5 do
        local core, put, version = setup()
        put(core:path("staging"), 2, NEW)
        ok(core:apply(notice{ plugins = NEW }))
        local restore = failAt(step, function() error("power off") end)
        ok(not pcall(core.undo, core))
        restore()
        eq(core:recover(), true, "move " .. step)
        eq(state(version), { "2", "2", "gone", "'not ours'" }, "move " .. step)
    end
end)
test("a journal naming a folder outside the plugins is thrown away", function()
    local core, _, version = setup()
    T.write(core:path("journal"), "return { from='staging', keep='previous', steps={ { name='../mine', had_old=false } } }")
    eq(core:recover(), false)
    eq(state(version), OLD_STATE)
end)

-- Unpacking ---------------------------------------------------------------------------

local function stage(entries, over)
    local core = setup()
    T.stub("ffi/archiver", { Reader = { new = function()
        return {
            open = function() return true end, close = function() end,
            iterate = function() local i = 0; return function() i = i + 1; return entries[i] end end,
            extractToPath = function(_, p, to)
                for _, e in ipairs(entries) do if e.path == p then T.write(to, e.text) end end
                return true
            end,
        }
    end } })
    local good, err = core:stage("x.zip", notice(over))
    return good, err
end
local function entry(path, text) return { path = path, mode = "file", text = text, size = #text } end
local function complete()
    return {
        entry(SELF .. "/main.lua", "return 1"), entry(SELF .. "/_meta.lua", "return {}"),
        entry(SELF .. "/pack.lua", "return { version = 2 }"),
        entry("demo.koplugin/main.lua", "return 1"), entry("demo.koplugin/_meta.lua", "return {}"),
    }
end
test("a complete download is unpacked", function() eq(stage(complete()), true) end)
test("files that would land outside the plugins are refused", function()
    for _, path in ipairs({ "../evil.lua", "/etc/evil", "demo.koplugin/../../evil", "demo.koplugin\\evil", "other.koplugin/main.lua", "loose.lua" }) do
        local list = complete()
        list[#list + 1] = entry(path, "x")
        local good, err = stage(list)
        eq(good, nil, path); ok(err:find("unexpected file", 1, true), err)
    end
    local list = complete()
    list[#list + 1] = { path = "demo.koplugin/link", mode = "link" }
    eq(stage(list), nil)
end)
test("a missing, cut-off or broken file stops the update", function()
    local list = complete(); table.remove(list)
    eq({ stage(list) }, { nil, "demo.koplugin is incomplete" })
    list = complete(); list[4].size = 999
    eq({ stage(list) }, { nil, "cannot unpack demo.koplugin/main.lua" })
    list = complete(); list[4] = entry("demo.koplugin/main.lua", "return (")
    eq({ stage(list) }, { nil, "broken file demo.koplugin/main.lua" })
    eq({ stage(complete(), { version = 3 }) }, { nil, "version mismatch" })
end)
