--[[--
The PocketBook driver and the firmware's network UI (core fix, tier 3): frontend/device/pocketbook/device.lua.

Runs the real driver file under KOReader's own LuaJIT with InkView, the framebuffer and UIManager stubbed, the
way the Verta drives it: NetworkMgr:turnOnWifi() blocks in NetConnect() while the firmware's network UI runs
over KOReader, and the hide/show events of that UI are only delivered afterwards (device log, Dec 12 2026).

    DRIVER=/abs/device.lua EXPECT=fixed|stock luajit driver_netui_test.lua

EXPECT=stock states what upstream's file does (a sleep and a wake out of a Wi-Fi menu); EXPECT=fixed what the
fork's file must do. run_test.sh runs both, and the fixed expectations against the stock file and against
three broken variants of the fix, which must all fail.
]]

require("setupkoenv")
local ffi = require("ffi")

local DRIVER = assert(os.getenv("DRIVER"), "DRIVER=/abs/path/to/device.lua")
local EXPECT = os.getenv("EXPECT") or "fixed"
local FIXED = EXPECT == "fixed"

-- InkView's constants without the library (ffi/inkview.lua declares the version from the firmware string).
ffi.cdef("static const int POCKETBOOK_VERSION = 612;")
require("ffi/posix_h")
require("ffi/inkview_h")
local C = ffi.C

local iv = { active = 1, throws = false, net_ok = true, during = nil, power = {}, connected = false, pings = 0 }
local inkview = setmetatable({
    GetDeviceModel = function() return "PB635" end,
    WiFiPower = function(v) table.insert(iv.power, v) return 0 end,
    IsTaskActive = function()
        if iv.throws then error("IsTaskActive: no such symbol") end
        return iv.active
    end,
    NetConnect = function()
        if iv.during then iv.during() end
        iv.connected = iv.net_ok
        return iv.net_ok and C.NET_OK or -1
    end,
    NetDisconnect = function() iv.connected = false return 0 end,
    QueryNetwork = function() return iv.connected and C.NET_CONNECTED or 0 end,
    NetMgrPing = function() iv.pings = iv.pings + 1 return 0 end,
}, { __index = function() return function() return 0 end end })
package.loaded["ffi/inkview"] = inkview

-- UIManager's scheduler, by hand: a task runs on the first tick whose time has reached it, and a task
-- scheduled during a tick never runs in that same tick (as in UIManager:_checkTasks).
local UI
local function freshUI()
    UI = { now = 100, tasks = {}, dirty = {}, flushed = 0 }
    function UI:scheduleIn(s, fn) table.insert(self.tasks, { at = self.now + s, fn = fn }) end
    function UI:nextTick(fn) table.insert(self.tasks, { at = self.now, fn = fn }) end
    function UI:unschedule(fn)
        for i = #self.tasks, 1, -1 do
            if self.tasks[i].fn == fn then table.remove(self.tasks, i) end
        end
    end
    function UI:setDirty(_, mode) table.insert(self.dirty, mode) end
    function UI:flushSettings() self.flushed = self.flushed + 1 end
    function UI:broadcastEvent() end
    function UI:tick(after_s)
        self.now = self.now + (after_s or 0)
        local due, keep = {}, {}
        for _, task in ipairs(self.tasks) do
            table.insert(task.at <= self.now and due or keep, task)
        end
        self.tasks = keep
        for _, task in ipairs(due) do task.fn() end
    end
    package.loaded["ui/uimanager"] = UI
end

_G.G_reader_settings = setmetatable({}, { __index = function() return function() return nil end end })
package.loaded["ffi/framebuffer_pocketbook"] = { new = function(_, o) return o end }

-- PocketBook:init() builds handleMiscEv for device/input: take it from there and stop.
local GOT = {}
local captured
package.loaded["device/input"] = { new = function(_, o) captured = o; error(GOT) end }

local Device = assert(loadfile(DRIVER))()

