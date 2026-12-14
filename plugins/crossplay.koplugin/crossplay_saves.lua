--[[--
The place in a book is written to disk once every 15 minutes (KOReader's default,
`auto_save_settings_interval_minutes`; ReaderView:checkAutoSaveSettings), so nothing is lost on sleep or on
closing a book, but a crash reopens the book where it was up to 15 minutes earlier. On Dec 14 a crash while a
page key was held left the book "like 10 pages back" (Asir, Dec 14). One minute instead, once, on the Verta.

Only while the key has never been set by him: KOReader's own Settings > Save settings every ... still lists it,
and a choice made there afterwards is left alone. Runs per revision, so a Verta that already carries revision 1
is not looked at again.
]]

local logger = require("logger")
local Caps = require("crossplay_device")
local Hooks = require("crossplay_hooks")

local Saves = {}

Saves.REV = 1
Saves.KEY = "auto_save_settings_interval_minutes"
Saves.MINUTES = 1
Saves.KOREADER_DEFAULT_MINUTES = 15

function Saves.applies(Device)
    return Device ~= nil and Caps.has("disable_wipe_anim", Device)
end

--- Sets the interval once on the Verta. Returns true when it changed it.
-- @tparam table Device
-- @tparam table|nil settings  for tests: a stand-in settings object (defaults to G_reader_settings)
function Saves.install(Device, settings)
    if not Saves.applies(Device) then
        if settings == nil then Hooks.note("reader.save_interval", "n/a", "not the Verta") end
        return false
    end
    settings = settings or G_reader_settings
    if (tonumber(settings:readSetting("crossplay_save_interval_rev")) or 0) >= Saves.REV then
        if Device ~= nil and settings == G_reader_settings then Hooks.probe("reader.save_interval", { noload = true, idle = { "n/a", "applied" } }) end
        return false
    end
    local had = settings:readSetting(Saves.KEY)
    local changed = false
    if had == nil or had == Saves.KOREADER_DEFAULT_MINUTES then
        settings:saveSetting(Saves.KEY, Saves.MINUTES)
        changed = true
    end
    settings:saveSetting("crossplay_save_interval_rev", Saves.REV)
    if settings.flush then settings:flush() end
    logger.info(string.format("CrossPlay READER save interval: %s (%s)", changed and (Saves.MINUTES .. " min") or "left as it was",
        tostring(had)))
    return changed
end

return Saves
