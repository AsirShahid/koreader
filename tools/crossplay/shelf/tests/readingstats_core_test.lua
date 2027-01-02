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

-- The one screen: periods, records, months, a book's pace --------------------------------------------
do
    local today = civil(2026, 11, 18) -- a Wednesday
    local days = {
        [today] = { secs = 960, pages = 13 }, [today - 1] = { secs = 1200, pages = 10 },
        [today - 2] = { secs = 59, pages = 1 },                      -- under a minute: time counts, the day does not
        [civil(2026, 11, 10)] = { secs = 900, pages = 10 }, [civil(2026, 11, 9)] = { secs = 300, pages = 5 },
        [civil(2026, 10, 31)] = { secs = 3600, pages = 40 }, [civil(2025, 12, 31)] = { secs = 600, pages = 6 },
        [today + 1] = { secs = 5000, pages = 50 },                   -- tomorrow (a clock that was wrong): never counted
    }
    local P = Core.periods(days, today)
    T.eq(#P, 8, "eight periods")
    T.eq({ P[1].key, P[2].key, P[3].key, P[4].key, P[5].key, P[6].key, P[7].key, P[8].key },
        { "today", "yesterday", "week", "last_week", "month", "last_month", "year", "all" }, "in the order they are shown")
    T.eq({ P.today.secs, P.today.pages, P.today.days }, { 960, 13, 1 }, "today")
    T.eq({ P.yesterday.secs, P.yesterday.pages }, { 1200, 10 }, "yesterday")
    T.eq({ P.week.secs, P.week.pages, P.week.days }, { 2219, 24, 2 }, "this week is Sunday through today; a 59 s day adds time, not a day")
    T.eq({ P.last_week.secs, P.last_week.pages, P.last_week.days }, { 1200, 15, 2 }, "last week is the seven days before")
    T.eq({ P.month.secs, P.month.days }, { 3419, 4 }, "this month starts on the 1st")
    T.eq({ P.last_month.secs, P.last_month.days }, { 3600, 1 }, "last month ends the day before it")
    T.eq({ P.year.secs, P.year.days }, { 7019, 5 }, "this year starts 1 January")
    T.eq({ P.all.secs, P.all.pages, P.all.days }, { 7619, 85, 6 }, "all time stops at today")
    local jan = Core.periods(days, civil(2026, 1, 1))
    T.eq({ jan.last_month.secs, jan.year.secs, jan.all.secs }, { 600, 0, 600 }, "on 1 January last month is December of last year")

    local R = Core.records(days, today)
    T.eq({ R.best.day, R.best.secs }, { civil(2026, 10, 31), 3600 }, "best day")
    T.eq({ R.longest.len, R.longest.from, R.longest.to }, { 2, today - 1, today }, "longest streak: the later of two equal runs")
    T.eq({ R.days_read, R.total_secs, R.total_pages }, { 6, 7619, 85 }, "days read, and the totals up to today")
    T.eq(R.first_day, civil(2025, 12, 31), "the first counted day")
    T.eq(R.avg_read_day, math.floor(7619 / 6), "average on a day with reading")
    local none = Core.records({}, today)
    T.ok(none.best == nil and none.longest == nil and none.days_read == 0 and none.first_day == nil and none.avg_read_day == 0, "no reading: no records")
    local short = Core.records({ [today] = { secs = 30, pages = 1 } }, today)
    T.ok(short.days_read == 0 and short.first_day == today and short.longest == nil and short.best.secs == 30,
        "a day under a minute is no streak, but it is where the reading began")
    local run = {}
    for ago = 0, 9 do run[today - ago] = { secs = 600, pages = 5 } end
    run[today - 20] = { secs = 9000, pages = 5 }
    local RR = Core.records(run, today)
    T.eq({ RR.longest.len, RR.longest.from, RR.longest.to, RR.best.secs }, { 10, today - 9, today, 9000 }, "a ten day run, and a best day outside it")

    T.eq({ Core.sumDays(days, nil, nil) }, { 12619, 135, 7 }, "sumDays with both ends open takes everything")
    T.eq({ Core.sumDays(nil, 1, 2) }, { 0, 0, 0 }, "sumDays of nothing")
end

do
    local g = Core.monthGrid(2026, 11) -- November 2026 starts on a Sunday
    T.eq({ #g.weeks, g.first, g.last }, { 5, civil(2026, 11, 1), civil(2026, 11, 30) }, "November 2026: five weeks")
    T.eq({ g.weeks[1][1], g.weeks[1][7], g.weeks[5][2], g.weeks[5][3] }, { civil(2026, 11, 1), civil(2026, 11, 7), civil(2026, 11, 30), false },
        "it starts in the first column and ends on a Monday")
    local d = Core.monthGrid(2026, 12) -- starts on a Tuesday
    T.eq({ #d.weeks, d.weeks[1][1], d.weeks[1][2], d.weeks[1][3] }, { 5, false, false, civil(2026, 12, 1) }, "December 2026 starts in the third column")
    local a = Core.monthGrid(2026, 8) -- starts on a Saturday, 31 days: six weeks
    T.eq({ #a.weeks, a.weeks[1][7], a.weeks[6][2], a.weeks[6][3] }, { 6, civil(2026, 8, 1), civil(2026, 8, 31), false }, "August 2026 needs six weeks")
    local f = Core.monthGrid(2026, 2) -- starts on a Sunday, 28 days: four weeks
    T.eq({ #f.weeks, f.weeks[4][7] }, { 4, civil(2026, 2, 28) }, "February 2026 fits four weeks")
    T.eq(Core.monthGrid(2028, 2).last, civil(2028, 2, 29), "a leap February")
    local cells = 0
    for _i, week in ipairs(a.weeks) do for c = 1, 7 do if week[c] then cells = cells + 1 end end end
    T.eq(cells, 31, "every day of the month is in the grid once")
    T.eq({ Core.monthShift(2026, 12, 1) }, { 2027, 1 }, "the month after December")
    T.eq({ Core.monthShift(2026, 1, -1) }, { 2025, 12 }, "the month before January")
    T.eq({ Core.monthShift(2026, 5, -17) }, { 2024, 12 }, "seventeen months back")
    T.eq(Core.monthStart(civil(2026, 11, 18)), civil(2026, 11, 1), "monthStart")
    T.eq(Core.monthName(12), "December", "monthName")
    T.eq(Core.formatLongDay(civil(2026, 12, 16)), "Wed 16 Dec 2026", "formatLongDay")
    T.eq(Core.formatDayYear(civil(2026, 12, 16), 2026), "16 Dec", "formatDayYear in this year")
    T.eq(Core.formatDayYear(civil(2025, 12, 16), 2026), "16 Dec 2025", "formatDayYear in another year")
end

do
    T.eq({ Core.heat(nil), Core.heat(0), Core.heat(59), Core.heat(60), Core.heat(1799), Core.heat(1800), Core.heat(3599), Core.heat(3600),
           Core.heat(7199), Core.heat(7200), Core.heat(10799), Core.heat(10800), Core.heat(86400) }, { 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5 },
        "calendar shades: under 30 min, under 1 h, under 2 h, under 3 h, 3 h or more")
    T.eq({ Core.shortDuration(0), Core.shortDuration(59), Core.shortDuration(60), Core.shortDuration(3540), Core.shortDuration(3600),
           Core.shortDuration(3900), Core.shortDuration(7200), Core.shortDuration(nil) }, { "0m", "0m", "1m", "59m", "1h", "1h 5m", "2h", "0m" }, "shortDuration")
    T.eq({ Core.clockText(0, false), Core.clockText(605, false), Core.clockText(1439, false) }, { "0:00", "10:05", "23:59" }, "24 hour clock")
    T.eq({ Core.clockText(0, true), Core.clockText(605, true), Core.clockText(720, true), Core.clockText(1210, true) },
        { "12:00 AM", "10:05 AM", "12:00 PM", "8:10 PM" }, "12 hour clock")
    T.eq({ Core.hourLabel(0, false), Core.hourLabel(18, false), Core.hourLabel(0, true), Core.hourLabel(6, true), Core.hourLabel(12, true), Core.hourLabel(18, true) },
        { "00", "18", "12 AM", "6 AM", "12 PM", "6 PM" }, "hour labels")
end

do
    -- 30 minutes over 20 pages that are a tenth of the book, now at 25%: the rest takes 30 min / 0.1 * 0.75.
    local p = Core.bookPace({ secs = 1800, read_pages = 20, covered = 0.1, progress = 0.25 })
    T.eq({ p.per_page, p.per_hour, p.left, p.progress }, { 90, 40, 13500, 0.25 }, "a book's pace and the time left")
    T.eq(Core.bookPace({ secs = 1800, read_pages = 20, covered = 0.1, progress = 1 }).left, 0, "at the end nothing is left")
    T.eq(Core.bookPace({ secs = 1800, read_pages = 20, covered = 0.1, progress = 1.7 }).progress, 1, "progress is held to 100%")
    T.eq(Core.bookPace({ secs = 30, read_pages = 1, covered = 0.01, progress = 0.01 }).left, nil, "under a minute of reading says nothing about the rest")
    T.eq(Core.bookPace({ secs = 1800, read_pages = 20, covered = 0, progress = 0.2 }).left, nil, "no page count, no estimate")
    local z = Core.bookPace({ secs = 0, read_pages = 0, covered = 0, progress = 0 })
    T.ok(z.per_page == nil and z.per_hour == nil and z.left == nil and z.progress == 0, "an unread book has no pace")
    T.eq(Core.bookPace({ secs = 600, read_pages = 5, covered = 3, progress = 0.5 }).left, 300, "pages read twice over do not make the book longer")
    T.eq({ Core.daysToFinish(13500, 1800), Core.daysToFinish(60, 1800), Core.daysToFinish(13500, 59), Core.daysToFinish(0, 1800), Core.daysToFinish(nil, 1800) },
        { 8, 1, nil, nil, nil }, "days to finish at a daily pace")
end

do
    local today = civil(2026, 11, 18)
    local cells = Core.chartCells({ [today] = { secs = 600, pages = 3 }, [today - 13] = { secs = 60, pages = 1 }, [today - 14] = { secs = 999, pages = 1 } }, today)
    T.eq({ #cells, cells[1].seconds, cells[14].seconds, cells[13].seconds }, { 14, 60, 600, 0 }, "chartCells: the fortnight ending today, nothing older")
    T.ok(cells[14].today and cells[14].this_week and cells[11].this_week and not cells[10].this_week and cells[14].letter == "W" and cells[14].date == 18,
        "chartCells mark today and this week as the tally's chart does")
    T.eq(#Core.chartCells(nil, today), 14, "chartCells of nothing")

    -- A period in full: its bars, its facts, its axis.
    do
        local t = civil(2026, 11, 18) -- a Wednesday
        local dd = { [t] = { secs = 1500, pages = 20 }, [t - 1] = { secs = 2880, pages = 30 }, [t - 3] = { secs = 30, pages = 1 },
            [civil(2026, 11, 2)] = { secs = 7200, pages = 90 }, [civil(2026, 10, 30)] = { secs = 600, pages = 9 },
            [civil(2026, 2, 14)] = { secs = 3600, pages = 40 }, [civil(2025, 12, 30)] = { secs = 2400, pages = 33 } }
        local first = civil(2025, 12, 30)
        local P = Core.periods(dd, t)
        T.eq(Core.PERIOD_KEYS, { "today", "yesterday", "week", "last_week", "month", "last_month", "year", "all" }, "the periods, in the table's order")
        for i, k in ipairs(Core.PERIOD_KEYS) do T.eq(P[i].key, k, "the table's row " .. i .. " is " .. k) end

        T.eq({ Core.periodBars(dd, P.today, t, first).unit, #Core.periodBars(dd, P.yesterday, t, first).bars }, { "hour", 0 }, "a single day has no bars: its hours are drawn")
        local wk = Core.periodBars(dd, P.week, t, first)
        T.eq({ wk.unit, #wk.bars, wk.bars[1].day, wk.bars[1].label, wk.bars[1].sub, wk.bars[7].label }, { "day", 7, civil(2026, 11, 15), "S", "15", "S" }, "this week: its seven days, Sunday first")
        T.eq({ wk.bars[1].secs, wk.bars[3].secs, wk.bars[4].secs, wk.bars[5].secs }, { 30, 2880, 1500, 0 }, "... each day's time")
        T.ok(wk.bars[4].today and not wk.bars[4].future and wk.bars[5].future and not wk.bars[3].today, "... today marked, the days to come marked and empty")
        local lw = Core.periodBars(dd, P.last_week, t, first)
        T.eq({ #lw.bars, lw.bars[1].day, lw.bars[7].day, lw.bars[7].future }, { 7, civil(2026, 11, 8), civil(2026, 11, 14), false }, "last week: the seven days before")
        local mo = Core.periodBars(dd, P.month, t, first)
        T.eq({ mo.unit, #mo.bars, mo.bars[1].label, mo.bars[30].label, mo.bars[2].secs, mo.bars[18].today }, { "day", 30, "1", "30", 7200, true }, "November: all thirty days")
        T.ok(mo.bars[1].major and mo.bars[5].major and mo.bars[30].major and not mo.bars[2].major and mo.bars[19].future, "... the 1st and every fifth are the labels kept")
        local lm = Core.periodBars(dd, P.last_month, t, first)
        T.eq({ #lm.bars, lm.bars[30].secs, lm.bars[31].future }, { 31, 600, false }, "October: thirty-one days")
        local yr = Core.periodBars(dd, P.year, t, first)
        T.eq({ yr.unit, #yr.bars, yr.bars[1].label, yr.bars[1].sub, yr.bars[12].label }, { "month", 12, "Jan", "2026", "Dec" }, "the year: its twelve months")
        T.eq({ yr.bars[2].secs, yr.bars[10].secs, yr.bars[11].secs, yr.bars[11].today, yr.bars[12].future, yr.bars[1].secs },
            { 3600, 600, 1500 + 2880 + 30 + 7200, true, true, 0 }, "... each month's time; last year's reading is not in it")
        local al = Core.periodBars(dd, P.all, t, first)
        T.eq({ al.unit, #al.bars, al.bars[1].label, al.bars[1].sub, al.bars[1].secs, al.bars[2].sub, al.bars[12].today },
            { "month", 12, "Dec", "2025", 2400, "2026", true }, "all time: a bar a month from the first month read")
        local long = Core.periodBars(dd, P.all, t, civil(2023, 5, 1))
        T.eq({ long.unit, #long.bars, long.bars[1].label, long.bars[4].label, long.bars[3].secs, long.bars[4].today }, { "year", 4, "2023", "2026", 2400, true },
            "all time over more than two years: a bar a year")
        T.eq(#Core.periodBars({}, Core.periods({}, t).all, t, nil).bars, 1, "all time with nothing read: this month alone")

        local f = Core.periodFacts(dd, P.week, first)
        T.eq({ f.from, f.to, f.span, f.best.day, f.best.secs, f.avg }, { civil(2026, 11, 15), t, 4, t - 1, 2880, math.floor((1500 + 2880 + 30) / 2) },
            "this week: four days so far, its best day, its average over the days that count")
        local fa = Core.periodFacts(dd, P.all, first)
        T.eq({ fa.from, fa.span, fa.best.secs }, { first, t - first + 1, 7200 }, "all time starts at the first day read")
        local fe = Core.periodFacts({}, Core.periods({}, t).last_month, nil)
        T.eq({ fe.span, fe.best, fe.avg }, { 31, nil, 0 }, "a month with nothing read: no best day, no average")
        T.eq({ Core.periodSpan(P.all, nil) }, { t, t }, "all time with no first day is today")

        local a = Core.axisFor(119 * 60)
        T.eq({ a.unit, a.top, #a.ticks, a.ticks[2].text, a.ticks[3].min }, { "min", 120, 3, "60", 120 }, "an axis in minutes for a day's bars")
        local ah = Core.axisFor(37 * 3600)
        T.eq({ ah.unit, ah.top, ah.ticks[2].text, ah.ticks[#ah.ticks].min }, { "hr", 40 * 60, "10", 40 * 60 }, "an axis in hours once a bar holds more than ten of them")
        T.eq(Core.axisFor(0).unit, "min", "nothing read: minutes")
        T.eq({ Core.barValue(119 * 60, "min"), Core.barValue(27000, "hr"), Core.barValue(7200, "hr"), Core.barValue(37 * 3600 + 1900, "hr") }, { "119", "7.5", "2", "38" },
            "the figure over a bar, in the axis's unit")
    end

    -- Books and articles.
    T.ok(Core.isArticle("AMBOSS") and Core.isArticle(" amboss ") and Core.isArticle("N/A") and Core.isArticle("") and Core.isArticle(nil),
        "an article: AMBOSS wrote it, or nobody is named")
    T.ok(Core.isArticle("School"), "a study guide read in School is an article")
    T.ok(Core.isArticle("Radiology Objectives") and Core.isArticle(" radiology objectives "), "a Rads lesson (Radiology Objectives) is an article")
    local kk = Core.kinds({ { secs = 3900, article = false }, { secs = 2400, article = true }, { secs = 30, article = true } })
    T.eq({ kk.book_secs, kk.article_secs, kk.books, kk.articles }, { 3900, 2430, 1, 2 }, "kinds adds up books and articles apart")
    T.eq(Core.kindsTime(kk), "1h 5m books · 40m articles", "kindsTime: both")
    T.eq(Core.kindsTime(kk, true), "incl. 40m articles", "kindsTime: short")
    T.eq(Core.kindsCount(kk), "1 book · 2 articles", "kindsCount")
    T.eq(Core.kindsTime(Core.kinds({ { secs = 600, article = true } })), nil, "only articles: no split")
    T.eq(Core.kindsCount(Core.kinds({})), nil, "nothing: no count")
    T.ok(not Core.isArticle("Ben Cohen") and not Core.isArticle("Maas, Sarah J.") and not Core.isArticle("Amboss Verlag"),
        "a book names who wrote it")
    T.eq(Core.finishedText(0, 0), nil, "nothing finished: no text")
    T.eq(Core.finishedText(1, 0), "1 book finished", "one book")
    T.eq(Core.finishedText(3, 0), "3 books finished", "books only")
    T.eq(Core.finishedText(0, 1), "1 article finished", "one article")
    T.eq(Core.finishedText(0, 6), "6 articles finished", "articles only: no book is claimed")
    T.eq(Core.finishedText(1, 5), "1 book, 5 articles finished", "both")
    T.eq(Core.finishedText(1, 5, true), "1 book finished", "no room for both: the books")
    T.eq(Core.finishedText(0, 5, true), "5 articles finished", "no room and no books: the articles, never \"books\"")
    local mixed = Core.newTally(civil(2026, 11, 18))
    mixed:addFinished(civil(2026, 11, 1), 1, "A Book")
    mixed:addFinished(civil(2026, 11, 2), 2, "An Article", true)
    mixed:addFinished(civil(2026, 11, 3), 3, "Another", true)
    T.eq({ mixed:finishedCounts() }, { 1, 2 }, "the tally counts books and articles apart")

    local seq = Core.sequence(3)
    T.eq(#seq, 6, "the walk: Overview, Calendar, three pages of Books, Totals")
    T.eq({ Core.stepSequence(seq, "overview", 1, 1) }, { "calendar", 1 }, "forward from Overview")
    for _i, st in ipairs(seq) do T.ok(st.tab ~= "book", "no step of the walk is a Book tab") end
    T.eq({ Core.stepSequence(seq, "calendar", 1, 1) }, { "books", 1 }, "forward from Calendar is the first page of Books")
    T.eq({ Core.stepSequence(seq, "books", 1, 1) }, { "books", 2 }, "forward inside Books")
    T.eq({ Core.stepSequence(seq, "books", 3, 1) }, { "totals", 1 }, "forward from the last page of Books")
    T.eq({ Core.stepSequence(seq, "totals", 1, 1) }, { "overview", 1 }, "forward from Totals wraps to Overview")
    T.eq({ Core.stepSequence(seq, "overview", 1, -1) }, { "totals", 1 }, "back from Overview wraps to Totals")
    T.eq({ Core.stepSequence(seq, "totals", 1, -1) }, { "books", 3 }, "back from Totals is the last page of Books")
    T.eq({ Core.stepSequence(seq, "books", 9, 1) }, { "totals", 1 }, "a page past the end counts as the last")
    T.eq(#Core.sequence(0), 4, "Books always has a page")
end

-- The one screen's reads: loadAll, a day, a book's days ------------------------------------------------
local one
do
    local conn, path = newDb("one.sqlite3")
    one = path
    addBook(conn, 1, "Alpha")
    addBook(conn, 2, "Beta")
    addBook(conn, 3, "Tiny")
    addBook(conn, 4, "Late")
    addBook(conn, 5, "Unread")
    conn:exec("UPDATE book SET authors = 'Ann Author', highlights = 3, notes = 1 WHERE id = 1")
    conn:exec("UPDATE book SET authors = 'N/A' WHERE id = 2")
    local list = {}
    -- Alpha: today (the 18th, local) ten pages from 10:00 local, yesterday ten more from 20:00, and page 11 again today at 11:00.
    for k = 0, 9 do list[#list + 1] = { 1, 1 + k, utc(2026, 11, 18, 8, 0) + k * 61, 60, 200 } end
    for k = 0, 9 do list[#list + 1] = { 1, 11 + k, utc(2026, 11, 17, 18, 0) + k * 121, 120, 200 } end
    list[#list + 1] = { 1, 11, utc(2026, 11, 18, 9, 0), 30, 200 }
    -- Beta: five pages on the 9th when it had 100 pages, its last ten on the 10th when it had 50. Finished.
    for k = 0, 4 do list[#list + 1] = { 2, 1 + k, utc(2026, 11, 9, 10, 0) + k * 61, 60, 100 } end
    for k = 0, 9 do list[#list + 1] = { 2, 41 + k, utc(2026, 11, 10, 10, 0) + k * 91, 90, 50 } end
    -- Tiny: 30 seconds at 23:30 local today. Late: five minutes at 00:30 local today (22:30 UTC the day before).
    list[#list + 1] = { 3, 1, utc(2026, 11, 18, 21, 30), 30, 10 }
    list[#list + 1] = { 4, 3, utc(2026, 11, 17, 22, 30), 300, 30 }
    addRows(conn, list)
    conn:close()
end

do
    DB.path_override = one
    local d, kind, msg = DB.loadAll({ now = NOW, modifier = MOD })
    T.ok(d ~= nil, "loadAll reads the fixture" .. (d and "" or (" (" .. tostring(kind) .. ": " .. tostring(msg) .. ")")))
    local today = civil(2026, 11, 18)
    T.eq({ d.today, d.now }, { today, NOW }, "today and now")
    T.eq({ d.tally:weekSeconds(), d.tally:streak() }, { 2160, 2 }, "the tally comes with it")
    T.eq({ d.days[today].secs, d.days[today].pages }, { 960, 13 }, "today: four reads of three books, each book's pages counted once")
    T.eq({ d.days[today - 1].secs, d.days[today - 1].pages }, { 1200, 10 }, "yesterday")
    T.eq({ d.days[civil(2026, 11, 10)].secs, d.days[civil(2026, 11, 9)].pages }, { 900, 5 }, "the 10th and the 9th")
    local n = 0
    for _day in pairs(d.days) do n = n + 1 end
    T.eq(n, 4, "four days with reading")
    local P = Core.periods(d.days, d.today)
    T.eq({ P.all.secs, P.all.pages, P.all.days, P.week.secs, P.last_week.secs }, { 3360, 38, 4, 2160, 1200 }, "periods from the database")

    T.eq(#d.books, 4, "four books with reading time (the unread one is left out)")
    T.eq({ d.books[1].title, d.books[2].title, d.books[3].title, d.books[4].title }, { "Tiny", "Alpha", "Late", "Beta" }, "the one read last first")
    local alpha, beta, tiny, late = d.books[2], d.books[4], d.books[1], d.books[3]
    T.eq({ alpha.secs, alpha.read_pages, alpha.page, alpha.total }, { 1830, 20, 11, 200 }, "Alpha: its time, its distinct pages, and the place read last")
    T.ok(math.abs(alpha.covered - 0.1) < 1e-9 and math.abs(alpha.progress - 0.055) < 1e-9, "Alpha covers a tenth of the book and stands at 5.5%")
    T.eq({ alpha.first, alpha.last, alpha.finished, alpha.authors, alpha.highlights, alpha.notes }, { today - 1, today, nil, "Ann Author", 3, 1 },
        "Alpha: started yesterday, read today, not finished")
    T.ok(math.abs(Core.bookPace(alpha).left - 17294) <= 1, "Alpha: about 4 hr 48 min left at its own pace")
    T.eq({ beta.secs, beta.read_pages, beta.progress, beta.finished, beta.authors }, { 1200, 15, 1, civil(2026, 11, 10), nil },
        "Beta: finished on the 10th; an author of N/A is no author")
    T.ok(math.abs(beta.covered - 0.25) < 1e-9, "Beta: pages read under two page counts each count for their share (5/100 + 10/50)")
    T.eq({ tiny.secs, late.secs, late.first, late.last }, { 30, 300, today, today }, "a read after midnight local time belongs to that day")
    T.eq({ d.hours[0], d.hours[10], d.hours[11], d.hours[12], d.hours[20], d.hours[23], d.hours[9] }, { 300, 600, 30, 1200, 1200, 30, nil },
        "the hours of the day, local time")

    local det = DB.dayDetail(today, { now = NOW, modifier = MOD })
    T.eq({ det.secs, det.pages, #det.books }, { 960, 13, 3 }, "a day: its time, its pages, its books")
    T.eq({ det.books[1].title, det.books[2].title, det.books[3].title }, { "Alpha", "Late", "Tiny" }, "the one read longest on top, not the one read first")
    T.eq({ det.books[1].secs, det.books[2].secs, det.books[3].secs }, { 630, 300, 30 }, "... each with its time that day")
    T.eq({ det.books[2].from, det.books[2].to, det.books[1].from, det.books[1].to, det.books[3].from }, { 30, 35, 600, 660, 1410 },
        "from and to, in minutes after local midnight")
    T.eq({ det.books[1].secs, det.books[1].pages, det.books[1].article }, { 630, 11, false }, "Alpha that day (not an article)")
    T.eq({ det.hours[0], det.hours[10], det.hours[11], det.hours[23], det.hours[20] }, { 300, 600, 30, 30, nil }, "that day's hours")
    local beta_day = DB.dayDetail(civil(2026, 11, 9), { now = NOW, modifier = MOD })
    T.eq({ #beta_day.books, beta_day.books[1].title, beta_day.books[1].article }, { 1, "Beta", true }, "Beta (author N/A) is marked an article in dayDetail")
    local y = DB.dayDetail(today - 1, { now = NOW, modifier = MOD })
    T.eq({ y.secs, #y.books, y.books[1].title, y.books[1].from, y.hours[20] }, { 1200, 1, "Alpha", 1200, 1200 }, "yesterday holds only what was read then")
    local e = DB.dayDetail(today - 3, { now = NOW, modifier = MOD })
    T.eq({ e.secs, e.pages, #e.books }, { 0, 0, 0 }, "a day with no reading is empty, not an error")

    -- A run of days (a period's page).
    local two = DB.rangeDetail(today - 1, today, { now = NOW, modifier = MOD })
    T.eq({ #two.books, two.books[1].title, two.books[1].secs, two.books[1].days, two.books[2].title, two.books[3].title },
        { 3, "Alpha", 1830, 2, "Late", "Tiny" }, "two days: the one read longest first, with the days it was read on")
    T.eq({ two.books[1].pages, two.books[1].article, two.books[2].secs, two.books[3].secs }, { 20, false, 300, 30 }, "... its distinct pages, and a book is no article")
    T.eq({ two.hours[0], two.hours[10], two.hours[20], two.hours[23], two.hours[12] }, { 300, 600, 1200, 30, nil }, "... and the hours both days fell in")
    local one_day = DB.rangeDetail(today, today, { now = NOW, modifier = MOD })
    T.eq({ #one_day.books, one_day.books[1].title, one_day.books[1].secs, one_day.books[1].days }, { 3, "Alpha", 630, 1 }, "a run of one day is that day")
    local older = DB.rangeDetail(civil(2026, 11, 9), civil(2026, 11, 10), { now = NOW, modifier = MOD })
    T.eq({ #older.books, older.books[1].title, older.books[1].secs, older.books[1].days, older.books[1].article }, { 1, "Beta", 1200, 2, true },
        "the 9th and 10th: Beta alone, and with no author it is an article")
    local whole = DB.rangeDetail(civil(2026, 1, 1), today, { now = NOW, modifier = MOD })
    local whole_secs = 0
    for _i, b in ipairs(whole.books) do whole_secs = whole_secs + b.secs end
    T.eq({ #whole.books, whole_secs }, { 4, 3360 }, "the year so far adds up to all four days")
    local none = DB.rangeDetail(civil(2026, 3, 1), civil(2026, 3, 31), { now = NOW, modifier = MOD })
    T.ok(#none.books == 0 and next(none.hours) == nil, "a month with nothing read is empty, not an error")
    local west = DB.rangeDetail(today, today, { now = NOW, modifier = "-5 hours" })
    local west_secs = 0
    for _i, b in ipairs(west.books) do west_secs = west_secs + b.secs end
    T.eq(west_secs, 660, "UTC-5: the day holds what the calendar says it holds there")

    local bd, counted = DB.bookDays(1, { now = NOW, modifier = MOD })
    T.eq({ bd[today].secs, bd[today].pages, bd[today - 1].secs, counted }, { 630, 11, 1200, 2 }, "a book's days")
    local td, tcounted = DB.bookDays(3, { now = NOW, modifier = MOD })
    T.eq({ td[today].secs, tcounted }, { 30, 0 }, "a day under a minute is there but does not count")
    local nd, ncounted = DB.bookDays(999, { now = NOW, modifier = MOD })
    T.ok(next(nd) == nil and ncounted == 0, "a book that is not there has no days")
    local sd = DB.bookDays("1; DROP TABLE book", { now = NOW, modifier = MOD })
    T.ok(sd ~= nil and next(sd) == nil and DB.loadAll({ now = NOW, modifier = MOD }) ~= nil, "an id that is not a number reads nothing and harms nothing")

    -- In another time zone the same rows fall on other days.
    local w = DB.loadAll({ now = NOW, modifier = "-5 hours" })
    T.eq({ w.days[today].secs, w.days[today - 1].secs }, { 660, 1500 }, "UTC-5: the read just after midnight falls on the day before, the late one stays")

    DB.path_override = tmp .. "/does-not-exist.sqlite3"
    local m1, k1 = DB.loadAll({ now = NOW, modifier = MOD })
    local m2, k2 = DB.dayDetail(today, { now = NOW, modifier = MOD })
    local m3, k3 = DB.bookDays(1, { now = NOW, modifier = MOD })
    local m4, k4 = DB.rangeDetail(today - 6, today, { now = NOW, modifier = MOD })
    T.ok(m1 == nil and k1 == "missing" and m2 == nil and k2 == "missing" and m3 == nil and k3 == "missing" and m4 == nil and k4 == "missing",
        "no database: every read says missing")
    DB.path_override = tmp .. "/junk.sqlite3"
    local j1, jk1 = DB.loadAll({ now = NOW, modifier = MOD })
    local j2, jk2 = DB.dayDetail(today, { now = NOW, modifier = MOD })
    T.ok(j1 == nil and jk1 == "unreadable" and j2 == nil and jk2 == "unreadable", "a file that is not a database: unreadable")
    DB.path_override = one
    local c1, ck1 = DB.loadAll({ now = 1000, modifier = MOD })
    T.ok(c1 == nil and ck1 == "no_date", "an unset clock: no date")
end

do
    -- Speed of the whole read on the big database made above (three years, 150k rows).
    DB.path_override = tmp .. "/big.sqlite3"
    local t0 = os.clock()
    local d = DB.loadAll({ now = NOW, modifier = MOD })
    local dt = os.clock() - t0
    print(string.format("TIME loadAll of 150000 rows: %.3fs CPU", dt))
    T.ok(d ~= nil and #d.books == 1 and d.books[1].read_pages == 400, "big database: loadAll reads it")
    T.ok(dt < 2.5, string.format("big database: the whole read takes under 2.5 s of CPU (%.2f s)", dt))
    t0 = os.clock()
    local det = DB.dayDetail(d.today - 100, { now = NOW, modifier = MOD }) -- its rows end 54 days before now
    local dt2 = os.clock() - t0
    print(string.format("TIME dayDetail on 150000 rows: %.3fs CPU", dt2))
    T.ok(det ~= nil and det.secs > 0 and dt2 < 0.2, string.format("big database: a day is read through the index (%.3f s)", dt2))
    t0 = os.clock()
    local wk = DB.rangeDetail(d.today - 106, d.today - 100, { now = NOW, modifier = MOD })
    local dt3 = os.clock() - t0
    t0 = os.clock()
    local all = DB.rangeDetail(d.today - 1200, d.today, { now = NOW, modifier = MOD })
    local dt4 = os.clock() - t0
    print(string.format("TIME rangeDetail on 150000 rows: a week %.3fs, all of it %.3fs CPU", dt3, dt4))
    T.ok(wk ~= nil and #wk.books == 1 and dt3 < 0.3, string.format("big database: a week is read through the index (%.3f s)", dt3))
    T.ok(all ~= nil and #all.books == 1 and all.books[1].pages == 400 and dt4 < 2.5, string.format("big database: all time takes under 2.5 s of CPU (%.2f s)", dt4))
end

-- Approx duration, tiny duration, best week, time-of-day, weekday profile, and bookBars -------------
do
    T.eq({ Core.approxDurationText(0), Core.approxDurationText(45 * 60), Core.approxDurationText(119 * 60),
           Core.approxDurationText(123 * 60), Core.approxDurationText((4 * 60 + 48) * 60),
           Core.approxDurationText((8 * 60 + 22) * 60), Core.approxDurationText((14 * 60 + 20) * 60),
           Core.approxDurationText((23 * 60 + 2) * 60), Core.approxDurationText((23 * 60 + 40) * 60) },
        { "0 min", "45 min", "1 hr 59 min", "2 hr 5 min", "4 hr 50 min", "8 hr 15 min", "14 hr 30 min", "23 hr", "24 hr" },
        "approxDurationText rounds multi-hour estimates cleanly")
    T.eq({ Core.tinyDuration(0), Core.tinyDuration(30), Core.tinyDuration(59), Core.tinyDuration(60), Core.tinyDuration(3900) },
        { "0m", "30s", "59s", "1m", "1h 5m" }, "tinyDuration shows seconds below one minute")
    T.eq(Core.truncateText("Short", 10), "Short", "truncateText leaves short strings")
    T.eq(Core.truncateText("A very long author name", 12), "A very lo...", "truncateText trims long strings")
    local cyr = "\u{0412}\u{043e}\u{0439}\u{043d}\u{0430} \u{0438} \u{043c}\u{0438}\u{0440}"
    T.ok(Core.truncateText(cyr, 10):sub(-3) == "...", "truncateText is UTF-8 safe")

    local t = civil(2026, 11, 18) -- Wednesday
    -- Two equal calendar weeks (Nov 1-7 and Nov 8-14, 1800s each) and a smaller current week (600s).
    local wdays = {
        [civil(2026, 11, 2)] = { secs = 1000, pages = 10 }, [civil(2026, 11, 4)] = { secs = 800, pages = 8 },
        [civil(2026, 11, 8)] = { secs = 900, pages = 9 }, [civil(2026, 11, 14)] = { secs = 900, pages = 9 },
        [t] = { secs = 600, pages = 6 },
    }
    local rw = Core.records(wdays, t)
    T.eq({ rw.best_week.from, rw.best_week.to, rw.best_week.secs }, { civil(2026, 11, 8), civil(2026, 11, 14), 1800 },
        "best_week picks the highest Sunday-Saturday week, later on a tie")
    T.eq(Core.records({}, t).best_week, nil, "best_week is nil with no reading")

    T.eq({ Core.hourSlotText(8, false), Core.hourSlotText(23, false), Core.hourSlotText(8, true), Core.hourSlotText(11, true), Core.hourSlotText(23, true) },
        { "8:00\u{2013}9:00", "23:00\u{2013}0:00", "8\u{2013}9 AM", "11 AM\u{2013}12 PM", "11 PM\u{2013}12 AM" },
        "hourSlotText formats 24h and 12h slots")
    T.eq(Core.timeOfDaySummary({}, false), nil, "timeOfDaySummary of empty hours is nil")
    T.eq(Core.timeOfDaySummary({ [8] = 1800, [9] = 600 }, false), "Morning 100% \u{00b7} peak 8:00\u{2013}9:00", "single-bucket summary")
    T.eq(Core.timeOfDaySummary({ [21] = 2000, [8] = 1000 }, true), "Evening 67% \u{00b7} Morning 33% \u{00b7} peak 9\u{2013}10 PM", "multi-bucket 12h summary")

    local wp = Core.weekdayProfile(wdays, t)
    -- Weekdays: Mon 1000 + Wed 800 + Wed 600 = 2400; Weekend: Sun 900 + Sat 900 = 1800; total = 4200 (57% / 43%).
    T.eq({ wp.total_secs, wp.weekday_pct, wp.weekend_pct, wp.peak_weekday }, { 4200, 57, 43, 3 }, "weekdayProfile aggregates by weekday")
    T.eq(Core.weekdaySummary(wp), "Weekdays 57% \u{00b7} Weekends 43% \u{00b7} most on Wednesday", "weekdaySummary")
    T.eq(Core.weekdaySummary(Core.weekdayProfile({}, t)), nil, "weekdaySummary is nil when empty")

    local empty_bb = Core.bookBars({})
    T.ok(#empty_bb.bars == 0 and empty_bb.from == nil, "bookBars of nothing is empty")
    local one_bb = Core.bookBars({ [civil(2026, 10, 2)] = { secs = 2400, pages = 9 }, [civil(2026, 11, 17)] = { secs = 0, pages = 1 } })
    T.eq({ one_bb.unit, #one_bb.bars, one_bb.from, one_bb.to, one_bb.bars[7].day, one_bb.bars[7].secs },
        { "day", 7, civil(2026, 10, 2), civil(2026, 10, 2), civil(2026, 10, 2), 2400 },
        "bookBars ignores 0-second days and pads a 1-day read to 7 days ending on that day")
    local med_bb = Core.bookBars({ [civil(2026, 10, 1)] = { secs = 600 }, [civil(2026, 10, 20)] = { secs = 1200 } })
    T.eq({ med_bb.unit, #med_bb.bars, med_bb.bars[1].day, med_bb.bars[20].day },
        { "day", 20, civil(2026, 10, 1), civil(2026, 10, 20) }, "bookBars: 20-day span as daily bars")
    local mo_bb = Core.bookBars({ [civil(2026, 3, 5)] = { secs = 600 }, [civil(2026, 6, 10)] = { secs = 1200 } })
    T.eq({ mo_bb.unit, #mo_bb.bars, mo_bb.bars[1].label, mo_bb.bars[4].label },
        { "month", 4, "Mar", "Jun" }, "bookBars: multi-month span as monthly bars")
    local yr_bb = Core.bookBars({ [civil(2023, 1, 5)] = { secs = 600 }, [civil(2026, 6, 10)] = { secs = 1200 } })
    T.eq({ yr_bb.unit, #yr_bb.bars, yr_bb.bars[1].label, yr_bb.bars[4].label },
        { "year", 4, "2023", "2026" }, "bookBars: >24-month span as yearly bars")
end

DB.path_override = nil
os.execute("rm -rf '" .. tmp .. "'")
T.done()