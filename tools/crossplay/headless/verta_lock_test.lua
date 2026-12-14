-- Real KOReader event dispatcher, simulated PB635 clock, input wait and front light.
local Device = require('device')
local UI = require('ui/uimanager')
local time = require('ui/time')
local Key = require('device/key')
local Event = require('ui/event')
local plugin = require('apps/filemanager/filemanager').instance.buttonshortcuts
local Core = plugin.Core
local failed = 0
local function check(name, ok)
    io.stderr:write('CHECK ' .. name .. (ok and ' PASS\n' or ' FAIL\n'))
    if not ok then failed = failed + 1 end
end
-- Capture the log so the fields a hardware check needs are asserted here, not assumed.
local logs = {}
local logger = require('logger')
local orig_info = logger.info
logger.info = function(...)
    local parts = {}
    for i = 1, select('#', ...) do parts[i] = tostring((select(i, ...))) end
    logs[#logs + 1] = table.concat(parts, ' ')
    return orig_info(...)
end
local function logged(pattern)
    for i = #logs, 1, -1 do
        if logs[i]:find(pattern, 1, true) then return logs[i] end
    end
end
local function finish()
    io.stderr:write(failed == 0 and 'VERTA LOCK PASS\n' or 'VERTA LOCK FAIL\n')
    UI:quit()
end
local function key(k, what) return Event:new(what, Key:new(k, {})) end
local function tap(k)
    UI:handleInputEvent(key(k, 'KeyPress'))
    UI:handleInputEvent(key(k, 'KeyRelease'))
end
UI:scheduleIn(1.5, function()
    local boot = time.s(100)
    local real_clock = time.boottime_or_realtime
    time.boottime_or_realtime = function() return boot end
    local light, requests, starts, ends = 26, 0, 0, 0
    local fake = {frontlightIntensity = function() return light end,
                  setIntensityHW = function(_, v) light = v end}
    Device.model = 'PB635'
    Device.getPowerDevice = function() return fake end
    Device.suspend = function() requests = requests + 1 end
    local broadcast = UI.broadcastEvent
    UI.broadcastEvent = function(self, ev)
        if ev.handler == 'onSuspend' then starts = starts + 1 end
        if ev.handler == 'onResume' then ends = ends + 1 end
        return broadcast(self, ev)
    end
    local orig_wait = Device.input.waitEvent
    local simulate
    Device.input.waitEvent = function(self, now, deadline)
        if simulate then return simulate(now, deadline) end
        return orig_wait(self, now, deadline)
    end
    plugin.conf.power_sleeps = true
    local getenv = os.getenv
    os.getenv = function(k) if k == 'CROSSPLAY_BOOT' then return '1' end; return getenv(k) end
    Core.installSleepAction(Device)
    os.getenv = getenv
    check('log states the direct boot and the idle setting', logged('LOCAL LOCK: direct boot') and logged('idle seconds 600'))
    -- Startup notices ("Book info cache database updated.", the colour rendering note) time out on their own;
    -- taken as "the window" they made the return check depend on timing. Close them first.
    local InfoMessage = require('ui/widget/infomessage')
    for i = #UI._window_stack, 1, -1 do
        local e = UI._window_stack[i]
        if e and getmetatable(e.widget) == InfoMessage then UI:close(e.widget) end
    end
    local prior = UI:getTopmostVisibleWidget()
    tap('Menu')
    UI:scheduleIn(0.15, function()
        check('direct boot avoids the global keylock request', requests == 0)
        local entry = logged('LOCAL LOCK: POWER press') or ''
        check('log names the trigger, the idle gap and the light change',
            entry:find('s since input', 1, true) and entry:find('light was 26', 1, true))
        check('power turns off the light and suspends plugins', light == 0 and starts == 1)
        local lock = Core.verta_lock
        if not lock then return finish() end
        check('lock draws a sleep screen over the window', lock.locked and lock.visual_kind ~= nil and UI:getTopmostVisibleWidget() ~= prior)
        check('with no picture set it is KOReader\'s Sleeping message', lock.visual_kind == 'koreader')
        UI:forceRePaint(); Device.screen:shot(os.getenv('KO_SHOTS') .. '/locked.png')
        local Input = require('crossplay_input')
        local sent, orig = 0, Input.orig
        Input.orig = function(...) sent = sent + 1; return orig(...) end
        tap('LPgFwd'); tap('Home')
        UI:handleInputEvent(Event:new('Gesture', {ges='tap'}))
        UI:handleInputEvent(Event:new('SetRotationMode', 1))
        UI:sendEvent(Event:new('RequestSuspend'))
        Input.orig = orig
        check('locked input cannot reach UI or nest sleep', sent == 0 and light == 0 and starts == 1)
        boot = boot + time.s(90)
        UI:handleInputEvent(key('Menu', 'KeyRelease'))
        check('stray release cannot wake', light == 0)
        tap('Menu')
        check('second tap wakes after standby without waiting for monotonic time', light == 26 and ends == 1 and not lock.locked)
        check('the same window returns', UI:getTopmostVisibleWidget() == prior)
        local wake = logged('LOCAL WAKE') or ''
        check('log states the locked span, CPU standby and the restored light',
            wake:find('CPU standby', 1, true) and wake:find('light 26 restored', 1, true))
        check('stock timer choices', lock.interval(0) == 0 and lock.interval(1) == 300 and lock.interval(2) == 600)
        check('ten minutes when setting is missing', lock.idle_s == 600)
        lock.idle_s = 0
        boot = boot + time.s(800)
        check('disabled idle timer has no deadline', not lock:remaining())
        lock.idle_s, lock.last = 600, boot
        local function wait(seconds, event)
            simulate = function(now, deadline)
                check('input deadline does not slip past idle timeout', deadline and deadline <= now + time.s(600))
                boot = boot + time.s(seconds)
                return event and {event} or nil
            end
            local events = Device.input:waitEvent(time.now(), nil)
            simulate = nil
            if events then for _, ev in ipairs(events) do UI:handleInputEvent(ev) end end
        end
        wait(599, key('LPgFwd','KeyRelease'))
        wait(599)
        check('activity resets the full ten minutes', not lock.locked and light == 26)
        check('log notes an input just before the lock', logged('LOCAL IDLE'))
        wait(1)
        check('ten minutes across standby locks with no input', lock.locked and light == 0 and starts == 2)
        check('log says the input wait was shortened to the idle deadline', logged('input wait shortened'))
        boot = boot + time.s(10); tap('Menu')
        check('auto lock wakes with a single tap', not lock.locked and ends == 2 and light == 26)
        light = 0
        wait(610, key('Home','KeyPress'))
        check('first input after overdue timer cannot enter library', lock.locked and UI:getTopmostVisibleWidget() ~= prior)
        boot = boot + time.s(10); tap('Menu')
        check('wake preserves a light that was off', not lock.locked and light == 0)
        Core.sleep_guard_until = 0
        UI:sendEvent(Event:new('RequestSuspend'))
        check('Sleep action shares direct lock', lock.locked and starts == 4 and requests == 0)
        boot = boot + time.s(3); tap('Menu')
        check('no extra wake or suspend', starts == 4 and ends == 4)
        -- Also run the actual input loop and SDL wait rather than calling the timeout by hand.
        time.boottime_or_realtime = real_clock
        lock.idle_s, lock.last = 0.5, real_clock()
        UI:scheduleIn(1.1, function()
            check('real input loop auto-locks without a key', lock.locked and starts == 5)
            tap('Menu')
            check('power wakes after real input wait', not lock.locked and ends == 5)
            finish()
        end)
    end)
end)