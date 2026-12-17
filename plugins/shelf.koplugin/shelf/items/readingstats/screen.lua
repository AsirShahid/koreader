--[[--
Reading Stats: the one screen for reading statistics, fed from KOReader's statistics database (see db.lua).

Before this there were several: KOReader's own five (Current book, Reading progress, Time range, Calendar view,
Today's timeline), Kinda's summary, Bookshelf's streak taps and this app's week chart, and which one came up
depended on where it was asked for. Now every one of those ways in lands here (crossplay_stats.lua sends them),
on the tab that matches what was asked:

    Overview   today, this week and the streak; minutes a day for the last two weeks; the book being read with
               its progress and the time left; this month, this year and all time
    Calendar   a month at a time, each day shaded by how long was read; a tap on a day opens that day (its
               hours and its books)
    Books      everything with reading time, the one read last first; a tap on one opens that book (progress,
               time read and left, pages, pace, days, dates, and its own two weeks)
    Totals     today to all time in one table, the records, and the hours of the day the reading happens in; a
               tap on a row opens that period (its days or months as bars, what was read in it, its best day)

A book is a page inside Books as a day is a page inside the Calendar, and a period is a page inside Totals
(Asir, Dec 17, of the table: "Clicking any of these should lead to a page with more detailed information about
those periods"). Until 0.5.4 there was a "Book" tab beside
"Books": two tabs a letter apart, one of them showing whichever book had been picked on the other (Asir, Dec 17:
"The book and books tabs are kinda confusing").

The page buttons (and a swipe) walk through the tabs in that order and wrap at both ends; inside a day they step
a day at a time, inside a book a book at a time, inside a period a period at a time. "Back to the calendar",
"All books" and "All periods" (or the Back key, or the tab itself) return to the month, the list and the table;
the X and Home close the screen from anywhere.

Every tappable thing registers its rectangle while it is painted (self.hits, by id: "tab:calendar",
"day:20438", "book:12", "month:prev", ...), so a tap is looked up in what is on the screen, and the tests tap
the same rectangles.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Core = require("shelf/items/readingstats/core")
local DB = require("shelf/items/readingstats/db")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local logger = require("logger")
local _ = require("gettext")

local Stats = GameScreen:extend{
    item_id = "readingstats",
    title = _("Reading Stats"),
    start = nil, -- { tab = "overview" | "calendar" | "day" | "books" | "book" | "totals", day = n, book = id }
    rules = _([[Reading Stats is the one place for your reading numbers. They come from KOReader's Statistics plugin, so only reading done with Statistics turned on is counted. Time your X4 Pro sent to the sync server is counted too once it has been brought in.

Overview: today, this week (Sunday through today) and your streak, the minutes read each day for the last two weeks (black bars are this week, grey bars last week), the book you are reading with the time left at your own pace in it, and this month, this year and all time.

Calendar: a month at a time. The darker a day, the longer you read. Tap the arrows to change month, and a day to see its hours and what you read, the longest read first. When a list does not all fit, its last line shows the rest: tap it.

Books: everything with reading time, the one read last first, books and articles alike. An article is anything from AMBOSS or News, or with no author named; articles are marked Article and are counted apart from books when they are finished. Tap a book to see it in full: progress, time read and left, your pace, and its last two weeks. All books goes back to the list, and the arrows beside it go to the next and the previous book. Things read for under a minute are added up in one row at the end of the list.

Totals: every period side by side, your best day and longest streak, and the hours of the day you read in. Tap a period to open it: how many days you read and your best one, a bar for each day (a week or a month) or each month (a year or all time), and what you read in it with the time each took. Tap a bar to open that day or month in the Calendar, and a title to open it in Books. All periods goes back to the table.

The page buttons and a swipe go through the tabs in order and wrap around; inside a day they go a day at a time, inside a book a book at a time, and inside a period a period at a time. A streak is the number of days in a row, ending today (or yesterday, if you have not read yet today), with at least one minute of reading each. Pages you read for less than the Statistics plugin's minimum time are not recorded by it, so they are not counted here either.]]),
}

local TABS = {
    { id = "overview", text = _("Overview") },
    { id = "calendar", text = _("Calendar") },
    { id = "books", text = _("Books") },
    { id = "totals", text = _("Totals") },
}
Stats.TABS = TABS

local MARGIN = Draw.S(12)
local TAB_H = Draw.S(40)
local ROW_H = Draw.S(62)
local HEAD_H = Draw.S(26)
local GAP = Draw.S(10)
-- A calendar day, by Core.heat: the fill and the ink on it.
local HEAT_FILL = { Blitbuffer.COLOR_GRAY_D, Blitbuffer.COLOR_GRAY_B, Blitbuffer.COLOR_DARK_GRAY, Blitbuffer.COLOR_BLACK }
local HEAT_INK = { Draw.BLACK, Draw.BLACK, Draw.BLACK, Draw.WHITE }
-- Small print (a line under a title, a label over a figure). Not Draw.DARK: mid grey in thin letters this size
-- all but vanishes on the Verta's panel (Asir's photo of Books, Dec 17: the line under each title unreadable).
local SOFT = Blitbuffer.COLOR_GRAY_3 or Draw.BLACK
local HEAT_LABEL = { _("under 15 min"), _("15 to 30"), _("30 to 60"), _("an hour or more") }

local function F(units) return Draw.px2size(Draw.S(units)) end
local function line(n) return math.max(1, Draw.S(n)) end

local function pagesText(n)
    return n == 1 and _("1 page") or string.format(_("%d pages"), n)
end

local function daysText(n)
    return n == 1 and _("1 day") or string.format(_("%d days"), n)
end

local function twelveHour()
    return G_reader_settings ~= nil and G_reader_settings:isTrue("twelve_hour_clock")
end

--- "48 s", "1 min 12 s"
local function perPageText(secs)
    secs = math.floor(secs + 0.5)
    if secs < 60 then return string.format(_("%d s"), secs) end
    if secs % 60 == 0 then return string.format(_("%d min"), secs / 60) end
    return string.format(_("%d min %d s"), math.floor(secs / 60), secs % 60)
end

-- State --------------------------------------------------------------------------------------------

function Stats:setup()
    self.tab = "overview"
    self.books_page = 1
    self.day = nil
    self.hits = {}
    self:reload()
    self:goTo(self.start, true)
end

--- The UI this screen was opened over (the reader with a book open, or the library).
function Stats:hostUI()
    return self.shelf and self.shelf.ui or nil
end

--- The book open in the reader under this screen: { id (its row in the statistics, or nil), page, total,
--- title, authors }, or nil in the library.
function Stats:openBook()
    local ui = self:hostUI()
    if not (ui and ui.document) then return nil end
    local open = {}
    pcall(function()
        local st = ui.statistics
        open.id = st and st.id_curr_book or nil
        open.page = ui:getCurrentPage()
        open.total = ui.document:getPageCount()
        local props = ui.doc_props or {}
        open.title = props.display_title or props.title
        open.authors = props.authors
    end)
    return open
end

--- Reads the database again. The open book's pages since its last write go in first, as on a sleep, so the
--- numbers include the minutes just read.
function Stats:reload()
    local ui = self:hostUI()
    local st = ui and ui.statistics
    if st and type(st.insertDB) == "function" then pcall(st.insertDB, st) end
    local data, kind, msg = DB.loadAll()
    self.data, self.err_kind, self.err_msg = data, kind, msg
    self.tally = data and data.tally or nil
    self.mcache = {}
    self.day_cache = {}
    self.period_cache = {}
    self.book_days = {}
    self.periods, self.records, self.extra_book, self.open_id = nil, nil, nil, nil
    if not data then return end
    self.periods = Core.periods(data.days, data.today)
    self.records = Core.records(data.days, data.today)
    local y, m = Core.civilFromDays(data.today)
    self.cal_year, self.cal_month = self.cal_year or y, self.cal_month or m
    local open = self:openBook()
    if open then
        local row
        for _i, b in ipairs(data.books) do
            if open.id and b.id == open.id then row = b break end
        end
        if not row then
            -- Opened, and nothing written for it yet: it still is the book being read.
            row = { id = open.id or -1, title = Core.cleanTitle(open.title), secs = 0, read_pages = 0, covered = 0,
                    article = Core.isArticle(open.authors),
                    authors = type(open.authors) == "string" and open.authors ~= "" and Core.cleanTitle(open.authors) or nil,
                    progress = 0, page = 0, total = 0, highlights = 0, notes = 0 }
            self.extra_book = row
        end
        row.open = true
        if open.page and open.total and open.total > 0 then
            row.page, row.total = open.page, open.total
            row.progress = math.min(open.page / open.total, 1)
        end
        self.open_id = row.id
    end
    if self.book_id and not self:bookById(self.book_id) then self.book_id = nil end
end

--- What was read in a period and at which hours (DB.rangeDetail), read once per period.
function Stats:periodDetail(key)
    local got = self.period_cache[key]
    if got == nil then
        local from, to = Core.periodSpan(self.periods[key], self.records and self.records.first_any)
        got = DB.rangeDetail(from, to) or false
        self.period_cache[key] = got
    end
    return got or nil
end

function Stats:bookById(id)
    if self.extra_book and self.extra_book.id == id then return self.extra_book end
    for _i, b in ipairs(self.data and self.data.books or {}) do
        if b.id == id then return b end
    end
    return nil
end

--- The book shown in full inside Books, or nil while Books shows its list.
function Stats:book()
    if not (self.data and self.book_id) then return nil end
    return self:bookById(self.book_id)
end

--- The open book, else the one read last (the Overview's card, and what "a book" means when none is named).
function Stats:currentBook()
    if not self.data then return nil end
    if self.open_id then return self:bookById(self.open_id) end
    return self.data.books[1]
end

--- The Books tab's rows: every book read for a minute or more, then one row adding up the rest.
function Stats:bookRows()
    if self.rows_cache and self.rows_cache.data == self.data then return self.rows_cache.rows end
    local rows, short_n, short_secs = {}, 0, 0
    for _i, b in ipairs(self.data and self.data.books or {}) do
        if b.secs >= Core.COUNTED_SECONDS then
            rows[#rows + 1] = b
        else
            short_n, short_secs = short_n + 1, short_secs + b.secs
        end
    end
    local listed = #rows
    if short_n > 0 then rows[#rows + 1] = { short = true, count = short_n, secs = short_secs } end
    self.rows_cache = { data = self.data, rows = rows, listed = listed }
    return rows
end

function Stats:contentSize()
    local w, h = self:bodySize()
    return w, h - TAB_H
end

function Stats:booksPerPage()
    local _w, h = self:contentSize()
    return math.max(1, math.floor((h - HEAD_H - Draw.S(10) - Draw.S(28)) / ROW_H))
end

function Stats:bookPages()
    return math.max(1, math.ceil(#self:bookRows() / self:booksPerPage()))
end

function Stats:dayDetail(day)
    local det = self.day_cache[day]
    if det == nil then
        det = DB.dayDetail(day) or false
        self.day_cache[day] = det
    end
    return det or nil
end

function Stats:daysOfBook(id)
    local got = self.book_days[id]
    if got == nil then
        local days, counted = DB.bookDays(id)
        got = days and { days = days, counted = counted } or false
        self.book_days[id] = got
    end
    return got or nil
end

-- Moving about -------------------------------------------------------------------------------------

--- Shows a tab, a day or a book: { tab, day, book }. Unknown or nothing: the Overview. "book" is one book inside
--- Books: the one named, else the open one, else the one read last.
function Stats:goTo(opts, quiet)
    opts = opts or {}
    local tab = opts.tab or "overview"
    self.day = nil
    self.book_id = nil
    self.period = nil
    self.list_page = 1
    if tab == "day" then
        self.tab = "calendar"
        if self.data then self:openDay(opts.day or self.data.today, true) end
    elseif tab == "period" or (tab == "totals" and opts.period) then
        self.tab = "totals"
        self:openPeriod(opts.period or "week", true)
    elseif tab == "book" or (tab == "books" and opts.book) then
        self.tab = "books"
        local b = (opts.book and self:bookById(opts.book)) or (tab == "book" and self:currentBook()) or nil
        if b then self:openBookPage(b.id, true) end
    else
        local known = false
        for _i, t in ipairs(TABS) do if t.id == tab then known = true end end
        self.tab = known and tab or "overview"
    end
    if self.tab == "books" and not self.book_id then
        self.books_page = math.min(opts.page or self.books_page or 1, self:bookPages())
    end
    if not quiet and self.title_bar then self:refreshBody() end
end

--- The books a book's arrows and the page buttons step through: the list's own rows, in its order.
function Stats:listedBooks()
    local list = {}
    for _i, b in ipairs(self:bookRows()) do
        if not b.short then list[#list + 1] = b end
    end
    return list
end

--- Where the book shown is in that list, and how long the list is (nil, n when it is not in it: read for under
--- a minute, or opened and nothing written yet).
function Stats:bookPlace()
    local list = self:listedBooks()
    for i, b in ipairs(list) do
        if b.id == self.book_id then return i, #list end
    end
    return nil, #list
end

--- Shows one book in full, inside Books. The list behind it turns to the page that book is on, so "All books"
--- comes back to where it is.
function Stats:openBookPage(id, quiet)
    if not (self.data and self:bookById(id)) then return false end
    self.day = nil
    self.period = nil
    self.tab = "books"
    self.book_id = id
    local at = self:bookPlace()
    if at then self.books_page = math.ceil(at / self:booksPerPage()) end
    if not quiet and self.title_bar then self:refreshBody() end
    return true
end

--- The next or the previous book of the list; it wraps at both ends, as the tabs do.
function Stats:stepBook(delta)
    local list = self:listedBooks()
    if #list == 0 then return false end
    local at = self:bookPlace()
    local to = at and ((at - 1 + delta) % #list + 1) or (delta > 0 and 1 or #list)
    if list[to].id == self.book_id then return false end
    return self:openBookPage(list[to].id, true)
end

--- Back from a book to the list.
function Stats:closeBookPage()
    if not self.book_id then return false end
    self.book_id = nil
    self.books_page = math.min(math.max(self.books_page or 1, 1), self:bookPages())
    return true
end

--- Shows one period of the Totals table in full, inside Totals (a key of Core.PERIOD_KEYS).
function Stats:openPeriod(key, quiet)
    if not (self.data and self.periods and self.periods[key]) then return false end
    self.day, self.book_id = nil, nil
    self.tab = "totals"
    self.period = key
    self.list_page = 1
    if not quiet and self.title_bar then self:refreshBody() end
    return true
end

--- Where the period shown is in the table.
function Stats:periodPlace()
    for i, k in ipairs(Core.PERIOD_KEYS) do
        if k == self.period then return i, #Core.PERIOD_KEYS end
    end
    return 1, #Core.PERIOD_KEYS
end

--- The next or the previous row of the table; it wraps at both ends.
function Stats:stepPeriod(delta)
    local at, n = self:periodPlace()
    return self:openPeriod(Core.PERIOD_KEYS[(at - 1 + delta) % n + 1], true)
end

--- Back from a period to the table.
function Stats:closePeriod()
    if not self.period then return false end
    self.period = nil
    return true
end

function Stats:openDay(day, quiet)
    if not self.data then return end
    day = math.min(day, self.data.today)
    self.day = day
    self.period = nil
    self.list_page = 1
    self.tab = "calendar" -- a day is a page of the calendar, wherever it was opened from: Back lands there
    local y, m = Core.civilFromDays(day)
    self.cal_year, self.cal_month = y, m
    if not quiet and self.title_bar then self:refreshBody() end
end

--- The first month the calendar goes back to: the month of the first day read.
function Stats:firstMonth()
    local first = self.records and self.records.first_day or self.data.today
    local y, m = Core.civilFromDays(first)
    return y * 12 + m
end

function Stats:canMonth(delta)
    local at = self.cal_year * 12 + self.cal_month + delta
    local ty, tm = Core.civilFromDays(self.data.today)
    return at >= self:firstMonth() and at <= ty * 12 + tm
end

function Stats:turnMonth(delta)
    if not self:canMonth(delta) then return false end
    self.cal_year, self.cal_month = Core.monthShift(self.cal_year, self.cal_month, delta)
    return true
end

function Stats:canDay(delta)
    local to = self.day + delta
    local first = self.records and self.records.first_day or self.data.today
    return to <= self.data.today and to >= first
end

--- A page button or a swipe: the next or the previous page of the whole screen (a day at a time inside a day).
function Stats:step(delta)
    if not self.data then return false end
    if self.day then
        if not self:canDay(delta) then return false end
        self:openDay(self.day + delta, true)
        return true
    end
    if self.book_id then return self:stepBook(delta) end
    if self.period then return self:stepPeriod(delta) end
    local seq = Core.sequence(self:bookPages())
    self.tab, self.books_page = Core.stepSequence(seq, self.tab, self.books_page, delta)
    return true
end

function Stats:onKeyNext() return self:step(1) end
function Stats:onKeyPrev() return self:step(-1) end

function Stats:onBodySwipe(direction)
    if direction == "north" or direction == "west" then return self:step(1) end
    if direction == "south" or direction == "east" then return self:step(-1) end
    return false
end

--- Back (the key, where a reader has one) leaves a day for the calendar and a book for the list first. The X in
--- the corner and Home always close the whole screen: on the Verta the X is the only way out, and it should not
--- take two taps.
function Stats:onShelfClose()
    if self.day then
        self.day = nil
        self:refreshBody()
        return true
    end
    if self:closeBookPage() or self:closePeriod() then
        self:refreshBody()
        return true
    end
    self:close()
    return true
end

function Stats:show()
    Stats.live = self
    return GameScreen.show(self)
end

function Stats:onCloseWidget()
    if Stats.live == self then Stats.live = nil end
    GameScreen.onCloseWidget(self)
end

function Stats:save() end

-- Taps ---------------------------------------------------------------------------------------------

--- Registers a tappable rectangle (absolute coordinates, as painted) under an id.
function Stats:hit(id, ax, ay, w, h, fn)
    local o = self.origin
    self.hits[#self.hits + 1] = { id = id, x = ax - o.x, y = ay - o.y, w = w, h = h, fn = fn }
end

--- The rectangle registered under `id` at the last paint (body-local), or nil.
function Stats:hitRect(id)
    for _i, r in ipairs(self.hits) do
        if r.id == id then return r end
    end
    return nil
end

function Stats:onBodyTap(lx, ly)
    for i = #self.hits, 1, -1 do
        local r = self.hits[i]
        if lx >= r.x and lx < r.x + r.w and ly >= r.y and ly < r.y + r.h then
            local ok, changed = pcall(r.fn)
            if not ok then logger.warn("Reading Stats: tap on", r.id, "failed:", changed) return false end
            return changed ~= false
        end
    end
    return false
end

-- Measuring ----------------------------------------------------------------------------------------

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

-- Painting: shared pieces ----------------------------------------------------------------------------

function Stats:paintBody(bb, x, y, w, h)
    self.hits = {}
    self.origin = { x = x, y = y }
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    if not self.data then return self:paintMessage(bb, x, y, w, h) end
    self:paintTabs(bb, x, y, w)
    local cy, ch = y + TAB_H, h - TAB_H
    if self.day then return self:paintDay(bb, x, cy, w, ch) end
    if self.tab == "calendar" then return self:paintCalendar(bb, x, cy, w, ch) end
    if self.tab == "books" and self:book() then return self:paintBook(bb, x, cy, w, ch) end
    if self.tab == "books" then return self:paintBooks(bb, x, cy, w, ch) end
    if self.tab == "totals" and self.period then return self:paintPeriod(bb, x, cy, w, ch) end
    if self.tab == "totals" then return self:paintTotals(bb, x, cy, w, ch) end
    return self:paintOverview(bb, x, cy, w, ch)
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
    Draw.text(bb, head, x + MARGIN, y + Draw.S(20), { size = F(34), bold = true, maxw = w - 2 * MARGIN })
    Draw.rect(bb, x + MARGIN, y + Draw.S(66), w - 2 * MARGIN, Draw.S(2), Draw.BLACK)
    local ty = y + Draw.S(82)
    ty = ty + Draw.para(bb, more, x + MARGIN, ty, w - 2 * MARGIN, { size = F(24) }) + Draw.S(14)
    if self.err_msg and kind ~= "no_date" then
        ty = ty + Draw.para(bb, self.err_msg, x + MARGIN, ty, w - 2 * MARGIN, { size = F(20), color = SOFT }) + Draw.S(14)
    end
    Draw.para(bb, _("Database: ") .. DB.path(), x + MARGIN, ty, w - 2 * MARGIN, { size = F(17), color = SOFT })
end

function Stats:paintTabs(bb, x, y, w)
    local cw = w / #TABS
    local active = self.tab
    for i, t in ipairs(TABS) do
        local tx = math.floor(x + (i - 1) * cw)
        local tw = math.floor(x + i * cw) - tx
        local on = t.id == active
        if on then Draw.rect(bb, tx, y, tw, TAB_H, Draw.BLACK) end
        Draw.text(bb, t.text, tx + tw / 2, y + TAB_H / 2, { size = F(19), bold = on, align = "center", valign = "middle",
            color = on and Draw.WHITE or Draw.BLACK, maxw = tw - Draw.S(6) })
        if not on and i > 1 and TABS[i - 1].id ~= active then
            Draw.rect(bb, tx, y + Draw.S(10), 1, TAB_H - Draw.S(20), Draw.GRAY)
        end
        self:hit("tab:" .. t.id, tx, y, tw, TAB_H, function()
            if self.tab == t.id and not self.day and not self.book_id and not self.period then return false end
            self:goTo({ tab = t.id }, true)
            return true
        end)
    end
    Draw.rect(bb, x, y + TAB_H - line(1.2), w, line(1.2), Draw.BLACK)
end

--- A small box: a grey heading, a big figure and a line under it.
function Stats:paintCard(bb, x, y, w, h, head, value, sub)
    local pad = Draw.S(9)
    Draw.frame(bb, x, y, w, h, line(0.8), Draw.DARK, Draw.S(6))
    Draw.text(bb, head, x + pad, y + Draw.S(7), { size = F(14), bold = true, color = SOFT, maxw = w - 2 * pad })
    local vsize = Draw.fitSize(value, w - 2 * pad, Draw.S(34), { bold = true, max = F(29) })
    Draw.text(bb, value, x + pad, y + h * 0.5, { size = vsize, bold = true, valign = "middle" })
    if sub and sub ~= "" then
        Draw.text(bb, sub, x + pad, y + h - Draw.S(7), { size = F(15), color = SOFT, valign = "bottom", maxw = w - 2 * pad })
    end
end

--- A progress bar: an outline, filled from the left by `frac`.
local function paintBar(bb, x, y, w, h, frac)
    Draw.frame(bb, x, y, w, h, line(0.8), Draw.BLACK)
    local fill = math.floor((w - 2) * math.min(math.max(frac or 0, 0), 1) + 0.5)
    if fill > 0 then Draw.rect(bb, x + 1, y + 1, fill, h - 2, Draw.BLACK) end
end

local function bracketsFor(bb, x, y, w, h, arm, t)
    local ink = Draw.BLACK
    Draw.rect(bb, x, y, arm, t, ink); Draw.rect(bb, x, y, t, arm, ink)
    Draw.rect(bb, x + w - arm, y, arm, t, ink); Draw.rect(bb, x + w - t, y, t, arm, ink)
    Draw.rect(bb, x, y + h - t, arm, t, ink); Draw.rect(bb, x, y + h - arm, t, arm, ink)
    Draw.rect(bb, x + w - arm, y + h - t, arm, t, ink); Draw.rect(bb, x + w - t, y + h - arm, t, arm, ink)
end

--- A filled arrow head pointing left (dir -1) or right (dir 1), centred on (cx, cy).
local function arrow(bb, cx, cy, size, dir, color)
    for i = 0, size do
        local half = size - i
        local px = dir > 0 and (cx - size / 2 + i) or (cx + size / 2 - i)
        Draw.rect(bb, px, cy - half, 1, 2 * half + 1, color)
    end
end

--- Minutes a day for a fortnight (cells from Core.chartCells or the tally): this week solid, last week grey
--- with an outline, today's day letter inverted, minutes above every bar, a minutes axis on the left.
function Stats:paintChart(bb, cells, cx, cy, cw, ch)
    local num_size = F(15)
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

    for _i, v in ipairs(axis.ticks) do
        local gy = baseline - math.floor(v * 60 * scale)
        if v > 0 then Draw.rect(bb, plot_x, gy, plot_w, 1, Draw.LIGHT) end
        Draw.text(bb, tostring(v), plot_x - Draw.S(5), gy, { size = num_size, align = "right", valign = "middle", color = SOFT })
    end
    Draw.text(bb, _("min"), cx, cy - Draw.S(2), { size = num_size, color = SOFT })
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
        local lx = bx + bar_w / 2
        local ly = baseline + Draw.S(4)
        if c.today then
            Draw.rect(bb, bx, ly - 1, bar_w, num_h + 2, Draw.BLACK)
            Draw.text(bb, c.letter, lx, ly, { size = num_size, align = "center", bold = true, color = Draw.WHITE })
        else
            Draw.text(bb, c.letter, lx, ly, { size = num_size, align = "center", bold = true })
        end
        Draw.text(bb, tostring(c.date), lx, ly + num_h + Draw.S(1), { size = num_size, align = "center", color = SOFT })
        -- A day of the chart opens that day.
        if c.seconds >= Core.COUNTED_SECONDS then
            self:hit("day:" .. c.day, math.floor(plot_x + (i - 1) * col_w), plot_top, math.floor(col_w),
                baseline - plot_top + letters_h, function() self:openDay(c.day, true) return true end)
        end
    end
    Draw.rect(bb, plot_x, baseline, plot_w, math.max(2, Draw.S(1.2)), Draw.BLACK)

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

--- The chart in its corner brackets, or a line saying what will show there.
function Stats:paintChartBox(bb, cells, any, x, y, w, h, empty_text)
    local inset = Draw.S(8)
    if any then
        self:paintChart(bb, cells, x + inset, y + inset + Draw.S(2), w - 2 * inset, h - 2 * inset - Draw.S(2))
    else
        Draw.text(bb, empty_text, x + w / 2, y + h / 2, { size = F(21), align = "center", valign = "middle", color = SOFT,
            maxw = w - 2 * inset })
    end
    bracketsFor(bb, x, y, w, h, Draw.S(14), Draw.S(2))
end

--- 24 bars, one an hour of the day. `full` = the seconds a full-height bar stands for (nil: the tallest hour).
function Stats:paintHours(bb, hours, x, y, w, h, full)
    local num_size = F(15)
    local _nw, num_h = Draw.textSize("0", { size = num_size })
    local baseline = y + h - num_h - Draw.S(5)
    local top = y + Draw.S(2)
    local col_w = w / 24
    local bar_w = math.max(2, math.floor(col_w - Draw.S(3)))
    local peak = full or 0
    if not full then
        for hr = 0, 23 do peak = math.max(peak, hours[hr] or 0) end
    end
    local twelve = twelveHour()
    for hr = 0, 23 do
        local bx = math.floor(x + hr * col_w + (col_w - bar_w) / 2)
        local secs = hours[hr] or 0
        if secs > 0 and peak > 0 then
            local bh = math.max(Draw.S(2), math.floor((baseline - top) * math.min(secs / peak, 1)))
            Draw.rect(bb, bx, baseline - bh, bar_w, bh, Draw.BLACK)
        end
        if hr % 6 == 0 then
            Draw.rect(bb, math.floor(x + hr * col_w), baseline, 1, Draw.S(5), Draw.BLACK)
            Draw.text(bb, Core.hourLabel(hr, twelve), math.floor(x + hr * col_w) + Draw.S(3), baseline + Draw.S(4),
                { size = num_size, color = SOFT })
        end
    end
    Draw.rect(bb, x, baseline, w, math.max(2, Draw.S(1.2)), Draw.BLACK)
end

local function heading(bb, text, x, y, w, right)
    Draw.text(bb, text, x, y + HEAD_H / 2, { size = F(19), bold = true, valign = "middle", maxw = w })
    if right then
        Draw.text(bb, right, x + w, y + HEAD_H / 2, { size = F(18), align = "right", valign = "middle", color = SOFT })
    end
    Draw.rect(bb, x, y + HEAD_H, w, 2, Draw.BLACK)
end

-- Overview -----------------------------------------------------------------------------------------

function Stats:streakValue()
    local t = self.data.tally
    local n = t:streak()
    if n <= 0 then return _("None") end
    if t:streakAtCap() then return string.format(_("%d+ days"), n) end
    return daysText(n)
end

--- "2 hr 9 min read · about 4 hr left", "Finished 17 Nov", ...
function Stats:bookLine(b)
    local pace = Core.bookPace(b)
    local read = string.format(_("%s read"), Core.durationText(b.secs))
    if b.finished and not b.open and pace.progress >= 1 then
        return string.format(_("%s · finished %s"), read, Core.formatDayYear(b.finished, self.data.tally:year()))
    end
    if pace.left and pace.left >= 60 then
        return string.format(_("%s · about %s left"), read, Core.durationText(pace.left))
    end
    return read
end

function Stats:paintNowCard(bb, x, y, w, h)
    local b = self:currentBook()
    local pad = Draw.S(10)
    Draw.frame(bb, x, y, w, h, line(0.8), Draw.DARK, Draw.S(6))
    if not b then
        Draw.text(bb, _("The book you are reading shows up here"), x + w / 2, y + h / 2,
            { size = F(20), align = "center", valign = "middle", color = SOFT, maxw = w - 2 * pad })
        return
    end
    Draw.text(bb, b.open and _("READING NOW") or _("LAST READ"), x + pad, y + Draw.S(7), { size = F(14), bold = true, color = SOFT })
    Draw.text(bb, _("Details"), x + w - pad - Draw.S(14), y + Draw.S(7), { size = F(14), color = SOFT, align = "right" })
    arrow(bb, x + w - pad - Draw.S(5), y + Draw.S(15), Draw.S(5), 1, Draw.DARK)
    Draw.text(bb, b.title, x + pad, y + Draw.S(26), { size = F(23), bold = true, maxw = w - 2 * pad })
    local pct = string.format("%d%%", math.floor(b.progress * 100 + 0.5))
    local pw = Draw.text(bb, pct, x + w - pad, y + Draw.S(57), { size = F(19), bold = true, align = "right" })
    paintBar(bb, x + pad, y + Draw.S(62), w - 2 * pad - pw - Draw.S(10), Draw.S(11), b.progress)
    Draw.text(bb, self:bookLine(b), x + pad, y + h - Draw.S(8), { size = F(17), valign = "bottom", maxw = w - 2 * pad })
    self:hit("now", x, y, w, h, function()
        self:goTo({ tab = "book" }, true)
        return true
    end)
end

function Stats:paintOverview(bb, x, y, w, h)
    local d, t, P, R = self.data, self.data.tally, self.periods, self.records
    local wide = w > h * 1.2
    local colx, colw = x + MARGIN, w - 2 * MARGIN
    local top = y + GAP
    local card_h, now_h = Draw.S(78), Draw.S(112)
    local left_w = wide and math.floor(colw * 0.5) or colw
    local cw = math.floor((left_w - 2 * GAP) / 3)

    local function cards(cy)
        self:paintCard(bb, colx, cy, cw, card_h, _("TODAY"), Core.durationText(P.today.secs), pagesText(P.today.pages))
        self:paintCard(bb, colx + cw + GAP, cy, cw, card_h, _("THIS WEEK"), Core.durationText(t:weekSeconds()),
            pagesText(P.week.pages))
        local best = R.longest and R.longest.len or 0
        self:paintCard(bb, colx + 2 * (cw + GAP), cy, left_w - 2 * (cw + GAP), card_h, _("STREAK"), self:streakValue(),
            best > 0 and string.format(_("best %s"), daysText(best)) or "")
        for i, id in ipairs({ "today", "week", "streak" }) do
            self:hit("card:" .. id, colx + (i - 1) * (cw + GAP), cy, cw, card_h, function()
                if id == "today" and P.today.secs >= Core.COUNTED_SECONDS then
                    self:openDay(d.today, true)
                elseif id == "week" then
                    self:openPeriod("week", true)
                else
                    self:goTo({ tab = id == "streak" and "calendar" or "totals" }, true)
                end
                return true
            end)
        end
    end
    local function totals(cy)
        local y_, m_ = Core.civilFromDays(d.today)
        -- Books and articles apart, when the card is wide enough to say both (portrait); else the books alone.
        local n_books, n_articles = t:finishedCounts()
        local finished = Core.finishedText(n_books, n_articles)
        if finished and Draw.textSize(finished, { size = F(15) }) > cw - 2 * Draw.S(9) then
            finished = Core.finishedText(n_books, n_articles, true)
        end
        self:paintCard(bb, colx, cy, cw, card_h, Core.monthName(m_):upper(), Core.durationText(P.month.secs),
            string.format(_("%s read"), daysText(P.month.days)))
        self:paintCard(bb, colx + cw + GAP, cy, cw, card_h, tostring(y_), Core.durationText(P.year.secs),
            finished or _("none finished yet"))
        self:paintCard(bb, colx + 2 * (cw + GAP), cy, left_w - 2 * (cw + GAP), card_h, _("ALL TIME"), Core.durationText(P.all.secs),
            R.first_day and string.format(_("since %s"), Core.formatDayYear(R.first_day, y_)) or "")
        -- Each opens its own period, inside Totals.
        for i, key in ipairs({ "month", "year", "all" }) do
            self:hit("card:" .. key, colx + (i - 1) * (cw + GAP), cy, cw, card_h, function() return self:openPeriod(key, true) end)
        end
    end
    local any = t:anySession() or t:anyInChart()
    local empty = _("Minutes you read each day show up here")
    if wide then
        -- Two columns: the figures down the left, spread over the height, and the chart filling the right.
        local spare = h - 2 * GAP - (2 * card_h + now_h)
        local vgap = math.max(GAP, math.min(Draw.S(30), math.floor(spare / 2)))
        cards(top)
        self:paintNowCard(bb, colx, top + card_h + vgap, left_w, now_h)
        totals(top + card_h + vgap + now_h + vgap)
        local chx = colx + left_w + Draw.S(16)
        local chh = math.min(h - 2 * GAP, Draw.S(430))
        self:paintChartBox(bb, t:chart(), any, chx, top, colx + colw - chx, chh, empty)
    else
        cards(top)
        local rest = card_h + GAP + now_h + GAP + card_h + GAP
        local chart_h = math.max(Draw.S(170), math.min(Draw.S(370), h - 2 * GAP - rest - Draw.S(8)))
        local cy = top + card_h + GAP + Draw.S(4)
        self:paintChartBox(bb, t:chart(), any, colx, cy, colw, chart_h, empty)
        cy = cy + chart_h + GAP + Draw.S(4)
        self:paintNowCard(bb, colx, cy, colw, now_h)
        totals(cy + now_h + GAP)
    end
end

-- Book ---------------------------------------------------------------------------------------------

function Stats:bookFacts(b)
    local d = self.data
    local year = d.tally:year()
    local pace = Core.bookPace(b)
    local days = b.id and self:daysOfBook(b.id)
    local dash = "-"
    local left
    if pace.progress >= 1 or (b.finished and not b.open and pace.left == 0) then
        left = _("Finished")
    elseif pace.left and pace.left >= 60 then
        left = string.format(_("about %s"), Core.durationText(pace.left))
    else
        left = dash
    end
    local daily = d.tally:totals().fortnight / Core.CHART_DAYS
    local to_go = pace.progress < 1 and Core.daysToFinish(pace.left, daily) or nil
    return {
        { _("Time read"), Core.durationText(b.secs) },
        { _("Time left"), left },
        { _("Pages read"), tostring(b.read_pages or 0) },
        { _("A page takes"), pace.per_page and perPageText(pace.per_page) or dash },
        { _("Pages an hour"), pace.per_hour and tostring(math.floor(pace.per_hour + 0.5)) or dash },
        { _("Days read"), days and tostring(days.counted) or dash },
        { _("Started"), b.first and Core.formatDayYear(b.first, year) or dash },
        { _("Last read"), b.last and Core.formatDayYear(b.last, year) or dash },
        { _("Highlights, notes"), string.format("%d, %d", b.highlights or 0, b.notes or 0) },
        { _("Done in, at your pace"), to_go and string.format(_("about %s"), daysText(to_go)) or dash },
    }
end

--- The bar over a book: "All books" on the left (back to the list), and on the right where this book is in the
--- list with an arrow each side for the previous and the next one. Returns its height.
function Stats:paintBookBar(bb, x, y, w)
    local at, n = self:bookPlace()
    return self:paintBackBar(bb, x, y, w, { prefix = "book", label = _("All books"), arrows = n > 1 or (n == 1 and not at),
        place = at and string.format(_("%d of %d"), at, n) or "",
        on_back = function() return self:closeBookPage() end,
        on_prev = function() return self:stepBook(-1) end, on_next = function() return self:stepBook(1) end })
end

--- The bar over a page that sits inside a tab (a book inside Books, a period inside Totals): the way back on the
--- left, and on the right where this one is among the others with an arrow each side. `o` = { prefix (the tap
--- targets are prefix:back, prefix:prev, prefix:next), label, place, arrows, on_back, on_prev, on_next, title and
--- subtitle (two lines in the middle of the bar, where the page has no room for a heading of its own) }.
--- Returns its height.
function Stats:paintBackBar(bb, x, y, w, o)
    local colx, colw = x + MARGIN, w - 2 * MARGIN
    local bar_h = Draw.S(40)
    local by = y + Draw.S(7)
    local lw = Draw.textSize(o.label, { size = F(19), bold = true })
    local bw = lw + Draw.S(44)
    Draw.box(bb, colx, by, bw, bar_h, { fill = Draw.WHITE, border = Draw.S(2), r = Draw.S(6) })
    arrow(bb, colx + Draw.S(15), by + bar_h / 2, Draw.S(7), -1, Draw.BLACK)
    Draw.text(bb, o.label, colx + Draw.S(30), by + bar_h / 2, { size = F(19), bold = true, valign = "middle" })
    self:hit(o.prefix .. ":back", x, y, bw + MARGIN + Draw.S(12), bar_h + Draw.S(14), o.on_back)

    local right_edge = colx + colw -- where the middle of the bar ends
    if o.arrows then
        local zone = Draw.S(64)
        local rx = colx + colw
        local text = o.place or ""
        local tw = text ~= "" and Draw.textSize(text, { size = F(18) }) or 0
        local mid = rx - zone - tw / 2 - Draw.S(4)
        if text ~= "" then Draw.text(bb, text, mid, by + bar_h / 2, { size = F(18), align = "center", valign = "middle" }) end
        local lx = mid - tw / 2 - Draw.S(4) - zone
        right_edge = lx
        arrow(bb, lx + zone / 2, by + bar_h / 2, Draw.S(10), -1, Draw.BLACK)
        arrow(bb, rx - zone / 2, by + bar_h / 2, Draw.S(10), 1, Draw.BLACK)
        self:hit(o.prefix .. ":prev", lx, y, zone, bar_h + Draw.S(14), o.on_prev)
        self:hit(o.prefix .. ":next", rx - zone, y, zone + MARGIN, bar_h + Draw.S(14), o.on_next)
    end
    if o.title then
        -- In the middle of the screen when it fits there, else in the middle of the room between the two ends.
        local left_edge = colx + bw + Draw.S(12)
        local mid = x + w / 2
        local half = math.min(mid - left_edge, right_edge - Draw.S(12) - mid)
        if half < Draw.S(110) then
            mid = (left_edge + right_edge - Draw.S(12)) / 2
            half = (right_edge - Draw.S(12) - left_edge) / 2
        end
        local sub = o.subtitle and o.subtitle ~= ""
        Draw.text(bb, o.title, mid, by + (sub and Draw.S(12) or bar_h / 2), { size = F(sub and 23 or 25), bold = true, align = "center",
            valign = "middle", maxw = 2 * half })
        if sub then
            Draw.text(bb, o.subtitle, mid, by + Draw.S(32), { size = F(15), align = "center", valign = "middle", color = SOFT, maxw = 2 * half })
        end
    end
    local used = Draw.S(7) + bar_h + Draw.S(8)
    Draw.rect(bb, colx, y + used - 1, colw, 1, Draw.LIGHT)
    return used
end

function Stats:paintBook(bb, x, y, w, h)
    local b = self:book()
    if not b then return self:paintBooks(bb, x, y, w, h) end
    local bar = self:paintBookBar(bb, x, y, w)
    y, h = y + bar, h - bar
    local d = self.data
    local year = d.tally:year()
    local wide = w > h * 1.2
    local colx, colw = x + MARGIN, w - 2 * MARGIN
    local left_w = wide and math.floor(colw * 0.52) or colw
    local cy = y + GAP

    local status
    if b.open then
        status = _("OPEN NOW")
    elseif b.finished and b.progress >= 1 then
        status = string.format(_("FINISHED %s"), Core.formatDayYear(b.finished, year):upper())
    elseif b.last then
        status = string.format(_("LAST READ %s"), Core.formatDayYear(b.last, year):upper())
    else
        status = ""
    end
    Draw.text(bb, status, colx, cy, { size = F(14), bold = true, color = SOFT })
    cy = cy + Draw.S(22)

    local sizes = { Draw.S(29), Draw.S(25), Draw.S(21) }
    local lines, idx = Core.fitTitle(b.title, left_w, sizes, { 2, 2, 3 },
        function(px, s) return (Draw.textSize(s, { size = Draw.px2size(px), bold = true })) end, Core.breakWords)
    local tsize = Draw.px2size(sizes[idx])
    local _tw, lh = Draw.textSize("Ag", { size = tsize, bold = true })
    for i, text in ipairs(lines) do
        Draw.text(bb, text, colx, cy + (i - 1) * lh, { size = tsize, bold = true, maxw = left_w })
    end
    cy = cy + #lines * lh
    if b.authors then
        Draw.text(bb, b.authors, colx, cy + Draw.S(1), { size = F(18), color = SOFT, maxw = left_w })
        cy = cy + Draw.S(24)
    end
    cy = cy + Draw.S(10)

    paintBar(bb, colx, cy, left_w, Draw.S(14), b.progress)
    cy = cy + Draw.S(19)
    local where = string.format("%d%%", math.floor(b.progress * 100 + 0.5))
    if (b.total or 0) > 0 then where = where .. string.format(_(" · page %d of %d"), b.page, b.total) end
    Draw.text(bb, where, colx, cy, { size = F(18), bold = true })
    cy = cy + Draw.S(30)
    Draw.rect(bb, colx, cy, left_w, 2, Draw.BLACK)
    cy = cy + Draw.S(8)

    local facts = self:bookFacts(b)
    local rows = math.ceil(#facts / 2)
    local room = (wide and (y + h - GAP) or (y + h - GAP - Draw.S(190))) - cy
    local fact_h = math.max(Draw.S(40), math.min(Draw.S(54), math.floor(room / rows)))
    local half = math.floor(left_w / 2)
    for i, f in ipairs(facts) do
        local col, row = (i - 1) % 2, math.floor((i - 1) / 2)
        local fx, fy = colx + col * half, cy + row * fact_h
        Draw.text(bb, f[1], fx, fy, { size = F(15), color = SOFT, maxw = half - Draw.S(8) })
        Draw.text(bb, f[2], fx, fy + Draw.S(17), { size = F(22), bold = true, maxw = half - Draw.S(8) })
    end
    cy = cy + rows * fact_h

    local of_book = b.id and self:daysOfBook(b.id)
    local cells = Core.chartCells(of_book and of_book.days or {}, d.today)
    local any = false
    for _i, c in ipairs(cells) do if c.seconds > 0 then any = true end end
    local empty = b.secs > 0 and _("Not read in the last two weeks") or _("Nothing recorded for this book yet")
    local label = _("This book, the last two weeks")
    if wide then
        local chx = colx + left_w + Draw.S(16)
        local chw = colx + colw - chx
        Draw.text(bb, label, chx, y + GAP, { size = F(15), bold = true, color = SOFT })
        self:paintChartBox(bb, cells, any, chx, y + GAP + Draw.S(24), chw, math.min(h - 2 * GAP - Draw.S(24), Draw.S(430)), empty)
    else
        local chh = y + h - GAP - cy - Draw.S(26)
        if chh >= Draw.S(140) then
            Draw.text(bb, label, colx, cy + Draw.S(2), { size = F(15), bold = true, color = SOFT })
            self:paintChartBox(bb, cells, any, colx, cy + Draw.S(26), colw, math.min(chh, Draw.S(280)), empty)
        end
    end
end

-- Calendar -----------------------------------------------------------------------------------------

--- The header shared by the calendar and a day: an arrow each side of a title, each arrow a tap target.
function Stats:paintPager(bb, x, y, w, title, prev_id, next_id, can_prev, can_next, on_prev, on_next)
    local hh = Draw.S(48)
    local zone = Draw.S(84)
    Draw.text(bb, title, x + w / 2, y + hh / 2, { size = F(27), bold = true, align = "center", valign = "middle", maxw = w - 2 * zone })
    arrow(bb, x + MARGIN + Draw.S(22), y + hh / 2, Draw.S(11), -1, can_prev and Draw.BLACK or Draw.LIGHT)
    arrow(bb, x + w - MARGIN - Draw.S(22), y + hh / 2, Draw.S(11), 1, can_next and Draw.BLACK or Draw.LIGHT)
    if can_prev then self:hit(prev_id, x, y, zone, hh, on_prev) end
    if can_next then self:hit(next_id, x + w - zone, y, zone, hh, on_next) end
    return hh
end

function Stats:paintCalendar(bb, x, y, w, h)
    local d = self.data
    local g = Core.monthGrid(self.cal_year, self.cal_month)
    local colx, colw = x + MARGIN, w - 2 * MARGIN
    local cy = y + Draw.S(4)
    cy = cy + self:paintPager(bb, x, cy, w, string.format("%s %d", Core.monthName(g.month), g.year),
        "month:prev", "month:next", self:canMonth(-1), self:canMonth(1),
        function() return self:turnMonth(-1) end, function() return self:turnMonth(1) end)
    local secs, pages, n = Core.sumDays(d.days, g.first, g.last)
    local sub = secs > 0 and string.format(_("%s · %s read · %s"), Core.durationText(secs), daysText(n), pagesText(pages))
        or _("Nothing read this month")
    Draw.text(bb, sub, x + w / 2, cy, { size = F(18), align = "center", color = SOFT, maxw = colw })
    cy = cy + Draw.S(30)

    local letters = { "S", "M", "T", "W", "T", "F", "S" }
    local cell_w = math.floor(colw / 7)
    for c = 1, 7 do
        Draw.text(bb, letters[c], colx + (c - 1) * cell_w + cell_w / 2, cy, { size = F(16), bold = true, align = "center", color = SOFT })
    end
    cy = cy + Draw.S(24)

    local legend_h = Draw.S(34)
    local cell_h = math.min(math.floor(cell_w * 1.15), math.floor((y + h - GAP - legend_h - cy) / #g.weeks))
    local gap = line(1.5)
    for r, week in ipairs(g.weeks) do
        for c = 1, 7 do
            local day = week[c]
            if day then
                local px, py = colx + (c - 1) * cell_w, cy + (r - 1) * cell_h
                local bw, bh = cell_w - gap, cell_h - gap
                local v = d.days[day]
                local heat = Core.heat(v and v.secs)
                local future = day > d.today
                local ink = Draw.BLACK
                if heat > 0 then
                    Draw.rect(bb, px, py, bw, bh, HEAT_FILL[heat])
                    ink = HEAT_INK[heat]
                else
                    Draw.frame(bb, px, py, bw, bh, 1, Draw.LIGHT)
                    if future then ink = Draw.GRAY end
                end
                Draw.text(bb, tostring(Core.dayOfMonth(day)), px + Draw.S(5), py + Draw.S(2), { size = F(16), bold = not future, color = ink })
                if heat > 0 then
                    Draw.text(bb, Core.shortDuration(v.secs), px + bw / 2, py + bh - Draw.S(5),
                        { size = Draw.fitSize(Core.shortDuration(v.secs), bw - Draw.S(6), Draw.S(26), { bold = true, max = F(19) }),
                          bold = true, align = "center", valign = "bottom", color = ink })
                    self:hit("day:" .. day, px, py, bw, bh, function() self:openDay(day, true) return true end)
                end
                if day == d.today then
                    Draw.frame(bb, px, py, bw, bh, line(2), heat == 4 and Draw.GRAY or Draw.BLACK)
                end
            end
        end
    end
    cy = cy + #g.weeks * cell_h + Draw.S(8)

    -- What the shades mean.
    local sq = Draw.S(14)
    local lx = colx
    for i = 1, 4 do
        Draw.rect(bb, lx, cy + Draw.S(2), sq, sq, HEAT_FILL[i])
        local tw = Draw.text(bb, HEAT_LABEL[i], lx + sq + Draw.S(5), cy, { size = F(15), color = SOFT })
        lx = lx + sq + Draw.S(5) + tw + Draw.S(16)
    end
end

-- A day --------------------------------------------------------------------------------------------

--- The rows of a list that may not all fit between `ry` and `bottom`, a page of them at a time. All are drawn
--- when they fit. When they do not, the place of the last row holds a line that is a tap target ("list:more"):
--- "Show 2 more · 16 min" turns to the next page of the list and, on its last page, "Back to the start of the
--- list" to the first. Until 0.5.4 that line only said "and 2 more · 16 min" and the rest could not be seen
--- (Asir, Dec 17: "it should like give me the option to click and see what the other books I read that day
--- were too"). `row(item, ry)` draws one row of ROW_H. Returns how many rows a page holds, and the pages.
function Stats:paintPagedList(bb, items, x, ry, w, bottom, row)
    local fit = math.max(0, math.floor((bottom - ry) / ROW_H))
    if #items <= fit then
        self.list_page = 1
        for _i, it in ipairs(items) do
            row(it, ry)
            ry = ry + ROW_H
        end
        return fit, 1
    end
    local more_h = Draw.S(44) -- the line is lower than a row, so it often costs no row at all
    local per = math.max(1, math.floor((bottom - ry - more_h) / ROW_H))
    local pages = math.ceil(#items / per)
    self.list_page = math.min(math.max(self.list_page or 1, 1), pages)
    local first = (self.list_page - 1) * per + 1
    local last = math.min(first + per - 1, #items)
    for i = first, last do
        row(items[i], ry)
        ry = ry + ROW_H
    end
    local rest, rest_secs = #items - last, 0
    for i = last + 1, #items do rest_secs = rest_secs + (items[i].secs or 0) end
    local my = ry + Draw.S(22)
    local text = rest > 0 and string.format(_("Show %d more · %s"), rest, Core.durationText(rest_secs)) or _("Back to the start of the list")
    Draw.text(bb, text, x, my, { size = F(19), bold = true, valign = "middle", maxw = w - Draw.S(120) })
    local aw = Draw.S(26)
    arrow(bb, x + w - Draw.S(6), my, Draw.S(8), rest > 0 and 1 or -1, Draw.BLACK)
    Draw.text(bb, string.format(_("%d of %d"), self.list_page, pages), x + w - aw, my, { size = F(16), align = "right", valign = "middle", color = SOFT })
    self:hit("list:more", x, ry, w, math.max(more_h, math.min(ROW_H, bottom - ry)), function()
        self.list_page = rest > 0 and self.list_page + 1 or 1
        return true
    end)
    return per, pages
end

function Stats:paintDay(bb, x, y, w, h)
    local det = self:dayDetail(self.day)
    local colx, colw = x + MARGIN, w - 2 * MARGIN
    local cy = y + Draw.S(4)
    cy = cy + self:paintPager(bb, x, cy, w, Core.formatLongDay(self.day), "day:prev", "day:next", self:canDay(-1), self:canDay(1),
        function() return self:step(-1) end, function() return self:step(1) end)
    local sub
    if det and det.secs > 0 then
        sub = string.format(_("%s · %s"), Core.durationText(det.secs), pagesText(det.pages))
    else
        sub = _("Nothing read this day")
    end
    Draw.text(bb, sub, x + w / 2, cy, { size = F(18), align = "center", color = SOFT, maxw = colw })
    cy = cy + Draw.S(32)

    local back_h = Draw.S(46)
    local wide = w > h * 1.2
    -- Wide: the way back sits under the hours on the left, so the titles on the right have the whole height.
    local bottom = wide and (y + h - GAP) or (y + h - GAP - back_h - GAP)
    local list_x, list_w, list_y = colx, colw, cy
    local hours_h = Draw.S(wide and 150 or 120)
    local hx, hw = colx, colw
    if wide then
        hw = math.floor(colw * 0.46)
        list_x, list_w = colx + hw + Draw.S(18), colw - hw - Draw.S(18)
    end
    Draw.text(bb, _("Hour by hour (a full bar is the whole hour)"), hx, cy, { size = F(15), bold = true, color = SOFT, maxw = hw })
    self:paintHours(bb, det and det.hours or {}, hx, cy + Draw.S(22), hw, hours_h, 3600)
    if not wide then list_y = cy + Draw.S(22) + hours_h + Draw.S(14) end

    local books = det and det.books or {}
    heading(bb, _("Read this day"), list_x, list_y, list_w, #books > 0 and (#books == 1 and _("1 title") or string.format(_("%d titles"), #books)) or nil)
    local ry = list_y + HEAD_H + 2
    local twelve = twelveHour()
    self:paintPagedList(bb, books, list_x, ry, list_w, bottom, function(b, ry_)
        local time_w = Draw.text(bb, b.secs < 60 and _("under 1 min") or Core.durationText(b.secs), list_x + list_w, ry_ + Draw.S(8),
            { size = F(20), bold = b.secs >= 60, align = "right" })
        Draw.text(bb, b.title, list_x, ry_ + Draw.S(8), { size = F(21), bold = true, maxw = list_w - time_w - Draw.S(12) })
        Draw.text(bb, string.format(_("%s to %s · %s"), Core.clockText(b.from, twelve), Core.clockText(b.to, twelve), pagesText(b.pages)),
            list_x, ry_ + Draw.S(34), { size = F(16), color = SOFT, maxw = list_w })
        Draw.rect(bb, list_x, ry_ + ROW_H - 1, list_w, 1, Draw.LIGHT)
        self:hit("book:" .. b.id, list_x, ry_, list_w, ROW_H, function()
            self:goTo({ tab = "book", book = b.id }, true)
            return true
        end)
    end)

    local bw = math.min(wide and hw or colw, Draw.S(280))
    local bx, by = (wide and hx + math.floor((hw - bw) / 2) or x + math.floor((w - bw) / 2)), y + h - GAP - back_h
    Draw.box(bb, bx, by, bw, back_h, { fill = Draw.WHITE, border = Draw.S(2), r = Draw.S(6) })
    Draw.text(bb, _("Back to the calendar"), bx + bw / 2, by + back_h / 2, { size = F(21), bold = true, align = "center", valign = "middle" })
    self:hit("day:back", bx, by - Draw.S(6), bw, back_h + Draw.S(12), function()
        self.day = nil
        return true
    end)
end

-- Books --------------------------------------------------------------------------------------------

function Stats:paintBooks(bb, x, y, w, h)
    local d = self.data
    local year = d.tally:year()
    local rows = self:bookRows()
    local listed = self.rows_cache.listed
    local colx, colw = x + MARGIN, w - 2 * MARGIN
    local finished = Core.finishedText(d.tally:finishedCounts())
    heading(bb, listed == 1 and _("1 title read") or string.format(_("%d titles read"), listed), colx, y + Draw.S(4), colw,
        finished and string.format(_("%s in %d"), finished, year) or nil)
    if #rows == 0 then
        Draw.text(bb, _("None yet"), colx, y + HEAD_H + Draw.S(18), { size = F(24), color = SOFT })
        return
    end
    local per = self:booksPerPage()
    local pages = self:bookPages()
    self.books_page = math.min(math.max(self.books_page, 1), pages)
    local first = (self.books_page - 1) * per + 1
    local last = math.min(first + per - 1, #rows)
    local right_w = Draw.S(92)
    local chev = Draw.S(26) -- room at the right edge for the arrow that says a row opens
    local ry = y + Draw.S(4) + HEAD_H + 2
    for i = first, last do
        local b = rows[i]
        if b.short then
            Draw.text(bb, b.count == 1 and _("1 more, read for under a minute") or string.format(_("%d more, each read for under a minute"), b.count),
                colx, ry + ROW_H / 2, { size = F(18), color = SOFT, valign = "middle", maxw = colw - right_w })
            Draw.text(bb, Core.shortDuration(b.secs), colx + colw, ry + ROW_H / 2, { size = F(18), color = SOFT, align = "right", valign = "middle" })
        else
            local tw = colw - right_w - chev - Draw.S(10)
            local redge = colx + colw - chev
            Draw.text(bb, b.title, colx, ry + Draw.S(7), { size = F(21), bold = true, maxw = tw })
            local sub = string.format(_("%s · %s"), Core.durationText(b.secs), pagesText(b.read_pages))
            if b.article then sub = _("Article · ") .. sub end
            if b.open then
                sub = sub .. _(" · open now")
            elseif b.last then
                sub = sub .. string.format(_(" · read %s"), Core.formatDayYear(b.last, year))
            end
            Draw.text(bb, sub, colx, ry + Draw.S(34), { size = F(16), color = SOFT, maxw = tw })
            local rx = redge - right_w
            if b.finished and b.progress >= 1 and not b.open then
                Draw.text(bb, _("Finished"), redge, ry + Draw.S(8), { size = F(18), bold = true, align = "right" })
                Draw.text(bb, Core.formatDayYear(b.finished, year), redge, ry + Draw.S(34), { size = F(16), color = SOFT, align = "right" })
            else
                Draw.text(bb, string.format("%d%%", math.floor(b.progress * 100 + 0.5)), redge, ry + Draw.S(7),
                    { size = F(21), bold = true, align = "right" })
                paintBar(bb, rx, ry + Draw.S(40), right_w, Draw.S(8), b.progress)
            end
            arrow(bb, colx + colw - Draw.S(6), ry + ROW_H / 2, Draw.S(8), 1, Draw.BLACK)
            self:hit("book:" .. b.id, colx, ry, colw, ROW_H, function() return self:openBookPage(b.id, true) end)
        end
        if i < last then Draw.rect(bb, colx, ry + ROW_H - 1, colw, 1, Draw.LIGHT) end
        ry = ry + ROW_H
    end
    if pages > 1 then
        Draw.text(bb, string.format(_("Page %d of %d"), self.books_page, pages), colx + colw, y + h - Draw.S(8),
            { size = F(17), align = "right", valign = "bottom", color = SOFT })
    end
end

-- Totals -------------------------------------------------------------------------------------------

function Stats:periodLabel(key)
    local y, m = Core.civilFromDays(self.data.today)
    if key == "today" then return _("Today") end
    if key == "yesterday" then return _("Yesterday") end
    if key == "week" then return _("This week") end
    if key == "last_week" then return _("Last week") end
    if key == "month" then return Core.monthName(m) end
    if key == "last_month" then
        local _ly, lm = Core.monthShift(y, m, -1)
        return Core.monthName(lm)
    end
    if key == "year" then return tostring(y) end
    return _("All time")
end

function Stats:recordLines()
    local R, year = self.records, self.data.tally:year()
    local dash = "-"
    local out = {}
    out[#out + 1] = { _("Best day"), R.best and string.format(_("%s on %s"), Core.durationText(R.best.secs), Core.formatDayYear(R.best.day, year)) or dash }
    local L = R.longest
    if L and L.len > 1 then
        out[#out + 1] = { _("Longest streak"), string.format(_("%s, %s to %s"), daysText(L.len), Core.formatDayYear(L.from, year), Core.formatDayYear(L.to, year)) }
    else
        out[#out + 1] = { _("Longest streak"), L and daysText(L.len) or dash }
    end
    out[#out + 1] = { _("A day with reading"), R.days_read > 0 and string.format(_("%s on average"), Core.durationText(R.avg_read_day)) or dash }
    out[#out + 1] = { _("Days read"), R.first_day and string.format(_("%d since %s"), R.days_read, Core.formatDayYear(R.first_day, year)) or dash }
    return out
end

function Stats:paintTotals(bb, x, y, w, h)
    local d, P = self.data, self.periods
    local wide = w > h * 1.2
    local colx, colw = x + MARGIN, w - 2 * MARGIN
    local left_w = wide and math.floor(colw * 0.5) or colw
    local cy = y + Draw.S(4)

    -- The table: a period a row.
    local chev = Draw.S(24) -- room at the right edge for the arrow that says a row opens
    local c_time, c_pages, c_days = colx + math.floor(left_w * 0.57), colx + math.floor(left_w * 0.77), colx + left_w - chev
    local small = { size = F(15), bold = true, color = SOFT, valign = "middle" }
    local function right(text, rx, ty, opts)
        opts.align = "right"
        Draw.text(bb, text, rx, ty, opts)
    end
    Draw.text(bb, _("PERIOD"), colx, cy + HEAD_H / 2, small)
    right(_("TIME"), c_time, cy + HEAD_H / 2, { size = F(15), bold = true, color = SOFT, valign = "middle" })
    right(_("PAGES"), c_pages, cy + HEAD_H / 2, { size = F(15), bold = true, color = SOFT, valign = "middle" })
    right(_("DAYS"), c_days, cy + HEAD_H / 2, { size = F(15), bold = true, color = SOFT, valign = "middle" })
    Draw.rect(bb, colx, cy + HEAD_H, left_w, 2, Draw.BLACK)
    cy = cy + HEAD_H + 2
    local row_h = Draw.S(wide and 40 or 36)
    for i, p in ipairs(P) do
        local my = cy + row_h / 2
        Draw.text(bb, self:periodLabel(p.key), colx, my, { size = F(20), bold = true, valign = "middle", maxw = c_time - colx - Draw.S(110) })
        right(Core.durationText(p.secs), c_time, my, { size = F(20), valign = "middle" })
        right(tostring(p.pages), c_pages, my, { size = F(20), valign = "middle" })
        right((p.key == "today" or p.key == "yesterday") and "" or tostring(p.days), c_days, my, { size = F(20), valign = "middle" })
        arrow(bb, colx + left_w - Draw.S(6), my, Draw.S(7), 1, Draw.BLACK)
        self:hit("period:" .. p.key, colx, cy, left_w, row_h, function() return self:openPeriod(p.key, true) end)
        -- A pair of rows, then a rule: today/yesterday, the weeks, the months, the year and all time.
        if i < #P then Draw.rect(bb, colx, cy + row_h - 1, left_w, 1, i % 2 == 0 and Draw.GRAY or Draw.LIGHT) end
        cy = cy + row_h
    end

    local rx, rw, ry = colx, colw, cy + Draw.S(12)
    if wide then
        rx, rw, ry = colx + left_w + Draw.S(18), colw - left_w - Draw.S(18), y + Draw.S(4)
    end
    heading(bb, _("Records"), rx, ry, rw)
    ry = ry + HEAD_H + Draw.S(4)
    local rec_h = Draw.S(30)
    for _i, r in ipairs(self:recordLines()) do
        local lw = Draw.text(bb, r[1], rx, ry + rec_h / 2, { size = F(18), color = SOFT, valign = "middle" })
        Draw.text(bb, r[2], rx + rw, ry + rec_h / 2, { size = F(19), bold = true, align = "right", valign = "middle", maxw = rw - lw - Draw.S(12) })
        ry = ry + rec_h
    end
    ry = ry + Draw.S(10)
    local room = y + h - GAP - ry - HEAD_H - Draw.S(8)
    if room >= Draw.S(70) then
        heading(bb, _("When you read"), rx, ry, rw, string.format(_("last %d days"), DB.HOURS_DAYS))
        self:paintHours(bb, d.hours, rx, ry + HEAD_H + Draw.S(8), rw, math.min(room, Draw.S(170)))
    end
end

-- A period, inside Totals ----------------------------------------------------------------------------

--- "Wed 16 Dec 2026", "13 Dec to 17 Dec", "since 7 Dec".
function Stats:periodRange(key)
    local p = self.periods[key]
    local year = self.data.tally:year()
    local from, to = Core.periodSpan(p, self.records and self.records.first_any)
    if key == "today" or key == "yesterday" then return Core.formatLongDay(to) end
    if key == "all" then return string.format(_("since %s"), Core.formatDayYear(from, year)) end
    if from == to then return Core.formatDayYear(from, year) end
    return string.format(_("%s to %s"), Core.formatDayYear(from, year), Core.formatDayYear(to, year))
end

--- The boxes across the top of a period: { heading, figure, line under it, day = a day the box opens }.
function Stats:periodCards(key)
    local p = self.periods[key]
    local det = self:periodDetail(key)
    local cards = { { _("TIME"), Core.durationText(p.secs), pagesText(p.pages) } }
    if key == "today" or key == "yesterday" then
        local titles = det and #det.books or 0
        cards[2] = { _("PAGES"), tostring(p.pages), p.pages > 0 and string.format(_("%s a page"), perPageText(p.secs / p.pages)) or "" }
        cards[3] = { _("TITLES"), tostring(titles), _("read this day") }
        return cards
    end
    local f = Core.periodFacts(self.data.days, p, self.records and self.records.first_any)
    cards[2] = { _("DAYS READ"), tostring(p.days), string.format(_("of %s"), daysText(f.span)) }
    cards[3] = { _("DAILY AVERAGE"), p.days > 0 and Core.durationText(f.avg) or "-", _("on the days you read") }
    cards[4] = { _("BEST DAY"), f.best and Core.durationText(f.best.secs) or "-",
        f.best and Core.formatDayYear(f.best.day, self.data.tally:year()) or "", day = f.best and f.best.day or nil }
    return cards
end

--- A bar for each day, month or year of a period (Core.periodBars), with an axis on the left. A day's bar opens
--- that day and a month's bar that month, both in the Calendar.
function Stats:paintBars(bb, chart, x, y, w, h)
    local bars = chart.bars
    local n = #bars
    if n == 0 then return end
    local num_px = Draw.S(15)
    local num_size = Draw.px2size(num_px)
    local _nw, num_h = Draw.textSize("0", { size = num_size })
    local has_sub = false
    for _i, b in ipairs(bars) do if b.sub then has_sub = true end end
    local axis_w = Draw.S(36)
    local labels_h = (has_sub and 2 or 1) * num_h + Draw.S(8)
    local plot_x, plot_w = x + axis_w, w - axis_w
    local plot_top = y + num_h + Draw.S(8)
    local baseline = y + h - labels_h
    local ceiling = baseline - plot_top
    if ceiling < Draw.S(30) then return end
    local col_w = plot_w / n
    local bar_w = math.max(2, math.floor(col_w - math.max(2, math.min(Draw.S(10), col_w * 0.3))))

    local peak, widest = 0, 0
    for _i, b in ipairs(bars) do
        peak = math.max(peak, b.secs)
        widest = math.max(widest, self:measure(num_px, b.label), b.sub and self:measure(num_px, b.sub) or 0)
    end
    local axis = Core.axisFor(peak)
    local scale = ceiling / (axis.top * 60)
    for _i, tk in ipairs(axis.ticks) do
        local gy = baseline - math.floor(tk.min * 60 * scale)
        if tk.min > 0 then Draw.rect(bb, plot_x, gy, plot_w, 1, Draw.LIGHT) end
        Draw.text(bb, tk.text, plot_x - Draw.S(5), gy, { size = num_size, align = "right", valign = "middle", color = SOFT })
    end
    Draw.text(bb, axis.unit == "hr" and _("hr") or _("min"), x, y - Draw.S(2), { size = num_size, color = SOFT })

    local all_fit = widest + Draw.S(4) <= col_w -- every label, or only the ones marked major
    local values_fit = col_w >= Draw.S(30)      -- the figure over each bar
    for i, b in ipairs(bars) do
        local cx0 = math.floor(plot_x + (i - 1) * col_w)
        local bx = math.floor(plot_x + (i - 1) * col_w + (col_w - bar_w) / 2)
        if b.secs > 0 then
            local bh = math.max(Draw.S(2), math.floor(b.secs * scale))
            Draw.rect(bb, bx, baseline - bh, bar_w, bh, Draw.BLACK)
            if values_fit and b.secs >= 60 then
                Draw.text(bb, Core.barValue(b.secs, axis.unit), bx + bar_w / 2, baseline - bh - Draw.S(2),
                    { size = num_size, align = "center", valign = "bottom", bold = true })
            end
        end
        local lx, ly = bx + bar_w / 2, baseline + Draw.S(4)
        if all_fit and b.today then
            local lw = math.max(bar_w, self:measure(num_px, b.label) + Draw.S(6))
            Draw.rect(bb, math.floor(lx - lw / 2), ly - 1, lw, num_h + 2, Draw.BLACK)
            Draw.text(bb, b.label, lx, ly, { size = num_size, align = "center", bold = true, color = Draw.WHITE })
        elseif all_fit or b.major then
            Draw.text(bb, b.label, lx, ly, { size = num_size, align = "center", bold = not b.future, color = b.future and SOFT or Draw.BLACK })
        end
        if not all_fit and b.today then Draw.rect(bb, bx, baseline + Draw.S(2), bar_w, Draw.S(3), Draw.BLACK) end
        if b.sub and (all_fit or b.major) then
            Draw.text(bb, b.sub, lx, ly + num_h + Draw.S(1), { size = num_size, align = "center", color = SOFT })
        end
        local zone_h = baseline - plot_top + labels_h
        if b.day and b.secs >= Core.COUNTED_SECONDS then
            self:hit("day:" .. b.day, cx0, plot_top, math.ceil(col_w), zone_h, function() self:openDay(b.day, true) return true end)
        elseif b.month and b.secs > 0 then
            self:hit(string.format("month:%d-%d", b.year, b.month), cx0, plot_top, math.ceil(col_w), zone_h, function()
                self:goTo({ tab = "calendar" }, true)
                self.cal_year, self.cal_month = b.year, b.month
                return true
            end)
        end
    end
    Draw.rect(bb, plot_x, baseline, plot_w, math.max(2, Draw.S(1.2)), Draw.BLACK)
end

function Stats:paintPeriod(bb, x, y, w, h)
    local key = self.period
    local p = self.periods[key]
    local at, n = self:periodPlace()
    local bar = self:paintBackBar(bb, x, y, w, { prefix = "period", label = _("All periods"), arrows = true,
        place = string.format(_("%d of %d"), at, n), title = self:periodLabel(key), subtitle = self:periodRange(key),
        on_back = function() return self:closePeriod() end,
        on_prev = function() return self:stepPeriod(-1) end, on_next = function() return self:stepPeriod(1) end })
    y, h = y + bar, h - bar
    local colx, colw = x + MARGIN, w - 2 * MARGIN
    local wide = w > h * 1.2
    local single = key == "today" or key == "yesterday"
    local det = self:periodDetail(key)
    local bottom = y + h - GAP

    local cy = y + Draw.S(8)
    local cards = self:periodCards(key)
    local card_h = Draw.S(78)
    local cw = math.floor((colw - (#cards - 1) * GAP) / #cards)
    for i, c in ipairs(cards) do
        local cx = colx + (i - 1) * (cw + GAP)
        local this_w = i == #cards and (colx + colw - cx) or cw
        self:paintCard(bb, cx, cy, this_w, card_h, c[1], c[2], c[3])
        if c.day then
            self:hit("period:best", cx, cy, this_w, card_h, function() self:openDay(c.day, true) return true end)
        end
    end
    cy = cy + card_h + GAP + Draw.S(4)

    -- The chart on the left and what was read on the right (wide), or one under the other.
    local chart_x, chart_w, chart_h = colx, colw, math.min(Draw.S(290), math.floor((bottom - cy) * 0.45))
    local list_x, list_w, list_y = colx, colw, cy + chart_h + GAP + Draw.S(4)
    if wide then
        chart_w = math.floor(colw * 0.54)
        chart_h = bottom - cy
        list_x, list_w, list_y = colx + chart_w + Draw.S(20), colw - chart_w - Draw.S(20), cy
    end
    local py = cy + Draw.S(24)
    if single then
        Draw.text(bb, _("Hour by hour (a full bar is the whole hour)"), chart_x, cy, { size = F(15), bold = true, color = SOFT, maxw = chart_w })
        self:paintHours(bb, det and det.hours or {}, chart_x, py, chart_w, math.min(chart_h - Draw.S(24), Draw.S(240)), 3600)
    else
        local chart = Core.periodBars(self.data.days, p, self.data.today, self.records and self.records.first_any)
        local label = chart.unit == "day" and _("Each day") or (chart.unit == "month" and _("Each month") or _("Each year"))
        Draw.text(bb, label, chart_x, cy, { size = F(15), bold = true, color = SOFT, maxw = chart_w })
        local bars_h = math.min(chart_h - Draw.S(24), Draw.S(330))
        if p.secs > 0 then
            self:paintBars(bb, chart, chart_x, py, chart_w, bars_h)
        else
            Draw.text(bb, _("Nothing read in this period"), chart_x + chart_w / 2, py + bars_h / 3, { size = F(20), align = "center", color = SOFT })
        end
    end

    local books = det and det.books or {}
    heading(bb, single and _("Read this day") or _("Read in this period"), list_x, list_y, list_w,
        #books > 0 and (#books == 1 and _("1 title") or string.format(_("%d titles"), #books)) or nil)
    local ry = list_y + HEAD_H + 2
    if #books == 0 then
        Draw.text(bb, _("Nothing read"), list_x, ry + Draw.S(14), { size = F(20), color = SOFT })
        return
    end
    -- Under a short list, where that leaves room: the hours of the day this period's reading fell in.
    local hours_h, hours_block = Draw.S(100), Draw.S(100) + Draw.S(24) + Draw.S(20)
    if not single and bottom - (ry + #books * ROW_H) >= hours_block then
        local hy = bottom - hours_h - Draw.S(24)
        Draw.text(bb, _("The hours you read in"), list_x, hy, { size = F(15), bold = true, color = SOFT, maxw = list_w })
        self:paintHours(bb, det and det.hours or {}, list_x, hy + Draw.S(24), list_w, hours_h)
    end
    local chev = Draw.S(26)
    self:paintPagedList(bb, books, list_x, ry, list_w, bottom, function(b, ry_)
        local redge = list_x + list_w - chev
        local time_w = Draw.text(bb, b.secs < 60 and _("under 1 min") or Core.durationText(b.secs), redge, ry_ + Draw.S(8),
            { size = F(20), bold = b.secs >= 60, align = "right" })
        Draw.text(bb, b.title, list_x, ry_ + Draw.S(8), { size = F(21), bold = true, maxw = list_w - chev - time_w - Draw.S(12) })
        local sub = pagesText(b.pages)
        if not single then sub = sub .. string.format(_(" · on %s"), daysText(b.days)) end
        if b.article then sub = _("Article · ") .. sub end
        Draw.text(bb, sub, list_x, ry_ + Draw.S(34), { size = F(16), color = SOFT, maxw = list_w - chev })
        arrow(bb, list_x + list_w - Draw.S(6), ry_ + ROW_H / 2, Draw.S(8), 1, Draw.BLACK)
        Draw.rect(bb, list_x, ry_ + ROW_H - 1, list_w, 1, Draw.LIGHT)
        self:hit("book:" .. b.id, list_x, ry_, list_w, ROW_H, function()
            self:goTo({ tab = "book", book = b.id }, true)
            return true
        end)
    end)
end

-- Menu ---------------------------------------------------------------------------------------------

--- KOReader's own statistics screens, which this screen stands in for; still one tap away here.
function Stats:ownScreens()
    local ui = self:hostUI()
    local st = ui and ui.statistics
    if not st then return {} end
    local X = package.loaded["crossplay_stats"]
    local function run(name)
        return function()
            if st[name] == nil then return end
            local ok, err
            if X and type(X.callOriginal) == "function" then
                ok, err = pcall(X.callOriginal, st, name)
            else
                ok, err = pcall(st[name], st)
            end
            if not ok then logger.warn("Reading Stats: KOReader's", name, "failed:", err) end
        end
    end
    local list = {}
    if ui.document then list[#list + 1] = { text = _("Current book"), callback = run("onShowBookStats") } end
    list[#list + 1] = { text = _("Reading progress"), callback = run("onShowReaderProgress") }
    list[#list + 1] = { text = _("Time range"), callback = run("onShowTimeRange") }
    list[#list + 1] = { text = _("Calendar view"), callback = run("onShowCalendarView") }
    list[#list + 1] = { text = _("Today's timeline"), callback = run("onShowCalendarDayView") }
    return list
end

function Stats:getMenuItems()
    local items = {}
    table.insert(items, { text = _("Read the statistics again"), callback = function()
        self:reload()
        self:refresh()
    end })
    local own = self:ownScreens()
    if #own > 0 then
        table.insert(items, { text = _("KOReader's own statistics screens"), callback = function()
            self:choose(_("KOReader's own statistics screens"), own)
        end })
    end
    table.insert(items, { text = _("Where do the numbers come from?"), callback = function()
        self:message(_("From KOReader's Statistics plugin database:\n") .. DB.path())
    end })
    return items
end

return Stats