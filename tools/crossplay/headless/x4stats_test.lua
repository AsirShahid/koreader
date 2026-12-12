-- X4 reading time into KOReader's statistics, headless (crossplay_x4stats.lua through CrossPlay:importX4Stats).
-- Fixture mode (default): a generated EPUB and a stub server (package.loaded["crossplay_net"], inherited by the
-- background job's fork). Live mode (X4_LIVE=1, X4_BOOKS="a.epub|b.epub", X4_SERVER/X4_USER/X4_KEY): the real
-- books and the real sync server, read only there.
-- Run: tools/crossplay/x4stats/run_e2e.sh [SHOTS]
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
local ReaderUI = require("apps/reader/readerui")
local FM = require("apps/filemanager/filemanager")
local SQ3 = require("lua-ljsqlite3/init")
local util = require("util")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-64s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local live = os.getenv("X4_LIVE") == "1"
local books = {}
for f in (os.getenv("X4_BOOKS") or ""):gmatch("[^|]+") do books[#books + 1] = f end
local db_path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
local cp = FM.instance.crossplay
local CrossPlay = getmetatable(cp).__index
local X4Stats = require("crossplay_x4stats")

local function q(sql, ...)
    local conn = SQ3.open(db_path)
    local stmt = conn:prepare(sql)
    local row = stmt:reset():bind(...):step()
    conn:close()
    return row
end
local function bookRow(md5)
    local r = q("SELECT id, pages, title FROM book WHERE md5 = ?;", md5)
    return r and { id = tonumber(r[1]), pages = tonumber(r[2]), title = r[3] }
end
local function totals(id, max_sec)
    local conn = SQ3.open(db_path)
    local p, t = conn:rowexec(string.format(
        "SELECT count(*), sum(d) FROM (SELECT min(sum(duration), %d) AS d FROM page_stat WHERE id_book = %d GROUP BY page);", max_sec, id))
    local raw = conn:rowexec(string.format("SELECT sum(duration) FROM page_stat_data WHERE id_book = %d;", id))
    local stored_t, stored_p = conn:rowexec(string.format("SELECT total_read_time, total_read_pages FROM book WHERE id = %d;", id))
    local lastp = conn:rowexec(string.format("SELECT max(page) FROM page_stat_data WHERE id_book = %d;", id))
    conn:close()
    return { pages = tonumber(p) or 0, seconds = tonumber(t) or 0, raw = tonumber(raw) or 0,
        stored_t = tonumber(stored_t) or 0, stored_p = tonumber(stored_p) or 0, max_page = tonumber(lastp) or 0 }
end

-- Open each book once in the reader (as the Verta does), so KOReader's statistics name it, then close it.
local md5s = {}
local function openNext(i, done)
    if i > #books then return done() end
    md5s[i] = util.partialMD5(books[i])
    ReaderUI:showReader(books[i])
    UIManager:scheduleIn(4, function()
        if ReaderUI.instance then ReaderUI.instance:onClose() end
        UIManager:scheduleIn(2, function() openNext(i + 1, done) end)
    end)
end

local function fixtureNet(md5)
    -- 4 X4 sessions under two X4-style keys (aliases), one seeded day total that must stay out, and a session
    -- for a book never opened here.
    local T0 = os.time() - 5 * 86400
    local lines = {
        string.format('{"doc":"%s","start":%d,"secs":1500,"tz":-300,"from":0,"to":0,"title":"Fixture"}', "aaaa0000aaaa0000aaaa0000aaaa0000", T0),
        string.format('{"doc":"%s","start":%d,"secs":1200,"tz":-300,"from":0,"to":0,"title":"Fixture"}', "aaaa0000aaaa0000aaaa0000aaaa0000", T0 + 7200),
        string.format('{"doc":"%s","start":%d,"secs":2400,"tz":0,"from":0,"to":0,"title":"Fixture"}', "bbbb1111bbbb1111bbbb1111bbbb1111", T0 + 86400),
        string.format('{"doc":"%s","start":%d,"secs":900,"tz":-300,"from":0,"to":0,"title":"Fixture"}', "dddd3333dddd3333dddd3333dddd3333", T0 + 2 * 86400),
        string.format('{"doc":"%s","start":%d,"secs":3600,"tz":1,"from":0,"to":0,"title":"Fixture"}', md5, T0 + 3 * 86400),
        string.format('{"doc":"%s","start":%d,"secs":600,"tz":-300,"from":0,"to":0,"title":"Elsewhere"}', "cccc2222cccc2222cccc2222cccc2222", T0 + 3600),
    }
    local tz = X4Stats.tzOffset()
    local days = {
        { day = X4Stats.day(T0, tz), syncs = 2, from = 0.02, to = 0.20 },
        { day = X4Stats.day(T0 + 2 * 86400, tz), syncs = 1, from = 0.30, to = 0.45 },
    }
    return {
        calls = {},
        download = function(self_or_url, ...)
            local target, dest = self_or_url, ...
            if type(self_or_url) == "table" then target, dest = ... end
            local fh = io.open(dest, "wb")
            fh:write(table.concat(lines, "\n") .. "\n")
            fh:close()
            return true
        end,
        -- As crosspoint-sync answers: the book's main key (here not the one KOReader computes: the MVP Machine's
        -- case on Dec 12), and in `requested` only the keys that were asked about.
        getJSON = function(target)
            local asked = {}
            for k in (target:match("documents=([^&]*)") or ""):gmatch("[^,]+") do asked[k] = true end
            local function req(list)
                local out = {}
                for _i, k in ipairs(list) do if asked[k] then out[#out + 1] = k end end
                return out
            end
            local books = {}
            local r1 = req({ "aaaa0000aaaa0000aaaa0000aaaa0000", "bbbb1111bbbb1111bbbb1111bbbb1111", md5, "dddd3333dddd3333dddd3333dddd3333" })
            if #r1 > 0 then books[#books + 1] = { document = "dddd3333dddd3333dddd3333dddd3333", requested = r1, days = days } end
            local r2 = req({ "cccc2222cccc2222cccc2222cccc2222" })
            if #r2 > 0 then books[#books + 1] = { document = "cccc2222cccc2222cccc2222cccc2222", requested = r2, days = {} } end
            return { books = books }
        end,
        expect_seconds = 1500 + 1200 + 2400 + 900,
    }
end

openNext(1, function()
    local rows = {}
    for i, f in ipairs(books) do
        rows[i] = bookRow(md5s[i])
        check("statistics named " .. f:match("[^/]+$"):sub(1, 40), rows[i] ~= nil and rows[i].pages and rows[i].pages > 0,
            rows[i] and string.format("id %d, %d pages, md5 %s", rows[i].id, rows[i].pages, md5s[i]:sub(1, 12)) or md5s[i])
    end
    if not rows[1] then
        io.stderr:write("X4STATS FAIL (no statistics row)\n")
        return UIManager:quit()
    end
    local before = {}
    for i, r in ipairs(rows) do before[i] = totals(r.id, 120) end

    local stub
    if live then
        local ks = require("luasettings"):open(DataStorage:getSettingsDir() .. "/kosync.lua")
        ks:saveSetting("settings", { custom_server = os.getenv("X4_SERVER"), username = os.getenv("X4_USER"), userkey = os.getenv("X4_KEY") })
        ks:flush()
    else
        stub = fixtureNet(md5s[1])
        package.loaded["crossplay_net"] = stub
        local ks = require("luasettings"):open(DataStorage:getSettingsDir() .. "/kosync.lua")
        ks:saveSetting("settings", { custom_server = "http://stub.invalid", username = "t", userkey = "k" })
        ks:flush()
    end
    -- What the Verta does: Tools > CrossPlay > Bring in reading time from the X4 (a background job).
    local NetworkMgr = require("ui/network/manager")
    NetworkMgr.isOnline = function() return true end
    local shown = {}
    local orig_show = UIManager.show
    UIManager.show = function(self, w, ...)
        if w and w.text then shown[#shown + 1] = tostring(w.text) end
        return orig_show(self, w, ...)
    end
    cp:importX4Stats(false)
    local t0 = os.time()
    local function wait()
        if require("crossplay_bg").running("x4stats") and os.time() - t0 < 120 then return UIManager:scheduleIn(1, wait) end
        UIManager:scheduleIn(1, function()
            local result = cp.settings.x4_stats_result or ""
            io.stderr:write("RESULT " .. result .. "\n")
            check("the job ran and reported", result ~= "" and not result:find("^failed"), result:sub(1, 120))
            local after = {}
            for i, r in ipairs(rows) do after[i] = totals(r.id, 120) end
            if not live then
                local add = after[1].raw - before[1].raw
                check("every measured second added (seeded day total left out)", add == stub.expect_seconds, add .. " s")
                check("KOReader's capped total counts all of it", after[1].seconds - before[1].seconds == stub.expect_seconds,
                    (after[1].seconds - before[1].seconds) .. " s over " .. (after[1].pages - before[1].pages) .. " pages")
                check("book totals updated as the plugin computes them", after[1].stored_t == after[1].seconds and after[1].stored_p == after[1].pages)
                check("not on the last page (the X4 never reached the end)", after[1].max_page < rows[1].pages, after[1].max_page .. " < " .. rows[1].pages)
                check("a book never opened here waits", result:find("Elsewhere waits until it is opened", 1, true) ~= nil)
                -- Per local day, as KOReader's calendar groups them.
                local conn = SQ3.open(db_path)
                local stmt = conn:prepare("SELECT count(DISTINCT date(start_time, 'unixepoch', 'localtime')) FROM page_stat_data WHERE id_book = ?;")
                local ndays = tonumber(stmt:reset():bind(rows[1].id):step()[1])
                conn:close()
                check("reading spread over the sessions' days (3)", ndays >= 3, ndays .. " days (fixture opening adds today's)")
                check("the result was shown", shown[#shown] and shown[#shown]:find("Reading time from the X4", 1, true) ~= nil)
                -- Again: nothing twice.
                cp:importX4Stats(false)
                local t1 = os.time()
                local function wait2()
                    if require("crossplay_bg").running("x4stats") and os.time() - t1 < 60 then return UIManager:scheduleIn(1, wait2) end
                    UIManager:scheduleIn(1, function()
                        local again = totals(rows[1].id, 120)
                        check("a second run adds nothing", again.raw == after[1].raw, (cp.settings.x4_stats_result or ""):sub(1, 100))
                        check("and says so", (cp.settings.x4_stats_result or ""):find("0 new X4 session", 1, true) ~= nil
                            and (cp.settings.x4_stats_result or ""):find("4 already here", 1, true) ~= nil)
                        -- The Reading Stats app reads the same database.
                        local RS = require("shelf/items/readingstats/db")
                        local tally, why = RS.load()
                        local shown_s = 0
                        for _d, secs in pairs(tally and tally.seconds or {}) do shown_s = shown_s + secs end
                        local conn = SQ3.open(db_path)
                        local all_s = tonumber(conn:rowexec("SELECT sum(duration) FROM page_stat_data;")) or 0
                        conn:close()
                        check("Reading Stats app counts the X4's minutes too", tally ~= nil and shown_s == all_s and shown_s >= stub.expect_seconds,
                            tally and string.format("%d of %d s in its days", shown_s, all_s) or tostring(why))
                        io.stderr:write(failed == 0 and "X4STATS PASS\n" or ("X4STATS FAIL " .. failed .. "\n"))
                        UIManager:quit()
                    end)
                end
                return wait2()
            end
            for i, r in ipairs(rows) do
                io.stderr:write(string.format("LIVE %s: before %d min / %d pages, after %d min / %d pages (raw %d s), max page %d of %d\n",
                    r.title, math.floor(before[i].seconds / 60 + 0.5), before[i].pages, math.floor(after[i].seconds / 60 + 0.5),
                    after[i].pages, after[i].raw, after[i].max_page, r.pages))
            end
            -- The Reading Stats app, as it will look on the reader.
            if not FM.instance then FM:showFiles(DataStorage:getDataDir()) end
            UIManager:scheduleIn(2, function()
                local shelf = FM.instance and FM.instance.shelf
                for _i, desc in ipairs(shelf and shelf:items("apps") or {}) do
                    if desc.id == "readingstats" then pcall(function() shelf:openItem(desc) end) end
                end
            end)
            UIManager:scheduleIn(5, function()
                for k = #UIManager._window_stack, 1, -1 do
                    local w = UIManager._window_stack[k].widget
                    if getmetatable(w) == require("ui/widget/infomessage") then UIManager:close(w) end
                end
                UIManager:setDirty("all", "full")
                UIManager:forceRePaint()
                require("device").screen:shot(os.getenv("KO_SHOTS") .. "/reading-stats.png")
                io.stderr:write(failed == 0 and "X4STATS PASS\n" or ("X4STATS FAIL " .. failed .. "\n"))
                UIManager:quit()
            end)
        end)
    end
    wait()
end)
