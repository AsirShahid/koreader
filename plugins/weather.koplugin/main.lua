--[[--
Weather plugin: today and the next 7 days from Open-Meteo (no API key).
Works from the file browser and from inside a book.
--]]

local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local LuaSettings = require("luasettings")
local Menu = require("ui/widget/menu")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local Screen = require("device").screen
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")

local WeatherApi = require("weather_api")
local WeatherUtil = require("weather_util")

local CACHE_MAX_AGE = 30 * 60 -- seconds; younger cached data is shown without a new request

local DEFAULT_LOCATION = {
    name = "Stony Brook",
    admin1 = "New York",
    country = "United States",
    lat = 40.9257,
    lon = -73.1409,
}

local Weather = WidgetContainer:extend{
    name = "weather",
    is_doc_only = false,
    settings_file = DataStorage:getSettingsDir() .. "/weather.lua",
}

function Weather:init()
    self.settings = LuaSettings:open(self.settings_file)
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
end

function Weather:onDispatcherRegisterActions()
    Dispatcher:registerAction("weather_show", {
        category = "none",
        event = "WeatherShow",
        title = _("Show weather"),
        general = true,
    })
end

function Weather:onWeatherShow()
    self:showWeather()
    return true
end

-- Settings -------------------------------------------------------------------

function Weather:getLocation()
    local loc = self.settings:readSetting("location")
    if type(loc) == "table" and type(loc.lat) == "number" and type(loc.lon) == "number" and loc.name then
        return loc
    end
    return DEFAULT_LOCATION
end

function Weather:getUnits()
    return self.settings:readSetting("units") == "metric" and "metric" or "imperial"
end

--- The saved response, only if it matches the current place and units.
function Weather:getCache()
    local c = self.settings:readSetting("cache")
    local loc = self:getLocation()
    if type(c) == "table" and type(c.data) == "table" and type(c.fetched) == "number"
            and c.lat == loc.lat and c.lon == loc.lon and c.units == self:getUnits() then
        return c
    end
end

function Weather:saveCache(data)
    local loc = self:getLocation()
    self.settings:saveSetting("cache", {
        data = data,
        fetched = os.time(),
        lat = loc.lat,
        lon = loc.lon,
        units = self:getUnits(),
    })
    self.settings:flush()
end

-- Showing the weather --------------------------------------------------------

function Weather:isTwelveHour()
    return G_reader_settings:isTrue("twelve_hour_clock")
end

-- Text for the "Updated ..." line under the title.
function Weather:statusLine(cache, offline)
    local summary_now = os.time()
    local data = cache.data
    -- Time of the fetch on the location's clock (from the response itself).
    local cur = data.current and data.current.time
    local when
    if cur then
        local fetched_local = WeatherUtil.formatLocal(WeatherUtil.parseLocal(cur) or 0)
        local today_local = WeatherUtil.formatLocal((WeatherUtil.parseLocal(cur) or 0)
            + math.max(0, summary_now - cache.fetched)):sub(1, 10)
        when = WeatherUtil.clock(fetched_local, self:isTwelveHour())
        if fetched_local:sub(1, 10) ~= today_local then
            local _wd, md = WeatherUtil.dayNames(fetched_local)
            when = md .. ", " .. when
        end
    else
        when = os.date("%H:%M", cache.fetched)
    end
    if offline then
        return T(_("Updated %1, offline"), when)
    end
    return T(_("Updated %1"), when)
end

function Weather:present(cache, offline)
    if self.view then
        UIManager:close(self.view)
        self.view = nil
    end
    local WeatherView = require("weather_view")
    local ok, summary = pcall(WeatherUtil.summarize, cache.data, cache.fetched, os.time())
    if not ok then
        logger.err("Weather: could not read forecast", summary)
        UIManager:show(InfoMessage:new{ text = _("The saved weather data could not be read. Try Refresh.") })
        return
    end
    self.view = WeatherView:new{
        summary = summary,
        title = WeatherUtil.locationLabel(self:getLocation()),
        status = self:statusLine(cache, offline),
        units = self:getUnits(),
        twelve_hour = self:isTwelveHour(),
        on_refresh = function() self:showWeather(true) end,
        on_close = function() self.view = nil end,
    }
    UIManager:show(self.view)
end

--- Show the weather. Uses saved data if it is under 30 minutes old, unless `force`.
function Weather:showWeather(force)
    local cache = self:getCache()
    if cache and not force and os.time() - cache.fetched < CACHE_MAX_AGE and os.time() >= cache.fetched then
        self:present(cache, false)
        return
    end
    NetworkMgr:runWhenOnline(function()
        self:fetchAndPresent()
    end)
