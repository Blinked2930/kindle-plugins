--[[
Smooth shapes for the clock faces.

Every shape is a function giving the distance from its edge (negative inside);
the edge pixels are blended by that distance, so nothing looks jagged on e-ink.
]]
local Blitbuffer = require("ffi/blitbuffer")

local floor, ceil, min, max, sqrt = math.floor, math.ceil, math.min, math.max, math.sqrt

local Draw = {}

local function fill(bb, x0, y0, x1, y1, lum, distance)
    x0, y0 = max(0, floor(x0)), max(0, floor(y0))
    x1, y1 = min(bb:getWidth() - 1, ceil(x1)), min(bb:getHeight() - 1, ceil(y1))
    local solid = Blitbuffer.Color8(lum)
    for y = y0, y1 do
        for x = x0, x1 do
            local d = distance(x + 0.5, y + 0.5)
            if d <= -0.5 then
                bb:setPixel(x, y, solid)
            elseif d < 0.5 then
                bb:setPixelBlend(x, y, Blitbuffer.Color8A(lum, floor((0.5 - d) * 255 + 0.5)))
            end
        end
    end
end

--- A thick line with round ends.
function Draw.line(bb, ax, ay, bx, by, thickness, lum)
    local r = thickness / 2
    local dx, dy = bx - ax, by - ay
    local len2 = dx * dx + dy * dy
    fill(bb, min(ax, bx) - r - 1, min(ay, by) - r - 1, max(ax, bx) + r + 1, max(ay, by) + r + 1, lum,
        function(px, py)
            local t = len2 > 0 and ((px - ax) * dx + (py - ay) * dy) / len2 or 0
            t = max(0, min(1, t))
            local ex, ey = px - (ax + t * dx), py - (ay + t * dy)
            return sqrt(ex * ex + ey * ey) - r
        end)
end

function Draw.disc(bb, cx, cy, r, lum)
    fill(bb, cx - r - 1, cy - r - 1, cx + r + 1, cy + r + 1, lum, function(px, py)
        return sqrt((px - cx) ^ 2 + (py - cy) ^ 2) - r
    end)
end

function Draw.ring(bb, cx, cy, r, thickness, lum)
    local mid, half = r - thickness / 2, thickness / 2
    fill(bb, cx - r - 1, cy - r - 1, cx + r + 1, cy + r + 1, lum, function(px, py)
        return math.abs(sqrt((px - cx) ^ 2 + (py - cy) ^ 2) - mid) - half
    end)
end

function Draw.roundRect(bb, x, y, w, h, r, lum)
    local cx, cy, hw, hh = x + w / 2, y + h / 2, w / 2 - r, h / 2 - r
    fill(bb, x - 1, y - 1, x + w + 1, y + h + 1, lum, function(px, py)
        local qx, qy = math.abs(px - cx) - hw, math.abs(py - cy) - hh
        local ox, oy = max(qx, 0), max(qy, 0)
        return sqrt(ox * ox + oy * oy) + min(max(qx, qy), 0) - r
    end)
end

return Draw
