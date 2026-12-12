-- Battery log lines (crossplay_battery.lua). Run: tools/crossplay/battery/run_test.sh
local Battery = require("crossplay_battery")
local failed, total = 0, 0
local function eq(a, b, name) total = total + 1; if a ~= b then failed = failed + 1; print("FAIL " .. name .. "\n  got  " .. tostring(a) .. "\n  want " .. tostring(b)) end end

local function pd(pct, charging) return { getCapacityHW = function() return pct end, isChargingHW = function() return charging end } end
eq(Battery.read(pd(87.4, false)).pct, 87, "rounded reading")
eq(Battery.read(pd(-1, false)), nil, "no reading below 0")
eq(Battery.read(pd(nil, false)), nil, "no reading at all")
eq(Battery.read({ getCapacity = function() return 50 end, isChargingHW = function() error("x") end }).charging, false, "getCapacity fallback, charging error is false")

eq(Battery.duration(59), "0m", "under a minute")
eq(Battery.duration(7 * 3600 + 31 * 60), "7h 31m", "hours")
eq(Battery.duration(2 * 86400 + 3 * 3600 + 10), "2d 3h", "days")

local t0 = 1797000000
local s = {}
local lines = {}
local log = function(l) lines[#lines + 1] = l end
eq(Battery.note(pd(91, false), s, "start", log, t0), "CrossPlay BATTERY 91% discharging (start)", "first reading has no change")
eq(s.battery_last.pct, 91, "remembered")
eq(Battery.note(pd(90, false), s, "sleep", log, t0 + 600), "CrossPlay BATTERY 90% discharging (sleep; was 91%, -1 in 10m)", "under an hour: no rate")
eq(Battery.note(pd(87, false), s, "wake", log, t0 + 600 + 14 * 3600 + 2 * 60),
    "CrossPlay BATTERY 87% discharging (wake; was 90%, -3 in 14h 02m, 5.1%/day)", "overnight rate")
eq(Battery.note(pd(95, true), s, "log", log, t0 + 20 * 3600), "CrossPlay BATTERY 95% charging (log; was 87%, +8 in 5h 48m, charged)", "charged")
eq(Battery.note(pd(94, false), s, "sleep", log, t0 + 22 * 3600), "CrossPlay BATTERY 94% discharging (sleep; was 95%, -1 in 2h 00m)", "no rate right after charging")
eq(Battery.note(pd(94, false), s, "start", log, t0), "CrossPlay BATTERY 94% discharging (start; was 94%, clock moved back)", "clock moved back")
eq(#lines, 6, "every note logged")
eq(Battery.note(pd(nil, false), s, "wake", log, t0), nil, "no reading: nothing logged")
eq(#lines, 6, "still six")
print(string.format("%d checks, %d failed", total, failed))
os.exit(failed == 0 and 0 or 1)
