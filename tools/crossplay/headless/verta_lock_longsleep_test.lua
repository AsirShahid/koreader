-- Direct boot: while locked, CrossPlay puts the Verta to sleep itself for up to 30 minutes at a time
-- (InkView GoSleep, the same shallow sleep InkView uses, deep = 0) instead of InkView's 5-minute wake cap.
--   * never while unlocked, in the background, with sleep mode off, under PocketBook's own keylock, or in the
--     first seconds after the lock (the sleep screen is still refreshing);
--   * an alarm wake goes straight back to sleep; a refused sleep (InkView busy) backs off, no busy loop;
--   * the power key after a sleep still wakes the reader in one press;
--   * the wake log line counts the sleeps.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/verta_lock_longsleep_test.lua SHOTS 60
local Device = require('device')
local UI = require('ui/uimanager')
local time = require('ui/time')
local Key = require('device/key')
local Event = require('ui/event')
local plugin = require('apps/filemanager/filemanager').instance.buttonshortcuts
local Core = plugin.Core
local failed = 0
local pauses, calls_after_key
local function check(name, ok, extra)
    io.stderr:write(string.format('CHECK %-66s %s %s\n', name, ok and 'PASS' or 'FAIL', extra or ''))
    if not ok then failed = failed + 1 end
end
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
    logger.info = orig_info
    io.stderr:write(failed == 0 and 'VERTA LONG SLEEP PASS\n' or ('VERTA LONG SLEEP FAIL ' .. failed .. '\n'))
    UI:quit()
end
local function tap(k)
    UI:handleInputEvent(Event:new('KeyPress', Key:new(k, {})))
    UI:handleInputEvent(Event:new('KeyRelease', Key:new(k, {})))
end

