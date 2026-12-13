--[[--
Battery in the device log (CrossPlay), for the keep-or-return battery check and for spotting drain.

One line each time KOReader starts, goes to sleep or the background, wakes, or sends its log:

    CrossPlay BATTERY 87% discharging (start; was 91%, -4 in 14h 02m, 6.8%/day)
    CrossPlay BATTERY 85% discharging (sleep; was 87%, -2 in 1h 10m, 41.1%/day)
    CrossPlay BATTERY 84% discharging (wake; was 85%, -1 in 7h 31m, 3.2%/day)

The last reading is kept in CrossPlay's settings, so a KOReader restart or a power-off still gets a
"since last" figure. Elapsed time is wall-clock (os.time), which keeps running while the reader sleeps;
a clock that moved backwards gives no rate.

When log sharing is enabled, the same foreground line can include [use ...]. No additional
uploads. The three-minute limit applies only to optional activity readings, never to boundaries.
]]

local Battery = {}

--- { pct, charging } from a KOReader power device, or nil when there is no reading.
function Battery.read(powerd)
    if not powerd then return nil end
    local ok, pct = pcall(function()
        if powerd.getCapacityHW then return powerd:getCapacityHW() end
        return powerd:getCapacity()
    end)
    pct = ok and tonumber(pct) or nil
    if not pct or pct < 0 or pct > 100 then return nil end
    local okc, charging = pcall(function() return powerd:isChargingHW() end)
    return { pct = math.floor(pct + 0.5), charging = okc and charging and true or false }
end

function Battery.duration(s)
    s = math.max(0, math.floor(s))
    local d, h, m = math.floor(s / 86400), math.floor(s % 86400 / 3600), math.floor(s % 3600 / 60)
    if d > 0 then return string.format("%dd %dh", d, h) end
    if h > 0 then return string.format("%dh %02dm", h, m) end
    return string.format("%dm", m)
end

--- The change since `last` ({ pct, t }): "-4 in 14h 02m, 6.8%/day". The rate needs an hour or more of
-- discharge (shorter is noise at whole-percent resolution); a charge or a clock that went back gives none.
function Battery.change(cur, now, last)
    if not (last and last.pct and last.t) then return nil end
    local dt = now - last.t
    if dt < 0 then return "clock moved back" end
    local d = cur.pct - last.pct
    local s = string.format("%+d in %s", d, Battery.duration(dt))
    if d <= 0 and not cur.charging and not last.charging and dt >= 3600 then
        s = s .. string.format(", %.1f%%/day", -d * 86400 / dt)
    elseif d > 0 then
        s = s .. ", charged"
    end
    return s
end

--- The log line for `reason` ("start", "sleep", "wake", "log").
function Battery.line(cur, reason, now, last)
    local s = string.format("CrossPlay BATTERY %d%% %s (%s", cur.pct, cur.charging and "charging" or "discharging", reason)
    local c = Battery.change(cur, now, last)
    if c then
        s = s .. string.format("; was %d%%, %s", last.pct, c)
    end
    return s .. ")"
end

-- Not wall time: Linux CLOCK_MONOTONIC excludes suspension. os.clock is CPU time
-- in the KOReader process, not device-wide load or the time spent in child jobs.
local function clocks()
    local time = require("ui/time")
    return time.to_s(time.monotonic()), os.clock()
end

local function light(powerd)
    local ok, v = pcall(powerd.frontlightIntensity, powerd)
    return ok and type(v) == "number" and v >= 0 and v <= 100 and math.floor(v) or "?"
end

-- Only compare readings from the same foreground interval, never across a restart or sleep.
local function boundary(trace, powerd, reason, cur, now, read_clocks)
    local old = trace.start
    trace.start = nil
    local mono, cpu = read_clocks()
    local level = light(powerd)
    if not reason:match("^sleep") then
        trace.start = { t = now, pct = cur.pct, mono = mono, cpu = cpu, light = level,
            pages = 0, samples = {}, powerd = powerd, last = now }
    end
    if not old or reason == "start" or reason == "wake" or now <= old.t or mono < old.mono then return end
    local proc = cpu >= old.cpu and old.cpu >= 0 and string.format("%.1f", cpu - old.cpu) or "?"
    return string.format(" [use prev=%d wall=%d mono=%.0f cpu=%s pages=%d light=%s:%s samples=%s]",
        old.pct, now - old.t, mono - old.mono, proc, old.pages, old.light, level,
        #old.samples == 0 and "-" or table.concat(old.samples, ","))
end

-- Piggyback on normal foreground activity. No timer, network lookup, setting
-- update or log write here. One gauge read at most every three minutes across
-- all event types. Keep the last eight samples (offset:charge[%][c]:light).
function Battery.checkpoint(trace, page, now)
    local w = trace and trace.start
    if not w then return end
    if page then w.pages = w.pages + 1 end -- PageUpdate events, not unique pages
    now = now or os.time()
    if now - w.last < 180 then return end
    w.last = now
    local cur = Battery.read(w.powerd)
    if not cur then return end
    if #w.samples == 8 then table.remove(w.samples, 1) end
    w.samples[#w.samples + 1] = string.format("%d:%d%s:%s", now - w.t, cur.pct,
        cur.charging and "c" or "", light(w.powerd))
end

--- Reads, logs and remembers. settings: CrossPlay's settings table (battery_last is kept there).
-- Returns the line, or nil without a reading. log(line) writes it.
function Battery.note(powerd, settings, reason, log, now, trace, read_clocks)
    local cur = Battery.read(powerd)
    if not cur then
        if trace then trace.start = nil end
        return nil
    end
    now = now or os.time()
    local last = settings and settings.battery_last
    local line = Battery.line(cur, reason, now, last)
    if trace then
        local ok, suffix = pcall(boundary, trace, powerd, reason, cur, now, read_clocks or clocks)
        if ok and suffix then line = line .. suffix end
    end
    if log then log(line) end
    if settings then settings.battery_last = { pct = cur.pct, t = now, charging = cur.charging } end
    return line
end

return Battery
