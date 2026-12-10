--[[--
Open-Meteo access for the Weather plugin: HTTP, forecast and geocoding.
No API key needed. All functions return `data` or `nil, error_message`.
--]]

local JSON = require("json")
local ltn12 = require("ltn12")
local logger = require("logger")
local socket = require("socket")
local http = require("socket.http")
local socketutil = require("socketutil")
local util = require("util")
local _ = require("gettext")

local Api = {
    FORECAST_URL = "https://api.open-meteo.com/v1/forecast",
    GEOCODE_URL = "https://geocoding-api.open-meteo.com/v1/search",
    BLOCK_TIMEOUT = 10,
    TOTAL_TIMEOUT = 30,
}

local UNITS = {
    imperial = { temperature_unit = "fahrenheit", wind_speed_unit = "mph" },
    metric = { temperature_unit = "celsius", wind_speed_unit = "kmh" },
}

--- GET a URL and decode the JSON body. Logged by the CrossPlay download meter when that plugin is loaded.
function Api.request(url)
    local ok, Meter = pcall(require, "crossplay_meter")
    if ok and type(Meter) == "table" and Meter.track then
        return Meter.track("WEATHER", url, function() return Api.plainRequest(url) end)
    end
    return Api.plainRequest(url)
end

function Api.plainRequest(url)
    local sink = {}
    socketutil:set_timeout(Api.BLOCK_TIMEOUT, Api.TOTAL_TIMEOUT)
    local code, headers, status = socket.skip(1, http.request{
        url = url,
        method = "GET",
        headers = { ["Accept"] = "application/json" },
        sink = socketutil.table_sink(sink),
    })
    socketutil:reset_timeout()
    if headers == nil then
        logger.warn("Weather: request failed", url, code, status)
        local msg = socketutil.describe_error(code, Api.BLOCK_TIMEOUT, Api.TOTAL_TIMEOUT)
        return nil, msg or _("No network connection.")
    end
    if code ~= 200 then
        logger.warn("Weather: bad HTTP status", url, code)
        return nil, string.format(_("The weather server answered with error %s."), tostring(code))
    end
    local body = table.concat(sink)
    local ok, data = pcall(JSON.decode, body)
    if not ok or type(data) ~= "table" then
        logger.warn("Weather: bad JSON from", url)
        return nil, _("The weather server sent data that could not be read.")
    end
    return data
end

function Api.buildForecastUrl(lat, lon, units)
    local u = UNITS[units] or UNITS.imperial
    return string.format("%s?latitude=%s&longitude=%s"
        .. "&current=temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,wind_speed_10m,is_day"
        .. "&hourly=temperature_2m,precipitation_probability,weather_code"
        .. "&daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,sunrise,sunset"
        .. "&timezone=auto&forecast_days=7&temperature_unit=%s&wind_speed_unit=%s",
        Api.FORECAST_URL, string.format("%.4f", lat), string.format("%.4f", lon),
        u.temperature_unit, u.wind_speed_unit)
end

--- Fetch and sanity-check a forecast.
function Api.forecast(lat, lon, units)
    local data, err = Api.request(Api.buildForecastUrl(lat, lon, units))
    if not data then
        return nil, err
    end
    if data.error then
        return nil, tostring(data.reason or _("The weather server refused the request."))
    end
    if type(data.current) ~= "table" or type(data.hourly) ~= "table" or type(data.daily) ~= "table"
            or type(data.daily.time) ~= "table" or type(data.hourly.time) ~= "table" then
        return nil, _("The weather server sent incomplete data.")
    end
    return data
end

--- Search places by name. Returns a list of {name, admin1, country, lat, lon}.
function Api.searchPlaces(query)
    local url = string.format("%s?name=%s&count=10&language=en&format=json", Api.GEOCODE_URL, util.urlEncode(query))
    local data, err = Api.request(url)
    if not data then
        return nil, err
    end
    local places = {}
    for _idx, r in ipairs(data.results or {}) do
        if type(r.latitude) == "number" and type(r.longitude) == "number" and r.name then
            table.insert(places, {
                name = r.name,
                admin1 = r.admin1,
                country = r.country,
                lat = r.latitude,
                lon = r.longitude,
            })
        end
    end
    return places
end

return Api
