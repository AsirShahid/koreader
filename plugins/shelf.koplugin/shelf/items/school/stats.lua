--[[--
Time in a study guide, in KOReader's own reading statistics (Asir, Jan 1: "Does it count for reading stats?").

KOReader times only the books it opens itself, and School draws its own pages. So a guide section read here goes into
settings/statistics.sqlite3 as an article, as an AMBOSS article does: Reading Stats, the streak and the other readers
(crossplay_x4stats.lua up, crossplay_history.lua down) then have it without knowing about School.

  * A section is one title, "PHD Exam 1 §2 Stones", by "School" (readingstats/core.lua takes that author for articles).
    There is no file to take an md5 of, so it is made from the exam and the section: the same on every reader.
  * A page counts as KOReader counts it: from min_sec, and no more than max_sec. Nothing when its statistics are off.
  * Only reading: not the questions, not "Test me", not the page that only lists the question banks.
  * Of the starred cards alone the time counts, but their last page does not make the section read.

Rows are kept while pages turn and written when the guide is left, on a sleep, and when somebody is about to read the
database (Stats.flush: Reading Stats, Sync & update).
]]

local logger = require("logger")

local Stats = { AUTHOR = "School", MAX_SECTIONS = 99, now = os.time }
local cur         -- the page on the screen: { md5, title, page, total, from }
local waiting = {} -- rows not in the database yet

function Stats.md5(id, n) return require("ffi/sha2").md5("crossplay school guide " .. id .. " " .. n) end
function Stats.title(pack, n) return pack.title .. " \u{00A7}" .. n .. " " .. pack.secs[n].title end

--- The guide section a title of the statistics stands for: { exam, sec, open = "guide" }, or nil.
function Stats.find(md5)
    for _i, p in ipairs(type(md5) == "string" and require("shelf/items/school/data").manifest().packs or {}) do
        for n = 1, Stats.MAX_SECTIONS do
            if Stats.md5(p.id, n) == md5:lower() then return { exam = p.id, sec = n, open = "guide" } end
        end
    end
end

local function settings()
    local s = G_reader_settings:readSetting("statistics") or {}
    return s.is_enabled ~= false, tonumber(s.min_sec) or 5, tonumber(s.max_sec) or 120
end

local function stop()
    local c = cur
    cur = nil
    if not c then return end
    local on, min, max = settings()
    local secs = Stats.now() - c.from
    if on and secs >= min then
        c.secs = math.min(secs, max)
        waiting[#waiting + 1] = c
    end
end

--- This page is on the screen now. Called at every paint: the same page again changes nothing.
function Stats.at(pack, n, page, total, star)
    if star then total = total + 1 end
    local md5 = Stats.md5(pack.id, n)
    if cur and cur.md5 == md5 and cur.page == page and cur.total == total then return end
    stop()
    cur = { md5 = md5, title = Stats.title(pack, n), page = page, total = total, from = Stats.now() }
end

local function write(conn)
    local num = function(sql) return tonumber((conn:rowexec(sql))) end
    if num("SELECT count(*) FROM sqlite_master WHERE name IN ('book', 'page_stat_data');") < 2 then return end
    conn:exec("BEGIN IMMEDIATE;")
    local ok, err = pcall(function()
        local find = conn:prepare("SELECT id FROM book WHERE md5 = ? ORDER BY id DESC LIMIT 1;")
        local new = conn:prepare("INSERT INTO book (title, authors, notes, last_open, highlights, pages, series, language, md5, total_read_time, total_read_pages) VALUES (?, ?, 0, ?, 0, ?, 'N/A', 'N/A', ?, 0, 0);")
        local upd = conn:prepare("UPDATE book SET title = ?, last_open = max(coalesce(last_open, 0), ?), pages = ? WHERE id = ?;")
        local row = conn:prepare("INSERT OR IGNORE INTO page_stat_data (id_book, page, start_time, duration, total_pages) VALUES (?, ?, ?, ?, ?);")
        local ids = {}
        for _i, r in ipairs(waiting) do
            local have = find:reset():bind(r.md5):step()
            local id = have and tonumber(have[1])
            if not id then
                new:reset():bind(r.title, Stats.AUTHOR, r.from, r.total, r.md5):step()
                id = num("SELECT last_insert_rowid();")
            end
            upd:reset():bind(r.title, r.from + r.secs, r.total, id):step()
            row:reset():bind(id, r.page, r.from, r.secs, r.total):step()
            ids[id] = true
        end
        for _i, s in ipairs({ find, new, upd, row }) do s:close() end
        for id in pairs(ids) do
            conn:exec(string.format("UPDATE book SET (total_read_pages, total_read_time) = "
                .. "(SELECT count(DISTINCT page), coalesce(sum(duration), 0) FROM page_stat WHERE id_book = %d) WHERE id = %d;", id, id))
        end
    end)
    conn:exec(ok and "COMMIT;" or "ROLLBACK;")
    if not ok then error(err, 0) end
end

local function save()
    if #waiting == 0 then return end
    local path = require("datastorage"):getSettingsDir() .. "/statistics.sqlite3"
    -- KOReader makes the database. Without one its statistics were never on.
    if require("libs/libkoreader-lfs").attributes(path, "mode") ~= "file" then waiting = {} return end
    local ok, err = pcall(function()
        local conn = require("lua-ljsqlite3/init").open(path)
        conn:set_busy_timeout(1000)
        local okw, errw = pcall(write, conn)
        conn:close()
        if not okw then error(errw, 0) end
    end)
    if ok then waiting = {}
    else logger.warn("School: reading time kept for the next try:", err) end
end

--- The guide is no longer on the screen (left, covered by questions, asleep).
function Stats.leave()
    stop()
    save()
end

--- What was read until now goes in, and the page goes on counting.
function Stats.flush()
    local c = cur
    Stats.leave()
    if c then cur = { md5 = c.md5, title = c.title, page = c.page, total = c.total, from = Stats.now() } end
end

return Stats
