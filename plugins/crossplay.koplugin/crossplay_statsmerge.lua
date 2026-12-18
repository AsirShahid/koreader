--[[--
One book, one entry in the reading statistics when the file under it is replaced (Asir, Dec 18: Immune listed twice
in Reading Stats, "1 of 14" and "3 of 14", 17 min and 15 min, after the file's title lost its ISBN).

Why it splits. KOReader's statistics name a book by (title, authors, md5) (statistics.koplugin getIdBookDB), and md5
is the sidecar's partial_md5_checksum: computed at the first open and kept with the sidecar (readerui.lua). Sync Books
replaces a file in place and keeps its sidecar (position, highlights), so the md5 stays; when the new file's title or
authors differ, getIdBookDB finds no row and starts a new one. The old row keeps the time read before, under the old
title, and nothing ever writes to it again.

What this does. Rows of `book` that share an md5 are one file's history (the md5 comes from that file's sidecar), so
they are folded into one: the reading rows (page_stat_data) move to the kept row with their own total_pages (the
page_stat view rescales them to the kept row's page count, as it does after a font change), the kept row's totals are
counted again the way the statistics plugin counts them, and the other rows are removed. The kept row is the one the
open book uses, else the newest (the latest title: an old title can only come back by opening an old file, which
starts a new row that is folded in the same way). Rows with different md5s are never touched, whatever their titles.

When. Once a start, a few seconds in (CrossPlay:init): splits made before this existed. And each time a book opens
(CrossPlay:onReaderReady, after the statistics plugin has its row): a replaced file joins its old entry at once.

Safety. A copy of the database is made before the first change of a run (statistics.sqlite3.before-merge in the
settings folder, VACUUM INTO, so a WAL is included; the previous copy is replaced). Everything for a group happens in
one transaction. Log lines start "CrossPlay STATS merge".
]]

local logger = require("logger")

local StatsMerge = {
    path_override = nil, -- tests
    BACKUP_SUFFIX = ".before-merge",
    last = nil,          -- the last run's result (tests, About)
}

local function dbPath()
    if StatsMerge.path_override then return StatsMerge.path_override end
    return require("datastorage"):getSettingsDir() .. "/statistics.sqlite3"
end
StatsMerge.dbPath = dbPath

local function num(v) return tonumber(v) end

local function isMd5(s) return type(s) == "string" and #s == 32 and s:match("^%x+$") ~= nil end

--- Groups of book ids that share an md5: { { md5 = s, ids = { n, ... } (ascending) }, ... }.
function StatsMerge.groups(conn)
    local out = {}
    local stmt = conn:prepare("SELECT md5, id FROM book WHERE md5 IN (SELECT md5 FROM book WHERE md5 IS NOT NULL " ..
        "GROUP BY md5 HAVING count(*) > 1) ORDER BY md5, id;")
    local by = {}
    for row in stmt:rows() do
        local md5, id = tostring(row[1]), num(row[2])
        if isMd5(md5) and id then
            local g = by[md5]
            if not g then
                g = { md5 = md5, ids = {} }
                by[md5] = g
                out[#out + 1] = g
            end
            g.ids[#g.ids + 1] = id
        end
    end
    stmt:close()
    for i = #out, 1, -1 do
        if #out[i].ids < 2 then table.remove(out, i) end
    end
    return out
end

--- Which id of a group stays: the open book's, else the newest.
function StatsMerge.keeper(ids, open_id)
    open_id = num(open_id)
    local best
    for _i, id in ipairs(ids) do
        if open_id and id == open_id then return id end
        if not best or id > best then best = id end
    end
    return best
end

local function bookInfo(conn, id)
    local stmt = conn:prepare("SELECT title, total_read_time, (SELECT count(*) FROM page_stat_data WHERE id_book = ?), " ..
        "(SELECT sum(duration) FROM page_stat_data WHERE id_book = ?) FROM book WHERE id = ?;")
    local r = stmt:reset():bind(id, id, id):step()
    stmt:close()
    if not r then return nil end
    return { title = r[1] and tostring(r[1]) or "?", rows = num(r[3]) or 0, seconds = num(r[4]) or 0 }
end

--- Folds book `gone` into book `keep` inside the caller's transaction. Returns what moved.
function StatsMerge.fold(conn, keep, gone)
    local info = bookInfo(conn, gone) or { title = "?", rows = 0, seconds = 0 }
    -- The same page at the same moment under both ids (not seen in practice): the kept row takes the longer time.
    conn:exec(string.format([[
        UPDATE page_stat_data SET duration = max(duration, (SELECT o.duration FROM page_stat_data o
                WHERE o.id_book = %d AND o.page = page_stat_data.page AND o.start_time = page_stat_data.start_time))
        WHERE id_book = %d AND EXISTS (SELECT 1 FROM page_stat_data o
                WHERE o.id_book = %d AND o.page = page_stat_data.page AND o.start_time = page_stat_data.start_time);
        UPDATE OR IGNORE page_stat_data SET id_book = %d WHERE id_book = %d;
        DELETE FROM page_stat_data WHERE id_book = %d;
        UPDATE book SET last_open = max(coalesce(last_open, 0), coalesce((SELECT last_open FROM book WHERE id = %d), 0))
        WHERE id = %d;
        DELETE FROM book WHERE id = %d;
    ]], gone, keep, gone, keep, gone, gone, gone, keep, gone))
    return info
end

--- The kept row's cached totals, counted as statistics.koplugin's insertDB counts them (the plain sums over the
--- page_stat view: distinct pages at the book's current page count, and seconds).
function StatsMerge.recount(conn, keep)
    local pages, secs = conn:rowexec(string.format(
        "SELECT count(DISTINCT page), sum(duration) FROM page_stat WHERE id_book = %d;", keep))
    conn:exec(string.format("UPDATE book SET total_read_pages = %d, total_read_time = %d WHERE id = %d;",
        num(pages) or 0, num(secs) or 0, keep))
    return num(pages) or 0, num(secs) or 0
end

--- A copy of the database before it is changed. True when made.
function StatsMerge.backup(conn, path)
    local dest = path .. StatsMerge.BACKUP_SUFFIX
    os.remove(dest)
    local ok, err = pcall(function() conn:exec("VACUUM INTO '" .. dest:gsub("'", "''") .. "';") end)
    if ok then return true, dest end
    -- An SQLite without VACUUM INTO (before 3.27): fold the WAL in, then copy the file.
    pcall(function() conn:exec("PRAGMA wal_checkpoint(TRUNCATE);") end)
    local src = io.open(path, "rb")
    if not src then return false, tostring(err) end
    local data = src:read("*a")
    src:close()
    local fh = io.open(dest, "wb")
    if not fh then return false, tostring(err) end
    fh:write(data)
    fh:close()
    return true, dest
end

local function minutes(s) return math.floor((s or 0) / 60 + 0.5) end

--- Folds every group, or only the one of `only_md5`. opts: { open_id, only_md5, keep (forced keeper for only_md5) }.
--- Returns { ok, merged = { { keep, keep_title, gone = { {id, title, rows, seconds}, ... }, pages, seconds } },
---           backup, err }.
function StatsMerge.run(opts)
    opts = opts or {}
    local path = dbPath()
    local res = { ok = true, merged = {} }
    StatsMerge.last = res
    local lfs = require("libs/libkoreader-lfs")
    if lfs.attributes(path, "mode") ~= "file" then return res end
    local SQ3 = require("lua-ljsqlite3/init")
    local okc, conn = pcall(SQ3.open, path)
    if not okc or not conn then
        res.ok, res.err = false, "statistics database: " .. tostring(conn)
        return res
    end
    -- The statistics plugin writes from its own connections: wait for one of its short writes instead of failing.
    pcall(function() conn:exec("PRAGMA busy_timeout = 5000;") end)
    local okq, groups = pcall(StatsMerge.groups, conn)
    if not okq then
        conn:close()
        res.ok, res.err = false, tostring(groups)
        return res
    end
    for _i, g in ipairs(groups) do
        if not opts.only_md5 or g.md5 == opts.only_md5 then
            local keep = (opts.only_md5 and num(opts.keep)) or StatsMerge.keeper(g.ids, opts.open_id)
            local found = false
            for _k, id in ipairs(g.ids) do if id == keep then found = true end end
            if found then
                if not res.backup then
                    local okb, dest = StatsMerge.backup(conn, path)
                    res.backup = okb and dest or false
                    if not okb then
                        logger.warn("CrossPlay STATS merge: no copy of the database could be made (" .. tostring(dest) ..
                            "); nothing changed")
                        res.ok, res.err = false, "backup: " .. tostring(dest)
                        break
                    end
                end
                local entry = { keep = keep, md5 = g.md5, gone = {} }
                local okt, err = pcall(function()
                    conn:exec("BEGIN IMMEDIATE;")
                    for _k, id in ipairs(g.ids) do
                        if id ~= keep then
                            local info = StatsMerge.fold(conn, keep, id)
                            info.id = id
                            entry.gone[#entry.gone + 1] = info
                        end
                    end
                    entry.pages, entry.seconds = StatsMerge.recount(conn, keep)
                    local kt = conn:rowexec(string.format("SELECT title FROM book WHERE id = %d;", keep))
                    entry.keep_title = kt and tostring(kt) or "?"
                    conn:exec("COMMIT;")
                end)
                if okt then
                    res.merged[#res.merged + 1] = entry
                    for _k, gi in ipairs(entry.gone) do
                        logger.info(string.format("CrossPlay STATS merge: %q (id %d) took id %d %q with the same file " ..
                            "(md5 %s): %d page rows, %d min; now %d min, %d pages", entry.keep_title, keep, gi.id,
                            gi.title, g.md5:sub(1, 12), gi.rows, minutes(gi.seconds), minutes(entry.seconds), entry.pages))
                    end
                else
                    pcall(function() conn:exec("ROLLBACK;") end)
                    res.ok, res.err = false, tostring(err)
                    logger.warn("CrossPlay STATS merge: md5 " .. g.md5:sub(1, 12) .. " left as it was:", err)
                end
            end
        end
    end
    conn:close()
    if res.backup then logger.info("CrossPlay STATS merge: copy before the change in " .. tostring(res.backup)) end
    return res
end

--- The open book's statistics plugin keeps its own totals for the time-left estimates: count them again.
local function refreshOpen(ui, keep)
    local st = ui and ui.statistics
    if not (st and num(st.id_curr_book) == keep and type(st.getPageTimeTotalStats) == "function") then return end
    local okp, pages, secs = pcall(st.getPageTimeTotalStats, st, keep)
    if okp and pages then
        st.book_read_pages, st.book_read_time = pages, secs
        if pages > 0 then st.avg_time = secs / pages end
    end
end

--- After a book opens: entries of the same file join the one the statistics plugin uses now.
function StatsMerge.afterOpen(ui)
    local st = ui and ui.statistics
    local id = st and num(st.id_curr_book)
    local md5 = st and st.doc_md5
    if not (id and isMd5(md5)) then return nil end
    local res = StatsMerge.run({ only_md5 = md5, keep = id })
    if #res.merged > 0 then refreshOpen(ui, id) end
    return res
end

--- Once a start: every split, keeping the open book's entry where one is open.
function StatsMerge.sweep()
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local ui = type(ReaderUI) == "table" and ReaderUI.instance or nil
    local open_id = ui and ui.statistics and num(ui.statistics.id_curr_book)
    local res = StatsMerge.run({ open_id = open_id })
    for _i, e in ipairs(res.merged) do refreshOpen(ui, e.keep) end
    if res.ok and #res.merged == 0 then logger.dbg("CrossPlay STATS merge: every book has one entry") end
    return res
end

return StatsMerge
