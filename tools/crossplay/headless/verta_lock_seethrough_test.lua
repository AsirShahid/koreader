-- Direct boot: a Wallpapers picture with see-through areas is drawn over the page, like PocketBook
-- drew the Pokemon pack: transparent PNG pixels, or the firmware's key colour #808040, show the page.
-- The picture stays upright in the orientation the reader is held in (fitted, never turned), and the
-- page comes back untouched on wake. An opaque picture still goes through KOReader's sleep screen.
-- Kinda's time/date/quote overlay is off by default on the Verta (only while never set).
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/verta_lock_seethrough_test.lua SHOTS 90
local Device = require('device')
local UI = require('ui/uimanager')
local Key = require('device/key')
local Event = require('ui/event')
local ffi = require('ffi')
local lfs = require('libs/libkoreader-lfs')
local Png = require('ffi/png')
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
    io.stderr:write(failed == 0 and 'VERTA SEETHROUGH PASS\n' or ('VERTA SEETHROUGH FAIL ' .. failed .. '\n'))
    UI:quit()
end
local function tap(k)
    UI:handleInputEvent(Event:new('KeyPress', Key:new(k, {})))
    UI:handleInputEvent(Event:new('KeyRelease', Key:new(k, {})))
end
local function sleepTap()
    Core.sleep_guard_until = 0
    tap('Menu')
    UI:forceRePaint()
end
local function wake()
    tap('Menu')
    UI:forceRePaint()
end
local function gray(x, y) return Screen.bb:getPixel(x, y):getColor8().a end
local shots = os.getenv('KO_SHOTS')
local home = os.getenv('KO_HOME')

-- PNG fixtures: n = 1 (gray, opaque) or 3 (RGB). fill(x, y) returns a gray value or r, g, b.
local function writePng(path, w, h, n, fill)
    local buf = ffi.new('uint8_t[?]', w * h * n)
    for y = 0, h - 1 do
        for x = 0, w - 1 do
            local v = { fill(x, y) }
            for k = 1, n do buf[(y * w + x) * n + k - 1] = v[k] end
        end
    end
    assert(Png.encodeToFile(path, buf, w, h, n))
end

