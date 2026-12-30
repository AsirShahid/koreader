-- Direct boot: a Wallpapers picture with see-through areas is drawn over the page, like PocketBook
-- drew the Pokemon pack: transparent PNG pixels, or the firmware's key colour #808040, show the page.
-- The picture stays upright in the orientation the reader is held in (never turned), as large as its art
-- allows without cutting it (Lock.artPlacement), and the page comes back untouched on wake. An opaque picture
-- goes through KOReader's sleep screen in portrait; in landscape the lock draws it itself, filling the screen
-- upright (KOReader's sleep screen would turn the device to portrait and leave the picture on its side).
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
-- The Verta's screen is gray (the emulator's is colour): it gets the gray files of the supplied set.
Device.hasColorScreen = function() return false end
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
    local VertaLock = require('verta_lock')

    -- The placement rule on its own (Lock.artPlacement), with art counts per line.
    local function counts(L, across, spans)
        local c = {}
        for i = 1, L do c[i] = 0 end
        for _i, sp in ipairs(spans) do for i = sp[1] + 1, sp[2] + 1 do c[i] = math.floor(across * sp[3]) end end
        return c
    end
    do
        local s, axis, first, n = VertaLock.artPlacement(1072, 1448, 1448, 1072, counts(1448, 1072, { { 600, 1440, 0.5 } }))
        check('rule: art under a clear top grows to its height, trimmed on rows', axis == 'rows'
            and math.abs(s - 1072 / 841) < 1e-6 and first <= 600 and first + n >= 1441,
            string.format('%.4f %s %s %s', s, tostring(axis), tostring(first), tostring(n)))
        s, axis, first, n = VertaLock.artPlacement(1072, 1448, 1448, 1072, counts(1448, 1072, { { 642, 1418, 0.6 } }))
        check('rule: art that fits at full width fills the width, resting low', math.abs(s - 1448 / 1072) < 1e-6
            and first == 642 and first + n >= 1419, string.format('%.4f %s+%s', s, first, n))
        s, axis, first, n = VertaLock.artPlacement(1072, 1448, 1448, 1072,
            counts(1448, 1072, { { 0, 100, 0.4 }, { 400, 1447, 0.9 } }))
        check('rule: a small separate piece is trimmed, the scene kept whole', math.abs(s - 1072 / 1048) < 1e-6
            and first == 400 and first + n == 1448, string.format('%.4f %s+%s', s, first, n))
        s, axis, first, n = VertaLock.artPlacement(1072, 1448, 1448, 1072,
            counts(1448, 1072, { { 100, 400, 0.8 }, { 900, 1447, 0.6 } }))
        check('rule: two big pieces are both kept', math.abs(s - 1072 / 1348) < 1e-6 and first <= 100 and first + n >= 1448,
            string.format('%.4f %s+%s', s, first, n))
        s, axis, first, n = VertaLock.artPlacement(1448, 1072, 1072, 1448, counts(1448, 1072, { { 400, 1000, 0.5 } }))
        check('rule: a landscape picture on a portrait screen is trimmed on columns, centred', axis == 'cols'
            and math.abs(s - 1448 / 1072) < 1e-6 and first <= 400 and first + n >= 1001
            and math.abs(first - (1448 - n) / 2) <= 1, string.format('%.4f %s %s+%s', s, tostring(axis), first, n))
        s, axis = VertaLock.artPlacement(1072, 1448, 1448, 1072, counts(1448, 1072, {}))
        check('rule: no art at all: fitted as before', axis == nil and math.abs(s - 1072 / 1448) < 1e-6)
        s, axis = VertaLock.artPlacement(1072, 1448, 1072, 1448, nil)
        check('rule: a picture the size of the screen is drawn 1:1', axis == nil and s == 1)
    end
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

    -- 2. Landscape page: not turned to portrait. The picture grows until its art just fits and rests on the
    -- bottom: Bulbasaur (art under a clear top) spans the whole width (Asir, Dec 14: "Wallpapers should fit the
    -- screen properly ... fine portrait and bad landscape").
    Screen:setRotationMode(1)
    UI:setDirty('all', 'full'); UI:forceRePaint()
    local W, H = Screen:getWidth(), Screen:getHeight()
    local side = gray(40, math.floor(H / 2))
    sleepTap()
    check('landscape: see-through, rotation kept', lock.visual_kind == 'seethrough' and Screen:getRotationMode() == 1,
        tostring(lock.visual_kind) .. ' rotation ' .. Screen:getRotationMode())
    local P = VertaLock.last_place or {}
    check('landscape: Bulbasaur spans the whole width (1448x1072)', P.w == W and P.h == H and P.axis == 'rows',
        string.format('%sx%s axis %s', tostring(P.w), tostring(P.h), tostring(P.axis)))
    check('... the log gives the size', (logged('LOCAL LOCK: POWER') or ''):find(W .. 'x' .. H, 1, true) ~= nil, logged('LOCAL LOCK: POWER'))
    -- Every ink pixel of the art lands on screen: the art's top row and bottom row are inside the window.
    local art_top, art_bottom
    do
        local RI = require('ui/renderimage')
        local b = RI:renderImageFile(poke, false)
        for y = 0, b:getHeight() - 1 do
            for x = 0, b:getWidth() - 1, 3 do
                if b:getPixel(x, y):getColorRGB32().alpha >= 128 then
                    art_top = art_top or y
                    art_bottom = y
                    break
                end
            end
        end
        b:free()
    end
    check('... all of the art is on screen', P.first and art_top >= P.first and art_bottom < P.first + P.n,
        string.format('art rows %s-%s, shown %s-%s', tostring(art_top), tostring(art_bottom), tostring(P.first),
            tostring(P.first and P.first + P.n)))
    -- The source's ink point, mapped: drawn dark. A clear point inside the window, mapped: the page.
    local function at(sx, sy) return math.floor((W - P.w) / 2 + sx * P.s), math.floor((sy - P.first) * P.s) end
    local ix, iy = at(ink_pt[1], ink_pt[2])
    if ink_pt[2] >= P.first then
        check('landscape: the Pokemon is drawn where its art maps', gray(ix, iy) < 60, ix .. ',' .. iy .. ' ' .. gray(ix, iy))
    end
    local cx, cy = at(1040, P.first + 20)
    check('landscape: the page shows through the clear part', gray(cx, cy) == side, cx .. ',' .. cy .. ' ' .. gray(cx, cy) .. ' vs ' .. side)
    Screen:shot(shots .. '/landscape.png')
    wake()
    check('landscape: wake keeps landscape', not lock.locked and Screen:getRotationMode() == 1)

    -- Snorlax, now a see-through cutout resting on the bottom (its old painted meadow made it the one picture
    -- that still looked opaque): in landscape it grows to the full height with its whole art on screen, the
    -- page either side.
    assert(Sleep.copyFile(Ship.dir() .. '/Pokemon 4 Snorlax.png', paths.library .. '/snorlax.png'))
    choose('snorlax.png')
    Screen:setRotationMode(1)
    UI:setDirty('all', 'full'); UI:forceRePaint()
    sleepTap()
    P = VertaLock.last_place or {}
    check('landscape Snorlax: see-through', lock.visual_kind == 'seethrough', tostring(lock.visual_kind))
    check('landscape Snorlax: full height, as wide as its art allows (1360)', P.w and math.abs(P.w - 1360) <= 3 and P.h == H,
        string.format('%sx%s', tostring(P.w), tostring(P.h)))
    check('... its whole art (rows 603-1447) is on screen', P.first == 603 and P.first + P.n == 1448,
        string.format('rows %s-%s', tostring(P.first), tostring(P.first and P.first + P.n)))
    check('... the page shows beside it', gray(20, math.floor(H / 2)) == side and gray(W - 20, math.floor(H / 2)) == side)
    Screen:shot(shots .. '/landscape-snorlax.png')
    wake()
    Screen:setRotationMode(0)
    UI:setDirty('all', 'full'); UI:forceRePaint()
    sleepTap()
    P = VertaLock.last_place or {}
    check('portrait Snorlax: unchanged, the whole screen', P.w == 1072 and P.h == 1448 and P.axis == nil,
        string.format('%sx%s %s', tostring(P.w), tostring(P.h), tostring(P.axis)))
    wake()
    -- The framed print, opaque until Dec 15: now ink on clear paper, so in landscape it is upright with the
    -- page showing in its paper (it used to fall back to KOReader's sleep screen and lie on its side).
    assert(Sleep.copyFile(Ship.dir() .. '/Pokemon 14 Charizard vs Blastoise.png', paths.library .. '/charizard.png'))
    choose('charizard.png')
    Screen:setRotationMode(1)
    UI:setDirty('all', 'full'); UI:forceRePaint()
    sleepTap()
    P = VertaLock.last_place or {}
    check('landscape Charizard: see-through, rotation kept', lock.visual_kind == 'seethrough' and Screen:getRotationMode() == 1,
        tostring(lock.visual_kind) .. ' rotation ' .. Screen:getRotationMode())
    check('landscape Charizard: the whole print, 803 wide of 1448', P.w and math.abs(P.w - 803) <= 3 and P.h == H,
        string.format('%sx%s', tostring(P.w), tostring(P.h)))
    check('... the page shows beside it', gray(40, math.floor(H / 2)) == side and gray(W - 40, math.floor(H / 2)) == side)
    Screen:shot(shots .. '/landscape-charizard.png')
    wake()
    Screen:setRotationMode(0)
    UI:setDirty('all', 'full'); UI:forceRePaint()
    choose('bulbasaur.png')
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

    -- 5. An opaque picture in landscape: drawn by the lock itself, upright, filling the screen. KOReader's own
    -- sleep screen turns the screen to portrait first, which left the picture on its side (Asir, Dec 15: the
    -- framed print in landscape).
    Screen:setRotationMode(1)
    UI:setDirty('all', 'full'); UI:forceRePaint()
    sleepTap()
    top = UI:getTopmostVisibleWidget()
    check('opaque in landscape: drawn by the lock, rotation kept', lock.visual_kind == 'filled'
        and Screen:getRotationMode() == 1 and top ~= nil and top.name ~= 'ScreenSaver',
        tostring(lock.visual_kind) .. ' ' .. tostring(top and top.name))
    local LW, LH = Screen:getWidth(), Screen:getHeight()
    check('... filling the screen upright: dark on the left, light on the right (not turned)',
        gray(math.floor(LW / 4), math.floor(LH / 2)) < 80 and gray(math.floor(3 * LW / 4), math.floor(LH / 2)) > 170,
        gray(math.floor(LW / 4), math.floor(LH / 2)) .. ' ' .. gray(math.floor(3 * LW / 4), math.floor(LH / 2)))
    Screen:shot(shots .. '/landscape-opaque.png')
    wake()
    Screen:setRotationMode(0)

    -- 6. Landscape copies (.sleep-wide): the shipped landscape file is drawn as it is (1448x1072, 1:1), and a
    -- supplied picture made for portrait only (listed in .wide/.portrait-only) has no landscape copy, so the
    -- page is left alone while the reader holds the Verta in landscape.
    assert(Sleep.mkdirs(env, paths.wide))
    local wide_path = Ship.dir() .. '/wide/Pokemon 1 Bulbasaur.png'
    assert(Sleep.copyFile(wide_path, paths.wide .. '/bulbasaur.png'))
    choose('bulbasaur.png')
    -- a clear point and an ink point of the landscape file itself, as the lock will draw it 1:1
    local wsrc = RenderImage:renderImageFile(wide_path, false)
    local inkw, clearw
    for y = 0, wsrc:getHeight() - 1, 5 do
        for x = 0, wsrc:getWidth() - 1, 5 do
            local c = wsrc:getPixel(x, y):getColorRGB32()
            if not inkw and c.alpha == 255 and c.r < 40 then inkw = { x, y } end
            if not clearw and c.alpha == 0 then clearw = { x, y } end
        end
    end
    wsrc:free()
    Screen:setRotationMode(1)
    UI:setDirty('all', 'full'); UI:forceRePaint()
    local page_before = gray(math.floor(Screen:getWidth() / 2), math.floor(Screen:getHeight() / 2))
    sleepTap()
    P = VertaLock.last_place or {}
    check('landscape uses the wide file as it is (1448x1072, 1:1)', lock.visual_kind == 'seethrough'
        and P.w == W and P.h == H, string.format('%sx%s %s', tostring(P.w), tostring(P.h), tostring(lock.visual_kind)))
    check('... and the landscape art, not the portrait, is drawn: page in the clear part, ink where the file has it',
        inkw and clearw and gray(inkw[1], inkw[2]) < 90 and gray(clearw[1], clearw[2]) == page_before,
        tostring(inkw and gray(inkw[1], inkw[2])) .. ' ink, ' .. tostring(clearw and gray(clearw[1], clearw[2]))
            .. ' vs ' .. page_before)
    Screen:shot(shots .. '/landscape-wide-file.png')
    wake()
    -- The actual selected files, on both landscape rotations, through the lock and the renderer.
    Ship.install(env, paths)
    for _, item in ipairs({ {'Pokemon 3 Abra.png', 'abra'}, {'Pokemon 13 Pikachu.png', 'pikachu'}, {'Peeking Cat.png', 'cat'} }) do
        choose(item[1])
        for _, rot in ipairs({3, 1}) do
            Screen:setRotationMode(rot)
            UI:setDirty('all', 'full'); UI:forceRePaint()
            sleepTap()
            local used = logged('LOCAL LOCK: POWER') or ''
            check('landscape ' .. rot .. ': ' .. item[2] .. ' uses selected wide file at 1:1',
                lock.visual_kind == 'seethrough' and used:find('/.sleep-wide/' .. item[1], 1, true)
                and VertaLock.last_place.s == 1 and Screen:getRotationMode() == rot, used)
            Screen:shot(shots .. '/' .. item[2] .. '-' .. rot .. '.png')
            wake()
        end
    end
    -- portrait-only supplied picture: no copy in .sleep-wide, the page stays as it is
    local pf = io.open(paths.wide .. '/.portrait-only', 'w')
    pf:write('charizard.png\n')
    pf:close()
    choose('charizard.png')
    UI:setDirty('all', 'full'); UI:forceRePaint()
    local page_gray = gray(40, 40)
    sleepTap()
    check('portrait-only in landscape: the page is left alone', lock.locked and lock.visual_kind == 'kept'
        and Screen:getRotationMode() == 1, tostring(lock.visual_kind))
    check('... nothing drawn over it', gray(40, 40) == page_gray and gray(math.floor(W / 2), math.floor(H / 2)) == page_gray,
        gray(40, 40) .. ' vs ' .. page_gray)
    check('... and the log says why', (logged('LOCAL LOCK: POWER') or ''):find('no landscape copy', 1, true) ~= nil,
        logged('LOCAL LOCK: POWER'))
    wake()
    os.remove(paths.wide .. '/.portrait-only')
    Screen:setRotationMode(0)
    finish()
end)
