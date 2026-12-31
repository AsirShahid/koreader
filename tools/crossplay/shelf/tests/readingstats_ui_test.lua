-- UI test for the one Reading Stats screen in headless KOReader, on fixture statistics databases.
--   KO_DISPLAY=:119 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/readingstats_ui_test.lua <shots dir> 300
-- Every tab in portrait and in landscape, every tap target (looked up by the id it was painted under), the page
-- buttons' walk through the whole screen, a day, a book, the states with nothing to show, and no paint error
-- anywhere (a paint that raises is drawn as "Drawing failed" by the shelf, so the test counts them itself).
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/readingstats/core")
local DB = require("shelf/items/readingstats/db")
local Device = require("device")
local Event = require("ui/event")
local SQ3 = require("lua-ljsqlite3/init")
local UIManager = require("ui/uimanager")

local DIR = (os.getenv("KO_HOME") or "/tmp") .. "/rstats_fixtures"
os.execute("rm -rf '" .. DIR .. "'; mkdir -p '" .. DIR .. "'")
local civil = Core.daysFromCivil
local function utc(y, m, d, hh, mi) return civil(y, m, d) * 86400 + (hh or 0) * 3600 + (mi or 0) * 60 end
local NOW = utc(2026, 11, 18, 14, 0) -- a Wednesday
local TODAY = civil(2026, 11, 18)
DB.now_override = NOW
DB.modifier = "+0 hours"

local SCHEMA = {
    [[CREATE TABLE book (id integer PRIMARY KEY autoincrement, title text, authors text, notes integer, last_open integer,
        highlights integer, pages integer, series text, language text, md5 text, total_read_time integer, total_read_pages integer);]],
    [[CREATE TABLE page_stat_data (id_book integer, page integer NOT NULL DEFAULT 0, start_time integer NOT NULL DEFAULT 0,
        duration integer NOT NULL DEFAULT 0, total_pages integer NOT NULL DEFAULT 0, UNIQUE (id_book, page, start_time),
        FOREIGN KEY(id_book) REFERENCES book(id));]],
    "CREATE INDEX page_stat_data_start_time ON page_stat_data(start_time);",
}

local CURRENT = 16 -- the book being read: every minute of the last two weeks is its

