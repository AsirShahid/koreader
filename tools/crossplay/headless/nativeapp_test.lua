-- PocketBook's own windows over KOReader (crossplay_nativeapp.lua), headless with a fake libinkview: the hide and
-- show events the firmware sends go through the real wrapper on the input's handleMiscEv, timings shortened.
--   tools/crossplay/headless/run.sh tools/crossplay/headless/nativeapp_test.lua SHOTS 90
local UIManager = require("ui/uimanager")
local logger = require("logger")
local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    io.stderr:write(string.format("CHECK %-74s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local log = {}
local info = logger.info
logger.info = function(...) log[#log + 1] = table.concat({ ... }, " "); return info(...) end
local function grep(pat) for _i, l in ipairs(log) do if l:find(pat, 1, true) then return l end end end

local steps = {}
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function run(i)
    local s = steps[i]
    if not s then
        io.stderr:write(string.format("NATIVEAPP %s: %d checks, %d failed\n", failed == 0 and "PASS" or "FAIL", checks, failed))
        UIManager:quit()
        return
    end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran", false, tostring(err)) end
        run(i + 1)
    end)
end

local NativeApp = require("crossplay_nativeapp")
local NW = require("crossplay_nativewifi")
NativeApp.NOTHING_S, NativeApp.CAP_S, NativeApp.DRAIN_S, NativeApp.BLOCK_S = 0.6, 2.5, 0.4, 0.3
NW.AFTER_S = 0.5
local called = {}
NativeApp.iv = {
    OpenControlPanel = function(ctx) called[#called + 1] = { "OpenControlPanel", ctx } end,
    OpenFrontLightConfig = function() called[#called + 1] = { "OpenFrontLightConfig" }; os.execute("sleep 0.5") end, -- blocks
    OpenBTInfo = function() error("boom") end,
}
NativeApp.forget()
NativeApp.installed, NativeApp.inventory_logged = false, false
local driver = {}
local dev = { model = "PB635", input = { handleMiscEv = function(this, ev)
    driver[#driver + 1] = ev.code
    if ev.code == NativeApp.EVT.HIDE then return "Suspend" end
end } }
local function ev(code) return dev.input:handleMiscEv({ code = code }) end
local E = NativeApp.EVT
local synced, full = 0, 0
NW.sync = function() synced = synced + 1 end
local setDirty = UIManager.setDirty
UIManager.setDirty = function(self, w, mode, ...)
    if w == "all" and mode == "full" then full = full + 1 end
    return setDirty(self, w, mode, ...)
end

step(1.0, function()
    check("not on other readers", NativeApp.install({ model = "PB632", input = dev.input }) == false)
    check("installed on the Verta", NativeApp.install(dev) == true)
    check("inventory: one line saying which calls this firmware has",
        grep("CrossPlay NATIVE calls in this firmware: OpenControlPanel yes, OpenFrontLightConfig yes, OpenBTInfo yes, OpenA2dpInfo no") ~= nil)
    -- KOReader's InkView header, read as text (it only loads against the real libinkview).
    local hp = package.searchpath("ffi/inkview_h", package.path)
    local fh = hp and io.open(hp, "rb")
    local h = fh and fh:read("*a") or ""
    if fh then fh:close() end
    local function code(n) return tonumber(h:match("EVT_" .. n .. " = (%d+);")) end
    check("event codes are InkView's (ffi/inkview_h.lua)", code("SHOW") == E.SHOW and code("HIDE") == E.HIDE
        and code("FOREGROUND") == E.FOREGROUND and code("BACKGROUND") == E.BACKGROUND, tostring(hp))
    driver = {}
    check("no window of ours: a hide goes to the driver (a real sleep)", ev(E.HIDE) == "Suspend" and driver[1] == E.HIDE)
    NW.fresh()
    -- A call that starts an app of its own and returns at once.
    driver = {}
    check("control panel: the call is made", NativeApp.open("panel", "control panel") == true and called[1][1] == "OpenControlPanel")
    check("... with a control_panel argument", type(called[1][2]) == "table")
    check("... and the window is open: no sleep, rotation held", NW.active() and NativeApp.state() ~= nil and NW.gyro() == true)
    check("another one meanwhile is refused", select(2, NativeApp.open("light")) == "open")
    check("its hide does not reach the driver (no Suspend)", ev(E.BACKGROUND) == nil and ev(E.HIDE) == nil and #driver == 0)
end)
step(0.8, function()
    check("still open past NOTHING_S: the hide said a window came up", NativeApp.state() ~= nil)
    local r = ev(E.FOREGROUND)
    check("the show goes to the driver as before (its own refresh and book check)", driver[1] == E.FOREGROUND and r == nil)
    check("... and closes our window", NativeApp.state() == nil and grep("its window closed, KOReader is in front again") ~= nil)
    check("... NativeWifi's window runs on for AFTER_S", NW.active())
    driver = {}
    ev(E.SHOW)
    check("a second show (FOREGROUND then SHOW) just goes to the driver", driver[1] == E.SHOW)
end)
step(0.8, function()
    check("then over: rotation free again", not NW.active() and NW.gyro() == false)
    check("... the orientation read again", synced == 1, tostring(synced))
    check("... and a full refresh for the firmware's window", full >= 1, tostring(full))
    -- Nothing comes up.
    log = {}
    NativeApp.open("panel", "control panel")
end)
step(1.0, function()
    check("no hide within NOTHING_S: closed, 'nothing came up'", NativeApp.state() == nil and grep("nothing came up") ~= nil)
end)
step(0.8, function()
    -- A call that blocks while its window is up: its hide and show are still queued when it returns.
    log = {}; driver = {}; NW.fresh()
    check("light settings (blocking): the call is made", NativeApp.open("light", "front light settings") == true)
    check("... returned, but still open to take its queued events", NativeApp.state() ~= nil)
    check("... its queued hide does not reach the driver", ev(E.HIDE) == nil and #driver == 0)
end)
step(0.6, function()
    check("... closed after DRAIN_S, logged with how long it blocked", NativeApp.state() == nil and grep("the call returned after") ~= nil,
        grep("CrossPlay NATIVE front light settings"))
    -- A call that fails, and one this firmware does not have.
    log = {}
    local ok, why = NativeApp.open("bt", "Bluetooth")
    check("a call that fails: false, closed, logged", ok == false and why == "failed" and NativeApp.state() == nil and grep("the call failed") ~= nil)
end)
step(0.8, function()
    NW.fresh()
    local ok, why = NativeApp.open("a2dp", "Bluetooth headphones")
    check("a call not in this firmware: refused before anything opens", ok == false and why == "missing" and not NW.active())
    -- A window that never says it closed.
    NativeApp.open("panel", "control panel"); ev(E.HIDE)
end)
step(3.0, function()
    check("hidden and never shown again: given up after CAP_S", NativeApp.state() == nil and grep("given up waiting") ~= nil)
    -- The held-light notice offers the light settings (CrossPlay.lightHeld, main.lua).
    local cp = require("apps/filemanager/filemanager").instance.crossplay
    called = {}
    cp.lightHeld("level", { at = 12, steps = 3, auto = 1 })
    local box = UIManager:getTopmostVisibleWidget()
    check("held light: says why, with the level", (box.text or ""):find("stayed at 12", 1, true) ~= nil
        and box.text:find("automatic light is on", 1, true) ~= nil, box.text)
    UIManager:forceRePaint(); require("device").screen:shot(os.getenv("KO_SHOTS") .. "/held-light.png")
    box.movable[1][1][3].buttons[1][2].callback()
    check("... its button opens PocketBook's light settings", called[1] and called[1][1] == "OpenFrontLightConfig")
end)
step(1.2, function()
    NativeApp.iv = {}; NativeApp.forget()
    local text = select(1, require("apps/filemanager/filemanager").instance.crossplay.lightSettingsAction())
    check("without the calls (and not a direct start): no button, the steps by hand", text == nil)
end)
run(1)
