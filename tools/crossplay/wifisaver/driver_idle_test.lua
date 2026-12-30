--[[--
The Wi-Fi saver and KOReader's PocketBook driver together, with the firmware's own Wi-Fi shutoff (item 196).

Since KOReader 464 (upstream #16589) the driver pings the firmware (NetMgrPing) only while packets move, so the
firmware switches an idle connection off by itself, 60 to 90 s after the last ping. Until then the driver pinged every
30 s whatever happened, and only the saver switched Wi-Fi off. Here the real frontend/device/pocketbook/device.lua and
the real crossplay_wifisaver.lua run on one clock, against a firmware that drops the connection FIRMWARE_S seconds
after the last ping.

    DRIVER=/abs/device.lua luajit driver_idle_test.lua        (tools/crossplay/wifisaver/run_test.sh)
]]

require("setupkoenv")
local ffi = require("ffi")
local DRIVER = assert(os.getenv("DRIVER"), "DRIVER=/abs/path/to/device.lua")
ffi.cdef("static const int POCKETBOOK_VERSION = 612;")
require("ffi/posix_h")
require("ffi/inkview_h")
local C = ffi.C

-- One clock ------------------------------------------------------------------------------------------------------
local now, tasks = 1000, {}
local UI = {}
function UI:scheduleIn(s, fn) tasks[#tasks + 1] = { at = now + s, fn = fn } end
function UI:nextTick(fn) self:scheduleIn(0, fn) end
function UI:unschedule(fn) for i = #tasks, 1, -1 do if tasks[i].fn == fn then table.remove(tasks, i) end end end
function UI:setDirty() end
function UI:flushSettings() end

-- The firmware -----------------------------------------------------------------------------------------------------
local fw = { on = false, last_ping = 0, pings = 0, radio = 0, limit = 75, dropped = 0, packets = 0, bytes = 0, rate = 0 }
package.loaded["ffi/inkview"] = setmetatable({
    GetDeviceModel = function() return "PB635" end,
    IsTaskActive = function() return 1 end,
    WiFiPower = function(v) fw.radio = v; if v == 0 then fw.on = false end return 0 end,
    NetConnect = function() fw.on, fw.last_ping = true, now; return C.NET_OK end,
    NetDisconnect = function() fw.on = false return 0 end,
    QueryNetwork = function() return fw.on and C.NET_CONNECTED or 0 end,
    NetMgrPing = function() fw.pings, fw.last_ping = fw.pings + 1, now return 0 end,
}, { __index = function() return function() return 0 end end })

--- A second at a time: traffic at fw.rate packets a second, due tasks, the firmware's own timer.
local function run(seconds)
    for _i = 1, seconds do
        now = now + 1
        if fw.on then fw.packets, fw.bytes = fw.packets + fw.rate, fw.bytes + fw.rate * 900 end
        local due = {}
        for i = #tasks, 1, -1 do if tasks[i].at <= now then table.insert(due, 1, table.remove(tasks, i)) end end
        for _j, t in ipairs(due) do t.fn() end
        if fw.on and now - fw.last_ping >= fw.limit then fw.on, fw.radio, fw.dropped = false, 1, fw.dropped + 1 end
    end
end

-- /sys/class/net as on the Verta: eth0 is the wireless interface.
local lfs = require("libs/libkoreader-lfs")
local real_dir, real_attr, real_open = lfs.dir, lfs.attributes, io.open
lfs.dir = function(p)
    if p ~= "/sys/class/net" then return real_dir(p) end
    local names, i = { ".", "..", "lo", "eth0" }, 0
    return function() i = i + 1 return names[i] end
end
lfs.attributes = function(p, what)
    if type(p) == "string" and p:find("^/sys/class/net/") then return p == "/sys/class/net/eth0/wireless" and "directory" or nil end
    return real_attr(p, what)
end
io.open = function(p, mode)
    if p == "/sys/class/net/eth0/statistics/tx_packets" then
        return { read = function() return math.floor(fw.packets) end, close = function() end }
    end
    return real_open(p, mode)
end

-- KOReader around them ----------------------------------------------------------------------------------------------
_G.G_reader_settings = setmetatable({}, { __index = function() return function() return nil end end })
package.loaded["ffi/framebuffer_pocketbook"] = { new = function(_, o) return o end }
package.loaded["ui/uimanager"] = UI
local GOT = {}
package.loaded["device/input"] = { new = function() error(GOT) end }
local Device = assert(loadfile(DRIVER))()
pcall(Device.init, Device)
Device:UIManagerReady(UI)

local logger = require("logger")
local lines = {}
logger.info = function(...)
    local t = {}
    for i = 1, select("#", ...) do t[i] = tostring((select(i, ...))) end
    lines[#lines + 1] = table.concat(t, " ")
end
local W = require("crossplay_wifisaver")
-- Up to 0.5.27 CrossPlay:onNetworkDisconnected only stopped the checks: run on that saver, this test must fail.
W.onDisconnected = W.onDisconnected or function() W.stopChecks() end
W.onDisconnecting = W.onDisconnecting or function() end
local busy = false
local mgr = { state = false }
function mgr:getWifiState() return self.state end
--- KOReader's NetworkMgr:disableWifi: the two events around the driver's turnOffWifi.
function mgr:disableWifi(cb)
    UI:broadcastEvent({ handler = "onNetworkDisconnecting" })
    self:turnOffWifi(function()
        UI:broadcastEvent({ handler = "onNetworkDisconnected" })
        if cb then cb() end
    end)
end
Device:initNetworkManager(mgr)
local gone = 0 -- NetworkDisconnected events
function UI:broadcastEvent(ev)
    if ev.handler == "onNetworkDisconnected" then
        gone = gone + 1
        mgr.state = false -- KOReader's NetworkListener
        W.onDisconnected() -- CrossPlay:onNetworkDisconnected
    elseif ev.handler == "onNetworkDisconnecting" then
        W.onDisconnecting() -- CrossPlay:onNetworkDisconnecting
    end
end
W.deps = function()
    return { NetworkMgr = mgr, UIManager = UI, inkview = require("ffi/inkview"), now = function() return now end,
        busy = function() return busy or next(W.holds) ~= nil end,
        readFile = function(p)
            if p == "/proc/net/wireless" then return "Inter-| sta-|\n face | tus |\n  eth0: 0000   45.  -60.  -256\n" end
            if p == "/proc/net/dev" then return "  eth0: 0 0 0 0 0 0 0 0 " .. math.floor(fw.bytes) .. " 0 0 0 0 0 0 0\n" end
        end }
end

local checks, failed = 0, 0
local function check(name, ok, detail)
    checks = checks + 1
    if not ok then failed = failed + 1 end
    print(string.format("%s %s%s", ok and "ok  " or "FAIL", name, (not ok and detail) and (" -- " .. tostring(detail)) or ""))
end
local function said(pat) for _i, l in ipairs(lines) do if l:find(pat, 1, true) then return l end end end
local function connect(limit, rate, saver_off)
    tasks, lines, gone, busy = {}, {}, 0, false
    W.on_since, W.holds, W.check_fn, W.keep_fn = nil, {}, nil, nil
    fw.limit, fw.rate, fw.pings, fw.dropped = limit or 75, rate or 0, 0, 0
    mgr:turnOnWifi()
    mgr.state = true
    if not saver_off then W.startChecks() end -- CrossPlay:onNetworkConnected
    if W.startKeepUp then W.startKeepUp() end -- not in 0.6.0
end

-- 1. Nothing happens on the connection: off soon, once, and everyone knows.
connect()
run(130)
check("idle: Wi-Fi is off within about two minutes", not fw.on and fw.radio == 0, "radio " .. fw.radio)
check("... announced once", gone == 1, gone)
check("... and nothing is left running", #tasks == 0 or (run(40) or #tasks == 0), #tasks)
check("... the saver no longer counts Wi-Fi as on", W.on_since == nil, W.on_since)

-- 2. The firmware is faster than the saver (its shortest limit; a little LAN chatter keeps the saver from acting).
connect(40)
run(29)
fw.bytes = fw.bytes + 6000 -- one packet over the saver's limit, too few packets for a ping
fw.packets = fw.packets + 2
run(60)
check("the firmware switched Wi-Fi off first", fw.dropped == 1 and not fw.on, fw.dropped)
check("... the saver knows: Wi-Fi is not counted as on any more", W.on_since == nil, W.on_since)
check("... the radio is off as well", fw.radio == 0, fw.radio)
check("... the log says who did it", said("CrossPlay WIFI off: by the firmware (on 1 min)") ~= nil, table.concat(lines, " | "))
lines = {}
run(3600)
check("... KOReader was told, once", gone == 1, gone)
check("... a sleep an hour later is not one with Wi-Fi on", W.onSuspend() == false and said("CrossPlay WIFI off: sleep") == nil, table.concat(lines, " | "))
connect()
run(5)
W.off("test")
check("... and the next connection starts its own count", said("CrossPlay WIFI off: test (on 0 min)") ~= nil, table.concat(lines, " | "))

-- 3. A CrossPlay job that is quiet for minutes (a question on screen, a server that builds a book).
connect()
W.hold("sync")
run(300)
check("a job that is quiet for five minutes keeps its Wi-Fi", fw.on and fw.dropped == 0, "dropped " .. fw.dropped)
W.release("sync")
run(130)
check("... and it goes off once the job is done", not fw.on and fw.radio == 0)

-- 4. A download.
connect(75, 20)
run(600)
check("a download keeps Wi-Fi on", fw.on and fw.dropped == 0, "dropped " .. fw.dropped)
fw.rate = 0
run(130)
check("... and it goes off afterwards, by the saver", not fw.on and said("CrossPlay WIFI off: idle") ~= nil, table.concat(lines, " | "))

-- 5. The connection drops for a moment while a job runs, and comes back by itself.
connect(75, 0)
W.hold("sync")
run(20)
fw.on = false
run(50)
check("a drop during a job leaves the radio on, so that the firmware can reconnect", fw.radio == 1, fw.radio)
fw.on, fw.last_ping = true, now
run(200)
check("... and once back it is kept up for the job", fw.on and fw.dropped == 0, "dropped " .. fw.dropped)
W.release("sync")
run(130)
check("... until the job is done", not fw.on and fw.radio == 0 and W.on_since == nil)

-- 6. Switched off by hand in KOReader's menu.
connect()
run(20)
mgr:disableWifi()
check("switched off by hand: not counted as on", W.on_since == nil and not fw.on and fw.radio == 0, W.on_since)
check("... and the log says so", said("CrossPlay WIFI off: by hand") ~= nil, table.concat(lines, " | "))
run(120)
check("... announced once", gone == 1, gone)

-- 7. The Wi-Fi saver switched off in CrossPlay's menu: a quiet job still keeps its connection (0.6.0 lost it).
connect(75, 0, true)
W.hold("sync")
run(300)
check("saver off: a job that is quiet for five minutes keeps its Wi-Fi", fw.on and fw.dropped == 0, "dropped " .. fw.dropped)
W.release("sync")
run(200)
check("... afterwards the firmware ends it, and no timer is left", not fw.on and fw.dropped == 1 and #tasks == 0,
    string.format("dropped %d, %d timers", fw.dropped, #tasks))

print(string.format("%d checks, %d failed", checks, failed))
os.exit(failed == 0 and 0 or 1)
