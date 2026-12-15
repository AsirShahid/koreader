-- Direct boot: what the lock shows, headless at the Verta's size.
--   1. The Wallpapers app's choice (written through the app's own Sleep.commit/applySettings) is the sleep screen:
--      a see-through picture is drawn over the page in the reader's orientation; an opaque one is KOReader's
--      sleep screen in portrait, and the lock draws it filling the screen when the reader is in landscape.
--   2. With no KOReader picture set, the firmware's own lock picture (taskmgr_lock_background.bmp) is drawn over the
--      page, #808040 transparent, like PocketBook draws it.
--   3. With neither, KOReader's standard "Sleeping" message.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/verta_lock_screen_test.lua SHOTS 90
local Device = require('device')
local UI = require('ui/uimanager')
local Key = require('device/key')
local Event = require('ui/event')
local lfs = require('libs/libkoreader-lfs')
local plugin = require('apps/filemanager/filemanager').instance.buttonshortcuts
local Core = plugin.Core
local Screen = Device.screen
local failed = 0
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
    io.stderr:write(failed == 0 and 'VERTA LOCK SCREEN PASS\n' or ('VERTA LOCK SCREEN FAIL ' .. failed .. '\n'))
    UI:quit()
end
local function key(k, what) return Event:new(what, Key:new(k, {})) end
local function tap(k)
    UI:handleInputEvent(key(k, 'KeyPress'))
    UI:handleInputEvent(key(k, 'KeyRelease'))
end
-- A new sleep press, past the guard that drops a press right after a wake.
local function sleepTap()
    Core.sleep_guard_until = 0
    tap('Menu')
end
local shots = os.getenv('KO_SHOTS')
local home = os.getenv('KO_HOME')

-- A 24-bit BMP in the firmware's format: #808040 everywhere except one black block.
local function writeBmp(path, w, h, block)
    local rowsize = math.floor((24 * w + 31) / 32) * 4
    local function u32(n) return string.char(n % 256, math.floor(n / 256) % 256, math.floor(n / 65536) % 256, math.floor(n / 16777216) % 256) end
    local function u16(n) return string.char(n % 256, math.floor(n / 256) % 256) end
    local f = assert(io.open(path, 'wb'))
    f:write('BM', u32(54 + rowsize * h), u32(0), u32(54), u32(40), u32(w), u32(h), u16(1), u16(24), u32(0),
        u32(rowsize * h), u32(2835), u32(2835), u32(0), u32(0))
    local keyc, blk, pad = string.char(0x40, 0x80, 0x80), string.char(0, 0, 0), string.rep('\0', rowsize - 3 * w)
    local plain = keyc:rep(w) .. pad
    local striped = keyc:rep(block.x) .. blk:rep(block.w) .. keyc:rep(w - block.x - block.w) .. pad
    for y = h - 1, 0, -1 do -- bottom-up rows
        f:write((y >= block.y and y < block.y + block.h) and striped or plain)
    end
    f:close()
end

local function gray(x, y)
    local c = Screen.bb:getPixel(x, y):getColor8()
    return c.a
end

