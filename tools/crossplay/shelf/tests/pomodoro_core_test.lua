-- Pure-logic tests for Pomodoro; mirrors CrossPlay's host-tests/pomodoro/test_pomodoro.cpp (v1.16.3).
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/pomodoro_core_test.lua
local Core = require("shelf/items/pomodoro/core")
local T = require("testlib")

local H, M, S = Core.HOURS, Core.MINUTES, Core.SECONDS

-- entry -------------------------------------------------------------------------------------------
do
    local e = Core.Entry.new()
    e:select(M)
    e:digit(2); e:digit(5)
    T.ok(e.value[2] == 25 and e:seconds() == 1500, "entry: 2 then 5 reads 25 min")
    e:digit(7)
    T.eq(e.value[2], 57, "entry: a third digit shifts (57)")
    e:backspace()
    T.eq(e.value[2], 50, "entry: DEL leaves a lone tens digit")
    e:digit(3)
    T.eq(e.value[2], 53, "entry: the next digit completes it")
    e:backspace(); e:backspace()
    T.eq(e.value[2], 0, "entry: the second DEL clears")
    e:digit(9); e:clear()
    T.ok(e.value[2] == 0 and e.replace, "entry: CLR zeroes the field and the next digit replaces")
    e:select(H); e:digit(1)
    e:select(S); e:digit(3); e:digit(0)
    T.eq(e:seconds(), 3600 + 30, "entry: 1 h and 30 s")

    local m = Core.Entry.new()
    m:select(M); m:digit(9); m:digit(0)
    T.eq(m:seconds(), 5400, "entry: 90 minutes rolls over to the same length")
    local big = Core.Entry.new()
    big.value = { 99, 99, 99 }
    T.eq(big:seconds(), Core.MAX_SECONDS, "entry: the maximum is capped at 99:59:59")
    local s = Core.Entry.new()
    s:setSeconds(3725)
    T.ok(s.value[1] == 1 and s.value[2] == 2 and s.value[3] == 5, "entry: setSeconds(3725) is 1:02:05")
    s:setSeconds(Core.MAX_SECONDS)
    T.ok(s.value[1] == 99 and s.value[2] == 59 and s.value[3] == 59, "entry: setSeconds(max) is 99:59:59")

    -- first digit replaces what the field held, then shifts (calculator rules)
    local r = Core.Entry.new()
    r:setSeconds(25 * 60); r:select(M)
    r:digit(4)
    T.eq(r.value[2], 4, "entry: selecting a field, the first digit replaces its value")
    r:digit(5); r:digit(6)
    T.eq(r.value[2], 56, "entry: digits then shift (45, 56)")
    r:select(H); r:digit(9); r:digit(9); r:digit(9)
    T.eq(r.value[1], 99, "entry: a field never exceeds two digits (999 shows 99)")
    local z = Core.Entry.new()
    z:select(S); z:backspace()
    T.ok(z.value[3] == 0 and z.replace, "entry: DEL on an empty field stays empty")
end

-- timer (wall clock, ms) --------------------------------------------------------------------------
do
    local t = Core.Timer.new()
    t:start(60, 1000)
    T.eq(t:remainingMs(1000), 60000, "timer: full at the start")
    T.eq(t:remainingMs(31000), 30000, "timer: half left after 30 s")
    T.ok(not t:finished(60999), "timer: not finished 1 ms early")
    T.ok(t:finished(61000) and t:remainingMs(99999) == 0, "timer: finished at the end, never negative")
    T.eq(t:endMs(), 61000, "timer: endMs is start plus length")
    -- Pause freezes it; resume continues from there.
    t:pause(31000)
    T.ok(t:remainingMs(500000) == 30000 and not t:finished(500000), "timer: pause freezes the time")
    T.eq(t:endMs(), nil, "timer: a paused timer has no end time")
    t:resume(600000)
    T.eq(t:remainingMs(610000), 20000, "timer: resume continues from the frozen time")
    T.eq(t:endMs(), 630000, "timer: the new end after resume")
    -- Real epoch milliseconds are exact.
    local w = Core.Timer.new()
    local base = 1.7e12 + 123
    w:start(10, base)
    T.eq(w:remainingMs(base + 2001), 7999, "timer: epoch milliseconds stay exact")
    T.ok(w:finished(base + 10000), "timer: finished at the end on the epoch clock")
    -- A clock set back never gives more than was left.
    T.eq(w:remainingMs(base - 5000), 10000, "timer: clock set back does not add time")
    -- A late wake (standby for minutes) still finds the right answer from the clock alone.
    T.ok(w:finished(base + 600000), "timer: a tick that fires 10 minutes late finds it finished")
    T.eq(w:endMs(), base + 10000, "timer: and still knows when it ended")
end

