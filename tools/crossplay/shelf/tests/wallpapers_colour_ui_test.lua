-- The supplied set in colour and colour thumbnails: a colour Kobo that holds the gray set from an earlier CrossPlay
-- (the library, the landscape copies, the chosen copies) is changed over at the next start, without touching the
-- reader's own pictures or bringing back a deleted one; a gray screen (the Verta) keeps the gray files byte for
-- byte; the grid's thumbnails are colour on a colour screen and gray as before on a gray one.
--   KO_SCREEN_W=1264 KO_SCREEN_H=1680 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/wallpapers_colour_ui_test.lua <shots dir> 200
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/wallpapers/core")
local Ship = require("shelf/items/wallpapers/ship")
local Sleep = require("shelf/items/wallpapers/sleep")
local Store = require("shelf/lib/store")
local Device = require("device")
local lfs = require("libs/libkoreader-lfs")
local ffi = require("ffi")
local Png = require("ffi/png")
local Screen = Device.screen

local ROOT = (os.getenv("TMPDIR") or "/tmp") .. "/wp-colour-" .. os.time()
os.execute("mkdir -p '" .. ROOT .. "'")
local Wallpapers = require("shelf/items/wallpapers/screen")
Wallpapers.TEST_ROOT = ROOT
local PATHS = Sleep.paths(ROOT)
local function env(colour) return { root = ROOT, settings = G_reader_settings, lfs = lfs, colour = colour } end

