--[[--
Reading Stats data: reads KOReader's own statistics database (<settings>/statistics.sqlite3, written by the
Statistics plugin) and fills a Core tally from it. Opened read only with lua-ljsqlite3 the way the plugin
opens it.

What it takes from the database:
  page_stat_data   one row per page read (id_book, page, start_time, duration, total_pages). The seconds of
                   every row are added to the local day the row started on: minutes a day, the week, the
                   streak, the chart.
  book             the title of a book.
A book counts as FINISHED when a row reached its last page (page >= total_pages): the same rule as CrossPlay's
"the reader reached the end". A book is listed once per calendar year, on the day of the first such row that
year, newest first.

Days are decided by SQLite: strftime(..., 'unixepoch', <modifier>) with the modifier "localtime" (the same as
KOReader's own statistics screens), so the time zone of the device is respected. Tests pass a fixed offset
such as "+2 hours" instead.
]]

local Core = require("shelf/items/readingstats/core")
local lfs = require("libs/libkoreader-lfs")

local DB = {}

--- Tests set these; leave nil on a device.
DB.path_override = nil
DB.now_override = nil
DB.modifier = "localtime"

local MIN_SANE_TIME = 1577836800 -- 2020-01-01: a device clock before this was never set

function DB.path()
    if DB.path_override then return DB.path_override end
    return require("datastorage"):getSettingsDir() .. "/statistics.sqlite3"
end

local function open(path)
    local SQ3 = require("lua-ljsqlite3/init")
    local ok, conn = pcall(SQ3.open, path, "ro")
    if ok then return conn end
    -- A database in WAL mode may need a writable folder for its index file.
    local ok2, conn2 = pcall(SQ3.open, path, "rw")
    if ok2 then return conn2 end
    return nil, tostring(conn)
end

-- Rows of a query as an array of arrays (the library hands back columns).
local function rows(conn, sql)
    local res, n = conn:exec(sql)
    local out = {}
    if not res then return out end
    n = tonumber(n) or #res[1]
    for i = 1, n do
        local row = {}
        for c = 1, #res do
            local v = res[c][i]
            if type(v) == "cdata" then v = tonumber(v) end
            row[c] = v
        end
        out[i] = row
    end
    return out
end

--[[--
Loads the tally. Returns the tally, or nil plus a kind and a message:
  "missing"     no database file (or zero bytes)
  "unreadable"  not an SQLite database, or an unexpected schema, or a read error
  "empty"       a database with no page rows yet
  "no_date"     the device clock was never set, so nothing can be dated
`opts` (optional): now = epoch seconds, modifier = SQLite time modifier.
]]
function DB.load(opts)
    opts = opts or {}
    local path = DB.path()
    local now = opts.now or DB.now_override or os.time()
    local mod = opts.modifier or DB.modifier or "localtime"
    local attr = lfs.attributes(path)
    if not attr or attr.mode ~= "file" or attr.size == 0 then
        return nil, "missing", "No reading statistics have been recorded yet."
    end
    if now < MIN_SANE_TIME then
        return nil, "no_date", "The date on this device has not been set."
    end
    local conn, oerr = open(path)
    if not conn then return nil, "unreadable", "The statistics database could not be opened: " .. tostring(oerr) end
    local ok, a, b, c = pcall(function()
        local tables = rows(conn, "SELECT name FROM sqlite_master WHERE type='table' AND name IN ('book','page_stat_data')")
        if #tables < 2 then return nil, "unreadable", "This file is not a KOReader statistics database." end
        local count = rows(conn, "SELECT count(*) FROM page_stat_data")[1][1]
        if count == 0 then return nil, "empty", "No reading statistics have been recorded yet." end

        local today_s = rows(conn, string.format("SELECT strftime('%%Y-%%m-%%d', %d, 'unixepoch', '%s')", now, mod))[1][1]
        local today = Core.parseDay(today_s)
        if not today then return nil, "unreadable", "Could not work out today's date." end
        local tally = Core.newTally(today)

        local from = now - (Core.STREAK_WINDOW + 2) * Core.SECONDS_PER_DAY
        local to = now + 2 * Core.SECONDS_PER_DAY
        for _i, r in ipairs(rows(conn, string.format(
            "SELECT strftime('%%Y-%%m-%%d', start_time, 'unixepoch', '%s') AS d, SUM(duration) FROM page_stat_data " ..
            "WHERE start_time >= %d AND start_time <= %d GROUP BY d", mod, from, to))) do
            local day = Core.parseDay(r[1])
            if day then tally:addDay(day, r[2] or 0) end
        end

        local year = Core.yearOf(today)
        for _i, r in ipairs(rows(conn, string.format(
            "SELECT b.id, b.title, strftime('%%Y-%%m-%%d', MIN(p.start_time), 'unixepoch', '%s'), b.authors " ..
            "FROM page_stat_data p JOIN book b ON b.id = p.id_book " ..
            "WHERE p.total_pages > 0 AND p.page >= p.total_pages AND p.start_time >= %d AND p.start_time <= %d " ..
            "AND strftime('%%Y', p.start_time, 'unixepoch', '%s') = '%04d' GROUP BY b.id",
            mod, now - 368 * Core.SECONDS_PER_DAY, to, mod, year))) do
            local day = Core.parseDay(r[3])
            if day then tally:addFinished(day, r[1], Core.cleanTitle(r[2]), Core.isArticle(r[4])) end
        end
        tally:settle()
        return tally
    end)
    conn:close()
    if not ok then return nil, "unreadable", "The statistics database could not be read: " .. tostring(a):gsub("\n.*", "") end
    return a, b, c
