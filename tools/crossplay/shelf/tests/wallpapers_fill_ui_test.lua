-- Wallpapers fill the screen (CrossPlay 0.4.2; Asir, Dec 14: "Wallpapers should fit the screen properly").
-- Sets up a Verta as 0.4.1 left it: the built-ins made at the old default size ("sharp": white side margins),
-- two of them chosen for the sleep screen, the app's store from before (no fit_rev), the sleep settings without
-- crop-to-fit. Opening the app must make the built-ins again to fill the screen, refresh the chosen copies the
-- sleep screen reads, and turn crop-to-fit on while remembering it for "Stop using wallpapers". Offline: the
-- pack is 21 synthetic solid-black 480x800 pictures, so any white margin shows at the screen's edge.
--   KO_DISPLAY=:118 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/wallpapers_fill_ui_test.lua <shots> 240
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/wallpapers/core")
local Convert = require("shelf/items/wallpapers/convert")
local Sleep = require("shelf/items/wallpapers/sleep")
local Store = require("shelf/lib/store")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")

-- Inside this run's own KOReader home: runs side by side never share a folder.
local ROOT = require("datastorage"):getDataDir() .. "/wp-fill-" .. os.time()
os.execute("mkdir -p '" .. ROOT .. "'")
local Wallpapers = require("shelf/items/wallpapers/screen")
Wallpapers.TEST_ROOT = ROOT
local PATHS = Sleep.paths(ROOT)
local env = { root = ROOT, settings = G_reader_settings, lfs = lfs }
local CROP = "screensaver_images_crop_to_fit"

