-- What Wi-Fi starts on its own runs in the background (crossplay_bg.lua), headless, against
-- tools/crossplay/meter/slow_server.py: the book check, the book download (after the one "ask" question)
-- and the news refresh, with a feed that trickles for 30 s. While they run, KOReader's loop must keep
-- turning (no gap over 1.5 s), input is never locked, nothing but that one question is shown, and the RSS
-- screen opened meanwhile shows "updating N of M" and then the new posts.
-- Run: tools/crossplay/bg/run_e2e.sh SHOTS      (BG_OLD=1 runs the old foreground path: it must fail)
local DataStorage = require("datastorage")
local UIManager = require("ui/uimanager")
local Device = require("device")
local Screen = Device.screen
local FM = require("apps/filemanager/filemanager")
local lfs = require("libs/libkoreader-lfs")
local time = require("ui/time")
local out = os.getenv("KO_SHOTS")
local server = os.getenv("METER_SERVER")
local old = os.getenv("BG_OLD") == "1"
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-62s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function shot(name)
    -- The emulator's start-up notice ("rendered in color") is not the Verta's: close it for the picture.
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i] and UIManager._window_stack[i].widget
        if w and w.text and tostring(w.text):find("rendered in color", 1, true) then UIManager:close(w) end
    end
    UIManager:setDirty("all", "full")
    UIManager:forceRePaint()
    Screen:shot(out .. "/" .. name .. ".png")
end
local function exists(p) return lfs.attributes(p, "mode") == "file" end

local fm = FM.instance
local cp = fm.crossplay
local Bg = require("crossplay_bg")
local News = require("crossplay_news")
local InfoMessage = require("ui/widget/infomessage")
local ConfirmBox = require("ui/widget/confirmbox")

-- Login (the slow server takes any), books folder, feeds.
local login = { custom_server = server, username = "tester", userkey = "x" }
if fm.kosync then
    fm.kosync.settings = fm.kosync.settings or {}
    for k, v in pairs(login) do fm.kosync.settings[k] = v end
else
    local LuaSettings = require("luasettings")
    local ks = LuaSettings:open(DataStorage:getSettingsDir() .. "/kosync.lua")
    ks:saveSetting("settings", login)
    ks:flush()
end
local books_dir = DataStorage:getDataDir() .. "/bg-books"
cp.settings.books_dir = books_dir
cp.settings.on_wifi = "ask"          -- the Verta's setting
cp.settings.on_wifi_news = true
cp.settings.send_log = false
cp.settings.last_check, cp.settings.news_checked, cp.settings.news_last = nil, {}, nil
local nd = fm.newsdownloader
nd:lazyInitialization()
local feeds = { server .. "/feed/fast3.xml", server .. "/feed/trickle.xml", server .. "/feed/fast2.xml" }
local fh = io.open(nd.feed_config_path, "w")
fh:write(string.format([[return {
    { "%s", limit = 3, download_full_article = false, include_images = false, comment = "Fast three" },
    { "%s", limit = 10, download_full_article = false, include_images = false, comment = "Trickle" },
    { "%s", limit = 2, download_full_article = false, include_images = false, comment = "Fast two" },
}]], feeds[1], feeds[2], feeds[3]))
fh:close()
News.BUDGET_S = 12

