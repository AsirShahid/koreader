-- Sync & update (crossplay_syncall.lua), headless, against a stub server.
--   * one Wi-Fi question and one Wi-Fi hold for the whole run; Wi-Fi's own jobs (books, X4, log, AMBOSS) held back;
--   * the GitHub update check first, before anything is synced (this stub answers with an older release, so no
--     question is asked and the last stage reports the newest version; the question itself: syncall_update_test);
--   * then the stages in order: progress (queued positions sent), books, AMBOSS, reading time (both ways), news,
--     the one-time English dictionary (fetched from its own address, no login headers; later runs leave it), log;
--   * reading time up: this reader's own page rows only, the X4's imported rows left out, nothing sent twice;
--   * one summary at the end; when this action turned Wi-Fi on, it offers to turn it off;
--   * a failing stage does not stop the others; a second run with Wi-Fi already on asks nothing;
--   * a lecture plan that does not come is asked for once more, and the AMBOSS line is then not finished and
--     names the day of the plan the shelf still shows, whatever went up (item 148);
--   * the menu row, the Dispatcher action and the Bookshelf start-menu row.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/sync_all_test.lua SHOTS 240
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
local Device = require("device")
local Event = require("ui/event")
local FM = require("apps/filemanager/filemanager")
local SQ3 = require("lua-ljsqlite3/init")
local rapidjson = require("rapidjson")
local util = require("util")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-70s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function finish()
    io.stderr:write(failed == 0 and "SYNCALL PASS\n" or ("SYNCALL FAIL " .. failed .. "\n"))
    UIManager:quit()
end
local function waitFor(cond, timeout_s, cb)
    local t0 = os.time()
    local function poll()
        if cond() then return cb(true) end
        if os.time() - t0 > timeout_s then return cb(false) end
        UIManager:scheduleIn(0.2, poll)
    end
    poll()
end

local shots = os.getenv("KO_SHOTS") or "."
local calls_path = shots .. "/syncall-calls.txt"
os.remove(calls_path)
local function record(line)
    local fh = io.open(calls_path, "a")
    if fh then fh:write(line, "\n") fh:close() end
