-- Direct boot only. On multitasking InkView 6.12, LockDevice and iv_keylock_timer
-- both send REQ_KEYLOCK. Without the desktop this can go unanswered. Keep the
-- normal InkView event loop (and its CPU standby), lock only KOReader input,
-- and never inhibit the Menu key: it is the Verta's wake button.
local UI = require('ui/uimanager')
local Frame = require('ui/widget/container/framecontainer')
local Center = require('ui/widget/container/centercontainer')
local Group = require('ui/widget/verticalgroup')
local Text = require('ui/widget/textwidget')
local Font = require('ui/font')
local BB = require('ffi/blitbuffer')
local logger = require('logger')
local time = require('ui/time')
local _ = require('gettext')
local Lock = {}

local function now() return time.boottime_or_realtime() end

-- Read only the stock choice. Accept either an index or literal minutes;
-- fall back to ten minutes if the value isn't available.
function Lock.interval(choice)
    if choice == 0 then return 0 end
    if choice == 1 or choice == 5 then return 300 end
    return 600
end

local function choice()
    local f = io.open('/mnt/ext1/system/config/global.cfg', 'r')
    if not f then return end
    local value
    for line in f:lines() do
        value = line:match('^%s*keylock%s*=%s*(%d+)%s*$')
        if value then break end
    end
    f:close()
    return tonumber(value)
end

local function step(fn, ...)
    local ok, result = pcall(fn, ...)
    if not ok then logger.warn('ButtonShortcuts LOCAL LOCK:', result); return end
    return result
end

function Lock:enter(label)
    if self.widget then return end
    local device = self.device
    local gap = now() - self.last
    local widget = Frame:new{
        modal = true, covers_fullscreen = true, background = BB.COLOR_WHITE,
        padding = 0, bordersize = 0,
        Center:new{ dimen = device.screen:getSize(), Group:new{
            Text:new{ text = _('Locked'), face = Font:getFace('tfont', 27), bold = true },
            Text:new{ text = _('Press power to wake'), face = Font:getFace('cfont', 18) },
        } },
    }
    self.widget, self.started, self.mono = widget, now(), time.monotonic()
    self.core.reset()
    step(device.input.resetState, device.input)
    local pd = device:getPowerDevice()
    self.light = step(pd.frontlightIntensity, pd)
    if self.light and self.light > 0 then step(pd.setIntensityHW, pd, 0) end
    -- Flush reading position and use the same sync and Wi-Fi policies as sleep.
    -- false keeps key delivery enabled, unlike PocketBookPowerD:beforeSuspend().
    step(device._beforeSuspend, device, false)
    UI:show(widget, 'full')
    -- One line a hardware check can read: what asked, how long the reader had been quiet,
    -- the light as it was, and the wall-minus-monotonic offset (near zero while awake,
    -- hours after a standby, so it shows whether the device was asleep just before).
    logger.info(string.format('ButtonShortcuts LOCAL LOCK: %s; %d s since input; light was %s (turned off); clock offset %+.1f s',
        label, math.max(0, math.floor(time.to_s(gap))), tostring(self.light), now() - time.monotonic()))
end

function Lock:wake(key_name)
    local device, widget = self.device, self.widget
    self.widget, self.down, self.last = nil, nil, now()
    local pd = device:getPowerDevice()
    if self.light and self.light > 0 then step(pd.setIntensityHW, pd, self.light) end
    step(device.input.resetState, device.input)
    step(UI.close, UI, widget)
    step(device._afterResume, device, false)
    UI:setDirty('all', 'full')
    local elapsed = self.last - self.started
    logger.info(string.format('ButtonShortcuts LOCAL WAKE: %s; %.1f s locked, about %.1f s CPU standby; light %s restored',
        key_name or 'power', time.to_s(elapsed), math.max(0, time.to_s(elapsed - (time.monotonic() - self.mono))),
        tostring(self.light)))
end

function Lock:consume(handler, event)
    local key = handler == 'onKeyPress' or handler == 'onKeyRelease' or handler == 'onKeyRepeat'
    local input = key or handler == 'onGesture' or handler == 'onGenericInput'
    if not self.widget then
        if input then
            -- An input this close to the timer resetting it is the useful case: it proves the
            -- idle clock was running and nothing else was holding the screen awake.
            local left = self:remaining()
            if left and left < time.s(30) then
                logger.info(string.format('ButtonShortcuts LOCAL IDLE: %s %d s before the lock reset it', handler, math.floor(time.to_s(left))))
            end
            self.last = now()
        end
        return false
    end
    if key and event.args and event.args[1] and event.args[1].key == 'Menu' then
        if handler == 'onKeyPress' then self.down = now() end
        if handler == 'onKeyRelease' then
            local down = self.down
            self.down = nil
            if down and now() - down < time.ms(1500) then
                self:wake((event.args[1].key or 'power') .. ' key')
            end
        end
    end
    return input or handler == 'onSetRotationMode' or handler == 'onRequestSuspend'
end

function Lock:remaining()
    if self.widget or self.background or self.idle_s == 0 then return end
    return self.last + time.s(self.idle_s) - now()
end

function Lock.install(core, device)
    local setting = choice()
    Lock.device, Lock.core, Lock.last = device, core, now()
    Lock.idle_s = Lock.interval(setting)
    logger.info('ButtonShortcuts LOCAL LOCK: direct boot; keylock', setting or 'unknown', 'idle seconds', Lock.idle_s)
    -- KOReader's scheduleIn clock stops during standby. Bound the existing
    -- PocketBook input wait instead and compare CLOCK_BOOTTIME on return, before
    -- dispatching even the first tap. InkView already wakes for its keylock timer.
    -- No polling job, additional alarm or background process.
    local input = device.input
    local wait = input.waitEvent
    input.waitEvent = function(this, start, deadline)
        local left = Lock:remaining()
        if left then
            local bound = math.max(0, left)
            if bound > 0 and bound < time.s(2) then
                logger.info(string.format('ButtonShortcuts LOCAL IDLE: input wait shortened to %.1f s of the %d s lock timer',
                    time.to_s(bound), Lock.idle_s))
            end
            deadline = math.min(deadline or math.huge, start + bound)
        end
        local events = wait(this, start, deadline)
        if events then
            for _, event in ipairs(events) do
                if event == 'Suspend' then Lock.background = true end
                if event == 'Resume' then Lock.background, Lock.last = false, now() end
            end
        end
        left = Lock:remaining()
        if left and left <= 0 then
            Lock.last = now()
            step(core.sleepNow, 'idle ' .. Lock.idle_s .. ' s')
        end
        return events
    end
    return Lock
end

return Lock
