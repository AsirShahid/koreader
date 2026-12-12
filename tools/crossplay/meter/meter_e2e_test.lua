-- Headless end-to-end test of the download meter against tools/crossplay/meter/slow_server.py:
-- Sync Books behind the meter (and Skip), a news refresh in longest-unread order with a feed cut by the
-- budget, "nothing due", a shelf request offloaded behind the meter, and a stall cancelled from the box.
-- Run: tools/crossplay/meter/run_e2e.sh SHOTS
-- Prints "CHECK <name> PASS|FAIL" lines and "METER PASS" or "METER FAIL" at the end.
local DataStorage = require("datastorage")
local UIManager = require("ui/uimanager")
local Screen = require("device").screen
local FM = require("apps/filemanager/filemanager")
local lfs = require("libs/libkoreader-lfs")
local out = os.getenv("KO_SHOTS")
local server = os.getenv("METER_SERVER")
local logfile = os.getenv("METER_LOG")
local failed = 0
local function check(name, ok)
    io.stderr:write(string.format("CHECK %-60s %s\n", name, ok and "PASS" or "FAIL"))
    if not ok then failed = failed + 1 end
end
local function shot(name) UIManager:forceRePaint(); Screen:shot(out .. "/" .. name .. ".png") end
local function top() return UIManager:getTopmostVisibleWidget() end
local function exists(p) return lfs.attributes(p, "mode") == "file" end

local Meter = require("crossplay_meter")
local MeterUI = require("crossplay_meterui")
local News = require("crossplay_news")
-- Every log line, from this process and from the download subprocesses (they inherit this), to a file.
local orig_log = Meter.log
Meter.log = function(line)
    local fh = io.open(logfile, "a")
    if fh then fh:write(line, "\n"); fh:close() end
    orig_log(line)
end
local function logText()
    local fh = io.open(logfile)
    if not fh then return "" end
    local s = fh:read("*a")
    fh:close()
    return s
end

local fm = FM.instance
local cp = fm.crossplay
cp.settings.on_wifi = "off"
cp.settings.send_log = false
local login = { custom_server = server, username = "tester", userkey = "x" }
if fm.kosync then
    fm.kosync.settings = fm.kosync.settings or {}
    for k, v in pairs(login) do fm.kosync.settings[k] = v end
else
    local LuaSettings = require("luasettings")
    local s = LuaSettings:open(DataStorage:getSettingsDir() .. "/kosync.lua")
    s:saveSetting("settings", login)
    s:flush()
end

local function waitFor(cond, timeout, fn)
    local t0 = os.time()
    local function poll()
        if cond() then return fn(true) end
        if os.time() - t0 > timeout then return fn(false) end
        UIManager:scheduleIn(0.5, poll)
    end
    poll()
end
local function syncing() return rawget(getmetatable(cp) or {}, "syncing") or cp.syncing end
local function isMeter(w) return w and w.name == "crossplay_meter" end

local steps = {}

-- KOReader's own first-run notices ("Documents will be rendered in color ...") would sit under the meter
-- in the screenshots: close them first, as the shelf harness does.
table.insert(steps, function()
    local InfoMessage = require("ui/widget/infomessage")
    for _i = 1, 10 do
        local found
        for _j, w in ipairs(UIManager._window_stack) do
            if getmetatable(w.widget) == InfoMessage then found = w.widget break end
        end
        if not found then break end
        UIManager:close(found)
    end
    UIManager:scheduleIn(1, function() local s = table.remove(steps, 1); if s then s() end end)
end)

local function nextStep()
    local s = table.remove(steps, 1)
    if s then UIManager:scheduleIn(0.5, s) end
end

-- 1. Sync Books: the meter shows the book, its size and speed; both books arrive.
table.insert(steps, function()
    local dir = DataStorage:getDataDir() .. "/books-test1"
    cp.settings.books_dir = dir
    cp:syncBooks(false)
    UIManager:scheduleIn(3, function()
        local w = top()
        check("Sync Books puts the meter up", isMeter(w) and not w.invisible)
        check("meter knows the book's size from the manifest", isMeter(w) and w.view and w.view.total == 204800)
        check("meter has bytes and a speed after 3 s", isMeter(w) and w.view and w.view.bytes > 0 and w.view.rate ~= nil)
        check("meter says which book", isMeter(w) and tostring(w.detail):find("Book 1 of 2: Slow One", 1, true) ~= nil)
        shot("meter-sync-book")
        waitFor(function() return not syncing() end, 40, function(done)
            check("Sync Books finished", done)
            check("both books downloaded", exists(dir .. "/Test/Slow One.epub") and exists(dir .. "/Test/Slow Two.epub"))
            shot("sync-summary")
            local t = top()
            if t and t ~= fm then UIManager:close(t) end
            nextStep()
        end)
    end)
end)

