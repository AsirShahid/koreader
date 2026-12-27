-- Core fixes end to end in a running KOReader (three starts on one home): tools/crossplay/core/run_e2e.sh
--   1  the patch file is not there yet (an update from a CrossPlay without core fixes), on a reader whose
--      driver has a fix: the plugin installs it, says so, and KOReader restarts by itself, once
--   2  the next start: KOReader's patch hook has registered the fixed driver before anything asked for it,
--      and require() hands out the fork's file; no second restart
--   3  the patch file was deleted: it is put back, and the restart is not asked for a second time
local UIManager = require("ui/uimanager")
local STEP = tonumber(os.getenv("CORE_STEP") or "1")
local SHOTS = os.getenv("KO_SHOTS")
local M = "device/pocketbook/device"
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-74s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function finish()
    io.stderr:write(string.format("CORE E2E %d %s\n", STEP, failed == 0 and "PASS" or ("FAIL " .. failed)))
end
local function read(path)
    local fh = io.open(path, "rb")
    if not fh then return nil end
    local d = fh:read("*a")
    fh:close()
    return d
end

local DataStorage = require("datastorage")
local patch_file = DataStorage:getPatchesDir() .. "/1-crossplay-core.lua"
local plugin_core = DataStorage:getDataDir() .. "/plugins/crossplay.koplugin/core"
local state = package.loaded["crossplay/core_state"]
local settings = G_reader_settings:readSetting("crossplay") or {}

local function topIsNotice()
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i].widget
        if w and type(w.text) == "string" and w.text:find("finishing its update", 1, true) then return true end
    end
    return false
end

if STEP == 1 then
    check("this start ran without the patch file's work", state == nil)
    check("the stand-in says a PocketBook driver is loaded", package.loaded[M] ~= nil)
    check("the plugin put the patch file in place", read(patch_file) ~= nil and read(patch_file) == read(plugin_core .. "/1-crossplay-core.lua"))
    check("the restart is remembered before it happens", type(settings.core_restarted_sig) == "string" and #settings.core_restarted_sig == 64,
        tostring(settings.core_restarted_sig))
    -- The plugin shows the notice 1.5 s after it loaded and restarts 2.5 s after that. Looking once, 1.0 s after
    -- this file started, was a race between the two clocks (it lost once under the release gates' load, Dec 26):
    -- look until the notice is there, for 3 s at most.
    local looks = 0
    local function look()
        looks = looks + 1
        if not topIsNotice() and looks < 13 then return UIManager:scheduleIn(0.25, look) end
        check("the notice about the one restart is on screen", topIsNotice(), "looked " .. looks .. " time(s)")
        require("device").screen:shot(SHOTS .. "/core-1-restart-notice.png")
        finish()
        -- No quit here: KOReader restarts itself (exit 85), which the shell script checks.
    end
    UIManager:scheduleIn(0.5, look)
elseif STEP == 2 then
    check("the patch file ran before the plugin", type(state) == "table")
    check("the fixed driver is in use", state and state.active[M] ~= nil, state and tostring(state.skipped[M] or state.error))
    local loader = package.preload[M]
    local src = type(loader) == "function" and debug.getinfo(loader, "S").source or ""
    check("require() is answered by the fix, applied to KOReader's own file (its name in tracebacks)",
        src == "@frontend/device/pocketbook/device.lua" and state and state.blocks and (state.blocks[M] or 0) > 0, src)
    -- The driver itself, as frontend/device.lua asks for it on a PocketBook (InkView stubbed; nothing is initialised).
    local ffi = require("ffi")
    pcall(ffi.cdef, "static const int POCKETBOOK_VERSION = 612;")
    local ok_h, err_h = pcall(require, "ffi/inkview_h")
    local stand_in, real_inkview = package.loaded[M], package.loaded["ffi/inkview"]
    package.loaded[M] = nil
    package.loaded["ffi/inkview"] = setmetatable({ GetDeviceModel = function() return "PB635" end },
        { __index = function() return function() return 0 end end })
    local ok, Driver = pcall(require, M)
    package.loaded[M], package.loaded["ffi/inkview"] = stand_in, real_inkview
    check("require(\"device/pocketbook/device\") gives the Verta's driver", ok and type(Driver) == "table" and Driver.model == "PB635",
        ok and tostring(Driver and Driver.model) or (tostring(Driver) .. (ok_h and "" or (" / inkview_h: " .. tostring(err_h)))))
    check("... the fork's, with the network UI fix", ok and type(Driver) == "table" and type(Driver.wasHiddenByNetworkUI) == "function"
        and Driver.network_ui_guard_s == 2)
    -- The gesture detector fix (a tap beside a second contact that never came down; the Verta, Dec 21): in use,
    -- it is the module this start's Input feeds, and it does what tools/crossplay/core/gesture_buddy_test.lua asks.
    local GM = "device/gesturedetector"
    check("the fixed gesture detector is in use", state and state.active[GM] ~= nil and (state.blocks[GM] or 0) == 1,
        state and tostring(state.skipped[GM] or state.error))
    local GD = require(GM)
    local live = require("device").input.gesture_detector
    check("this start's Input feeds that module (not one loaded before the fix)", live ~= nil and getmetatable(live) == GD)
    do
        local time = require("ui/time")
        local input = { main_finger_slot = 0, disable_double_tap = true, setTimeout = function() end, clearTimeout = function() end }
        local gd = GD:new{ screen = live.screen, input = input, active_contacts = {}, contact_count = 0, previous_tap = {} }
        local s0, s1 = { slot = 0, id = 0, x = 300, y = 700, timev = time.ms(5000) }, { slot = 1, x = 640, y = 900, timev = time.ms(5020) }
        local ok1 = pcall(gd.feedEvent, gd, { s0 })
        local ok2 = pcall(gd.feedEvent, gd, { s1 })
        s0.id, s0.timev = -1, time.ms(5080)
        local ok3, ges = pcall(gd.feedEvent, gd, { s0 })
        check("a tap beside a contact with no tracking id is a tap, not a crash", ok1 and ok2 and ok3 and type(ges) == "table"
            and ges[1] and ges[1].ges == "tap", ok3 and tostring(ges and ges[1] and ges[1].ges) or tostring(ges))
    end
    UIManager:scheduleIn(6, function()
        check("no restart this time (still running after 6 s, no notice)", not topIsNotice())
        require("device").screen:shot(SHOTS .. "/core-2-running.png")
        finish()
        UIManager:quit()
    end)
else
    check("the patch file did not run (it was deleted)", state == nil)
    check("the plugin put it back", read(patch_file) ~= nil and read(patch_file) == read(plugin_core .. "/1-crossplay-core.lua"))
    UIManager:scheduleIn(6, function()
        check("no second restart for the same patch file (still running after 6 s, no notice)", not topIsNotice())
        finish()
        UIManager:quit()
    end)
end
