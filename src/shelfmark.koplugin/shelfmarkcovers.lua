-- A Menu that can also show its books with covers. Each item has a "book" with title, authors, cover (a link).
local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local DataStorage = require("datastorage")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local Menu = require("ui/widget/menu")
local Screen = require("device").screen
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local UnderlineContainer = require("ui/widget/container/underlinecontainer")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")

local FOLDER = DataStorage:getDataDir() .. "/cache/shelfmark"

-- The link ends in an id that changes whenever the cover does.
local function coverPath(book)
    local id = type(book.cover) == "string" and book.cover:match("([%w%-_]+)$")
    return id and FOLDER .. "/" .. id .. ".jpg" -- KOReader goes by the contents, but wants an image's name
end

local function hasCover(book)
    local path = coverPath(book)
    return path and lfs.attributes(path, "mode") == "file" and path
end

local function isPicture(path)
    local file = io.open(path, "rb")
    local start = file and file:read(4) or ""
    if file then file:close() end
    return start:sub(1, 2) == "\255\216" or start == "\137PNG" or start == "GIF8" or start == "RIFF"
end

local Item = InputContainer:extend{}

function Item:init()
    self.ges_events = {
        TapSelect = { GestureRange:new{ ges = "tap", range = self.dimen } },
    }
    self.underline = UnderlineContainer:new{ dimen = self.dimen:copy(), color = Blitbuffer.COLOR_WHITE, vertical_align = "top" }
    self[1] = self.underline
    self:update()
end

function Item:cover(w, h)
    local border = Size.border.thin
    local path = hasCover(self.entry.book)
    if path and isPicture(path) then
        local image = ImageWidget:new{ file = path, file_do_cache = false, width = w - 2 * border, height = h - 2 * border, scale_factor = 0 }
        local ok, size = pcall(image.getSize, image)
        if ok and size and size.w > 0 then
            -- Hug the picture, whatever its shape.
            local bw, bh = image:getOriginalWidth(), image:getOriginalHeight()
            image:free()
            local scale = bw and bh and math.min((w - 2 * border) / bw, (h - 2 * border) / bh)
            if scale then
                image = ImageWidget:new{ file = path, file_do_cache = false, width = math.max(1, math.floor(bw * scale)), height = math.max(1, math.floor(bh * scale)) }
            end
            return FrameContainer:new{ bordersize = border, padding = 0, margin = 0, image }
        end
    end
    local pad = Size.padding.default
    local bw = math.min(w, math.floor(h * 0.68))
    local inner = Geom:new{ w = bw - 2 * (border + pad), h = h - 2 * (border + pad) }
    return FrameContainer:new{
        bordersize = border, padding = pad, margin = 0,
        CenterContainer:new{
            dimen = inner,
            TextBoxWidget:new{
                text = self.entry.book.title, face = Font:getFace("cfont", self.details and 9 or 14), width = inner.w,
                height = inner.h, height_adjust = true, height_overflow_show_ellipsis = true, alignment = "center",
            },
        },
    }
end

function Item:update()
    if self.underline[1] then self.underline[1]:free() end
    local book, w, h = self.entry.book, self.dimen.w, self.dimen.h - Screen:scaleBySize(6)
    local function line(text, size, width, bold)
        return TextWidget:new{ text = text, face = Font:getFace("cfont", size), max_width = width, bold = bold }
    end
    local content
    if self.details then
        local gap = Size.padding.large
        local cover_w = math.floor(h * 0.68)
        local text_w = w - cover_w - gap
        local lines = VerticalGroup:new{ align = "left", line(book.title, 18, text_w, true) }
        if #book.authors > 0 then table.insert(lines, line(table.concat(book.authors, ", "), 15, text_w)) end
        if book.series then
            table.insert(lines, line(book.series .. (book.seriesIndex and " #" .. string.format("%g", book.seriesIndex) or ""), 13, text_w))
        end
        table.insert(lines, line(self.entry.mandatory, 13, text_w))
        content = LeftContainer:new{
            dimen = Geom:new{ w = w, h = h },
            HorizontalGroup:new{
                CenterContainer:new{ dimen = Geom:new{ w = cover_w, h = h }, self:cover(cover_w, h) },
                HorizontalSpan:new{ width = gap },
                lines,
            },
        }
    else
        local caption = line((self.entry.path and "\u{2713} " or "") .. book.title, 13, w)
        local cover_h = h - caption:getSize().h - Size.padding.small
        content = VerticalGroup:new{
            align = "center",
            CenterContainer:new{ dimen = Geom:new{ w = w, h = cover_h }, self:cover(w, cover_h) },
            VerticalSpan:new{ width = Size.padding.small },
            CenterContainer:new{ dimen = Geom:new{ w = w, h = caption:getSize().h }, caption },
        }
    end
    self.underline[1] = content
