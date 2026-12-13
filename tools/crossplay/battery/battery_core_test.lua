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
-- The existing readings delimit one foreground interval. Keep diagnostics out of settings.
local tr, state, elapsed, cpu = {}, {}, 50, 9.5
local function clocks() return elapsed, cpu end
local lamp = pd(54, false)
lamp.frontlightIntensity = function() return 9 end
Battery.note(lamp, state, "wake", log, t0, tr, clocks)
elapsed, cpu = 515, 16
local dark = pd(44, false)
dark.frontlightIntensity = function() return 0 end
local line = Battery.note(dark, state, "sleep", log, t0 + 1218, tr, clocks)
eq(line:find("[use prev=54 wall=1218 mono=465 cpu=6.5 pages=0 light=9:0 samples=-]", 1, true) ~= nil, true, "wall vs monotonic, process time, light samples on existing line")
eq(#lines, 8, "no extra log lines")
eq(state.battery_last.samples, nil, "no trace in settings")
eq(tr.start, nil, "sleep discards the foreground window")
local reads, pct, plugged = 0, 54, false
local meter = {
    getCapacityHW = function() reads = reads + 1; return pct end,
    isChargingHW = function() return plugged end,
    frontlightIntensity = function() error("no lamp") end,
}
Battery.note(meter, state, "wake", log, t0, tr, clocks)
for i = 1, 100 do Battery.checkpoint(tr, true, t0 + i) end
eq(reads, 1, "no gauge reads during rapid paging")
pct = 53
Battery.checkpoint(tr, false, t0 + 180)
Battery.checkpoint(tr, true, t0 + 181)
pct = 47
Battery.checkpoint(tr, true, t0 + 366)
eq(reads, 3, "shared three-minute throttle for all events")
eq(#lines, 9, "no sample writes")
eq(state.battery_last.pct, 54, "no sample settings changes")
local interval = Battery.note(meter, state, "log", log, t0 + 600, tr, clocks)
eq(interval:find("pages=102 light=?:? samples=180:53:?,366:47:?]", 1, true) ~= nil, true, "samples carry offsets, percentage and optional light")
eq(#tr.start.samples, 0, "upload splits the interval")
for i = 1, 12 do Battery.checkpoint(tr, true, t0 + 600 + i * 180) end
eq(#tr.start.samples, 8, "bounded trace")
eq(tr.start.samples[1], "900:47:?", "latest eight only")
plugged = true
Battery.checkpoint(tr, false, t0 + 3000)
plugged = false
local mixed = Battery.note(meter, state, "sleep, Wi-Fi was on", log, t0 + 3100, tr, clocks)
eq(mixed:find("2400:47c:?", 1, true) ~= nil, true, "mark charging sample")
local prior = reads
Battery.checkpoint(tr, true, t0 + 4000)
eq(reads, prior, "nothing sampled when suspended")
Battery.note(meter, state, "wake", log, t0 + 5000, tr, clocks)
local reset = Battery.note(meter, state, "start", log, t0 + 5400, tr, clocks)
eq(reset:find("[use", 1, true), nil, "no restart attribution")
local plain = Battery.note(meter, state, "log", log, t0 + 5500, tr, function() error("no clock") end)
eq(plain:find("(log;", 1, true) ~= nil and not plain:find("[use", 1, true), true, "a failing diagnostic never loses the battery line")
print(string.format("%d checks, %d failed", total, failed))
os.exit(failed == 0 and 0 or 1)
