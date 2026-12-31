-- A small test runner, and stand-ins for the parts of KOReader the plugins use.
local bit = require("bit")
local ffi = require("ffi")

-- Dates follow the reader's clock, so the tests always run in one time zone.
ffi.cdef("int setenv(const char *name, const char *value, int overwrite); void tzset(void);")
ffi.C.setenv("TZ", "Europe/Tirane", 1)
ffi.C.tzset()

local T = { passed = 0, failed = 0 }

local function show(v)
    if type(v) ~= "table" then return type(v) == "string" and string.format("%q", v) or tostring(v) end
    local keys, out = {}, {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for _, k in ipairs(keys) do out[#out + 1] = (type(k) == "number" and "" or k .. "=") .. show(v[k]) end
    return "{" .. table.concat(out, ", ") .. "}"
end

function T.eq(got, want, what)
    if show(got) ~= show(want) then
        error((what and what .. ": " or "") .. "expected " .. show(want) .. ", got " .. show(got), 2)
    end
end
function T.ok(v, what) if not v then error(what or "expected it to be true", 2) end end

function T.test(name, fn)
    local ok, err = xpcall(fn, debug.traceback)
    if ok then T.passed = T.passed + 1; print("  ok    " .. name)
    else T.failed = T.failed + 1; print("  FAIL  " .. name .. "\n" .. err) end
end

function T.finish()
    print(string.format("\n%d passed, %d failed", T.passed, T.failed))
    return T.failed == 0 and 0 or 1
end

-- Files -----------------------------------------------------------------------

local function quote(s) return "'" .. s:gsub("'", "'\\''") .. "'" end
local function sh(cmd) local r = os.execute(cmd); return r == 0 or r == true end
function T.write(path, text)
    sh("mkdir -p " .. quote(path:match("^(.*)/")))
    local f = assert(io.open(path, "wb")); f:write(text); f:close()
end
function T.read(path)
    local f = io.open(path, "rb"); if not f then return end
    local s = f:read("*a"); f:close(); return s
end
function T.output(cmd) local p = io.popen(cmd); local s = p:read("*a"); p:close(); return s end
function T.tmp()
    local dir = T.output("mktemp -d"):gsub("%s+$", "")
    T.dirs = T.dirs or {}; T.dirs[#T.dirs + 1] = dir
    return dir
end
function T.cleanup()
    for _, d in ipairs(T.dirs or {}) do
        if d:match("^/.+/.+") then sh("rm -rf " .. quote(d)) end
    end
    T.dirs = {}
end

-- SHA-256, which KOReader has built in ------------------------------------------

local band, bor, bxor, bnot, ror, rshift, tobit = bit.band, bit.bor, bit.bxor, bit.bnot, bit.ror, bit.rshift, bit.tobit
local K, H0 = {}, {}
do
    local n, i = 2, 0
    while i < 64 do
        local prime = true
        for d = 2, math.floor(math.sqrt(n)) do if n % d == 0 then prime = false; break end end
        if prime then
            i = i + 1
            local function frac(x) return tobit(math.floor((x - math.floor(x)) * 2 ^ 32)) end
            if i <= 8 then H0[i] = frac(math.sqrt(n)) end
            -- One Newton step, as n^(1/3) alone isn't exact enough.
            local c = n ^ (1 / 3); c = c - (c * c * c - n) / (3 * c * c)
            K[i] = frac(c)
            n = n + 1
        else n = n + 1 end
    end
end
function T.sha256(s)
    local len = #s
    s = s .. "\128" .. ("\0"):rep((55 - len) % 64)
        .. "\0\0\0" .. string.char(math.floor(len / 2 ^ 29) % 256, math.floor(len / 2 ^ 21) % 256,
            math.floor(len / 2 ^ 13) % 256, math.floor(len / 2 ^ 5) % 256, len * 8 % 256)
    local h, w = { unpack(H0) }, {}
    for at = 1, #s, 64 do
        for i = 1, 16 do
            local a, b, c, d = s:byte(at + i * 4 - 4, at + i * 4 - 1)
            w[i] = bor(bit.lshift(a, 24), bit.lshift(b, 16), bit.lshift(c, 8), d)
        end
        for i = 17, 64 do
            local x, y = w[i - 15], w[i - 2]
            w[i] = tobit(w[i - 16] + bxor(ror(x, 7), ror(x, 18), rshift(x, 3)) + w[i - 7]
                + bxor(ror(y, 17), ror(y, 19), rshift(y, 10)))
        end
        local a, b, c, d, e, f, g, hh = unpack(h)
        for i = 1, 64 do
            local t1 = hh + bxor(ror(e, 6), ror(e, 11), ror(e, 25)) + bxor(band(e, f), band(bnot(e), g)) + K[i] + w[i]
            local t2 = bxor(ror(a, 2), ror(a, 13), ror(a, 22)) + bxor(band(a, b), band(a, c), band(b, c))
            hh, g, f, e, d, c, b, a = g, f, e, tobit(d + t1), c, b, a, tobit(t1 + t2)
        end
        for i, v in ipairs({ a, b, c, d, e, f, g, hh }) do h[i] = tobit(h[i] + v) end
    end
    local out = {}
    for i = 1, 8 do out[i] = bit.tohex(h[i]) end
    return table.concat(out)
end

-- KOReader stand-ins --------------------------------------------------------------

-- Answers to anything: every field is another one of these, and so is every result.
local function anything()
    local t = {}
    return setmetatable(t, {
        __index = function(_, k)
            if type(k) ~= "string" then return nil end
            local v = anything(); rawset(t, k, v); return v
        end,
        __call = function() return anything() end,
    })
end
T.anything = anything

local Widget = {}
Widget.__index = Widget
function Widget:extend(o) o = o or {}; o.__index = o; return setmetatable(o, self) end
function Widget:new(o) o = self.extend(self, o); return o end

-- A settings file kept in memory.
function T.settings(data)
    data = data or {}
    return {
        data = data,
        readSetting = function(_, k) return data[k] end,
        saveSetting = function(_, k, v) data[k] = v end,
        isTrue = function(_, k) return data[k] == true end,
        flush = function() end,
    }
end

local lfs = {}
function lfs.attributes(path, what)
    local mode = sh("test -d " .. quote(path)) and "directory" or sh("test -e " .. quote(path)) and "file" or nil
    if what == "mode" or not mode then return mode end
    if what == "size" then return mode == "file" and #T.read(path) or 0 end
    return { mode = mode }
end
function lfs.mkdir(path) return sh("mkdir " .. quote(path) .. " 2>/dev/null") or nil end
function lfs.dir(path) return T.output("ls -A " .. quote(path)):gmatch("[^\n]+") end

local function dump(v)
    if type(v) == "string" then return string.format("%q", v) end
    if type(v) ~= "table" then return tostring(v) end
    local out = {}
    for k, x in pairs(v) do out[#out + 1] = "[" .. dump(k) .. "]=" .. dump(x) end
    return "{" .. table.concat(out, ",") .. "}"
end

local modules
local function stubs()
    return {
        ["libs/libkoreader-lfs"] = lfs,
        ["ffi/sha2"] = { sha256 = T.sha256 },
        ["ffi/util"] = { purgeDir = function(p) return sh("rm -rf " .. quote(p)) end, fsyncDirectory = function() end, fsyncOpenedFile = function() end },
        ["dump"] = dump,
        ["optmath"] = { round = function(x) return math.floor(x + 0.5) end },
        ["gettext"] = function(s) return s end,
        ["ui/widget/container/widgetcontainer"] = Widget,
        ["ui/widget/container/inputcontainer"] = Widget,
    }
end
-- A stand-in from the list above wins, then a real file, then something that answers to anything.
table.insert(package.loaders, 2, function(name)
    if modules[name] ~= nil then return function() return modules[name] end end
end)
table.insert(package.loaders, function() return anything end)

--- Replaces one of KOReader's modules for the current file.
function T.stub(name, value) modules[name] = value; package.loaded[name] = nil end

local builtin = {}
for k in pairs(package.loaded) do builtin[k] = true end
function T.fresh()
    T.cleanup()
    modules = stubs()
    for k in pairs(package.loaded) do if not builtin[k] then package.loaded[k] = nil end end
    G_reader_settings = T.settings()
end

--- Fixes the clock at a local time, "2026-03-05 21:00:00", until T.realTime().
local time, date = os.time, os.date
function T.setTime(text)
    local y, mo, d, h, mi, s = text:match("(%d+)-(%d+)-(%d+) (%d+):(%d+):(%d+)")
    T.now = time{ year = y, month = mo, day = d, hour = h, min = mi, sec = s }
    os.time = function(t) if t then return time(t) end return T.now end
    os.date = function(f, t) return date(f, t or T.now) end
end
function T.realTime() os.time, os.date = time, date end

local finish = T.finish
function T.finish() T.cleanup(); return finish() end
_G.T = T
return T