-- The driver's log lines (after the driver is loaded: loading KOReader's modules sets the logger up anew).
local logger = require("logger")
local log_lines = {}
local real_info = logger.info
logger.info = function(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
    log_lines[#log_lines + 1] = table.concat(parts, " ")
end
assert(Device.model == "PB635", "the driver did not pick the Verta: " .. tostring(Device.model))

local checks, failed = 0, 0
local function check(name, ok, detail)
    checks = checks + 1
    if not ok then failed = failed + 1 end
    print(string.format("CHECK %s %s%s", ok and "ok  " or "FAIL", name, (not ok and detail) and (" -- " .. detail) or ""))
end

local HIDE, BG, FG, SHOW = C.EVT_HIDE, C.EVT_BACKGROUND, C.EVT_FOREGROUND, C.EVT_SHOW

--- A reader that has just started: a new handleMiscEv (its own quasiSuspended) and network manager.
local function start()
    freshUI()
    iv.active, iv.throws, iv.net_ok, iv.during, iv.power = 1, false, true, nil, {}
    iv.connected, iv.pings = false, 0
    Device.network_ui_guard, Device.network_ui_seen = nil, nil
    log_lines = {}
    captured = nil
    local ok, err = pcall(Device.init, Device)
    assert(not ok and err == GOT and captured and captured.handleMiscEv, "init did not reach device/input: " .. tostring(err))
    Device:UIManagerReady(UI)
    local mgr = { getWifiState = function() return iv.connected end }
    Device:initNetworkManager(mgr)
    local r = { mgr = mgr, misc = captured.handleMiscEv, input = captured }
    --- Delivers InkView events as input.lua does; returns what the driver made of them ("Suspend Resume").
    function r.deliver(codes)
        local out = {}
        for _, code in ipairs(codes) do
            local res = r.misc(captured, { type = C.EV_MSC, code = code, value = 0 })
            if res then out[#out + 1] = res end
        end
        return table.concat(out, " ")
    end
    --- A Wi-Fi turn-on during which the firmware's network UI comes and goes; returns the events it leaves.
    function r.turnOnWithMenu(events, callback)
        local queued
        iv.during = function() queued = events or { HIDE, BG, FG, SHOW } end
        r.mgr:turnOnWifi(callback)
        iv.during = nil
        return queued
    end
    return r
end

local function has(list, v)
    for _, x in ipairs(list) do if x == v then return true end end
    return false
end

-- A. The firmware's network UI came and went during NetConnect (the Dec 12 log).
do
    local r = start()
    local queued = r.turnOnWithMenu()
    UI:tick(0)
    local got = r.deliver(queued)
    if FIXED then
        check("A menu during NetConnect: no sleep, no wake", got == "", "got '" .. got .. "'")
        check("A the screen is refreshed in full after the menu", has(UI.dirty, "full"), table.concat(UI.dirty, ","))
        check("A settings are still flushed on hide", UI.flushed == 2, tostring(UI.flushed))
        check("A one log line per hide event", #log_lines == 2 and log_lines[1]:find("not a suspend", 1, true) ~= nil,
            table.concat(log_lines, " | "))
    else
        check("A (stock) menu during NetConnect is taken for a sleep and a wake", got == "Suspend Resume", "got '" .. got .. "'")
    end
end

-- B. An ordinary sleep, no Wi-Fi involved: unchanged.
do
    local r = start()
    iv.active = 0
    local down = r.deliver({ BG, HIDE })
    iv.active = 1
    local up = r.deliver({ FG, SHOW })
    check("B ordinary sleep and wake", down == "Suspend" and up == "Resume", down .. " / " .. up)
    check("B ordinary wake repaints as before (ui, not full)", not has(UI.dirty, "full") and has(UI.dirty, "ui"),
        table.concat(UI.dirty, ","))
end

-- C. Wi-Fi connects without a menu; a sleep three seconds later is a sleep, even if the task still reads active.
do
    local r = start()
    r.mgr:turnOnWifi()
    UI:tick(0)
    UI:tick(3)
    local got = r.deliver({ HIDE, BG })
    check("C a sleep after the guard ran out is a sleep", got == "Suspend", "got '" .. got .. "'")
    if FIXED then check("C the guard is off", Device.network_ui_guard == nil) end
end

-- D. Guard on, but something covers the reader when the hide arrives (locked, another app): a real hide.
do
    local r = start()
    local queued = r.turnOnWithMenu({ HIDE, BG })
    UI:tick(0)
    iv.active = 0
    local got = r.deliver(queued)
    check("D hide while not in front is a sleep", got == "Suspend", "got '" .. got .. "'")
end

-- E. The turn-on's callback blocks for 30 s (a sync, a download) before the event loop runs again.
do
    local r = start()
    local queued = r.turnOnWithMenu(nil, function() UI.now = UI.now + 30 end)
    UI:tick(0)
    local got = r.deliver(queued)
    if FIXED then
        check("E menu events after a long callback: still no sleep", got == "", "got '" .. got .. "'")
    else
        check("E (stock) sleep and wake", got == "Suspend Resume", "got '" .. got .. "'")
    end
    UI:tick(1)
    UI:tick(1.5)
    iv.active = 0
    check("E and a sleep 2.5 s after the loop is back is a sleep", r.deliver({ HIDE }) == "Suspend")
end

-- F. A firmware without IsTaskActive: behave as before the fix.
do
    local r = start()
    local queued = r.turnOnWithMenu()
    UI:tick(0)
    iv.throws = true
    local got = r.deliver(queued)
    check("F IsTaskActive missing: stock behaviour", got == "Suspend Resume", "got '" .. got .. "'")
end

-- G. After a menu, the next real sleep and wake are untouched and repaint as before.
do
    local r = start()
    r.deliver(r.turnOnWithMenu())
    UI:tick(0)
    UI:tick(2.1)
    UI.dirty = {}
    iv.active = 0
    local down = r.deliver({ HIDE, BG })
    iv.active = 1
    local up = r.deliver({ FG, SHOW })
    check("G sleep and wake after a menu", down == "Suspend" and up == "Resume", down .. " / " .. up)
    check("G that wake does not flash", not has(UI.dirty, "full"), table.concat(UI.dirty, ","))
end

-- H. A second turn-on while the first guard is running out keeps the guard on for its own menu.
do
    local r = start()
    r.mgr:turnOnWifi()
    UI:tick(0)
    UI:tick(1.5)
    local queued = r.turnOnWithMenu()
    UI:tick(0)
    UI:tick(1) -- 2.5 s after the first turn-on's first tick
    local got = r.deliver(queued)
    if FIXED then
        check("H second turn-on re-arms the guard", got == "", "got '" .. got .. "'")
    else
        check("H (stock) sleep and wake", got == "Suspend Resume", "got '" .. got .. "'")
    end
end

-- I. Other orders the firmware may send the four events in.
for name, order in pairs({ ["bg first"] = { BG, HIDE, SHOW, FG }, ["interleaved"] = { HIDE, SHOW, BG, FG } }) do
    local r = start()
    local queued = r.turnOnWithMenu(order)
    UI:tick(0)
    local got = r.deliver(queued)
    if FIXED then
        check("I " .. name .. ": no sleep, no wake", got == "", "got '" .. got .. "'")
    else
        check("I (stock) " .. name .. " makes a sleep", got:find("Suspend", 1, true) ~= nil, "got '" .. got .. "'")
    end
end

-- J. NetConnect fails (no network picked): the callback still runs, the guard still covers the menu.
do
    local r = start()
    local called = false
    iv.net_ok = false
    local queued = r.turnOnWithMenu(nil, function() called = true end)
    UI:tick(0)
    local got = r.deliver(queued)
    check("J failed connect: callback runs", called)
    if FIXED then
        check("J failed connect: no sleep out of the menu", got == "", "got '" .. got .. "'")
        check("J failed connect: the radio is off again", table.concat(iv.power, " ") == "1 0", table.concat(iv.power, " "))
    end
end

-- K. The radio follows a turn-on that worked, and a turn-off.
if FIXED then
    local r = start()
    r.mgr:turnOnWifi()
    check("K connected: the radio stays on", table.concat(iv.power, " ") == "1", table.concat(iv.power, " "))
    check("K connected: the driver's own pings start", iv.pings == 1, tostring(iv.pings))
    local called = false
    r.mgr:turnOffWifi(function() called = true end)
    check("K turned off: the radio is off, the callback runs", table.concat(iv.power, " ") == "1 0" and called,
        table.concat(iv.power, " "))
end

-- L. A turn-on that throws (the firmware's library, or the callback) does not leave the guard on.
if FIXED then
    local r = start()
    iv.during = function() error("NetConnect") end
    local ok = pcall(r.mgr.turnOnWifi, r.mgr)
    iv.during = nil
    UI:tick(0)
    UI:tick(2.1)
    check("L a turn-on that fails half way: the guard runs out", not ok and Device.network_ui_guard == nil)
end

logger.info = real_info
print(string.format("DRIVER NETUI %s (%s): %d checks, %d failed", failed == 0 and "PASS" or "FAIL", EXPECT, checks, failed))
os.exit(failed == 0 and 0 or 1)
