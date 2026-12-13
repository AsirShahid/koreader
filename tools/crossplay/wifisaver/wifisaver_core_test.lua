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

-- off / onSuspend / checks with stubs.
local clock, wifi, disabled, power, scheduled, ticks = 0, true, 0, {}, {}, {}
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
        inkview = { WiFiPower = function(v) power[#power + 1] = v end },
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
