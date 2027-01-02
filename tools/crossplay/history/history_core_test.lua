-- crossplay_history.lua and crossplay_kobosetup.lua without KOReader's screen. See run_test.sh.
local pass, fail = 0, 0
local function check(what, ok, extra)
    if ok then pass = pass + 1 else fail = fail + 1 end
    print((ok and "ok   " or "FAIL ") .. what .. ((not ok and extra ~= nil) and (" -- " .. tostring(extra)) or ""))
end
package.loaded["logger"] = { info = function() end, warn = function(...) print("WARN", ...) end, dbg = function() end }
local TMP = os.getenv("HISTORY_TMP")
local SQ3 = require("lua-ljsqlite3/init")
local History = require("crossplay_history")
local X4Stats = require("crossplay_x4stats")

local SCHEMA = [[
CREATE TABLE book (id integer PRIMARY KEY autoincrement, title text, authors text, notes integer, last_open integer,
    highlights integer, pages integer, series text, language text, md5 text, total_read_time integer, total_read_pages integer);
CREATE TABLE page_stat_data (id_book integer, page integer NOT NULL DEFAULT 0, start_time integer NOT NULL DEFAULT 0,
    duration integer NOT NULL DEFAULT 0, total_pages integer NOT NULL DEFAULT 0, UNIQUE (id_book, page, start_time),
    FOREIGN KEY(id_book) REFERENCES book(id));
CREATE TABLE numbers (number INTEGER PRIMARY KEY);
WITH RECURSIVE counter AS (SELECT 1 as N UNION ALL SELECT N + 1 FROM counter WHERE N < 1000)
    INSERT INTO numbers SELECT N AS number FROM counter;
CREATE VIEW page_stat AS SELECT id_book, first_page + idx - 1 AS page, start_time,
    duration / (last_page - first_page + 1) AS duration FROM (SELECT id_book, page, total_pages, pages, start_time, duration,
    ((page - 1) * pages) / total_pages + 1 AS first_page,
    max(((page - 1) * pages) / total_pages + 1, (page * pages) / total_pages) AS last_page, idx
    FROM page_stat_data JOIN book ON book.id = id_book
    JOIN (SELECT number as idx FROM numbers) AS N ON idx <= (last_page - first_page + 1));
]]
local n = 0
local function db()
    n = n + 1
    local path = TMP .. "/s" .. n .. ".sqlite3"
    local conn = SQ3.open(path)
    conn:exec(SCHEMA)
    return conn, path
end
local function one(conn, q) return tonumber(conn:rowexec(q)) end
local A, A2, B, C = ("a"):rep(32), ("1"):rep(32), ("b"):rep(32), ("c"):rep(32)
local T = 1798000000
local function feed()
    return History.books({ version = 1, books = {
        { path = "x/A.epub", md5 = A, keys = { A, A2 }, title = "Server A", author = "Au", last = T + 500, pct = 0.4,
            pages = { { 10, 100, T, 30 }, { 11, 100, T + 30, 40 }, { 12, 100, T + 70, 50 } } },
        { md5 = B, title = "News", author = "N/A", last = T + 900, pages = { { 1, 1, T + 800, 60 } } },
        { path = "x/C.epub", md5 = C, title = "Only a place", last = T + 100, pct = 0.2, pages = {} },
        { path = "x/bad.epub", md5 = "nope", last = 5, pages = { { 1, 1, T, 5 } } },
    } })
end

-- Paths ------------------------------------------------------------------------------------------------------
check("a path stays inside the books folder", History.localPath("/b/", "x/A.epub") == "/b/x/A.epub")
for _i, bad in ipairs({ "/etc/passwd", "../x.epub", "a/../../x", "", "a/./b" }) do
    check("refused: '" .. bad .. "'", History.localPath("/b", bad) == nil)
