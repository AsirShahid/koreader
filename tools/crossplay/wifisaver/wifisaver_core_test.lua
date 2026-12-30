-- crossplay_wifisaver.lua logic, plain LuaJIT: tools/crossplay/wifisaver/run_test.sh
package.preload["logger"] = function()
    local t = { lines = {} }
    local function add(...) t.lines[#t.lines + 1] = table.concat({ ... }, " ") end
    t.info, t.dbg, t.warn, t.err = add, add, add, add
    return t
end
package.preload["crossplay_meter"] = function()
    return { parseWireless = function(text)
        local iface = text:match("\n%s*([%w]+):")
        return iface and { iface = iface } or nil
    end }
end
local logger = require("logger")
local W = require("crossplay_wifisaver")
local checks, failed = 0, 0
local function check(cond, what)
    checks = checks + 1
    if not cond then failed = failed + 1; print("FAIL " .. what) end
end
local function eq(a, b, what) check(a == b, what .. " (got " .. tostring(a) .. ", want " .. tostring(b) .. ")") end

-- txBytes: the Verta's /proc/net/dev layout (Linux 5.10).
local dev = [[
Inter-|   Receive                                                |  Transmit
 face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
    lo:    1200      12    0    0    0     0          0         0     1200      12    0    0    0     0       0          0
  eth0: 5123456    4100    0    3    0     0          0        17   654321     2900    0    0    0     0       0          0
]]
eq(W.txBytes(dev, "eth0"), 654321, "transmit bytes of eth0")
eq(W.txBytes(dev, "lo"), 1200, "another interface")
eq(W.txBytes(dev, "wlan0"), nil, "missing interface")
eq(W.txBytes(nil, "eth0"), nil, "no file")

-- step: two quiet windows in a row switch off; real use, a running job, a counter reset or no reading do not.
local q, off = W.step(1000, 1000 + 3000, 0, false)
check(q == 1 and not off, "one quiet window (3 KB: pings, DHCP) is not enough")
q, off = W.step(4000, 4000 + 2000, q, false)
check(q == 2 and off, "second quiet window: off")
q, off = W.step(1000, 1000 + 200000, 1, false)
check(q == 0 and not off, "real use (200 KB) resets the count")
q, off = W.step(1000, 1100, 1, true)
check(q == 0 and not off, "a CrossPlay job running: never off")
q, off = W.step(5000, 100, 1, false)
check(q == 0 and not off, "counter went back (interface reset): start over")
q, off = W.step(nil, 100, 1, false)
check(q == 0 and not off, "no reading: keep")
q, off = W.step(0, 4 * 1024, 1, false)
check(q == 0 and not off, "exactly the limit counts as use")

-- netBytes: sums rx + tx across all non-loopback interfaces; ignores lo/dummy.
local dev2 = [[
Inter-|   Receive                                                |  Transmit
 face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
    lo:   99999      12    0    0    0     0          0         0    99999      12    0    0    0     0       0          0
dummy0:   88888      10    0    0    0     0          0         0    88888      10    0    0    0     0       0          0
  eth0:       0       0    0    0    0     0          0         0        0       0    0    0    0     0       0          0
 wlan0: 1200000     900    0    0    0     0          0         0    50000     400    0    0    0     0       0          0
]]
local nb = W.netBytes(dev2, "eth0")
check(nb ~= nil and nb.rx == 1200000 and nb.tx == 50000 and #nb.ifaces == 2, "netBytes sums eth0 + wlan0, ignores lo/dummy0")
check(W.netBytes("    lo: 100 1 0 0 0 0 0 0 100 1 0 0 0 0 0 0\n", "eth0") == nil, "netBytes nil when only lo")

-- step with { rx, tx } tables: broken tx=0 driver still resets idle on >= 64 KB rx download, while LAN chatter stays quiet.
q, off = W.step({ rx = 0, tx = 0 }, { rx = 12 * 1024, tx = 500 }, 0, false)
check(q == 1 and not off, "12 KB rx LAN chatter + 500 B tx is still quiet")
q, off = W.step({ rx = 12 * 1024, tx = 500 }, { rx = 24 * 1024, tx = 900 }, q, false)
check(q == 2 and off, "second window of LAN chatter switches off")
q, off = W.step({ rx = 0, tx = 0 }, { rx = 500 * 1024, tx = 0 }, 1, false)
check(q == 0 and not off, "500 KB download with stuck tx=0 resets quiet")
q, off = W.step({ rx = 500 * 1024, tx = 0 }, { rx = 100, tx = 0 }, 1, false)
check(q == 0 and not off, "rx counter rollback resets quiet")

-- hold / release refcounting.
W.holds = {}
W.hold("sync")
W.hold("sync")
check(W.holds.sync == 2, "hold refcounts nested acquires")
W.release("sync")
check(W.holds.sync == 1, "first release leaves hold active")
W.release("sync")
check(W.holds.sync == nil, "second release clears hold")
W.release("missing")
check(next(W.holds) == nil, "releasing unknown key is safe")

-- Real default busy() checks holds, MeterUI.isBusy(), Meter.active, and recent Meter.last_http_at.
do
    local saved_deps = W.deps
    local fake_now = 1000
    package.loaded["ui/network/manager"] = {}
    package.loaded["ui/uimanager"] = {}
    package.loaded["crossplay_bg"] = { jobs = {} }
    local fake_mui = { contexts = {}, active = 0, dialogs = {} }
    fake_mui.isBusy = function() return fake_mui.active > 0 or next(fake_mui.contexts) ~= nil or next(fake_mui.dialogs) ~= nil end
    package.loaded["crossplay_meterui"] = fake_mui
    local fake_meter = { active = nil, last_http_at = nil }
    package.loaded["crossplay_meter"] = fake_meter
    local d = saved_deps()
    d.now = function() return fake_now end
    check(d.busy() == false, "default busy() false when nothing active")
    W.hold("sync")
    check(d.busy() == true, "default busy() true while WifiSaver.hold active")
    W.release("sync")
    check(d.busy() == false, "default busy() false after release")
    fake_mui.active = 1
    check(d.busy() == true, "default busy() true while MeterUI.run active")
    fake_mui.active = 0
    fake_mui.dialogs["dlg"] = true
    check(d.busy() == true, "default busy() true while kept MeterUI dialog open")
    fake_mui.dialogs["dlg"] = nil
    fake_meter.active = {}
    check(d.busy() == true, "default busy() true while Meter.active in-process")
    fake_meter.active = nil
    fake_meter.last_http_at = 985
    check(d.busy() == true, "default busy() true when in-process HTTP happened < CHECK_S ago")
    fake_now = 1015
    check(d.busy() == false, "default busy() false once in-process HTTP is >= CHECK_S old")
    package.loaded["crossplay_meter"] = nil
    package.loaded["crossplay_meterui"] = nil
    package.loaded["crossplay_bg"] = nil
end

-- off / onSuspend / checks with stubs.
local clock, wifi, disabled, power, scheduled, ticks = 0, true, 0, {}, {}, {}
local pings = 0
local tx = 0
local busy = false
W.deps = function()
    return {
        NetworkMgr = {
            isWifiOn = function() return wifi end,
            disableWifi = function(_self, cb) disabled = disabled + 1; wifi = false; if cb then cb() end end,
        },
        UIManager = {
            scheduleIn = function(_self, s, fn) scheduled[#scheduled + 1] = { at = clock + s, fn = fn } end,
            unschedule = function(_self, fn)
                for i = #scheduled, 1, -1 do if scheduled[i].fn == fn then table.remove(scheduled, i) end end
            end,
            nextTick = function(_self, fn) ticks[#ticks + 1] = fn end,
        },
        readFile = function(p)
            if p == "/proc/net/wireless" then return "Inter-| sta-|\n face | tus |\n  eth0: 0000   45.  -60.  -256\n" end
            if p == "/proc/net/dev" then return "  eth0: 0 0 0 0 0 0 0 0 " .. tx .. " 0 0 0 0 0 0 0\n" end
        end,
        now = function() return clock end,
        inkview = { WiFiPower = function(v) power[#power + 1] = v end, NetMgrPing = function() pings = pings + 1 end },
        busy = function() return busy end,
    }
end
local function advance(s)
    clock = clock + s
    local due = {}
    for i = #scheduled, 1, -1 do if scheduled[i].at <= clock then due[#due + 1] = table.remove(scheduled, i) end end
    for _i, d in ipairs(due) do d.fn() end
end

-- Two quiet half-minute windows, not a full two minutes of idle radio time.
wifi = true
W.startChecks()
advance(30)
check(wifi and W.quiet == 1, "one idle half-minute is not enough")
advance(30)
check(not wifi and disabled == 1 and power[1] == 0, "idle radio off at 60 s")
W.stopChecks()
wifi, disabled, power = true, 0, {}

-- Sleep with Wi-Fi on: off on the next tick (after the other Suspend handlers), radio powered down.
check(W.onSuspend() == true and disabled == 0, "sleep: not yet (other Suspend handlers first)")
ticks[1](); ticks = {}
check(disabled == 1 and power[1] == 0, "then Wi-Fi off and the radio powered down")
check(logger.lines[#logger.lines]:find("CrossPlay WIFI off: sleep", 1, true) ~= nil, "logged: " .. tostring(logger.lines[#logger.lines]))
check(W.onSuspend() == false, "sleep with Wi-Fi already off: nothing")

-- Awake: connected at t=0, a sync moves 50 KB in the first window, then quiet.
wifi, disabled, power = true, 0, {}
check(W.startChecks() == true and #scheduled == 1, "checks start on connect")
tx = 50000; advance(60)
check(wifi and W.quiet == 0, "first window: a sync, Wi-Fi kept")
tx = tx + 2000; advance(60)
check(wifi and W.quiet == 1, "one quiet window: kept")
busy = true; tx = tx + 100; advance(60)
check(wifi and W.quiet == 0, "a job running: kept, count reset")
busy = false; tx = tx + 100; advance(60)
tx = tx + 100; advance(60)
check(not wifi and disabled == 1 and power[1] == 0, "two quiet windows: off")
check(logger.lines[#logger.lines]:find("idle 1 min", 1, true) ~= nil, "logged as idle 1 min")
check(#scheduled == 0, "no checks left once off")

-- Sleep when REQ_KEYLOCK dropped NET_CONNECTED right before Suspend (isWifiOn() false, on_since set): still powers radio off.
wifi, disabled, power = true, 0, {}
W.startChecks()
wifi = false
check(W.onSuspend() == true, "sleep after REQ_KEYLOCK drop still powers radio down")
ticks[1](); ticks = {}
check(power[1] == 0, "radio WiFiPower(0) called even after early NET_CONNECTED drop")

-- Wi-Fi switched off by someone else: the checks stop themselves.
wifi = true; W.startChecks(); wifi = false; advance(60)
check(#scheduled == 0, "Wi-Fi already off: checks stop")

-- keepUp: the driver stops pinging when nothing is sent (upstream #16589), so a quiet job pings itself.
W.stopChecks()
wifi, busy, pings, scheduled = true, false, 0, {}
W.startKeepUp()
advance(30)
check(pings == 0 and #scheduled == 1, "no job: no pings, the firmware may end an idle connection")
busy = true
advance(30); advance(30); advance(30)
check(pings == 3, "a job with no traffic: one ping every 30 s (got " .. pings .. ")")
W.startKeepUp()
check(#scheduled == 1, "connected again: still one timer")
busy = false; advance(30)
check(pings == 3 and #scheduled == 1, "the job is over: no more pings")
busy, wifi = true, false; advance(30)
check(pings == 3 and #scheduled == 1, "Wi-Fi drops during a job: no ping, the timer waits for it to come back")
wifi = true; advance(30)
check(pings == 4 and #scheduled == 1, "... and pings again once it is back")
busy, wifi = false, false; advance(30)
check(pings == 4 and #scheduled == 0 and W.keep_fn == nil, "Wi-Fi off and no job: the timer ends")
wifi = true; W.startKeepUp(); W.stopKeepUp()
check(#scheduled == 0, "stopKeepUp takes the timer away")
do
    local d0 = W.deps
    W.deps = function()
        local d = d0()
        d.inkview = setmetatable({}, { __index = function(_t, k) error("missing symbol " .. k) end })
        return d
    end
    W.startKeepUp()
    check(pcall(advance, 30) and #scheduled == 1, "a firmware without NetMgrPing: no error, the timer goes on")
    W.stopKeepUp()
    W.deps = d0
end
busy = false

-- No wireless interface: no checks.
local saved = W.deps
W.deps = function() local d = saved(); d.readFile = function() return nil end; return d end
wifi = true
check(W.startChecks() == false and #scheduled == 0, "no /proc/net/wireless: no checks")

-- applies(): PocketBook only.
W.deps = saved
check(W.applies({ isPocketBook = function() return true end }) == true, "applies on PocketBook")
check(W.applies({ isPocketBook = function() return false end }) == false, "not elsewhere")

print(string.format("%d checks, %d failed", checks, failed))
os.exit(failed == 0 and 0 or 1)