local lines = {}
local logger = require("logger")
local orig_info = logger.info
logger.info = function(...)
    local o = {}
    for i = 1, select("#", ...) do o[i] = tostring(select(i, ...)) end
    lines[#lines + 1] = table.concat(o, " ")
    return orig_info(...)
end
local function logged(pat)
    for i = #lines, 1, -1 do if lines[i]:find(pat, 1, true) then return lines[i] end end
    return nil
end

local function u16(n) return string.char(n % 256, math.floor(n / 256) % 256) end
local function u32(n) return u16(n % 65536) .. u16(math.floor(n / 65536)) end
--- A 480x800 1-bit bottom-up BMP, all black (every bit 0, palette entry 0 black): 48062 bytes, as in the pack.
local function blackBmp()
    local rowbytes = 60
    local header = "BM" .. u32(62 + rowbytes * 800) .. u32(0) .. u32(62)
        .. u32(40) .. u32(480) .. u32(800) .. u16(1) .. u16(1) .. u32(0) .. u32(rowbytes * 800)
        .. u32(2835) .. u32(2835) .. u32(2) .. u32(2)
        .. string.char(0, 0, 0, 0, 255, 255, 255, 0)
    return header .. string.rep("\0", rowbytes * 800)
end
local function readFile(p) local f = io.open(p, "rb") local d = f and f:read("*a") if f then f:close() end return d end
local function px(name, x, y)
    local img = Convert.loadPng(PATHS.library .. "/" .. name)
    return img and img.buf[y * img.w + x], img
end

-- The Verta as 0.4.1 left it.
assert(Sleep.mkdirs(env, PATHS.library, PATHS.pack, PATHS.sleep))
do
    local bmp = blackBmp()
    assert(#bmp == Core.IMAGE_BYTES, "synthetic picture is " .. #bmp .. " bytes")
    local f = assert(io.open(PATHS.pack_file, "wb"))
    for _i = 1, Core.BUILTIN_COUNT do f:write(bmp) end
    f:close()
    local src = assert(Convert.fromBmp(bmp))
    local W, H = require("device").screen:getWidth(), require("device").screen:getHeight()
    if W > H then W, H = H, W end
    local sharp = Convert.compose(src, W, H, "sharp")
    for i = 1, Core.BUILTIN_COUNT do assert(Convert.savePng(sharp, PATHS.library .. "/" .. Core.builtInStem(i) .. ".png")) end
end
G_reader_settings:saveSetting("screensaver_type", "cover")
G_reader_settings:saveSetting("screensaver_show_message", true)
G_reader_settings:delSetting("screensaver_dir")
G_reader_settings:delSetting(CROP)
assert(Sleep.commit(env, PATHS, { "bulge.png", "checker.png" }))
local _choice, prev = Sleep.applySettings(env, PATHS, 2, nil)
-- 0.4.1 did not know the crop key: not set, not remembered.
G_reader_settings:delSetting(CROP)
local unset = {}
for _i, k in ipairs(prev.unset) do if k ~= CROP then unset[#unset + 1] = k end end
prev.unset = unset
Store.clear("wallpapers")
Store.save("wallpapers", { size_mode = "sharp", prev = prev })

local real_compose = Convert.compose
local S
local started_fetch = false
local function reopen()
    if S then UIManager:close(S) end
    lines = {}
    S = H.open("wallpapers")
end

H.run({
    { 0.5, function()
        H.check("before: a built-in has the old white side margin", px("checker.png", 0, 700) == 255 and px("checker.png", 100, 700) == 0)
        H.check("before: the chosen copy is the old one", readFile(PATHS.sleep .. "/checker.png") == readFile(PATHS.library .. "/checker.png"))
        H.check("before: crop-to-fit not set", G_reader_settings:readSetting(CROP) == nil)
        reopen()
        H.check("screen opened", S and S.item_id == "wallpapers")
        H.check("the default is now Fill the screen", S.size_mode == "fill", S.size_mode)
        H.check("the old pictures are known to be sharp", S.made_mode == "sharp", S.made_mode)
        H.check("crop-to-fit turned on when the app opens", G_reader_settings:readSetting(CROP) == true)
    end },
    { 0.5, function()
        if S.fetch then started_fetch = true end
        if not started_fetch and not logged("making them again") then return "wait" end
        H.check("the built-ins are made again by themselves", started_fetch or S.fetch ~= nil,
            logged("making them again"))
    end },
    -- The harness waits 60 x 0.5 s per step; making 21 full-size pictures can take longer on a loaded machine,
    -- so the wait spans three steps (90 s).
    { 0.5, function() if S.fetch then started_fetch = true return "wait" end end },
    { 0.5, function() if S.fetch then return "wait" end end },
    { 0.5, function()
        if S.fetch then return "wait" end
        H.check("... and it finished", S.fetch == nil and S.view == "grid", S.view)
        H.check("log names the change", logged("built-ins were made sharp, set to fill") ~= nil)
        local v0, img = px("checker.png", 0, 700)
        H.check("a pattern now reaches both edges (no white margin)", img and img.w == 1072 and img.h == 1448
            and v0 == 0 and px("checker.png", 1071, 700) == 0 and px("checker.png", 536, 0) == 0
            and px("checker.png", 536, 1447) == 0, tostring(v0) .. " " .. tostring(px("checker.png", 1071, 700)))
        H.check("dragonflies stays whole: a side margin of about 91", px("dragonflies.png", 85, 700) == 255
            and px("dragonflies.png", 97, 700) == 0, px("dragonflies.png", 85, 700) .. " " .. px("dragonflies.png", 97, 700))
        H.check("Adam and Eve keeps heads to feet: a margin of about 36", px("durer-eden.png", 30, 700) == 255
            and px("durer-eden.png", 42, 700) == 0)
        H.check("sunburst fills (its crop comes from the rays)", px("sunburst.png", 0, 700) == 0 and px("sunburst.png", 1071, 700) == 0)
        H.check("the chosen copies the sleep screen reads were refreshed",
            readFile(PATHS.sleep .. "/checker.png") == readFile(PATHS.library .. "/checker.png")
            and readFile(PATHS.sleep .. "/bulge.png") == readFile(PATHS.library .. "/bulge.png"))
        H.check("... and logged", logged("refreshed 2 chosen picture(s)") ~= nil, logged("refreshed"))
        local saved = Store.load("wallpapers") or {}
        H.check("the store records fill, made at fill", saved.fit_rev == 1 and saved.size_mode == "fill" and saved.made_mode == "fill",
            tostring(saved.fit_rev) .. " " .. tostring(saved.size_mode) .. " " .. tostring(saved.made_mode))
        local knows = false
        for _i, k in ipairs((saved.prev or {}).unset or {}) do if k == CROP then knows = true end end
        H.check("crop-to-fit remembered as unset for Stop using wallpapers", knows)
        local first = S:getMenuItems()[1]
        H.check("the menu offers Fill the screen first, ticked", first and first.text:find("Picture size: Fill the screen", 1, true) == 1
            and first.text:find("\u{2713}", 1, true) ~= nil, first and first.text)
        H.shot("wp-fill-grid")
    end },
    { 0.3, function()
        reopen()
        started_fetch = false
    end },
    { 1.2, function()
        H.check("opened again: nothing is made again", S.fetch == nil and not logged("making them again"), S.view)
        -- The flows below (Redo them, Later) check what is made and when, not the pixels (checked above and in
        -- wallpapers_core_test): a stand-in compose makes each picture in no time, white for smooth, black for fill.
        Convert.compose = function(_src, W, H, mode) return Convert.new(W, H, mode == "fill" and 0 or 255) end
        -- Picked by hand: Smooth, answered "Redo them".
        S:setSizeMode("smooth")
        H.check("Smooth asks to make the built-ins again", H.press("Redo them") ~= false)
    end },
    { 0.5, function()
        if S.fetch then return "wait" end
        H.check("redo: Smooth leaves its white margin", px("checker.png", 0, 700) == 255 and S.made_mode == "smooth",
            tostring(px("checker.png", 0, 700)) .. " " .. tostring(S.made_mode))
        H.check("redo: the chosen copies follow", readFile(PATHS.sleep .. "/checker.png") == readFile(PATHS.library .. "/checker.png"))
        -- Back to Fill, answered "Later": made again the next time the app opens.
        S:setSizeMode("fill")
        H.check("Fill asks too; answered Later", H.press("Later") ~= false)
    end },
    { 0.5, function()
        H.check("Later: nothing made now", S.fetch == nil and px("checker.png", 0, 700) == 255)
        reopen()
    end },
    { 0.5, function()
        if S.fetch then return "wait" end
        if px("checker.png", 0, 700) ~= 0 and not logged("making them again") then return "wait" end
        H.check("Later: made again on the next opening", px("checker.png", 0, 700) == 0 and S.made_mode == "fill",
            tostring(px("checker.png", 0, 700)) .. " " .. tostring(S.made_mode))
        H.check("... and the chosen copies follow", readFile(PATHS.sleep .. "/checker.png") == readFile(PATHS.library .. "/checker.png"))
        -- Stop using wallpapers: the earlier settings come back, crop-to-fit unset again.
        S:commitSelection({})
        H.check("stop using: the earlier sleep screen is back", G_reader_settings:readSetting("screensaver_type") == "cover")
        H.check("stop using: crop-to-fit unset again", G_reader_settings:readSetting(CROP) == nil, tostring(G_reader_settings:readSetting(CROP)))
    end },
    { 0.3, function()
        -- A store from before where Smooth was picked by hand: kept, nothing made again. (Closing a screen
        -- saves its own state, so it is closed before the store is written.)
        UIManager:close(S)
        S = nil
        Store.save("wallpapers", { size_mode = "smooth" })
        reopen()
    end },
    { 1.2, function()
        H.check("a Smooth picked by hand is kept", S.size_mode == "smooth" and S.made_mode == "smooth", S.size_mode)
        H.check("... and nothing is made again", S.fetch == nil and not logged("making them again"))
        UIManager:close(S)
        Convert.compose = real_compose
        logger.info = orig_info
        os.execute("rm -rf '" .. ROOT .. "'")
    end },
})
