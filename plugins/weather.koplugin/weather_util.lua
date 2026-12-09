--[[--
Pure helpers for the Weather plugin: weather code names, time handling and
turning a raw Open-Meteo response into what the screen shows.
--]]

local _ = require("gettext")

local Util = {}

-- WMO weather interpretation codes -> short English text.
local CODES = {
    [0] = _("Clear"),
    [1] = _("Mainly clear"),
    [2] = _("Partly cloudy"),
    [3] = _("Overcast"),
    [45] = _("Fog"),
    [48] = _("Freezing fog"),
    [51] = _("Light drizzle"),
    [53] = _("Drizzle"),
    [55] = _("Heavy drizzle"),
    [56] = _("Freezing drizzle"),
    [57] = _("Freezing drizzle"),
    [61] = _("Light rain"),
    [63] = _("Rain"),
    [65] = _("Heavy rain"),
    [66] = _("Freezing rain"),
    [67] = _("Freezing rain"),
    [71] = _("Light snow"),
    [73] = _("Snow"),
    [75] = _("Heavy snow"),
    [77] = _("Snow grains"),
    [80] = _("Light showers"),
    [81] = _("Showers"),
    [82] = _("Heavy showers"),
    [85] = _("Snow showers"),
    [86] = _("Heavy snow showers"),
    [95] = _("Thunderstorm"),
    [96] = _("Thunderstorm, hail"),
    [99] = _("Thunderstorm, hail"),
}

function Util.codeText(code)
    return CODES[code] or _("Unknown")
end

--- Round to an integer; nil stays nil.
function Util.round(x)
    if type(x) ~= "number" then
        return nil
    end
    return math.floor(x + 0.5)
end

local function daysFromCivil(y, m, d)
    if m <= 2 then
        y = y - 1
    end
    local era = math.floor(y / 400)
    local yoe = y - era * 400
    local mp = (m + 9) % 12
    local doy = math.floor((153 * mp + 2) / 5) + d - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

--- "2026-12-09T15:30" -> seconds since epoch, reading the string as UTC (no time zone maths).
function Util.parseLocal(s)
    local y, mo, d, h, mi = tostring(s):match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+)")
    if not y then
        return nil
    end
    return daysFromCivil(tonumber(y), tonumber(mo), tonumber(d)) * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60
end

function Util.formatLocal(t)
    return os.date("!%Y-%m-%dT%H:%M", t)
end

--- "2026-12-09T15:30" -> "3:30 PM" or "15:30".
function Util.clock(s, twelve_hour)
    local h, mi = tostring(s):match("T(%d+):(%d+)")
    if not h then
        return "-"
    end
    h = tonumber(h)
    if not twelve_hour then
        return string.format("%02d:%s", h, mi)
    end
    local suffix = h >= 12 and "PM" or "AM"
    h = h % 12
    if h == 0 then
        h = 12
    end
    return string.format("%d:%s %s", h, mi, suffix)
end

--- "2026-12-09T15:00" -> "3 PM" or "15:00".
function Util.hourLabel(s, twelve_hour)
    local h = tostring(s):match("T(%d+):")
    if not h then
        return "-"
    end
    h = tonumber(h)
    if not twelve_hour then
        return string.format("%02d:00", h)
    end
    local suffix = h >= 12 and "PM" or "AM"
    h = h % 12
    if h == 0 then
        h = 12
    end
    return string.format("%d %s", h, suffix)
end

local DAY_NAMES = { _("Sun"), _("Mon"), _("Tue"), _("Wed"), _("Thu"), _("Fri"), _("Sat") }
local MONTH_NAMES = { _("Jan"), _("Feb"), _("Mar"), _("Apr"), _("May"), _("Jun"),
                      _("Jul"), _("Aug"), _("Sep"), _("Oct"), _("Nov"), _("Dec") }

--- "2026-12-09..." -> "Wed", "Dec 9"
function Util.dayNames(s)
    local y, m, d = tostring(s):match("^(%d+)-(%d+)-(%d+)")
    if not y then
        return "-", ""
    end
    local days = daysFromCivil(tonumber(y), tonumber(m), tonumber(d))
    local wday = (days + 4) % 7 + 1 -- 1970-01-01 was a Thursday
    return DAY_NAMES[wday], MONTH_NAMES[tonumber(m)] .. " " .. tonumber(d)
end

function Util.locationLabel(loc)
    local parts = { loc.name }
    if loc.admin1 and loc.admin1 ~= "" and loc.admin1 ~= loc.name then
        table.insert(parts, loc.admin1)
    end
    if loc.country and loc.country ~= "" then
        table.insert(parts, loc.country)
    end
    return table.concat(parts, ", ")
end

function Util.unitSymbols(units)
    if units == "metric" then
        return "C", "km/h"
    end
    return "F", "mph"
end

--- Turn a raw response into the values the screen needs.
-- @param data raw Open-Meteo table
-- @param fetched_at os.time() of the fetch
-- @param now os.time() now (device clock); the location's clock is derived from
--        data.current.time plus the time elapsed since the fetch, so a wrong device time zone does not matter.
function Util.summarize(data, fetched_at, now, hours_to_show, days_to_show)
    hours_to_show = hours_to_show or 12
    days_to_show = days_to_show or 7
    local cur = data.current or {}
    local base = Util.parseLocal(cur.time) or Util.parseLocal(data.daily.time[1] .. "T12:00") or 0
    local elapsed = math.max(0, (now or fetched_at or 0) - (fetched_at or 0))
    local now_str = Util.formatLocal(base + elapsed)
    local today = now_str:sub(1, 10)

    local s = {
        now_str = now_str,
        today = today,
        temp = Util.round(cur.temperature_2m),
        feels = Util.round(cur.apparent_temperature),
        humidity = Util.round(cur.relative_humidity_2m),
        wind = Util.round(cur.wind_speed_10m),
        code = cur.weather_code,
        is_day = cur.is_day ~= 0,
        hours = {},
        days = {},
    }

    local h = data.hourly
    local first
    for i, t in ipairs(h.time) do
        if t > now_str then
            first = i
            break
        end
    end
    if first then
        for i = first, math.min(#h.time, first + hours_to_show - 1) do
            table.insert(s.hours, {
                time = h.time[i],
                temp = Util.round(h.temperature_2m and h.temperature_2m[i]),
                rain = Util.round(h.precipitation_probability and h.precipitation_probability[i]),
                code = h.weather_code and h.weather_code[i],
            })
        end
    end

    local d = data.daily
    for i, t in ipairs(d.time) do
        if t >= today and #s.days < days_to_show then
            table.insert(s.days, {
                date = t,
                is_today = (t == today),
                code = d.weather_code and d.weather_code[i],
                hi = Util.round(d.temperature_2m_max and d.temperature_2m_max[i]),
                lo = Util.round(d.temperature_2m_min and d.temperature_2m_min[i]),
                rain = Util.round(d.precipitation_probability_max and d.precipitation_probability_max[i]),
                sunrise = d.sunrise and d.sunrise[i],
                sunset = d.sunset and d.sunset[i],
            })
        end
    end
    s.today_info = s.days[1] and s.days[1].is_today and s.days[1] or nil
    return s
end

return Util
