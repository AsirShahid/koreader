--[[--
Pomodoro logic with no KOReader modules, so it runs under plain LuaJIT. Port of CrossPlay's PomodoroCore.h.
The digit-entry rules follow limengdu/reTerminal_Sticky_Bunny (MIT), as upstream.

Differences from the C++, all for KOReader:
  * Times are milliseconds on the WALL CLOCK (epoch ms), passed in by the caller. The reader's CPU can be in
    standby for minutes, so nothing counts ticks: a running session is "ends at T", a paused one is "N ms left".
  * No 49-day counter wrap to handle (epoch ms in a Lua double is exact).
  * Timer can be saved and restored (snapshot / restore), and the status lines for the sleep screen are built
    here (statusSpec) so they can be tested without a screen.
]]

local Core = {}

-- The panel repaints about every 5 s, not every second.
Core.DISPLAY_STEP_SECONDS = 5
Core.MAX_SECONDS = 99 * 3600 + 59 * 60 + 59   -- the 99:59:59 the keypad can enter
Core.DEFAULT_SECONDS = 25 * 60
Core.PRESETS = { 15 * 60, 25 * 60, 60 * 60 }
Core.RING_SEGMENTS = 12
Core.DEEP_CLEAN_EVERY_TICKS = 60               -- one cleaner refresh every 60 ticks (5 min)
Core.ALARM_CYCLE_MS = 2000
Core.ALARM_MAX_MS = 60 * 1000                  -- the alarm "sounds" (holds the reader awake) for 60 s at most

local floor = math.floor

-- Custom time entry -------------------------------------------------------------------------------

Core.HOURS, Core.MINUTES, Core.SECONDS = 1, 2, 3

-- Three fixed two-digit fields. Typing into a field replaces it on the first digit, then shifts like a
-- calculator; DEL steps back one digit.
local Entry = {}
Entry.__index = Entry
Core.Entry = Entry

function Entry.new()
    return setmetatable({ value = { 0, 0, 0 }, active = Core.MINUTES, replace = true, backspacePending = false }, Entry)
end

function Entry:select(field)
    self.active = field
    self.replace = true
    self.backspacePending = false
end

function Entry:digit(d)
    local v = self.value[self.active]
    if self.backspacePending then
        v = floor(v / 10) * 10 + d
    elseif self.replace then
        v = d
    else
        v = (v % 10) * 10 + d
    end
    self.value[self.active] = v
    self.replace = false
    self.backspacePending = false
end

function Entry:clear()
    self.value[self.active] = 0
    self.replace = true
    self.backspacePending = false
end

function Entry:backspace()
    local v = self.value[self.active]
    if self.backspacePending or v < 10 then
        self.value[self.active] = 0
        self.replace = true
        self.backspacePending = false
        return
    end
    self.value[self.active] = floor(v / 10) * 10
    self.replace = false
    self.backspacePending = true
end

--- Minutes and seconds past 59 roll over (90 min stays 90 min); capped at MAX_SECONDS.
function Entry:seconds()
    local s = self.value[1] * 3600 + self.value[2] * 60 + self.value[3]
    return s > Core.MAX_SECONDS and Core.MAX_SECONDS or s
end

function Entry:setSeconds(total)
    self.value[1] = floor(total / 3600)
    self.value[2] = floor(total / 60) % 60
    self.value[3] = total % 60
end

-- Countdown ---------------------------------------------------------------------------------------

--- What the screen shows: the remaining time rounded UP to the display step, so the text never reads 00:00
-- while a few seconds are still left, and the number only changes once per step.
function Core.displaySeconds(remaining_ms)
    local step = Core.DISPLAY_STEP_SECONDS * 1000
    return floor((remaining_ms + step - 1) / step) * Core.DISPLAY_STEP_SECONDS
end

--- Milliseconds until the displayed number next changes (at least 1).
function Core.msToNextStep(remaining_ms)
    local step = Core.DISPLAY_STEP_SECONDS * 1000
    if remaining_ms <= 0 then return 1 end
    local r = remaining_ms % step
    return r == 0 and step or r
end

-- Driven by the caller's wall-clock milliseconds. A running timer is "ends at startedAt + leftAtStart", a
-- paused one is "leftAtStart ms left".
local Timer = {}
Timer.__index = Timer
Core.Timer = Timer

function Timer.new()
    return setmetatable({ totalMs = 0, leftAtStartMs = 0, startedAtMs = 0, running = false }, Timer)
end

function Timer:start(seconds, now_ms)
    self.totalMs = seconds * 1000
    self.leftAtStartMs = self.totalMs
    self.startedAtMs = now_ms
    self.running = true
end

function Timer:remainingMs(now_ms)
    if not self.running then return self.leftAtStartMs end
    local elapsed = now_ms - self.startedAtMs
    if elapsed < 0 then elapsed = 0 end   -- the clock was set back: never more than we had
    return elapsed >= self.leftAtStartMs and 0 or self.leftAtStartMs - elapsed
end

function Timer:pause(now_ms)
    self.leftAtStartMs = self:remainingMs(now_ms)
    self.running = false
end

function Timer:resume(now_ms)
    self.startedAtMs = now_ms
    self.running = true
end

function Timer:finished(now_ms)
    return self.running and self:remainingMs(now_ms) == 0
end

--- When a running timer ends (epoch ms), or nil when paused.
function Timer:endMs()
    if not self.running then return nil end
    return self.startedAtMs + self.leftAtStartMs
end

