--[[
Checks that an update was signed by the person who publishes these plugins.

KOReader does not check who it is talking to on https connections, so the
download itself can't be trusted. Instead every update carries an RSA
signature (PKCS#1 v1.5, SHA-256, exponent 65537), checked here against the
public key in updater_key.lua.

Plain Lua on purpose: KOReader's bundled crypto library changes name and
contents between versions, and this has to keep working on all of them.
]]
local bit = require("bit")
local sha2 = require("ffi/sha2")

local band, rshift = bit.band, bit.rshift
local Verify = {}

-- Numbers are arrays of 16-bit limbs, least significant first (index 0).
local function fromHex(hex, limbs)
    local t = {}
    for i = 0, limbs - 1 do
        local e = #hex - i * 4
        local s = e > 0 and hex:sub(math.max(1, e - 3), e) or "0"
        t[i] = tonumber(s, 16)
    end
    return t
end

local function toHex(t, limbs)
    local out = {}
    for i = limbs - 1, 0, -1 do out[#out + 1] = string.format("%04x", t[i]) end
    return table.concat(out)
end

local function geq(a, b, k)
    for i = k - 1, 0, -1 do
        if a[i] ~= b[i] then return a[i] > b[i] end
    end
    return true
end

local function subInPlace(a, b, k)
    local borrow = 0
    for i = 0, k - 1 do
        local d = a[i] - b[i] - borrow
        if d < 0 then d = d + 65536; borrow = 1 else borrow = 0 end
        a[i] = d
    end
end

-- a = 2a mod n, for a < n
local function doubleMod(a, n, k)
    local carry = 0
    for i = 0, k - 1 do
        local d = a[i] * 2 + carry
        if d >= 65536 then a[i] = d - 65536; carry = 1 else a[i] = d; carry = 0 end
    end
    if carry == 1 or geq(a, n, k) then subInPlace(a, n, k) end
end

-- Montgomery product: a * b / 65536^k mod n
local function montMul(a, b, n, n0inv, k)
    local t = {}
    for i = 0, k + 1 do t[i] = 0 end
    for i = 0, k - 1 do
        local ai, c = a[i], 0
        for j = 0, k - 1 do
            local v = t[j] + ai * b[j] + c
            c = math.floor(v / 65536)
            t[j] = v - c * 65536
        end
        local v = t[k] + c
        t[k] = v % 65536
        t[k + 1] = math.floor(v / 65536)

        local m = (t[0] * n0inv) % 65536
        c = math.floor((t[0] + m * n[0]) / 65536)
        for j = 1, k - 1 do
            v = t[j] + m * n[j] + c
            c = math.floor(v / 65536)
            t[j - 1] = v - c * 65536
        end
        v = t[k] + c
        t[k - 1] = v % 65536
        t[k] = t[k + 1] + math.floor(v / 65536)
    end
    local overflow = t[k] ~= 0
    if overflow or geq(t, n, k) then subInPlace(t, n, k) end
    return t
end

-- sig^65537 mod n, as hex
local function rsaPublic(sig_hex, n_hex)
    local k = #n_hex / 4
    local n, s = fromHex(n_hex, k), fromHex(sig_hex, k)
    if geq(s, n, k) then return nil end
    -- -1/n[0] mod 65536
    local inv = 1
    for _ = 1, 5 do inv = (inv * ((2 - n[0] * inv) % 65536)) % 65536 end
    local n0inv = (65536 - inv) % 65536
    -- s * R mod n, by doubling s 16k times
    local sm = {}
    for i = 0, k - 1 do sm[i] = s[i] end
    for _ = 1, 16 * k do doubleMod(sm, n, k) end
    local x = sm
    for _ = 1, 16 do x = montMul(x, x, n, n0inv, k) end
    -- one last multiply by plain s also takes the result out of Montgomery form
    return toHex(montMul(x, s, n, n0inv, k), k)
end

local SHA256_PREFIX = "3031300d060960864801650304020105000420"

--- True only if sig_hex is a valid signature of message for modulus n_hex.
function Verify.signature(message, sig_hex, n_hex)
    if type(message) ~= "string" or type(sig_hex) ~= "string" or type(n_hex) ~= "string" then
        return false
    end
    sig_hex, n_hex = sig_hex:lower(), n_hex:lower()
    if #n_hex < 512 or #n_hex % 4 ~= 0 or #sig_hex ~= #n_hex then return false end
    if sig_hex:find("[^0-9a-f]") or n_hex:find("[^0-9a-f]") then return false end
    if band(tonumber(n_hex:sub(-1), 16), 1) == 0 then return false end
    local digest = SHA256_PREFIX .. sha2.sha256(message)
    local pad = rshift(#n_hex - #digest, 1) - 3
    -- The whole padded block has to match, not only the hash inside it.
    local expected = "0001" .. ("ff"):rep(pad) .. "00" .. digest
    return rsaPublic(sig_hex, n_hex) == expected
end

function Verify.sha256(data)
    return sha2.sha256(data)
end

return Verify
