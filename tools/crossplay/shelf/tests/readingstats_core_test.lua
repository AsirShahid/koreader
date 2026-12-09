-- Pure-logic tests for Reading Stats: the C++ host-tests/readingstats vectors that still apply (calendar,
-- streak, week, finished list, titles, words) plus the SQLite layer on fixture databases built here with
-- lua-ljsqlite3 and KOReader's real statistics schema.
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/readingstats_core_test.lua
-- (run from the KOReader folder by run_core_test.sh, so common/ and libs/ are reachable below)
package.path = "common/?.lua;" .. package.path
require("ffi/loadlib")
local Core = require("shelf/items/readingstats/core")
local DB = require("shelf/items/readingstats/db")
local T = require("testlib")
local SQ3 = require("lua-ljsqlite3/init")

local civil = Core.daysFromCivil

-- Calendar ---------------------------------------------------------------------------------------
do
    T.eq(civil(1970, 1, 1), 0, "epoch is day 0")
    T.eq(civil(2000, 3, 1), 11017, "2000-03-01")
    T.eq(Core.weekday(0), 4, "1970-01-01 was a Thursday")
    T.eq(Core.weekday(civil(2026, 11, 18)), 3, "2026-11-18 is a Wednesday")
    T.eq(Core.weekday(civil(2026, 11, 15)), 0, "2026-11-15 is a Sunday")
    T.eq(Core.weekday(-1), 3, "day before the epoch is a Wednesday")
    T.eq(Core.yearOf(civil(2026, 12, 31)), 2026, "year of Dec 31")
    T.eq(Core.yearOf(civil(2027, 1, 1)), 2027, "year of Jan 1")
    local ok = true
    for day = civil(1900, 1, 1), civil(2300, 12, 31) do
        local y, m, d = Core.civilFromDays(day)
        if civil(y, m, d) ~= day then ok = false end
    end
    T.ok(ok, "every day of four centuries round-trips")
    T.eq(Core.parseDay("2026-11-18"), civil(2026, 11, 18), "parseDay")
    T.eq(Core.parseDay("nonsense"), nil, "parseDay rejects junk")
    T.eq(Core.formatDay(civil(2026, 3, 12)), "12 Mar", "formatDay")
    T.eq(Core.formatDay(civil(2026, 12, 1)), "1 Dec", "formatDay without leading zero")
    T.eq(Core.weekdayLetter(civil(2026, 11, 15)), "S", "Sunday letter")
    T.eq(Core.weekdayLetter(civil(2026, 11, 16)), "M", "Monday letter")
end

-- Streak -----------------------------------------------------------------------------------------
do
    local today = civil(2026, 11, 18)
    local function streakOf(list)
        local t = Core.newTally(today)
        for _i, p in ipairs(list) do t:addDay(today - p[1], p[2]) end
        return t:streak()
    end
    T.eq(streakOf({}), 0, "no reading, no streak")
    T.eq(streakOf({ { 0, 600 } }), 1, "today only")
    T.eq(streakOf({ { 0, 600 }, { 1, 600 }, { 2, 600 } }), 3, "three days")
    T.eq(streakOf({ { 1, 600 }, { 2, 600 } }), 2, "today unread: yesterday's streak lives")
    T.eq(streakOf({ { 2, 600 }, { 3, 600 } }), 0, "ended the day before yesterday")
    T.eq(streakOf({ { 0, 600 }, { 1, 600 }, { 3, 600 }, { 4, 600 } }), 2, "a gap ends it")
    T.eq(streakOf({ { 0, 59 } }), 0, "59 seconds is not a counted day")
    T.eq(streakOf({ { 0, 60 } }), 1, "60 seconds is")
    T.eq(streakOf({ { 0, 30 }, { 0, 30 } }), 1, "short sessions on one day add up")
    T.eq(streakOf({ { 0, 600 }, { 1, 59 }, { 2, 600 } }), 1, "an uncounted day breaks the run")
    local long = Core.newTally(today)
    for ago = 0, Core.STREAK_WINDOW + 49 do long:addDay(today - ago, 120) end
    T.eq(long:streak(), Core.STREAK_WINDOW - 1, "streak stops at the window")
    T.ok(long:streakAtCap(), "and says so (999+)")
    T.eq(Core.streakText(999, true), "999+ day streak", "cap wording")
    T.eq(Core.streakText(0, false), "No streak", "no streak wording")
    T.eq(Core.streakText(1, false), "1 day streak", "singular")
    T.eq(Core.streakText(5, false), "5 day streak", "five days")