end

function Item:onFocus()
    self.underline.color = Blitbuffer.COLOR_BLACK
    return true
end

function Item:onUnfocus()
    self.underline.color = Blitbuffer.COLOR_WHITE
    return true
end

function Item:onTapSelect()
    self.menu:onMenuSelect(self.entry)
    return true
end

-- fetch(url, path): saves a cover, returning whether it worked.
local CoverMenu = Menu:extend{ view = "list" }

function CoverMenu:_recalculateDimen(no_recalculate_dimen)
    if self.view == "list" then
        self.items_per_page = nil
        return Menu._recalculateDimen(self, no_recalculate_dimen)
    end
    local tall = Screen:getHeight() >= Screen:getWidth()
    if self.view == "details" then
        self.cols, self.rows = 1, tall and 6 or 4
    else
        self.cols, self.rows = tall and 3 or 5, tall and 3 or 2
    end
    self.items_per_page = self.cols * self.rows
    Menu._recalculateDimen(self, false)
    local margin = Screen:scaleBySize(10)
    self.gap = margin
    self.item_dimen = Geom:new{
        x = 0, y = 0,
        w = math.floor((self.inner_dimen.w - (self.cols + 1) * margin) / self.cols),
        h = math.floor((self.available_height - (self.rows + 1) * margin) / self.rows),
    }
end

function CoverMenu:updateItems(select_number, no_recalculate_dimen)
    self:stopFetching()
    if self.view == "list" then return Menu.updateItems(self, select_number, no_recalculate_dimen) end
    self.layout = {}
    self.item_group:clear()
    self.page_info:resetLayout()
    self.return_button:resetLayout()
    self.content_group:resetLayout()
    self:_recalculateDimen()

    local missing, row, cells = {}, nil, nil
    for i = 1, self.perpage do
        local index = (self.page - 1) * self.perpage + i
        local entry = self.item_table[index]
        if not entry then break end
        entry.idx = index
        if (i - 1) % self.cols == 0 then
            row, cells = HorizontalGroup:new{ HorizontalSpan:new{ width = self.gap } }, {}
            table.insert(self.item_group, VerticalSpan:new{ width = self.gap })
            table.insert(self.item_group, row)
            table.insert(self.layout, cells)
        end
        local item = Item:new{ entry = entry, menu = self, details = self.view == "details", dimen = self.item_dimen:copy() }
        table.insert(row, item)
        table.insert(row, HorizontalSpan:new{ width = self.gap })
        table.insert(cells, item)
        if coverPath(entry.book) and not hasCover(entry.book) then table.insert(missing, item) end
    end
    self:updatePageInfo(select_number)
    self:mergeTitleBarIntoLayout()
    UIManager:setDirty(self.show_parent, "ui")
    self:fetchCovers(missing)
end

-- One at a time, so that taps and page turns still get through in between.
function CoverMenu:fetchCovers(missing)
    if #missing == 0 or self.offline then return end
    local next_one = 1
    self.fetching = function()
        local item = missing[next_one]
        next_one = next_one + 1
        if not self.fetch(item.entry.book.cover, coverPath(item.entry.book)) then
            self.offline = true -- don't make every page wait for the same failure
            self.fetching = nil
            return
        end
        item:update()
        UIManager:setDirty(self.show_parent, function() return "ui", item.dimen end)
        if missing[next_one] then UIManager:scheduleIn(0.05, self.fetching) else self.fetching = nil end
    end
    UIManager:scheduleIn(0.2, self.fetching)
end

function CoverMenu:stopFetching()
    if self.fetching then UIManager:unschedule(self.fetching) end
    self.fetching = nil
end

function CoverMenu:setView(view)
    local first = (self.page - 1) * self.perpage + 1
    self.view = view
    self.offline = nil
    self.perpage = nil -- makes the plain list measure itself again
    self:_recalculateDimen()
    self.page = math.max(1, math.ceil(first / self.perpage))
    self:updateItems(1)
end

function CoverMenu:onCloseWidget()
    self:stopFetching()
    Menu.onCloseWidget(self)
end

-- Makes the folder, and clears out covers of books that are gone or have a new one.
function CoverMenu.tidy(books)
    util.makePath(FOLDER)
    local keep = {}
    for i, book in ipairs(books) do
        local path = coverPath(book)
        if path then keep[path] = true end
    end
    local ok, iter, state = pcall(lfs.dir, FOLDER)
    if not ok then return end
    local old = {}
    for name in iter, state do
        local path = FOLDER .. "/" .. name
        if name:match("%.jpg$") and not keep[path] then table.insert(old, path) end
    end
    for i, path in ipairs(old) do os.remove(path) end
end

return CoverMenu
