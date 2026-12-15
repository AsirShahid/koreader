--[[--
Power & CPU standby defaults for the PocketBook Verta (CrossPlay 0.5.0).

1. AutoStandby above 60% battery:
   KOReader's autostandby plugin defaults to `bat = 60, max = 30`. Below 60% battery it releases standby
   immediately (~2 s after each page turn, giving ~85-93% CPU standby while reading). Above 60% it ramps
   `preventStandby()` up to 30 s per tap, keeping all 4 Cortex-A55 cores awake 100% of the time while
   reading and blocking `GoSleep` (`sleep mode off`) for up to 30 s after pressing Power to lock.
   On `fast_autostandby` devices, set `bat = 100, max = 1` once (respecting later user changes), and
   expose `Power.releaseAutoStandby()` so `Lock:enter()` releases any active hold immediately.

2. Audiobook plugin on demand:
   `audiobook.koplugin` runs ~25-30 synchronous `sh -c` shells and uncached `dofile()` reads on every book
   open/close and leaks a 60 s timer per book even when never configured. Disable it once by default when
   no Audiobookshelf server is configured, with a 1-tap toggle to re-enable when needed.
]]

local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local Caps = require("crossplay_device")

local Power = {}

Power.AUTOSTANDBY_REV = 1
Power.AUDIOBOOK_REV = 1

function Power.installAutoStandby(Device, reader_settings, as_settings)
    if not (Device and Caps.has("fast_autostandby", Device)) then return false end
    reader_settings = reader_settings or G_reader_settings
    if (tonumber(reader_settings:readSetting("crossplay_autostandby_rev")) or 0) >= Power.AUTOSTANDBY_REV then
        return false
    end
    local path = DataStorage:getSettingsDir() .. "/autostandby.lua"
    local s = as_settings or LuaSettings:open(path)
    local d = s.data or {}
    local changed = false
    -- Update only when unset or still at KOReader's stock defaults (bat=60, max=30).
    if d.filter == nil then
        s.data = {
            forbidden = false,
            filter = 1,
            min = 1,
            mul = 1.5,
            max = 1,
            win = 5,
            bat = 100,
        }
        changed = true
    elseif (d.bat == 60 or d.bat == nil) and (d.max == 30 or d.max == nil) then
        d.bat = 100
        d.max = 1
        changed = true
    end
    if changed then
        if s.flush then s:flush() end
        -- Update live AutoStandby singleton settings if already loaded in this process.
        local ok_as, AS = pcall(require, "plugins/autostandby.koplugin/main")
        if not ok_as then
            for _, mod in pairs(package.loaded) do
                if type(mod) == "table" and mod.name == "autostandby" and mod.settings then
                    AS = mod
                    break
                end
            end
        end
        if type(AS) == "table" and type(AS.settings) == "table" and type(AS.settings.data) == "table" then
            AS.settings.data.bat = s.data.bat
            AS.settings.data.max = s.data.max
        end
        logger.info(string.format("CrossPlay POWER autostandby: bat=%s max=%s (fast CPU standby above 60%%)",
            tostring(s.data.bat), tostring(s.data.max)))
    end
    reader_settings:saveSetting("crossplay_autostandby_rev", Power.AUTOSTANDBY_REV)
    return changed
end

--- Immediately releases any active AutoStandby hold so InkView sleepmode is 1 when locking.
function Power.releaseAutoStandby()
    local released = false
    for _, modname in ipairs({ "apps/filemanager/filemanager", "apps/reader/readerui" }) do
        local m = package.loaded[modname]
        local inst = m and m.instance
        local as = inst and inst.autostandby
        if as and type(as.allow) == "function" then
            pcall(UIManager.unschedule, UIManager, as.allow)
            pcall(as.allow, as)
            released = true
        end
    end
    return released
end

local function hasConfiguredAudiobook()
    local sdir = DataStorage:getSettingsDir()
    for _, name in ipairs({ "audiobook.lua", "audiobook_settings.lua" }) do
        local p = sdir .. "/" .. name
        if lfs.attributes(p, "mode") == "file" then
            local ok, data = pcall(dofile, p)
            if ok and type(data) == "table" then
                if type(data.abs_server_url) == "string" and data.abs_server_url ~= "" then return true end
                if type(data.server_url) == "string" and data.server_url ~= "" then return true end
            end
        end
    end
    return false
end

function Power.installAudiobookOnDemand(Device, plugin_path, reader_settings)
    if not (Device and Caps.has("fast_autostandby", Device)) then return false end
    reader_settings = reader_settings or G_reader_settings
    if (tonumber(reader_settings:readSetting("crossplay_audiobook_ondemand_rev")) or 0) >= Power.AUDIOBOOK_REV then
        return false
    end
    reader_settings:saveSetting("crossplay_audiobook_ondemand_rev", Power.AUDIOBOOK_REV)
    local plugins_dir = plugin_path and plugin_path:match("^(.*)/[^/]+%.koplugin$")
    if not plugins_dir or lfs.attributes(plugins_dir .. "/audiobook.koplugin/main.lua", "mode") ~= "file" then
        return false
    end
    local disabled = reader_settings:readSetting("plugins_disabled")
    if type(disabled) ~= "table" then disabled = {} end
    if disabled.audiobook ~= nil or hasConfiguredAudiobook() then
        return false
    end
    disabled.audiobook = true
    reader_settings:saveSetting("plugins_disabled", disabled)
    if reader_settings.flush then reader_settings:flush() end
    logger.info("CrossPlay POWER audiobook: disabled by default until enabled (saves ~25 forks/book + 60s timers)")
    return true
end

return Power