end

-- The whole picture, for the one Reading Stats screen ------------------------------------------------

local function dayExpr(mod, col)
    return string.format("strftime('%%Y-%%m-%%d', %s, 'unixepoch', '%s')", col or "start_time", mod)
end

--- Opens the database after the same checks as DB.load. Returns conn, now, mod or nil, kind, message.
local function ready(opts)
    opts = opts or {}
    local path = DB.path()
    local now = opts.now or DB.now_override or os.time()
    local mod = opts.modifier or DB.modifier or "localtime"
    local attr = lfs.attributes(path)
    if not attr or attr.mode ~= "file" or attr.size == 0 then
        return nil, "missing", "No reading statistics have been recorded yet."
    end
    if now < MIN_SANE_TIME then
        return nil, "no_date", "The date on this device has not been set."
    end
    local conn, oerr = open(path)
    if not conn then return nil, "unreadable", "The statistics database could not be opened: " .. tostring(oerr) end
    return conn, now, mod
end

local function guarded(conn, fn)
    local ok, a, b, c = pcall(fn)
    conn:close()
    if not ok then return nil, "unreadable", "The statistics database could not be read: " .. tostring(a):gsub("\n.*", "") end
    return a, b, c
end

--[[--
Everything the screen shows that does not depend on which day or book is looked at, in one read:

    today, now      the day number and the time the read was made at
    tally           the Core tally (this week, the streak, the fortnight chart, books finished this year)
    days            { [day] = { secs, pages } } for every day with reading, all time
    books           every book with reading time, the one read last first:
                    { id, title, authors, article (Core.isArticle), md5, secs, read_pages, covered, first, last (day numbers), progress,
                      page, total, finished (the day its last page was last reached, or nil), highlights, notes }
    hours           { [0..23] = seconds } over the last DB.HOURS_DAYS days: when in the day the reading happens

Pages of a day are the distinct pages of each book read that day. A book's `covered` is the share of it its
read pages make up (each distinct page counts 1 / the page count it was read under, so a book re-rendered
at another font size still adds up), and `progress` is the place of the row read last. Returns the table, or
nil plus a kind and a message exactly as DB.load does.
]]
DB.HOURS_DAYS = 90