-- Watchers: every window shown, every input lock, and the longest stall of KOReader's loop.
local shown, questions, locks = {}, 0, 0
local orig_show = UIManager.show
UIManager.show = function(self, w, ...)
    if getmetatable(w) == ConfirmBox then
        questions = questions + 1
        UIManager:scheduleIn(1, function()
            shot("bg-1-question")
            w.ok_callback()
            UIManager:close(w)
        end)
    elseif not (w.group or w.item_table) then   -- the shelf and RSS screens this test opens itself
        shown[#shown + 1] = getmetatable(w) == InfoMessage and ("InfoMessage: " .. tostring(w.text):sub(1, 50))
            or tostring(w.name or w.title or "window")
    end
    return orig_show(self, w, ...)
end
local orig_inhibit = Device.input.inhibitInput
Device.input.inhibitInput = function(self, toggle, ...)
    if toggle then locks = locks + 1 end
    return orig_inhibit(self, toggle, ...)
end
local max_gap, last_tick, ticking = 0, time.now(), true
local function tick()
    local now = time.now()
    local gap = time.to_s(now - last_tick)
    if gap > max_gap then max_gap = gap end
    last_tick = now
    if ticking then UIManager:scheduleIn(0.2, tick) end
end
UIManager:scheduleIn(0.2, tick)

-- Wi-Fi connects in the library. (The emulator's own start-up connect already used the "due" slots.)
local CrossPlay = getmetatable(cp).__index
CrossPlay.last_auto, CrossPlay.last_news_auto = nil, nil
if old then
    cp.settings.on_wifi = "download"
    cp:syncBooks(true, function() cp:refreshNews("due", true) end)
else
    cp:onNetworkConnected()
end

local rss_screen, saw_updating = nil, nil
local t0 = os.time()
local function poll()
    local busy = Bg.running("books-check") or Bg.running("books") or Bg.running("news")
    if Bg.running("news") and not rss_screen then
        fm.shelf:openNews("rss")
        UIManager:scheduleIn(0.5, function()
            for _i, e in ipairs(UIManager._window_stack) do
                if e.widget.group == "rss" then rss_screen = e.widget end
            end
        end)
    end
    if rss_screen and rss_screen.status and rss_screen.status:find("updating", 1, true) and not saw_updating then
        saw_updating = rss_screen.status
        shot("bg-2-rss-updating")
    end
    local done = old and (cp.settings.news_last ~= nil and not cp.news_running and not cp.syncing)
        or (not busy and cp.settings.news_last ~= nil)
    if done or os.time() - t0 > 200 then
        ticking = false
        UIManager:scheduleIn(1.5, function()
            check("the jobs ran in the background (subprocesses)", not old and Bg.jobs ~= nil)
            check("KOReader's loop never stalled (longest gap under 1.5 s)", max_gap < 1.5, string.format("%.2f s", max_gap))
            check("input was never locked", locks == 0, locks .. " lock(s)")
            check("nothing popped up but the one book question", #shown == 0 and questions == (old and 0 or 1),
                #shown .. " window(s): " .. table.concat(shown, " | "):sub(1, 160))
            check("both books downloaded", exists(books_dir .. "/Test/Slow One.epub") and exists(books_dir .. "/Test/Slow Two.epub"))
            local nc = cp.settings.news_checked or {}
            check("every feed had its turn (news_checked)", nc[feeds[1]] and nc[feeds[2]] and nc[feeds[3]] and true)
            local epubs = 0
            for name in lfs.dir(nd.download_dir) do
                local d = nd.download_dir .. name
                if name ~= "." and name ~= ".." and lfs.attributes(d, "mode") == "directory" then
                    for f in lfs.dir(d) do if f:match("%.epub$") then epubs = epubs + 1 end end
                end
            end
            check("News downloader built the EPUBs (3 + whole trickle posts + 2)", epubs >= 6, epubs .. " epubs")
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
            check("the trickling feed was cut at the budget, whole posts kept", (cp.settings.news_result or ""):find("1 cut short", 1, true) ~= nil,
                cp.settings.news_result)
            check("the RSS screen said it was updating", saw_updating ~= nil, saw_updating)
            UIManager:forceRePaint()
            local rows = rss_screen and rss_screen.rows and #rss_screen:rows() or 0
            check("the RSS screen then shows the new posts", rows >= 6 and not rss_screen.status:find("updating", 1, true),
                rows .. " posts, " .. tostring(rss_screen and rss_screen.status))
            shot("bg-3-rss-done")
            check("the settings say background", (cp.settings.last_result or ""):find("background", 1, true) ~= nil, cp.settings.last_result)
            io.stderr:write(failed == 0 and "BG PASS\n" or ("BG FAIL " .. failed .. "\n"))
            UIManager:quit()
        end)
        return
    end
    UIManager:scheduleIn(0.5, poll)
end
UIManager:scheduleIn(1, poll)
