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

    local function runStage(done)
        local res = {}
        pcall(function()
            Trapper:wrap(function()
                local ctx = {}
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
                finish()
            end)
        end)
    end)
end)