UI:scheduleIn(1.5, function()
    local light = 26
    local fake = { frontlightIntensity = function() return light end, setIntensityHW = function(_, v) light = v end }
    Device.model = 'PB635'
    Device.getPowerDevice = function() return fake end
    Device.suspend = function() end
    plugin.conf.power_sleeps = true
    local getenv = os.getenv
    os.getenv = function(k) if k == 'CROSSPLAY_BOOT' then return '1' end; return getenv(k) end
    Core.installSleepAction(Device)
    os.getenv = getenv
    local lock = Core.verta_lock
    check('direct-boot lock installed', lock ~= nil)
    if not lock then return finish() end
    local fw = home .. '/fw'
    lfs.mkdir(fw)
    lock.firmware_dirs = { fw }
    -- Startup notices time out on their own; close them so "the window" is the library, not a notice.
    local InfoMessage = require('ui/widget/infomessage')
    for i = #UI._window_stack, 1, -1 do
        local e = UI._window_stack[i]
        if e and getmetatable(e.widget) == InfoMessage then UI:close(e.widget) end
    end
    local prior = UI:getTopmostVisibleWidget()

    -- 1. The Wallpapers app picks a picture, through its own code.
    local Sleep = require('shelf/items/wallpapers/sleep')
    local root = home .. '/card'
    local env = { root = root, settings = G_reader_settings, lfs = lfs }
    local paths = Sleep.paths(root)
    assert(Sleep.mkdirs(env, paths.library))
    -- An opaque picture: in portrait it is KOReader's own sleep screen (above); held in landscape the lock
    -- draws it itself, filling the screen upright. It used to fall back to KOReader's sleep screen, which
    -- turned the device to portrait first, leaving the picture on its side (Asir, Dec 15).
    do
        local ffi = require('ffi')
        local Png = require('ffi/png')
        local pw, ph = 600, 800
        local buf = ffi.new('uint8_t[?]', pw * ph)
        for i = 0, pw * ph - 1 do buf[i] = (i % pw < pw / 2) and 60 or 190 end
        assert(Png.encodeToFile(paths.library .. '/cat.png', buf, pw, ph, 1))
    end
    assert(Sleep.commit(env, paths, { 'cat.png' }))
    Sleep.applySettings(env, paths, 1, nil)
    check('the app set KOReader to its sleep folder', G_reader_settings:readSetting('screensaver_type') == 'random_image'
        and G_reader_settings:readSetting('screensaver_dir') == paths.sleep)
    -- A firmware picture is also present: the app's choice must win.
    writeBmp(fw .. '/taskmgr_lock_background.bmp', Screen:getWidth(), Screen:getHeight(), { x = 100, y = 100, w = 200, h = 200 })

    Screen:setRotationMode(1) -- a landscape page: the picture fills the screen upright, the rotation stays
    UI:setDirty('all', 'full'); UI:forceRePaint()
    tap('Menu')
    UI:forceRePaint()
    local top = UI:getTopmostVisibleWidget()
    check('Wallpapers picture is the sleep screen', top ~= nil and top ~= prior and lock.locked
        and lock.visual_kind == 'filled', tostring(lock.visual_kind) .. ' ' .. tostring(top and top.name))
    check('log names the sleep screen it drew', (logged('LOCAL LOCK') or ''):find('screen: wallpapers', 1, true)
        and (logged('LOCAL LOCK') or ''):find('cat.png', 1, true), logged('LOCAL LOCK'))
    check('landscape: the rotation is kept for the picture', Screen:getRotationMode() == 1, tostring(Screen:getRotationMode()))
    local lw, lh = Screen:getWidth(), Screen:getHeight()
    check('... the picture fills the screen upright: dark left, light right',
        gray(math.floor(lw / 4), math.floor(lh / 2)) < 90 and gray(math.floor(3 * lw / 4), math.floor(lh / 2)) > 160,
        gray(math.floor(lw / 4), math.floor(lh / 2)) .. ' ' .. gray(math.floor(3 * lw / 4), math.floor(lh / 2)))
    Screen:shot(shots .. '/wallpapers.png')
    tap('LPgFwd')
    check('page keys still ignored under the picture', lock.locked and UI:getTopmostVisibleWidget() == top)
    tap('Menu')
    UI:forceRePaint()
    check('wake closes the picture and the light returns', not lock.locked and light == 26
        and UI:getTopmostVisibleWidget() == prior)
    check('the page is still landscape', Screen:getRotationMode() == 1, tostring(Screen:getRotationMode()))
    check('KOReader is out of screensaver mode', Device.screen_saver_mode == false)
    Screen:setRotationMode(0)
    UI:setDirty('all', 'full'); UI:forceRePaint()

    -- An opaque picture in portrait is still KOReader's own sleep screen.
    sleepTap()
    UI:forceRePaint()
    local ptop = UI:getTopmostVisibleWidget()
    check('portrait: an opaque picture is KOReader sleep screen', lock.visual_kind == 'screensaver'
        and ptop and ptop.name == 'ScreenSaver', tostring(lock.visual_kind) .. ' ' .. tostring(ptop and ptop.name))
    tap('Menu')
    UI:forceRePaint()
    check('portrait: wake closes it', not lock.locked and not Device.screen_saver_mode)

    -- 2. No KOReader picture: the firmware's lock picture over the page.
    G_reader_settings:saveSetting('screensaver_type', 'disable')
    G_reader_settings:makeFalse('screensaver_show_message')
    local kx, ky, bx, by = 600, 900, 150, 150
    local page_key = gray(kx, ky)
    sleepTap()
    UI:forceRePaint()
    check('firmware picture shown', lock.locked and lock.visual_kind == 'firmware', tostring(lock.visual_kind))
    check('its black block is drawn', gray(bx, by) < 16, tostring(gray(bx, by)))
    check('#808040 is transparent: the page shows', gray(kx, ky) == page_key, gray(kx, ky) .. ' vs ' .. page_key)
    check('log names the firmware picture', (logged('LOCAL LOCK') or ''):find('screen: firmware', 1, true),
        logged('LOCAL LOCK'))
    Screen:shot(shots .. '/firmware.png')
    tap('Menu')
    UI:forceRePaint()
    check('wake removes the firmware picture', not lock.locked and UI:getTopmostVisibleWidget() == prior)
    check('the page is back where the block was', gray(bx, by) > 16, tostring(gray(bx, by)))

    -- 3. Neither: KOReader's own message.
    os.remove(fw .. '/taskmgr_lock_background.bmp')
    G_reader_settings:makeTrue('screensaver_show_message')
    sleepTap()
    UI:forceRePaint()
    top = UI:getTopmostVisibleWidget()
    check("KOReader's Sleeping message", lock.locked and lock.visual_kind == 'koreader' and top and top.name == 'ScreenSaver',
        tostring(lock.visual_kind))
    check('log names the KOReader message', (logged('LOCAL LOCK') or ''):find('screen: KOReader message', 1, true),
        logged('LOCAL LOCK'))
    Screen:shot(shots .. '/message.png')
    tap('Menu')
    check('wake closes the message', not lock.locked and UI:getTopmostVisibleWidget() == prior)
    finish()
end)
