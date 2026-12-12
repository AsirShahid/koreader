--[[--
Battery in the device log (CrossPlay), for the keep-or-return battery check and for spotting drain.

One line each time KOReader starts, goes to sleep or the background, wakes, or sends its log:

    CrossPlay BATTERY 87% discharging (start; was 91%, -4 in 14h 02m, 6.8%/day)
    CrossPlay BATTERY 85% discharging (sleep; was 87%, -2 in 1h 10m, 41.1%/day)
    CrossPlay BATTERY 84% discharging (wake; was 85%, -1 in 7h 31m, 3.2%/day)

The last reading is kept in CrossPlay's settings, so a KOReader restart or a power-off still gets a
"since last" figure. Elapsed time is wall-clock (os.time), which keeps running while the reader sleeps;
a clock that moved backwards gives no rate.

Plain logic first (tested in tools/crossplay/battery); read() needs KOReader's power device.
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

--- Reads, logs and remembers. settings: CrossPlay's settings table (battery_last is kept there).
-- Returns the line, or nil without a reading. log(line) writes it.
function Battery.note(powerd, settings, reason, log, now)
    local cur = Battery.read(powerd)
    if not cur then return nil end
    now = now or os.time()
    local last = settings and settings.battery_last
    local line = Battery.line(cur, reason, now, last)
    if log then log(line) end
    if settings then settings.battery_last = { pct = cur.pct, t = now, charging = cur.charging } end
    return line
end

return Battery
