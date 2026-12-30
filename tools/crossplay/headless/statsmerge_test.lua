-- One book, one statistics entry after its file is replaced (crossplay_statsmerge.lua). Run by
-- tools/crossplay/statsmerge/run_e2e.sh, which starts KOReader twice on one KO_HOME (STATSMERGE_PHASE open, sweep).
-- Checks marked "[merge]" are the ones the merge itself makes true; STATSMERGE_MUTANT=1 switches the merge off and
-- the script expects exactly those to fail.
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
local ReaderUI = require("apps/reader/readerui")
local FM = require("apps/filemanager/filemanager")
local DocSettings = require("docsettings")
local Event = require("ui/event")
local Key = require("device/key")
local SQ3 = require("lua-ljsqlite3/init")
local util = require("util")
local StatsMerge = require("crossplay_statsmerge")

local PHASE = os.getenv("STATSMERGE_PHASE") or "open"
local MUTANT = os.getenv("STATSMERGE_MUTANT") == "1"
local SHOTS = os.getenv("KO_SHOTS") or "/tmp"
local DB_PATH = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
local BOOK = FM.instance.root_path .. "/Philipp Dettmer/Immune.epub"
local OLD_TITLE = "Immune : A Journey into the Mysterious System That Keeps You Alive (9780593241332)"
local NEW_TITLE = "Immune: A Journey into the Mysterious System That Keeps You Alive"
-- The split the Verta holds now (fac574a8... on crosspoint-sync), and a pair that is two files with one title.
local SPLIT_MD5 = "fac574a882bdda14e92ce4af3ed4ae43"
local PAIR_A, PAIR_B = "0123456789abcdef0123456789abcdef", "fedcba9876543210fedcba9876543210"

if MUTANT then
    StatsMerge.afterOpen = function() return nil end
    StatsMerge.sweep = function() StatsMerge.last = { ok = true, merged = {}, mutant = true } return StatsMerge.last end
end

