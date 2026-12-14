-- Direct boot: what apps leave for the sleep screen (shelf/lib/sleepstatus.lua) and the CrossPlay lock.
--   * Sign: its page IS the sleep screen. The lock draws nothing over it, and closes nothing of KOReader's on wake.
--     KOReader's own sleep screen (other devices) leaves it too.
--   * Pomodoro: "Focus ends 3:25 PM" in a band at the bottom of the sleep screen; the CrossPlay sleep is cut short
--     to wake when that turns into "Focus done at 3:25 PM", the band is redrawn, the input wait returns after the
--     redraw settles, then the normal 30-minute sleeps go on. Wake closes the band.
--   * A running timer holds off the idle lock (and KOReader's auto-suspend); the idle time counts from its end.
--   * Nothing left by any app: the lock is as before, no band.
-- Run: KO_DISPLAY=:N tools/crossplay/headless/run.sh tools/crossplay/headless/verta_lock_status_test.lua SHOTS 120
local H = dofile(os.getenv('CROSSPLAY_ROOT') .. '/tools/crossplay/shelf/harness.lua')
local Device = require('device')
local UI = require('ui/uimanager')
local time = require('ui/time')
local Key = require('device/key')
local Event = require('ui/event')
local SleepStatus = require('shelf/lib/sleepstatus')
local Store = require('shelf/lib/store')
local Pomodoro = require('shelf/items/pomodoro/screen')
local PluginShare = require('pluginshare')

Store.clear('pomodoro')
Store.clear('sign')
SleepStatus.reset()

local logs = {}
local logger = require('logger')
local orig_info = logger.info
logger.info = function(...)
    local parts = {}
    for i = 1, select('#', ...) do parts[i] = tostring((select(i, ...))) end
    logs[#logs + 1] = table.concat(parts, ' ')
    return orig_info(...)
end
local function logged(pattern, from)
    for i = #logs, from or 1, -1 do
        if logs[i]:find(pattern, 1, true) then return logs[i] end
    end
end
local function tap(k)
    UI:handleInputEvent(Event:new('KeyPress', Key:new(k, {})))
    UI:handleInputEvent(Event:new('KeyRelease', Key:new(k, {})))
end
local function onStack(w)
    for _i, e in ipairs(UI._window_stack) do if e.widget == w then return true end end
    return false
end

local plugin, Core, Lock, lock
local boot, boot0, real_boot, WALL0
local calls, inner, last_wait = {}, 0, nil
local light = 26
local function waitOnce() Device.input:waitEvent(time.now(), nil) end
local function lockNow()
    Core.sleep_guard_until = 0
    tap('Menu')
end

local P, S -- the Pomodoro and Sign screens
local wake_log_at, wake_boot

H.run({
    { 0.5, function()
        plugin = require('apps/filemanager/filemanager').instance.buttonshortcuts
        Core = plugin.Core
        -- A clock that standby moves and monotonic time does not, like the Verta's; the wall clock moves with it.
        boot = time.s(1000)
        boot0 = boot
        real_boot = time.boottime_or_realtime
        time.boottime_or_realtime = function() return boot end
        WALL0 = os.time{ year = 2026, month = 12, day = 14, hour = 15, min = 10, sec = 0 }
        Device.model = 'PB635'
        Device.getPowerDevice = function()
            return { frontlightIntensity = function() return light end, setIntensityHW = function(_, v) light = v end }
        end
        Device.suspend = function() end
        plugin.conf.power_sleeps = true
        G_reader_settings:saveSetting('screensaver_type', 'disable')
        G_reader_settings:makeTrue('screensaver_show_message')
        G_reader_settings:makeTrue('twelve_hour_clock')
        Device.input.waitEvent = function(_this, start, deadline)
            inner = inner + 1
            last_wait = { start = start, deadline = deadline }
        end
        Lock = require('verta_lock')
        Lock.sleep_api = {
            go = function(ms, deep)
                calls[#calls + 1] = { ms = ms, deep = deep }
                boot = boot + time.ms(ms)
                return 1
            end,
            mode = function() return 1 end,
            keylock = function() return 0 end,
            active = function() return 1 end,
        }
        Lock.pause = function() end
        Lock.touch_api = false
        Lock.firmware_dirs = {}
        Lock.wall = function() return WALL0 + math.floor(time.to_s(boot - boot0)) end
        local getenv = os.getenv
        os.getenv = function(k) if k == 'CROSSPLAY_BOOT' then return '1' end; return getenv(k) end
        Core.installSleepAction(Device)
        os.getenv = getenv
        lock = Core.verta_lock
        H.check('direct-boot lock installed', lock ~= nil and lock == Lock)
        H.check('the Sign note knows the lock is CrossPlay\'s', SleepStatus.lockOwner() == 'crossplay')
        Pomodoro.now_fn = function() return Lock.wall() * 1000 end
    end },

    -- Nothing left by any app: the lock as before.
    { 0.3, function()
        local n = #logs
        lockNow()
        H.check('no status: locked, no band', lock.locked and lock.band == nil and lock.band_text == nil)
        local line = logged('LOCAL LOCK:', n + 1) or ''
        H.check('no status: the lock line says nothing about one', line ~= '' and not line:find('status:', 1, true), line)
        tap('Menu')
        H.check('no status: wakes', not lock.locked)
    end },

    -- Pomodoro: the band, the wake when it changes, the idle hold.
    { 0.3, function()
        P = H.open('pomodoro')
        P:press('p15')
        P:press('start')
        H.check('Pomodoro running', P.page == 'running')
        local st = SleepStatus.state(Lock.wall())
        H.check('its status: Focus ends 3:25 PM, until then, awake', st.lines[1] == 'Focus ends 3:25 PM'
            and st.next_change == WALL0 + 900 and st.awake == 'pomodoro', tostring(st.lines[1]))
        H.check("KOReader's auto-suspend paused while it runs", PluginShare.pause_auto_suspend == true)
        local n = #logs
        H.check('no idle lock while it runs', lock:remaining() == nil)
        H.check('... and the log says why', logged('no idle lock while pomodoro', n + 1) ~= nil)
    end },
    { 0.3, function()
        boot = boot + time.s(60)
        local n = #logs
        lockNow()
        H.check('locked over a running Pomodoro', lock.locked)
        H.check('the band says when focus ends', lock.band ~= nil and onStack(lock.band) and lock.band_text == 'Focus ends 3:25 PM',
            tostring(lock.band_text))
        local line = logged('LOCAL LOCK:', n + 1) or ''
        H.check('the lock line records the status', line:find('status: Focus ends 3:25 PM', 1, true) ~= nil, line)
        local d = lock.band.dimen
        H.check('the band sits at the bottom, inside the screen', d.y + d.h <= Device.screen:getHeight() and d.y > Device.screen:getHeight() * 0.75
            and d.x >= 0 and d.x + d.w <= Device.screen:getWidth(), string.format('%d,%d %dx%d', d.x, d.y, d.w, d.h))
        H.shot('status-01-lock-focus-ends')

        -- Settle, then the first CrossPlay sleep: cut short to end with the session.
        boot = boot + time.s(6)
        n = #logs
        local left_ms = (WALL0 + 900 - Lock.wall()) * 1000
        inner = 0
        local page_paints = 0
        local paintTo = P.paintTo
        P.paintTo = function(...) page_paints = page_paints + 1 return paintTo(...) end
        local old = lock.band.dimen
        waitOnce()
        H.check('the sleep is cut to wake when focus ends (not 30 minutes)', #calls == 1 and calls[1].ms < 30 * 60 * 1000
            and math.abs(calls[1].ms - left_ms) <= 1000, calls[1] and calls[1].ms .. ' vs ' .. left_ms)
        H.check('after it, the band says focus is done', lock.band_text == 'Focus done at 3:25 PM' and onStack(lock.band),
            tostring(lock.band_text))
        H.check('... logged', logged('sleep screen status now: Focus done at 3:25 PM', n + 1) ~= nil)
        H.check('... and the wait returned at once so the loop paints it (no InkView wait)', inner == 0, tostring(inner))
        H.shot('status-02-lock-focus-done')
        P.paintTo = paintTo
        local d2 = lock.band.dimen
        H.check('the redraw paints only the band: the page under the lock is left as it was', page_paints == 0, tostring(page_paints))
        H.check('... and the new band covers the old one whole', d2.x <= old.x and d2.y <= old.y and d2.x + d2.w >= old.x + old.w
            and d2.y + d2.h >= old.y + old.h)

        -- The redraw settles before the next sleep; the input wait is bounded to the settle, not left open.
        waitOnce()
        H.check('no sleep while the redraw settles', #calls == 1, tostring(#calls))
        H.check('... the input wait ends with the settle', last_wait and last_wait.deadline
            and last_wait.deadline - last_wait.start <= Lock.SLEEP_SETTLE + time.ms(50),
            last_wait and tostring(last_wait.deadline and time.to_s(last_wait.deadline - last_wait.start)))
        boot = boot + time.s(6)
        waitOnce()
        H.check('then the normal 30-minute sleeps go on', #calls >= 2 and calls[2].ms == 30 * 60 * 1000, calls[2] and calls[2].ms)
        H.check('no more redraws', lock.band_text == 'Focus done at 3:25 PM')
        local band = lock.band
        n = #logs
        wake_log_at = n
        wake_boot = boot
        tap('Menu')
        H.check('the power key wakes it', not lock.locked)
        H.check('wake closes the band', lock.band == nil and not onStack(band))
        H.check('wake log line', logged('LOCAL WAKE', n + 1) ~= nil)
    end },
    { 0.5, function()
        -- After the wake the Pomodoro page catches up with the clock: the session ended long ago.
        H.check('Pomodoro shows the Alarm page after the wake', P.page == 'alarm', P.page)
        local st = SleepStatus.state(Lock.wall())
        H.check('its alarm is not "sounding" two hours later: no awake hold', st.awake == nil and st.lines[1] == 'Focus done at 3:25 PM',
            tostring(st.awake))
        H.check("KOReader's auto-suspend no longer paused", PluginShare.pause_auto_suspend == false)
        -- The main loop asked for the idle time right after the wake: the hold ended then.
        H.check('the hold ended after the wake, logged', logged('pomodoro let go', wake_log_at + 1) ~= nil)
        local left = lock:remaining()
        H.check('the idle lock counts again, from when the hold ended', left ~= nil and lock.last >= wake_boot
            and left > time.s(lock.idle_s) - time.s(2), tostring(left and time.to_s(left)))
        H.shot('status-03-awake-alarm')
        UI:close(P)
    end },
    { 0.5, function()
        H.check('closing Pomodoro clears its status', SleepStatus.entries.pomodoro == nil and #SleepStatus.state(Lock.wall()).lines == 0)
    end },

    -- Sign: the page is the sleep screen.
    { 0.3, function()
        S = H.open('sign')
        H.check('Sign opened', S and S.item_id == 'sign', S and tostring(S.item_id))
        S:showSign('BUSY', true)
    end },
    { 0.5, function()
        local page = S.sign_page
        H.check('sign shown and kept', page ~= nil and SleepStatus.state().keep == 'sign')
        local stack_before = #UI._window_stack
        local n = #logs
        lockNow()
        H.check('locked over the sign', lock.locked and lock.visual_kind == 'kept')
        H.check('nothing drawn over it: no picture, no band, no sleep screen', lock.overlay == nil and lock.band == nil
            and require('ui/screensaver').screensaver_widget == nil and #UI._window_stack == stack_before and UI:getTopmostVisibleWidget() == page)
        local line = logged('LOCAL LOCK:', n + 1) or ''
        H.check('the lock line says the sign kept its page', line:find('kept by sign', 1, true) ~= nil, line)
        H.shot('status-04-lock-sign-kept')
        boot = boot + time.s(6)
        local c = #calls
        waitOnce()
        H.check('it sleeps the normal 30 minutes under the sign', #calls > c and calls[c + 1].ms == 30 * 60 * 1000)
        tap('Menu')
        H.check('wakes back to the sign', not lock.locked and UI:getTopmostVisibleWidget() == page and SleepStatus.state().keep == 'sign')
    end },
    { 0.3, function()
        -- Other readers: KOReader's own sleep screen leaves the sign too.
        local Screensaver = require('ui/screensaver')
        Screensaver:setup()
        Screensaver:show()
        H.check("KOReader's sleep screen keeps the sign", Screensaver.screensaver_widget == nil and Screensaver._crossplay_kept == 'sign'
            and UI:getTopmostVisibleWidget() == S.sign_page)
        Screensaver:close()
        H.check('... and its close leaves it', Screensaver._crossplay_kept == nil and UI:getTopmostVisibleWidget() == S.sign_page)
    end },
    { 0.3, function()
        UI:close(S.sign_page)
    end },
    { 0.3, function()
        H.check('back on the Sign menu: nothing kept', SleepStatus.state().keep == nil)
        lockNow()
        H.check('locked on the menu: the normal sleep screen', lock.locked and lock.visual_kind ~= 'kept')
        tap('Menu')
        UI:close(S)
        time.boottime_or_realtime = real_boot
        logger.info = orig_info
    end },
})