local function read(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local d = f:read("*a")
    f:close()
    return d
end
local function write(path, data)
    local f = assert(io.open(path, "wb"))
    f:write(data)
    f:close()
end
local SRC = Ship.dir()
local function gray(name, sub) return read(SRC .. "/" .. (sub or "") .. name) end
local function colour(name, sub) return read(SRC .. "/colour/" .. (sub or "") .. name) end
local function exists(path) return lfs.attributes(path, "mode") == "file" end
local function marker() return read(PATHS.library .. "/.crossplay-shipped") end
local function files(dir)
    local out = {}
    if lfs.attributes(dir, "mode") == "directory" then
        for f in lfs.dir(dir) do if Core.isSupportedWallpaper(f) then out[#out + 1] = f end end
    end
    table.sort(out)
    return out
end

local BULBA, STARTERS, ABRA = "Pokemon 1 Bulbasaur.png", "Pokemon 2 Starters.png", "Pokemon 3 Abra.png"
local PIKA, EEVEE, MEOWTH = "Pokemon 13 Pikachu.png", "Pokemon 5 Eevee.png", "Pokemon 6 Meowth.png"

-- The reader's own picture: red left, blue right.
local function ownPng(path)
    local w, h = 1264, 1680
    local buf = ffi.new("uint8_t[?]", w * h * 3)
    for y = 0, h - 1 do
        for x = 0, w - 1 do
            local i = (y * w + x) * 3
            if x < w / 2 then buf[i], buf[i + 1], buf[i + 2] = 220, 30, 30
            else buf[i], buf[i + 1], buf[i + 2] = 30, 30, 220 end
        end
    end
    assert(Png.encodeToFile(path, buf, w, h, 3))
end

--- What the library and its folders hold, compared with the supplied files: nil when every copy is the wanted one.
local function wrong(want_colour, skip)
    local bad = {}
    for _i, dir in ipairs({ PATHS.library, PATHS.sleep, PATHS.wide, PATHS.sleep_wide }) do
        local landscape = dir == PATHS.wide or dir == PATHS.sleep_wide
        for _j, name in ipairs(files(dir)) do
            local supplied = false
            for _k, n in ipairs(Ship.files) do if n == name then supplied = true end end
            if supplied and not skip[name] then
                local sub = landscape and "wide/" or ""
                local want = (want_colour and colour(name, sub)) or gray(name, sub)
                if read(dir .. "/" .. name) ~= want then bad[#bad + 1] = dir:sub(#PATHS.library + 1) .. "/" .. name end
            end
        end
    end
    return bad[1] and table.concat(bad, ", ") or nil
end

local S
local function thumbRect(name)
    for i, n in ipairs(S.names) do
        if n == name then
            local combined = S:specialCount() + i
            S.page = math.ceil(combined / 6)
            S:refreshBody()
            require("ui/uimanager"):forceRePaint()
            local w, h = S:bodySize()
            local t = S:cellRects(w, h)[(combined - 1) % 6 + 1].thumb
            return { x = S.body_dimen.x + t.x, y = S.body_dimen.y + t.y, w = t.w, h = t.h }
        end
    end
end
local function at(r, fx, fy)
    local c = Screen.bb:getPixel(math.floor(r.x + r.w * fx), math.floor(r.y + r.h * fy)):getColorRGB32()
    return c.r, c.g, c.b
end
--- Coloured pixels inside a thumbnail cell (inside its frame and clear of the chosen mark).
local function colourful(r)
    local n = 0
    for y = r.y + 40, r.y + r.h - 4, 3 do
        for x = r.x + 4, r.x + r.w - 4, 3 do
            local c = Screen.bb:getPixel(x, y):getColorRGB32()
            if math.max(c.r, c.g, c.b) - math.min(c.r, c.g, c.b) > 60 then n = n + 1 end
        end
    end
    return n
end
local function thumbNames()
    local out = {}
    if lfs.attributes(PATHS.thumbs, "mode") == "directory" then
        for f in lfs.dir(PATHS.thumbs) do if f:sub(-4) == ".png" then out[#out + 1] = f end end
    end
    return out
end

Store.clear("wallpapers")
local own_bytes, meowth_own

H.run({
    -- 1. As an earlier CrossPlay left it (and as a Verta keeps it): the gray set.
    { 0.5, function()
        H.check("the emulator's screen is a colour one", Ship.colour(env()) == true)
        H.check("a gray screen installs the set", Ship.install(env(false), PATHS) == #Ship.files)
        H.check("gray screen: every copy is the gray file, byte for byte", not wrong(false, {}), wrong(false, {}))
        H.check("gray screen: the marker is as it was (no second line)", marker() == Ship.VERSION .. "\n", marker())
        ownPng(PATHS.library .. "/own.png")
        own_bytes = read(PATHS.library .. "/own.png")
        -- a picture of the reader's own under a supplied name, and a supplied picture deleted
        ownPng(PATHS.library .. "/" .. MEOWTH)
        meowth_own = read(PATHS.library .. "/" .. MEOWTH)
        assert(Sleep.commit(env(false), PATHS, { BULBA, STARTERS, ABRA, PIKA, EEVEE, MEOWTH, "own.png", "Starry Night.png" }))
        os.remove(PATHS.library .. "/" .. EEVEE)
        os.remove(PATHS.sleep .. "/" .. EEVEE)
        os.remove(PATHS.sleep_wide .. "/" .. EEVEE)
        -- deleted from the library by hand while still chosen: the chosen copy is changed over all the same
        os.remove(PATHS.library .. "/" .. ABRA)
        H.check("gray screen: nothing to do at the next start", Ship.install(env(false), PATHS) == 0
            and not wrong(false, { [MEOWTH] = true }))
    end },
    -- 2. The next start on the colour screen.
    { 0.5, function()
        local n = require("shelf/lib/wallpaperupdate").refresh(ROOT)
        -- 14 colour pictures, less Eevee and Abra (deleted) and Meowth (now the reader's own)
        H.check("start: the colour files replace the gray supplied ones", n == 11, n)
        local skip = { [MEOWTH] = true }
        H.check("library, landscape and chosen copies are the colour files", not wrong(true, skip), wrong(true, skip))
        H.check("... the chosen Bulbasaur and its landscape copy among them",
            read(PATHS.sleep .. "/" .. BULBA) == colour(BULBA) and read(PATHS.sleep_wide .. "/" .. BULBA) == colour(BULBA, "wide/"))
        H.check("... and the chosen copy of a picture deleted from the library", read(PATHS.sleep .. "/" .. ABRA) == colour(ABRA))
        H.check("a picture with no colour source stays gray", read(PATHS.sleep .. "/" .. PIKA) == gray(PIKA)
            and read(PATHS.sleep_wide .. "/" .. PIKA) == gray(PIKA, "wide/"))
        H.check("the deleted supplied picture stays deleted", not exists(PATHS.library .. "/" .. EEVEE)
            and not exists(PATHS.sleep .. "/" .. EEVEE) and not exists(PATHS.library .. "/" .. ABRA))
        H.check("the reader's own pictures are untouched (one under a supplied name)",
            read(PATHS.library .. "/own.png") == own_bytes and read(PATHS.library .. "/" .. MEOWTH) == meowth_own
            and read(PATHS.sleep .. "/" .. MEOWTH) == meowth_own and read(PATHS.sleep .. "/own.png") == own_bytes)
        H.check("the marker says colour", marker() == Ship.VERSION .. "\ncolour\n", marker())
        H.check("the start after that: nothing to do", require("shelf/lib/wallpaperupdate").refresh(ROOT) == 0)
        -- the other way, for a card that moves to a gray screen
        Ship.install(env(false), PATHS)
        H.check("back on a gray screen: the gray files again, byte for byte", not wrong(false, skip)
            and marker() == Ship.VERSION .. "\n", wrong(false, skip))
        -- gray thumbnails an earlier CrossPlay made
        Sleep.mkdirs(env(), PATHS.thumbs)
        write(PATHS.thumbs .. "/own.png.1.100x100.png", "old")
    end },
    -- 3. Opening the app does the same, and its thumbnails are in colour.
    { 0.5, function() S = H.open("wallpapers") end },
    { 1.5, function()
        H.check("opening the app changes the set over", S.shipped == 11 and not wrong(true, { [MEOWTH] = true }), S.shipped)
        H.check("old gray thumbnails are gone", not exists(PATHS.thumbs .. "/own.png.1.100x100.png"))
        local r = thumbRect("own.png")
        local r1, g1, b1 = at(r, 0.25, 0.5)
        local r2, g2, b2 = at(r, 0.75, 0.5)
        H.check("own picture's thumbnail is in colour, red then blue", r1 > 180 and g1 < 80 and b1 < 80 and b2 > 180 and r2 < 80,
            string.format("%d,%d,%d | %d,%d,%d", r1, g1, b1, r2, g2, b2))
        H.shot("wc-1-grid-own")
        r = thumbRect(STARTERS)
        H.check("a supplied picture's thumbnail is in colour", colourful(r) > 200, colourful(r))
        local c1, c2, c3 = at(r, 0.02, 0.2)
        H.check("... its clear areas white", c1 == 255 and c2 == 255 and c3 == 255, c1 .. "," .. c2 .. "," .. c3)
        H.shot("wc-2-grid-supplied")
        r = thumbRect(PIKA)
        H.check("a gray picture's thumbnail stays gray", colourful(r) == 0, colourful(r))
        local all_c = #thumbNames() > 0
        for _i, n in ipairs(thumbNames()) do if n:sub(-6) ~= ".c.png" then all_c = false end end
        H.check("thumbnails are kept under their colour names", all_c, table.concat(thumbNames(), " "))
        S:close()
    end },
    { 0.5, function() S = H.open("wallpapers") end },
    { 1, function()
        local r = thumbRect("own.png")
        local r1, _g1, b1 = at(r, 0.25, 0.5)
        H.check("reopened: the kept thumbnail is still the right way round", r1 > 180 and b1 < 80, r1 .. " " .. b1)
        S:close()
    end },
    -- 4. A BGR screen: the buffer holds blue first, the file on the card holds red first.
    { 0.5, function()
        Device.hasBGRFrameBuffer = function() return true end
        require("ffi/mupdf").bgr = true
        for _i, n in ipairs(thumbNames()) do os.remove(PATHS.thumbs .. "/" .. n) end
        S = H.open("wallpapers")
    end },
    { 1, function()
        local r = thumbRect("own.png")
        local r1, _g1, b1 = at(r, 0.25, 0.5)
        H.check("BGR screen: the thumbnail is in the buffer blue first", b1 > 180 and r1 < 80, r1 .. " " .. b1)
        local path
        for _i, n in ipairs(thumbNames()) do if n:find("own.png.", 1, true) == 1 then path = PATHS.thumbs .. "/" .. n end end
        local ok, png = Png.decodeFromFile(path, 3)
        local p = ok and ffi.cast("const uint8_t*", png.data)
        local i = ok and (math.floor(png.height / 2) * png.width + math.floor(png.width / 4)) * 3
        H.check("... and red first in the kept file", ok and p[i] > 180 and p[i + 2] < 80, ok and (p[i] .. " " .. p[i + 2]))
        S:close()
    end },
    { 0.5, function()
        S = H.open("wallpapers")
    end },
    { 1, function()
        local r = thumbRect("own.png")
        local r1, _g1, b1 = at(r, 0.25, 0.5)
        H.check("... read back into the buffer blue first", b1 > 180 and r1 < 80, r1 .. " " .. b1)
        S:close()
        Device.hasBGRFrameBuffer = function() return false end
        require("ffi/mupdf").bgr = false
    end },
    -- 5. A gray screen (the Verta): gray files, gray thumbnails, the names they always had.
    { 0.5, function()
        Device.hasColorScreen = function() return false end
        for _i, n in ipairs(thumbNames()) do os.remove(PATHS.thumbs .. "/" .. n) end
        S = H.open("wallpapers")
    end },
    { 1.5, function()
        H.check("gray screen: the gray set", not wrong(false, { [MEOWTH] = true }) and marker() == Ship.VERSION .. "\n",
            wrong(false, { [MEOWTH] = true }))
        local r = thumbRect(STARTERS)
        H.check("gray screen: thumbnails are gray", colourful(r) == 0 and S.thumbs[STARTERS].bb:getType()
            == require("ffi/blitbuffer").TYPE_BB8, colourful(r))
        local plain = true
        for _i, n in ipairs(thumbNames()) do if n:sub(-6) == ".c.png" then plain = false end end
        H.check("gray screen: thumbnail names as before", plain and #thumbNames() > 0, table.concat(thumbNames(), " "))
        S:close()
    end },
    { 0.5, function()
        os.execute("rm -rf '" .. ROOT .. "'")
        H.check("test storage removed", lfs.attributes(ROOT, "mode") == nil)
    end },
})
