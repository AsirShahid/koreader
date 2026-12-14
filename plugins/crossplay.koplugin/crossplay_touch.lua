--[[--
A tap on the Verta's e-ink panel is often read as a long-press.

Asir, Dec 13: "Tried clicking cross play and this happens" (the shelf's button editor opened), and "sometimes
similar things happen when trying to open a book too, opens a different unexpected page" (the book's details
panel). Both are Bookshelf's own hold gestures -- long-press a shelf button to edit the shelf, long-press a
book for its details -- and the page number's view cycle is the same family. KOReader considers a touch a hold
after `ges_hold_interval_ms`, 500 ms by default: a slow, steady tap on this panel, which is what a reader gives
a screen that responds late, passes 500 ms and fires the hold while the reader thinks they tapped.

900 ms leaves the hold reachable (deliberate press and keep) and out of the way of a normal tap. Written once
into KOReader's own setting, so the Gestures plugin's Long-press interval shows it and a later choice there
wins; an existing value is never overwritten.
]]--

local logger = require("logger")
local Caps = require("crossplay_device")

local Touch = {}

function Touch.applies(Device)
    return Device ~= nil and Caps.value("touch_hold_ms", Device) ~= nil
end

--- Sets the long-press interval on the Verta when it has never been set. Returns true when it wrote.
function Touch.install(Device)
    if not Touch.applies(Device) then return false end
    if type(G_reader_settings) ~= "table" then return false end
    local hold_ms = Caps.value("touch_hold_ms", Device)
    local cur = G_reader_settings:readSetting("ges_hold_interval_ms")
    if cur ~= nil then
        logger.info("CrossPlay TOUCH long-press interval " .. tostring(cur) .. " ms (yours, kept)")
        return false
    end
    G_reader_settings:saveSetting("ges_hold_interval_ms", hold_ms)
    G_reader_settings:flush()
    local ok, GD = pcall(require, "device/gesturedetector")
    if ok and type(GD) == "table" then
        local ok_t, time = pcall(require, "ui/time")
        if ok_t and time and time.ms then GD.ges_hold_interval = time.ms(hold_ms) end
    end
    logger.info("CrossPlay TOUCH long-press interval " .. hold_ms
        .. " ms (was KOReader's 500; a steady tap no longer counts as a hold)")
    return true
end

return Touch