--- The remaining time as displayed, never above the session length: a 12 s session starts at 00:12, not at
-- the 00:15 the step rounding alone would give.
function Timer:shownSeconds(now_ms)
    local shown = Core.displaySeconds(self:remainingMs(now_ms))
    local cap = floor((self.totalMs + 999) / 1000)
    return shown < cap and shown or cap
end

--- Plain data for the store: { total_ms, end_ms } while running, { total_ms, left_ms } while paused.
function Timer:snapshot()
    if self.totalMs <= 0 then return nil end
    if self.running then return { total_ms = self.totalMs, end_ms = self:endMs() } end
    return { total_ms = self.totalMs, left_ms = self.leftAtStartMs }
end

--- Rebuilds a timer from a snapshot at `now_ms`. A running one whose end has passed comes back finished, with
-- endMs() still telling when it ended. Returns nil for data that makes no sense.
function Timer.restore(snap, now_ms)
    if type(snap) ~= "table" then return nil end
    local total = tonumber(snap.total_ms)
    if not total or total <= 0 or total > Core.MAX_SECONDS * 1000 then return nil end
    local t = Timer.new()
    t.totalMs = total
    if snap.end_ms ~= nil then
        local end_ms = tonumber(snap.end_ms)
        if not end_ms then return nil end
        local left = end_ms - now_ms
        if left > total then left = total end    -- the clock moved back: never more than the session
        t.leftAtStartMs = left
        t.startedAtMs = now_ms
        t.running = true
    else
        local left = tonumber(snap.left_ms)
        if not left then return nil end
        t.leftAtStartMs = math.max(0, math.min(left, total))
        t.running = false
    end
    return t
end

--- How many of `segments` ring segments are still lit with `left` of `total` seconds to go: all of them at the
-- start, one fewer each time another 1/segments of the session has passed, none at zero. Rounded up so a
-- started segment stays lit until it is fully used.
function Core.ringSegmentsLeft(left, total, segments)
    if total == 0 then return 0 end
    if left > total then left = total end
    return floor((left * segments + total - 1) / total)
end

--- "MM:SS", or "H:MM:SS" from one hour up.
function Core.formatClock(seconds)
    if seconds >= 3600 then
        return string.format("%d:%02d:%02d", floor(seconds / 3600), floor(seconds / 60) % 60, seconds % 60)
    end
    return string.format("%02d:%02d", floor(seconds / 60), seconds % 60)
end

-- Alarm -------------------------------------------------------------------------------------------

--- The tone to sound `elapsed_ms` after the alarm began, 0 for silence. The Verta has no buzzer, so the app only
-- uses the 60 s limit (ALARM_MAX_MS); the pattern is kept because the host test checks it.
function Core.alarmToneHz(elapsed_ms)
    if elapsed_ms >= Core.ALARM_MAX_MS then return 0 end
    local t = elapsed_ms % Core.ALARM_CYCLE_MS
    if t < 150 then return 1319 end
    if t >= 250 and t < 400 then return 1319 end
    if t >= 500 and t < 800 then return 1568 end
    return 0
end

-- Wall-clock text and sleep-screen status ---------------------------------------------------------

--- "3:25 PM" (twelve = true) or "15:25", in local time, from epoch seconds.
function Core.timeOfDay(epoch_s, twelve)
    local d = os.date("*t", floor(epoch_s))
    if twelve then
        local h = d.hour % 12
        if h == 0 then h = 12 end
        return string.format("%d:%02d %s", h, d.min, d.hour < 12 and "AM" or "PM")
    end
    return string.format("%02d:%02d", d.hour, d.min)
end

--[[--
What the sleep screen should say, as a spec for SleepStatus.set. kind is "running", "paused" or "alarm".
  running: o.end_ms (epoch ms), o.twelve
  paused:  o.left_seconds (the displayed remaining time)
  alarm:   o.end_ms, o.twelve
Returns nil for any other kind.
]]
function Core.statusSpec(kind, o)
    if kind == "running" then
        local end_s = math.ceil(o.end_ms / 1000)
        return {
            text = (o.ends_fmt or "Focus ends %s"):format(Core.timeOfDay(end_s, o.twelve)),
            until_time = end_s,
            after_text = (o.done_fmt or "Focus done at %s"):format(Core.timeOfDay(end_s, o.twelve)),
            awake = true,
        }
    elseif kind == "paused" then
        return { text = (o.paused_fmt or "Focus paused, %s left"):format(Core.formatClock(o.left_seconds)) }
    elseif kind == "alarm" then
        -- While the alarm "sounds" (its first minute) the reader stays awake, as CrossPlay's preventAutoSleep.
        return { text = (o.done_fmt or "Focus done at %s"):format(Core.timeOfDay(math.ceil(o.end_ms / 1000), o.twelve)),
                 awake = o.sounding == true or nil }
    end
    return nil
end

-- Ring geometry -----------------------------------------------------------------------------------

--- One ring segment from angle a0 to a1 (degrees clockwise from 12 o'clock) as a polygon: xs, ys with the
-- outer edge going clockwise (`steps` chords) and the inner edge coming back.
function Core.ringPolygon(cx, cy, outer, inner, a0, a1, steps)
    local xs, ys = {}, {}
    local n = 2 * (steps + 1)
    for k = 0, steps do
        local a = (a0 + (a1 - a0) * k / steps) * math.pi / 180
        local sn, cs = math.sin(a), math.cos(a)
        xs[k + 1] = cx + outer * sn
        ys[k + 1] = cy - outer * cs
        xs[n - k] = cx + inner * sn
        ys[n - k] = cy - inner * cs
    end
    return xs, ys
end

return Core
