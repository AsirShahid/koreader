-- UI test for Reading Stats in headless KOReader, on fixture statistics databases.
--   KO_DISPLAY=:119 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/readingstats_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/readingstats/core")
local DB = require("shelf/items/readingstats/db")
local SQ3 = require("lua-ljsqlite3/init")

local DIR = (os.getenv("KO_HOME") or "/tmp") .. "/rstats_fixtures"
os.execute("rm -rf '" .. DIR .. "'; mkdir -p '" .. DIR .. "'")
local civil = Core.daysFromCivil
local function utc(y, m, d, hh, mi) return civil(y, m, d) * 86400 + (hh or 0) * 3600 + (mi or 0) * 60 end
local NOW = utc(2026, 11, 18, 14, 0)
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

local function makeDb(name, books, minutes_by_days_ago, finished)
    local path = DIR .. "/" .. name
    local conn = SQ3.open(path)
    for _i, sql in ipairs(SCHEMA) do conn:exec(sql) end
    local st = conn:prepare("INSERT INTO book (id, title, authors, pages, md5) VALUES (?, ?, 'A', 400, ?)")
    for id, title in ipairs(books) do st:reset():bind(id, title, "md5-" .. id):step() end
    st:close()
    local ins = conn:prepare("INSERT INTO page_stat_data (id_book, page, start_time, duration, total_pages) VALUES (?, ?, ?, ?, 400)")
    local page = 1
    for ago, minutes in pairs(minutes_by_days_ago) do
        local day_start = utc(2026, 11, 18) - ago * 86400
        local left = minutes * 60
        local k = 0
        while left > 0 do
            local d = math.min(left, 300)
            ins:reset():bind(1, page, day_start + 8 * 3600 + k * 400, d):step()
            page = page + 1
            k = k + 1
            left = left - d
        end
    end
    for _i, f in ipairs(finished) do
        ins:reset():bind(f[1], 400, f[2], 0):step()
    end
    ins:close()
    conn:close()
    return path
end

