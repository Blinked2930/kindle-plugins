--[[
Tests for the plugins, run on a computer without KOReader. From the repository folder:

    luajit tests/run.lua

Needs LuaJIT (`brew install luajit` or `apt install luajit`) and unzip. Only
temporary folders are written to. Name a file to run just that one, for example
`luajit tests/run.lua updater`.
]]
local T = dofile("tests/helpers.lua")
for _, name in ipairs({ "updater", "releases", "wpmtracker", "readinginsights", "sleepclock" }) do
    if not arg[1] or arg[1] == name then
        print("\n" .. name)
        T.fresh()
        dofile("tests/" .. name .. "_test.lua")
    end
end
os.exit(T.finish())