UI:scheduleIn(1.5, function()
    -- Startup notices time out by themselves; the page must be the window under the lock.
    local InfoMessage = require('ui/widget/infomessage')
    for i = #UI._window_stack, 1, -1 do
        local e = UI._window_stack[i]
        if e and getmetatable(e.widget) == InfoMessage then UI:close(e.widget) end
    end
    local light = 26
    Device.model = 'PB635'
    Device.getPowerDevice = function()
        return { frontlightIntensity = function() return light end, setIntensityHW = function(_, v) light = v end }
    end
    Device.suspend = function() end
    plugin.conf.power_sleeps = true

    -- Kinda's lock-screen overlay: off once on the Verta, a choice already made is kept.
    local KindaFix = require('crossplay_kinda')
    G_reader_settings:saveSetting('kinda', { navbar = false })
    check('Kinda overlay default written on the Verta', KindaFix.installLockScreenDefault({ model = 'PB635' }) == true)
    check('... lock_screen is false, other Kinda settings kept',
        G_reader_settings:readSetting('kinda').lock_screen == false and G_reader_settings:readSetting('kinda').navbar == false)
    G_reader_settings:saveSetting('kinda', { lock_screen = true })
    KindaFix.installLockScreenDefault({ model = 'PB635' })
    check('a Kinda overlay turned on by hand stays on', G_reader_settings:readSetting('kinda').lock_screen == true)
    G_reader_settings:saveSetting('kinda', {})
    check('other readers are left alone', KindaFix.installLockScreenDefault({ model = 'KindlePW5' }) == false
        and G_reader_settings:readSetting('kinda').lock_screen == nil)

    local getenv = os.getenv
    os.getenv = function(k) if k == 'CROSSPLAY_BOOT' then return '1' end; return getenv(k) end
    Core.installSleepAction(Device)
    os.getenv = getenv
    local lock = Core.verta_lock
    check('direct-boot lock installed', lock ~= nil)
    if not lock then return finish() end
    lock.firmware_dirs = { home .. '/nofw' }

    local Widget = require('ui/widget/widget')
    local Geom = require('ui/geometry')
    local BB = require('ffi/blitbuffer')
    local Page = Widget:extend{ name = 'test_page', covers_fullscreen = true }
    function Page:paintTo(bb, x, y)
        self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
        bb:paintRect(x, y, self.dimen.w, self.dimen.h, BB.Color8(0x88))
    end
    UI:show(Page:new{})

    local Sleep = require('shelf/items/wallpapers/sleep')
    local Ship = require('shelf/items/wallpapers/ship')
    local root = home .. '/card'
    local env = { root = root, settings = G_reader_settings, lfs = lfs }
    local paths = Sleep.paths(root)
    assert(Sleep.mkdirs(env, paths.library))
    local function choose(name)
        assert(Sleep.commit(env, paths, { name }))
        Sleep.applySettings(env, paths, 1, nil)
    end

    -- Where Bulbasaur is clear and where it is ink, read from the shipped file itself.
    local poke = Ship.dir() .. '/Pokemon 1 Bulbasaur.png'
    assert(Sleep.copyFile(poke, paths.library .. '/bulbasaur.png'))
    local RenderImage = require('ui/renderimage')
    local src = RenderImage:renderImageFile(poke, false)
    local clear_pt, ink_pt
    for y = 0, src:getHeight() - 1, 7 do
        for x = 0, src:getWidth() - 1, 7 do
            local c = src:getPixel(x, y):getColorRGB32()
            if not clear_pt and c.alpha == 0 and x > 200 and y > 200 then clear_pt = { x, y } end
            if not ink_pt and c.alpha == 255 and c.r < 40 then ink_pt = { x, y } end
        end
    end
    src:free()
    check('fixture has clear and ink pixels', clear_pt and ink_pt)

    -- 1. Portrait page, the Pokemon chosen in the Wallpapers app.
    choose('bulbasaur.png')
    Screen:setRotationMode(0)
    UI:setDirty('all', 'full'); UI:forceRePaint()
    local page_clear, page_ink = gray(clear_pt[1], clear_pt[2]), gray(ink_pt[1], ink_pt[2])
    check('the page under the lock is mid grey', page_clear == 0x88 and page_ink == 0x88, page_clear .. ' ' .. page_ink)
    sleepTap()
    check('see-through picture drawn by the lock', lock.locked and lock.visual_kind == 'seethrough', tostring(lock.visual_kind))
    check('clear areas show the page', gray(clear_pt[1], clear_pt[2]) == page_clear,
        gray(clear_pt[1], clear_pt[2]) .. ' vs ' .. page_clear)
    check('the Pokemon is drawn', gray(ink_pt[1], ink_pt[2]) < 60, tostring(gray(ink_pt[1], ink_pt[2])))
    check('log says see-through and names the file', (logged('LOCAL LOCK: POWER') or ''):find('see-through', 1, true)
        and (logged('LOCAL LOCK: POWER') or ''):find('bulbasaur.png', 1, true), logged('LOCAL LOCK: POWER'))
    check('KOReader is not in screensaver mode (nothing to undo)', not Device.screen_saver_mode)
    Screen:shot(shots .. '/portrait.png')
    tap('LPgFwd')
    check('page keys still ignored', lock.locked)
    wake()
    check('wake removes it and the page is back', not lock.locked and gray(ink_pt[1], ink_pt[2]) == page_ink,
        gray(ink_pt[1], ink_pt[2]) .. ' vs ' .. page_ink)

    -- 2. Landscape page: not turned to portrait; the picture fits upright, the page shows around it.
    Screen:setRotationMode(1)
    UI:setDirty('all', 'full'); UI:forceRePaint()
    local W, H = Screen:getWidth(), Screen:getHeight()
    local side = gray(40, math.floor(H / 2))
    sleepTap()
    check('landscape: see-through, rotation kept', lock.visual_kind == 'seethrough' and Screen:getRotationMode() == 1,
        tostring(lock.visual_kind) .. ' rotation ' .. Screen:getRotationMode())
    check('landscape: the page shows beside the fitted picture', gray(40, math.floor(H / 2)) == side,
        gray(40, math.floor(H / 2)) .. ' vs ' .. side .. ' canvas alpha ' .. tostring(lock.overlay and lock.overlay[1].image:getPixel(40, math.floor(H / 2)):getColorRGB32().alpha))
    local dark = 0
    for x = math.floor(W * 0.3), math.floor(W * 0.7), 8 do
        for y = 0, H - 1, 8 do if gray(x, y) < 40 then dark = dark + 1 end end
    end
    check('landscape: the Pokemon is drawn in the middle', dark > 50, tostring(dark))
    Screen:shot(shots .. '/landscape.png')
    wake()
    check('landscape: wake keeps landscape', not lock.locked and Screen:getRotationMode() == 1)
    Screen:setRotationMode(0)
    UI:setDirty('all', 'full'); UI:forceRePaint()

    -- 3. A picture like the firmware packs: #808040 background, black block.
    writePng(paths.library .. '/keyed.png', 1072, 1448, 3, function(x, y)
        if x >= 100 and x < 300 and y >= 100 and y < 300 then return 0, 0, 0 end
        return 0x80, 0x80, 0x40
    end)
    choose('keyed.png')
    local page_key = gray(600, 900)
    sleepTap()
    check('#808040 picture: see-through', lock.visual_kind == 'seethrough', tostring(lock.visual_kind))
    check('#808040 shows the page', gray(600, 900) == page_key, gray(600, 900) .. ' vs ' .. page_key)
    check('its block is drawn', gray(150, 150) < 16, tostring(gray(150, 150)))
    wake()

    -- 4. An ordinary opaque picture still goes through KOReader's sleep screen.
    writePng(paths.library .. '/opaque.png', 1072, 1448, 1, function(x, y) return (x < 536) and 40 or 200 end)
    choose('opaque.png')
    sleepTap()
    local top = UI:getTopmostVisibleWidget()
    check('opaque picture: KOReader sleep screen', lock.visual_kind == 'screensaver' and top and top.name == 'ScreenSaver',
        tostring(lock.visual_kind))
    wake()
    check('opaque picture: wake closes it', not lock.locked and not Device.screen_saver_mode)
    finish()
end)
