-- Sync everything's CrossPlay update stage (crossplay_syncall.lua stageUpdate), headless: GitHub and the
-- download are stubbed, the plugins folder is a temp folder. Also checks the menu row is gone and that the
-- "check for updates" action now runs Sync everything.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/syncall_update_test.lua SHOTS 90
local UIManager = require("ui/uimanager")
local FM = require("apps/filemanager/filemanager")
local Trapper = require("ui/trapper")
local util = require("util")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")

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

    -- The menu row is gone; Sync everything includes lists the update check, on.
    local items = {}
    cp:addToMainMenu(items)
    local labels = {}
    local inc
    for _i, top in ipairs(items.crossplay.sub_item_table) do
        local l = top.text or (top.text_func and top.text_func()) or ""
        labels[#labels + 1] = l
        if top.text == "Sync everything includes" then inc = top end
    end
    local joined = table.concat(labels, " | ")
    check("Check for CrossPlay updates row is gone from the CrossPlay menu",
        not joined:find("Check for CrossPlay updates", 1, true), joined)
    local update_row
    for _i, r in ipairs(inc and inc.sub_item_table or {}) do
        if tostring(r.text):find("CrossPlay updates", 1, true) then update_row = r end
    end
    check("Sync everything includes has the CrossPlay updates row, on by default",
        update_row ~= nil and update_row.checked_func() == true)

    -- The Dispatcher "check for updates" action now runs Sync everything.
    local CP = getmetatable(cp)
    local synced = 0
    local orig_sync = CP.syncEverything
    CP.syncEverything = function() synced = synced + 1 end
    cp:onCrossPlayCheckUpdates()
    CP.syncEverything = orig_sync
    check("check for updates action runs Sync everything", synced == 1, tostring(synced))

    local root = os.getenv("KO_SHOTS") .. "/syncall_update"
    ffiutil.purgeDir(root)
    local pd = root .. "/plugins"
    plugin(pd, "fakeown", "1.0.0")
    cp.pluginsDir = function() return pd end

    local latest_result
    Updater.latest = function() return latest_result end
    Updater.fetch = function(_rel, dir)
        plugin(dir .. "/.crossplay-staging", "fakeown", "2.0.0")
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
    Trapper.confirm = function() return table.remove(answers, 1) end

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
                usbChecks()
            end)
        end)
    end)
end)