end
local function calls()
    local out = {}
    local fh = io.open(calls_path, "r")
    if fh then for l in fh:lines() do out[#out + 1] = l end fh:close() end
    return out
end
local function firstIndex(list, pattern, from)
    for i = from or 1, #list do if list[i]:find(pattern, 1, true) then return i end end
end
local function countOf(list, pattern)
    local n = 0
    for _i, l in ipairs(list) do if l:find(pattern, 1, true) then n = n + 1 end end
    return n
end

-- Fixture data ---------------------------------------------------------------------------------------------
local now = os.time()
local MD5_A = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
local T0 = now - 3600            -- this reader's own reading: 3 pages
local X0 = now - 7200            -- an X4 session imported earlier: 2 page rows inside it
local server = "http://stub.invalid"
local book_bytes = string.rep("B", 2048)
local manifest_fails = false
local posted = {}                -- bodies of POST /stats/koreader (parent process only: the stats stage posts from
                                 -- a subprocess, so the bodies also go to a file)
local posted_path = shots .. "/syncall-posted.jsonl"
os.remove(posted_path)

-- The stub server: the shared crossplay_net table, so modules that captured it at load see it too, and a forked
-- subprocess inherits it.
local Net = require("crossplay_net")
-- The lecture plan: made on Dec 21 (the reader's own time zone), and not reached in run 2.
local PLAN_AT = os.time({ year = 2026, month = 12, day = 21, hour = 12 })
local plan_fails = false
-- The English dictionary the stage fetches: a small archive shaped like the real one, under the real bookname.
local Dict = require("crossplay_dict")
local dict_tar = shots .. "/syncall-dict.tar.gz"
dofile((os.getenv("CROSSPLAY_ROOT") or "/home/ubuntu/projects/koreader") .. "/tools/crossplay/dict/fixtures.lua")
    .generalTarball(dict_tar, Dict.GENERAL.bookname, { { "lantern", "a lamp in a case" } })
Net.getJSON = function(target, _headers, tag)
    record("GET " .. tostring(tag) .. " " .. target)
    if target:find("/inbox/manifest", 1, true) then
        if manifest_fails then return nil, "HTTP 500" end
        return { books = { { id = 1, path = "Sync All Book.epub", url = "/inbox/file/1", bytes = #book_bytes,
            title = "Sync All Book" } } }
    end
    if target:find("/inbox/amboss/plan", 1, true) then
        -- Run 2: the plan does not come, the way the reader's own crossplay_net reports a timeout.
        if plan_fails then return nil, "no answer in 10 s", { timeout = true, connected = false } end
        return { lectures = {}, generated_at = PLAN_AT }
    end
    if target:find("/inbox/school/manifest", 1, true) then return { schema = 1, packs = {} } end
    if target:find("/api/v1/stats/activity/books", 1, true) then
        return { books = { { document = MD5_A, requested = { MD5_A }, days = {} } } }
    end
    if target:find("api.github.com/repos/AsirShahid/koreader/releases", 1, true) then
        return { { tag_name = "crossplay-v0.0.1", draft = false, prerelease = false, body = "test notes",
            assets = { { name = "crossplay-plugins.zip", size = 10,
                browser_download_url = "http://stub.invalid/crossplay-plugins.zip" } } } }
    end
    return nil, "HTTP 404"
end
Net.putJSON = function(target, body, _headers, tag)
    record("PUT " .. tostring(tag) .. " " .. target)
    if target:find("/inbox/log", 1, true) then return { ok = true } end
    if target:find("/inbox/amboss/", 1, true) then return { ok = true } end
    return nil, "HTTP 404"
end
Net.postJSON = function(target, body, _headers, tag)
    record("POST " .. tostring(tag) .. " " .. target)
    local fh = io.open(posted_path, "a")
    if fh then fh:write(body, "\n") fh:close() end
    if target:find("/api/v1/stats/koreader", 1, true) then
        local ok, b = pcall(rapidjson.decode, body)
        return { version = 1, document = ok and b.book and b.book.md5, accepted = ok and #b.pages or 0, records = 1 }
    end
    return nil, "HTTP 404", 404
end
Net.download = function(target, dest, _headers, _expected, tag)
    record("DOWNLOAD " .. tostring(tag) .. " " .. target)
    if target == Dict.GENERAL.url then
        record("DICT headers=" .. tostring(_headers ~= nil and next(_headers) ~= nil))
        local src = assert(io.open(dict_tar, "rb"))
        local out = assert(io.open(dest, "wb"))
        out:write(src:read("*a"))
        src:close()
        out:close()
        return true, nil, nil
    end
    local fh = io.open(dest, "wb")
    if target:find("/sessions/export", 1, true) then
        -- One measured X4 session (already imported: rows inside it exist) and one seeded day total (tz = 1).
        fh:write(rapidjson.encode({ doc = MD5_A, start = X0, secs = 300, tz = 300, from = 0, to = 0, title = "Verta Book" }), "\n")
        fh:write(rapidjson.encode({ doc = MD5_A, start = X0 - 86400, secs = 900, tz = 1, from = 0, to = 0, title = "Verta Book" }), "\n")
    else
        fh:write(book_bytes)
    end
    fh:close()
    return true, nil, nil
end

-- Progress sync: a logged-in account and an async client like the real one (callbacks on a later tick).
local ks = require("luasettings"):open(DataStorage:getSettingsDir() .. "/kosync.lua")
ks:saveSetting("settings", { custom_server = server, username = "t", userkey = "k" })
ks:flush()
package.loaded["KOSyncClient"] = {
    new = function(cls, o) return setmetatable(o or {}, { __index = cls }) end,
    update_progress = function(_self, _u, _k, document, _meta, progress, _pct, _dev, _devid, cb)
        record("KOSYNC update " .. tostring(document) .. " " .. tostring(progress))
        UIManager:nextTick(function() cb(true, 200, {}) end)
    end,
    get_progress = function(_self, _u, _k, document, cb)
        record("KOSYNC get " .. tostring(document))
        UIManager:nextTick(function() cb(true, {}) end) -- KOSyncClient:get_progress calls back (ok, body)
    end,
}
local KOSyncQueue = require("KOSyncQueue")
KOSyncQueue:clear()
KOSyncQueue:push({ document = "cccccccccccccccccccccccccccccccc", progress = "/body/DocFragment[2]", percentage = 0.2,
    device = "PB635", device_id = "dev1" })

-- AMBOSS: one queued action.
local Store = require("amboss_store")
os.remove(Store.stateDir() .. "/action_queue.json")
Store.queueAction("request_article", { query = "Kawasaki disease" })

-- KOReader's statistics: a book, this reader's 3 page rows and the 2 rows an earlier X4 import added.
local db_path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
do
    local conn = SQ3.open(db_path)
    conn:exec([[
        CREATE TABLE IF NOT EXISTS book (id integer PRIMARY KEY autoincrement, title text, authors text, notes integer,
            last_open integer, highlights integer, pages integer, series text, language text, md5 text,
            total_read_time integer, total_read_pages integer);
        CREATE TABLE IF NOT EXISTS page_stat_data (id_book integer, page integer NOT NULL DEFAULT 0,
            start_time integer NOT NULL DEFAULT 0, duration integer NOT NULL DEFAULT 0, total_pages integer NOT NULL DEFAULT 0,
            UNIQUE (id_book, page, start_time));
        CREATE TABLE IF NOT EXISTS numbers (number INTEGER PRIMARY KEY);
        INSERT OR IGNORE INTO numbers VALUES (1), (2), (3), (4);
        CREATE VIEW IF NOT EXISTS page_stat AS
            SELECT id_book, first_page + idx - 1 AS page, start_time, duration / (last_page - first_page + 1) AS duration
            FROM (SELECT id_book, page, total_pages, pages, start_time, duration,
                ((page - 1) * pages) / total_pages + 1 AS first_page,
                max(((page - 1) * pages) / total_pages + 1, (page * pages) / total_pages) AS last_page, idx
                FROM page_stat_data JOIN book ON book.id = id_book
                JOIN (SELECT number as idx FROM numbers) AS N ON idx <= (last_page - first_page + 1));
    ]])
    conn:exec("DELETE FROM page_stat_data; DELETE FROM book;")
    conn:exec(string.format([[INSERT INTO book (id, title, authors, pages, md5, last_open, total_read_time, total_read_pages)
        VALUES (1, 'Verta Book', 'A. Author', 100, '%s', %d, 0, 0), (2, 'No Fingerprint', 'B', 50, NULL, %d, 0, 0);]], MD5_A, now, now))
    for i = 0, 2 do
        conn:exec(string.format("INSERT INTO page_stat_data VALUES (1, %d, %d, 50, 100);", i + 1, T0 + i * 60))
    end
    conn:exec(string.format("INSERT INTO page_stat_data VALUES (1, 10, %d, 100, 100);", X0))
    conn:exec(string.format("INSERT INTO page_stat_data VALUES (1, 11, %d, 100, 100);", X0 + 100))
    conn:exec(string.format("INSERT INTO page_stat_data VALUES (2, 1, %d, 40, 50);", T0))
    conn:close()
end

-- The device log to send.
local log_path = shots .. "/syncall-crash.log"
do
    local fh = io.open(log_path, "w")
    fh:write("12/14/26-10:00:00 INFO  CrossPlay: start plugins=test\n12/14/26-10:00:01 INFO  a second line\n")
    fh:close()
end

-- Wi-Fi: off at first; turning it on announces NetworkConnected as KOReader does.
local NetworkMgr = require("ui/network/manager")
local net = { online = false, wifi = false, enabled = 0, disabled = 0 }
NetworkMgr.isOnline = function() return net.online end
NetworkMgr.isConnected = function() return net.online end
NetworkMgr.isWifiOn = function() return net.wifi end
NetworkMgr.enableWifi = function(_self, cb)
    net.enabled = net.enabled + 1
    net.online, net.wifi = true, true
    UIManager:broadcastEvent(Event:new("NetworkConnected"))
    if cb then UIManager:nextTick(cb) end
end
NetworkMgr.disableWifi = function(_self, cb)
    net.disabled = net.disabled + 1
    net.online, net.wifi = false, false
    if cb then cb() end
end
NetworkMgr.runWhenOnline = function(_self, cb) if net.online then return cb() end end

-- What is shown, and the Wi-Fi question answered with a tap on its OK.
local shown = {}
local orig_show = UIManager.show
UIManager.show = function(self, widget, ...)
    shown[#shown + 1] = widget
    return orig_show(self, widget, ...)
end
local function wifiQuestions()
    local n = 0
    for _i, w in ipairs(shown) do
        if type(w.text) == "string" and w.text:find("Turn on Wi-Fi", 1, true) then n = n + 1 end
    end
    return n
end

-- Background jobs started meanwhile, and Wi-Fi holds.
local Bg = require("crossplay_bg")
local bg_started = {}
local orig_bg_start = Bg.start
Bg.start = function(name, ...)
    bg_started[#bg_started + 1] = name
    return orig_bg_start(name, ...)
end
local WifiSaver = require("crossplay_wifisaver")
local holds = {}
local orig_hold, orig_release = WifiSaver.hold, WifiSaver.release
WifiSaver.hold = function(key) holds[#holds + 1] = "hold " .. tostring(key) return orig_hold(key) end
WifiSaver.release = function(key) holds[#holds + 1] = "release " .. tostring(key) return orig_release(key) end
local amboss_auto = 0
local orig_sync = Store.syncWithServer
Store.syncWithServer = function(...) amboss_auto = amboss_auto + 1 return orig_sync(...) end

UIManager:scheduleIn(2, function()
    local InfoMessage = require("ui/widget/infomessage")
    for i = #UIManager._window_stack, 1, -1 do
        local e = UIManager._window_stack[i]
        if e and getmetatable(e.widget) == InfoMessage then UIManager:close(e.widget) end
    end
    local fm = FM.instance
    local cp = fm and fm.crossplay
    check("CrossPlay is loaded in the library", cp ~= nil)
    local okS, SyncAll = pcall(require, "crossplay_syncall")
    check("crossplay_syncall module", okS and type(SyncAll) == "table", not okS and tostring(SyncAll) or nil)
    if not (cp and okS) then return finish() end

    -- Menu row first in CrossPlay, Dispatcher action, Bookshelf start menu.
    local items = {}
    cp:addToMainMenu(items)
    local first = items.crossplay and items.crossplay.sub_item_table and items.crossplay.sub_item_table[1]
    local first_text = first and (first.text or (first.text_func and first.text_func())) or ""
    check("first row of Settings > CrossPlay is Sync & update now", first_text:find("Sync & update now", 1, true) == 1, first_text)
    local Dispatcher = require("dispatcher")
    local registered = {}
    local orig_reg = Dispatcher.registerAction
    Dispatcher.registerAction = function(self, name, def) registered[name] = def return orig_reg(self, name, def) end
    cp:onDispatcherRegisterActions()
    Dispatcher.registerAction = orig_reg
    check("Dispatcher action crossplay_sync_all (for Hold Home)", registered.crossplay_sync_all ~= nil
        and registered.crossplay_sync_all.event == "CrossPlaySyncAll" and registered.crossplay_sync_all.general == true)
    local okM, Model = pcall(require, "lib/bookshelf_start_menu_model")
    if okM and type(Model) == "table" and Model.load then
        local Home = require("crossplay_home")
        -- From a menu without it (the start may have added it already), as on a device updated from 0.3.
        local start_list = Model.load()
        Model.removeById(start_list, "cp_syncall")
        Model.save(start_list)
        G_reader_settings:saveSetting("crossplay_bookshelf_shortcuts_rev", 2)
        local added = Home.addBookshelfShortcuts3()
        local list = Model.load()
        local pos = (list[1] and list[1].type == "module") and 2 or 1
        check("Bookshelf start menu: Sync & update is the first row", added and list[pos] and list[pos].id == "cp_syncall"
            and list[pos].action and list[pos].action.crossplay_sync_all == true, list[pos] and tostring(list[pos].id))
        Model.removeById(list, "cp_syncall")
        Model.save(list)
        check("... once: removing it later is respected", Home.addBookshelfShortcuts3() == false)
        -- Rev 4: nothing to fold once there is no old Sync books row (the test menu never had one).
        check("rev 4: no Sync books row, nothing to change", Home.addBookshelfShortcuts4() == false
            and Model.findById(Model.load(), "cp_syncall") == nil)
    else
        check("Bookshelf start menu model available", false, tostring(Model))
    end

    -- Wi-Fi's own jobs on connecting, measured directly: what onNetworkConnected schedules (not run: the stub keeps
    -- them), first while nothing is going on, then while Sync & update is busy; then the kept jobs fired while busy.
    local CP = getmetatable(cp)
    cp.settings.send_log = true
    local function connectJobs()
        CP.last_auto, CP.last_news_auto, CP.last_x4_auto, CP.last_log_upload, CP.log_scheduled = nil, nil, nil, nil, false
        cp.settings.last_check = nil
        local kept = {}
        local orig_si = UIManager.scheduleIn
        UIManager.scheduleIn = function(self, s, fn, ...)
            if fn ~= WifiSaver.check_fn then kept[#kept + 1] = fn return end
            return orig_si(self, s, fn, ...)
        end
        pcall(cp.onNetworkConnected, cp)
        UIManager.scheduleIn = orig_si
        CP.log_scheduled = false
        return kept
    end
    local idle_jobs = connectJobs()
    check("control: Wi-Fi connecting schedules its own jobs when idle", #idle_jobs >= 2, tostring(#idle_jobs))
    SyncAll.pending_until = os.time() + 60
    local busy_jobs = connectJobs()
    check("while Sync & update is busy, connecting schedules none", #busy_jobs == 0, tostring(#busy_jobs))
    local bg_before = #bg_started
    for _i, fn in ipairs(idle_jobs) do pcall(fn) end
    check("jobs scheduled before the tap do nothing when they fire during it", #bg_started == bg_before,
        table.concat(bg_started, ", "))
    SyncAll.pending_until = nil

    -- Run 1: Wi-Fi off, the reader in the library.
    Device.model = "PB635"
    cp.settings.books_dir = DataStorage:getDataDir() .. "/syncall-books"
    util.makePath(cp.settings.books_dir)
    cp.settings.send_log = true
    cp.settings.log_path = log_path
    cp.settings.log_cursor = nil
    cp.settings.x4_push_cursor = nil
    cp.settings.sync_all = nil -- the default profile: news off
    -- A tap on OK in the Wi-Fi question.
    local answered = false
    local function answer()
        for _i, w in ipairs(shown) do
            if not answered and type(w.text) == "string" and w.text:find("Turn on Wi-Fi", 1, true) and w.ok_callback then
                answered = true
                UIManager:close(w)
                w.ok_callback()
                return
            end
        end
        if not answered then UIManager:scheduleIn(0.2, answer) end
    end
    UIManager:scheduleIn(0.3, answer)
    fm:handleEvent(Event:new("CrossPlaySyncAll"))
    check("busy from the tap (Wi-Fi's own jobs hold back)", SyncAll.busy())

    waitFor(function() return SyncAll.last ~= nil and not SyncAll.running end, 120, function(done)
        check("run 1 finished", done)
        local c = calls()
        io.stderr:write("CALLS\n  " .. table.concat(c, "\n  ") .. "\n")
        check("one Wi-Fi question for the whole run", wifiQuestions() == 1, tostring(wifiQuestions()))
        check("Wi-Fi turned on once", net.enabled == 1, tostring(net.enabled))
        local h_all, r_all, other = 0, 0, {}
        for _i, l in ipairs(holds) do
            if l == "hold sync_all" then h_all = h_all + 1 elseif l == "release sync_all" then r_all = r_all + 1 else other[#other + 1] = l end
        end
        check("one Wi-Fi hold (sync_all), released at the end", h_all == 1 and r_all == 1 and WifiSaver.holds.sync_all == nil,
            h_all .. "/" .. r_all)
        check("no other job held Wi-Fi meanwhile", #other == 0, table.concat(other, ", "))
        check("Wi-Fi's own background jobs held back (books, X4, log)", #bg_started == 0, table.concat(bg_started, ", "))
        -- Jobs Wi-Fi scheduled before the tap that fire only after the run: the run did them, so they do nothing.
        local before_late = #bg_started
        for _i, fn in ipairs(idle_jobs) do pcall(fn) end
        check("jobs scheduled before the tap do nothing when they fire after the run", not SyncAll.busy()
            and #bg_started == before_late, table.concat(bg_started, ", "))
        check("AMBOSS synced once (its own Wi-Fi sync held back)", countOf(c, "AMBOSS-PLAN") == 1 and amboss_auto == 0,
            countOf(c, "AMBOSS-PLAN") .. " plan fetch(es), " .. amboss_auto .. " in this process")
        local iK, iM = firstIndex(c, "KOSYNC update cccc"), firstIndex(c, "MANIFEST")
        local iD, iA = firstIndex(c, "DOWNLOAD"), firstIndex(c, "AMBOSS-ACT")
        local iP, iE = firstIndex(c, "AMBOSS-PLAN"), firstIndex(c, "/sessions/export")
        local iS, iL = firstIndex(c, "POST"), firstIndex(c, "/inbox/log")
        local iY = firstIndex(c, "DOWNLOAD DICT")
        local iU = firstIndex(c, "GET UPDATE")
        check("order: the update check first, then progress, books, AMBOSS, reading time, dictionary, log",
            iK and iM and iD and iA and iP and iE and iS and iY and iL and iU and iU < iK and iK < iM and iM < iD and iD < iA
            and iA < iP and iP < iE and iE < iS and iS < iY and iY < iL,
            string.format("%s %s %s %s %s %s %s %s %s %s", tostring(iK), tostring(iM), tostring(iD), tostring(iA),
                tostring(iP), tostring(iE), tostring(iS), tostring(iY), tostring(iL), tostring(iU)))
        check("7. the English dictionary fetched once, from its own address, with no login headers",
            countOf(c, "DOWNLOAD DICT " .. Dict.GENERAL.url) == 1 and countOf(c, "DICT headers=false") == 1)
        check("... installed in data/dict and answering without a restart", Dict.hasSpec() and cp.settings.dict_general ~= nil
            and (function()
                local rd = fm.dictionary
                for _i, r in ipairs(rd:startSdcv("lantern", rd.enabled_dict_names, false)) do
                    if not r.no_result and r.dict == Dict.GENERAL.bookname then return true end
                end
            end)())
        check("1. the queued position went up; queue empty", KOSyncQueue:count() == 0, tostring(KOSyncQueue:count()))
        check("2. the new book downloaded", util.fileExists(cp.settings.books_dir .. "/Sync All Book.epub"))
        local aq = Store.loadActionQueue()
        check("3. AMBOSS action queue flushed", #(aq.actions or {}) == 0, tostring(#(aq.actions or {})))
        local bodies = {}
        local fh = io.open(posted_path, "r")
        if fh then for l in fh:lines() do bodies[#bodies + 1] = rapidjson.decode(l) end fh:close() end
        local b = bodies[1]
        check("4. reading time up: one book, POST /api/v1/stats/koreader", #bodies == 1 and b and b.version == 1
            and b.book and b.book.md5 == MD5_A and b.book.title == "Verta Book", tostring(#bodies))
        local starts = {}
        for _i, p in ipairs(b and b.pages or {}) do starts[#starts + 1] = p.start_time end
        table.sort(starts)
        check("... this reader's 3 rows, the X4's 2 imported rows left out", #starts == 3 and starts[1] == T0
            and starts[3] == T0 + 120, table.concat(starts, ","))
        check("... with the time zone", b and b.timezone == "America/New_York", b and tostring(b.timezone))
        check("... the book without a fingerprint not sent", countOf(c, "POST") == 1)
        check("... cursor at the newest row sent", cp.settings.x4_push_cursor == T0 + 120, tostring(cp.settings.x4_push_cursor))
        check("5. news off by default: no feed read", countOf(c, "NEWS") == 0 and countOf(c, "FEED") == 0)
        check("6. the device log went up", firstIndex(c, "PUT LOG") ~= nil and cp.settings.log_cursor ~= nil,
            tostring(cp.settings.log_result))
        local lines = SyncAll.last and SyncAll.last.lines or {}
        local by = {}
        for _i, l in ipairs(lines) do by[l.id] = l end
        check("summary has all nine stages", #lines == 9, tostring(#lines))
        check("... GitHub asked once (the last stage goes by the answer from the start)", countOf(c, "GET UPDATE") == 1,
            tostring(countOf(c, "GET UPDATE")))
        check("summary: update check ran and says this version is newest",
            by.update and by.update.state == "ok" and by.update.text:find("newest release", 1, true) ~= nil,
            by.update and (by.update.state .. ": " .. by.update.text))
        check("summary: dictionary added, between news and the log", by.dictionary and by.dictionary.state == "ok"
            and by.dictionary.text:find("added", 1, true) ~= nil and lines[7] and lines[7].id == "dictionary" and lines[8].id == "log",
            by.dictionary and by.dictionary.text)
        check("summary: news says it is off", by.news and by.news.state == "off", by.news and by.news.text)
        check("summary: the others are done", by.progress and by.progress.state == "ok" and by.books and by.books.state == "ok"
            and by.amboss and by.amboss.state == "ok" and by.school and by.school.state == "ok" and by.stats and by.stats.state == "ok" and by.log and by.log.state == "ok",
            (by.books and by.books.text or "") .. " | " .. (by.stats and by.stats.text or ""))
        -- The closing box offers to turn Wi-Fi off, since this run turned it on.
        local box
        for i = #shown, 1, -1 do
            local w = shown[i]
            if w.ok_text and tostring(w.ok_text):find("Turn Wi-Fi off", 1, true) then box = w break end
        end
        check("closing box offers Turn Wi-Fi off (this run turned it on)", box ~= nil and SyncAll.last.wifi_by_us == true)
        UIManager:forceRePaint()
        Device.screen:shot(shots .. "/syncall-summary.png")
        if box then
            UIManager:close(box)
            box.ok_callback()
        end
        check("... and a tap turns it off", net.disabled == 1 and not net.wifi, tostring(net.disabled))
        check("not busy any more", not SyncAll.busy())

        -- Run 2: Wi-Fi already on; the book list fails; the lecture plan does not come, with one request to send.
        net.online, net.wifi = true, true
        manifest_fails = true
        plan_fails = true
        Store.queueAction("request_article", { query = "Takayasu arteritis" })
        shown = {}
        holds = {}
        os.remove(calls_path)
        os.remove(posted_path)
        SyncAll.last = nil
        local before_disabled = net.disabled
        cp:syncEverything()
        waitFor(function() return SyncAll.last ~= nil and not SyncAll.running end, 120, function(done2)
            check("run 2 finished", done2)
            local c2 = calls()
            check("Wi-Fi already on: no question", wifiQuestions() == 0)
            UIManager:forceRePaint()
            Device.screen:shot(shots .. "/syncall-summary-failed.png")
            local by2 = {}
            for _i, l in ipairs(SyncAll.last and SyncAll.last.lines or {}) do by2[l.id] = l end
            check("a failing book list is reported", by2.books and by2.books.state == "failed", by2.books and by2.books.text)
            check("... and the stages after it still run", firstIndex(c2, "AMBOSS-PLAN") ~= nil and firstIndex(c2, "/sessions/export") ~= nil)
            -- The plan did not come (item 148): asked for twice, the stage is not finished although a request
            -- went up, and the line says which day's plan the shelf goes on showing.
            local at = by2.amboss and tostring(by2.amboss.text) or ""
            check("the plan did not come: asked for once more, twice in all", countOf(c2, "AMBOSS-PLAN") == 2,
                tostring(countOf(c2, "AMBOSS-PLAN")))
            check("... the AMBOSS stage is not finished, although a request went up", by2.amboss and by2.amboss.state == "failed"
                and countOf(c2, "AMBOSS-ACT") == 1 and #(Store.loadActionQueue().actions or {}) == 0,
                (by2.amboss and by2.amboss.state or "?") .. " " .. countOf(c2, "AMBOSS-ACT"))
            check("... its line says what was sent, that the plan did not come and why, tried twice",
                at:find("Sent 1 request(s).", 1, true) ~= nil
                and at:find("The lecture plan did not come (no answer in 10 s; tried twice).", 1, true) ~= nil, at)
            check("... and names the day of the plan the shelf still shows",
                at:find("The AMBOSS shelf still shows the plan of Dec 21.", 1, true) ~= nil, at)
            check("... no line reads 'Plan unchanged' any more", at:find("Plan unchanged", 1, true) == nil, at)
            check("... the plan on the reader is still the one of run 1",
                tonumber(Store.loadPlan().generated_at) == PLAN_AT, tostring(Store.loadPlan().generated_at))
            check("the dictionary is on the reader now: its stage says so and fetches nothing again",
                by2.dictionary and by2.dictionary.state == "ok" and by2.dictionary.text == "Already on this reader."
                and countOf(c2, "DOWNLOAD DICT") == 0, by2.dictionary and by2.dictionary.text)
            check("Sync & update includes: the dictionary is in the profile, and can be left out",
                SyncAll.profile({}).dictionary == true and SyncAll.profile({ sync_all = { dictionary = false } }).dictionary == false)
            check("Sync & update includes: the CrossPlay update check is on by default, and can be left out",
                SyncAll.profile({}).update == true and SyncAll.profile({ sync_all = { update = false } }).update == false)
            check("nothing new: no reading time sent again", countOf(c2, "POST") == 0, tostring(countOf(c2, "POST")))
            local offer = false
            for _i, w in ipairs(shown) do
                if w.ok_text and tostring(w.ok_text):find("Turn Wi-Fi off", 1, true) then offer = true end
            end
            check("Wi-Fi was on before: no Turn Wi-Fi off offer, Wi-Fi left on", not offer and net.disabled == before_disabled
                and SyncAll.last.wifi_by_us == false)

            -- Run 3: news turned on in the profile reaches the news stage (News.runWrapped in report mode).
            plan_fails = false
            cp.settings.sync_all = { news = true }
            local News = require("crossplay_news")
            local orig_news = News.runWrapped
            local news_args
            News.runWrapped = function(_cp, scope, auto, opts)
                news_args = { scope = scope, auto = auto, report = opts and opts.report ~= nil }
                if opts and opts.report then opts.report[#opts.report + 1] = "News: 3 of 3 feeds read." end
            end
            fm.newsdownloader = fm.newsdownloader or {}
            -- ... and Wi-Fi's own X4 import still running for 1.5 s: the reading-time stage waits for it, then runs.
            local orig_running = Bg.running
            local fake_bg = true
            Bg.running = function(name) if name == "x4stats" and fake_bg then return true end return orig_running(name) end
            os.remove(calls_path)
            UIManager:scheduleIn(1.5, function() fake_bg = false record("BG x4stats finished") end)
            manifest_fails = false
            SyncAll.last = nil
            cp:syncEverything()
            waitFor(function() return SyncAll.last ~= nil and not SyncAll.running end, 120, function(done3)
                local by3 = {}
                for _i, l in ipairs(SyncAll.last and SyncAll.last.lines or {}) do by3[l.id] = l end
                News.runWrapped = orig_news
                Bg.running = orig_running
                local c3 = calls()
                local iF, iX = firstIndex(c3, "BG x4stats finished"), firstIndex(c3, "/sessions/export")
                check("a background X4 import running: reading time waits for it, then runs both ways",
                    by3.stats and by3.stats.state == "ok" and iF and iX and iF < iX,
                    (by3.stats and (by3.stats.state .. ": " .. by3.stats.text) or "") .. string.format(" (%s < %s)", tostring(iF), tostring(iX)))
                check("news on in the profile: the news stage runs", done3 and by3.news and by3.news.state == "ok"
                    and by3.news.text == "News: 3 of 3 feeds read.", by3.news and (by3.news.state .. ": " .. by3.news.text))
                check("... the feeds due, by hand, quietly into the summary", news_args and news_args.scope == "due"
                    and news_args.auto == false and news_args.report == true)
                cp.settings.sync_all = nil

                -- Run 4: inside a book. Its position goes up with the queue, then a newer one is asked for.
                local book = DataStorage:getDataDir() .. "/books/Sync Fixture.epub"
                if not util.fileExists(book) then
                    check("fixture book present (KO_TEST_BOOK)", false, book)
                    return finish()
                end
                local ReaderUI = require("apps/reader/readerui")
                ReaderUI:showReader(book)
                waitFor(function() return ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance.crossplay
                    and ReaderUI.instance.kosync end, 20, function(opened)
                    check("book open, with CrossPlay and Progress sync", opened)
                    if not opened then return finish() end
                    local rui = ReaderUI.instance
                    local digest = rui.kosync:getDocumentDigest()
                    os.remove(calls_path)
                    SyncAll.last = nil
                    local after_calls = 0
                    rui.crossplay:syncEverything(function() after_calls = after_calls + 1 end)
                    waitFor(function() return SyncAll.last ~= nil and not SyncAll.running end, 120, function(done4)
                        local c4 = calls()
                        io.stderr:write("CALLS (book)\n  " .. table.concat(c4, "\n  ") .. "\n")
                        local iU, iG = firstIndex(c4, "KOSYNC update " .. tostring(digest)), firstIndex(c4, "KOSYNC get " .. tostring(digest))
                        local iM4 = firstIndex(c4, "MANIFEST")
                        check("in a book: its own position went up", done4 and iU ~= nil, tostring(digest))
                        check("... then a newer one was asked for, before the books", iG ~= nil and iU < iG and (not iM4 or iG < iM4))
                        check("... queue empty", KOSyncQueue:count() == 0, tostring(KOSyncQueue:count()))
                        local by4 = {}
                        for _i, l in ipairs(SyncAll.last and SyncAll.last.lines or {}) do by4[l.id] = l end
                        check("... progress stage done", by4.progress and by4.progress.state == "ok", by4.progress and by4.progress.text)
                        check("... the caller's 'when done' ran once, after the summary", after_calls == 1, tostring(after_calls))

                        -- The menu stays open for the three sync rows (Asir, Dec 14: Sync books "kicked me out" of the menu
                        -- back to the book page). Real taps through TouchMenu:onMenuSelect; the jobs themselves are stubbed.
                        local cpi = rui.crossplay
                        local ran = {}
                        local real_start, real_books, real_news = SyncAll.start, cpi.syncBooks, cpi.refreshNews
                        SyncAll.start = function(p, CP, after)
                            ran[#ran + 1] = "all"
                            p.settings.sync_all_last = os.time() - 86400 * 400 -- a year ago: a label that must change
                            if after then after() end
                        end
                        cpi.syncBooks = function(_s, auto) ran[#ran + 1] = "books:" .. tostring(auto) end
                        cpi.refreshNews = function(_s, scope, auto) ran[#ran + 1] = "news:" .. tostring(scope) .. ":" .. tostring(auto) end
                        local okm, errm = pcall(function()
                            rui.menu:onShowMenu()
                            local container = rui.menu.menu_container
                            local tm = container and container[1]
                            local cp_item
                            for _t, tab in ipairs(tm and tm.tab_item_table or {}) do
                                for _k, it in ipairs(tab) do if it.text == "CrossPlay" then cp_item = it end end
                            end
                            check("reader menu has Tools > CrossPlay", cp_item ~= nil)
                            local function row(list, prefix)
                                for _k, it in ipairs(list or {}) do
                                    local t = it.text_func and it.text_func() or it.text or ""
                                    if t:find(prefix, 1, true) == 1 then return it, t end
                                end
                            end
                            tm:onMenuSelect(cp_item)
                            -- The text the menu drew for a row (TouchMenuItem builds its TextWidget once, at layout).
                            local function drawn(item)
                                local function walk(w, depth)
                                    if type(w) ~= "table" or depth > 10 then return end
                                    if type(w.text) == "string" and w.text:find("Sync & update now", 1, true) == 1 then return w.text end
                                    for _i, c in ipairs(w) do local t = walk(c, depth + 1) if t then return t end end
                                end
                                for _k, w in ipairs(tm.item_group or {}) do
                                    if w.item == item then return walk(w, 0) end
                                end
                            end
                            local all_row = row(tm.item_table, "Sync & update now")
                            local before_text = drawn(all_row)
                            tm:onMenuSelect(all_row)
                            check("tap Sync & update now: it runs", ran[1] == "all", table.concat(ran, ","))
                            check("... and the menu stays open", UIManager:isWidgetShown(container))
                            local now_text = drawn(all_row)
                            check("... and its 'last' time is redrawn when the run ends",
                                before_text ~= nil and now_text ~= nil and now_text ~= before_text, tostring(before_text) .. " -> " .. tostring(now_text))
                            local one = row(tm.item_table, "Sync just one")
                            tm:onMenuSelect(one)
                            tm:onMenuSelect((row(tm.item_table, "Sync books now")))
                            check("tap Sync just one > Sync books now: it runs by hand", ran[2] == "books:false", table.concat(ran, ","))
                            check("... and the menu stays open", UIManager:isWidgetShown(container))
                            tm:onMenuSelect((row(tm.item_table, "Refresh news")))
                            check("tap Refresh news: it runs, the feeds due, by hand", ran[3] == "news:due:false", table.concat(ran, ","))
                            check("... and the menu stays open", UIManager:isWidgetShown(container))
                            tm:backToUpperMenu()
                            tm:onMenuSelect((row(tm.item_table, "Books and news")))
                            tm:onMenuSelect((row(tm.item_table, "Refresh all news")))
                            check("tap Books and news > Refresh all news: it runs every feed, by hand", ran[4] == "news:all:false", table.concat(ran, ","))
                            check("... and the menu stays open", UIManager:isWidgetShown(container))
                            rui.menu:onCloseReaderMenu()
                            check("closing the menu still closes it", not UIManager:isWidgetShown(container))
                        end)
                        if not okm then check("menu taps ran", false, tostring(errm)) end
                        SyncAll.start, cpi.syncBooks, cpi.refreshNews = real_start, real_books, real_news
                        rui:onClose()
                        finish()
                    end)
                end)
            end)
        end)
    end)
end)
