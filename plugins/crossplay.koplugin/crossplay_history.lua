--[[--
What was read on the other readers: into this reader's statistics and its Recent shelf.

Every KOReader sends its page-by-page reading time up to crosspoint-sync (X4Stats.push), and positions go through
KOSync, but nothing came back down: a second reader (Asir's Kobo, Dec 30: "Stats also didn't sync. Neither did
recently read and stuff") had empty statistics, an empty Recent shelf and every book at "new". The server now keeps
one list of it (reader-inbox reading_history.py, GET /inbox/history):

    { version = 1, books = { { path = "<place in the books folder>" or nil, md5 = "...", keys = { md5, ... },
        title, author, last = <when it was last read>, pct = 0..1, progress = "<xpointer>", status,
        pages = { { page, total_pages, start_time, duration }, ... } }, ... } }

In the download worker (History.merge):
  * a book is found in the statistics by any MD5 its files have had; one never opened here gets a row, named as
    KOReader will name it (this reader's own book data), so the first open uses the same row. Where the names differ
    after all, crossplay_statsmerge.lua folds the two at that open: the MD5 is the same;
  * page rows that are not there yet go in as they are: same page, same second, same length. A row that came from
    this reader is already there, so nothing counts twice;
  * the rows are remembered for the way up (X4Stats.pushRows), which leaves them out.
In KOReader itself, afterwards (History.apply):
  * the history gets each book at the time it was last read anywhere, never an earlier one;
  * a book never opened here gets a sidecar with its position and percentage, so the shelves show how far it is and it
    opens there. A book with a sidecar is left alone: its place is KOSync's business when it opens.
A copy of the statistics is made once, before the first change (statistics.sqlite3.before-history).
]]

local logger = require("logger")

local History = {
    BACKUP_SUFFIX = ".before-history",
    SLACK_S = 60, -- a history entry this close to the server's time is the same reading
}

local function isMd5(s) return type(s) == "string" and #s == 32 and s:match("^%x+$") ~= nil end

function History.url(server) return tostring(server):gsub("/+$", "") .. "/inbox/history" end

--- A path from the server is a place inside the books folder, nothing else.
function History.localPath(books_dir, rel)
    if type(rel) ~= "string" or rel == "" or rel:sub(1, 1) == "/" or rel:find("%z") then return nil end
    for part in rel:gmatch("[^/]+") do if part == ".." or part == "." then return nil end end
    return books_dir:gsub("/+$", "") .. "/" .. rel
end

--- The books of an answer that can be used.
function History.books(body)
    local out = {}
    for _i, b in ipairs(type(body) == "table" and type(body.books) == "table" and body.books or {}) do
        if type(b) == "table" and isMd5(b.md5) and tonumber(b.last) then out[#out + 1] = b end
    end
    return out
end

--- How KOReader's statistics will name the file: { md5, title, authors }. The MD5 is the sidecar's when there is one.
function History.identify(file, info_db)
    local DocSettings = require("docsettings")
    local md5
    if DocSettings:hasSidecarFile(file) then md5 = DocSettings:open(file):readSetting("partial_md5_checksum") end
    local r = { md5 = md5 or require("util").partialMD5(file) }
    if info_db then
        local dir, name = file:match("^(.*/)([^/]+)$")
        local stmt = info_db:prepare("SELECT title, authors FROM bookinfo WHERE directory = ? AND filename = ?;")
        local row = stmt:reset():bind(dir, name):step()
        if row then
            r.title, r.authors = row[1] and tostring(row[1]) or nil, row[2] and tostring(row[2]) or nil
        end
        stmt:close()
    end
    return r
end

local function bookId(conn, keys)
    local stmt = conn:prepare("SELECT id FROM book WHERE md5 = ? ORDER BY id DESC LIMIT 1;")
    for _i, k in ipairs(keys) do
        local row = isMd5(k) and stmt:reset():bind(k):step()
        if row then stmt:close() return tonumber(row[1]) end
    end
    stmt:close()
    return nil
end

--- The page rows that are missing here go in. `books` as History.books gives them; opts.identify(book) returns what
-- this reader calls the book (nil: it has no such file). Returns { books, rows, seconds, new_books } and `known`.
function History.merge(conn, books, opts)
    opts = opts or {}
    local StatsMerge = require("crossplay_statsmerge")
    local r, known = { books = 0, rows = 0, seconds = 0, new_books = 0 }, {}
    local insert = conn:prepare("INSERT OR IGNORE INTO page_stat_data (id_book, page, start_time, duration, total_pages) VALUES (?, ?, ?, ?, ?);")
    local have_stmt = conn:prepare("SELECT page, start_time FROM page_stat_data WHERE id_book = ?;")
    for _i, b in ipairs(books) do
        local pages = type(b.pages) == "table" and b.pages or {}
        if #pages > 0 then
            local mine = opts.identify and opts.identify(b) or nil
            local keys = {}
            if mine and isMd5(mine.md5) then keys[1] = mine.md5 end
            keys[#keys + 1] = b.md5
            for _k, k in ipairs(type(b.keys) == "table" and b.keys or {}) do keys[#keys + 1] = k end
            local id, have, missing = bookId(conn, keys), {}, {}
            if id then
                for row in have_stmt:reset():bind(id):rows() do have[tonumber(row[1]) .. ":" .. tonumber(row[2])] = true end
            end
            for _k, p in ipairs(pages) do
                local page, total, start, dur = tonumber(p[1]), tonumber(p[2]), tonumber(p[3]), tonumber(p[4])
                if page and total and start and dur and page >= 1 and total >= page and dur >= 0 and dur <= 86400 then
                    local key = page .. ":" .. start
                    for _m, m in ipairs(keys) do
                        known[m] = known[m] or {}
                        known[m][key] = true
                    end
                    if not have[key] then missing[#missing + 1] = { page, start, dur, total } end
                end
            end
            if #missing > 0 then
                if opts.before_change then opts.before_change() opts.before_change = nil end
                conn:exec("BEGIN;")
                local ok, err = pcall(function()
                    if not id then
                        local title = mine and mine.title or b.title or "?"
                        local ins = conn:prepare("INSERT INTO book (title, authors, notes, last_open, highlights, pages, series, language, md5, total_read_time, total_read_pages) VALUES (?, ?, 0, ?, 0, ?, 'N/A', 'N/A', ?, 0, 0);")
                        ins:reset():bind(title, mine and mine.authors or (not mine and b.author) or "N/A", tonumber(b.last),
                            missing[#missing][4], keys[1]):step()
                        ins:close()
                        id = tonumber(conn:rowexec("SELECT last_insert_rowid();"))
                        r.new_books = r.new_books + 1
                    end
                    for _k, m in ipairs(missing) do
                        insert:reset():bind(id, m[1], m[2], m[3], m[4]):step()
                        r.rows, r.seconds = r.rows + 1, r.seconds + m[3]
                    end
                    conn:exec(string.format("UPDATE book SET last_open = max(coalesce(last_open, 0), %d) WHERE id = %d;",
                        tonumber(b.last), id))
                    StatsMerge.recount(conn, id)
                end)
                conn:exec(ok and "COMMIT;" or "ROLLBACK;")
                if not ok then error(err, 0) end
                r.books = r.books + 1
            end
        end
    end
    insert:close()
    have_stmt:close()
    return r, known
end

--- In the download worker: fetch, merge, and hand back what the shelves need.
-- opts: { db, books_dir, info_db = path of KOReader's book data, net (tests) }
function History.run(creds, opts)
    local Net = opts.net or require("crossplay_net")
    local headers = { ["x-auth-user"] = creds.username, ["x-auth-key"] = creds.userkey }
    local body, err, code = Net.getJSON(History.url(creds.server), headers, "HISTORY")
    if not body then
        return { ok = code == 404, none = code == 404 or nil, err = tostring(err), list = {} }
    end
    local books = History.books(body)
    local lfs = require("libs/libkoreader-lfs")
    local SQ3 = require("lua-ljsqlite3/init")
    local info_db
    if opts.info_db and lfs.attributes(opts.info_db, "mode") == "file" then
        local oki, c = pcall(SQ3.open, opts.info_db, "ro")
        info_db = oki and c or nil
    end
    local list, ids = {}, {}
    for _i, b in ipairs(books) do
        local file = b.path and History.localPath(opts.books_dir, b.path)
        if file and lfs.attributes(file, "mode") == "file" then
            local oki, mine = pcall(History.identify, file, info_db)
            ids[b] = oki and mine or nil
            list[#list + 1] = { file = file, last = tonumber(b.last), pct = tonumber(b.pct), status = b.status,
                md5 = ids[b] and ids[b].md5 or nil, progress = type(b.progress) == "string" and b.progress or nil }
        end
    end
    if info_db then info_db:close() end
    local okc, conn = pcall(SQ3.open, opts.db)
    if not okc or not conn then return { ok = false, err = "statistics database: " .. tostring(conn), list = list } end
    conn:set_busy_timeout(5000)
    if tonumber(conn:rowexec("SELECT count(*) FROM sqlite_master WHERE name IN ('book', 'page_stat_data');")) < 2 then
        conn:close()
        return { ok = true, waiting = true, list = list }
    end
    local okm, r, known = pcall(History.merge, conn, books, {
        identify = function(b) return ids[b] end,
        before_change = function()
            local copy = opts.db .. History.BACKUP_SUFFIX
            if lfs.attributes(copy, "mode") ~= "file" then
                conn:exec("VACUUM INTO '" .. copy:gsub("'", "''") .. "';")
            end
        end,
    })
    conn:close()
    if not okm then return { ok = false, err = "statistics: " .. tostring(r), list = list } end
    r.ok, r.list = true, list
    return r, known
end

--- The position and percentage of a book never opened here, as KOReader will read them.
function History.seedSidecar(item)
    local DocSettings = require("docsettings")
    -- Reading Stats finds a book's file by the MD5 in its sidecar. The places 0.6.2 and 0.6.3 wrote had none, and "Open
    -- book" said the book was not on the reader any more (Asir, Dec 30, Immune): those get it here.
    if DocSettings:hasSidecarFile(item.file) then
        local ds = isMd5(item.md5) and DocSettings:open(item.file)
        if ds and not ds:readSetting("partial_md5_checksum") then
            ds:saveSetting("partial_md5_checksum", item.md5)
            ds:flush()
        end
        return false
    end
    if not item.pct or item.pct <= 0 then return false end
    local ds = DocSettings:open(item.file)
    if isMd5(item.md5) then ds:saveSetting("partial_md5_checksum", item.md5) end
    ds:saveSetting("percent_finished", math.min(1, item.pct))
    if item.progress and item.progress:match("^/body[/%[]") then
        -- With the engine's current DOM version beside it: a place without one is taken for a book opened years ago,
        -- laid out by the oldest code, and KOReader asks to upgrade it.
        local ok, dom = pcall(function() return require("document/credocument"):engineInit().getLatestDomVersion() end)
        if ok and dom then
            ds:saveSetting("cre_dom_version", dom)
            ds:saveSetting("last_xpointer", item.progress)
            -- and with a rendering mode: without one KOReader takes a book with a place for an old one and lays it out
            -- in "legacy" mode, where chapters do not start on a new page (Asir, Dec 30, Immune on the Libra).
            ds:saveSetting("copt_block_rendering_mode", G_reader_settings:readSetting("copt_block_rendering_mode") or 3)
        end
    end
    ds:saveSetting("summary", { status = item.status == "finished" and "complete" or "reading",
        modified = os.date("%Y-%m-%d", item.last) })
    ds:flush()
    pcall(function() require("ui/widget/booklist").resetBookInfoCache(item.file) end)
    return true
end

--- In KOReader: the history entries and the sidecars. Returns how many of each.
-- While a book is open (or parked under the shelf) the top entry is that book, and KOReader stamps the top entry when
-- it closes: anything newer waits for a run with no book open.
function History.apply(list)
    local ReadHistory = require("readhistory")
    local util = require("ffi/util")
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local open_book = ReaderUI and ReaderUI.instance ~= nil
    local entries, seeded = 0, 0
    for _i, item in ipairs(list or {}) do
        local file = util.realpath(item.file)
        if file then
            local idx = ReadHistory:getIndexByFile(file)
            local at = idx and ReadHistory.hist[idx].time or 0
            local top = ReadHistory.hist[1]
            if item.last > at + History.SLACK_S and not (open_book and (idx == 1 or not top or item.last >= top.time)) then
                if ReadHistory:addItem(file, item.last, true) then entries = entries + 1 end
            end
            local oks, did = pcall(History.seedSidecar, { file = file, md5 = item.md5, last = item.last, pct = item.pct,
                progress = item.progress, status = item.status })
            if oks and did then seeded = seeded + 1 end
            if not oks then logger.warn("CrossPlay HISTORY: no sidecar for " .. file .. ":", did) end
        end
    end
    if entries > 0 then
        ReadHistory:_reduce()
        ReadHistory:_flush()
        if not open_book and ReadHistory.hist[1] then
            G_reader_settings:saveSetting("lastfile", ReadHistory.hist[1].file)
        end
    end
    return entries, seeded
end

function History.summary(r, entries, seeded)
    if not r then return nil end
    if r.none then return "the server has no reading history" end
    if not r.ok then return "failed: " .. tostring(r.err) end
    if r.waiting then return "KOReader's statistics are off or empty: only the Recent shelf" end
    return string.format("%d page(s), %d min of %d book(s) from other readers (%d new here); %d on the Recent shelf, %d place(s)",
        r.rows or 0, math.floor((r.seconds or 0) / 60 + 0.5), r.books or 0, r.new_books or 0, entries or 0, seeded or 0)
end

return History
