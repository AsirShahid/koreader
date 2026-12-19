-- Sync & update's CrossPlay update (crossplay_syncall.lua updateFirst and stageUpdate), headless: GitHub and the
-- download are stubbed, the plugins folder is a temp folder. Also checks the menu row is gone and that the
-- "check for updates" action now runs Sync & update.
--   * the stage by itself (as it was: check, ask, download, install, restart), and the USB route at the tap;
--   * the install question FIRST (Asir, Dec 19: "the button to confirm he install is at the end ... having to wait
--     for the books to come before confirming the update"): asked before any stage, Install downloads at once and
--     the stage at the end installs without asking again; Not now; no answer in time (the sync goes on, the stage
--     asks as before); a check or a download that fails at the start is made again at the end;
--   * a whole run: question, stages, install, restart; its summary kept for the start after the restart and shown
--     there, with the version that is running;
--   * one run at a time (the Verta's log, Dec 18: a second tap while the Wi-Fi question was open ran two).
-- SYNCUPDATE_MUTANT=last (no question at the start), twice (a second run is not refused), nocarry (no summary
-- kept over the restart), wait (the question at the start has no time limit): each must fail.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/syncall_update_test.lua SHOTS 150
local UIManager = require("ui/uimanager")
local FM = require("apps/filemanager/filemanager")
local Trapper = require("ui/trapper")
local util = require("util")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local MUTANT = os.getenv("SYNCUPDATE_MUTANT") or ""

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-72s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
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

UIManager:scheduleIn(2, function()
    local cp = FM.instance.crossplay
    check("CrossPlay is loaded in the library", cp ~= nil)
    local okS, SyncAll = pcall(require, "crossplay_syncall")
    local okU, Updater = pcall(require, "crossplay_updater")
    check("crossplay_syncall and crossplay_updater modules", okS and okU,
        (not okS and tostring(SyncAll) or "") .. " " .. (not okU and tostring(Updater) or ""))
    if not (cp and okS and okU) then
        io.stderr:write("SYNCALL UPDATE FAIL " .. failed .. "\n")
        return UIManager:quit()
    end

    check("update stage is last and on by default",
        SyncAll.STAGES[#SyncAll.STAGES].id == "update" and SyncAll.profile({}).update == true
        and SyncAll.profile({ sync_all = { update = false } }).update == false)

    -- The menu row is gone; Sync & update includes lists the update check, on.
    local items = {}
    cp:addToMainMenu(items)
    local labels = {}
    local inc
    for _i, top in ipairs(items.crossplay.sub_item_table) do
        local l = top.text or (top.text_func and top.text_func()) or ""
        labels[#labels + 1] = l
        if top.text == "Sync & update includes" then inc = top end
    end
    local joined = table.concat(labels, " | ")
    check("Check for CrossPlay updates row is gone from the CrossPlay menu",
        not joined:find("Check for CrossPlay updates", 1, true), joined)
    local update_row
    for _i, r in ipairs(inc and inc.sub_item_table or {}) do
        if tostring(r.text):find("CrossPlay updates", 1, true) then update_row = r end
    end
    check("Sync & update includes has the CrossPlay updates row, on by default",
        update_row ~= nil and update_row.checked_func() == true)

    -- The Dispatcher "check for updates" action now runs Sync & update.
    local CP = getmetatable(cp)
    local synced = 0
    local orig_sync = CP.syncEverything
    CP.syncEverything = function() synced = synced + 1 end
    cp:onCrossPlayCheckUpdates()
    CP.syncEverything = orig_sync
    check("check for updates action runs Sync & update", synced == 1, tostring(synced))

    local root = os.getenv("KO_SHOTS") .. "/syncall_update"
    ffiutil.purgeDir(root)
    local pd = root .. "/plugins"
    plugin(pd, "fakeown", "1.0.0")
    cp.pluginsDir = function() return pd end

    -- GitHub and the download run in a subprocess (behind the meter), so what they were asked is counted in a file.
    local marks_path = root .. "/marks.txt"
    local function mark(what)
        local fh = io.open(marks_path, "a")
        if fh then fh:write(what, "\n") fh:close() end
    end
    local function marks(what)
        local n = 0
        local fh = io.open(marks_path, "r")
        if fh then for l in fh:lines() do if l == what then n = n + 1 end end fh:close() end
        return n
    end
    local latest_result
    local fetch_version, fetch_ok = "2.0.0", true
    Updater.latest = function() mark("latest") return latest_result end
    Updater.fetch = function(_rel, dir)
        mark("fetch")
        if not fetch_ok then return { ok = false, err = "no data received within 30 seconds" } end
        plugin(dir .. "/.crossplay-staging", "fakeown", fetch_version)
        return { ok = true, plugins = { "fakeown.koplugin" } }
    end

    local restarts = 0
    UIManager.restartKOReader = function() restarts = restarts + 1 end
    local texts = {}
    local orig_show = UIManager.show
    UIManager.show = function(self, w, ...)
        if type(w) == "table" and type(w.text) == "string" then texts[#texts + 1] = w.text end
        return orig_show(self, w, ...)
    end
    local answers = {}
    local confirm_texts = {}
    Trapper.confirm = function(_self, text)
        confirm_texts[#confirm_texts + 1] = tostring(text)
        return table.remove(answers, 1)
    end

    local function runStage(done, ctx0)
        local res = {}
        pcall(function()
            Trapper:wrap(function()
                local ctx = {}
                for k, v in pairs(ctx0 or {}) do ctx[k] = v end
                local state, text = SyncAll.stageUpdate(cp, ctx)
                res.state, res.text, res.ctx, res.done = state, text, ctx, true
            end)
        end)
        local t0 = os.time()
        local function poll()
            if res.done then return done(res) end
            if os.time() - t0 > 20 then
                res.state, res.text = res.state or "timeout", res.text or "stage did not finish"
                return done(res)
            end
            UIManager:scheduleIn(0.2, poll)
        end
        poll()
    end
    local function version(name)
        local fh = io.open(pd .. "/" .. name .. ".koplugin/main.lua", "r")
        local t = fh and fh:read("*a") or ""
        if fh then fh:close() end
        return t:match("^%-%- %S+ (%S+)")
    end

    local function finish()
        ffiutil.purgeDir(root)
        io.stderr:write(failed == 0 and "SYNCALL UPDATE PASS\n" or ("SYNCALL UPDATE FAIL " .. failed .. "\n"))
        UIManager:quit()
    end

    -- The campus USB route through the tap itself (SyncAll.start): a crossplay-plugins.zip on the drive is
    -- offered before any Wi-Fi question, as the removed Check for CrossPlay updates row did.
    local function usbChecks()
        local usb_path = root .. "/crossplay-plugins.zip"
        local function putZip() write(usb_path, "zip stand-in") end
        Updater.findLocalZip = function() return lfs.attributes(usb_path, "mode") == "file" and usb_path or nil end
        Updater.unpackZip = function(_zip, dir)
            plugin(dir .. "/.crossplay-staging", "fakeown", "3.0.0")
            return { ok = true, version = "3.0.0", plugins = { "fakeown.koplugin" } }
        end
        cp.getCredentials = function() return { server = "https://example.invalid", username = "u", userkey = "k" } end
        local NW = require("crossplay_nativewifi")
        local orig_rm, orig_run = NW.runManual, SyncAll.run
        local wifi_asked, run_opts = 0, nil
        NW.runManual = function(cb) wifi_asked = wifi_asked + 1; cb() end
        SyncAll.run = function(_cp, _CP, _creds, _w, _after, opts) run_opts = opts or {} end
        local shown
        local show2 = UIManager.show
        UIManager.show = function(self, w, ...)
            if type(w) == "table" and type(w.text) == "string" and w.text:find("found on USB storage", 1, true) then
                shown = w
            end
            return show2(self, w, ...)
        end
        local staging = pd .. "/.crossplay-staging"

        -- a. Not now: the box came before any Wi-Fi question; then staging is cleared and the sync goes on,
        --    telling the update stage not to offer the same zip again.
        putZip()
        shown, wifi_asked, run_opts = nil, 0, nil
        SyncAll.start(cp, CP)
        check("USB zip offered at the tap, before any Wi-Fi question", shown ~= nil and wifi_asked == 0,
            "wifi_asked=" .. wifi_asked)
        check("the USB box names the version and offers Install / Not now", shown ~= nil
            and shown.text:find("CrossPlay 3.0.0", 1, true) ~= nil and shown.ok_text == "Install")
        if shown then UIManager:close(shown); shown.cancel_callback() end
        check("Not now: staging cleared, zip kept, nothing installed", lfs.attributes(staging, "mode") == nil
            and lfs.attributes(usb_path, "mode") == "file" and version("fakeown") == "2.0.0")
        check("Not now: the sync continues to the Wi-Fi question with usb_declined", wifi_asked == 1
            and run_opts ~= nil and run_opts.usb_declined == true, "wifi_asked=" .. wifi_asked)

        -- b. The update stage of that run skips the declined zip and checks GitHub instead.
        latest_result = { ok = true, version = "0.0.1", tag = "crossplay-v0.0.1", notes = "old", bytes = 10 }
        runStage(function(resb)
            check("update stage with usb_declined: no second USB offer, GitHub checked",
                resb.state == "ok" and tostring(resb.text):find("newest release", 1, true) ~= nil,
                tostring(resb.state) .. ": " .. tostring(resb.text))

            -- c. In the stage itself, Not now on a USB zip leaves no staging behind.
            answers = { false }
            runStage(function(resc)
                check("update stage USB Not now: not installed, no staging left",
                    tostring(resc.text):find("not installed", 1, true) ~= nil
                    and lfs.attributes(staging, "mode") == nil and version("fakeown") == "2.0.0",
                    tostring(resc.state) .. ": " .. tostring(resc.text))

                -- d. Install at the tap: installed, restart, zip removed, no Wi-Fi question and no sync.
                local r0 = restarts
                shown, wifi_asked, run_opts = nil, 0, nil
                SyncAll.start(cp, CP)
                if shown then UIManager:close(shown); shown.ok_callback() end
                check("Install at the tap: installed offline, restart, zip removed, no Wi-Fi, no sync",
                    version("fakeown") == "3.0.0" and restarts == r0 + 1 and lfs.attributes(usb_path, "mode") == nil
                    and wifi_asked == 0 and run_opts == nil, "restarts=" .. restarts .. " wifi=" .. wifi_asked)

                -- e. With the update stage turned off, a zip on the drive is not offered and the sync runs.
                putZip()
                cp.settings.sync_all = { update = false }
                shown, wifi_asked, run_opts = nil, 0, nil
                SyncAll.start(cp, CP)
                check("update stage off: no USB box, straight to the Wi-Fi question", shown == nil and wifi_asked == 1
                    and run_opts ~= nil and not run_opts.usb_declined)
                cp.settings.sync_all = nil

                -- f. No zip: straight to the Wi-Fi question as before.
                os.remove(usb_path)
                shown, wifi_asked, run_opts = nil, 0, nil
                SyncAll.start(cp, CP)
                check("no zip: straight to the Wi-Fi question", shown == nil and wifi_asked == 1)

                NW.runManual, SyncAll.run, UIManager.show = orig_rm, orig_run, show2
                finish()
            end, { usb_declined = false })
        end, { usb_declined = true })
    end


    -- The install question first -------------------------------------------------------------------------------
    local firstChecks
    do
        local VERSION = require("crossplay_version")
        local NetworkMgr = require("ui/network/manager")
        local InfoMessage = require("ui/widget/infomessage")
        local CPc = getmetatable(cp)
        local staging = pd .. "/.crossplay-staging"
        local NEWER = { ok = true, version = "9.0.0", tag = "crossplay-v9.0.0", url = "http://127.0.0.1:9/none",
            notes = "What is new in this one.", bytes = 10 }
        local OLDER = { ok = true, version = "0.0.1", tag = "crossplay-v0.0.1", notes = "old", bytes = 10 }
        local real_ask, real_run, real_carry, real_first = SyncAll.askInstall, SyncAll.run, SyncAll.carry, SyncAll.updateFirst
        if MUTANT == "last" then
            SyncAll.updateFirst = function() return nil end
        elseif MUTANT == "twice" then
            SyncAll.run = function(...)
                SyncAll.running = false
                return real_run(...)
            end
        elseif MUTANT == "nocarry" then
            SyncAll.carry = function() end
        elseif MUTANT == "wait" then
            SyncAll.askInstall = function(text) return real_ask(text, 3600) end
        end
        -- Every box and message shown from here on.
        local seen = {}
        local show3 = UIManager.show
        UIManager.show = function(self, w, ...)
            if type(w) == "table" then seen[#seen + 1] = w end
            return show3(self, w, ...)
        end
        local function frontBox(from)
            for i = from or 1, #seen do
                local w = seen[i]
                if type(w.text) == "string" and w.text:find("Install it at the end of this sync?", 1, true) then return w end
            end
        end
        local function closeMessages()
            for i = #UIManager._window_stack, 1, -1 do
                local w = UIManager._window_stack[i].widget
                if getmetatable(w) == InfoMessage or (w.ok_text ~= nil and w.cancel_text ~= nil) then UIManager:close(w) end
            end
        end
        -- updateFirst in a coroutine, as the run has it; `action` is what the reader does with the question.
        local function runFirst(action, done)
            local res = {}
            local from = #seen + 1
            pcall(function()
                Trapper:wrap(function()
                    res.up = SyncAll.updateFirst(cp, {})
                    res.done = true
                end)
            end)
            local t0, acted = os.time(), false
            local function poll()
                local box = frontBox(from)
                if box and not acted then
                    acted = true
                    res.box, res.fetches_at_question = box, marks("fetch")
                    if action == "install" then
                        UIManager:close(box)
                        box.ok_callback()
                    elseif action == "notnow" then
                        UIManager:close(box)
                        box.cancel_callback()
                    end
                end
                if res.done then return done(res) end
                if os.time() - t0 > 12 then
                    res.timed_out = true
                    if box and UIManager:isWidgetShown(box) then UIManager:close(box) box.cancel_callback() end
                    return done(res)
                end
                UIManager:scheduleIn(0.1, poll)
            end
            poll()
        end
        local function reset()
            os.remove(marks_path)
            answers, confirm_texts = {}, {}
            ffiutil.purgeDir(staging)
            plugin(pd, "fakeown", "2.0.0")
            closeMessages()
        end

        local runChecks, tapChecks
        firstChecks = function(next)
            -- A. Install, at the start: downloaded at once, put in by the stage at the end without another question.
            reset()
            latest_result, fetch_version = NEWER, "2.5.0"
            local r0 = restarts
            runFirst("install", function(a)
                local up = a.up or {}
                check("[first] a newer release: the question is asked, naming both versions and when it goes in", a.box ~= nil
                    and a.box.text:find("CrossPlay 9.0.0 is available (you have " .. VERSION .. ")", 1, true) ~= nil
                    and a.box.text:find("What is new in this one.", 1, true) ~= nil
                    and a.box.text:find("KOReader then restarts by itself", 1, true) ~= nil
                    and a.box.ok_text == "Install" and a.box.cancel_text == "Not now", a.box and a.box.text:gsub("\n", " | "))
                check("[first] nothing is downloaded before the answer", a.fetches_at_question == 0, tostring(a.fetches_at_question))
                check("[first] Install: downloaded at once, not put in yet, no restart", up.accepted == true and up.staged ~= nil
                    and marks("latest") == 1 and marks("fetch") == 1 and version("fakeown") == "2.0.0" and restarts == r0
                    and lfs.attributes(staging .. "/fakeown.koplugin/main.lua", "mode") == "file",
                    string.format("latest %d fetch %d live %s restarts %d", marks("latest"), marks("fetch"), tostring(version("fakeown")), restarts - r0))
                check("[first] ... and the log line says so", SyncAll.describeFirst(up) == "9.0.0 accepted and downloaded; installed at the end",
                    SyncAll.describeFirst(up))
                runStage(function(a2)
                    check("[first] the stage at the end puts it in and restarts: no second question, check or download",
                        a2.state == "ok" and tostring(a2.text):find("CrossPlay 9.0.0 installed", 1, true) ~= nil
                        and version("fakeown") == "2.5.0" and restarts == r0 + 1 and a2.ctx.restarting == true
                        and a2.ctx.installed == "9.0.0" and #confirm_texts == 0 and marks("latest") == 1 and marks("fetch") == 1
                        and lfs.attributes(staging, "mode") == nil,
                        string.format("%s: %s | asked %d latest %d fetch %d live %s", tostring(a2.state), tostring(a2.text),
                            #confirm_texts, marks("latest"), marks("fetch"), tostring(version("fakeown"))))

                    -- B. Not now, at the start.
                    reset()
                    local r1 = restarts
                    runFirst("notnow", function(b)
                        check("[first] Not now: nothing downloaded", b.box ~= nil and b.up and b.up.accepted == nil
                            and marks("fetch") == 0 and b.up.line ~= nil, SyncAll.describeFirst(b.up))
                        runStage(function(b2)
                            check("[first] ... the stage says it is available, and asks and checks nothing again",
                                b2.state == "ok" and tostring(b2.text) == "CrossPlay 9.0.0 is available; not installed."
                                and #confirm_texts == 0 and marks("latest") == 1 and restarts == r1 and version("fakeown") == "2.0.0",
                                tostring(b2.state) .. ": " .. tostring(b2.text))

                            -- C. Nobody answers: the question goes away, and the stage at the end asks as it always did.
                            reset()
                            SyncAll.ASK_S = 1
                            local t_c = os.time()
                            runFirst("none", function(c)
                                SyncAll.ASK_S = 60
                                check("[first] no answer: the question is taken down after its time, nothing downloaded",
                                    not c.timed_out and c.box ~= nil and not UIManager:isWidgetShown(c.box) and c.up
                                    and c.up.unanswered == true and c.up.accepted == nil and marks("fetch") == 0 and os.time() - t_c <= 6,
                                    string.format("%s after %d s", SyncAll.describeFirst(c.up), os.time() - t_c))
                                answers = { true }
                                runStage(function(c2)
                                    check("[first] ... the stage asks the plain question, then downloads, installs, restarts",
                                        c2.state == "ok" and #confirm_texts == 1 and confirm_texts[1]:find("Install it?", 1, true) ~= nil
                                        and confirm_texts[1]:find("at the end of this sync", 1, true) == nil and marks("latest") == 1
                                        and marks("fetch") == 1 and version("fakeown") == "2.5.0" and restarts == r1 + 1,
                                        string.format("%s: %s | asked %d", tostring(c2.state), tostring(c2.text), #confirm_texts))

                                    -- D. The check fails at the start (Wi-Fi only just up): made again by the stage.
                                    reset()
                                    latest_result = { ok = false, err = "temporary failure in name resolution" }
                                    local r2 = restarts
                                    runFirst("none", function(d)
                                        check("[first] a check that fails asks nothing", d.box == nil and d.up and d.up.failed ~= nil
                                            and SyncAll.describeFirst(d.up):find("made again at the end", 1, true) ~= nil,
                                            SyncAll.describeFirst(d.up))
                                        latest_result = NEWER
                                        answers = { false }
                                        runStage(function(d2)
                                            check("[first] ... the stage checks again, finds the release and asks",
                                                d2.state == "ok" and tostring(d2.text):find("available; not installed", 1, true) ~= nil
                                                and marks("latest") == 2 and #confirm_texts == 1 and restarts == r2,
                                                tostring(d2.state) .. ": " .. tostring(d2.text) .. " latest " .. marks("latest"))
                                            latest_result = { ok = false, err = "temporary failure in name resolution" }
                                            runStage(function(d3)
                                                check("[first] ... failing both times, the stage says the check failed",
                                                    d3.state == "failed" and tostring(d3.text):find("Could not check for updates", 1, true) ~= nil,
                                                    tostring(d3.state) .. ": " .. tostring(d3.text))

                                                -- E. Nothing newer: no question, and the stage reports it without asking GitHub again.
                                                reset()
                                                latest_result = OLDER
                                                runFirst("none", function(e)
                                                    check("[first] nothing newer: no question", e.box == nil and e.up and e.up.line ~= nil
                                                        and not e.timed_out, SyncAll.describeFirst(e.up))
                                                    runStage(function(e2)
                                                        check("[first] ... the stage says this is the newest, with one check in all",
                                                            e2.state == "ok" and tostring(e2.text):find("newest release", 1, true) ~= nil
                                                            and marks("latest") == 1, tostring(e2.text) .. " latest " .. marks("latest"))

                                                        -- F. Install, but the download fails at the start: tried once more at the end, not asked again.
                                                        reset()
                                                        latest_result, fetch_ok = NEWER, false
                                                        local r3 = restarts
                                                        runFirst("install", function(f)
                                                            check("[first] a download that fails at the start is noted, the sync goes on",
                                                                f.up and f.up.accepted == true and f.up.staged == nil and f.up.line == nil
                                                                and SyncAll.describeFirst(f.up):find("tried again at the end", 1, true) ~= nil,
                                                                SyncAll.describeFirst(f.up))
                                                            fetch_ok = true
                                                            runStage(function(f2)
                                                                check("[first] ... the stage downloads it then, installs, restarts, asks nothing",
                                                                    f2.state == "ok" and version("fakeown") == "2.5.0" and restarts == r3 + 1
                                                                    and #confirm_texts == 0 and marks("fetch") == 2,
                                                                    string.format("%s: %s | fetch %d", tostring(f2.state), tostring(f2.text), marks("fetch")))
                                                                runChecks(next)
                                                            end, { update = f.up })
                                                        end)
                                                    end, { update = e.up })
                                                end)
                                            end, { update = d.up })
                                        end, { update = d.up })
                                    end)
                                end, { update = c.up })
                            end)
                        end, { update = b.up })
                    end)
                end, { update = a.up })
            end)
        end

        -- A whole run with the stages stubbed: when the question comes, what runs after it, what the restart leaves.
        local order, second_run, try_second = {}, nil, false
        local creds = { server = "https://example.invalid", username = "u", userkey = "k" }
        local wifi_on = true
        local function stubStages()
            for _i, id in ipairs({ "progress", "books", "amboss", "stats", "news", "dictionary", "log" }) do
                SyncAll.RUN[id] = function()
                    order[#order + 1] = id
                    if id == "books" then
                        -- (the books take a moment; a second run is tried meanwhile)
                        if try_second then
                            UIManager:scheduleIn(0.2, function() second_run = SyncAll.run(cp, CPc, creds, false) end)
                        end
                        SyncAll.await(function(done) UIManager:scheduleIn(0.7, done) end, 5)
                        return "ok", "Synced 4 of 4 books (1 new, 3 updated). Up to date: 273."
                    end
                    return "ok", id .. " done."
                end
            end
        end
        local function count(id) local n = 0 for _i, v in ipairs(order) do if v == id then n = n + 1 end end return n end
        local function waitRun(cb)
            local t0 = os.time()
            local function poll()
                if (SyncAll.last ~= nil and not SyncAll.running) or os.time() - t0 > 30 then return cb(SyncAll.last ~= nil and not SyncAll.running) end
                UIManager:scheduleIn(0.1, poll)
            end
            poll()
        end
        local function summaryShown(from)
            for i = from, #seen do
                local w = seen[i]
                if type(w.text) == "string" and w.text:find("^Sync & update: ") then return w end
            end
        end
        runChecks = function(next)
            reset()
            stubStages()
            NetworkMgr.isWifiOn = function() return wifi_on end
            cp.settings.sync_all = nil
            cp.settings.sync_all_carry = nil
            latest_result, fetch_version, fetch_ok = NEWER, "2.7.0", true
            order, second_run, try_second = {}, nil, true
            SyncAll.last = nil
            local r0, from, after_calls = restarts, #seen + 1, 0
            local stages_at_question
            local started = SyncAll.run(cp, CPc, creds, true, function() after_calls = after_calls + 1 end)
            local function answer()
                local box = frontBox(from)
                if box then
                    stages_at_question = #order
                    UIManager:close(box)
                    box.ok_callback()
                    return
                end
                if SyncAll.running then UIManager:scheduleIn(0.1, answer) end
            end
            answer()
            waitRun(function(done)
                try_second = false
                check("[run] the run started and ended", started == true and done)
                check("[run] the install question came before any stage ran", stages_at_question == 0, tostring(stages_at_question))
                check("[run] then every stage, each once, with nothing more to answer", table.concat(order, ",")
                    == "progress,books,amboss,stats,dictionary,log" and #confirm_texts == 0, table.concat(order, ","))
                check("[run] a second run tried while the books came was refused", second_run == false and count("books") == 1
                    and count("progress") == 1, tostring(second_run) .. " " .. table.concat(order, ","))
                check("[run] the release went in after the stages, with one restart", version("fakeown") == "2.7.0"
                    and restarts == r0 + 1 and marks("latest") == 1 and marks("fetch") == 1,
                    string.format("live %s restarts %d latest %d fetch %d", tostring(version("fakeown")), restarts - r0, marks("latest"), marks("fetch")))
                check("[run] no summary is drawn over the restart; the caller's 'when done' ran once", summaryShown(from) == nil
                    and after_calls == 1, tostring(after_calls))
                local carry = cp.settings.sync_all_carry
                local last_line = carry and carry.lines and carry.lines[#carry.lines]
                check("[run] the summary is kept for the start after the restart: eight lines, the version, Wi-Fi turned on for it",
                    type(carry) == "table" and #carry.lines == 8 and carry.version == "9.0.0" and carry.wifi_by_us == true
                    and last_line.id == "update" and carry.lines[2].text:find("Synced 4 of 4 books", 1, true) ~= nil
                    and math.abs(os.time() - carry.at) <= 2, carry and (#carry.lines .. " lines, " .. tostring(carry.version)))
                closeMessages()

                -- The start after the restart.
                SyncAll.CARRY_SHOW_S = 0.3
                local from2 = #seen + 1
                check("[back] a start that is about to restart again leaves it for the next one",
                    SyncAll.afterRestart(cp, { restart_pending = true }) == false and cp.settings.sync_all_carry ~= nil)
                local will = SyncAll.afterRestart(cp)
                check("[back] the next start takes it, once", will == true and cp.settings.sync_all_carry == nil
                    and SyncAll.afterRestart(cp) == false)
                UIManager:scheduleIn(0.8, function()
                    local box = summaryShown(from2)
                    -- (this test's "release" 9.0.0 is not what runs here, which is the case the line is for)
                    check("[back] the run's summary is shown, with what the books stage did", box ~= nil
                        and box.text:find("Books: Synced 4 of 4 books", 1, true) ~= nil, box and box.text:gsub("\n", " | "))
                    check("[back] ... and a line for the version that is running: the release did not go in", box ~= nil
                        and box.text:find("CrossPlay updates (failed): CrossPlay 9.0.0 did not go in: this is still " .. VERSION .. ".", 1, true) ~= nil
                        and box.text:find("1 problem(s)", 1, true) ~= nil, box and box.text:gsub("\n", " | "))
                    check("[back] ... with the offer to turn off the Wi-Fi the run turned on", box ~= nil
                        and box.ok_text == "Turn Wi-Fi off" and box.text:find("Wi-Fi was turned on for this sync.", 1, true) ~= nil)
                    closeMessages()
                    -- The release that was asked for is the one running; Wi-Fi was on before the run.
                    cp.settings.sync_all_carry = { at = os.time() - 5, seconds = 12, wifi_by_us = false, version = VERSION, lines = {
                        { id = "books", label = "Books", state = "ok", text = "All 277 books are already up to date." },
                        { id = "update", label = "CrossPlay updates", state = "ok", text = "CrossPlay " .. VERSION .. " installed; restarting KOReader." } } }
                    local from3 = #seen + 1
                    SyncAll.afterRestart(cp)
                    UIManager:scheduleIn(0.8, function()
                        local msg = summaryShown(from3)
                        check("[back] the release that runs now: \"is installed\", no problem, and it stays until tapped away",
                            msg ~= nil and msg.text:find("Sync & update: done in 12 s.", 1, true) ~= nil
                            and msg.text:find("CrossPlay updates: CrossPlay " .. VERSION .. " is installed.", 1, true) ~= nil
                            and msg.ok_text == nil and msg.timeout == nil and getmetatable(msg) == InfoMessage,
                            msg and (msg.text:gsub("\n", " | ") .. " timeout " .. tostring(msg.timeout)))
                        closeMessages()
                        -- Too old to mean anything (KOReader was started again much later): dropped, not shown.
                        cp.settings.sync_all_carry = { at = os.time() - 3600, seconds = 12, wifi_by_us = false, version = VERSION,
                            lines = { { id = "update", label = "CrossPlay updates", state = "ok", text = "x" } } }
                        local from4 = #seen + 1
                        local old = SyncAll.afterRestart(cp)
                        UIManager:scheduleIn(0.8, function()
                            check("[back] a summary an hour old is dropped", old == false and cp.settings.sync_all_carry == nil
                                and summaryShown(from4) == nil)
                            check("[back] nothing kept: nothing to do", SyncAll.afterRestart(cp) == false)
                            tapChecks(next)
                        end)
                    end)
                end)
            end)
        end

        -- The Verta, Dec 18 22:29: a tap with Wi-Fi off (the Wi-Fi question opens), a second tap once Wi-Fi is up,
        -- then the first tap's question goes through. One run, and it knows Wi-Fi was turned on for it.
        tapChecks = function(next)
            reset()
            latest_result = OLDER
            cp.getCredentials = function() return creds end
            local NW = require("crossplay_nativewifi")
            local orig_rm = NW.runManual
            local held = {}
            NW.runManual = function(cb) if wifi_on then cb() else held[#held + 1] = cb end end
            order, try_second = {}, false
            SyncAll.last = nil
            wifi_on = false
            local from = #seen + 1
            SyncAll.start(cp, CPc)
            check("[taps] tap 1 with Wi-Fi off: the Wi-Fi question, no run yet", #held == 1 and not SyncAll.running)
            wifi_on = true
            SyncAll.start(cp, CPc)
            check("[taps] tap 2 once Wi-Fi is up: the run starts", SyncAll.running == true)
            held[1]()
            SyncAll.start(cp, CPc)
            local said = false
            for i = from, #seen do
                if seen[i].text == "Sync & update is already running." then said = true end
            end
            check("[taps] a tap during the run says it is already running", said)
            waitRun(function(done)
                check("[taps] the first tap's question going through starts no second run: every stage once", done
                    and table.concat(order, ",") == "progress,books,amboss,stats,dictionary,log", table.concat(order, ","))
                local box = summaryShown(from)
                check("[taps] the run knows Wi-Fi was turned on for it: the summary offers to turn it off", SyncAll.last ~= nil
                    and SyncAll.last.wifi_by_us == true and box ~= nil and box.ok_text == "Turn Wi-Fi off")
                check("[taps] nothing newer: the summary says so, from the one check at the start", box ~= nil
                    and box.text:find("CrossPlay " .. VERSION .. " is the newest release.", 1, true) ~= nil and marks("latest") == 1,
                    "latest " .. marks("latest"))
                closeMessages()
                NW.runManual = orig_rm
                UIManager.show = show3
                SyncAll.askInstall, SyncAll.run, SyncAll.carry, SyncAll.updateFirst = real_ask, real_run, real_carry, real_first
                -- (as the USB checks below found it)
                reset()
                fetch_version = "2.0.0"
                next()
            end)
        end
    end

    -- 1. An older release on GitHub: the stage reports this version is the newest.
    latest_result = { ok = true, version = "0.0.1", tag = "crossplay-v0.0.1", notes = "old", bytes = 10 }
    runStage(function(res)
        check("older release: newest release reported, nothing installed",
            res.state == "ok" and tostring(res.text):find("newest release", 1, true) ~= nil
            and restarts == 0 and version("fakeown") == "1.0.0",
            tostring(res.state) .. ": " .. tostring(res.text))

        -- 2. A newer release, declined: named as available, nothing installed.
        latest_result = { ok = true, version = "9.0.0", tag = "crossplay-v9.0.0", url = "http://127.0.0.1:9/none",
            notes = "test", bytes = 10 }
        answers = { false }
        runStage(function(res2)
            check("newer release declined: available, nothing installed, no restart",
                res2.state == "ok" and tostring(res2.text):find("available", 1, true) ~= nil
                and restarts == 0 and version("fakeown") == "1.0.0",
                tostring(res2.state) .. ": " .. tostring(res2.text))

            -- 3. A newer release, accepted: installed, restart asked, the run told to stop (no summary over it).
            answers = { true }
            texts = {}
            runStage(function(res3)
                local last = texts[#texts] or ""
                check("newer release accepted: installed, restart, ctx.restarting",
                    res3.state == "ok" and tostring(res3.text):find("installed", 1, true) ~= nil
                    and version("fakeown") == "2.0.0" and restarts == 1 and res3.ctx and res3.ctx.restarting == true
                    and texts[1] ~= nil and last:find("CrossPlay 9.0.0 installed", 1, true) ~= nil,
                    tostring(res3.state) .. ": " .. tostring(res3.text) .. " | " .. last:gsub("\n", " | "))
                check("no staging left after install", lfs.attributes(pd .. "/.crossplay-staging", "mode") == nil)
                firstChecks(usbChecks)
            end)
        end)
    end)
end)
