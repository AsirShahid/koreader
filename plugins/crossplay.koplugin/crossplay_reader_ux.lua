--[[--
Reading UX defaults for PocketBook Verta (CrossPlay).

Applied once per revision (`crossplay_reader_ux_rev`) when the user has not set
the key themselves:
  * `cre_partial_rerendering = false` — avoids CREngine's <5 MB partial-rerender
    reload loop and page-turn stutter on PocketBook.
  * `highlight_dialog_position = "gesture"` — opens the highlight popup near the
    finger instead of jumping to the middle of the screen.
  * `highlight_long_hold_threshold_s = 1.3` — snappier highlight activation.
]]
local logger = require("logger")
local Caps = require("crossplay_device")

local ReaderUX = {
    REV = 1,
}

local DEFAULTS = {
    { key = "cre_partial_rerendering", value = false },
    { key = "highlight_dialog_position", value = "gesture" },
    { key = "highlight_long_hold_threshold_s", value = 1.3 },
}

function ReaderUX.install(Device)
    Device = Device or require("device")
    if not Caps.has("pocketbook", Device) then return false end
    if (tonumber(G_reader_settings:readSetting("crossplay_reader_ux_rev")) or 0) >= ReaderUX.REV then
        return false
    end
    local seeded = 0
    for _i, entry in ipairs(DEFAULTS) do
        if G_reader_settings:readSetting(entry.key) == nil then
            G_reader_settings:saveSetting(entry.key, entry.value)
            seeded = seeded + 1
        end
    end
    G_reader_settings:saveSetting("crossplay_reader_ux_rev", ReaderUX.REV)
    logger.info(string.format("CrossPlay READER UX: seeded %d Verta reading defaults (rev %d)", seeded, ReaderUX.REV))
    return true
end

return ReaderUX