function DB.loadAll(opts)
    local tally, kind, msg = DB.load(opts)
    if not tally then return nil, kind, msg end
    local conn, now, mod = ready(opts)
    if not conn then return nil, now, mod end
    return guarded(conn, function()
        local data = { today = tally.today, now = now, tally = tally, days = {}, books = {}, hours = {} }
        local d = dayExpr(mod)
        for _i, r in ipairs(rows(conn, string.format(
            "SELECT d, SUM(dur), COUNT(*) FROM (SELECT %s AS d, id_book, page, SUM(duration) AS dur " ..
            "FROM page_stat_data GROUP BY d, id_book, page) GROUP BY d", d))) do
            local day = Core.parseDay(r[1])
            if day and day <= data.today and (r[2] or 0) > 0 then
                data.days[day] = { secs = math.min(r[2], Core.SECONDS_PER_DAY), pages = r[3] or 0 }
            end
        end

        local covered, last, finished = {}, {}, {}
        for _i, r in ipairs(rows(conn,
            "SELECT id_book, SUM(1.0 / total_pages) FROM (SELECT DISTINCT id_book, page, total_pages " ..
            "FROM page_stat_data WHERE total_pages > 0 AND duration > 0) GROUP BY id_book")) do
            covered[r[1]] = r[2]
        end
        -- SQLite hands back the other columns of the row MAX() came from.
        for _i, r in ipairs(rows(conn,
            "SELECT id_book, page, total_pages, MAX(start_time) FROM page_stat_data GROUP BY id_book")) do
            last[r[1]] = { page = r[2] or 0, total = r[3] or 0 }
        end
        for _i, r in ipairs(rows(conn, string.format(
            "SELECT id_book, %s FROM page_stat_data WHERE total_pages > 0 AND page >= total_pages GROUP BY id_book",
            dayExpr(mod, "MAX(start_time)")))) do
            finished[r[1]] = Core.parseDay(r[2])
        end
        for _i, r in ipairs(rows(conn, string.format(
            "SELECT b.id, b.title, b.authors, b.md5, b.highlights, b.notes, SUM(p.duration), COUNT(DISTINCT p.page), " ..
            "%s, %s, MAX(p.start_time) AS latest " ..
            "FROM page_stat_data p JOIN book b ON b.id = p.id_book GROUP BY b.id HAVING SUM(p.duration) > 0 " ..
            "ORDER BY latest DESC, b.id DESC", dayExpr(mod, "MIN(p.start_time)"), dayExpr(mod, "MAX(p.start_time)")))) do
            local at = last[r[1]] or { page = 0, total = 0 }
            local authors = type(r[3]) == "string" and r[3] ~= "" and r[3] ~= "N/A" and Core.cleanTitle(r[3]) or nil
            data.books[#data.books + 1] = {
                id = r[1], title = Core.cleanTitle(r[2]), authors = authors, md5 = r[4], article = Core.isArticle(r[3]),
                highlights = tonumber(r[5]) or 0, notes = tonumber(r[6]) or 0,
                secs = r[7] or 0, read_pages = r[8] or 0, covered = math.min(covered[r[1]] or 0, 1),
                first = Core.parseDay(r[9]), last = Core.parseDay(r[10]),
                page = at.page, total = at.total,
                progress = at.total > 0 and math.min(at.page / at.total, 1) or 0,
                finished = finished[r[1]],
            }
        end

        for _i, r in ipairs(rows(conn, string.format(
            "SELECT CAST(strftime('%%H', start_time, 'unixepoch', '%s') AS INTEGER) AS h, SUM(duration) " ..
            "FROM page_stat_data WHERE start_time >= %d AND start_time <= %d GROUP BY h",
            mod, now - DB.HOURS_DAYS * Core.SECONDS_PER_DAY, now + 2 * Core.SECONDS_PER_DAY))) do
            if r[1] and r[1] >= 0 and r[1] <= 23 then data.hours[r[1]] = r[2] or 0 end
        end
        return data
    end)
end