-- 2. Skip: the first book is skipped (no part file left), the second arrives.
table.insert(steps, function()
    local dir = DataStorage:getDataDir() .. "/books-test2"
    cp.settings.books_dir = dir
    cp:syncBooks(false)
    UIManager:scheduleIn(2.5, function()
        local w = top()
        check("Skip button on the meter", isMeter(w) and w.buttons[1].id == "skip")
        if isMeter(w) then w:choose("skip") end
        waitFor(function() return not syncing() end, 30, function(done)
            check("skipped book not downloaded, no .part left",
                not exists(dir .. "/Test/Slow One.epub") and not exists(dir .. "/Test/Slow One.epub.part"))
            check("the next book still downloaded", exists(dir .. "/Test/Slow Two.epub"))
            check("result counts the skip", tostring(cp.settings.last_result):find("1 skipped", 1, true) ~= nil)
            local t = top()
            if t and t ~= fm then UIManager:close(t) end
            nextStep()
        end)
    end)
end)

-- 3. News, all feeds: never-read feeds first in list order, then the one read longest ago; the trickling
-- feed is cut at the budget and keeps its whole posts; News downloader builds the EPUBs.
local nd = fm.newsdownloader
local feeds = {
    fast3 = server .. "/feed/fast3.xml", trickle = server .. "/feed/trickle.xml", fast2 = server .. "/feed/fast2.xml",
}
table.insert(steps, function()
    check("News downloader loaded", nd ~= nil)
    nd:lazyInitialization()
    local fh = io.open(nd.feed_config_path, "w")
    fh:write(string.format([[return {
    { "%s", limit = 3, download_full_article = false, include_images = false, comment = "Fast three" },
    { "%s", limit = 10, download_full_article = false, include_images = false, comment = "Trickle" },
    { "%s", limit = 2, download_full_article = false, include_images = false, comment = "Fast two" },
}]], feeds.fast3, feeds.trickle, feeds.fast2))
    fh:close()
    News.BUDGET_S = 6
    cp.settings.news_checked = { [feeds.fast3] = os.time() - 7200 }
    cp:refreshNews("all", false)
    UIManager:scheduleIn(3, function()
        local w = top()
        check("news refresh puts the meter up", isMeter(w) and not w.invisible)
        check("first feed is a never-read one, in list order (Trickle)",
            isMeter(w) and tostring(w.detail):find("1 of 3: Trickle", 1, true) ~= nil)
        check("Skip and Stop on the news meter", isMeter(w) and w.buttons[1].id == "skip" and w.buttons[2].id == "stop")
        shot("meter-news-trickle")
        waitFor(function()
            local t = top()
            return t and t.ok_text ~= nil and tostring(t.text):find("News:", 1, true) ~= nil
        end, 90, function(done)
            local t = top()
            check("news summary shown", done)
            check("summary: 2 of 3 read, one cut short",
                done and tostring(t.text):find("2 of 3 feeds read", 1, true) ~= nil
                and tostring(t.text):find("whole posts kept: 1", 1, true) ~= nil)
            shot("news-summary")
            if done then t:onClose() end
            local c = cp.settings.news_checked or {}
            check("every feed stamped as read", c[feeds.fast3] and c[feeds.trickle] and c[feeds.fast2]
                and c[feeds.fast3] > os.time() - 300)
            local epubs = 0
            local function walk(d)
                for e in lfs.dir(d) do
                    if e ~= "." and e ~= ".." then
                        local p = d .. "/" .. e
                        local mode = lfs.attributes(p, "mode")
                        if mode == "directory" then walk(p) elseif e:match("%.epub$") then epubs = epubs + 1 end
                    end
                end
            end
            walk(nd.download_dir)
            check("EPUBs built: 3 + 2 + the trickle's whole posts (" .. epubs .. ")", epubs >= 3 + 2 + 2)
            -- News downloader's "If this is only a summary ... Download full article" note must be gone.
            local with_note, built = 0, 0
            local function scan_note(d)
                for e in lfs.dir(d) do
                    if e ~= "." and e ~= ".." then
                        local p = d .. "/" .. e
                        local mode = lfs.attributes(p, "mode")
                        if mode == "directory" then scan_note(p)
                        elseif e:match("%.epub$") then
                            built = built + 1
                            local z = io.popen("unzip -p '" .. p .. "' '*.html' '*.xhtml' 2>/dev/null")
                            local h = z:read("*a")
                            z:close()
                            if h:find("If this is only a summary", 1, true) then with_note = with_note + 1 end
                        end
                    end
                end
            end
            scan_note(nd.download_dir)
            check("no post carries News downloader's summary note", built > 0 and with_note == 0, with_note .. " of " .. built)
            local text = logText()
            local a = text:find("/feed/trickle.xml", 1, true)
            local b = text:find("/feed/fast2.xml", 1, true)
            local c3 = text:find("/feed/fast3.xml", 1, true)
            check("log order: trickle, fast2, fast3", a and b and c3 and a < b and b < c3)
            check("log: trickle kept whole posts", text:find("trickle.xml: cut at the budget, kept %d+ whole posts") ~= nil)
            check("log: refresh summary", text:find("CrossPlay NEWS refresh (all): 2 of 3 feeds read, 1 cut short", 1, true) ~= nil)
            nextStep()
        end)
    end)
end)

