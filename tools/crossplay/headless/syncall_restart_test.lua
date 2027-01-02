-- Sync & update with a release to install, over a real restart of KOReader (crossplay_syncall.lua), headless at the
-- Verta's size with the pinned Kinda and Bookshelf, Bookshelf as the home screen. Driven by
-- tools/crossplay/syncall/run_update_e2e.sh: three starts on one home (SYNCUPD_STEP).
--   1  a run with a newer release on (a stand-in for) GitHub: the install question is on screen before any stage
--      has run; Install; the stages run with nothing more to answer; the release goes in after them and KOReader
--      really restarts (exit code 85), with the run's summary kept in the settings
--   2  the start after it: the summary comes up over the home screen by itself, says what the stages did and which
--      version is running, and stays until it is tapped away; the device log has gone up again by itself (the run
--      sent it before the release was in place), and Turn Wi-Fi off waits for a log that is still going up
--   3  the start after that: nothing comes up
-- GitHub, the download and the stages are stand-ins (the stages themselves: sync_all_test); the plugins folder the
-- "release" goes into is a folder of this test, so the tree is not touched.
-- SYNCUPDATE_MUTANT=last (no question at the start), nocarry (no summary kept): each must fail.
local UIManager = require("ui/uimanager")
local Device = require("device")
local FM = require("apps/filemanager/filemanager")
local InfoMessage = require("ui/widget/infomessage")
local util = require("util")
local ffiutil = require("ffi/util")
local Screen = Device.screen
local shots = os.getenv("KO_SHOTS")
local STEP = tonumber(os.getenv("SYNCUPD_STEP")) or 1
local MUTANT = os.getenv("SYNCUPDATE_MUTANT") or ""

local failed, total = 0, 0
local function check(name, ok, extra)
    total = total + 1
    io.stderr:write(string.format("CHECK %-96s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function verdict()
    io.stderr:write(failed == 0 and ("SYNCUPD " .. STEP .. " PASS\n") or string.format("SYNCUPD %d FAIL %d of %d\n", STEP, failed, total))
end
local function shot(name)
    UIManager:setDirty("all", "full")
    UIManager:forceRePaint()
    Screen:shot(shots .. "/" .. name .. ".png")
end
local function write(path, text)
    util.makePath(path:match("^(.*)/[^/]+$"))
    local fh = assert(io.open(path, "w"))
    fh:write(text)
    fh:close()
end
local function plugin(dir, name, version)
    write(dir .. "/" .. name .. ".koplugin/_meta.lua", 'return { version = "' .. version .. '" }\n')
    write(dir .. "/" .. name .. ".koplugin/main.lua", "-- " .. name .. " " .. version .. "\nreturn {}\n")
end
-- The summary box, wherever it is in the window stack: its place and the widget.
local function summary()
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i].widget
        if type(w.text) == "string" and w.text:find("^Sync & update: ") then return i, w end
    end
end
local function homeScreen()
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i].widget
        if w.name == "bookshelf" then return i, "Bookshelf" end
    end
    for i = #UIManager._window_stack, 1, -1 do
        if UIManager._window_stack[i].widget == FM.instance then return i, "the file browser" end
    end
end