UI:scheduleIn(1.5, function()
    local InfoMessage = require('ui/widget/infomessage')
    for i = #UI._window_stack, 1, -1 do
        local e = UI._window_stack[i]
        if e and getmetatable(e.widget) == InfoMessage then UI:close(e.widget) end
    end
    -- A clock that standby moves and monotonic time does not, like the Verta's.
    local boot = time.monotonic()
    local real_boot = time.boottime_or_realtime
    time.boottime_or_realtime = function() return boot end
    local light = 26
    Device.model = 'PB635'
    Device.getPowerDevice = function()
        return { frontlightIntensity = function() return light end, setIntensityHW = function(_, v) light = v end }
    end
    Device.suspend = function() end
    plugin.conf.power_sleeps = true
    G_reader_settings:saveSetting('screensaver_type', 'disable')
    -- The inner wait: returns at once with nothing, as after InkView's own short wait.
    local inner = 0
    local last_start, last_deadline
    Device.input.waitEvent = function(_, start, deadline) inner = inner + 1; last_start, last_deadline = start, deadline end

    -- InkView, faked: GoSleep sleeps the whole time (an alarm), is refused, or is cut short by a key.
    local calls, mode, keylock, behaviour = {}, 1, 0, 'alarm'
    local setmodes, updates = {}, 0
    local api = {
        go = function(ms, deep)
            calls[#calls + 1] = { ms = ms, deep = deep }
            if behaviour == 'alarm' then boot = boot + time.ms(ms); return 1 end
            if behaviour == 'key' then boot = boot + time.s(300); return 1 end
            if behaviour == 'early' then boot = boot + time.s(10); return 1 end
            return 0 -- refused
        end,
        mode = function() return mode end,
        set_mode = function(on) setmodes[#setmodes + 1] = on end,
        wait_update = function() updates = updates + 1 end,
        keylock = function() return keylock end,
        active = function() return 1 end,
    }
    local Lock = require('verta_lock')
    Lock.sleep_api = api
    pauses = 0
    Lock.pause = function() pauses = pauses + 1 end
    Lock.touch_api = false
    local getenv = os.getenv
    os.getenv = function(k) if k == 'CROSSPLAY_BOOT' then return '1' end; return getenv(k) end
    Core.installSleepAction(Device)
    os.getenv = getenv
    local lock = Core.verta_lock
    check('direct-boot lock installed', lock ~= nil)
    if not lock then time.boottime_or_realtime = real_boot; return finish() end
    local function waitOnce() Device.input:waitEvent(time.now(), nil) end

    waitOnce()
    check('unlocked: CrossPlay never sleeps the reader itself', #calls == 0 and inner == 1)

    Core.sleep_guard_until = 0
    local as_allowed = false
    package.loaded['crossplay_power'] = { releaseAutoStandby = function() as_allowed = true; return true end }
    setmodes = {}
    tap('Menu')
    check('locked', lock.locked)
    check('Lock:enter() releases AutoStandby immediately', as_allowed)
    check('Lock:enter() sets settle_until to bound InkView sleepmode', lock.settle_until ~= nil)
    local lock_log = logged('LOCAL LOCK:') or ''
    local off = tonumber(lock_log:match('clock offset ([+-]?%d+%.%d) s') or 'nan')
    check('clock offset is logged in seconds, not microseconds', off ~= nil and math.abs(off) < 1.0, lock_log)
    waitOnce()
    check('not in the first seconds after the lock (screen still refreshing)', #calls == 0)
    check('... and InkView sleepmode is held off during the short settle',
        #setmodes == 2 and setmodes[1] == false and setmodes[2] == true)
    boot = boot + time.s(6)
    waitOnce()
    check('then it sleeps: 30 minutes, the shallow sleep (deep = 0)', #calls >= 1 and calls[1].ms == 30 * 60 * 1000
        and calls[1].deep == 0, calls[1] and (calls[1].ms .. ' ' .. calls[1].deep))
    check('... after waiting for any screen update to finish', updates == #calls, updates .. ' vs ' .. #calls)
    check('an alarm wake goes straight back to sleep (no InkView wait in between)', #calls == 4, tostring(#calls))
    check('... and after 2 hours KOReader and InkView get one normal wait', inner == 3, tostring(inner))
    check('... with a short pause between sleeps (as KOReader does after a real suspend)', pauses == 3, tostring(pauses))
    waitOnce()
    check('then it sleeps again', #calls == 8, tostring(#calls))

    -- Refused (InkView busy, e.g. Wi-Fi still going down): back off, do not spin, then retry on our own clock.
    behaviour = 'refuse'
    setmodes = {}
    waitOnce()
    local n = #calls
    check('a refused sleep schedules its own quick retry', lock.sleep_retry_at ~= nil)
    check('... and cuts the wait to that retry, not InkView\'s 5-minute cycle',
        last_deadline ~= nil and last_start ~= nil and last_deadline > last_start
        and last_deadline <= last_start + time.s(11), tostring(last_deadline))
    check('... with InkView sleep mode held off only around that short wait',
        #setmodes == 2 and setmodes[1] == false and setmodes[2] == true)
    waitOnce(); waitOnce()
    check('a refused sleep backs off (no busy loop)', #calls == n, #calls .. ' vs ' .. n)
    boot = boot + time.s(11)
    waitOnce()
    check('... and tries again after the back-off', #calls == n + 1)

    -- The power key cuts a sleep short; one press wakes the reader.
    behaviour = 'key'
    boot = boot + time.s(11)
    inner = 0
    local c0 = #calls
    waitOnce()
    local before_key = c0 + 1
    calls_after_key = #calls
    check('a button wake ends the sleeping at once (normal wait reads it)', #calls == before_key and inner > 0)
    tap('Menu')
    check('the power key after a sleep wakes it in one press', not lock.locked and light == 26)
    local wake = logged('LOCAL WAKE') or ''
    check('wake log counts the sleeps and the time asleep', wake:find('CrossPlay sleeps', 1, true) ~= nil, wake)
    waitOnce()
    check('awake again: no more sleeps', #calls == before_key)

    -- Deep sleep probe (60 s RTC-bounded): early wake enables 2h deep=1 sleep.
    behaviour = 'early'
    G_reader_settings:saveSetting('crossplay_deep_sleep', false)
    local probe_ok, probe_msg
    Lock:probeDeepSleep(function(ok, msg) probe_ok, probe_msg = ok, msg end)
    check('deep sleep probe ran with deep=1 and 60 s', probe_ok and calls[#calls].deep == 1 and calls[#calls].ms == 60 * 1000, tostring(probe_msg))
    check('early wake from deep probe enables crossplay_deep_sleep', G_reader_settings:isTrue('crossplay_deep_sleep'))
    G_reader_settings:saveSetting('crossplay_deep_sleep', false)

    -- Conditions that keep CrossPlay's hands off.
    behaviour = 'alarm'
    local function lockedTry(setup, undo)
        Core.sleep_guard_until = 0
        tap('Menu')
        boot = boot + time.s(6)
        setup()
        local c = #calls
        waitOnce()
        undo()
        local slept = #calls > c
        tap('Menu')
        return slept
    end
    check('not with InkView sleep mode off', not lockedTry(function() mode = 0 end, function() mode = 1 end))
    check("not under PocketBook's own keylock", not lockedTry(function() keylock = 1 end, function() keylock = 0 end))
    check('not while KOReader is in the background', not lockedTry(function() lock.background = true end,
        function() lock.background = false end))
    Lock.sleep_api = false
    check('no InkView (desktop): nothing called, lock still works', not lockedTry(function() end, function() end)
        and not lock.locked)
    time.boottime_or_realtime = real_boot
    finish()
end)
