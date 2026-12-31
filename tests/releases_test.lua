-- The update files published in this repository, checked the way a Kindle checks them.
package.path = "./src/pluginupdater.koplugin/?.lua;" .. package.path
local test, eq, ok = T.test, T.eq, T.ok
local Verify = require("updater_verify")
local Core = require("updater_core")
local key = dofile("src/pluginupdater.koplugin/updater_key.lua")

-- Enough of a JSON reader for the notices.
T.stub("json", { decode = function(text)
    local lua = text:gsub("%[", "{"):gsub("%]", "}"):gsub('"([%w_]+)"%s*:', "%1=")
    return assert(loadstring("return " .. lua))()
end })
local core = Core:new{ key = key }

for _, channel in ipairs({ "testing", "stable" }) do
    local text = T.read(channel .. ".txt")
    test(channel .. ".txt is signed, and its zip is the one it describes", function()
        local n = assert(core:parseNotice(text))
        local zip = string.format("zips/v%d.zip", n.version)
        eq({ core:checkZip(zip, n) }, { true })
        local pack = loadstring(T.output("unzip -p " .. zip .. " pluginupdater.koplugin/pack.lua"))()
        eq(pack.version, n.version)
        eq(pack.plugins, n.plugins)
    end)
    test(channel .. ".txt is refused after any change", function()
        local sig, body = text:match("^(%x+)\r?\n(.+)$")
        ok(Verify.signature(body, sig, key))
        ok(not Verify.signature(body .. " ", sig, key))
        ok(not Verify.signature((body:gsub('"version": %d+', '"version": 999')), sig, key))
        local other = (sig:sub(1, 1) == "0" and "1" or "0") .. sig:sub(2)
        ok(not Verify.signature(body, other, key))
        ok(not Verify.signature(body, sig:sub(1, -3), key))
        ok(not Verify.signature(body, ("0"):rep(#sig), key))
        eq({ core:parseNotice((text:gsub("version", "Version"))) }, { nil, "bad signature" })
    end)
end

test("every plugin file compiles", function()
    for path in T.output("find src -name '*.lua'"):gmatch("[^\n]+") do assert(loadfile(path)) end
end)