local function stepOne()
    local cp = FM.instance and FM.instance.crossplay
    check("CrossPlay is loaded in the library", cp ~= nil)
    if not cp then verdict() return UIManager:quit() end
    local SyncAll = require("crossplay_syncall")
    local Updater = require("crossplay_updater")
    local NetworkMgr = require("ui/network/manager")
    local CP = getmetatable(cp)
    -- This tree's version is the "release"; the reader is made to think it runs an older one.
    local REAL = require("crossplay_version")
    package.loaded["crossplay_version"] = "0.0.1"
    local pd = shots .. "/plugins"
    ffiutil.purgeDir(pd)
    plugin(pd, "fakeown", "1.0.0")
    cp.pluginsDir = function() return pd end
    Updater.latest = function()
        return { ok = true, version = REAL, tag = "crossplay-v" .. REAL, url = "http://127.0.0.1:9/none", bytes = 10,
            notes = "- A short flick across the page turns the page.\n- The update question comes first." }
    end
    Updater.fetch = function(_rel, dir)
        plugin(dir .. "/.crossplay-staging", "fakeown", "2.0.0")
        return { ok = true, plugins = { "fakeown.koplugin" } }
    end
    NetworkMgr.isWifiOn = function() return true end
    if MUTANT == "last" then
        SyncAll.updateFirst = function() return nil end
        local Trapper = require("ui/trapper")
        Trapper.confirm = function() return true end
    elseif MUTANT == "nocarry" then
        SyncAll.carry = function() end
    end
    local order = {}
    local says = {
        progress = "2 positions sent.", books = "Synced 4 of 4 books (1 new, 3 updated). Up to date: 273.",
        school = "3 answer(s) sent.",
        amboss = "Nothing to send. Plan updated.", stats = "No new X4 sessions. This reader's time sent for 2 book(s).",
        dictionary = "Already on this reader.", log = "Sent 14 KB in 1 part(s).", news = "",
    }
    for id, text in pairs(says) do
        SyncAll.RUN[id] = function()
            order[#order + 1] = id
            if id == "books" then SyncAll.await(function(done) UIManager:scheduleIn(1.2, done) end, 5) end
            return "ok", text
        end
    end
    local function liveVersion()
        local fh = io.open(pd .. "/fakeown.koplugin/main.lua", "r")
        local t = fh and fh:read("*a") or ""
        if fh then fh:close() end
        return t:match("^%-%- %S+ (%S+)")
    end
    local stages_at_question, on_top, asked = nil, nil, false
    local restart_asked = 0
    local real_restart = UIManager.restartKOReader
    UIManager.restartKOReader = function(self, ...)
        restart_asked = restart_asked + 1
        return real_restart(self, ...)
    end
    local t0 = os.time()
    SyncAll.run(cp, CP, { server = "https://example.invalid", username = "u", userkey = "k" }, true, function()
        -- (the run's last word, after the restart was asked for and before KOReader goes down)
        check("[1] the install question came up before any stage had run", stages_at_question == 0, tostring(stages_at_question))
        check("[1] ... on top of everything, within a few seconds of the start", on_top == true and asked)
        check("[1] then every stage ran, with nothing more to answer", table.concat(order, ",") == "progress,books,amboss,school,stats,dictionary,log",
            table.concat(order, ","))
        check("[1] the release went in after them, and KOReader was told to restart once", liveVersion() == "2.0.0" and restart_asked == 1,
            tostring(liveVersion()) .. ", restarts " .. restart_asked)
        local carry = cp.settings.sync_all_carry
        check("[1] the run's summary is kept for the start that follows", type(carry) == "table" and #carry.lines == 9
            and carry.version == REAL and carry.wifi_by_us == true, carry and (#carry.lines .. " lines for " .. tostring(carry.version)))
        check("[1] no summary is drawn over the restart", summary() == nil)
        io.stderr:write(string.format("SYNCUPD run took %d s; stages: %s\n", os.time() - t0, table.concat(order, ",")))
        verdict()
    end)
    local function answer()
        for i = #UIManager._window_stack, 1, -1 do
            local w = UIManager._window_stack[i].widget
            if type(w.text) == "string" and w.text:find("Install it at the end of this sync?", 1, true) then
                asked = true
                stages_at_question = #order
                on_top = i == #UIManager._window_stack
                check("[1] the question names the release, this version and when it goes in",
                    w.text:find("CrossPlay " .. REAL .. " is available (you have 0.0.1).", 1, true) ~= nil
                    and w.text:find("KOReader then restarts by itself.", 1, true) ~= nil and w.ok_text == "Install"
                    and w.cancel_text == "Not now", (w.text:gsub("\n", " | ")))
                shot("1-the-install-question-comes-first")
                UIManager:close(w)
                w.ok_callback()
                return
            end
        end
        if os.time() - t0 > 20 then
            check("[1] the install question came up", false, "not in 20 s")
            verdict()
            return UIManager:quit()
        end
        if SyncAll.running then UIManager:scheduleIn(0.1, answer) end
    end
    answer()
end

local function stepTwo()
    local VERSION = require("crossplay_version")
    local t0 = os.time()
    local function look()
        local at, box = summary()
        if not box then
            if os.time() - t0 > 15 then
                check("[2] the summary came up by itself after the restart", false, "not in 15 s")
                verdict()
                return UIManager:quit()
            end
            return UIManager:scheduleIn(0.2, look)
        end
        check("[2] the summary came up by itself after the restart", true, "after " .. (os.time() - t0) .. " s of this test")
        local text = box.text
        check("[2] it says what the stages did", text:find("Books: Synced 4 of 4 books (1 new, 3 updated). Up to date: 273.", 1, true) ~= nil
            and text:find("Reading progress: 2 positions sent.", 1, true) ~= nil and text:find("Device log: Sent 14 KB", 1, true) ~= nil,
            (text:gsub("\n", " | ")))
        check("[2] it says which version is running now", text:find("CrossPlay updates: CrossPlay " .. VERSION .. " is installed.", 1, true) ~= nil
            and text:find("problem", 1, true) == nil, (text:gsub("\n", " | ")))
        local carry = (G_reader_settings:readSetting("crossplay") or {}).sync_all_carry
        check("[2] shown once: it is no longer kept", carry == nil)
        -- Turn Wi-Fi off, tapped while the log is still going up: Wi-Fi stays on until it is through.
        local SyncAll = require("crossplay_syncall")
        local Bg, WifiSaver = require("crossplay_bg"), require("crossplay_wifisaver")
        local real_running, real_off, real_wait = Bg.running, WifiSaver.off, SyncAll.LOG_WAIT_S
        local going, offs = true, 0
        Bg.running = function(name) if name == "log" then return going end return real_running(name) end
        WifiSaver.off = function() offs = offs + 1 return true end
        check("[2] the summary offers to turn Wi-Fi off", box.ok_text == "Turn Wi-Fi off" and type(box.ok_callback) == "function", tostring(box.ok_text))
        if type(box.ok_callback) == "function" then
            box.ok_callback()
            check("[2] Turn Wi-Fi off, tapped while the log is going up, leaves Wi-Fi on", offs == 0, tostring(offs))
            UIManager:scheduleIn(1.6, function()
                check("[2] ... for as long as the log takes", offs == 0, tostring(offs))
                going = false
                UIManager:scheduleIn(1.2, function()
                    check("[2] ... and turns it off once the log is through", offs == 1, tostring(offs))
                    box.ok_callback()
                    check("[2] with no log going up Wi-Fi goes off at once", offs == 2, tostring(offs))
                    going = true
                    SyncAll.LOG_WAIT_S = 1
                    box.ok_callback()
                    UIManager:scheduleIn(3.2, function()
                        check("[2] a log that does not end holds Wi-Fi on no longer than the longest wait", offs == 3, tostring(offs))
                        Bg.running, WifiSaver.off, SyncAll.LOG_WAIT_S = real_running, real_off, real_wait
                    end)
                end)
            end)
        end
        -- The home screen needs a moment more than the box: wait for it, then look at what is on top.
        UIManager:scheduleIn(9, function()
            local at2, still = summary()
            local home_at, home = homeScreen()
            check("[2] it stays until it is tapped away (9 s later it is still there)", still == box)
            local cp = FM.instance and FM.instance.crossplay
            local result = cp and tostring(cp.settings.log_result) or "no CrossPlay"
            check("[2] the device log went up by itself after the restart", result:find("^sent %d+ KB in %d+ part") ~= nil
                and not result:find("^sent 0 KB") and type(cp.settings.log_cursor) == "table", result)
            check("[2] the home screen is up underneath it, the summary on top", home_at ~= nil and at2 ~= nil and at2 > home_at
                and at2 == #UIManager._window_stack, tostring(home) .. " at " .. tostring(home_at) .. ", summary at " .. tostring(at2)
                .. " of " .. #UIManager._window_stack)
            io.stderr:write("SYNCUPD the box is " .. (getmetatable(box) == InfoMessage and "a message" or ("a question: " .. tostring(box.ok_text)
                .. " / " .. tostring(box.cancel_text))) .. "; home screen: " .. tostring(home) .. "\n")
            shot("2-after-the-restart-what-the-sync-did")
            UIManager:close(box)
            verdict()
            UIManager:quit()
        end)
    end
    look()
end

local function stepThree()
    UIManager:scheduleIn(7, function()
        check("[3] the start after that shows nothing", summary() == nil)
        verdict()
        UIManager:quit()
    end)
end

UIManager:scheduleIn(STEP == 1 and 2 or 0.1, function()
    if STEP == 1 then stepOne() elseif STEP == 2 then stepTwo() else stepThree() end
end)