--- `minutes_by_days_ago`: the current book's minutes a day. `finished`: { book, time } rows that reached the last
--- page. `extra`: { book, time, minutes } more reading, 5 minutes a page from page 300 on.
local function makeDb(name, books, minutes_by_days_ago, finished, extra)
    local path = DIR .. "/" .. name
    local conn = SQ3.open(path)
    for _i, sql in ipairs(SCHEMA) do conn:exec(sql) end
    local st = conn:prepare("INSERT INTO book (id, title, authors, pages, md5, highlights, notes) VALUES (?, ?, ?, 400, ?, ?, ?)")
    for id, title in ipairs(books) do
        -- Every book names its writer; 12 is an AMBOSS article and 13 a post saved by News (no author).
        local author = id == CURRENT and "Ann Author" or (id == 12 and "AMBOSS") or (id == 13 and "N/A") or "Some Writer"
        st:reset():bind(id, title, author, "md5-" .. id, id == CURRENT and 7 or 0, id == CURRENT and 2 or 0):step()
    end
    st:close()
    local ins = conn:prepare("INSERT INTO page_stat_data (id_book, page, start_time, duration, total_pages) VALUES (?, ?, ?, ?, 400)")
    local agos = {}
    for ago in pairs(minutes_by_days_ago) do agos[#agos + 1] = ago end
    table.sort(agos, function(a, b) return a > b end) -- oldest first, so the page read last is the furthest
    local page = 1
    for _i, ago in ipairs(agos) do
        local day_start = utc(2026, 11, 18) - ago * 86400
        local left = minutes_by_days_ago[ago] * 60
        local k = 0
        while left > 0 do
            local d = math.min(left, 300)
            ins:reset():bind(CURRENT, page, day_start + 8 * 3600 + k * 400, d):step()
            page = page + 1
            k = k + 1
            left = left - d
        end
    end
    for _i, f in ipairs(finished or {}) do
        ins:reset():bind(f[1], 400, f[2], 0):step()
    end
    for _i, e in ipairs(extra or {}) do
        local left, k = e[3] * 60, 0
        while left > 0 do
            local d = math.min(left, 300)
            ins:reset():bind(e[1], 300 + k, e[2] + k * 400, d):step()
            k = k + 1
            left = left - d
        end
    end
    ins:close()
    conn:close()
    return path
end

local LONG = "A Very Long Title Indeed: The Complete and Unabridged History of Everything That Happened in a Small Village During One Rather Cold Winter"
local TITLES = {
    "Dune", "Moby-Dick; or, The Whale", "The Secret History", LONG,
    "\u{0412}\u{043e}\u{0439}\u{043d}\u{0430} \u{0438} \u{043c}\u{0438}\u{0440}", "Piranesi", "The Left Hand of Darkness", "Pride and Prejudice",
    "Thinking, Fast and Slow", "Gödel, Escher, Bach: an Eternal Golden Braid", "Middlemarch", "Adaptive immune system", "Knicks injury report", "Ulysses", "Last Year's Book",
    "The Current Read",
}
-- 1 to 13 were finished this year, on these days (11 books and the two articles, 12 and 13); 15 last year.
local FINISHED, EXTRA = {}, {}
local days = { { 11, 17 }, { 11, 9 }, { 10, 30 }, { 10, 2 }, { 9, 14 }, { 8, 21 }, { 7, 4 }, { 6, 1 }, { 5, 5 }, { 4, 12 }, { 3, 3 }, { 2, 14 }, { 1, 2 } }
for i, md in ipairs(days) do
    FINISHED[#FINISHED + 1] = { i, utc(2026, md[1], md[2], 10, 0) }
    -- 40 minutes on the day each was finished, for the ones outside the chart's fortnight.
    if i >= 3 then EXTRA[#EXTRA + 1] = { i, utc(2026, md[1], md[2], 9, 0), 40 } end
end
FINISHED[#FINISHED + 1] = { 15, utc(2025, 12, 30, 10, 0) }
EXTRA[#EXTRA + 1] = { 1, utc(2026, 10, 20, 9, 0), 50 }   -- Dune, before its last page
EXTRA[#EXTRA + 1] = { 2, utc(2026, 10, 21, 9, 0), 30 }   -- Moby-Dick
EXTRA[#EXTRA + 1] = { 15, utc(2025, 12, 30, 9, 0), 40 }  -- last year's book
local MINUTES = { [0] = 25, [1] = 48, [2] = 12, [3] = 95, [4] = 130, [6] = 60, [7] = 33, [8] = 5, [9] = 70, [10] = 22, [12] = 41, [13] = 17 }
local CURRENT_MIN = 0
for _ago, m in pairs(MINUTES) do CURRENT_MIN = CURRENT_MIN + m end
local ALL_SECS = (CURRENT_MIN + 11 * 40 + 50 + 30 + 40) * 60 + 30
local FULL = makeDb("full.sqlite3", TITLES, MINUTES, FINISHED, EXTRA)
do -- Ulysses: half a minute on 1 November, the one thing read for under a minute
    local conn = SQ3.open(FULL)
    conn:exec(string.format("INSERT INTO page_stat_data (id_book, page, start_time, duration, total_pages) VALUES (14, 2, %d, 30, 400)", utc(2026, 11, 1, 9, 0)))
    conn:close()
end
local FEW = makeDb("few.sqlite3", TITLES, { [0] = 7, [1] = 3, [2] = 40 }, { { 1, utc(2026, 11, 1, 10, 0) }, { 2, utc(2026, 11, 10, 10, 0) } })
local OLD = makeDb("old.sqlite3", TITLES, { [1100] = 30 }, {})
-- A day with more titles than fit: today, 7 minutes of the current book and each of the other fifteen for its
-- own number of minutes (1 to 30, in no order), read one after another from 13:00.
local BUSY_MIN = { 3, 26, 11, 30, 8, 1, 19, 14, 22, 5, 17, 9, 28, 2, 12 }
local BUSY_EXTRA = {}
for i, m in ipairs(BUSY_MIN) do BUSY_EXTRA[#BUSY_EXTRA + 1] = { i, utc(2026, 11, 18, 13, 0) + (i - 1) * 2400, m } end
local BUSY = makeDb("busy.sqlite3", TITLES, { [0] = 7 }, {}, BUSY_EXTRA)
-- Three titles read part of the way (30, 30 and 20 minutes, none to its last page), for the saved statuses.
local STAT = makeDb("status.sqlite3", TITLES, { [0] = 7 }, {}, { { 12, utc(2026, 11, 10, 9, 0), 30 }, { 5, utc(2026, 11, 11, 9, 0), 30 },
    { 7, utc(2026, 11, 12, 9, 0), 20 } })
local EMPTY = makeDb("empty.sqlite3", TITLES, {}, {})
local JUNK = DIR .. "/junk.sqlite3"
local f = io.open(JUNK, "wb") f:write(string.rep("not a database ", 100)) f:close()

DB.path_override = FULL

local S
local paint_errors = {}

--- Counts paints that raise (the shelf would only draw "Drawing failed" and carry on).
local function watchPaint(s)
    local paint = s.paintBody
    s.paintBody = function(self, ...)
        local ok, err = pcall(paint, self, ...)
        if not ok then
            paint_errors[#paint_errors + 1] = tostring(err)
            H.say("PAINT ERROR", self.tab, self.day, err)
            error(err, 0)
        end
    end
end

local function paint() UIManager:forceRePaint() end

--- Taps the middle of the rectangle painted under `id`. False when nothing was painted under it.
local function tapHit(id)
    paint()
    local r = S:hitRect(id)
    if not r then return false end
    H.tapBody(r.x + r.w / 2, r.y + r.h / 2)
    paint()
    return true
end

local function hasHit(id)
    paint()
    return S:hitRect(id) ~= nil
end

local function countHits(prefix)
    paint()
    local n = 0
    for _i, r in ipairs(S.hits) do if r.id:sub(1, #prefix) == prefix then n = n + 1 end end
    return n
end

local function at(tab, page) return S.tab == tab and S.day == nil and S.book_id == nil and S.period == nil and (page == nil or S.books_page == page) end
--- One period is shown in full, inside Totals.
local function atPeriod(key) return S.tab == "totals" and S.day == nil and S.book_id == nil and S.period ~= nil and (key == nil or S.period == key) end
--- One book is shown in full, inside Books.
local function atBook(id) return S.tab == "books" and S.day == nil and S:book() ~= nil and (id == nil or S:book().id == id) end

local function shootTabs(tag)
    for _i, t in ipairs({ "overview", "calendar", "books", "totals" }) do
        S:goTo({ tab = t })
        H.shot(tag .. "-" .. t)
    end
    S:goTo({ tab = "book" })
    H.shot(tag .. "-book")
    for _i, k in ipairs({ "today", "week", "month", "year", "all" }) do
        S:goTo({ tab = "period", period = k })
        H.shot(tag .. "-period-" .. k)
    end
    S:goTo({ tab = "day", day = TODAY - 4 })
    H.shot(tag .. "-day")
    S:goTo({ tab = "overview" })
end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local found = false
        for _i, d in ipairs(shelf:items("apps")) do if d.id == "readingstats" then found = true end end
        H.check("Reading Stats is listed under Apps", found)
        shelf:showFolder("apps")
    end },
    { 1, function()
        H.shot("rs-00-apps-shelf")
        H.closeDialogs()
        S = H.open("readingstats")
        watchPaint(S)
        H.check("screen opened with data, on Overview", S and S.item_id == "readingstats" and S.data ~= nil and at("overview"))
        local t = S.tally
        H.check("week total is 3 hours (180 min)", t:weekSeconds() == 180 * 60, t:weekSeconds())
        H.check("streak is 5 days", t:streak() == 5, t:streak())
        local ok = true
        for i, c in ipairs(t:chart()) do
            if c.seconds ~= (MINUTES[14 - i] or 0) * 60 then ok = false end
        end
        H.check("every chart cell matches the fixture", ok)
        H.check("13 finished this year (last year's excluded): 11 books and 2 articles", #t:books() == 13
            and Core.finishedText(t:finishedCounts()) == "11 books, 2 articles finished", Core.finishedText(t:finishedCounts()))
        H.check("today, this month and all time", S.periods.today.secs == 25 * 60 and S.periods.month.secs == CURRENT_MIN * 60 + 30
            and S.periods.all.secs == ALL_SECS, S.periods.all.secs)
        H.check("best day and longest streak", S.records.best.day == TODAY - 4 and S.records.best.secs == 130 * 60
            and S.records.longest.len == 5 and S.records.longest.to == TODAY, S.records.longest.len)
        local b = S:currentBook()
        H.check("the card is the book read last: The Current Read", b and b.title == "The Current Read" and not b.open and b.secs == CURRENT_MIN * 60,
            b and b.title)
        H.check("the screen is the one on show", require("shelf/items/readingstats/screen").live == S)
        H.shot("rs-01-overview")
    end },

    -- Tabs by tap.
    { 0.5, function()
        H.check("four tabs are painted, and none of them is called Book", countHits("tab:") == 4 and not hasHit("tab:book"))
        for _i, id in ipairs({ "calendar", "books", "totals", "overview" }) do
            H.check("a tap on the " .. id .. " tab shows it", tapHit("tab:" .. id) and at(id))
        end
        H.check("a tap on the tab already shown changes nothing", tapHit("tab:overview") and at("overview"))
    end },

    -- The page buttons walk through everything and wrap; a swipe does the same.
    { 0.5, function()
        local pages = S:bookPages()
        H.check("the books need two pages", pages == 2, pages)
        local walk = { { "calendar" }, { "books", 1 }, { "books", 2 }, { "totals" }, { "overview" } }
        local ok = true
        for _i, w in ipairs(walk) do
            H.key("LPgFwd")
            if not at(w[1], w[2]) then ok = false H.say("forward walk off at", w[1], w[2], "is", S.tab, S.books_page) end
        end
        H.check("page forward: Calendar, Books 1, Books 2, Totals, and round to Overview", ok)
        ok = true
        for i = #walk - 1, 1, -1 do
            H.key("LPgBack")
            local w = walk[i]
            if not at(w[1], w[2]) then ok = false H.say("back walk off at", w[1], w[2], "is", S.tab, S.books_page) end
        end
        H.key("LPgBack")
        H.check("page back: the same walk the other way, and back to Overview", ok and at("overview"))
        H.key("LPgBack")
        H.check("page back from Overview wraps to Totals", at("totals"))
        S:onBodySwipe("west")
        H.check("a swipe left is page forward", at("overview"))
        S:onBodySwipe("east")
        H.check("a swipe right is page back", at("totals"))
        S:goTo({ tab = "overview" })
    end },

    -- Overview's own targets.
    { 0.5, function()
        H.check("a tap on the book card opens that book, inside Books", tapHit("now") and atBook(CURRENT) and S:book().title == "The Current Read")
        H.shot("rs-02-book")
        local facts = S:bookFacts(S:book())
        local by = {}
        for _i, fct in ipairs(facts) do by[fct[1]] = fct[2] end
        H.check("Book: time read, pages, days", by["Time read"] == Core.durationText(CURRENT_MIN * 60) and by["Days read"] == "12"
            and tonumber(by["Pages read"]) == S:book().read_pages, by["Time read"] .. " / " .. tostring(by["Days read"]))
        H.check("Book: a time left and a finish estimate", by["Time left"]:match("^about ") ~= nil and by["Done in, at your pace"]:match("^about %d+ days?$") ~= nil,
            by["Time left"] .. " / " .. by["Done in, at your pace"])
        H.check("Book: started 5 Nov, last read 18 Nov, 7 highlights and 2 notes", by["Started"] == "5 Nov" and by["Last read"] == "18 Nov"
            and by["Highlights, notes"] == "7, 2", by["Started"] .. " / " .. by["Last read"])
        S:goTo({ tab = "overview" })
        H.check("a tap on Today opens today", tapHit("card:today") and S.day == TODAY)
        H.shot("rs-03-today")
        H.key("Back")
        H.check("Back from a day lands on the calendar, the screen still up", at("calendar") and H.top() == S)
        S:goTo({ tab = "overview" })
        H.check("a tap on a bar of the chart opens that day", tapHit("day:" .. (TODAY - 4)) and S.day == TODAY - 4)
        S:goTo({ tab = "overview" })
        H.check("a day with nothing read has no target in the chart", not hasHit("day:" .. (TODAY - 5)))
    end },

    -- Calendar.
    { 0.5, function()
        S:goTo({ tab = "calendar" })
        H.check("the calendar opens on this month", S.cal_year == 2026 and S.cal_month == 11)
        H.check("12 days of November can be opened (a minute or more each)", countHits("day:") == 12, countHits("day:"))
        H.check("there is no later month to go to, and no Today button on this month", not hasHit("month:next") and hasHit("month:prev") and not hasHit("cal:today"))
        H.check("the shades' legend fits under the calendar", S.legend_over ~= nil and S.legend_over <= 0, tostring(S.legend_over))
        H.shot("rs-04-calendar-november")
        H.check("the left arrow goes to October", tapHit("month:prev") and S.cal_month == 10 and at("calendar"))
        H.check("October: its four days, and the Today button appears", countHits("day:") == 4 and hasHit("cal:today"), countHits("day:"))
        H.shot("rs-05-calendar-october")
        H.check("and the right arrow comes back", tapHit("month:next") and S.cal_month == 11)
        local guard = 0
        while tapHit("month:prev") and guard < 40 do guard = guard + 1 end
        H.check("the calendar stops at the month of the first day read (December 2025)", S.cal_year == 2025 and S.cal_month == 12 and guard == 11,
            S.cal_year .. "-" .. S.cal_month)
        H.shot("rs-06-calendar-first-month")
        H.check("tapping Today jumps straight back to November 2026", tapHit("cal:today") and S.cal_year == 2026 and S.cal_month == 11 and not hasHit("cal:today"))
        S:goTo({ tab = "calendar" })
        S.cal_year, S.cal_month = 2026, 11
        H.check("a tap on the 14th opens that day", tapHit("day:" .. (TODAY - 4)) and S.day == TODAY - 4)
        local det = S:dayDetail(S.day)
        H.check("the day: 2 hr 10 min of one book, from 8:00", det and det.secs == 130 * 60 and #det.books == 1 and det.books[1].from == 480,
            det and det.secs)
        H.shot("rs-07-day")
        H.key("LPgFwd")
        H.check("inside a day the page buttons step a day: forward to the 15th", S.day == TODAY - 3)
        H.key("LPgBack"); H.key("LPgBack")
        H.check("... and back to the 13th, a day with nothing read", S.day == TODAY - 5 and S:dayDetail(S.day).secs == 0)
        H.shot("rs-08-day-empty")
        S:openDay(TODAY)
        H.key("LPgFwd")
        H.check("there is no day after today", S.day == TODAY and not hasHit("day:next") and hasHit("day:prev"))
        H.check("the arrow steps back a day", tapHit("day:prev") and S.day == TODAY - 1)
        H.check("a tap on a book of the day opens that book, inside Books", tapHit("book:" .. CURRENT) and atBook(CURRENT))
        S:goTo({ tab = "day", day = TODAY - 19 }) -- 30 October: The Secret History's last 40 minutes
        H.check("30 October: one book, the one finished that day", #S:dayDetail(S.day).books == 1 and S:dayDetail(S.day).books[1].title == "The Secret History")
        H.check("the Calendar button goes back to the calendar, on that day's month", tapHit("day:back") and at("calendar") and S.cal_month == 10)
    end },

    -- Books.
    { 0.5, function()
        S:goTo({ tab = "books" })
        local rows = S:bookRows()
        H.check("16 rows: 15 titles and one row for what was read under a minute", #rows == 16 and rows[#rows].short and rows[#rows].count == 1
            and S.rows_cache.listed == 15, #rows)
        local arts = {}
        for _i, r in ipairs(rows) do if r.article then arts[#arts + 1] = r.title end end
        H.check("two rows are articles: the AMBOSS one and the News post", table.concat(arts, " | ") == "Adaptive immune system | Knicks injury report",
            table.concat(arts, " | "))
        H.check("the one read last is first", rows[1].title == "The Current Read" and rows[2].title == "Dune" and rows[3].title == "Moby-Dick; or, The Whale")
        H.check("last year's book is there, last of the titles", rows[15].title == "Last Year's Book" and rows[15].finished == civil(2025, 12, 30))
        local per = S:booksPerPage()
        H.check("page 1 shows as many rows as fit", countHits("book:") == math.min(per, 15), countHits("book:") .. " of " .. per)
        H.shot("rs-09-books-page1")
        H.check("tapping the next-page arrow turns to page 2", tapHit("bpage:next") and at("books", 2))
        H.check("tapping the prev-page arrow turns back to page 1", tapHit("bpage:prev") and at("books", 1))
        H.check("filter Books hides the two articles (13 books + 1 short)", tapHit("bfilter:books") and S.rows_cache.listed == 13 and #S:bookRows() == 14, S.rows_cache.listed)
        H.shot("rs-10b-books-filtered")
        H.check("filter Reading leaves only The Current Read (and 1 short)", tapHit("bfilter:reading") and S.rows_cache.listed == 1 and S:bookRows()[1].id == CURRENT, S.rows_cache.listed)
        H.check("filter Finished shows the 14 finished titles", tapHit("bfilter:finished") and S.rows_cache.listed == 14 and #S:bookRows() == 14, S.rows_cache.listed)
        H.check("filter Articles shows only the two articles", tapHit("bfilter:articles") and S.rows_cache.listed == 2
            and S:bookRows()[1].article and S:bookRows()[2].article, S.rows_cache.listed)
        H.shot("rs-10d-books-articles")
        local split = S:kindsRight({ { secs = 3900 }, { secs = 2400, article = true } }, 2000, "Read this day")
        H.check("a list's heading says the time in books and in articles", split == "1h 5m books · 40m articles", split)
        -- Today with a book and an article: the Today card says how the time split (a narrow card takes the short form).
        local saved_today = S.period_cache.today
        S.period_cache.today = { books = { { secs = 3900 }, { secs = 2400, article = true } } }
        S:goTo({ tab = "overview" })
        H.shot("rs-10e-overview-split")
        local Dr = require("shelf/lib/draw")
        local narrow_w = Dr.textSize("incl. 40m articles", { size = Dr.px2size(Dr.S(15)) }) + 2 * Dr.S(9) + 4
        local wide_sub, narrow_sub = S:kindsSub("today", 2000), S:kindsSub("today", narrow_w)
        H.check("the Today card splits books and articles, short when narrow", wide_sub == "1h 5m books · 40m articles"
            and narrow_sub == "incl. 40m articles", tostring(wide_sub) .. " / " .. tostring(narrow_sub))
        S.period_cache.today = saved_today
        S:goTo({ tab = "books" })
        H.check("sort Most time orders longest first (Dune 50m before Moby-Dick 30m)", tapHit("bfilter:all") and tapHit("bsort:time") and S:bookRows()[1].id == CURRENT
            and S:bookRows()[2].id == 1 and S:bookRows()[15].id == 2, S:bookRows()[2].title)
        H.shot("rs-10c-books-sorted-time")
        H.check("sort Recent restores recent-first order", tapHit("bsort:recent") and S:bookRows()[2].id == 1 and S:bookRows()[3].id == 2)
        H.key("LPgFwd")
        H.check("page 2 shows the rest; the short row is no target", at("books", 2) and countHits("book:") == 15 - per, countHits("book:"))
        H.shot("rs-10-books-page2")
        H.key("LPgBack")
        H.check("a tap on Dune opens Dune, still inside Books", tapHit("book:1") and atBook(1) and S:book().title == "Dune")
        local b = S:book()
        H.check("Dune: finished 17 Nov, 50 minutes", b.finished == TODAY - 1 and b.progress == 1 and b.secs == 50 * 60)
        H.check("it says where Dune is in the list: 2 of 15", ({ S:bookPlace() })[1] == 2 and ({ S:bookPlace() })[2] == 15)
        H.check("its page has Open book, and its title opens it too", hasHit("open:button") and hasHit("open:title")
            and S:openLabel(b) == "Open book")
        H.check("no rows of the list are left as targets under it", countHits("book:") == 3 and hasHit("book:back") and hasHit("book:prev") and hasHit("book:next"),
            countHits("book:"))
        H.shot("rs-11-book-finished")
        H.check("the arrow goes to the next book of the list", tapHit("book:next") and atBook() and S:book().title == "Moby-Dick; or, The Whale")
        H.check("... and back: two taps to the first, the one read last", tapHit("book:prev") and tapHit("book:prev") and S:book().title == "The Current Read")
        H.check("... and round from the first to the last", tapHit("book:prev") and S:book().title == "Last Year's Book" and ({ S:bookPlace() })[1] == 15)
        H.check("All books goes back to the list, on the page that book is on", tapHit("book:back") and at("books", 2) and hasHit("book:" .. rows[15].id))
        H.check("... and the first row of page 1 again after a page back", (function() H.key("LPgBack") return at("books", 1) and hasHit("book:" .. rows[1].id) end)())
        H.check("inside a book the page buttons go a book at a time", tapHit("book:1") and (function() H.key("LPgFwd") return atBook(rows[3].id) end)()
            and (function() H.key("LPgBack"); H.key("LPgBack") return atBook(rows[1].id) end)())
        H.check("the Books tab itself goes back to the list", tapHit("tab:books") and at("books", 1))
        H.check("... and tapped again while the list is up it changes nothing", tapHit("tab:books") and at("books", 1))
        S:goTo({ tab = "book", book = 1 })
        H.check("Back (the key) leaves a book for the list before it closes anything", S:onShelfClose() == true and at("books", 1)
            and require("shelf/items/readingstats/screen").live == S)
        S:goTo({ tab = "books", book = 3 })
        H.check("Books can be asked for with a book", atBook(3))
        S:goTo({ tab = "book" })
        H.check("asked for a book and none named: the one read last", atBook(CURRENT))
        S:goTo({ tab = "book", book = 4 })
        H.check("a very long title still paints", S:book().title:sub(1, 22) == "A Very Long Title Inde" and #paint_errors == 0)
        H.check("an older finished book shows its own timeline with a tappable day bar", hasHit("day:" .. civil(2026, 10, 2)))
        local fby = {}
        for _i, fct in ipairs(S:bookFacts(S:book())) do fby[fct[1]] = fct[2] end
        H.check("a finished book shows Reading span instead of Done in", fby["Reading span"] == "1 day" and fby["Done in, at your pace"] == nil and fby["Highlights, notes"] == "None",
            tostring(fby["Reading span"]))
        H.shot("rs-12-book-long-title")
        S:goTo({ tab = "book", book = 5 })
        H.shot("rs-13-book-cyrillic")
        S:goTo({ tab = "books" })
    end },

    -- Totals.
    { 0.5, function()
        S:goTo({ tab = "totals" })
        local P = S.periods
        H.check("Totals: this week 180 min over 4 days, last week 320 min over 6", P.week.secs == 180 * 60 and P.week.days == 4 and P.last_week.days == 6
            and P.last_week.secs == (130 + 60 + 33 + 5 + 70 + 22) * 60, P.last_week.secs)
        H.check("Totals: October is last month, 2 hr 40 min over 4 days", S:periodLabel("last_month") == "October" and P.last_month.secs == 160 * 60
            and P.last_month.days == 4, P.last_month.secs)
        H.check("Totals: this year leaves last year's 40 minutes out", P.all.secs - P.year.secs == 40 * 60)
        local rec = S:recordLines()
        -- A row of the table opens that period, inside Totals.
        H.check("every row of the table is a target: eight periods", countHits("period:") == 8, countHits("period:"))
        H.check("a tap on This week opens that week, still inside Totals", tapHit("period:week") and atPeriod("week"))
        H.check("... with the way back and an arrow each side, and no rows of the table under it", hasHit("period:back") and hasHit("period:prev")
            and hasHit("period:next") and not hasHit("period:month"))
        local wk = Core.periodBars(S.data.days, P.week, TODAY, S.records.first_any)
        H.check("... a bar for each of its seven days, the four read ones targets", #wk.bars == 7 and countHits("day:") == 4, countHits("day:"))
        local cards = S:periodCards("week")
        H.check("... 3 hr over 4 of 4 days, 45 min on a day with reading, best day 1 hr 35 min on the 15th", cards[1][2] == "3 hr" and cards[2][2] == "4"
            and cards[2][3] == "of 4 days" and cards[3][1] == "DAILY AVERAGE" and cards[3][2] == "45 min" and cards[4][2] == "1 hr 35 min" and cards[4][3] == "15 Nov",
            table.concat({ cards[1][2], cards[2][2], cards[2][3], cards[3][2], cards[4][2], cards[4][3] }, " | "))
        local det = S:periodDetail("week")
        H.check("... and what was read in it: The Current Read, all 3 hours, on 4 days", det and #det.books == 1 and det.books[1].title == "The Current Read"
            and det.books[1].secs == 180 * 60 and det.books[1].days == 4, det and #det.books)
        H.shot("rs-16-period-week")
        H.check("a tap on its best day opens that day", tapHit("period:best") and S.day == TODAY - 3 and S.period == nil)
        S:goTo({ tab = "period", period = "week" })
        H.check("a tap on a day's bar opens that day in the Calendar", tapHit("day:" .. (TODAY - 1)) and S.day == TODAY - 1 and S.tab == "calendar")
        S:goTo({ tab = "period", period = "week" })
        H.check("a tap on a title opens it in Books", tapHit("book:" .. CURRENT) and atBook(CURRENT) and S.period == nil)
        S:goTo({ tab = "totals", period = "week" })
        H.check("Totals can be asked for with a period", atPeriod("week"))
        H.key("LPgFwd")
        H.check("inside a period the page buttons go a period at a time: forward to last week", atPeriod("last_week"))
        local lw = S:periodDetail("last_week")
        H.check("last week: 5 hr 20 min over 6 of 7 days", S:periodCards("last_week")[1][2] == "5 hr 20 min" and S:periodCards("last_week")[2][2] == "6"
            and S:periodCards("last_week")[2][3] == "of 7 days" and lw ~= nil, S:periodCards("last_week")[1][2])
        H.key("LPgBack"); H.key("LPgBack")
        H.check("... and back past this week to yesterday", atPeriod("yesterday"))
        H.check("yesterday: its hours and its titles, no bars for days", countHits("day:") == 0 and S:periodCards("yesterday")[1][2] == "48 min"
            and S:periodCards("yesterday")[3][2] == "1" and #S:periodCards("yesterday") == 3, S:periodCards("yesterday")[1][2])
        H.shot("rs-17-period-yesterday")
        H.check("the arrows do the same and wrap: from today back to all time", tapHit("period:prev") and atPeriod("today") and tapHit("period:prev") and atPeriod("all"))
        local al = Core.periodBars(S.data.days, P.all, TODAY, S.records.first_any)
        H.check("all time: a bar a month from December last year, twelve of them", al.unit == "month" and #al.bars == 12 and al.bars[1].sub == "2025"
            and S:periodCards("all")[1][2] == Core.durationText(ALL_SECS), al.unit .. " " .. #al.bars)
        H.check("... all 16 titles, the one read for under a minute too", #S:periodDetail("all").books == 16, #S:periodDetail("all").books)
        H.shot("rs-18-period-all")
        H.check("... and round again to today", tapHit("period:next") and atPeriod("today"))
        S:goTo({ tab = "period", period = "year" })
        H.check("the year: twelve months, the ones read in are targets", countHits("month:") == 11, countHits("month:"))
        H.check("a tap on October's bar opens October in the Calendar", tapHit("month:2026-10") and at("calendar") and S.cal_month == 10 and S.cal_year == 2026)
        S:goTo({ tab = "period", period = "last_month" })
        H.check("October: 31 days, the four read ones targets", countHits("day:") == 4, countHits("day:"))
        H.shot("rs-19-period-october")
        H.check("All periods goes back to the table", tapHit("period:back") and at("totals") and countHits("period:") == 8)
        S:goTo({ tab = "period", period = "month" })
        H.check("the Totals tab itself goes back to the table", tapHit("tab:totals") and at("totals"))
        S:goTo({ tab = "period", period = "month" })
        H.check("Back (the key) leaves a period for the table before it closes anything", S:onShelfClose() == true and at("totals")
            and require("shelf/items/readingstats/screen").live == S)
        S:goTo({ tab = "period", period = "no such period" })
        H.check("a period that is not one shows the table", at("totals") and #paint_errors == 0)
        S:goTo({ tab = "overview" })
        H.check("Overview: This week opens the week", tapHit("card:week") and atPeriod("week"))
        S:goTo({ tab = "overview" })
        H.check("Overview: the month, the year and all time each open their own", tapHit("card:month") and atPeriod("month")
            and (function() S:goTo({ tab = "overview" }) return tapHit("card:year") and atPeriod("year") end)()
            and (function() S:goTo({ tab = "overview" }) return tapHit("card:all") and atPeriod("all") end)())
        S:goTo({ tab = "totals" })
        H.check("Records: best day and longest streak in words", rec[1][2] == "2 hr 10 min on 14 Nov" and rec[2][2] == "5 days, 14 Nov to 18 Nov",
            rec[1][2] .. " / " .. rec[2][2])
        H.check("Records: includes Best week and all-time Finished count", #rec == 6 and rec[5][1] == "Best week" and rec[6][1] == "Finished"
            and rec[6][2] == "12 books, 2 articles", tostring(rec[6] and rec[6][2]))
        H.check("When you read: everything is in the morning hours of the fixture", (S.data.hours[8] or 0) > 0 and S.data.hours[20] == nil)
        H.shot("rs-14-totals")
        H.check("When you read: Days toggle switches to weekday bars", tapHit("when:weekdays") and S.when_mode == "weekdays" and #paint_errors == 0)
        H.shot("rs-14b-totals-weekdays")
        H.check("When you read: Hours toggle switches back", tapHit("when:hours") and S.when_mode == "hours")
        H.check("tapping Best day record opens that day", tapHit("record:best") and S.day == TODAY - 4)
        S:goTo({ tab = "totals" })
        H.check("tapping Finished record opens Books filtered to Finished", tapHit("record:finished") and at("books") and S.books_filter == "finished")
        tapHit("bfilter:all")
        S:goTo({ tab = "totals" })
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("rs-15-menu")
        H.closeDialogs()
        local texts = {}
        for _i, it in ipairs(S:getMenuItems()) do texts[#texts + 1] = it.text end
        H.check("menu: read again, KOReader's own screens, where the numbers come from", texts[1] == "Read the statistics again"
            and texts[2] == "KOReader's own statistics screens" and texts[3] == "Where do the numbers come from?", table.concat(texts, " | "))
        H.check("KOReader's own screens are listed (no book open: four)", #S:ownScreens() == 4, #S:ownScreens())
    end },

    -- Landscape: every tab again, nothing raises.
    { 0.5, function()
        shootTabs("rs-20-portrait")
        UIManager:broadcastEvent(Event:new("SetRotationMode", Device.screen.DEVICE_ROTATED_CLOCKWISE or 1))
    end },
    { 1.0, function()
        local w, h = S:bodySize()
        H.check("turned while open: the screen is laid out again for the new size", w > h and w == Device.screen:getWidth(), w .. "x" .. h)
        shootTabs("rs-21-landscape")

        -- A day with more titles than fit (16 of them): the longest read first, and the last line shows the rest.
        DB.path_override = BUSY
        S:reload()
        S:goTo({ tab = "day", day = TODAY })
        local det = S:dayDetail(TODAY)
        local sorted = #det.books == 16
        for i = 2, #det.books do if det.books[i].secs > det.books[i - 1].secs then sorted = false end end
        H.check("a day's titles: the one read longest first, down to the shortest", sorted and det.books[1].id == 4 and det.books[1].secs == 30 * 60
            and det.books[16].secs == 60 and det.books[12].id == CURRENT, det.books[1].id .. " " .. det.books[1].secs .. " " .. det.books[12].id)
        local per = countHits("book:")
        local pages = math.ceil(16 / per)
        H.check("they do not all fit, so the last line is a target that shows more", per >= 2 and per < 16 and hasHit("list:more") and S.list_page == 1, per)
        H.check("page 1 holds the longest reads", hasHit("book:" .. det.books[1].id) and hasHit("book:" .. det.books[per].id) and not hasHit("book:" .. det.books[per + 1].id))
        H.shot("rs-22-busy-day-page1")
        H.check("a tap on it shows the next ones, and only those", tapHit("list:more") and S.list_page == 2 and S.day == TODAY
            and hasHit("book:" .. det.books[per + 1].id) and not hasHit("book:" .. det.books[1].id))
        H.shot("rs-23-busy-day-page2")
        local seen = { [1] = true, [2] = true }
        for _i = 3, pages do tapHit("list:more") seen[S.list_page] = true end
        local all_seen = true
        for pg = 1, pages do if not seen[pg] then all_seen = false end end
        H.check("tap by tap every title of the day comes up: the shortest is on the last page", all_seen and S.list_page == pages
            and hasHit("book:" .. det.books[16].id) and hasHit("list:more"), S.list_page .. " of " .. pages)
        H.shot("rs-24-busy-day-last-page")
        H.check("... and from the last page the line goes back to the start of the list", tapHit("list:more") and S.list_page == 1 and hasHit("book:" .. det.books[1].id))
        tapHit("list:more")
        H.check("a title on a later page still opens in Books", tapHit("book:" .. det.books[per + 1].id) and atBook(det.books[per + 1].id))
        S:goTo({ tab = "day", day = TODAY })
        tapHit("list:more")
        local was = S.list_page
        S:openDay(TODAY - 1)
        H.check("another day starts at the top of its own list (and with nothing read has no such line)", was == 2 and S.day == TODAY - 1 and S.list_page == 1
            and not hasHit("list:more"))
        S:goTo({ tab = "period", period = "today" })
        local pdet = S:periodDetail("today")
        H.check("the same in a period: Today lists all 16, the longest first", #pdet.books == 16 and pdet.books[1].id == 4 and hasHit("list:more"))
        local pper = countHits("book:")
        H.check("... and its last line shows the rest", tapHit("list:more") and S.list_page == 2 and atPeriod("today") and hasHit("book:" .. pdet.books[pper + 1].id)
            and not hasHit("book:" .. pdet.books[1].id))
        H.shot("rs-25-busy-period-page2")
        H.key("LPgFwd")
        H.check("the next period starts at the top of its list", atPeriod("yesterday") and S.list_page == 1)
        H.check("no paint failed on the busy day", #paint_errors == 0, paint_errors[1])
        DB.path_override = FULL
        S:reload()
        S:goTo({ tab = "overview" })
        S:goTo({ tab = "books" })
        H.check("landscape: fewer rows a page, so more pages; the walk still covers them", S:bookPages() >= 3 and #Core.sequence(S:bookPages()) == S:bookPages() + 3,
            S:bookPages())
        S:goTo({ tab = "calendar" })
        H.check("landscape: the shades' legend fits too", S.legend_over ~= nil and S.legend_over <= 0, tostring(S.legend_over))
        H.check("landscape: the calendar's days are still targets", countHits("day:") == 12)
        H.check("landscape: a tap on the Totals tab", tapHit("tab:totals") and at("totals"))
        UIManager:broadcastEvent(Event:new("SetRotationMode", Device.screen.DEVICE_ROTATED_UPRIGHT or 0))
    end },

    -- A book marked Finished is finished, whatever page the statistics saw last (Asir, Dec 28, an AMBOSS article he had
    -- finished: "Makes it seem like I'm only half done but in reality I finished": 50%, page 113 of 225, 46 min left).
    { 1.0, function()
        local Files = require("shelf/items/readingstats/files")
        local DocSettings = require("docsettings")
        local real = Files.statuses
        -- The real lookup, on real sidecars.
        local books_dir = DIR .. "/statusbooks"
        require("util").makePath(books_dir)
        local fh = io.open(books_dir .. "/Gout.epub", "wb") fh:write("x") fh:close()
        local ds = DocSettings:open(books_dir .. "/Gout.epub")
        ds:saveSetting("partial_md5_checksum", "md5-777")
        ds:saveSetting("summary", { status = "complete", modified = "2026-11-12" })
        ds:flush()
        local saved_home = G_reader_settings:readSetting("home_dir")
        G_reader_settings:saveSetting("home_dir", books_dir)
        Files.status_paths, Files.indexed_at = {}, nil
        local got = real({ ["md5-777"] = true, ["md5-none"] = true })
        H.check("statuses: a book's saved status is read from its sidecar, by its md5",
            got["md5-777"] ~= nil and got["md5-777"].status == "complete" and got["md5-777"].modified == "2026-11-12")
        H.check("statuses: a book that is not on the reader has none", got["md5-none"] == nil)
        H.check("statuses: the open path's own cache is left as it was", next(Files.cache) == nil or Files.cache["md5-777"] == nil)
        ds:saveSetting("summary", { status = "reading", modified = "2026-11-13" })
        ds:flush()
        local again = real({ ["md5-777"] = true })
        H.check("statuses: asked again, the sidecar is read again (a change shows at once)", again["md5-777"] ~= nil and again["md5-777"].status == "reading")
        if saved_home == nil then G_reader_settings:delSetting("home_dir") else G_reader_settings:saveSetting("home_dir", saved_home) end
        Files.status_paths, Files.indexed_at = {}, nil

        -- The screen: nothing known, then two titles marked Finished, one Reading.
        DB.path_override = STAT
        Files.statuses = function() return {} end
        S:reload()
        local art, bk = S:bookById(12), S:bookById(5)
        local nb0, na0 = S.tally:finishedCounts()
        H.check("no status known: the article and the book are part way, and neither is finished", art ~= nil and bk ~= nil
            and art.finished == nil and bk.finished == nil and art.progress > 0.5 and art.progress < 1 and bk.progress < 1)
        H.check("... and nothing counts as finished", nb0 + na0 == 0, nb0 .. " " .. na0)
        Files.statuses = function(_want)
            return { ["md5-12"] = { status = "complete", modified = "2026-11-12" }, ["md5-5"] = { status = "complete", modified = "2026-11-11" },
                     ["md5-7"] = { status = "reading", modified = "2026-11-12" } }
        end
        S:reload()
        art, bk = S:bookById(12), S:bookById(5)
        local seven = S:bookById(7)
        H.check("marked Finished: finished on the day the status was set, all the way through, on its last page",
            art.finished == Core.parseDay("2026-11-12") and art.progress == 1 and art.page == art.total and art.total > 0
            and bk.finished == Core.parseDay("2026-11-11") and bk.progress == 1 and bk.page == bk.total)
        H.check("marked Reading: left as the statistics saw it", seven.finished == nil and seven.progress < 1 and seven.status == "reading")
        local nb, na = S.tally:finishedCounts()
        H.check("the year's tally counts them: one book and one article", nb == 1 and na == 1, nb .. " " .. na)
        local facts = S:bookFacts(art)
        H.check("the article's card says Finished where it said the time left", facts[2][1] == "Time left" and facts[2][2] == "Finished", tostring(facts[2][2]))
        S:goTo({ tab = "book", book = 12 })
        H.check("the card is the article's", atBook(12))
        H.shot("rs-35-finished-by-status")
        S:goTo({ tab = "books" })
        H.check("filter Finished lists the two", tapHit("bfilter:finished") and S.rows_cache.listed == 2, S.rows_cache.listed)
        local still_reading = false
        tapHit("bfilter:reading")
        for _i, r in ipairs(S:bookRows()) do if r.id == 5 then still_reading = true end end
        H.check("filter Reading no longer lists the book marked Finished", not still_reading)
        -- A lookup that fails leaves the numbers as the statistics have them.
        Files.statuses = function() error("boom") end
        S:reload()
        H.check("a failing lookup changes nothing, and the screen still loads", S.data ~= nil and S:bookById(12).finished == nil and S:bookById(12).progress < 1)
        Files.statuses = real
    end },

    -- Little or nothing to show.
    { 1.0, function()
        local w, h = S:bodySize()
        H.check("portrait again", h > w)
        DB.path_override = FEW
        S:reload()
        S:goTo({ tab = "overview" })
        H.check("few days: week total 50 min, one book, one page of Books", S.tally:weekSeconds() == 50 * 60 and #S.data.books == 1 and S:bookPages() == 1)
        shootTabs("rs-30-few")
        H.key("LPgFwd"); H.key("LPgFwd"); H.key("LPgFwd"); H.key("LPgFwd")
        H.check("few days: four presses go round (Books is one page)", at("overview"))
        S:goTo({ tab = "book" })
        H.check("one book only: it says 1 of 1 and offers no arrows, only the way back", atBook() and not hasHit("book:prev") and not hasHit("book:next")
            and hasHit("book:back"))
        H.key("LPgFwd")
        H.check("... and a page button leaves it where it is", atBook())
        S:goTo({ tab = "overview" })
    end },
    { 0.8, function()
        DB.path_override = OLD
        S:reload()
        S:goTo({ tab = "overview" })
        H.check("old data only: nothing in the fortnight, but it is all time", S.tally and not S.tally:anySession() and S.periods.all.secs == 30 * 60
            and S.periods.year.secs == 0)
        shootTabs("rs-31-old")
        S:goTo({ tab = "calendar" })
        H.check("old data only: the calendar can go back to it", hasHit("month:prev"))
    end },
    { 0.8, function()
        DB.path_override = DIR .. "/missing.sqlite3"
        S:reload()
        S:refresh()
        H.check("missing database shows a clear message, and no tabs", S.data == nil and S.tally == nil and S.err_kind == "missing" and countHits("tab:") == 0)
        H.shot("rs-32-missing")
        H.key("LPgFwd")
        H.check("the page buttons do nothing there", S.err_kind == "missing" and #paint_errors == 0)
    end },
    { 0.8, function()
        DB.path_override = EMPTY
        S:reload(); S:refresh()
        H.check("empty database says no stats yet", S.data == nil and S.err_kind == "empty")
        DB.path_override = JUNK
        S:reload(); S:refresh()
        H.check("unreadable database says so", S.data == nil and S.err_kind == "unreadable")
        H.shot("rs-33-unreadable")
        DB.path_override = FULL
        DB.now_override = 1000
        S:reload(); S:refresh()
        H.check("unset clock says no date yet", S.data == nil and S.err_kind == "no_date")
        H.shot("rs-34-no-date")
        DB.now_override = NOW
    end },
    { 0.8, function()
        S:close()
    end },
    { 0.8, function()
        H.check("closed: nothing left on show", require("shelf/items/readingstats/screen").live == nil and H.top() ~= S)
        S = H.open("readingstats")
        watchPaint(S)
        H.check("reopened screen reads the database again", S.data ~= nil and S.tally:weekSeconds() == 180 * 60 and S.tally:streak() == 5 and at("overview"))
        H.shot("rs-40-reopened")
        local again = H.shelf():openReadingStats({ tab = "calendar" })
        H.check("opened again while up: the same screen, on the tab asked for", again == S and at("calendar"))
        local today = H.shelf():openReadingStats({ tab = "day" })
        H.check("asked for today: today, inside the calendar", today == S and S.day == TODAY)
        local odd = H.shelf():openReadingStats({ tab = "no-such-tab" })
        H.check("an unknown tab is the Overview", odd == S and at("overview"))
        S:goTo({ tab = "day", day = TODAY - 1 })
        H.check("the Calendar tab, tapped inside a day, shows the month again", tapHit("tab:calendar") and at("calendar"))
        S:goTo({ tab = "day", day = TODAY - 1 })
        S.title_bar.close_callback()
    end },
    { 0.8, function()
        H.check("the X closes the whole screen in one tap, even inside a day", require("shelf/items/readingstats/screen").live == nil and H.top() ~= S)
        S = H.open("readingstats")
        watchPaint(S)
        S:goTo({ tab = "day", day = TODAY - 1 })
        H.key("Home")
    end },
    { 0.8, function()
        H.check("Home closes it too, from inside a day", require("shelf/items/readingstats/screen").live == nil and H.top() ~= S)
        S = H.open("readingstats")
        watchPaint(S)
        H.key("Back")
    end },
    { 0.8, function()
        H.check("Back on a tab leaves the app", H.top() ~= S)
        -- Opened fresh (the screen not up) straight onto a book: KOReader's Current book from inside a book. 0.5.4
        -- and 0.5.5 worked out the book's list page before the first layout and said "Could not start".
        S = H.shelf():openReadingStats({ tab = "book" })
        watchPaint(S)
        H.check("opened fresh onto the current book: it starts, that book inside Books", S and not S.setup_error
            and atBook(CURRENT), S and S.setup_error)
        H.check("... and All books will land on the list page that book is on", S and S.books_page
            == math.ceil(S:bookPlace() / S:booksPerPage()), S and S.books_page)
        H.shot("rs-41-fresh-book")
        S:close()
    end },
    { 0.8, function()
        local list = S:listedBooks()
        local last = list[#list]
        S = H.shelf():openReadingStats({ tab = "books", book = last.id })
        watchPaint(S)
        H.check("opened fresh onto a book on the list's second page: it starts, on page 2", S and not S.setup_error
            and atBook(last.id) and S.books_page == 2, S and (S.setup_error or S.books_page))
        S:close()
    end },
    { 0.8, function()
        S = H.shelf():openReadingStats({ tab = "books" })
        watchPaint(S)
        H.check("opened fresh onto the list: it starts, on page 1", S and not S.setup_error and at("books", 1),
            S and (S.setup_error or S.books_page))
        S:close()
    end },
    { 0.8, function()
        H.check("no paint raised an error anywhere", #paint_errors == 0, paint_errors[1])
        os.execute("rm -rf '" .. DIR .. "'")
    end },
})