--- One day: { day, secs, pages, hours = { [0..23] = seconds }, books = { { id, title, secs, pages, from, to
--- (minutes after midnight of its first row and of the end of its last) } } }, the one read longest on top (of
--- two read as long, the one read first). It was the one read first on top until 0.5.4 (Asir, Dec 17, of a day
--- whose list began with a title read for 2 minutes: "I feel like this should be sorted by time read?").
function DB.dayDetail(day, opts)
    local conn, now, mod = ready(opts)
    if not conn then return nil, now, mod end
    return guarded(conn, function()
        local y, m, dd = Core.civilFromDays(day)
        local key = string.format("%04d-%02d-%02d", y, m, dd)
        -- The index is on start_time: two days either side of the day in UTC covers every time zone.
        local from, to = (day - 2) * Core.SECONDS_PER_DAY, (day + 3) * Core.SECONDS_PER_DAY
        local where = string.format("start_time >= %d AND start_time < %d AND %s = '%s'", from, to, dayExpr(mod), key)
        local out = { day = day, secs = 0, pages = 0, hours = {}, books = {} }
        local function minutes(col)
            return string.format("CAST(strftime('%%H', %s, 'unixepoch', '%s') AS INTEGER) * 60 + " ..
                "CAST(strftime('%%M', %s, 'unixepoch', '%s') AS INTEGER)", col, mod, col, mod)
        end
        for _i, r in ipairs(rows(conn, string.format(
            "SELECT b.id, b.title, SUM(p.duration) AS secs, COUNT(DISTINCT p.page), %s, %s, MIN(p.start_time) AS first, b.authors " ..
            "FROM page_stat_data p JOIN book b ON b.id = p.id_book WHERE %s GROUP BY b.id HAVING SUM(p.duration) > 0 " ..
            "ORDER BY secs DESC, first, b.id", minutes("MIN(p.start_time)"), minutes("MAX(p.start_time + p.duration)"),
            (where:gsub("start_time", "p.start_time"))))) do
            out.books[#out.books + 1] = { id = r[1], title = Core.cleanTitle(r[2]), secs = r[3] or 0, pages = r[4] or 0,
                from = r[5] or 0, to = r[6] or 0, article = Core.isArticle(r[8]) }
            out.secs = out.secs + (r[3] or 0)
            out.pages = out.pages + (r[4] or 0)
        end
        for _i, r in ipairs(rows(conn, string.format(
            "SELECT CAST(strftime('%%H', start_time, 'unixepoch', '%s') AS INTEGER) AS h, SUM(duration) " ..
            "FROM page_stat_data WHERE %s GROUP BY h", mod, where))) do
            if r[1] and r[1] >= 0 and r[1] <= 23 then out.hours[r[1]] = r[2] or 0 end
        end
        return out
    end)
end

--- A run of days, both ends included: { from, to, hours = { [0..23] = seconds }, books = { { id, title, article
--- (Core.isArticle), secs, pages (its distinct pages), days (how many of the days it was read on) } } }, the one
--- read longest first.
function DB.rangeDetail(from_day, to_day, opts)
    local conn, now, mod = ready(opts)
    if not conn then return nil, now, mod end
    return guarded(conn, function()
        local function key(day)
            local y, m, dd = Core.civilFromDays(day)
            return string.format("%04d-%02d-%02d", y, m, dd)
        end
        from_day, to_day = math.floor(tonumber(from_day) or 0), math.floor(tonumber(to_day) or 0)
        -- The index is on start_time: two days either side in UTC covers every time zone.
        local lo, hi = (from_day - 2) * Core.SECONDS_PER_DAY, (to_day + 3) * Core.SECONDS_PER_DAY
        local function where(col)
            return string.format("%s >= %d AND %s < %d AND %s BETWEEN '%s' AND '%s'", col, lo, col, hi, dayExpr(mod, col),
                key(from_day), key(to_day))
        end
        local out = { from = from_day, to = to_day, hours = {}, books = {} }
        for _i, r in ipairs(rows(conn, string.format(
            "SELECT b.id, b.title, b.authors, SUM(p.duration) AS secs, COUNT(DISTINCT p.page), COUNT(DISTINCT %s) " ..
            "FROM page_stat_data p JOIN book b ON b.id = p.id_book WHERE %s GROUP BY b.id HAVING SUM(p.duration) > 0 " ..
            "ORDER BY secs DESC, b.id", dayExpr(mod, "p.start_time"), where("p.start_time")))) do
            out.books[#out.books + 1] = { id = r[1], title = Core.cleanTitle(r[2]), article = Core.isArticle(r[3]),
                secs = r[4] or 0, pages = r[5] or 0, days = r[6] or 0 }
        end
        for _i, r in ipairs(rows(conn, string.format(
            "SELECT CAST(strftime('%%H', start_time, 'unixepoch', '%s') AS INTEGER) AS h, SUM(duration) " ..
            "FROM page_stat_data WHERE %s GROUP BY h", mod, where("start_time")))) do
            if r[1] and r[1] >= 0 and r[1] <= 23 then out.hours[r[1]] = r[2] or 0 end
        end
        return out
    end)
