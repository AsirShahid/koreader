-- Power button sleeps (Verta: the power button reaches KOReader as the Menu key), headless.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/power_sleep_test.lua SHOTS
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Device = require("device")
local Key = require("device/key")
local FM = require("apps/filemanager/filemanager")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-56s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

local plugin = FM.instance.buttonshortcuts
local Core = plugin.Core
local sleeps = 0
Device.suspend = function() sleeps = sleeps + 1 end
local conf = G_reader_settings:readSetting("buttonshortcuts")
check("emulator is not a Verta, so the default is off", conf.power_sleeps == false)
-- On a Verta (the power_is_menu capability) the default is on; a reader with a Menu key of its own keeps it off.
do
    local keep_model, keep_value = Device.model, conf.power_sleeps
    Device.model = "PB635"
    conf.power_sleeps = nil
    check("a Verta's default is on", Core.getConf().power_sleeps == true)
    Device.model = "PB999"
    conf.power_sleeps = nil
    check("another model's default is off", Core.getConf().power_sleeps == false)
    Device.model, conf.power_sleeps = keep_model, keep_value
end

local items = plugin:genMenu()
local entry
for _, it in ipairs(items) do if it.text == "Power button sleeps" then entry = it end end
check("menu entry present", entry ~= nil)
entry.callback()
check("menu entry turns it on", plugin.conf.power_sleeps == true)

local function menu(kind) UIManager:sendEvent(Event:new(kind, Key:new("Menu", {}))) end
local menu_shown = false
local orig_show = FM.instance.menu.onShowMenu
FM.instance.menu.onShowMenu = function(...) menu_shown = true return orig_show(...) end

-- 1. Short press: sleep, menu not opened.
menu("KeyPress"); menu("KeyRelease")
UIManager:scheduleIn(0.3, function()
    check("short press sleeps once", sleeps == 1, "sleeps=" .. sleeps)
    check("short press does not open the menu", not menu_shown)
    -- 2. The wake press right after: ignored.
    menu("KeyPress"); menu("KeyRelease")
    UIManager:scheduleIn(0.3, function()
        check("press inside the sleep guard is ignored", sleeps == 1, "sleeps=" .. sleeps)
        -- 3. After the guard, a Resume starts a new guard.
        Core.sleep_guard_until = 0
        UIManager:broadcastEvent(Event:new("Resume"))
        menu("KeyPress"); menu("KeyRelease")
        UIManager:scheduleIn(0.3, function()
            check("press just after Resume is ignored", sleeps == 1, "sleeps=" .. sleeps)
            -- 4. A long hold is left to the firmware.
            Core.sleep_guard_until = 0
            menu("KeyPress")
            Core.menu_down_at = Core.menu_down_at - 2000
            menu("KeyRelease")
            UIManager:scheduleIn(0.3, function()
                check("a 2 s hold does not sleep", sleeps == 1, "sleeps=" .. sleeps)
                -- 5. A normal press later sleeps again.
                Core.sleep_guard_until = 0
                menu("KeyPress"); menu("KeyRelease")
                UIManager:scheduleIn(0.3, function()
                    check("a later short press sleeps again", sleeps == 2, "sleeps=" .. sleeps)
                    -- 6. Off: Menu is Menu again.
                    entry.callback()
                    check("menu entry turns it off", plugin.conf.power_sleeps == false)
                    check("with it off the Menu key passes through",
                        Core.onKey("onKeyPress", Event:new("KeyPress", Key:new("Menu", {}))) == false)
                    check("page keys untouched while on", (function()
                        plugin.conf.power_sleeps = true
                        local r = Core.onKey("onKeyPress", Event:new("KeyPress", Key:new("LPgFwd", {})))
                        Core.onKey("onKeyRelease", Event:new("KeyRelease", Key:new("LPgFwd", {})))
                        plugin.conf.power_sleeps = false
                        return r == false
                    end)())
                    io.stderr:write(failed == 0 and "POWER SLEEP PASS\n" or ("POWER SLEEP FAIL " .. failed .. "\n"))
                    UIManager:quit()
                end)
            end)
        end)
    end)
end)