end
check("a book without an MD5 is left out", #feed() == 3)

-- A reader that has read nothing -----------------------------------------------------------------------------
local conn = db()
local identify = function(b) return b.md5 == A and { md5 = A2, title = "Local A", authors = "Local Au" } or nil end
local backups = 0
local r, known = History.merge(conn, feed(), { identify = identify, before_change = function() backups = backups + 1 end })
check("rows come in", r.rows == 4 and r.books == 2 and r.new_books == 2, r.rows)
check("seconds", r.seconds == 180, r.seconds)
check("one copy is made before the first change", backups == 1, backups)
check("named as this reader names it, under this file's MD5",
    one(conn, "SELECT count(*) FROM book WHERE title = 'Local A' AND authors = 'Local Au' AND md5 = '" .. A2 .. "';") == 1)
check("a book with no file here keeps the server's name", one(conn, "SELECT count(*) FROM book WHERE title = 'News' AND md5 = '" .. B .. "';") == 1)
check("totals counted", one(conn, "SELECT total_read_time FROM book WHERE title = 'Local A';") == 120
    and one(conn, "SELECT total_read_pages FROM book WHERE title = 'Local A';") == 3)
check("last opened", one(conn, "SELECT last_open FROM book WHERE title = 'Local A';") == T + 500)

-- Again: nothing new -----------------------------------------------------------------------------------------
backups = 0
r = History.merge(conn, feed(), { identify = identify, before_change = function() backups = backups + 1 end })
check("a second time adds nothing", r.rows == 0 and r.books == 0 and backups == 0, r.rows)

-- The way up leaves out what came down -----------------------------------------------------------------------
conn:exec("INSERT INTO page_stat_data VALUES ((SELECT id FROM book WHERE title = 'Local A'), 13, " .. (T + 2000) .. ", 25, 100);")
local up = X4Stats.pushRows(conn, 0, nil, T + 9999, known)
check("only this reader's own page goes up", #up == 1 and #up[1].pages == 1 and up[1].pages[1].page == 13, #up)
check("without the list everything would go up", #(X4Stats.pushRows(conn, 0, nil, T + 9999)) == 2)
conn:close()

-- A reader that read some of it itself -----------------------------------------------------------------------
conn = db()
conn:exec("INSERT INTO book VALUES (NULL, 'Mine', 'Me', 2, " .. (T + 9000) .. ", 7, 200, 'S', 'en', '" .. A .. "', 30, 1);")
conn:exec("INSERT INTO page_stat_data VALUES (1, 10, " .. T .. ", 30, 100);")
r = History.merge(conn, feed(), { identify = function() return nil end })
check("its own row is not doubled", r.new_books == 1 and one(conn, "SELECT count(*) FROM page_stat_data WHERE id_book = 1;") == 3)
check("a later last open stays", one(conn, "SELECT last_open FROM book WHERE id = 1;") == T + 9000)
check("name, notes and highlights stay", one(conn, "SELECT count(*) FROM book WHERE title = 'Mine' AND notes = 2 AND highlights = 7 AND pages = 200;") == 1)
check("time is whole after the page counts differ", one(conn, "SELECT total_read_time FROM book WHERE id = 1;") == 120)
conn:close()

-- A failure in the middle leaves the book as it was ---------------------------------------------------------
conn = db()
conn:prepare("CREATE TRIGGER t BEFORE INSERT ON page_stat_data WHEN NEW.page = 12 BEGIN SELECT RAISE(ABORT, 'full'); END;"):step() -- (exec cuts at each semicolon)
local ok = pcall(History.merge, conn, feed(), {})
check("an error is told and nothing half done stays", not ok and one(conn, "SELECT count(*) FROM page_stat_data;") == 0
    and one(conn, "SELECT count(*) FROM book;") == 0)
conn:close()

-- The Kobo's shelves ----------------------------------------------------------------------------------------
G_reader_settings = { readSetting = function() end }
package.loaded["crossplay_device"] = { has = function() return true end }
package.loaded["util"] = package.loaded["util"] or { tableDeepCopy = function(t)
    local function cp(v) if type(v) ~= "table" then return v end local o = {} for k, x in pairs(v) do o[k] = cp(x) end return o end
    return cp(t) end }
local Setup = require("crossplay_kobosetup")
local AD = "/mnt/onboard/Books/AMBOSS"
local function tab(id, kind, extra)
    local t = { id = id, label = id, source = { kind = kind }, filter = { folders = { exclude = { [AD] = true } } }, enabled = true }
    for k, v in pairs(extra or {}) do t[k] = v end
    return t
end
local tabs = { tab("all", "library", { view_mode = "spines", label = "Home" }), tab("recent", "recent", { view_mode = "list", label = "Recent" }),
    tab("series", "series", { group_display = "collage", label = "Series" }), tab("genres", "genres", { label = "Genres" }),
    { id = "amboss", label = "AMBOSS", source = { kind = "amboss" }, filter = {}, view_mode = "auto", list_rows = 5 } }
check("four shelves set", Setup.shelves(tabs, AD) == 4)
local ShelfLog = require("crossplay_shelflog")
local lines = ShelfLog.lines(tabs, AD)
-- The Verta's own lines (its log, Dec 30 10:25:21), with this reader's folder.
local want = {
    'CrossPlay SHELF 1/5 "Home": source library; covers; sort author_surname, series_name, series_index; filters leaves out ' .. AD .. '; AMBOSS left out',
    'CrossPlay SHELF 2/5 "Recent": source recent; covers, rows 2, series boxes, tiles stack; sort last_opened desc; filters none; AMBOSS shown',
    'CrossPlay SHELF 3/5 "Series": source series; covers, tiles collage; sort last_opened desc, series_index; filters leaves out /mnt/onboard/Books/AMBOSS; AMBOSS left out', -- since Jan 1, his word
    'CrossPlay SHELF 4/5 "Genres": source genres; covers, tiles ribbon; sort book_count desc; filters leaves out ' .. AD .. '; AMBOSS left out',
}
for i, w in ipairs(want) do check("shelf " .. i .. " reads as on the Verta", lines[i] == w, lines[i]) end
check("the AMBOSS shelf is left alone", tabs[5].view_mode == "auto" and tabs[5].list_rows == 5)

print(string.format("HISTORY %s: %d checks, %d failed", fail == 0 and "PASS" or "FAIL", pass + fail, fail))
os.exit(fail == 0 and 0 or 1)