local TITLES = {
    "Dune", "Moby-Dick; or, The Whale", "The Secret History", "A Very Long Title Indeed: The Complete and Unabridged History of Everything That Happened in a Small Village During One Rather Cold Winter",
    "\u{0412}\u{043e}\u{0439}\u{043d}\u{0430} \u{0438} \u{043c}\u{0438}\u{0440}", "Piranesi", "The Left Hand of Darkness", "Pride and Prejudice",
    "Thinking, Fast and Slow", "Gödel, Escher, Bach: an Eternal Golden Braid", "Middlemarch", "The Dispossessed", "Kitchen Confidential", "Ulysses", "Last Year's Book",
}
local FINISHED = {}
local days = { { 11, 17 }, { 11, 9 }, { 10, 30 }, { 10, 2 }, { 9, 14 }, { 8, 21 }, { 7, 4 }, { 6, 1 }, { 5, 5 }, { 4, 12 }, { 3, 3 }, { 2, 14 }, { 1, 2 } }
for i, md in ipairs(days) do FINISHED[#FINISHED + 1] = { i, utc(2026, md[1], md[2], 10, 0) } end
FINISHED[#FINISHED + 1] = { 15, utc(2025, 12, 30, 10, 0) } -- last year: not listed
local MINUTES = { [0] = 25, [1] = 48, [2] = 12, [3] = 95, [4] = 130, [6] = 60, [7] = 33, [8] = 5, [9] = 70, [10] = 22, [12] = 41, [13] = 17 }
local FULL = makeDb("full.sqlite3", TITLES, MINUTES, FINISHED)
local FEW = makeDb("few.sqlite3", TITLES, { [0] = 7, [1] = 3, [2] = 40 }, { { 1, utc(2026, 11, 1, 10, 0) }, { 2, utc(2026, 11, 10, 10, 0) } })
local OLD = makeDb("old.sqlite3", TITLES, { [1100] = 30 }, {})
local EMPTY = makeDb("empty.sqlite3", TITLES, {}, {})
local JUNK = DIR .. "/junk.sqlite3"
local f = io.open(JUNK, "wb") f:write(string.rep("not a database ", 100)) f:close()

DB.path_override = FULL

local S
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
        H.check("screen opened with data", S and S.item_id == "readingstats" and S.tally ~= nil)
        local t = S.tally
        H.check("week total is 3 hours (180 min)", t:weekSeconds() == 180 * 60, t:weekSeconds())
        H.check("streak is 5 days", t:streak() == 5, t:streak())
        local cells = t:chart()
        local ok = true
        for i, c in ipairs(cells) do
            local ago = 14 - i
            if c.seconds ~= (MINUTES[ago] or 0) * 60 then ok = false end
        end
        H.check("every chart cell matches the fixture", ok)
        H.check("13 books finished this year (last year's excluded)", #t:books() == 13, #t:books())
        H.check("newest finished book first", t:books()[1].title == "Dune" and t:books()[1].day == civil(2026, 11, 17))
        H.shot("rs-01-main")
    end },
    { 0.5, function()
        local w, h = S:bodySize()
        local L = S:mainLayout(w, h)
        H.check("not every book fits, so the last row is a door", L.door and L.rows >= 2 and L.rows < 13, tostring(L.rows))
        local d = L.door_rect
        H.tapBody(d.x + d.w / 2, d.y + d.h / 2)
        H.check("tapping the door opens the book list", S.view == "books" and S.books_page == 1)
        H.check("status shows the page", tostring(S.status):find("Page 1 of 2") ~= nil, S.status)
        H.shot("rs-02-books-page1")
    end },
    { 0.8, function()
        H.press("Next")
        H.check("Next goes to page 2", S.books_page == 2)
        H.shot("rs-03-books-page2")
        H.press("Previous")
        H.check("Previous goes back", S.books_page == 1)
        H.key("LPgFwd")
        H.check("page button turns the page", S.books_page == 2)
        S:onBodySwipe("east")
        H.check("swipe turns back", S.books_page == 1)
        H.key("LPgBack")
        H.check("nothing wraps before page 1", S.books_page == 1)
    end },
    { 0.5, function()
        H.key("Back")
    end },
    { 0.8, function()
        H.check("Back from the list returns to the main screen", S.view == "main" and H.top() == S)
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("rs-04-menu")
        H.closeDialogs()
        -- a few books: no door
        DB.path_override = FEW
        S:reload()
        S:applyChrome()
        local w, h = S:bodySize()
        local L = S:mainLayout(w, h)
        H.check("few books: no door, all rows shown", not L.door and L.rows == 2 and #S.tally:books() == 2)
        H.check("few books: week total 50 min", S.tally:weekSeconds() == 50 * 60)
        H.shot("rs-05-few-books")
    end },
    { 0.8, function()
        DB.path_override = OLD
        S:reload(); S:applyChrome()
        H.check("old data only: no session in the window", S.tally and not S.tally:anySession() and #S.tally:books() == 0)
        H.shot("rs-06-nothing-recent")
    end },
    { 0.8, function()
        DB.path_override = DIR .. "/missing.sqlite3"
        S:reload(); S:applyChrome()
        H.check("missing database shows a clear message", S.tally == nil and S.err_kind == "missing")
        H.shot("rs-07-missing")
    end },
    { 0.8, function()
        DB.path_override = EMPTY
        S:reload(); S:applyChrome()
        H.check("empty database says no stats yet", S.tally == nil and S.err_kind == "empty")
        DB.path_override = JUNK
        S:reload(); S:applyChrome()
        H.check("unreadable database says so", S.tally == nil and S.err_kind == "unreadable")
        H.shot("rs-08-unreadable")
        DB.path_override = FULL
        DB.now_override = 1000
        S:reload(); S:applyChrome()
        H.check("unset clock says no date yet", S.tally == nil and S.err_kind == "no_date")
        H.shot("rs-09-no-date")
        DB.now_override = NOW
    end },
    { 0.8, function()
        S:close()
    end },
    { 0.8, function()
        S = H.open("readingstats")
        H.check("reopened screen reads the database again", S.tally ~= nil and S.tally:weekSeconds() == 180 * 60 and S.tally:streak() == 5)
        H.shot("rs-10-reopened")
        H.key("Back")
    end },
    { 0.8, function()
        H.check("Back on the main screen leaves the app", H.top() ~= S)
        os.execute("rm -rf '" .. DIR .. "'")
    end },
})