end

function Weather:fetchAndPresent()
    local loc = self:getLocation()
    local info = InfoMessage:new{ text = T(_("Getting the weather for %1..."), loc.name) }
    UIManager:show(info)
    UIManager:forceRePaint()
    local ok, data, err = pcall(WeatherApi.forecast, loc.lat, loc.lon, self:getUnits())
    if not ok then
        err = tostring(data)
        data = nil
        logger.err("Weather: fetch crashed", err)
    end
    UIManager:close(info)
    if data then
        self:saveCache(data)
        self:present(self:getCache(), false)
        return
    end
    local cache = self:getCache()
    if cache then
        self:present(cache, true)
        UIManager:show(InfoMessage:new{
            text = T(_("Could not update the weather: %1\nShowing the last saved data."), err or _("Unknown error.")),
            timeout = 6,
        })
    else
        UIManager:show(InfoMessage:new{
            text = T(_("Could not get the weather: %1"), err or _("Unknown error.")),
        })
    end
end

-- Location search ------------------------------------------------------------

function Weather:askLocation()
    local dialog
    local function search()
        local query = dialog:getInputText():gsub("^%s+", ""):gsub("%s+$", "")
        if query == "" then
            return
        end
        UIManager:close(dialog)
        self:searchLocation(query)
    end
    dialog = InputDialog:new{
        title = _("Search for a place"),
        input = "",
        input_hint = _("City name, e.g. Manhattan"),
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Search"), is_enter_default = true, callback = search },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Weather:searchLocation(query)
    NetworkMgr:runWhenOnline(function()
        local info = InfoMessage:new{ text = T(_("Searching for %1..."), query) }
        UIManager:show(info)
        UIManager:forceRePaint()
        local ok, places, err = pcall(WeatherApi.searchPlaces, query)
        if not ok then
            err = tostring(places)
            places = nil
        end
        UIManager:close(info)
        if not places then
            UIManager:show(InfoMessage:new{ text = T(_("Could not search for places: %1"), err or _("Unknown error.")) })
        elseif #places == 0 then
            UIManager:show(InfoMessage:new{ text = T(_("No places found for \"%1\"."), query) })
        else
            self:showPlaceList(places, query)
        end
    end)
end

function Weather:showPlaceList(places, query)
    local items = {}
    for _idx, p in ipairs(places) do
        table.insert(items, {
            text = WeatherUtil.locationLabel(p),
            callback = function()
                UIManager:close(self.place_menu)
                self.place_menu = nil
                self:setLocation(p)
            end,
        })
    end
    self.place_menu = Menu:new{
        title = T(_("Places matching \"%1\""), query),
        item_table = items,
        is_borderless = true,
        is_popout = false,
        title_bar_fm_style = true,
        covers_fullscreen = true,
        width = Screen:getWidth(),
        height = Screen:getHeight(),
        close_callback = function() self.place_menu = nil end,
    }
    UIManager:show(self.place_menu)
end

function Weather:setLocation(place)
    self.settings:saveSetting("location", {
        name = place.name, admin1 = place.admin1, country = place.country, lat = place.lat, lon = place.lon,
    })
    self.settings:flush()
    self:showWeather(true)
end

function Weather:setUnits(units)
    if self:getUnits() ~= units then
        self.settings:saveSetting("units", units)
        self.settings:flush()
    end
end

-- Menu -----------------------------------------------------------------------

function Weather:addToMainMenu(menu_items)
    menu_items.weather = {
        text = _("Weather"),
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = _("Show weather"),
                callback = function() self:showWeather() end,
            },
            {
                text_func = function()
                    return T(_("Location: %1"), self:getLocation().name)
                end,
                callback = function() self:askLocation() end,
            },
            {
                text_func = function()
                    return self:getUnits() == "metric" and _("Units: Celsius, km/h") or _("Units: Fahrenheit, mph")
                end,
                sub_item_table = {
                    {
                        text = _("Fahrenheit and mph"),
                        radio = true,
                        keep_menu_open = true,
                        checked_func = function() return self:getUnits() == "imperial" end,
                        callback = function() self:setUnits("imperial") end,
                    },
                    {
                        text = _("Celsius and km/h"),
                        radio = true,
                        keep_menu_open = true,
                        checked_func = function() return self:getUnits() == "metric" end,
                        callback = function() self:setUnits("metric") end,
                    },
                },
            },
            {
                text = _("Refresh"),
                callback = function() self:showWeather(true) end,
            },
        },
    }
end

return Weather
