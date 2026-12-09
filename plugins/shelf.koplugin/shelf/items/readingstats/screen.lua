--[[--
Reading Stats screen. Port of CrossPlay's ReadingStatsActivity and ReadingStatsScreens, fed from KOReader's
statistics database (see db.lua).

Main screen, top to bottom: this week's reading time as the headline (Sunday through today) with the daily
streak beside it, a bar chart of minutes a day for the last two weeks (this week solid, last week grey with an
outline, today's day letter inverted, minutes above every bar, a minutes axis on the left), then the books
finished this year, newest first, each with the day it was finished. When the year holds more books than
fit, the last row becomes "All N books", which opens the whole year a page at a time.
]]

local Core = require("shelf/items/readingstats/core")
local DB = require("shelf/items/readingstats/db")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local _ = require("gettext")

local Stats = GameScreen:extend{
    item_id = "readingstats",
    title = _("Reading Stats"),
    rules = _([[Reading Stats shows how much you read and which books you finished. The numbers come from KOReader's Statistics plugin, so only reading done with Statistics turned on is counted.

The big figure is this week's reading time (Sunday through today). Beside it is your streak: the number of days in a row, ending today (or yesterday, if you have not read yet today), with at least one minute of reading each.

The chart shows minutes read each day for the last two weeks. Black bars are this week, grey bars with an outline are last week. Today's day letter is on a black square.

Finished books lists the books you reached the last page of this year, newest first, with the day you got there. A book you finished twice this year is listed once, on the first day. Tap "All books" to see the whole list a page at a time.

Pages you read for less than the Statistics plugin's minimum time are not recorded by it, so they are not counted here either.]]),
}

local MARGIN = Draw.S(12)
local ROW_H = Draw.S(62)
local DOOR_H = Draw.S(46)
local HEAD_H = Draw.S(26)
local DATE_W = Draw.S(52)
local TITLE_PX = { Draw.S(21), Draw.S(18), Draw.S(15) }
local TITLE_LINES = { 2, 2, 3 }

function Stats:setup()
    self.view = "main"
    self.books_page = 1
    self:reload()
end

--- Reads the database again.
function Stats:reload()
    local tally, kind, msg = DB.load()
    self.tally, self.err_kind, self.err_msg = tally, kind, msg
    self.mcache = {}
    self:updateChrome()
end

function Stats:updateChrome()
    if self.view == "books" then
        self.title = _("Finished books")
        local pages = self:bookPages()
        self.status = pages > 1 and string.format(_("Page %d of %d"), self.books_page, pages) or ""
    else
        self.title = _("Reading Stats")
        self.status = ""
    end
end

function Stats:applyChrome()
    self:updateChrome()
    if self.title_bar then
        self:rebuild()            -- the footer changes the body size, which the page count depends on
        self:updateChrome()
        self.title_bar:setSubTitle(self.status, true)
        self:refresh()
    end
end

function Stats:save() end

-- Measuring --------------------------------------------------------------------------------------

function Stats:measure(px, s)
    local cache = self.mcache[px]
    if not cache then
        cache = {}
        self.mcache[px] = cache
    end
    local w = cache[s]
    if not w then
        w = Draw.textSize(s, { size = Draw.px2size(px) })
        cache[s] = w
    end
    return w
end

-- Layout -----------------------------------------------------------------------------------------

--- Rectangles of the main screen for a body of w x h, body-local.
function Stats:mainLayout(w, h)
    local L = { w = w, h = h }
    L.head_y = Draw.S(10)
    L.rule_y = L.head_y + Draw.S(80)
    L.chart = { x = MARGIN, y = L.rule_y + Draw.S(14), w = w - 2 * MARGIN, h = Draw.S(212) }
    L.books_y = L.chart.y + L.chart.h + Draw.S(12)
    local list_y = L.books_y + HEAD_H + 2
    local room = h - list_y - MARGIN
    local count = self.tally and #self.tally:books() or 0
    local rows = math.floor(room / ROW_H)
    L.door = false
    if count > rows then
        L.door = true
        rows = math.max(0, math.floor((room - DOOR_H - Draw.S(6)) / ROW_H))
        L.door_rect = { x = MARGIN, y = h - MARGIN - DOOR_H, w = w - 2 * MARGIN, h = DOOR_H }
    end
    L.list_y = list_y
    L.rows = math.min(rows, count)
    return L
end

function Stats:booksPerPage(h)
    local avail = h - HEAD_H - 2 - MARGIN - Draw.S(6)
    return math.max(1, math.floor(avail / ROW_H))
end

function Stats:bookPages()
    local count = self.tally and #self.tally:books() or 0
    local _w, h = self:bodySize()
    return math.max(1, math.ceil(count / self:booksPerPage(h)))
end

-- Painting ---------------------------------------------------------------------------------------

function Stats:paintBody(bb, x, y, w, h)
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    if not self.tally then return self:paintMessage(bb, x, y, w, h) end
    if self.view == "books" then return self:paintBooks(bb, x, y, w, h) end
    self:paintMain(bb, x, y, w, h)
end

function Stats:paintMessage(bb, x, y, w, h)
    local kind = self.err_kind
    local head
    local more
    if kind == "no_date" then
        head = _("No date yet")
        more = _("Reading is counted by day, so this device needs its date set. Set the date and time (or join Wi-Fi so it can be set), then come back.")
    elseif kind == "unreadable" then
        head = _("Statistics cannot be read")
        more = _("KOReader's statistics database is there but could not be used.")
    else
        head = _("No reading stats yet")
        more = _("Reading Stats uses KOReader's Statistics plugin. Make sure the Statistics plugin is turned on, open a book and read for a while, then come back here.")
    end
    Draw.text(bb, head, x + MARGIN, y + Draw.S(20), { size = Draw.px2size(Draw.S(34)), bold = true, maxw = w - 2 * MARGIN })
    Draw.rect(bb, x + MARGIN, y + Draw.S(66), w - 2 * MARGIN, Draw.S(2), Draw.BLACK)
    local ty = y + Draw.S(82)
    ty = ty + Draw.para(bb, more, x + MARGIN, ty, w - 2 * MARGIN, { size = Draw.px2size(Draw.S(24)) }) + Draw.S(14)
    if self.err_msg and kind ~= "no_date" then
        ty = ty + Draw.para(bb, self.err_msg, x + MARGIN, ty, w - 2 * MARGIN, { size = Draw.px2size(Draw.S(20)), color = Draw.DARK }) + Draw.S(14)
    end
    Draw.para(bb, _("Database: ") .. DB.path(), x + MARGIN, ty, w - 2 * MARGIN, { size = Draw.px2size(Draw.S(17)), color = Draw.DARK })
end

local function bracketsFor(bb, x, y, w, h, arm, t)
    local ink = Draw.BLACK
    Draw.rect(bb, x, y, arm, t, ink); Draw.rect(bb, x, y, t, arm, ink)
    Draw.rect(bb, x + w - arm, y, arm, t, ink); Draw.rect(bb, x + w - t, y, t, arm, ink)
    Draw.rect(bb, x, y + h - t, arm, t, ink); Draw.rect(bb, x, y + h - arm, t, arm, ink)
    Draw.rect(bb, x + w - arm, y + h - t, arm, t, ink); Draw.rect(bb, x + w - t, y + h - arm, t, arm, ink)
end

function Stats:paintChart(bb, cx, cy, cw, ch)
    local cells = self.tally:chart()
    local num_px = Draw.S(15)
    local num_size = Draw.px2size(num_px)
    local _nw, num_h = Draw.textSize("0", { size = num_size })
    local axis_w = Draw.S(36)
    local legend_h = Draw.S(20)
    local letters_h = 2 * num_h + Draw.S(6)
    local plot_x = cx + axis_w
    local plot_w = cw - axis_w
    local plot_top = cy + num_h + Draw.S(6)
    local baseline = cy + ch - letters_h - legend_h - Draw.S(4)
    local ceiling = baseline - plot_top
    local col_w = plot_w / Core.CHART_DAYS
    local bar_w = math.floor(col_w - Draw.S(5))

    local peak = 0
    for _i, c in ipairs(cells) do peak = math.max(peak, c.seconds) end
    local axis = Core.axis(peak)
    local scale = ceiling / (axis.top * 60)

    -- gridlines and axis labels
    for _i, v in ipairs(axis.ticks) do
        local gy = baseline - math.floor(v * 60 * scale)
        if v > 0 then Draw.rect(bb, plot_x, gy, plot_w, 1, Draw.LIGHT) end
        Draw.text(bb, tostring(v), plot_x - Draw.S(5), gy, { size = num_size, align = "right", valign = "middle", color = Draw.DARK })
    end
    Draw.text(bb, _("min"), cx, cy - Draw.S(2), { size = num_size, color = Draw.DARK })
    -- week divider between last week and this week
    local first_this
    for i, c in ipairs(cells) do if c.this_week then first_this = i break end end
    if first_this and first_this > 1 then
        local dx = math.floor(plot_x + (first_this - 1) * col_w)
        Draw.rect(bb, dx, plot_top, 1, baseline - plot_top + letters_h - Draw.S(2), Draw.GRAY)
    end

    for i, c in ipairs(cells) do
        local bx = math.floor(plot_x + (i - 1) * col_w + (col_w - bar_w) / 2)
        local minutes = math.floor(c.seconds / 60)
        if minutes > 0 then
            local bh = math.max(Draw.S(2), math.floor(c.seconds * scale))
            local by = baseline - bh
            if c.this_week then
                Draw.rect(bb, bx, by, bar_w, bh, Draw.BLACK)
            else
                Draw.rect(bb, bx, by, bar_w, bh, Draw.GRAY)
                Draw.frame(bb, bx, by, bar_w, bh, math.max(2, Draw.S(1.2)), Draw.BLACK)
            end
            Draw.text(bb, Core.barLabel(c.seconds), bx + bar_w / 2, by - Draw.S(2),
                { size = num_size, align = "center", valign = "bottom", bold = c.this_week })
        end
        -- day letter and date under the ground line
        local lx = bx + bar_w / 2
        local ly = baseline + Draw.S(4)
        if c.today then
            Draw.rect(bb, bx, ly - 1, bar_w, num_h + 2, Draw.BLACK)
            Draw.text(bb, c.letter, lx, ly, { size = num_size, align = "center", bold = true, color = Draw.WHITE })
        else
            Draw.text(bb, c.letter, lx, ly, { size = num_size, align = "center", bold = true })
        end
        Draw.text(bb, tostring(c.date), lx, ly + num_h + Draw.S(1), { size = num_size, align = "center", color = Draw.DARK })
    end
    Draw.rect(bb, plot_x, baseline, plot_w, math.max(2, Draw.S(1.2)), Draw.BLACK)

    -- legend
    local lgy = cy + ch - legend_h + Draw.S(2)
    local sq = Draw.S(11)
    local lx = plot_x
    Draw.rect(bb, lx, lgy + Draw.S(3), sq, sq, Draw.GRAY)
    Draw.frame(bb, lx, lgy + Draw.S(3), sq, sq, 2, Draw.BLACK)
    local tw = Draw.text(bb, _("Last week"), lx + sq + Draw.S(5), lgy, { size = num_size })
    lx = lx + sq + Draw.S(5) + tw + Draw.S(22)
    Draw.rect(bb, lx, lgy + Draw.S(3), sq, sq, Draw.BLACK)
    Draw.text(bb, _("This week"), lx + sq + Draw.S(5), lgy, { size = num_size })
end

--- One book row: the date at the left, the title wrapped into the space beside it.
function Stats:paintBookRow(bb, x, y, w, book, rule)
    local date_px = Draw.S(17)
    Draw.text(bb, Core.formatDay(book.day), x, y + ROW_H / 2, { size = Draw.px2size(date_px), valign = "middle", bold = true })
    local tx = x + DATE_W + Draw.S(8)
    local tw = w - DATE_W - Draw.S(8)
    local lines, idx = Core.fitTitle(book.title, tw, TITLE_PX, TITLE_LINES,
        function(px, s) return self:measure(px, s) end, Core.breakWords)
    local px = TITLE_PX[idx]
    local size = Draw.px2size(px)
    local _tw, lh = Draw.textSize("Ag", { size = size })
    local top = y + (ROW_H - #lines * lh) / 2
    for i, line in ipairs(lines) do
        Draw.text(bb, line, tx, top + (i - 1) * lh, { size = size })
    end
    if rule then Draw.rect(bb, x, y + ROW_H - 1, w, 1, Draw.LIGHT) end
end

function Stats:paintHeading(bb, x, y, w, count)
    Draw.text(bb, string.format(_("Finished in %d"), self.tally:year()), x, y + HEAD_H / 2,
        { size = Draw.px2size(Draw.S(19)), bold = true, valign = "middle" })
    if count > 0 then
        Draw.text(bb, count == 1 and _("1 book") or string.format(_("%d books"), count), x + w, y + HEAD_H / 2,
            { size = Draw.px2size(Draw.S(19)), align = "right", valign = "middle" })
    end
    Draw.rect(bb, x, y + HEAD_H, w, 2, Draw.BLACK)
end

function Stats:paintMain(bb, x, y, w, h)
    local L = self:mainLayout(w, h)
    local t = self.tally
    -- headline: this week's time, the streak on the right
    local big = Draw.px2size(Draw.S(40))
    Draw.text(bb, Core.durationText(t:weekSeconds()), x + MARGIN, y + L.head_y, { size = big, bold = true })
    Draw.text(bb, Core.streakText(t:streak(), t:streakAtCap()), x + w - MARGIN, y + L.head_y + Draw.S(10),
        { size = Draw.px2size(Draw.S(23)), bold = true, align = "right" })
    Draw.text(bb, _("This week (Sunday to today)"), x + MARGIN, y + L.head_y + Draw.S(52), { size = Draw.px2size(Draw.S(18)), color = Draw.DARK })
    Draw.rect(bb, x, y + L.rule_y, w, Draw.S(2), Draw.BLACK)

    -- chart
    local c = L.chart
    if t:anySession() or t:anyInChart() then
        self:paintChart(bb, x + c.x, y + c.y, c.w, c.h)
    else
        Draw.text(bb, _("Minutes you read each day show up here"), x + c.x + c.w / 2, y + c.y + c.h / 2,
            { size = Draw.px2size(Draw.S(22)), align = "center", valign = "middle", color = Draw.DARK })
    end
    bracketsFor(bb, x + c.x - Draw.S(6), y + c.y - Draw.S(8), c.w + Draw.S(12), c.h + Draw.S(12), Draw.S(14), Draw.S(2))

    -- books
    local books = t:books()
    self:paintHeading(bb, x + MARGIN, y + L.books_y, w - 2 * MARGIN, #books)
    if #books == 0 then
        Draw.text(bb, _("None yet"), x + MARGIN, y + L.list_y + Draw.S(10), { size = Draw.px2size(Draw.S(24)), color = Draw.DARK })
        return
    end
    for i = 1, L.rows do
        self:paintBookRow(bb, x + MARGIN, y + L.list_y + (i - 1) * ROW_H, w - 2 * MARGIN, books[i], i < L.rows or L.door)
    end
    if L.door then
        local d = L.door_rect
        Draw.box(bb, x + d.x, y + d.y, d.w, d.h, { fill = Draw.WHITE, border = Draw.S(2), r = Draw.S(6) })
        Draw.text(bb, string.format(_("All %d books"), #books), x + d.x + d.w / 2, y + d.y + d.h / 2,
            { size = Draw.px2size(Draw.S(22)), bold = true, align = "center", valign = "middle" })
    end
end

function Stats:paintBooks(bb, x, y, w, h)
    local books = self.tally:books()
    self:paintHeading(bb, x + MARGIN, y + Draw.S(2), w - 2 * MARGIN, #books)
    if #books == 0 then
        Draw.text(bb, _("None yet"), x + MARGIN, y + HEAD_H + Draw.S(14), { size = Draw.px2size(Draw.S(24)), color = Draw.DARK })
        return
    end
    local per = self:booksPerPage(h)
    local first = (self.books_page - 1) * per + 1
    local last = math.min(first + per - 1, #books)
    for i = first, last do
        self:paintBookRow(bb, x + MARGIN, y + Draw.S(2) + HEAD_H + 2 + (i - first) * ROW_H, w - 2 * MARGIN, books[i], i < last)
    end
end

-- Input ------------------------------------------------------------------------------------------

function Stats:showBooks(page)
    self.view = "books"
    self.books_page = page or 1
    self:applyChrome()
end

function Stats:showMain()
    self.view = "main"
    self:applyChrome()
end

function Stats:turn(delta)
    if self.view ~= "books" or not self.tally then return false end
    local to = self.books_page + delta
    if to < 1 or to > self:bookPages() then return false end
    self.books_page = to
    self:updateChrome()
    if self.title_bar then self:setStatus(self.status) end
    return true
end

function Stats:onBodyTap(lx, ly, w, h)
    if not self.tally or self.view ~= "main" then return false end
    local L = self:mainLayout(w, h)
    if L.door then
        local d = L.door_rect
        if lx >= d.x and lx < d.x + d.w and ly >= d.y - Draw.S(6) and ly < d.y + d.h + Draw.S(6) then
            self:showBooks(1)
        end
    end
    return false
end

function Stats:onBodySwipe(direction)
    if direction == "north" or direction == "west" then return self:turn(1) end
    if direction == "south" or direction == "east" then return self:turn(-1) end
    return false
end

function Stats:onKeyNext() return self:turn(1) end
function Stats:onKeyPrev() return self:turn(-1) end

function Stats:close()
    if self.view == "books" then
        self:showMain()
    else
        GameScreen.close(self)
    end
end

function Stats:getButtons()
    if self.view == "books" and self.tally then
        return {
            { text = _("Previous"), callback = function() if self:turn(-1) then self:refreshBody() end end },
            { text = _("Next"), callback = function() if self:turn(1) then self:refreshBody() end end },
            { text = _("Back"), callback = function() self:showMain() end },
        }
    end
    return nil
end

function Stats:getMenuItems()
    local items = {}
    if self.tally and #self.tally:books() > 0 and self.view == "main" then
        table.insert(items, { text = _("All finished books"), callback = function() self:showBooks(1) end })
    end
    if self.view == "books" then
        table.insert(items, { text = _("Back to stats"), callback = function() self:showMain() end })
    end
    table.insert(items, { text = _("Read the statistics again"), callback = function()
        self:reload()
        self:applyChrome()
    end })
    table.insert(items, { text = _("Where do the numbers come from?"), callback = function()
        self:message(_("From KOReader's Statistics plugin database:\n") .. DB.path())
    end })
    return items
end

return Stats
