-- Bookshelf's Reading streak card and Reading Stats give the same streak (item 197; Asir, Dec 29: "Why is the menu
-- saying reading streak 24 days. But when I open stats it says 23").
--   KO_EXTRA_PLUGINS="<bookshelf.koplugin>" tools/crossplay/headless/run.sh tools/crossplay/headless/streak_card_test.lua SHOTS 90
-- KOReader's own statistics database gets his kind of history: 23 days read, and a first day of 36 seconds.
local UIManager = require("ui/uimanager")
local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    io.stderr:write(string.format("CHECK %-84s %s %s\n", name, ok and "PASS" or "FAIL", tostring(extra or "")))
    if not ok then failed = failed + 1 end
end
local real_time, ahead = os.time, 0
os.time = function(t) if t then return real_time(t) end return real_time() + ahead end

local function db(fn)
    local conn = require("lua-ljsqlite3/init").open(require("datastorage"):getSettingsDir() .. "/statistics.sqlite3")
    local ok, err = pcall(fn, conn)
    conn:close()
    if not ok then error(err) end
end
local page = 0
--- `secs` of reading `ago` days before today, at noon local time.
local function read(conn, ago, secs, hour)
    local t = os.date("*t")
    page = page + 1
    conn:exec(string.format("INSERT INTO page_stat_data (id_book, page, start_time, duration, total_pages) VALUES (1, %d, %d, %d, 5000)",
        page, real_time({ year = t.year, month = t.month, day = t.day - ago, hour = hour or 0, min = page % 60 }), secs))
end

local def
local function texts(w, out, seen)
    out, seen = out or {}, seen or {}
    if type(w) ~= "table" or seen[w] then return out end
    seen[w] = true
    if type(w.text) == "string" then out[#out + 1] = w.text end
    for i = 1, #w do texts(w[i], out, seen) end
    for _i, k in ipairs({ "widget", "content" }) do texts(rawget(w, k), out, seen) end
    return out
end
--- What the card says once its count in the background is through: "current/best".
local function card(done)
    ahead = ahead + 4000 -- past the time the card keeps its figures for
    def.render({ width = 900, scale = 100, refresh = function()
        UIManager:nextTick(function()
            local w = def.render({ width = 900, scale = 100 })
            local t = table.concat(texts(w), " | ")
            local n = {}
            for v in t:gmatch("(%d+) |  day") do n[#n + 1] = v end
            done(tonumber(n[1]), tonumber(n[2]), t)
        end)
    end })
end
local function stats()
    local DB, Core = require("shelf/items/readingstats/db"), require("shelf/items/readingstats/core")
    local all = assert(DB.loadAll({ now = real_time() }))
    return all.tally:streak(), Core.records(all.days, all.today).longest.len
end
local function same(name, want, want_best, after)
    card(function(current, best, text)
        local s, sb = stats()
        check(name .. ": Reading Stats " .. want .. ", best " .. want_best, s == want and sb == want_best, s .. "/" .. sb)
        check("... and Bookshelf's card says the same", current == want and (best == nil or best == want_best), text)
        after()
    end)
end
local function finish()
    io.stderr:write(string.format("%d checks, %d failed\n", checks, failed))
    io.stderr:write(failed == 0 and "STREAK CARD PASS\n" or ("STREAK CARD FAIL " .. failed .. "\n"))
    UIManager:quit()
end

UIManager:scheduleIn(2, function()
    local ok, err = pcall(function()
        db(function(conn)
            conn:exec("DELETE FROM page_stat_data")
            conn:exec("DELETE FROM book")
            conn:exec("INSERT INTO book (id, title, authors, pages, md5, highlights, notes) VALUES (1, 'Fixture', 'Writer', 5000, 'm', 0, 0)")
            for ago = 0, 22 do read(conn, ago, 40) read(conn, ago, 40) end
            read(conn, 23, 36)
            -- An older run of 30 days with one short day in it: 10 and 19 counted.
            for ago = 60, 89 do read(conn, ago, ago == 70 and 59 or 60) end
        end)
        def = require("lib/bookshelf_start_menu_modules").get("reading_streak")
        check("Bookshelf has its Reading streak card", type(def) == "table" and type(def.render) == "function")
        local Hooks = require("crossplay_hooks")
        local s = Hooks.state["bookshelf.streak"]
        check("the hook is in", s ~= nil and s.state == "ok", s and (s.state .. " " .. tostring(s.detail)))
    end)
    if not ok then check("setup", false, err) return finish() end
    same("his history", 23, 23, function()
        db(function(conn) read(conn, 23, 24, 1) end)
        same("24 seconds more on the first day (a sync brings them later)", 24, 24, function()
            db(function(conn) read(conn, 24, 10) read(conn, 25, 70) end)
            same("a short day in between ends the streak", 24, 24, function()
                db(function(conn) 
                    local d = os.date("*t")
                    conn:exec("DELETE FROM page_stat_data WHERE start_time < " .. real_time({ year = d.year, month = d.month, day = d.day - 10, hour = 0 }))
                end)
                ahead = ahead + 8 * 86400 -- Bookshelf counts from the start again once a week
                same("days deleted", 11, 11, function()
                    db(function(conn)
                        conn:exec("DELETE FROM page_stat_data")
                        for ago = 0, 3 do read(conn, ago, ago == 0 and 20 or 90) end
                    end)
                    ahead = ahead + 8 * 86400
                    same("only 20 seconds read today: the streak stands at yesterday's", 3, 3, finish)
                end)
            end)
        end)
    end)
end)