-- snapshot / restore ------------------------------------------------------------------------------
do
    local now = 1.7e12
    local t = Core.Timer.new()
    t:start(900, now)
    local snap = t:snapshot()
    T.ok(snap.end_ms == now + 900000 and snap.total_ms == 900000 and snap.left_ms == nil, "snapshot: running keeps the end time")
    local r = Core.Timer.restore(snap, now + 300000)
    T.ok(r.running and r:remainingMs(now + 300000) == 600000, "restore: a running session resumes with the right time left")
    T.eq(r:endMs(), now + 900000, "restore: and the same end time")
    local late = Core.Timer.restore(snap, now + 1000000)
    T.ok(late.running and late:finished(now + 1000000), "restore: a session that ended while closed is finished")
    T.eq(late:endMs(), now + 900000, "restore: and says when it ended")
    t:pause(now + 100000)
    snap = t:snapshot()
    T.ok(snap.left_ms == 800000 and snap.end_ms == nil, "snapshot: paused keeps the time left")
    local p = Core.Timer.restore(snap, now + 99999999)
    T.ok(not p.running and p:remainingMs(now + 99999999) == 800000, "restore: a paused session stays paused with the same time")
    T.eq(Core.Timer.new():snapshot(), nil, "snapshot: an idle timer saves nothing")
    T.eq(Core.Timer.restore(nil, now), nil, "restore: nil data")
    T.eq(Core.Timer.restore({ total_ms = 0, end_ms = 5 }, now), nil, "restore: zero length is rejected")
    T.eq(Core.Timer.restore({ total_ms = "x", end_ms = 5 }, now), nil, "restore: junk length is rejected")
    T.eq(Core.Timer.restore({ total_ms = 1000 }, now), nil, "restore: neither end nor left is rejected")
    local back = Core.Timer.restore({ total_ms = 60000, end_ms = now + 9 * 3600000 }, now)
    T.eq(back:remainingMs(now), 60000, "restore: an end far in the future (clock moved back) is capped to the length")
end

-- display -----------------------------------------------------------------------------------------
do
    T.eq(Core.displaySeconds(60000), 60, "display: 60000 ms is 60 s")
    T.eq(Core.displaySeconds(59999), 60, "display: rounds up, so it never shows 0 early")
    T.eq(Core.displaySeconds(55001), 60, "display: 55001 ms is 60 s")
    T.eq(Core.displaySeconds(55000), 55, "display: 55000 ms is 55 s")
    T.eq(Core.displaySeconds(1), 5, "display: 1 ms is 5 s")
    T.eq(Core.displaySeconds(0), 0, "display: 0 is 0")
    local t = Core.Timer.new()
    t:start(12, 0)
    T.eq(t:shownSeconds(0), 12, "display: capped at the session length")
    T.eq(t:shownSeconds(1500), 12, "display: 10.5 s left rounds to 15, the cap holds it at 12")
    T.eq(t:shownSeconds(2000), 10, "display: 10 s left shows 10")
    T.eq(Core.formatClock(1500), "25:00", "format: 25:00")
    T.eq(Core.formatClock(65), "01:05", "format: 01:05")
    T.eq(Core.formatClock(3600 + 5 * 60 + 7), "1:05:07", "format: 1:05:07")
    T.eq(Core.formatClock(Core.MAX_SECONDS), "99:59:59", "format: 99:59:59")
    T.eq(Core.formatClock(0), "00:00", "format: 00:00")
    T.eq(Core.msToNextStep(60000), 5000, "step: on a boundary waits a full step")
    T.eq(Core.msToNextStep(57300), 2300, "step: 57.3 s left changes the display in 2.3 s")
    T.eq(Core.msToNextStep(0), 1, "step: at zero, now")
end

