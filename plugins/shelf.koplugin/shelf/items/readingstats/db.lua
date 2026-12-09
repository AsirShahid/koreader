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
            "SELECT b.id, b.title, strftime('%%Y-%%m-%%d', MIN(p.start_time), 'unixepoch', '%s') " ..
            "FROM page_stat_data p JOIN book b ON b.id = p.id_book " ..
            "WHERE p.total_pages > 0 AND p.page >= p.total_pages AND p.start_time >= %d AND p.start_time <= %d " ..
            "AND strftime('%%Y', p.start_time, 'unixepoch', '%s') = '%04d' GROUP BY b.id",
            mod, now - 368 * Core.SECONDS_PER_DAY, to, mod, year))) do
            local day = Core.parseDay(r[3])
            if day then tally:addFinished(day, r[1], Core.cleanTitle(r[2])) end
        end
        tally:settle()
        return tally
    end)
    conn:close()
    if not ok then return nil, "unreadable", "The statistics database could not be read: " .. tostring(a):gsub("\n.*", "") end
    return a, b, c
end

return DB
