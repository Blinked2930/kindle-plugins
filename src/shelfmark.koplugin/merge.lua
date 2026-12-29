-- Works out what changed on this device since the last sync, and what to do with the
-- server's answer. No KOReader calls in here, so it can be tested on its own.
local Merge = {}

-- Must match annotationKey in convex/lib/annotationKey.ts. KOReader versions differ on
-- whether the first of several siblings is written "p" or "p[1]".
function Merge.key(item)
    local function plain(pos)
        if type(pos) == "table" then -- PDF
            return string.format("page:%s,%.1f,%.1f", tostring(pos.page), pos.x or 0, pos.y or 0)
        end
        return (tostring(pos):gsub("%[1%]", ""))
    end
    return plain(item.pos0) .. "|" .. plain(item.pos1)
end

local function position(pos)
    if type(pos) == "table" then
        return string.format("page:%s,%.1f,%.1f", tostring(pos.page), pos.x or 0, pos.y or 0)
    end
    return tostring(pos)
end

local function blank(s)
    if s == nil or s == "" then return nil end
    return s
end

-- Changes when, and only when, something worth syncing about the highlight does.
function Merge.fingerprint(item)
    return table.concat({ item.text or "", item.note or "", item.color or "", item.drawer or "" }, "\31")
end

local function toTime(datetime)
    local y, m, d, h, min, s = tostring(datetime or ""):match("(%d+)-(%d+)-(%d+) (%d+):(%d+):(%d+)")
    if not y then return 0 end
    return os.time{ year = tonumber(y), month = tonumber(m), day = tonumber(d),
                    hour = tonumber(h), min = tonumber(min), sec = tonumber(s) }
end

local function toDate(time)
    return os.date("%Y-%m-%d %H:%M:%S", math.floor(time))
end

local function isHighlight(item)
    return item.drawer and item.pos0 and item.pos1 and true or false -- the rest are page bookmarks
end

-- annotations: KOReader's own list. base: key -> { print, seen } as of the last sync.
function Merge.changes(annotations, base)
    local changed, deleted, here = {}, {}, {}
    for _, item in ipairs(annotations) do
        if isHighlight(item) then
            local key = Merge.key(item)
            here[key] = true
            if not base[key] or base[key].print ~= Merge.fingerprint(item) then
                table.insert(changed, {
                    pos0 = position(item.pos0),
                    pos1 = position(item.pos1),
                    text = item.text,
                    note = blank(item.note),
                    color = item.color,
                    drawer = item.drawer,
                    chapter = blank(item.chapter),
                    created = toTime(item.datetime),
                    updated = toTime(item.datetime_updated or item.datetime),
                })
            end
        end
    end
    for key, was in pairs(base) do
        if not here[key] then
            table.insert(deleted, { key = key, seen = was.seen })
        end
    end
    return changed, deleted
end

-- A status is only news if it was changed here since the last sync. The first time, "reading"
-- says nothing either, because KOReader gives it to every book that has been opened.
function Merge.statusToSend(status, last)
    if status and status ~= last and (last or status ~= "reading") then return status end
end

-- Which side's status to keep for a book that isn't open: "send", "take", or nil when there's nothing
-- to do. If both changed, the later day wins, and this device on the same day: KOReader only notes days.
function Merge.settleStatus(mine, last, theirs, my_day, their_day)
    if mine == theirs then return nil end
    local theirs_counts = theirs ~= nil and theirs ~= "new"
    if Merge.statusToSend(mine, last)
        and not (theirs_counts and my_day and their_day and their_day > my_day) then return "send" end
    if theirs_counts then return "take" end
end

-- Turns the server's answer into steps: { add = {items}, update = {{item, fields}}, remove = {items} }.
-- Only highlights the server names as deleted are removed, never ones it merely leaves out.
function Merge.plan(annotations, answer)
    local here = {}
    for _, item in ipairs(annotations) do
        if isHighlight(item) then here[Merge.key(item)] = item end
    end
    local plan = { add = {}, update = {}, remove = {} }
    for _, theirs in ipairs(answer.annotations or {}) do
        local mine = here[theirs.key]
        if not mine then
            table.insert(plan.add, {
                page = theirs.pos0,
                pos0 = theirs.pos0,
                pos1 = theirs.pos1,
                text = theirs.text,
                note = blank(theirs.note),
                color = theirs.color,
                drawer = theirs.drawer or "lighten",
                chapter = theirs.chapter,
                datetime = toDate(theirs.created),
                datetime_updated = theirs.updated > theirs.created and toDate(theirs.updated) or nil,
            })
        else
            local color, drawer = theirs.color or mine.color, theirs.drawer or mine.drawer
            if blank(theirs.note) ~= blank(mine.note) or color ~= mine.color or drawer ~= mine.drawer then
                table.insert(plan.update, { item = mine, note = blank(theirs.note), color = color,
                                            drawer = drawer, datetime_updated = toDate(theirs.updated) })
            end
        end
    end
    for _, key in ipairs(answer.deleted or {}) do
        if here[key] then table.insert(plan.remove, here[key]) end
    end
    return plan
end

-- What both sides now agree on. Highlights that aren't on this device stay out of it,
-- or the next sync would take them for deletions.
function Merge.base(annotations, answer)
    local here, base = {}, {}
    for _, item in ipairs(annotations) do
        if isHighlight(item) then here[Merge.key(item)] = item end
    end
    for _, theirs in ipairs(answer.annotations or {}) do
        local mine = here[theirs.key]
        if mine then base[theirs.key] = { print = Merge.fingerprint(mine), seen = theirs.seen } end
    end
    return base
end

return Merge
