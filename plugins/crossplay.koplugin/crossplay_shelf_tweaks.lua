--[[--
Bookshelf's start menu opened and closed in two or three pieces on the Verta.

Bookshelf paints that menu with a "reveal" animation: `lib/bookshelf_page_wipe.lua` sends the panel in a
strip of refreshes at a time (`start_menu_animation`, "fast" by default), which on this panel reads as two
or three laggy steps taking a good part of a second (Asir, Dec 13: "the hamburger menu on the bookshelf home
screen opens and closes in like 2-3 weird laggy parts"). The same setting drives the close wipe, so both are
affected. Off, the menu appears and goes in one refresh.

Written once, into Bookshelf's own settings file (`<datadir>/settings/bookshelf/settings.lua`,
`lib/bookshelf_settings_store.lua`), and only when that key has never been set: Bookshelf's own
Settings > Start menu animation still lists it, and choosing a speed there afterwards wins.
]]

local DataStorage = require("datastorage")
local logger = require("logger")
local lfs = require("libs/libkoreader-lfs")
local LuaSettings = require("luasettings")

local ShelfTweaks = {}

ShelfTweaks.REV = 1

--- Where Bookshelf keeps its settings (lib/bookshelf_paths.lua: settings/bookshelf/settings.lua).
function ShelfTweaks.settingsPath()
    return DataStorage:getSettingsDir() .. "/bookshelf/settings.lua"
end

function ShelfTweaks.applies(Device)
    return Device ~= nil and Device.model == "PB635"
end

--- Turns the start menu's reveal animation off, once. Returns true when it wrote the setting.
function ShelfTweaks.install(Device)
    if not ShelfTweaks.applies(Device) then return false end
    if (tonumber(G_reader_settings:readSetting("crossplay_shelf_tweaks_rev")) or 0) >= ShelfTweaks.REV then
        return false
    end
    local path = ShelfTweaks.settingsPath()
    if lfs.attributes(path, "mode") ~= "file" then
        -- Bookshelf has never saved anything: nothing to edit, and it will write its own defaults.
        return false
    end
    local ok, s = pcall(LuaSettings.open, LuaSettings, path)
    if not ok or not s then
        logger.warn("CrossPlay SHELF tweaks: cannot open " .. path)
        return false
    end
    G_reader_settings:saveSetting("crossplay_shelf_tweaks_rev", ShelfTweaks.REV)
    if s:readSetting("start_menu_animation") ~= nil then
        logger.info("CrossPlay SHELF tweaks: start menu animation already chosen, left alone")
        return false
    end
    s:saveSetting("start_menu_animation", "off")
    s:flush()
    logger.info("CrossPlay SHELF tweaks: start menu animation off (it opened in 2-3 laggy steps)")
    return true
end

return ShelfTweaks
