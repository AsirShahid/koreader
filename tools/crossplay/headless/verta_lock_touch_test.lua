-- Direct boot: the touch panel is off while locked, as under PocketBook's own lock
-- (hw_set_keylock -> hw_touch_enable; InkView exports the switch as TouchScreenEnable).
-- Keys stay on, so power always wakes. A panel left off (crash while locked) is turned
-- back on at start. A missing or failing switch never blocks the lock or the wake.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/verta_lock_touch_test.lua SHOTS 60
local Device = require('device')
local UI = require('ui/uimanager')
local Key = require('device/key')
local Event = require('ui/event')
local plugin = require('apps/filemanager/filemanager').instance.buttonshortcuts
local Core = plugin.Core
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format('CHECK %-62s %s %s\n', name, ok and 'PASS' or 'FAIL', extra or ''))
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
    io.stderr:write(failed == 0 and 'VERTA LOCK TOUCH PASS\n' or ('VERTA LOCK TOUCH FAIL ' .. failed .. '\n'))
    UI:quit()
end
local function tap(k)
    UI:handleInputEvent(Event:new('KeyPress', Key:new(k, {})))
    UI:handleInputEvent(Event:new('KeyRelease', Key:new(k, {})))
end
local function sleepTap()
    Core.sleep_guard_until = 0
    tap('Menu')
end

UI:scheduleIn(1.5, function()
    local light = 26
    Device.model = 'PB635'
    Device.getPowerDevice = function()
        return { frontlightIntensity = function() return light end, setIntensityHW = function(_, v) light = v end }
    end
    Device.suspend = function() end
    plugin.conf.power_sleeps = true
    G_reader_settings:saveSetting('screensaver_type', 'disable')

    -- A panel left off by a crash while locked.
    local touch_on, calls = false, {}
    local Lock = require('verta_lock')
    Lock.touch_api = {
        set = function(on) calls[#calls + 1] = on; touch_on = on; return 0 end,
        get = function() return touch_on end,
    }
    local getenv = os.getenv
    os.getenv = function(k) if k == 'CROSSPLAY_BOOT' then return '1' end; return getenv(k) end
    Core.installSleepAction(Device)
    os.getenv = getenv
    local lock = Core.verta_lock
    check('direct-boot lock installed', lock ~= nil)
    if not lock then return finish() end
    check('a panel left off is turned on at start', touch_on == true and calls[1] == true)
    check('start logs the recovery', logged('touch panel was off at start') ~= nil)

    calls = {}
    sleepTap()
    check('power lock turns the touch panel off', lock.locked and touch_on == false and calls[1] == false)
    check('lock log says so', (logged('LOCAL LOCK: POWER') or ''):find('touch panel off', 1, true), logged('LOCAL LOCK: POWER'))
    check('the light is off too', light == 0)
    tap('Menu')
    check('power wakes with the keys alone', not lock.locked)
    check('wake turns the touch panel on', touch_on == true and calls[2] == true)
    check('wake log says so', (logged('LOCAL WAKE') or ''):find('touch panel on', 1, true), logged('LOCAL WAKE'))

    -- Idle lock takes the same path.
    calls = {}
    Core.sleep_guard_until = 0
    Core.sleepNow('idle 600 s')
    check('idle lock turns the touch panel off', lock.locked and touch_on == false)
    tap('Menu')
    check('and wake turns it on', not lock.locked and touch_on == true)

    -- A failing switch: lock and wake still work, and wake does not touch it.
    calls = {}
    Lock.touch_api = { set = function(on) calls[#calls + 1] = on; error('no panel') end, get = function() return true end }
    sleepTap()
    check('failing switch: still locks, light off', lock.locked and light == 0)
    check('failing switch: logged as kept on', (logged('LOCAL LOCK: POWER') or ''):find('touch panel unchanged', 1, true),
        logged('LOCAL LOCK: POWER'))
    tap('Menu')
    check('failing switch: still wakes, light back', not lock.locked and light == 26)
    check('failing switch: no second call on wake', #calls == 1)

    -- No switch at all (older firmware, desktop): unchanged behaviour.
    Lock.touch_api = false
    sleepTap()
    check('no switch: still locks', lock.locked)
    check('no switch: logged', (logged('LOCAL LOCK: POWER') or ''):find('touch panel unchanged (no switch)', 1, true),
        logged('LOCAL LOCK: POWER'))
    tap('Menu')
    check('no switch: still wakes', not lock.locked and light == 26)
    finish()
end)