-- 4. Nothing due: no request at all, and a note saying so.
table.insert(steps, function()
    cp:refreshNews("due", false)
    UIManager:scheduleIn(1.5, function()
        local t = top()
        check("due refresh right after: nothing due", t and tostring(t.text):find("last 30 minutes", 1, true) ~= nil)
        check("log: nothing due", logText():find("CrossPlay NEWS refresh (due): nothing due", 1, true) ~= nil)
        if t and t ~= fm then UIManager:close(t) end
        nextStep()
    end)
end)

-- 5. A shelf app's request from think-style code runs behind the meter and returns the body.
table.insert(steps, function()
    local result
    MeterUI.wrap(function()
        local Net = require("shelf/items/hackernews/net")
        local body, err = Net.get(server .. "/slow.bin?kb=120")
        result = { len = body and #body, err = err }
    end)
    UIManager:scheduleIn(2, function()
        local w = top()
        check("shelf request shows the meter (Hacker News)", isMeter(w) and w.title == "Hacker News")
        shot("meter-shelf")
        waitFor(function() return result ~= nil end, 20, function()
            check("shelf request returned the whole body", result and result.len == 120 * 1024)
            nextStep()
        end)
    end)
end)

-- 6. A stalled request: the meter says it is waiting; Cancel ends it and the caller gets "stopped".
table.insert(steps, function()
    local result
    MeterUI.wrap(function()
        local Net = require("shelf/items/hackernews/net")
        local body, err = Net.get(server .. "/stall")
        result = { body = body, err = err }
    end)
    UIManager:scheduleIn(5, function()
        local w = top()
        local line = isMeter(w) and Meter.describe(w.view) or ""
        check("stall: the meter says it is waiting (" .. line .. ")", line:find("waiting for the server", 1, true) ~= nil)
        shot("meter-stall")
        if isMeter(w) then w:onClose() end
        waitFor(function() return result ~= nil end, 10, function()
            check("Cancel returns nil, stopped", result and result.body == nil and result.err == "stopped")
            check("meter closed after the cancel", not isMeter(top()))
            nextStep()
        end)
    end)
end)

-- 7. The log lines a slow download leaves.
table.insert(steps, function()
    local text = logText()
    check("log: slow book has three lines", text:find("CrossPlay NET BOOK 127%.0%.0%.1:%d+/book/one: complete, status 200, 204800 of 204800 B") ~= nil
        and text:find("CrossPlay NET   answer ", 1, true) ~= nil and text:find("CrossPlay NET   reader busy", 1, true) ~= nil)
    check("log: Sync Books summary", text:find("CrossPlay SYNC 2 of 2 downloaded", 1, true) ~= nil)
    check("log: no query strings or logins in NET lines", not text:find("kb=", 1, true) and not text:find("tester", 1, true))
    check("log: the skipped book's lines, written for its ended subprocess",
        text:find("CrossPlay NET BOOK 127%.0%.0%.1:%d+/book/one: skipped, status 200, %d+ of 204800 B") ~= nil)
    check("log: the trickle feed's lines, cut at the budget",
        text:find("CrossPlay NET NEWS 127%.0%.0%.1:%d+/feed/trickle%.xml: cut at the budget, status 200") ~= nil)
    check("log: the stalled request's lines, cancelled, never a first byte",
        text:find("CrossPlay NET HN 127%.0%.0%.1:%d+/stall: cancelled, status 200, 0 of 1000 B") ~= nil
        and text:find("first byte never", 1, true) ~= nil)
    io.stderr:write(failed == 0 and "METER PASS\n" or ("METER FAIL (" .. failed .. ")\n"))
    UIManager:quit()
end)

nextStep()