local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    io.stderr:write(string.format("CHECK %-72s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function finish()
    -- "checks; failed": the release gate counts the script's one total line, not each start's.
    io.stderr:write(string.format("STATSMERGE %s %s (%d checks; %d failed)\n", PHASE, failed == 0 and "PASS" or "FAIL", checks, failed))
    UIManager:unsetRunForeverMode()
    UIManager:quit()
end

local function all(sql, ...)
    local conn = SQ3.open(DB_PATH)
    local stmt = conn:prepare(sql)
    stmt:reset()
    if select("#", ...) > 0 then stmt:bind(...) end
    local out = {}
    for row in stmt:rows() do
        local r = {}
        for i = 1, #row do r[i] = type(row[i]) == "cdata" and tonumber(row[i]) or row[i] end
        out[#out + 1] = r
    end
    stmt:close()
    conn:close()
    return out
end
local function one(sql, ...) local r = all(sql, ...)[1] return r and r[1] end
local function exec(sql)
    local conn = SQ3.open(DB_PATH)
    conn:exec(sql)
    conn:close()
end
local function copy(src, dst)
    local i = assert(io.open(src, "rb"))
    local data = i:read("*a")
    i:close()
    local o = assert(io.open(dst, "wb"))
    o:write(data)
    o:close()
end
-- Reading on Dec 17 under the old entry: 42 rows, 15 minutes, 686 pages a book at this font (as on the Verta).
local function seedRows(id, first_ts, n, total_secs, total_pages, first_page)
    local conn = SQ3.open(DB_PATH)
    local stmt = conn:prepare("INSERT INTO page_stat_data (id_book, page, start_time, duration, total_pages) VALUES (?, ?, ?, ?, ?);")
    local left = total_secs
    for k = 0, n - 1 do
        local d = (k == n - 1) and left or math.floor(total_secs / n)
        left = left - d
        stmt:reset():bind(id, (first_page or 1) + k, first_ts + k * 60, d, total_pages):step()
    end
    stmt:close()
    conn:exec(string.format("UPDATE book SET total_read_time = (SELECT sum(duration) FROM page_stat_data WHERE id_book = %d), " ..
        "total_read_pages = %d WHERE id = %d;", id, n, id))
    conn:close()
end
local function afterWait(cond, timeout, fn)
    local t0 = os.time()
    local function poll()
        if cond() or os.time() - t0 >= timeout then return fn() end
        UIManager:scheduleIn(0.25, poll)
    end
    poll()
end
local function shotStats(id, name)
    local shelf = FM.instance.shelf
    if not (shelf and shelf.openReadingStats) then
        check("Reading Stats opens (shelf plugin)", false)
        return
    end
    shelf:openReadingStats({ tab = "books", book = id })
    UIManager:scheduleIn(1.5, function()
        local S = require("shelf/items/readingstats/screen").live
        if S and S.goTo then S:goTo({ tab = "books", book = id }) end
        UIManager:scheduleIn(1.5, function()
            require("device").screen:shot(SHOTS .. "/" .. name .. ".png")
            if S and S.close then pcall(S.close, S) elseif S then UIManager:close(S) end
        end)
    end)
end
local function readingStatsBooks(md5)
    local DB = require("shelf/items/readingstats/db")
    DB.path_override = DB_PATH
    local data = DB.loadAll()
    local out = {}
    for _i, b in ipairs(data and data.books or {}) do
        if b.md5 == md5 then out[#out + 1] = b end
    end
    return out
end

-- Phase open -----------------------------------------------------------------------------------------------------

local function phaseOpen()
    copy(os.getenv("STATSMERGE_OLD"), BOOK)
    local md5 = util.partialMD5(BOOK)
    ReaderUI:showReader(BOOK)
    UIManager:scheduleIn(4, function()
        local rows = all("SELECT id, title FROM book WHERE md5 = ?;", md5)
        check("first open: one entry, under the old title", #rows == 1 and rows[1][2] == OLD_TITLE,
            rows[1] and string.format("id %s %q", tostring(rows[1][1]), tostring(rows[1][2])) or "none")
        local old_id = rows[1] and rows[1][1]
        ReaderUI.instance:onClose()
        UIManager:scheduleIn(1.5, function()
            seedRows(old_id, 1797538261, 42, 900, 686)
            -- Sync Books replaces the file in place; the sidecar stays.
            copy(os.getenv("STATSMERGE_NEW"), BOOK)
            local side = DocSettings:open(BOOK):readSetting("partial_md5_checksum")
            check("the sidecar keeps the first file's md5 after the swap", side == md5,
                tostring(side) .. " vs " .. md5 .. "; new file " .. util.partialMD5(BOOK))
            ReaderUI:showReader(BOOK)
            UIManager:scheduleIn(4, function()
                local st = ReaderUI.instance and ReaderUI.instance.statistics
                local cur = st and st.id_curr_book
                local now_rows = all("SELECT id, title, total_read_time FROM book WHERE md5 = ?;", md5)
                check("[merge] one entry for the file after it opens again", #now_rows == 1, #now_rows .. " entries")
                local kept = now_rows[#now_rows]
                check("the entry in use has the new title", cur and one("SELECT title FROM book WHERE id = ?;", cur) == NEW_TITLE,
                    "id " .. tostring(cur))
                check("[merge] the entry kept is the one the statistics plugin uses", #now_rows == 1 and kept[1] == cur,
                    string.format("kept %s, open %s", tostring(kept and kept[1]), tostring(cur)))
                check("[merge] the old entry is gone", one("SELECT count(*) FROM book WHERE id = ?;", old_id) == 0
                    and one("SELECT count(*) FROM page_stat_data WHERE id_book = ?;", old_id) == 0, "id " .. tostring(old_id))
                local moved = one("SELECT count(*) FROM page_stat_data WHERE id_book = ? AND total_pages = 686;", cur) or 0
                local secs = one("SELECT sum(duration) FROM page_stat_data WHERE id_book = ?;", cur) or 0
                check("[merge] Dec 17's 42 rows and 15 minutes are under the entry in use", moved == 42 and secs >= 900,
                    string.format("%d rows, %d s", moved, secs))
                local view_secs = one("SELECT sum(duration) FROM page_stat WHERE id_book = ?;", cur) or 0
                check("[merge] its stored total is counted again", one("SELECT total_read_time FROM book WHERE id = ?;", cur) == view_secs
                    and view_secs >= 900, string.format("stored %s, view %s", tostring(one("SELECT total_read_time FROM book WHERE id = ?;", cur)), view_secs))
                check("[merge] the open book's own totals know the old time", st and (st.book_read_time or 0) >= 900,
                    "book_read_time " .. tostring(st and st.book_read_time))
                local bak = StatsMerge.dbPath() .. StatsMerge.BACKUP_SUFFIX
                local f = io.open(bak, "rb")
                if f then f:close() end
                local bak_rows = 0
                if f then
                    local c = SQ3.open(bak)
                    bak_rows = tonumber(c:rowexec("SELECT count(*) FROM book WHERE md5 = '" .. md5 .. "';")) or 0
                    c:close()
                end
                check("[merge] a copy from before the change holds both entries", bak_rows == 2, bak .. ": " .. bak_rows)
                -- Reading goes on into the kept entry.
                UIManager:sendEvent(Event:new("KeyPress", Key:new("LPgFwd", {})))
                UIManager:scheduleIn(2, function()
                    UIManager:sendEvent(Event:new("KeyPress", Key:new("LPgFwd", {})))
                    UIManager:scheduleIn(1, function()
                        ReaderUI.instance:onClose()
                        UIManager:scheduleIn(1.5, function()
                            local after = all("SELECT id FROM book WHERE md5 = ?;", md5)
                            check("[merge] after reading on and closing: still one entry", #after == 1, #after .. " entries")
                            local list = readingStatsBooks(md5)
                            check("[merge] Reading Stats lists the book once, with both days' time", #list == 1 and list[1].secs >= 900,
                                #list .. " rows; " .. (list[1] and (list[1].title .. ", " .. list[1].secs .. " s") or ""))
                            -- The Verta's state now, for the next start: one file split in two, and two files with one title.
                            local conn = SQ3.open(DB_PATH)
                            local ins = conn:prepare("INSERT INTO book (title, authors, notes, last_open, highlights, pages, series, language, md5, total_read_time, total_read_pages) VALUES (?, ?, 0, ?, ?, ?, 'N/A', 'en', ?, 0, 0);")
                            ins:reset():bind(OLD_TITLE .. " [copy]", "Dettmer, Philipp", 1797565443, 0, 686, SPLIT_MD5):step()
                            ins:reset():bind(NEW_TITLE .. " [copy]", "Dettmer, Philipp", 1797617100, 1, 1009, SPLIT_MD5):step()
                            ins:reset():bind("Two Files One Title", "Some Writer", 1797538261, 0, 300, PAIR_A):step()
                            ins:reset():bind("Two Files One Title", "Some Writer", 1797565443, 0, 300, PAIR_B):step()
                            ins:close()
                            conn:close()
                            local ids = {}
                            for _i, r in ipairs(all("SELECT id, md5, title FROM book WHERE md5 IN (?, ?, ?) ORDER BY id;", SPLIT_MD5, PAIR_A, PAIR_B)) do
                                ids[#ids + 1] = r[1]
                            end
                            seedRows(ids[1], 1797538261, 42, 900, 686)          -- old: Dec 17, 15 min
                            seedRows(ids[2], 1797569880, 1, 60, 1009, 50)        -- new: Dec 17 11:58 PM, 1 min
                            seedRows(ids[2], 1797617100, 23, 900, 1009, 57)      -- new: Dec 18, 15 min (ids[2] totals recounted below)
                            seedRows(ids[3], 1797538261 + 7200, 10, 600, 300)
                            seedRows(ids[4], 1797565443 + 7200, 10, 600, 300)
                            exec(string.format("UPDATE book SET total_read_time = 960, total_read_pages = 24 WHERE id = %d;", ids[2]))
                            finish()
                        end)
                    end)
                end)
            end)
        end)
    end)
end

-- Phase sweep ----------------------------------------------------------------------------------------------------

local function phaseSweep()
    -- The once-a-start pass runs 4 s after CrossPlay's init; this script starts at about 1.5 s.
    check("the start's pass had not run before the test began", StatsMerge.last == nil)
    afterWait(function() return StatsMerge.last ~= nil end, 15, function()
        check("the start's pass ran on its own", StatsMerge.last ~= nil)
        local split = all("SELECT id, title, total_read_time, total_read_pages FROM book WHERE md5 = ? ORDER BY id;", SPLIT_MD5)
        check("[merge] the split file has one entry", #split == 1, #split .. " entries")
        check("[merge] the newest entry (the clean title) is kept", split[1] and split[1][2] == NEW_TITLE .. " [copy]",
            split[1] and tostring(split[1][2]) or "")
        local sid = split[#split] and split[#split][1]
        local rows = one("SELECT count(*) FROM page_stat_data WHERE id_book = ?;", sid) or 0
        local secs = one("SELECT sum(duration) FROM page_stat_data WHERE id_book = ?;", sid) or 0
        check("[merge] all 66 rows and 31 minutes are under it", rows == 66 and secs == 1860, string.format("%d rows, %d s", rows, secs))
        -- As statistics.koplugin's insertDB counts it: through the page_stat view, which spreads a row of the
        -- 686-page layout over the 1009-page one with whole seconds (a few seconds drop out, as on the reader).
        local view_secs = one("SELECT sum(duration) FROM page_stat WHERE id_book = ?;", sid) or 0
        check("[merge] its stored total is counted again (KOReader's own way)", #split == 1 and split[1][3] == view_secs
            and view_secs > 1800 and view_secs <= 1860, string.format("stored %s, view %d", tostring(split[1] and split[1][3]), view_secs))
        local pair = all("SELECT id FROM book WHERE title = 'Two Files One Title';")
        check("two files with one title stay two entries", #pair == 2, #pair .. " entries")
        check("[merge] the start's pass folded exactly one file", StatsMerge.last and #StatsMerge.last.merged == 1,
            tostring(StatsMerge.last and #StatsMerge.last.merged))
        local list = readingStatsBooks(SPLIT_MD5)
        local b = list[1]
        check("[merge] Reading Stats: one row, 31 min, read on Dec 17 and Dec 18", #list == 1 and b.secs == 1860
            and b.first and b.last and b.last - b.first == 1,
            #list .. " rows" .. (b and string.format("; %d s, days %s..%s", b.secs, tostring(b.first), tostring(b.last)) or ""))
        shotStats(sid, MUTANT and "statsmerge-mutant-book" or "statsmerge-book")
        UIManager:scheduleIn(4, finish)
    end)
end

-- The open phase closes a book with no library under it. KOReader ends when no window is left, and only a toast that
-- happened to be up kept it alive until the next step, so now and then the second start found nothing to fold.
UIManager:setRunForeverMode()
if PHASE == "sweep" then
    phaseSweep()
else
    afterWait(function() return StatsMerge.last ~= nil end, 10, phaseOpen)
end