end

--- A book's days: { [day] = { secs, pages } }, and how many of them count (a whole minute or more).
function DB.bookDays(id, opts)
    local conn, now, mod = ready(opts)
    if not conn then return nil, now, mod end
    return guarded(conn, function()
        local days, counted = {}, 0
        for _i, r in ipairs(rows(conn, string.format(
            "SELECT %s AS d, SUM(duration), COUNT(DISTINCT page) FROM page_stat_data WHERE id_book = %d GROUP BY d",
            dayExpr(mod), tonumber(id) or -1))) do
            local day = Core.parseDay(r[1])
            if day and (r[2] or 0) > 0 then
                days[day] = { secs = r[2], pages = r[3] or 0 }
                if r[2] >= Core.COUNTED_SECONDS then counted = counted + 1 end
            end
        end
        return days, counted
    end)
end

--- A book the reader marked Finished is finished, whatever page the statistics saw last (Asir, Dec 28, of an AMBOSS
--- article he had finished: "Makes it seem like I'm only half done but in reality I finished"; its card said 50%,
--- page 113 of 225, about 46 min left, "LAST READ"). KOReader's statistics call a book finished only when a page read
--- for a few seconds was its last, and the pages past the place read last (skimmed, or only turned past to the
--- end-of-book page that marks the book finished) leave no row, so the row read last is where the reading stopped,
--- here the half way point. The book's own status ("Mark as finished", the end-of-book page, Bookshelf) is what the
--- reader means by Finished, and what his Anki flow goes by.
--- `lookup(want)` gives { [md5] = { status, modified } } for { [md5] = true } (Files.statuses). Books with the status
--- "complete" get: finished = the day the status was set (a day a row reached the last page keeps its own), progress 1,
--- the last page as their page, and a place in the year's tally. Nothing else about them changes. A failing lookup
--- changes nothing. Returns how many books were marked.
function DB.applyStatus(data, lookup)
    if not (type(data) == "table" and type(data.books) == "table" and type(lookup) == "function") then return 0 end
    local want = {}
    for _i, b in ipairs(data.books) do
        if type(b.md5) == "string" and b.md5 ~= "" then want[b.md5] = true end
    end
    if next(want) == nil then return 0 end
    local ok, got = pcall(lookup, want)
    if not (ok and type(got) == "table") then return 0 end
    local n = 0
    for _i, b in ipairs(data.books) do
        local s = type(b.md5) == "string" and got[b.md5] or nil
        if type(s) == "table" then
            b.status = s.status
            if s.status == "complete" then
                if b.finished == nil then b.finished = Core.parseDay(s.modified) or b.last end
                b.progress = 1
                if (b.total or 0) > 0 then b.page = b.total end
                if data.tally and b.finished then data.tally:addFinished(b.finished, b.id, b.title, b.article) end
                n = n + 1
            end
        end
    end
    if n > 0 and data.tally and type(data.tally.settle) == "function" then data.tally:settle() end
    return n
end

return DB
