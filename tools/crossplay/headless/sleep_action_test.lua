-- The Sleep action (a hold, a gesture, a profile) must be a real sleep on the Verta, headless.
-- On a PocketBook KOReader's own Sleep action (RequestSuspend -> UIManager:suspend) only runs powerd:beforeSuspend, which
-- blocks input while the screen stays on. Button shortcuts routes it to Device:suspend, the way the power button does.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/sleep_action_test.lua SHOTS
local UIManager = require("ui/uimanager")
local Device = require("device")
local Event = require("ui/event")
local Dispatcher = require("dispatcher")
local FM = require("apps/filemanager/filemanager")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-62s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

local plugin = FM.instance.buttonshortcuts
local Core = plugin.Core

-- Stand-ins: count the real sleep (the firmware lock) and the pseudo-suspend that stock KOReader would run.
local sleeps, pseudo = 0, 0
Device.suspend = function() sleeps = sleeps + 1 end
UIManager.event_handlers.Suspend = function() pseudo = pseudo + 1 end

-- 1. Not a Verta (this emulator): nothing is touched, stock behaviour stays.
check("not a Verta: the override is not installed", Core.installSleepAction(Device) == false)

-- 2. As a Verta. KOReader hides Sleep where canSuspend is no; on the Verta it is offered anyway.
local function suspend_def()
    for _, fn in ipairs({ Dispatcher.getDisplayList, Dispatcher.getNameFromItem, Dispatcher.registerAction }) do
        for i = 1, 60 do
            local n, v = debug.getupvalue(fn, i)
            if n == nil then break end
            if n == "settingsList" and type(v) == "table" then return v.suspend end
        end
    end
end
local def = suspend_def()
check("found the Sleep action definition", def ~= nil)
def.condition = false -- what KOReader sets where canSuspend is no (the Verta, if its raw input did not open)
check("before: Sleep is not offered when canSuspend is no", Dispatcher:isActionEnabled(def) == false)
local real_model = Device.model
Device.model = "PB635"
check("on a PB635 the override installs", Core.installSleepAction(Device) == true)
check("installing twice does nothing", Core.installSleepAction(Device) == false)
check("after: Sleep is offered", Dispatcher:isActionEnabled(def) == true)

-- Bind the Sleep action to a hold the way the menu does, then run it the way a hold does.
local conf = plugin.conf
conf.actions.hold_page_fwd = { suspend = true }
-- The startup InfoMessages are still on screen: stock KOReader would not deliver the event to its handler now.
check("a dialog is open on top of the File Manager", #UIManager._window_stack > 1, "windows=" .. #UIManager._window_stack)
Dispatcher:execute({ suspend = true })

UIManager:scheduleIn(0.3, function()
    check("Sleep action asks the firmware to lock once", sleeps == 1, "sleeps=" .. sleeps)
    check("KOReader's pseudo-suspend is not run", pseudo == 0, "pseudo=" .. pseudo)
    check("the sleep guard is set (the wake press is ignored)", Core.sleep_guard_until ~= nil)

    -- 3. A second Sleep right after (the wake press, a double tap) is ignored.
    Dispatcher:execute({ suspend = true })
    UIManager:scheduleIn(0.3, function()
        check("a Sleep inside the guard is ignored", sleeps == 1, "sleeps=" .. sleeps)

        -- 4. Once the guard is over, it sleeps again.
        Core.sleep_guard_until = 0
        Dispatcher:execute({ suspend = true })
        UIManager:scheduleIn(0.3, function()
            check("a later Sleep sleeps again", sleeps == 2, "sleeps=" .. sleeps)

            -- 5. The Wi-Fi guard is told it is a real sleep (a Suspend inside the 6 s window is not the firmware menu).
            local NW = require("crossplay_nativewifi")
            NW.fresh()
            NW.begin(); NW.finish()
            check("inside the Wi-Fi window a Suspend counts as the firmware menu", NW.active() == true)
            Core.sleep_guard_until = 0
            Dispatcher:execute({ suspend = true })
            UIManager:scheduleIn(0.3, function()
                check("the Sleep action tells the Wi-Fi guard it is a real sleep", NW.active() == false)
                check("and it still sleeps", sleeps == 3, "sleeps=" .. sleeps)
                NW.fresh()
                Core.sleep_action = nil
                Device.model = real_model
                io.stderr:write(failed == 0 and "SLEEP ACTION PASS\n" or ("SLEEP ACTION FAIL " .. failed .. "\n"))
                UIManager:quit()
            end)
        end)
    end)
end)
