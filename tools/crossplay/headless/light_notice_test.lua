-- Front-light notices on a PocketBook (headless): the toggle names the level, and the toast strip is
-- repainted in the flashing mode when it closes, so it cannot stay on the page.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/light_notice_test.lua SHOTS 90
local UIManager = require("ui/uimanager")
local Device = require("device")
local Notification = require("ui/widget/notification")
local Light = require("crossplay_light")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-52s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

-- Pretend to be the Verta, with the firmware reporting the level the way it does.
local on = false
Device.isPocketBook = function() return true end
Device.hasFrontlight = function() return true end
local powerd = Device:getPowerDevice()
powerd.isFrontlightOn = function() return on end
powerd.frontlightIntensity = function() return on and 47 or 0 end
powerd.toggleFrontlight = function(self, cb)
    on = not on
    if cb then cb() end
    return true
end
powerd.updateResumeFrontlightState = function() end
Light.state = function() return { level = on and 47 or 0, on = on and 1 or 0, warmth = 0 } end

local shown, far = {}, nil
local orig_notify = Notification.notify
Notification.notify = function(self, text)
    shown[#shown + 1] = text
end
local orig_dirty = UIManager.setDirty
UIManager.setDirty = function(self, widget, refresh)
    if type(refresh) == "function" then
        local mode, dimen = refresh()
        if mode == "flashui" and dimen then far = dimen end
    end
    return orig_dirty(self, widget, refresh)
end

UIManager:scheduleIn(2.0, function()
    local ui = require("apps/filemanager/filemanager").instance
    local ok = Light.installNotices(ui)
    check("install on a PocketBook reader", ok == true, tostring(ok))
    check("devicelistener has the toggle", ui and ui.devicelistener and ui.devicelistener.onToggleFrontlight ~= nil)

    ui.devicelistener:onToggleFrontlight()
    check("turning on says the level", shown[#shown] == "Frontlight 47", tostring(shown[#shown]))
    ui.devicelistener:onToggleFrontlight()
    check("turning off says off", shown[#shown] == "Frontlight off", tostring(shown[#shown]))

    -- A toast's close must repaint its own strip in the flashing mode.
    local msg = Notification:new{ text = "Frontlight 47" }
    UIManager:show(msg)
    UIManager:scheduleIn(2.6, function()
        check("toast closed by its timeout", UIManager:isWidgetShown(msg) == false)
        check("close repainted the strip with flashui", far ~= nil,
              far and string.format("%dx%d", far.w, far.h) or "none")
        Notification.notify = orig_notify
        UIManager.setDirty = orig_dirty
        io.stderr:write(failed == 0 and "LIGHT NOTICE PASS\n" or ("LIGHT NOTICE FAIL " .. failed .. "\n"))
        UIManager:quit()
    end)
end)