-- ring --------------------------------------------------------------------------------------------
do
    T.eq(Core.ringSegmentsLeft(1500, 1500, 12), 12, "ring: full at the start")
    T.eq(Core.ringSegmentsLeft(1500 - 1, 1500, 12), 12, "ring: a started segment stays lit")
    T.eq(Core.ringSegmentsLeft(1375, 1500, 12), 11, "ring: under 125 s used leaves 11")
    T.eq(Core.ringSegmentsLeft(750, 1500, 12), 6, "ring: half the time, half the ring")
    T.eq(Core.ringSegmentsLeft(1, 1500, 12), 1, "ring: one second left still lights one")
    T.eq(Core.ringSegmentsLeft(0, 1500, 12), 0, "ring: none at zero")
    T.eq(Core.ringSegmentsLeft(5, 0, 12), 0, "ring: no session, nothing lit")
    T.eq(Core.ringSegmentsLeft(9999, 1500, 12), 12, "ring: never more than the ring holds")
    -- Empties clockwise from 12 o'clock: the lit segments are the LAST `lit` ones. Segment 0 spans
    -- 0..30 degrees (just right of the top), so it goes out first.
    local xs, ys = Core.ringPolygon(100, 100, 50, 30, 2, 28, 6)
    T.eq(#xs, 14, "ring polygon: 7 outer and 7 inner points")
    T.ok(xs[1] > 100 and ys[1] < 100, "ring polygon: starts just right of 12 o'clock on the outer edge")
    T.ok(math.abs(math.sqrt((xs[7] - 100) ^ 2 + (ys[7] - 100) ^ 2) - 50) < 1e-9, "ring polygon: outer points on the outer radius")
    T.ok(math.abs(math.sqrt((xs[8] - 100) ^ 2 + (ys[8] - 100) ^ 2) - 30) < 1e-9, "ring polygon: the inner edge comes back")
end

-- alarm -------------------------------------------------------------------------------------------
do
    T.ok(Core.alarmToneHz(0) == 1319 and Core.alarmToneHz(149) == 1319, "alarm: first beep")
    T.ok(Core.alarmToneHz(150) == 0 and Core.alarmToneHz(249) == 0, "alarm: gap")
    T.eq(Core.alarmToneHz(300), 1319, "alarm: second beep")
    T.eq(Core.alarmToneHz(600), 1568, "alarm: long high beep")
    T.ok(Core.alarmToneHz(800) == 0 and Core.alarmToneHz(1999) == 0, "alarm: silence to the end of the cycle")
    T.eq(Core.alarmToneHz(2000), 1319, "alarm: the cycle repeats")
    T.eq(Core.alarmToneHz(Core.ALARM_MAX_MS - 2000), 1319, "alarm: still sounding just before the limit")
    T.ok(Core.alarmToneHz(Core.ALARM_MAX_MS) == 0 and Core.alarmToneHz(Core.ALARM_MAX_MS + 2000) == 0, "alarm: silent from 60 s")
    T.eq(Core.alarmToneHz(4294967295), 0, "alarm: silent for a huge elapsed time")
end

-- clock text and sleep status ---------------------------------------------------------------------
do
    local at = os.time({ year = 2026, month = 12, day = 14, hour = 15, min = 25, sec = 0 })
    T.eq(Core.timeOfDay(at, true), "3:25 PM", "clock: 12-hour afternoon")
    T.eq(Core.timeOfDay(at, false), "15:25", "clock: 24-hour")
    T.eq(Core.timeOfDay(os.time({ year = 2026, month = 12, day = 14, hour = 0, min = 5 }), true), "12:05 AM", "clock: midnight is 12:05 AM")
    T.eq(Core.timeOfDay(os.time({ year = 2026, month = 12, day = 14, hour = 12, min = 0 }), true), "12:00 PM", "clock: noon is 12:00 PM")
    T.eq(Core.timeOfDay(os.time({ year = 2026, month = 12, day = 14, hour = 9, min = 7 }), false), "09:07", "clock: 24-hour pads the hour")

    local run = Core.statusSpec("running", { end_ms = at * 1000, twelve = true })
    T.eq(run.text, "Focus ends 3:25 PM", "status: running text")
    T.eq(run.until_time, at, "status: running until_time is the end epoch")
    T.eq(run.after_text, "Focus done at 3:25 PM", "status: running after_text")
    T.eq(run.awake, true, "status: running holds the reader awake")
    T.eq(Core.statusSpec("running", { end_ms = at * 1000, twelve = false }).text, "Focus ends 15:25", "status: running 24-hour")
    local pz = Core.statusSpec("paused", { left_seconds = 720 })
    T.eq(pz.text, "Focus paused, 12:00 left", "status: paused text")
    T.ok(pz.awake == nil and pz.until_time == nil, "status: paused has no awake and no until_time")
    local al = Core.statusSpec("alarm", { end_ms = at * 1000, twelve = true })
    T.eq(al.text, "Focus done at 3:25 PM", "status: alarm text")
    T.ok(al.awake == nil and al.until_time == nil, "status: a silent alarm has no awake and no until_time")
    local ringing = Core.statusSpec("alarm", { end_ms = at * 1000, twelve = true, sounding = true })
    T.ok(ringing.awake == true and ringing.until_time == nil, "status: while it sounds, the alarm holds the reader awake")
    T.eq(Core.statusSpec("setup", {}), nil, "status: setup has none")
    -- It works with the real registry.
    local SleepStatus = require("shelf/lib/sleepstatus")
    SleepStatus.reset()
    SleepStatus.set("pomodoro", run)
    local st = SleepStatus.state(at - 60)
    T.ok(st.awake == "pomodoro" and st.lines[1] == "Focus ends 3:25 PM" and st.next_change == at, "registry: running line, awake, next change")
    st = SleepStatus.state(at)
    T.ok(st.lines[1] == "Focus done at 3:25 PM" and st.next_change == nil, "registry: at the end the line becomes the done line")
    SleepStatus.reset()
end

T.done()