end

-- Week, chart, window ----------------------------------------------------------------------------
do
    local today = civil(2026, 11, 18) -- Wednesday
    local t = Core.newTally(today)
    t:addDay(civil(2026, 11, 14), 3600) -- Saturday: last week
    t:addDay(civil(2026, 11, 15), 600)  -- Sunday
    t:addDay(civil(2026, 11, 17), 900)
    t:addDay(today, 300)
    t:addDay(today, 300)
    T.eq(t:weekSeconds(), 2100, "week is Sunday through today")
    T.eq(t:secondsOn(today), 600, "two sessions today add up")
    T.ok(t:anyInChart(), "chart has data")
    local cells = t:chart()
    T.eq(#cells, 14, "fourteen chart cells")
    T.ok(cells[14].today and cells[14].this_week and cells[14].letter == "W", "last cell is today (Wednesday)")
    T.eq(cells[1].day, today - 13, "first cell is 13 days ago")
    T.ok(not cells[10].this_week and cells[11].this_week, "Saturday is last week, Sunday this week")
    T.eq(cells[10].seconds, 3600, "Saturday seconds")
    T.eq(cells[11].date, 15, "date of Sunday")
    T.eq(t:totals().week, 2100, "totals: week")

    local sunday = Core.newTally(civil(2026, 11, 15))
    sunday:addDay(civil(2026, 11, 14), 900)
    T.eq(sunday:weekSeconds(), 0, "on a Sunday the week is that day only")
    T.ok(sunday:anyInChart(), "but yesterday shows in the chart")

    local late = Core.newTally(today)
    late:addDay(today + 1, 600)
    late:addDay(today - Core.STREAK_WINDOW, 600)
    T.ok(not late:anySession() and late:secondsOn(today + 1) == 0, "future and out-of-window days are ignored")
    local cap = Core.newTally(today)
    cap:addDay(today, 10 * 86400)
    T.eq(cap:secondsOn(today), 86400, "a day is capped at 24 hours")
    T.eq(Core.newTally(today):anySession(), false, "fresh tally has no sessions")
end

-- Finished this year -----------------------------------------------------------------------------
do
    local today = civil(2026, 11, 18)
    local t = Core.newTally(today)
    t:addFinished(civil(2025, 12, 30), 1, "Last Year's Book")
    t:addFinished(civil(2026, 1, 2), 2, "January")
    t:addFinished(civil(2026, 9, 9), 3, "Re-read Twice")
    t:addFinished(civil(2026, 6, 1), 3, "Re-read Twice")
    t:addFinished(civil(2026, 11, 17), 4, "Yesterday")
    t:addFinished(today + 1, 5, "Tomorrow")
    t:settle()
    local b = t:books()
    T.eq(#b, 3, "this year only, each book once, none in the future")
    T.eq(b[1].title, "Yesterday", "newest first")
    T.ok(b[2].title == "Re-read Twice" and b[2].day == civil(2026, 6, 1), "a book finished twice shows the first time")
    T.eq(b[3].title, "January", "oldest last")
    local ny = Core.newTally(civil(2027, 1, 1))
    ny:addFinished(civil(2026, 12, 31), 9, "Old")
    T.eq(#ny:books(), 0, "on New Year's Day the list starts again")
    local many = Core.newTally(today)
    for i = 1, Core.MAX_BOOKS + 20 do many:addFinished(civil(2026, 2, 1), i, "B" .. i) end
    T.eq(#many:books(), Core.MAX_BOOKS, "the list keeps at most 400 books")
    local ties = Core.newTally(today)
    ties:addFinished(civil(2026, 5, 5), 1, "A")
    ties:addFinished(civil(2026, 5, 5), 2, "B")
    ties:addFinished(civil(2026, 5, 5), 3, "C")
    ties:settle()
    T.eq(ties:books()[1].title .. ties:books()[2].title .. ties:books()[3].title, "ABC", "same day keeps the order added")
end

-- Titles -----------------------------------------------------------------------------------------
do
    T.eq(Core.cleanTitle("Moby-Dick; or, The Whale"), "Moby-Dick; or, The Whale", "plain title kept")
    T.eq(Core.cleanTitle("  The\tSecret\n\nHistory \r"), "The Secret History", "controls become spaces, runs collapse")
    T.eq(Core.cleanTitle("A\1B\127C\194\133D"), "A B C D", "C0, DEL and C1 become spaces")
    T.eq(Core.cleanTitle("Bad\255\254 Bytes"), "Bad Bytes", "invalid UTF-8 dropped")
    T.eq(Core.cleanTitle("\195", "fb"), "fb", "a lone lead byte leaves nothing, so the fallback")
    T.eq(Core.cleanTitle("\u{0412}\u{043e}\u{0439}\u{043d}\u{0430} \u{0438} \u{043c}\u{0438}\u{0440}"), "\u{0412}\u{043e}\u{0439}\u{043d}\u{0430} \u{0438} \u{043c}\u{0438}\u{0440}", "Cyrillic kept byte for byte")
    T.eq(Core.cleanTitle("\u{30ce}\u{30eb}\u{30a6}\u{30a7}\u{30a4}"), "\u{30ce}\u{30eb}\u{30a6}\u{30a7}\u{30a4}", "CJK kept")
    T.eq(Core.cleanTitle("A\192\175B"), "AB", "overlong encoding dropped")
    T.eq(Core.cleanTitle("A\237\160\128B"), "AB", "surrogate dropped")
    T.eq(Core.cleanTitle("Soft\194\173hyphen\239\187\191"), "Softhyphen", "invisible formatting dropped")
    T.eq(Core.cleanTitle("", "The_Hobbit"), "The_Hobbit", "no title: the fallback")
    T.eq(Core.cleanTitle(nil), "Untitled", "no title and no fallback")
    T.eq(Core.cleanTitle("   "), "Untitled", "blank title")
    local long = ""
    while #long < 400 do long = long .. "Remembrance of Things Past " end
    local capped = Core.cleanTitle(long)
    T.ok(#capped <= Core.TITLE_CAPACITY and #capped > Core.TITLE_CAPACITY / 2, "long title is capped")
    T.eq(capped:sub(-3), "...", "and says so")
    local kept = #capped - 3
    T.ok(long:sub(1, kept) == capped:sub(1, kept) and long:sub(kept + 1, kept + 1) == " ", "cut at a word")
    local cjk = ""
    while #cjk < 400 do cjk = cjk .. "\u{6e90}\u{6c0f}\u{7269}\u{8a9e}" end
    local cc = Core.cleanTitle(cjk)
    T.ok(#cc <= Core.TITLE_CAPACITY and cc:sub(-3) == "...", "CJK capped")
    T.eq(Core.cleanTitle(cc), cc, "a capped CJK title is stable (no half characters)")
    local exact = string.rep("x", Core.TITLE_CAPACITY)
    T.eq(Core.cleanTitle(exact), exact, "title exactly at capacity kept whole")
end

-- Fitting titles ---------------------------------------------------------------------------------
do
    local function measure(size, s) return #s * size end -- width = bytes * size
    local sizes, lines = { 4, 3, 2 }, { 2, 2, 3 }
    local out, idx = Core.fitTitle("one two three", 100, sizes, lines, measure, Core.breakWords)
    T.ok(idx == 1 and #out == 1, "short title fits large size on one line")
    out, idx = Core.fitTitle((string.rep("word ", 14):gsub(" $", "")), 100, sizes, lines, measure, Core.breakWords)
    T.ok(idx >= 2 and #out <= lines[idx], "longer title steps down a size")
    out, idx = Core.fitTitle(string.rep("abcdefgh ", 30), 100, sizes, lines, measure, Core.breakWords)
    T.ok(idx == 3 and #out == 3 and out[3]:sub(-3) == "...", "title that never fits ends in ...")
    T.ok(measure(2, out[3]) <= 100, "and the dots fit the line")
end

-- Words and axis ---------------------------------------------------------------------------------
do
    T.eq(Core.durationText(0), "0 min", "zero")
    T.eq(Core.durationText(59), "0 min", "under a minute")
    T.eq(Core.durationText(45 * 60), "45 min", "minutes")
    T.eq(Core.durationText(60 * 60), "1 hr", "whole hour")
    T.eq(Core.durationText(200 * 60), "3 hr 20 min", "hours and minutes")
    T.eq(Core.barLabel(125 * 60), "125", "bar label in minutes")
    T.eq(Core.barLabel(1000 * 60), "16h", "bar label in hours past 999 minutes")
    local a = Core.axis(0)
    T.ok(a.top >= 5 and a.ticks[1] == 0, "axis of nothing still has a scale")
    a = Core.axis(30 * 60)
    T.ok(a.top >= 30 and a.top % a.step == 0 and #a.ticks >= 2 and #a.ticks <= 5, "axis covers the peak with few ticks")
    a = Core.axis(200 * 60)
    T.ok(a.top >= 200 and #a.ticks <= 5, "axis for 200 min")
    a = Core.axis(1440 * 60)
    T.ok(a.top >= 1440, "axis for a full day")
    local ok = true
    for m = 1, 1500, 7 do
        local ax = Core.axis(m * 60)
        if ax.top < m or #ax.ticks > 6 or ax.ticks[#ax.ticks] ~= ax.top then ok = false end
    end
    T.ok(ok, "axis always covers the peak, ends at its top, and has at most 6 ticks")
end

-- SQLite layer -----------------------------------------------------------------------------------
local tmp = (os.getenv("TMPDIR") or "/tmp") .. "/rstats_core_test_" .. os.time() .. "_" .. math.random(1, 99999)
os.execute("mkdir -p '" .. tmp .. "'")

local SCHEMA = {
    [[CREATE TABLE book (id integer PRIMARY KEY autoincrement, title text, authors text, notes integer, last_open integer,
        highlights integer, pages integer, series text, language text, md5 text, total_read_time integer, total_read_pages integer);]],
    [[CREATE TABLE page_stat_data (id_book integer, page integer NOT NULL DEFAULT 0, start_time integer NOT NULL DEFAULT 0,
        duration integer NOT NULL DEFAULT 0, total_pages integer NOT NULL DEFAULT 0, UNIQUE (id_book, page, start_time),
        FOREIGN KEY(id_book) REFERENCES book(id));]],
    "CREATE INDEX page_stat_data_start_time ON page_stat_data(start_time);",
}

local function newDb(name)
    local path = tmp .. "/" .. name
    os.remove(path)
    local conn = SQ3.open(path)
    for _i, sql in ipairs(SCHEMA) do conn:exec(sql) end
    return conn, path
end

local function utc(y, m, d, hh, mi, ss)
    return civil(y, m, d) * 86400 + (hh or 0) * 3600 + (mi or 0) * 60 + (ss or 0)
end

local function addBook(conn, id, title)
    local st = conn:prepare("INSERT INTO book (id, title, authors, pages, md5) VALUES (?, ?, 'A', 400, ?)")
    st:reset():bind(id, title, "md5-" .. id):step()
    st:close()
end

local function addRows(conn, rowlist)
    local st = conn:prepare("INSERT INTO page_stat_data (id_book, page, start_time, duration, total_pages) VALUES (?, ?, ?, ?, ?)")
    for _i, r in ipairs(rowlist) do st:reset():bind(r[1], r[2], r[3], r[4], r[5] or 400):step() end
    st:close()
end

-- Now: Wednesday 2026-11-18 14:00 in UTC+2 (12:00 UTC).
local NOW = utc(2026, 11, 18, 12, 0)
local MOD = "+2 hours"

local fixture
do
    local conn, path = newDb("full.sqlite3")
    fixture = path
    addBook(conn, 1, "Dune")
    addBook(conn, 2, "Moby-Dick; or, The Whale")
    addBook(conn, 3, "  The\tSecret\nHistory ")
    addBook(conn, 4, "")
    addBook(conn, 5, "Last Year's Book")
    addBook(conn, 6, "Never Finished")
    addBook(conn, 7, "Nearly There")
    addBook(conn, 8, "Zero Pages")
    local p = 0
    local function row(book, page, t, dur, total)
        p = p + 1
        return { book, page, t, dur, total }
    end
    addRows(conn, {
        -- Wednesday 18th (local): 400 + 200 in the morning, 00:30 after midnight (22:30 UTC the 17th), 23:59 (21:59 UTC the 18th)
        row(6, 10, utc(2026, 11, 18, 8, 0), 400),
        row(6, 11, utc(2026, 11, 18, 9, 0), 200),
        row(6, 12, utc(2026, 11, 17, 22, 30), 30),
        row(6, 13, utc(2026, 11, 18, 21, 59), 20),   -- 23:59 local on the 18th
        row(6, 14, utc(2026, 11, 18, 22, 0), 999),   -- 00:00 local on the 19th: tomorrow, ignored
        -- Tuesday 17th: 900 in the morning plus 60 at 23:59 local (21:59 UTC)
        row(6, 20, utc(2026, 11, 17, 7, 0), 900),
        row(6, 21, utc(2026, 11, 17, 21, 59), 60),
        -- Monday 16th: 59 seconds only
        row(6, 30, utc(2026, 11, 16, 10, 0), 59),
        -- Sunday 15th and Saturday 14th (last week), and 10 days ago
        row(6, 40, utc(2026, 11, 15, 10, 0), 1200),
        row(6, 41, utc(2026, 11, 14, 10, 0), 3600),
        row(6, 42, utc(2026, 11, 8, 10, 0), 120),
        -- Finished books: reached the last page (page == total_pages)
        row(1, 400, utc(2026, 9, 9, 10, 0), 30),     -- second finish of Dune this year
        row(1, 400, utc(2026, 6, 1, 10, 0), 30),     -- first finish: the date shown
        row(2, 400, utc(2026, 11, 17, 6, 0), 40),    -- yesterday
        row(3, 400, utc(2026, 1, 2, 6, 0), 40),
        row(4, 400, utc(2026, 3, 3, 6, 0), 40),      -- a book with no title
        row(5, 400, utc(2025, 12, 30, 6, 0), 40),    -- last year: not listed
        row(7, 399, utc(2026, 5, 5, 6, 0), 40),      -- one page short: not finished
        row(8, 0, utc(2026, 5, 6, 6, 0), 40, 0),     -- no page count: not finished
    })
    conn:close()
end

do
    DB.path_override = fixture
    local t, kind, msg = DB.load({ now = NOW, modifier = MOD })
    T.ok(t ~= nil, "fixture loads" .. (t and "" or (" (" .. tostring(kind) .. ": " .. tostring(msg) .. ")")))
    local today = civil(2026, 11, 18)
    T.eq(t.today, today, "today in the chosen time zone")
    T.eq(t:secondsOn(today), 400 + 200 + 30 + 20, "Wednesday: rows either side of local midnight land on the right day")
    T.eq(t:secondsOn(today + 1), 0, "tomorrow's row is ignored")
    T.eq(t:secondsOn(civil(2026, 11, 17)), 900 + 60 + 40, "Tuesday includes the 23:59 row and Moby-Dick's last page")
    T.eq(t:secondsOn(civil(2026, 11, 16)), 59, "Monday")
    T.eq(t:secondsOn(civil(2026, 11, 15)), 1200, "Sunday")
    T.eq(t:secondsOn(civil(2026, 11, 14)), 3600, "Saturday")
    T.eq(t:secondsOn(civil(2026, 11, 8)), 120, "ten days ago")
    T.eq(t:weekSeconds(), 1200 + 59 + 1000 + 650, "week total (Sunday through today)")
    T.eq(t:streak(), 2, "streak: Wed and Tue count, Monday (59 s) does not")
    T.ok(not t:streakAtCap(), "not at cap")
    T.ok(t:anyInChart() and t:anySession(), "has data")
    local cells = t:chart()
    local want = { [4] = 120, [10] = 3600, [11] = 1200, [12] = 59, [13] = 1000, [14] = 650 } -- Nov 5 is cell 1
    local ok = true
    for i = 1, 14 do if cells[i].seconds ~= (want[i] or 0) then ok = false end end
    T.ok(ok, "all fourteen chart cells match the fixture")
    local b = t:books()
    T.eq(#b, 4, "four books finished this year")
    if #b == 4 then
        T.ok(b[1].title == "Moby-Dick; or, The Whale" and b[1].day == civil(2026, 11, 17), "newest: Moby-Dick on 17 Nov")
        T.ok(b[2].title == "Dune" and b[2].day == civil(2026, 6, 1), "Dune shows its first finish, 1 Jun")
        T.ok(b[3].title == "Untitled" and b[3].day == civil(2026, 3, 3), "untitled book falls back to Untitled")
        T.ok(b[4].title == "The Secret History" and b[4].day == civil(2026, 1, 2), "title cleaned, 2 Jan")
    end
    T.eq(t:year(), 2026, "year")

    -- Other time zone: the same rows land on different days.
    local w = DB.load({ now = NOW, modifier = "-5 hours" })
    T.eq(w.today, civil(2026, 11, 18), "today in UTC-5")
    T.eq(w:secondsOn(civil(2026, 11, 17)), 900 + 60 + 30 + 40, "UTC-5: the 22:30 UTC row is still the 17th")
    T.eq(w:secondsOn(civil(2026, 11, 18)), 400 + 200 + 20 + 999, "UTC-5: later rows are all the 18th")

    -- Reading near New Year's Eve: a book finished 31 Dec 23:30 local counts for that year only.
    local ny = DB.load({ now = utc(2027, 1, 1, 9, 0), modifier = MOD })
    T.eq(#ny:books(), 0, "on 1 Jan the finished list restarts")
    local ny2 = DB.load({ now = utc(2026, 12, 31, 20, 0), modifier = MOD })
    T.eq(#ny2:books(), 4, "on 31 Dec the year's books are all still there")
end

do
    -- Failure modes: each says so clearly.
    DB.path_override = tmp .. "/does-not-exist.sqlite3"
    local t, kind, msg = DB.load({ now = NOW, modifier = MOD })
    T.ok(t == nil and kind == "missing" and msg:find("No reading statistics"), "missing database")
    local f = io.open(tmp .. "/zero.sqlite3", "wb") f:close()
    DB.path_override = tmp .. "/zero.sqlite3"
    t, kind = DB.load({ now = NOW, modifier = MOD })
    T.ok(t == nil and kind == "missing", "zero-byte database counts as missing")
    f = io.open(tmp .. "/junk.sqlite3", "wb") f:write(string.rep("this is not sqlite ", 200)) f:close()
    DB.path_override = tmp .. "/junk.sqlite3"
    t, kind, msg = DB.load({ now = NOW, modifier = MOD })
    T.ok(t == nil and kind == "unreadable" and #msg > 10, "junk file is unreadable, not a crash")
    local conn, path = newDb("empty.sqlite3")
    conn:close()
    DB.path_override = path
    t, kind = DB.load({ now = NOW, modifier = MOD })
    T.ok(t == nil and kind == "empty", "database with no page rows is empty")
    conn = SQ3.open(tmp .. "/other.sqlite3")
    conn:exec("CREATE TABLE something_else (a integer)")
    conn:close()
    DB.path_override = tmp .. "/other.sqlite3"
    t, kind = DB.load({ now = NOW, modifier = MOD })
    T.ok(t == nil and kind == "unreadable", "a database without the statistics tables is unreadable")
    DB.path_override = fixture
    t, kind = DB.load({ now = 1000, modifier = MOD })
    T.ok(t == nil and kind == "no_date", "an unset device clock cannot date anything")
    -- Only a book table row, no reading yet in the window: a tally with no sessions.
    conn, path = newDb("old.sqlite3")
    addBook(conn, 1, "Old")
    addRows(conn, { { 1, 5, utc(2020, 1, 5, 10, 0), 600 } })
    conn:close()
    DB.path_override = path
    t = DB.load({ now = NOW, modifier = MOD })
    T.ok(t ~= nil and not t:anySession() and not t:anyInChart() and t:streak() == 0 and #t:books() == 0,
        "old data only: loads, but nothing in the window")
end

do
    -- Speed: three years of reading, 150k page rows.
    local conn, path = newDb("big.sqlite3")
    addBook(conn, 1, "Big")
    conn:exec("BEGIN")
    local st = conn:prepare("INSERT INTO page_stat_data (id_book, page, start_time, duration, total_pages) VALUES (1, ?, ?, ?, 400)")
    local start = NOW - 3 * 365 * 86400
    local n = 150000
    for i = 1, n do
        st:reset():bind(i % 400 + 1, start + i * 600 + (i % 7), 5 + i % 60):step()
    end
    st:close()
    conn:exec("COMMIT")
    conn:close()
    DB.path_override = path
    local t0 = os.clock()
    local t = DB.load({ now = NOW, modifier = MOD })
    local dt = os.clock() - t0
    print(string.format("TIME load of %d rows: %.3fs CPU", n, dt))
    T.ok(t ~= nil and t:anySession(), "big database loads")
    T.ok(dt < 1.0, string.format("big database loads in under 1 s of CPU (%.2f s)", dt))
end

DB.path_override = nil
os.execute("rm -rf '" .. tmp .. "'")
T.done()
