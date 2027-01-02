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
local Files = require("shelf/items/readingstats/files")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local logger = require("logger")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

local Stats = GameScreen:extend{
    item_id = "readingstats",
    title = _("Reading Stats"),
    start = nil, -- { tab = "overview" | "calendar" | "day" | "books" | "book" | "totals", day = n, book = id }
    rules = _([[Reading Stats is the one place for your reading numbers. They come from KOReader's Statistics plugin, so only reading done with Statistics turned on is counted. Time your X4 Pro sent to the sync server is counted too once it has been brought in.

Overview: today, this week (Sunday through today) and your streak, the minutes read each day for the last two weeks (black bars are this week, grey bars last week, dashed line the daily average), the book you are reading with the time left at your own pace in it, and this month, this year and all time. When you read both books and articles, Today and This week say how the time split between them, and so does the heading over what you read in a day or a period. Tap any card to open its breakdown.

Calendar: a month at a time. The darker a day, the longer you read. Tap the arrows to change month (and Today to jump back to this month), and a day to see its hours and what you read, the longest read first. When a list does not all fit, its last line shows the rest: tap it.

Books: everything with reading time, books and articles alike. Filter by All, Books, Articles, Reading or Finished, and sort by Recent or Most time. An article is anything from AMBOSS, Rads or News, or with no author named; articles are marked Article and are counted apart from books when they are finished. Tap a book to see it in full: progress, time read and left, your pace, and its own reading timeline (the last two weeks for recent reads, or the days or months you read it for older ones). Open book (or a tap on its title) opens it in the reader; for the book you are reading it says Back to reading. All books goes back to the list, and the arrows beside it go to the next and the previous book. Things read for under a minute are added up in one row at the end of the list.

Totals: every period side by side, your records (tap a record to jump to that day, month or finished list), and when you read — switch between Hours (last 90 days) and Days of the week. Tap a period to open it: how many days you read and your best one, a bar for each day (a week or a month) or each month (a year or all time), and what you read in it with the time each took. Tap a bar to open that day or month in the Calendar, and a title to open it in Books. All periods goes back to the table.

The page buttons and a swipe go through the tabs in order and wrap around; inside a day they go a day at a time, inside a book a book at a time, and inside a period a period at a time. A streak is the number of days in a row, ending today (or yesterday, if you have not read yet today), with at least one minute of reading each. Pages you read for less than the Statistics plugin's minimum time are not recorded by it, so they are not counted here either.]]),
    rules_colour = {
        { _("(black bars are this week, grey bars last week"), _("(dark blue bars are this week, light blue bars last week") },
    },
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
local FILTER_H = Draw.S(38)
local GAP = Draw.S(10)
-- A calendar day, by Core.heat: the fill and the ink on it (high-contrast 16-level e-ink steps).
local HEAT_FILL = { Blitbuffer.COLOR_GRAY_D, Blitbuffer.COLOR_GRAY_B, Blitbuffer.COLOR_GRAY_7, Blitbuffer.COLOR_GRAY_4, Blitbuffer.COLOR_BLACK }
-- The bars and the calendar's shades in one colour, on a screen that has it: each at the brightness of its gray.
local function blue(gray, shade) return Draw.ink("blue", gray, shade) end
local BAR = 0x50
local HEAT_BLUE = { nil, nil, 0x84, 0x58, 0x28 }
local function heatFill(i) return blue(HEAT_FILL[i], HEAT_BLUE[i]) end
local HEAT_INK = { Draw.BLACK, Draw.BLACK, Draw.WHITE, Draw.WHITE, Draw.WHITE }
-- Small print (a line under a title, a label over a figure). Not Draw.DARK: mid grey in thin letters this size
-- all but vanishes on the Verta's panel (Asir's photo of Books, Dec 17: the line under each title unreadable).
local SOFT = Blitbuffer.COLOR_GRAY_3 or Draw.BLACK
local HEAT_LABEL = { _("under 30 min"), _("30 to 60 min"), _("1 to 2 h"), _("2 to 3 h"), _("3 h or more") }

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
    self.books_filter = "all"
    self.books_sort = "recent"
    self.when_mode = "hours"
    self.day = nil
    self.hits = {}
    self:reload()
    -- Where it opens is set once the first layout is there (GameScreen runs setup before it): the page of the list
    -- a book sits on, and the number of list pages, need the body's size. Opened straight onto a book with reading
    -- time (KOReader's Current book from inside it), 0.5.4 and 0.5.5 said "Could not start: ... attempt to index
    -- field 'body_dimen' (a nil value)" (found Dec 18).
    self.start_due = self.start or {}
end

function Stats:rebuild()
    GameScreen.rebuild(self)
    local start = self.start_due
    if start then
        self.start_due = nil
        local ok, err = pcall(self.goTo, self, start, true)
        if not ok then logger.err("Reading Stats: could not open on", start.tab, err) end
    end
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
    local school = package.loaded["shelf/items/school/stats"]
    if school then school.flush() end
    local data, kind, msg = DB.loadAll()
    if data then
        -- A book marked Finished is finished, whatever page the statistics saw last (DB.applyStatus).
        local okf, n = pcall(DB.applyStatus, data, Files.statuses)
        if okf and (n or 0) > 0 then
            logger.info(string.format("Reading Stats: %d of %d titles are marked Finished (their saved status), the last page read aside", n, #data.books))
        end
    end
    self.data, self.err_kind, self.err_msg = data, kind, msg
    self.tally = data and data.tally or nil
    self.mcache = {}
    self.day_cache = {}
    self.period_cache = {}
    self.book_days = {}
    self.rows_cache = nil
    self.books_filter = "all"
    self.books_sort = "recent"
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
    -- Nothing open: the book read last, not an article looked at since.
    for _i, b in ipairs(self.data.books) do
        if not b.article then return b end
    end
    return self.data.books[1]
end

--- Whether `b` matches the active filter on the Books tab.
function Stats:matchesBookFilter(b)
    local f = self.books_filter or "all"
    if f == "all" then return true end
    local is_done = b.finished ~= nil and (b.progress or 0) >= 1 and not b.open
    if f == "books" then return not b.article end
    if f == "articles" then return b.article == true end
    if f == "reading" then return not b.article and not is_done end
    if f == "finished" then return is_done end
    return true
end

--- All-time finished counts across self.data.books: books, articles.
function Stats:allFinishedCounts()
    local books, articles = 0, 0
    for _i, b in ipairs(self.data and self.data.books or {}) do
        if b.finished ~= nil then
            if b.article then articles = articles + 1 else books = books + 1 end
        end
    end
    return books, articles
end

--- The Books tab's rows: matching books read for a minute or more (sorted by self.books_sort), then one row
--- adding up the matching rest.
function Stats:bookRows()
    local filter = self.books_filter or "all"
    local sort = self.books_sort or "recent"
    local c = self.rows_cache
    if c and c.data == self.data and c.filter == filter and c.sort == sort then return c.rows end
    local rows, short_n, short_secs, all_listed = {}, 0, 0, 0
    for _i, b in ipairs(self.data and self.data.books or {}) do
        if b.secs >= Core.COUNTED_SECONDS then all_listed = all_listed + 1 end
        if self:matchesBookFilter(b) then
            if b.secs >= Core.COUNTED_SECONDS then
                rows[#rows + 1] = b
            else
                short_n, short_secs = short_n + 1, short_secs + b.secs
            end
        end
    end
    if sort == "time" then
        local order = {}
        for i, b in ipairs(rows) do order[b] = i end
        table.sort(rows, function(a, b)
            if a.secs ~= b.secs then return a.secs > b.secs end
            return order[a] < order[b]
        end)
    end
    local listed = #rows
    if short_n > 0 then rows[#rows + 1] = { short = true, count = short_n, secs = short_secs } end
    self.rows_cache = { data = self.data, filter = filter, sort = sort, rows = rows, listed = listed, all_listed = all_listed }
    return rows
end

function Stats:contentSize()
    local w, h = self:bodySize()
    return w, h - TAB_H
end

function Stats:booksPerPage()
    local _w, h = self:contentSize()
    return math.max(1, math.floor((h - HEAD_H - FILTER_H - Draw.S(10) - Draw.S(30)) / ROW_H))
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
    if not at and self.books_filter ~= "all" then
        self.books_filter = "all"
        self.rows_cache = nil
        at = self:bookPlace()
    end
    if at then self.books_page = math.ceil(at / self:booksPerPage()) end
    if not quiet and self.title_bar then self:refreshBody() end
    return true
end

--- What the open button of book `b` says.
function Stats:openLabel(b)
    if not b then return _("Open book") end
    if b.open then return _("Back to reading") end
    return b.article and _("Open article") or _("Open book")
end

--- The book in the reader (Asir, Dec 18: "I should be able to open a book from the stats app"). The book the
--- reader under this screen has open: close the screen. Any other: find its file by the statistics' md5
--- (readingstats/files.lua) and open it the way the screen in front does (Bookshelf's own open, a switch of book,
--- or the file browser's); this screen and the Apps lists close under the new book. Not on this reader: say so,
--- nothing else.
--- Returns false when the screen is gone or going (nothing left to redraw).
function Stats:openInReader(b)
    b = b or self:book()
    if not b then return false end
    local function leave()
        self:close()
        if self.shelf and self.shelf.closeFolders then pcall(self.shelf.closeFolders, self.shelf) end
    end
    if b.open then
        logger.info("Reading Stats: back to the open book")
        leave()
        return false
    end
    -- A section of a study guide has no file: School opens it.
    local guide = b.authors == "School" and require("shelf/items/school/stats").find(b.md5)
    if guide and self.shelf and self.shelf.openSchool and require("shelf/items/school/data").have(guide.exam) then
        logger.info("Reading Stats: open " .. tostring(b.title) .. " in School")
        local shelf = self.shelf
        leave()
        shelf:openSchool(guide)
        return false
    end
    local path, where = Files.find(b.md5)
    if not path then
        logger.info("Reading Stats: open: no file on this reader for " .. tostring(b.title) .. " (md5 " .. tostring(b.md5) .. ")")
        local InfoMessage = require("ui/widget/infomessage")
        UIManager:show(InfoMessage:new{
            text = string.format(_("%s is not on this reader any more."), b.title or _("This book")),
            timeout = 4,
        })
        return true
    end
    logger.info("Reading Stats: open " .. tostring(b.title) .. " (found by its md5 in " .. tostring(where) .. ")")
    Stats.last_open = { path = path, where = where }
    -- The book opens with this screen still up, and the screen and the Apps lists close once the new reader is made,
    -- just before KOReader shows it over them (its after_open_callback). When they closed first, what lay under
    -- them, the home screen or the book being read, was drawn and stayed for as long as the new book took
    -- to open (Asir, Dec 26: "Opening a book from the stats page first goes to the home screen?"). Bookshelf's own
    -- full-screen modules open books this way (its lib/bookshelf_module_open.lua). Up to 0.5.14 the screen closed
    -- first, and what lay under it was drawn.
    local closed = false
    local function closeUnder(why)
        if closed then return end
        closed = true
        if Stats.last_open and Stats.last_open.path == path then Stats.last_open.closed = why end
        -- No refresh of its own: the reader goes over it with its own (full) refresh.
        UIManager:close(self)
        if self.shelf and self.shelf.closeFolders then pcall(self.shelf.closeFolders, self.shelf) end
    end
    local function opened()
        local R = package.loaded["apps/reader/readerui"]
        local ui = R and R.instance
        return ui ~= nil and ui.document ~= nil and ui.document.file == path
    end
    UIManager:nextTick(function()
        local ok, how = pcall(Files.open, path, function() closeUnder("under the new book") end)
        if Stats.last_open and Stats.last_open.path == path then Stats.last_open.how = ok and how or ("failed: " .. tostring(how)) end
        if not ok then
            logger.warn("Reading Stats: could not open", path, how)
            if not closed then closed = true leave() end
            return
        end
        if how == "same" then
            if not closed then closed = true leave() end
            return
        end
        -- A way of opening that does not call back (a book Bookshelf kept open reopening, say), or a book that fails
        -- to open (KOReader then shows its message and the home screen): once something full-screen is over this
        -- screen, close it under that all the same. While nothing is, it stays up, under KOReader's message.
        local function coveredBy()
            local stack = UIManager._window_stack or {}
            for k = #stack, 1, -1 do
                local w = stack[k].widget
                if w == self then return nil end
                if type(w) == "table" and w.covers_fullscreen then return w end
            end
            return nil
        end
        local tries = 0
        local function watch()
            if closed or Stats.live ~= self then return end
            local over = coveredBy()
            if over then
                logger.info("Reading Stats: " .. (opened() and "the book opened" or "the book did not open")
                    .. " without calling back; closing under " .. tostring(over.name or "what came up"))
                return closeUnder(opened() and "after the book opened" or "under what came up instead")
            end
            tries = tries + 1
            if tries < 40 then UIManager:scheduleIn(0.5, watch) end
        end
        UIManager:scheduleIn(0.5, watch)
    end)
    return false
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

--- A small box: a heading, a big figure and a line under it. `tappable` draws a subtle corner chevron.
function Stats:paintCard(bb, x, y, w, h, head, value, sub, tappable)
    local pad = Draw.S(9)
    Draw.frame(bb, x, y, w, h, line(0.8), Draw.DARK, Draw.S(6))
    local hmax = w - 2 * pad - (tappable and Draw.S(10) or 0)
    Draw.text(bb, head, x + pad, y + Draw.S(7), { size = F(14), bold = true, color = SOFT, maxw = hmax })
    if tappable then
        local sz = Draw.S(4)
        local cx, cy = x + w - pad - Draw.S(3), y + Draw.S(14)
        for i = 0, sz do
            local half = sz - i
            Draw.rect(bb, cx - sz / 2 + i, cy - half, 1, 2 * half + 1, Draw.GRAY)
        end
    end
    local vsize = Draw.fitSize(value, w - 2 * pad, Draw.S(34), { bold = true, max = F(29) })
    Draw.text(bb, value, x + pad, y + h * 0.5, { size = vsize, bold = true, valign = "middle" })
    if sub and sub ~= "" then
        Draw.text(bb, sub, x + pad, y + h - Draw.S(7), { size = F(15), color = SOFT, valign = "bottom", maxw = w - 2 * pad })
    end
end

--- A compact rounded pill chip (active = solid black with white text; inactive = outlined white).
local function paintPill(bb, x, y, w, h, label, active, font_units)
    Draw.box(bb, x, y, w, h, { fill = active and Draw.BLACK or Draw.WHITE, border = active and 0 or 1,
        border_color = Draw.GRAY, r = Draw.S(5) })
    Draw.text(bb, label, x + w / 2, y + h / 2, { size = F(font_units or 15), bold = active, align = "center",
        valign = "middle", color = active and Draw.WHITE or Draw.BLACK })
end

--- A progress bar: an outline, filled from the left by `frac`.
local function paintBar(bb, x, y, w, h, frac)
    Draw.frame(bb, x, y, w, h, line(0.8), Draw.BLACK)
    local fill = math.floor((w - 2) * math.min(math.max(frac or 0, 0), 1) + 0.5)
    if fill > 0 then Draw.rect(bb, x + 1, y + 1, fill, h - 2, blue(Draw.BLACK, BAR)) end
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

    local peak, sum_secs, last_wk, this_wk = 0, 0, 0, 0
    for _i, c in ipairs(cells) do
        peak = math.max(peak, c.seconds)
        sum_secs = sum_secs + c.seconds
        if c.this_week then this_wk = this_wk + c.seconds else last_wk = last_wk + c.seconds end
    end
    local axis = Core.axis(peak)
    local scale = ceiling / (axis.top * 60)

    for _i, v in ipairs(axis.ticks) do
        local gy = baseline - math.floor(v * 60 * scale)
        if v > 0 then Draw.rect(bb, plot_x, gy, plot_w, 1, Draw.LIGHT) end
        Draw.text(bb, tostring(v), plot_x - Draw.S(5), gy, { size = num_size, align = "right", valign = "middle", color = SOFT })
    end
    -- Subtle dashed horizontal line at the 14-day daily average.
    local avg_secs = #cells > 0 and (sum_secs / #cells) or 0
    if avg_secs >= 60 and peak > 0 then
        local ay = baseline - math.floor(avg_secs * scale)
        local dash, step = Draw.S(4), Draw.S(8)
        local dx = plot_x
        while dx < plot_x + plot_w do
            Draw.rect(bb, dx, ay, math.min(dash, plot_x + plot_w - dx), 1, Draw.GRAY)
            dx = dx + step
        end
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
                Draw.rect(bb, bx, by, bar_w, bh, blue(Draw.BLACK, BAR))
            else
                Draw.rect(bb, bx, by, bar_w, bh, blue(Draw.GRAY, 0xC0))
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
    local gap_lg = Draw.S(18)
    local lbl_last, lbl_this = _("Last week"), _("This week")
    if last_wk > 0 or this_wk > 0 then
        local f_last = string.format(_("Last week · %s"), Core.durationText(last_wk))
        local f_this = string.format(_("This week · %s"), Core.durationText(this_wk))
        local need_full = 2 * (sq + Draw.S(5)) + gap_lg + Draw.textSize(f_last, { size = num_size }) + Draw.textSize(f_this, { size = num_size })
        if need_full <= plot_w then
            lbl_last, lbl_this = f_last, f_this
        else
            local s_last = string.format(_("Last week · %s"), Core.shortDuration(last_wk))
            local s_this = string.format(_("This week · %s"), Core.shortDuration(this_wk))
            local need_short = 2 * (sq + Draw.S(5)) + gap_lg + Draw.textSize(s_last, { size = num_size }) + Draw.textSize(s_this, { size = num_size })
            if need_short <= plot_w then lbl_last, lbl_this = s_last, s_this end
        end
    end
    local lx = plot_x
    Draw.rect(bb, lx, lgy + Draw.S(3), sq, sq, blue(Draw.GRAY, 0xC0))
    Draw.frame(bb, lx, lgy + Draw.S(3), sq, sq, 2, Draw.BLACK)
    local tw = Draw.text(bb, lbl_last, lx + sq + Draw.S(5), lgy, { size = num_size })
    lx = lx + sq + Draw.S(5) + tw + gap_lg
    Draw.rect(bb, lx, lgy + Draw.S(3), sq, sq, blue(Draw.BLACK, BAR))
    Draw.text(bb, lbl_this, lx + sq + Draw.S(5), lgy, { size = num_size })
end

--- The chart inside a rounded card matching the Overview cards, with an optional header row (`opts = { head, right }`).
function Stats:paintChartBox(bb, cells, any, x, y, w, h, empty_text, opts)
    opts = opts or {}
    local pad = Draw.S(9)
    local top_off = 0
    if opts.head or opts.right then
        local rw = 0
        if opts.right and opts.right ~= "" then
            rw = Draw.text(bb, opts.right, x + w - pad, y + Draw.S(7), { size = F(14), color = SOFT, align = "right" })
        end
        if opts.head and opts.head ~= "" then
            Draw.text(bb, opts.head, x + pad, y + Draw.S(7), { size = F(14), bold = true, color = SOFT,
                maxw = w - 2 * pad - (rw > 0 and (rw + Draw.S(10)) or 0) })
        end
        top_off = Draw.S(24)
    end
    local inset = Draw.S(8)
    if any then
        self:paintChart(bb, cells, x + inset, y + top_off + Draw.S(4), w - 2 * inset, h - top_off - inset - Draw.S(4))
    else
        Draw.text(bb, empty_text, x + w / 2, y + top_off + (h - top_off) / 2, { size = F(20), align = "center",
            valign = "middle", color = SOFT, maxw = w - 2 * inset })
    end
    Draw.frame(bb, x, y, w, h, line(0.8), Draw.DARK, Draw.S(6))
end

--- 24 bars, one an hour of the day. `full` = the seconds a full-height bar stands for (nil: the tallest hour).
--- `opts` (optional): `{ summary = true, suffix = "..." }` draws a time-of-day caption under the axis.
function Stats:paintHours(bb, hours, x, y, w, h, full, opts)
    opts = opts or {}
    local num_size = F(14)
    local _nw, num_h = Draw.textSize("0", { size = num_size })
    local sum_h = opts.summary and Draw.S(19) or 0
    local axis_w = full and Draw.S(32) or 0
    local plot_x, plot_w = x + axis_w, w - axis_w
    local baseline = y + h - num_h - Draw.S(6) - sum_h
    local top = y + Draw.S(4)
    local span_h = math.max(Draw.S(12), baseline - top)
    local col_w = plot_w / 24
    local bar_w = math.max(2, math.floor(col_w - Draw.S(3)))
    local peak = full or 0
    if not full then
        for hr = 0, 23 do peak = math.max(peak, hours[hr] or 0) end
    end
    if full then
        local mid_y = baseline - math.floor(span_h / 2)
        Draw.rect(bb, plot_x, top, plot_w, 1, Draw.LIGHT)
        Draw.rect(bb, plot_x, mid_y, plot_w, 1, Draw.LIGHT)
        local fm = math.floor(full / 60 + 0.5)
        local ax_opts = { size = F(13), align = "right", valign = "middle", color = SOFT }
        Draw.text(bb, string.format("%dm", fm), plot_x - Draw.S(4), top, ax_opts)
        Draw.text(bb, string.format("%dm", math.floor(fm / 2)), plot_x - Draw.S(4), mid_y, ax_opts)
        Draw.text(bb, "0", plot_x - Draw.S(4), baseline, ax_opts)
    elseif peak > 0 then
        Draw.rect(bb, plot_x, top, plot_w, 1, Draw.LIGHT)
        Draw.rect(bb, plot_x, baseline - math.floor(span_h / 2), plot_w, 1, Draw.LIGHT)
    end
    local twelve = twelveHour()
    local label_step = (not twelve or plot_w >= Draw.S(420)) and 3 or 6
    for hr = 0, 23 do
        local bx = math.floor(plot_x + hr * col_w + (col_w - bar_w) / 2)
        local secs = hours[hr] or 0
        if secs > 0 and peak > 0 then
            local bh = math.max(Draw.S(2), math.floor(span_h * math.min(secs / peak, 1)))
            Draw.rect(bb, bx, baseline - bh, bar_w, bh, blue(Draw.BLACK, BAR))
        end
        local tx = math.floor(plot_x + hr * col_w)
        if hr % 3 == 0 then
            Draw.rect(bb, tx, baseline, 1, Draw.S(5), Draw.BLACK)
        else
            Draw.rect(bb, tx, baseline, 1, Draw.S(3), Draw.GRAY)
        end
        if hr % label_step == 0 then
            Draw.text(bb, Core.hourLabel(hr, twelve), tx + Draw.S(2), baseline + Draw.S(5),
                { size = num_size, color = SOFT })
        end
    end
    Draw.rect(bb, math.floor(plot_x + 24 * col_w), baseline, 1, Draw.S(5), Draw.BLACK)
    Draw.rect(bb, plot_x, baseline, plot_w, math.max(2, Draw.S(1.2)), Draw.BLACK)
    if opts.summary then
        local text = Core.timeOfDaySummary(hours, twelve)
        if text then
            if opts.suffix and opts.suffix ~= "" then text = text .. " · " .. opts.suffix end
            Draw.text(bb, text, x, y + h - Draw.S(1), { size = F(14), valign = "bottom", color = SOFT, maxw = w })
        end
    end
end

--- 7 vertical bars (Sun..Sat) for Totals' weekday reading profile.
function Stats:paintWeekdays(bb, x, y, w, h)
    local prof = Core.weekdayProfile(self.data.days, self.data.today)
    local num_size = F(14)
    local _nw, num_h = Draw.textSize("0", { size = num_size })
    local sum_h = Draw.S(19)
    local top = y + num_h + Draw.S(4)
    local baseline = y + h - num_h - Draw.S(6) - sum_h
    local span_h = math.max(Draw.S(12), baseline - top)
    local col_w = w / 7
    local bar_w = math.max(Draw.S(8), math.floor(col_w - Draw.S(14)))
    local peak = 0
    for _i, b in ipairs(prof.bars) do peak = math.max(peak, b.secs) end
    if peak > 0 then
        Draw.rect(bb, x, top, w, 1, Draw.LIGHT)
        Draw.rect(bb, x, baseline - math.floor(span_h / 2), w, 1, Draw.LIGHT)
    end
    for i, b in ipairs(prof.bars) do
        local bx = math.floor(x + (i - 1) * col_w + (col_w - bar_w) / 2)
        local cx = bx + bar_w / 2
        if b.secs > 0 and peak > 0 then
            local bh = math.max(Draw.S(2), math.floor(span_h * (b.secs / peak)))
            Draw.rect(bb, bx, baseline - bh, bar_w, bh, blue(Draw.BLACK, BAR))
            if b.secs >= 60 then
                Draw.text(bb, Core.shortDuration(b.secs), cx, baseline - bh - Draw.S(2),
                    { size = F(13), align = "center", valign = "bottom", bold = b.weekday == prof.peak_weekday, maxw = col_w - 2 })
            end
        end
        Draw.text(bb, b.label, cx, baseline + Draw.S(4), { size = num_size, align = "center",
            bold = b.weekday == prof.peak_weekday, color = b.weekday == prof.peak_weekday and Draw.BLACK or SOFT })
    end
    Draw.rect(bb, x, baseline, w, math.max(2, Draw.S(1.2)), Draw.BLACK)
    local summary = Core.weekdaySummary(prof) or _("Read for a few days to see your weekly pattern")
    Draw.text(bb, summary, x, y + h - Draw.S(1), { size = F(14), valign = "bottom", color = SOFT, maxw = w })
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
        return string.format(_("%s · about %s left"), read, Core.approxDurationText(pace.left))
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
    local details_w = Draw.text(bb, _("Details"), x + w - pad - Draw.S(14), y + Draw.S(7), { size = F(14), color = SOFT, align = "right" })
    arrow(bb, x + w - pad - Draw.S(5), y + Draw.S(15), Draw.S(5), 1, Draw.DARK)
    local head = b.open and _("READING NOW") or _("LAST READ")
    if b.authors and not b.article then head = head .. " · " .. b.authors end
    Draw.text(bb, head, x + pad, y + Draw.S(7), { size = F(14), bold = true, color = SOFT,
        maxw = w - 2 * pad - details_w - Draw.S(24) })
    Draw.text(bb, b.title, x + pad, y + Draw.S(26), { size = F(23), bold = true, maxw = w - 2 * pad })
    local pct = string.format("%d%%", math.floor(b.progress * 100 + 0.5))
    local pw = Draw.text(bb, pct, x + w - pad, y + Draw.S(57), { size = F(19), bold = true, align = "right" })
    paintBar(bb, x + pad, y + Draw.S(62), w - 2 * pad - pw - Draw.S(10), Draw.S(11), b.progress)
    local line_str = self:bookLine(b)
    local pace = Core.bookPace(b)
    local to_go = pace.progress < 1 and Core.daysToFinish(pace.left, self.data.tally:totals().fortnight / Core.CHART_DAYS) or nil
    if to_go then
        local ext = line_str .. string.format(_(" · ~%s"), daysText(to_go))
        if Draw.textSize(ext, { size = F(17) }) <= w - 2 * pad then line_str = ext end
    end
    Draw.text(bb, line_str, x + pad, y + h - Draw.S(8), { size = F(17), valign = "bottom", maxw = w - 2 * pad })
    self:hit("now", x, y, w, h, function()
        self:goTo({ tab = "book" }, true)
        return true
    end)
end

--- A card's small line for a period: the time in books and in articles when both were read and it fits, else nil.
function Stats:kindsSub(key, w)
    local det = self:periodDetail(key)
    if not det then return nil end
    local k = Core.kinds(det.books)
    for _i, s in ipairs({ Core.kindsTime(k), Core.kindsTime(k, true) }) do
        if Draw.textSize(s, { size = F(15) }) <= w - 2 * Draw.S(9) then return s end
    end
    return nil
end

--- The right of a list's heading: time in books and in articles when both were read and it fits beside `head`,
--- else how many of each, else how many titles.
function Stats:kindsRight(books, w, head)
    if #books == 0 then return nil end
    local room = w - Draw.textSize(head, { size = F(19), bold = true }) - Draw.S(16)
    local k = Core.kinds(books)
    for _i, s in ipairs({ Core.kindsTime(k) or false, Core.kindsCount(k) or false }) do
        if s and Draw.textSize(s, { size = F(18) }) <= room then return s end
    end
    return #books == 1 and _("1 title") or string.format(_("%d titles"), #books)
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
        local today_sub = (P.today.secs < Core.COUNTED_SECONDS and t:streak() > 0) and _("read to keep streak")
            or self:kindsSub("today", cw) or pagesText(P.today.pages)
        self:paintCard(bb, colx, cy, cw, card_h, _("TODAY"), Core.durationText(P.today.secs), today_sub,
            P.today.secs >= Core.COUNTED_SECONDS)
        self:paintCard(bb, colx + cw + GAP, cy, cw, card_h, _("THIS WEEK"), Core.durationText(t:weekSeconds()),
            self:kindsSub("week", cw) or pagesText(P.week.pages), true)
        local best = R.longest and R.longest.len or 0
        local streak_sub = best > 0 and string.format(_("best %s"), daysText(best)) or ""
        local streak_w = left_w - 2 * (cw + GAP)
        if t:streak() >= 2 and best > 0 and t:streak() >= best then
            local rec = string.format(_("best %s · record"), daysText(best))
            if Draw.textSize(rec, { size = F(15) }) <= streak_w - 2 * Draw.S(9) then streak_sub = rec end
        end
        self:paintCard(bb, colx + 2 * (cw + GAP), cy, streak_w, card_h, _("STREAK"), self:streakValue(), streak_sub, true)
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
            string.format(_("%s read"), daysText(P.month.days)), true)
        self:paintCard(bb, colx + cw + GAP, cy, cw, card_h, tostring(y_), Core.durationText(P.year.secs),
            finished or _("none finished yet"), true)
        self:paintCard(bb, colx + 2 * (cw + GAP), cy, left_w - 2 * (cw + GAP), card_h, _("ALL TIME"), Core.durationText(P.all.secs),
            R.first_day and string.format(_("since %s"), Core.formatDayYear(R.first_day, y_)) or "", true)
        -- Each opens its own period, inside Totals.
        for i, key in ipairs({ "month", "year", "all" }) do
            self:hit("card:" .. key, colx + (i - 1) * (cw + GAP), cy, cw, card_h, function() return self:openPeriod(key, true) end)
        end
    end
    local any = t:anySession() or t:anyInChart()
    local empty = _("Minutes you read each day show up here")
    local tot = t:totals()
    local avg_day = math.floor(tot.fortnight / Core.CHART_DAYS + 0.5)
    local chart_opts = {
        head = _("LAST 14 DAYS"),
        right = avg_day >= 60 and string.format(_("%s/day avg"), Core.durationText(avg_day)) or nil,
    }
    if wide then
        -- Two columns: the figures down the left, spread over the height, and the chart filling the right.
        local spare = h - 2 * GAP - (2 * card_h + now_h)
        local vgap = math.max(GAP, math.min(Draw.S(30), math.floor(spare / 2)))
        cards(top)
        self:paintNowCard(bb, colx, top + card_h + vgap, left_w, now_h)
        totals(top + card_h + vgap + now_h + vgap)
        local chx = colx + left_w + Draw.S(16)
        local chh = math.min(h - 2 * GAP, Draw.S(430))
        self:paintChartBox(bb, t:chart(), any, chx, top, colx + colw - chx, chh, empty, chart_opts)
    else
        cards(top)
        local rest = card_h + GAP + now_h + GAP + card_h + GAP
        local chart_h = math.max(Draw.S(170), math.min(Draw.S(370), h - 2 * GAP - rest - Draw.S(8)))
        local cy = top + card_h + GAP + Draw.S(4)
        self:paintChartBox(bb, t:chart(), any, colx, cy, colw, chart_h, empty, chart_opts)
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
    local is_done = pace.progress >= 1 or (b.finished and not b.open and pace.left == 0)
    local left
    if is_done then
        left = _("Finished")
    elseif pace.left and pace.left >= 60 then
        left = string.format(_("about %s"), Core.approxDurationText(pace.left))
    else
        left = dash
    end
    local daily = d.tally:totals().fortnight / Core.CHART_DAYS
    local to_go = pace.progress < 1 and Core.daysToFinish(pace.left, daily) or nil
    local hn = ((b.highlights or 0) == 0 and (b.notes or 0) == 0) and _("None")
        or string.format("%d, %d", b.highlights or 0, b.notes or 0)
    local last_fact
    if is_done then
        local fin_day = b.finished or b.last
        last_fact = { _("Reading span"), (b.first and fin_day) and daysText(math.max(1, fin_day - b.first + 1)) or dash }
    else
        last_fact = { _("Done in, at your pace"), to_go and string.format(_("about %s"), daysText(to_go)) or dash }
    end
    return {
        { _("Time read"), Core.durationText(b.secs) },
        { _("Time left"), left },
        { _("Pages read"), tostring(b.read_pages or 0) },
        { _("A page takes"), pace.per_page and perPageText(pace.per_page) or dash },
        { _("Pages an hour"), pace.per_hour and tostring(math.floor(pace.per_hour + 0.5)) or dash },
        { _("Days read"), days and tostring(days.counted) or dash },
        { _("Started"), b.first and Core.formatDayYear(b.first, year) or dash },
        { _("Last read"), b.last and Core.formatDayYear(b.last, year) or dash },
        { _("Highlights, notes"), hn },
        last_fact,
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
        local text = o.place or ""
        local zone = Draw.S(text ~= "" and 64 or 52)
        local rx = colx + colw
        local tw = text ~= "" and Draw.textSize(text, { size = F(18) }) or 0
        local gap_mid = text ~= "" and Draw.S(4) or 0
        local mid = rx - zone - tw / 2 - gap_mid
        if text ~= "" then Draw.text(bb, text, mid, by + bar_h / 2, { size = F(18), align = "center", valign = "middle" }) end
        local lx = mid - tw / 2 - gap_mid - zone
        right_edge = lx
        local can_prev = o.can_prev ~= false
        local can_next = o.can_next ~= false
        arrow(bb, lx + zone / 2, by + bar_h / 2, Draw.S(10), -1, can_prev and Draw.BLACK or Draw.LIGHT)
        arrow(bb, rx - zone / 2, by + bar_h / 2, Draw.S(10), 1, can_next and Draw.BLACK or Draw.LIGHT)
        if can_prev then self:hit(o.prefix .. ":prev", lx, y, zone, bar_h + Draw.S(14), o.on_prev) end
        if can_next then self:hit(o.prefix .. ":next", rx - zone, y, zone + MARGIN, bar_h + Draw.S(14), o.on_next) end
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
    local title_y = cy
    for i, text in ipairs(lines) do
        Draw.text(bb, text, colx, cy + (i - 1) * lh, { size = tsize, bold = true, maxw = left_w })
    end
    cy = cy + #lines * lh
    if b.authors then
        Draw.text(bb, b.authors, colx, cy + Draw.S(1), { size = F(18), color = SOFT, maxw = left_w })
        cy = cy + Draw.S(24)
    end
    -- The title and the writer open the book too (the button below is the way that shows).
    -- (Not "book:..." ids: those are the list's rows and the bar's arrows.)
    self:hit("open:title", colx, title_y, left_w, cy - title_y, function() return self:openInReader(b) end)
    cy = cy + Draw.S(10)

    paintBar(bb, colx, cy, left_w, Draw.S(14), b.progress)
    cy = cy + Draw.S(19)
    local where = string.format("%d%%", math.floor(b.progress * 100 + 0.5))
    if (b.total or 0) > 0 then where = where .. string.format(_(" · page %d of %d"), b.page, b.total) end
    -- The way into the book, at the end of the line that says where it is.
    local row_h = Draw.S(44)
    local label = self:openLabel(b)
    local lw = Draw.textSize(label, { size = F(19), bold = true })
    local btn_w, btn_h = lw + Draw.S(46), Draw.S(40)
    local btn_x, btn_y = colx + left_w - btn_w, cy + (row_h - btn_h) / 2
    Draw.box(bb, btn_x, btn_y, btn_w, btn_h, { fill = Draw.WHITE, border = Draw.S(2), r = Draw.S(6) })
    Draw.text(bb, label, btn_x + Draw.S(15), btn_y + btn_h / 2, { size = F(19), bold = true, valign = "middle" })
    arrow(bb, btn_x + btn_w - Draw.S(16), btn_y + btn_h / 2, Draw.S(7), 1, Draw.BLACK)
    self:hit("open:button", btn_x - Draw.S(8), cy - Draw.S(4), btn_w + Draw.S(8) + MARGIN, row_h + Draw.S(8),
        function() return self:openInReader(b) end)
    Draw.text(bb, where, colx, cy + row_h / 2, { size = F(18), bold = true, valign = "middle", maxw = left_w - btn_w - Draw.S(12) })
    cy = cy + row_h + Draw.S(4)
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
    local function paintBookTimeline(bx, by, bw, bh)
        if any then
            self:paintChartBox(bb, cells, true, bx, by, bw, bh, "", { head = _("THIS BOOK · LAST 14 DAYS") })
            return
        end
        if b.secs > 0 and of_book and of_book.days then
            local bchart = Core.bookBars(of_book.days)
            if #bchart.bars > 0 then
                local pad = Draw.S(9)
                local range = bchart.from == bchart.to and Core.formatDayYear(bchart.from, year)
                    or string.format(_("%s to %s"), Core.formatDayYear(bchart.from, year), Core.formatDayYear(bchart.to, year))
                local rw = Draw.text(bb, range, bx + bw - pad, by + Draw.S(7), { size = F(14), color = SOFT, align = "right" })
                Draw.text(bb, _("WHEN YOU READ THIS BOOK"), bx + pad, by + Draw.S(7),
                    { size = F(14), bold = true, color = SOFT, maxw = bw - 2 * pad - rw - Draw.S(10) })
                local inset = Draw.S(8)
                self:paintBars(bb, bchart, bx + inset, by + Draw.S(28), bw - 2 * inset, bh - Draw.S(28) - inset)
                Draw.frame(bb, bx, by, bw, bh, line(0.8), Draw.DARK, Draw.S(6))
                return
            end
        end
        self:paintChartBox(bb, cells, false, bx, by, bw, bh, _("Nothing recorded for this book yet"),
            { head = _("THIS BOOK") })
    end
    if wide then
        local chx = colx + left_w + Draw.S(16)
        local chw = colx + colw - chx
        paintBookTimeline(chx, y + GAP, chw, math.min(h - 2 * GAP, Draw.S(430)))
    else
        local chh = y + h - GAP - cy - Draw.S(4)
        if chh >= Draw.S(140) then
            paintBookTimeline(colx, cy + Draw.S(4), colw, math.min(chh, Draw.S(290)))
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
    local ty, tm = Core.civilFromDays(d.today)
    local show_today = self.cal_year ~= ty or self.cal_month ~= tm
    local sub_maxw = colw
    if show_today then
        local tlbl = _("Today")
        local bw = Draw.textSize(tlbl, { size = F(15), bold = true }) + Draw.S(18)
        local bh = Draw.S(26)
        local bx, by = colx + colw - bw, cy - Draw.S(3)
        Draw.box(bb, bx, by, bw, bh, { fill = Draw.WHITE, border = line(1.2), border_color = Draw.BLACK, r = Draw.S(5) })
        Draw.text(bb, tlbl, bx + bw / 2, by + bh / 2, { size = F(15), bold = true, align = "center", valign = "middle" })
        self:hit("cal:today", bx - Draw.S(6), by - Draw.S(6), bw + Draw.S(12), bh + Draw.S(12), function()
            self.cal_year, self.cal_month = ty, tm
            return true
        end)
        sub_maxw = colw - 2 * (bw + Draw.S(10))
    end
    Draw.text(bb, sub, x + w / 2, cy, { size = F(18), align = "center", color = SOFT, maxw = sub_maxw })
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
                    Draw.rect(bb, px, py, bw, bh, heatFill(heat))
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
                    local t = line(2)
                    Draw.frame(bb, px, py, bw, bh, t, Draw.BLACK)
                    if heat >= 3 then
                        Draw.frame(bb, px + t, py + t, bw - 2 * t, bh - 2 * t, math.max(1, line(1)), Draw.WHITE)
                    end
                end
            end
        end
    end
    cy = cy + #g.weeks * cell_h + Draw.S(8)

    -- What the shades mean.
    local sq = Draw.S(14)
    local lx = colx
    for i = 1, #HEAT_LABEL do
        Draw.rect(bb, lx, cy + Draw.S(2), sq, sq, heatFill(i))
        if i == 1 then Draw.frame(bb, lx, cy + Draw.S(2), sq, sq, 1, Draw.GRAY) end
        local tw = Draw.text(bb, HEAT_LABEL[i], lx + sq + Draw.S(5), cy, { size = F(15), color = SOFT })
        lx = lx + sq + Draw.S(5) + tw + Draw.S(16)
    end
    self.legend_over = lx - Draw.S(16) - (colx + colw) -- for the tests: past the calendar's right edge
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
    local sub
    if det and det.secs > 0 then
        sub = string.format(_("%s · %s"), Core.durationText(det.secs), pagesText(det.pages))
    else
        sub = _("Nothing read this day")
    end
    local bar = self:paintBackBar(bb, x, y, w, { prefix = "day", label = _("Calendar"), arrows = true,
        can_prev = self:canDay(-1), can_next = self:canDay(1),
        title = Core.formatLongDay(self.day), subtitle = sub,
        on_back = function() self.day = nil return true end,
        on_prev = function() return self:step(-1) end, on_next = function() return self:step(1) end })
    y, h = y + bar, h - bar
    local colx, colw = x + MARGIN, w - 2 * MARGIN
    local cy = y + Draw.S(10)

    local wide = w > h * 1.2
    local bottom = y + h - GAP
    local list_x, list_w, list_y = colx, colw, cy
    local hours_h = Draw.S(wide and 160 or 126)
    local hx, hw = colx, colw
    if wide then
        hw = math.floor(colw * 0.46)
        list_x, list_w = colx + hw + Draw.S(18), colw - hw - Draw.S(18)
    end
    Draw.text(bb, _("Hour by hour"), hx, cy, { size = F(15), bold = true, color = SOFT, maxw = hw })
    self:paintHours(bb, det and det.hours or {}, hx, cy + Draw.S(22), hw, hours_h, 3600)
    if not wide then list_y = cy + Draw.S(22) + hours_h + Draw.S(14) end

    local books = det and det.books or {}
    heading(bb, _("Read this day"), list_x, list_y, list_w, self:kindsRight(books, list_w, _("Read this day")))
    local ry = list_y + HEAD_H + 2
    local twelve = twelveHour()
    local chev = Draw.S(26)
    local show_share = #books > 1 and det and det.secs > 0
    local share_w = Draw.S(68)
    self:paintPagedList(bb, books, list_x, ry, list_w, bottom, function(b, ry_)
        local redge = list_x + list_w - chev
        local time_w = Draw.text(bb, b.secs < 60 and _("under 1 min") or Core.durationText(b.secs), redge, ry_ + Draw.S(8),
            { size = F(20), bold = b.secs >= 60, align = "right" })
        Draw.text(bb, b.title, list_x, ry_ + Draw.S(8), { size = F(21), bold = true, maxw = list_w - chev - time_w - Draw.S(12) })
        local rsub = string.format(_("%s to %s · %s"), Core.clockText(b.from, twelve), Core.clockText(b.to, twelve), pagesText(b.pages))
        if b.article then rsub = _("Article · ") .. rsub end
        Draw.text(bb, rsub, list_x, ry_ + Draw.S(34), { size = F(16), color = SOFT,
            maxw = list_w - chev - (show_share and (share_w + Draw.S(10)) or 0) })
        if show_share then
            paintBar(bb, redge - share_w, ry_ + Draw.S(39), share_w, Draw.S(6), b.secs / det.secs)
        end
        arrow(bb, list_x + list_w - Draw.S(6), ry_ + ROW_H / 2, Draw.S(8), 1, Draw.BLACK)
        Draw.rect(bb, list_x, ry_ + ROW_H - 1, list_w, 1, Draw.LIGHT)
        self:hit("book:" .. b.id, list_x, ry_, list_w, ROW_H, function()
            self:goTo({ tab = "book", book = b.id }, true)
            return true
        end)
    end)
end

-- Books --------------------------------------------------------------------------------------------

function Stats:paintBooks(bb, x, y, w, h)
    local d = self.data
    local year = d.tally:year()
    local rows = self:bookRows()
    local listed = self.rows_cache.listed
    local all_listed = self.rows_cache.all_listed or listed
    local filter = self.books_filter or "all"
    local sort = self.books_sort or "recent"
    local colx, colw = x + MARGIN, w - 2 * MARGIN
    local finished = Core.finishedText(d.tally:finishedCounts())
    local head_text
    if filter == "all" then
        head_text = listed == 1 and _("1 title read") or string.format(_("%d titles read"), listed)
    else
        head_text = string.format(_("%d of %d titles"), listed, all_listed)
    end
    heading(bb, head_text, colx, y + Draw.S(4), colw,
        finished and string.format(_("%s in %d"), finished, year) or nil)

    -- Filter pills (left) and sort pills (right). Use bfilter:/bsort: hit prefixes (never book:).
    local fbar_y = y + Draw.S(4) + HEAD_H + 2
    local pill_h = Draw.S(26)
    local pill_y = fbar_y + math.floor((FILTER_H - pill_h) / 2)
    local pill_pad = Draw.S(14)
    local pill_gap = Draw.S(6)
    local filters = {
        { id = "all", label = _("All") },
        { id = "books", label = _("Books") },
        { id = "articles", label = _("Articles") },
        { id = "reading", label = _("Reading") },
        { id = "finished", label = _("Finished") },
    }
    local fx = colx
    for _i, fl in ipairs(filters) do
        local pw = Draw.textSize(fl.label, { size = F(15), bold = true }) + pill_pad
        paintPill(bb, fx, pill_y, pw, pill_h, fl.label, filter == fl.id, 15)
        self:hit("bfilter:" .. fl.id, fx, fbar_y, pw, FILTER_H, function()
            if self.books_filter == fl.id then return false end
            self.books_filter = fl.id
            self.books_page = 1
            self.rows_cache = nil
            return true
        end)
        fx = fx + pw + pill_gap
    end
    local sorts = {
        { id = "time", label = _("Most time") },
        { id = "recent", label = _("Recent") },
    }
    local sx = colx + colw
    for _i, so in ipairs(sorts) do
        local pw = Draw.textSize(so.label, { size = F(15), bold = true }) + pill_pad
        sx = sx - pw
        if sx > fx + Draw.S(4) then
            paintPill(bb, sx, pill_y, pw, pill_h, so.label, sort == so.id, 15)
            self:hit("bsort:" .. so.id, sx, fbar_y, pw, FILTER_H, function()
                if self.books_sort == so.id then return false end
                self.books_sort = so.id
                self.books_page = 1
                self.rows_cache = nil
                return true
            end)
        end
        sx = sx - pill_gap
    end
    Draw.rect(bb, colx, fbar_y + FILTER_H - 1, colw, 1, Draw.LIGHT)

    local ry = fbar_y + FILTER_H
    if #rows == 0 then
        local empty = filter == "reading" and _("Nothing in progress right now")
            or (filter == "articles" and _("No articles read yet"))
            or (filter == "finished" and _("Nothing finished yet") or _("None yet"))
        Draw.text(bb, empty, colx, ry + Draw.S(18), { size = F(22), color = SOFT })
        return
    end
    local per = self:booksPerPage()
    local pages = self:bookPages()
    self.books_page = math.min(math.max(self.books_page, 1), pages)
    local first = (self.books_page - 1) * per + 1
    local last = math.min(first + per - 1, #rows)
    local right_w = Draw.S(92)
    local chev = Draw.S(26) -- room at the right edge for the arrow that says a row opens
    for i = first, last do
        local b = rows[i]
        if b.short then
            Draw.text(bb, b.count == 1 and _("1 more, read for under a minute") or string.format(_("%d more, each read for under a minute"), b.count),
                colx, ry + ROW_H / 2, { size = F(18), color = SOFT, valign = "middle", maxw = colw - right_w })
            Draw.text(bb, Core.tinyDuration(b.secs), colx + colw, ry + ROW_H / 2, { size = F(18), color = SOFT, align = "right", valign = "middle" })
        else
            local tw = colw - right_w - chev - Draw.S(10)
            local redge = colx + colw - chev
            Draw.text(bb, b.title, colx, ry + Draw.S(7), { size = F(21), bold = true, maxw = tw })
            local is_done = b.finished and b.progress >= 1 and not b.open
            local parts = {}
            if b.article then
                parts[#parts + 1] = _("Article")
            elseif b.authors then
                parts[#parts + 1] = Core.truncateText(b.authors, 32)
            end
            parts[#parts + 1] = Core.durationText(b.secs)
            parts[#parts + 1] = pagesText(b.read_pages)
            if b.open then
                parts[#parts + 1] = _("open now")
            elseif b.last and not is_done then
                parts[#parts + 1] = string.format(_("read %s"), Core.formatDayYear(b.last, year))
            end
            Draw.text(bb, table.concat(parts, " · "), colx, ry + Draw.S(34), { size = F(16), color = SOFT, maxw = tw })
            local rx = redge - right_w
            if is_done then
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
        local pg_h = Draw.S(32)
        local pg_y = y + h - pg_h
        local my = pg_y + pg_h / 2
        local zone = Draw.S(48)
        local rx = colx + colw
        local ptext = string.format(_("Page %d of %d"), self.books_page, pages)
        local ptw = Draw.textSize(ptext, { size = F(17) })
        local mid = rx - zone - ptw / 2
        Draw.text(bb, ptext, mid, my, { size = F(17), align = "center", valign = "middle", color = SOFT })
        local lx = mid - ptw / 2 - zone
        local can_prev = self.books_page > 1
        local can_next = self.books_page < pages
        arrow(bb, lx + zone / 2, my, Draw.S(8), -1, can_prev and Draw.BLACK or Draw.LIGHT)
        arrow(bb, rx - zone / 2, my, Draw.S(8), 1, can_next and Draw.BLACK or Draw.LIGHT)
        if can_prev then
            self:hit("bpage:prev", lx, pg_y - Draw.S(6), zone, pg_h + Draw.S(6), function()
                self.books_page = self.books_page - 1
                return true
            end)
        end
        if can_next then
            self:hit("bpage:next", rx - zone, pg_y - Draw.S(6), zone + MARGIN, pg_h + Draw.S(6), function()
                self.books_page = self.books_page + 1
                return true
            end)
        end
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
    local BW = R.best_week
    out[#out + 1] = { _("Best week"), BW and string.format(_("%s, %s to %s"), Core.durationText(BW.secs), Core.formatDayYear(BW.from, year), Core.formatDayYear(BW.to, year)) or dash }
    local nb, na = self:allFinishedCounts()
    local fin_raw = Core.finishedText(nb, na)
    out[#out + 1] = { _("Finished"), fin_raw and fin_raw:gsub(" finished$", "") or dash }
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
    local row_h = Draw.S(wide and 40 or 35)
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

    local rx, rw, ry = colx, colw, cy + Draw.S(10)
    if wide then
        rx, rw, ry = colx + left_w + Draw.S(18), colw - left_w - Draw.S(18), y + Draw.S(4)
    end
    heading(bb, _("Records"), rx, ry, rw)
    ry = ry + HEAD_H + Draw.S(4)
    local rec_h = Draw.S(wide and 29 or 27)
    local R = self.records
    local nb, na = self:allFinishedCounts()
    local function openMonthOf(day)
        local my, mm = Core.civilFromDays(day)
        self:goTo({ tab = "calendar" }, true)
        self.cal_year, self.cal_month = my, mm
        return true
    end
    local rec_actions = {
        [1] = R.best and { id = "record:best", fn = function() self:openDay(R.best.day, true) return true end } or nil,
        [2] = R.longest and { id = "record:streak", fn = function() return openMonthOf(R.longest.to) end } or nil,
        [5] = R.best_week and { id = "record:week", fn = function() return openMonthOf(R.best_week.to) end } or nil,
        [6] = (nb + na > 0) and { id = "record:finished", fn = function()
            self.books_filter = "finished"
            self.books_page = 1
            self.rows_cache = nil
            self:goTo({ tab = "books" }, true)
            return true
        end } or nil,
    }
    local rchev = Draw.S(16)
    for i, r in ipairs(self:recordLines()) do
        local act = rec_actions[i]
        local my = ry + rec_h / 2
        local lw = Draw.text(bb, r[1], rx, my, { size = F(18), color = SOFT, valign = "middle" })
        local vright = act and (rx + rw - rchev) or (rx + rw)
        Draw.text(bb, r[2], vright, my, { size = F(18), bold = true, align = "right", valign = "middle",
            maxw = vright - rx - lw - Draw.S(10) })
        if act then
            arrow(bb, rx + rw - Draw.S(5), my, Draw.S(5), 1, Draw.GRAY)
            self:hit(act.id, rx, ry, rw, rec_h, act.fn)
        end
        ry = ry + rec_h
    end
    ry = ry + Draw.S(8)
    local room = y + h - GAP - ry - HEAD_H - Draw.S(6)
    if room >= Draw.S(70) then
        local mode = self.when_mode or "hours"
        heading(bb, _("When you read"), rx, ry, rw)
        local ph = Draw.S(21)
        local py_pill = ry + math.floor((HEAD_H - ph) / 2)
        local ppad = Draw.S(12)
        local pgap = Draw.S(4)
        local w_days = Draw.textSize(_("Days"), { size = F(14), bold = true }) + ppad
        local w_hours = Draw.textSize(_("Hours"), { size = F(14), bold = true }) + ppad
        local x_days = rx + rw - w_days
        local x_hours = x_days - pgap - w_hours
        paintPill(bb, x_hours, py_pill, w_hours, ph, _("Hours"), mode == "hours", 14)
        paintPill(bb, x_days, py_pill, w_days, ph, _("Days"), mode == "weekdays", 14)
        self:hit("when:hours", x_hours - Draw.S(4), ry - Draw.S(4), w_hours + Draw.S(6), HEAD_H + Draw.S(8), function()
            if self.when_mode == "hours" then return false end
            self.when_mode = "hours"
            return true
        end)
        self:hit("when:weekdays", x_days - Draw.S(2), ry - Draw.S(4), w_days + Draw.S(6), HEAD_H + Draw.S(8), function()
            if self.when_mode == "weekdays" then return false end
            self.when_mode = "weekdays"
            return true
        end)
        local chart_y = ry + HEAD_H + Draw.S(6)
        local chart_h = math.min(room, Draw.S(175))
        if mode == "weekdays" then
            self:paintWeekdays(bb, rx, chart_y, rw, chart_h)
        else
            self:paintHours(bb, d.hours, rx, chart_y, rw, chart_h, nil,
                { summary = true, suffix = string.format(_("last %d days"), DB.HOURS_DAYS) })
        end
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

    local all_fit = widest + Draw.S(8) <= col_w -- every label, or only the ones marked major
    local values_fit = col_w >= Draw.S(30)      -- the figure over each bar
    local peak_idx, today_lx = nil, nil
    for i, b in ipairs(bars) do
        if peak >= 60 and b.secs == peak then peak_idx = i end
        if b.today then
            local bx = math.floor(plot_x + (i - 1) * col_w + (col_w - bar_w) / 2)
            today_lx = bx + bar_w / 2
        end
    end
    for i, b in ipairs(bars) do
        local cx0 = math.floor(plot_x + (i - 1) * col_w)
        local bx = math.floor(plot_x + (i - 1) * col_w + (col_w - bar_w) / 2)
        if b.secs > 0 then
            local bh = math.max(Draw.S(2), math.floor(b.secs * scale))
            Draw.rect(bb, bx, baseline - bh, bar_w, bh, blue(Draw.BLACK, BAR))
            if (values_fit and b.secs >= 60) or (not values_fit and i == peak_idx) then
                Draw.text(bb, Core.barValue(b.secs, axis.unit), bx + bar_w / 2, baseline - bh - Draw.S(2),
                    { size = num_size, align = "center", valign = "bottom", bold = true })
            end
        end
        local lx, ly = bx + bar_w / 2, baseline + Draw.S(4)
        if not all_fit then
            local tick_h = b.major and Draw.S(5) or Draw.S(3)
            Draw.rect(bb, math.floor(lx), baseline, 1, tick_h, b.major and Draw.BLACK or Draw.GRAY)
        end
        local collides_today = (not all_fit) and today_lx and (not b.today) and math.abs(lx - today_lx) < widest + Draw.S(10)
        if b.today then
            local lw = math.max(bar_w, self:measure(num_px, b.label) + Draw.S(6))
            Draw.rect(bb, math.floor(lx - lw / 2), ly - 1, lw, num_h + 2, Draw.BLACK)
            Draw.text(bb, b.label, lx, ly, { size = num_size, align = "center", bold = true, color = Draw.WHITE })
        elseif (all_fit or b.major) and not collides_today then
            Draw.text(bb, b.label, lx, ly, { size = num_size, align = "center", bold = not b.future, color = b.future and SOFT or Draw.BLACK })
        end
        if b.sub and (all_fit or (b.major and not collides_today)) then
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
        self:paintCard(bb, cx, cy, this_w, card_h, c[1], c[2], c[3], c.day ~= nil)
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
    local P = self.periods
    local ctx_right
    if key == "today" and P.yesterday.secs > 0 then
        ctx_right = string.format(_("Yesterday: %s"), Core.durationText(P.yesterday.secs))
    elseif key == "week" and P.last_week.secs > 0 then
        ctx_right = string.format(_("Last week: %s"), Core.durationText(P.last_week.secs))
    elseif key == "month" and P.last_month.secs > 0 then
        ctx_right = string.format(_("%s: %s"), self:periodLabel("last_month"), Core.durationText(P.last_month.secs))
    elseif key == "year" then
        ctx_right = Core.finishedText(self.data.tally:finishedCounts())
    elseif key == "all" then
        ctx_right = Core.finishedText(self:allFinishedCounts())
    end
    local ctx_w = 0
    if ctx_right and ctx_right ~= "" then
        ctx_w = Draw.text(bb, ctx_right, chart_x + chart_w, cy, { size = F(15), color = SOFT, align = "right" })
    end
    local lbl_maxw = chart_w - (ctx_w > 0 and (ctx_w + Draw.S(10)) or 0)
    if single then
        Draw.text(bb, _("Hour by hour"), chart_x, cy, { size = F(15), bold = true, color = SOFT, maxw = lbl_maxw })
        local hh = math.min(chart_h - Draw.S(24), Draw.S(240))
        self:paintHours(bb, det and det.hours or {}, chart_x, py, chart_w, hh, 3600, { summary = hh >= Draw.S(110) })
    else
        local chart = Core.periodBars(self.data.days, p, self.data.today, self.records and self.records.first_any)
        local label = chart.unit == "day" and _("Each day") or (chart.unit == "month" and _("Each month") or _("Each year"))
        Draw.text(bb, label, chart_x, cy, { size = F(15), bold = true, color = SOFT, maxw = lbl_maxw })
        local bars_h = math.min(chart_h - Draw.S(24), Draw.S(330))
        if p.secs > 0 then
            self:paintBars(bb, chart, chart_x, py, chart_w, bars_h)
        else
            Draw.text(bb, _("Nothing read in this period"), chart_x + chart_w / 2, py + bars_h / 3, { size = F(20), align = "center", color = SOFT })
        end
    end

    local books = det and det.books or {}
    local list_head = single and _("Read this day") or _("Read in this period")
    heading(bb, list_head, list_x, list_y, list_w, self:kindsRight(books, list_w, list_head))
    local ry = list_y + HEAD_H + 2
    if #books == 0 then
        Draw.text(bb, _("Nothing read"), list_x, ry + Draw.S(14), { size = F(20), color = SOFT })
        return
    end
    -- Under a short list, where that leaves room: the hours of the day this period's reading fell in.
    local hours_h, hours_block = Draw.S(112), Draw.S(112) + Draw.S(24) + Draw.S(18)
    if not single and bottom - (ry + #books * ROW_H) >= hours_block then
        local hy = bottom - hours_h - Draw.S(24)
        Draw.text(bb, _("The hours you read in"), list_x, hy, { size = F(15), bold = true, color = SOFT, maxw = list_w })
        self:paintHours(bb, det and det.hours or {}, list_x, hy + Draw.S(24), list_w, hours_h, nil, { summary = true })
    end
    local chev = Draw.S(26)
    local show_share = #books > 1 and p.secs > 0
    local share_w = Draw.S(68)
    self:paintPagedList(bb, books, list_x, ry, list_w, bottom, function(b, ry_)
        local redge = list_x + list_w - chev
        local time_w = Draw.text(bb, b.secs < 60 and _("under 1 min") or Core.durationText(b.secs), redge, ry_ + Draw.S(8),
            { size = F(20), bold = b.secs >= 60, align = "right" })
        Draw.text(bb, b.title, list_x, ry_ + Draw.S(8), { size = F(21), bold = true, maxw = list_w - chev - time_w - Draw.S(12) })
        local sub = pagesText(b.pages)
        if not single then sub = sub .. string.format(_(" · on %s"), daysText(b.days)) end
        if b.article then sub = _("Article · ") .. sub end
        Draw.text(bb, sub, list_x, ry_ + Draw.S(34), { size = F(16), color = SOFT,
            maxw = list_w - chev - (show_share and (share_w + Draw.S(10)) or 0) })
        if show_share then
            paintBar(bb, redge - share_w, ry_ + Draw.S(39), share_w, Draw.S(6), b.secs / p.secs)
        end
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