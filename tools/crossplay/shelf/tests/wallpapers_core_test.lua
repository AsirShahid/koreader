-- Pure-logic tests for Wallpapers: names and ordering, what a tap means, the hint lines, the pack format and
-- image conversion (FFI), the sleep folder and the screensaver settings. Ports host-tests/wallpapers,
-- host-tests/wallpack and the parts of host-tests/wallcaption that are about names.
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/wallpapers_core_test.lua
-- Set WALLPAPERS_PACK=/path/wallpapers.dat to also check the real downloaded pack.
local Core = require("shelf/items/wallpapers/core")
local Convert = require("shelf/items/wallpapers/convert")
local Sleep = require("shelf/items/wallpapers/sleep")
local function sortedNames(t) local o = {} for i, v in ipairs(t) do o[i] = v end table.sort(o) return o end
local T = require("testlib")
local lfs = require("libs/libkoreader-lfs")
local ffi = require("ffi")
pcall(ffi.cdef, "int memcmp(const void *a, const void *b, size_t n);")

local ROOT = os.getenv("CROSSPLAY_ROOT") or package.path:match("([^;]*)/plugins/shelf%.koplugin/%?%.lua")

-- ---------------------------------------------------------------------------
-- Names (host-tests/wallpapers: testFileNameFilter, testDisplayNames; wallpack: the table)
-- ---------------------------------------------------------------------------
T.eq(#Core.BUILTINS, Core.BUILTIN_COUNT, "the built-in table has 21 entries")
T.eq(Core.BUILTIN_COUNT, 21, "21 built-ins, as the C++")
do
    local sorted = true
    for i = 2, #Core.BUILTINS do if not (Core.BUILTINS[i - 1][1] < Core.BUILTINS[i][1]) then sorted = false end end
    T.ok(sorted, "built-in order is sorted file-name order (the pack's only index)")
    T.eq(Core.builtInStem(1), "bauhaus", "first built-in")
    T.eq(Core.builtInStem(21), "waves", "last built-in")
    T.eq(Core.builtInStem(22), "", "past the table is empty")
    T.eq(Core.packStem(22), "wallpaper-22", "a pack image past the table gets a numbered name")
end

T.ok(Core.isSupportedWallpaper("sunset.png"), "png is listed")
T.ok(Core.isSupportedWallpaper("SUNSET.BMP"), "extension is case-insensitive")
T.ok(Core.isSupportedWallpaper("a.Jpg"), "jpg listed")
T.ok(Core.isSupportedWallpaper("photo.jpeg"), "jpeg listed")
T.ok(Core.isSupportedWallpaper("my wallpaper 2.png"), "spaces are fine")
T.ok(not Core.isSupportedWallpaper(".hidden.png"), "dot files are not pictures")
T.ok(not Core.isSupportedWallpaper(".active"), "dot marker is not a picture")
T.ok(not Core.isSupportedWallpaper("notes.txt"), "text files are not pictures")
T.ok(not Core.isSupportedWallpaper("book.epub"), "books are not pictures")
T.ok(not Core.isSupportedWallpaper("noextension"), "no extension")
T.ok(not Core.isSupportedWallpaper(""), "empty name")
T.ok(not Core.isSupportedWallpaper(".png"), "extension only")
T.ok(not Core.isSupportedWallpaper("png"), "bare word")
T.ok(not Core.isSupportedWallpaper("trailingdot.png."), "trailing dot")
T.ok(not Core.isSupportedWallpaper("x.png.part"), "part files are not pictures")

T.eq(Core.displayName("bauhaus.png").full, "Bauhaus", "built-in name")
T.eq(Core.displayName("celestial.png").full, "Celestial Chart", "celestial chart")
T.eq(Core.displayName("durer-eden.png").full, "Duerer: Adam and Eve", "Duerer, ASCII")
T.eq(Core.displayName("durer-horsemen.png").brief, "Four Horsemen", "brief name")
T.eq(Core.displayName("my vacation.jpg").full, "my vacation", "own picture keeps its name")
T.eq(Core.displayName("holiday.BMP").brief, "holiday", "extension stripped")
T.eq(Core.displayName("noextension").full, "noextension", "no extension at all")
for i, e in ipairs(Core.BUILTINS) do
    local n = Core.displayName(e[1] .. ".png")
    local ascii = not n.full:find("[\128-\255]") and not n.brief:find("[\128-\255]")
    if not (n.full ~= "" and n.brief ~= "" and #n.brief <= #n.full and ascii and not n.full:find("%.%.%.")) then
        T.ok(false, "built-in " .. i .. " has a sane name")
    end
end
T.ok(true, "all 21 built-in names are non-empty, ASCII, brief no longer than full")

T.ok(Core.isBuiltInFile("bauhaus.png") and Core.isBuiltInFile("bauhaus.jpg"), "built-in by stem")
T.ok(not Core.isBuiltInFile("my vacation.png"), "own picture is not built-in")
T.ok(Core.sortsBefore("zebra.png", "bauhaus.png"), "own pictures sort before built-ins")
T.ok(not Core.sortsBefore("bauhaus.png", "zebra.png"), "built-ins sort after own pictures")
T.ok(Core.sortsBefore("a.png", "b.png"), "own pictures alphabetical")
T.ok(Core.sortsBefore("bauhaus.png", "bulge.png"), "built-ins alphabetical")
T.ok(Core.sameFileName("Blake.PNG", "blake.png"), "names match without case")
T.eq(Core.uniqueName("a.png", { "b.png" }), "a.png", "free name kept")
T.eq(Core.uniqueName("a.png", { "A.PNG" }), "a-2.png", "taken name gets -2")
T.eq(Core.uniqueName("a.png", { "a.png", "a-2.png" }), "a-3.png", "then -3")

-- ---------------------------------------------------------------------------
-- Free space (testRoomFor): three outcomes, unknown never reads as empty
-- ---------------------------------------------------------------------------
do
    local floor = Core.CARD_FLOOR_BYTES
    T.eq(Core.roomFor(floor * 2, floor), "ok", "plenty of room")
    T.eq(Core.roomFor(floor, floor), "ok", "exactly the floor is ok")
    T.eq(Core.roomFor(floor - 1, floor), "full", "below the floor is full")
    T.eq(Core.roomFor(0, floor), "full", "zero is full")
    T.eq(Core.roomFor(nil, floor), "unknown", "no answer is unknown")
    T.ok(Core.CARD_FLOOR_BYTES >= 8 * 1024 * 1024, "the floor is a deliberate over-estimate")
    T.ok(Core.PACK_FLOOR_BYTES > Core.CARD_FLOOR_BYTES + Core.IMAGE_BYTES * Core.BUILTIN_COUNT, "fetching the set needs the floor plus the set")
end

-- ---------------------------------------------------------------------------
-- What a tap means (cellAction) over every combination
-- ---------------------------------------------------------------------------
do
    local bad = 0
    for _, held in ipairs({ false, true }) do
        for _, choosing in ipairs({ false, true }) do
            for _, chosen in ipairs({ 0, 1, 2, 5 }) do
                for _, blocked in ipairs({ false, true }) do
                    for _, index in ipairs({ 0, 1, 3 }) do
                        for _, active in ipairs({ -1, 1, 3 }) do
                            local a = Core.cellAction(held, choosing, index, active, chosen, blocked)
                            if index < 1 then
                                if a ~= "none" then bad = bad + 1 end
                            elseif held then
                                if a ~= "sheet" then bad = bad + 1 end         -- a hold always opens the sheet
                            elseif choosing then
                                if a ~= "toggle" then bad = bad + 1 end        -- choosing always toggles
                            elseif chosen >= 2 then
                                if a ~= "toggle" then bad = bad + 1 end        -- a live set is never collapsed by a tap
                            elseif index == active and not blocked then
                                if a ~= "none" then bad = bad + 1 end
                            elseif a ~= "set" then
                                bad = bad + 1
                            end
                            if a == "sheet" and not held then bad = bad + 1 end -- a plain tap never opens the sheet
                        end
                    end
                end
            end
        end
    end
    T.ok(bad == 0, "cellAction follows the rules for every combination")
    T.eq(Core.cellAction(false, false, 3, 3, 1, true), "set", "tapping the marked picture re-applies when the settings block it")
end

-- ---------------------------------------------------------------------------
-- The chosen set
-- ---------------------------------------------------------------------------
T.eq(Core.shapeFor(0), "none", "0 chosen: nothing")
T.eq(Core.shapeFor(1), "single", "1 chosen: single")
T.eq(Core.shapeFor(2), "set", "2 chosen: set")
T.eq(Core.shapeFor(9), "set", "9 chosen: set")
T.eq(Core.toggled({ "a.png" }, "b.png"), { "a.png", "b.png" }, "toggle adds")
T.eq(Core.toggled({ "a.png", "b.png" }, "A.PNG"), { "b.png" }, "toggle removes, ignoring case")
do
    local add, remove = Core.diff({ "a.png", "b.png" }, { "b.png", "c.png" })
    T.eq(add, { "c.png" }, "diff adds what is missing")
    T.eq(remove, { "a.png" }, "diff removes what is extra")
    add, remove = Core.diff({}, {})
    T.ok(#add == 0 and #remove == 0, "diff of nothing")
end
T.ok(Core.deleteConsequence(true, false):find("Get missing"), "built-in delete says how to get it back")
T.ok(Core.deleteConsequence(false, false):find("cannot be undone"), "own delete says it is final")
T.ok(Core.deleteConsequence(false, true):find("stays on your sleep screen"), "active delete says the copy stays")
T.ok(not Core.deleteConsequence(false, false):find("stays on your sleep screen"), "inactive delete does not say that")

-- pages: 3 x 2 grid, pageCountFor counts the chrome tiles (the C++ bug that hid the last picture)
T.eq(Core.pageCountFor(1, 0, 6), 1, "a lone chrome tile is one page")
T.eq(Core.pageCountFor(2, 3, 6), 1, "five tiles are one page of six")
T.eq(Core.pageCountFor(2, 5, 6), 2, "seven tiles are two pages")
T.eq(Core.pageCountFor(1, 21, 6), 4, "21 pictures and the add tile are four pages")
T.eq(Core.pageCountFor(2, 21, 6), 4, "21 pictures and two chrome tiles are four pages (23 tiles)")
T.eq(Core.pageCountFor(2, 22, 6), 4, "24 tiles fit four pages")
T.eq(Core.pageCountFor(2, 23, 6), 5, "25 tiles need five pages")
T.eq(Core.clampPage(0, 4), 1, "page clamps low")
T.eq(Core.clampPage(9, 4), 4, "page clamps high")

-- ---------------------------------------------------------------------------
-- Sleep settings: reach, choice, hint lines
-- ---------------------------------------------------------------------------
local SD = "/storage/wallpapers/.sleep"
T.eq(Core.reachOf({ screensaver_type = "random_image", screensaver_dir = SD }, SD), "always", "ours, no message: always")
T.eq(Core.reachOf({ screensaver_type = "random_image", screensaver_dir = SD, screensaver_show_message = true }, SD), "message_over", "a message over it")
T.eq(Core.reachOf({ screensaver_type = "cover" }, SD), "blocked", "book cover blocks it")
T.eq(Core.reachOf({ screensaver_type = "random_image", screensaver_dir = "/other" }, SD), "blocked", "another folder blocks it")
T.eq(Core.reachOf({}, SD), "blocked", "no setting blocks it")

do
    local c = Core.choiceFor({ screensaver_type = "cover", screensaver_show_message = true }, SD, 1)
    T.ok(c.tookOver and c.clearedMessage and c.previousName == "Book cover", "takeover from the book cover clears the message")
    T.eq(c.values.screensaver_type, "random_image", "type becomes random_image")
    T.eq(c.values.screensaver_dir, SD, "dir becomes the sleep folder")
    T.eq(c.values.screensaver_show_message, false, "message off")
    T.eq(c.values.screensaver_cycle_images_alphabetically, nil, "one picture needs no turns setting")
    c = Core.choiceFor({ screensaver_type = "random_image", screensaver_dir = SD }, SD, 3)
    T.ok(not c.tookOver and not c.clearedMessage, "already ours: not a takeover")
    T.eq(c.values.screensaver_cycle_images_alphabetically, true, "a set takes turns in order")
    c = Core.choiceFor({ screensaver_type = "random_image", screensaver_dir = "/mine" }, SD, 1)
    T.ok(c.tookOver, "replacing the user's own random-image folder is a takeover")
    T.eq(Core.afterSelectionLine({ tookOver = true, previousName = "Book cover" }, "always"), "Was Book cover, now wallpapers.", "takeover line")
    T.eq(Core.afterSelectionLine({ tookOver = true, clearedMessage = true }, "always"), "Now wallpapers, sleep message off.", "takeover and message line")
    T.eq(Core.afterSelectionLine({ clearedMessage = true }, "always"), "Sleep message turned off.", "message line")
    T.eq(Core.afterSelectionLine({}, "always"), nil, "nothing changed: no line")
end

do
    local function hint(m) m.chosenCount = m.chosenCount or 0 m.reach = m.reach or "always" return Core.hintLine(m) end
    T.eq(hint({}), "Tap one to set your sleep screen.", "fresh device hint")
    T.eq(hint({ reach = "blocked" }), "Tap one to set your sleep screen.", "no caveat before anything is chosen")
    T.eq(hint({ chosenCount = 1 }), "Tap Pick several to take turns.", "one chosen: how to pick several")
    T.eq(hint({ chosenCount = 1, reach = "blocked" }), "Sleep screen is set to something else.", "blocked wins")
    T.eq(hint({ chosenCount = 1, reach = "message_over" }), "A sleep message shows over it.", "message caveat")
    T.eq(hint({ choosing = true }), "Tap wallpapers to build a set.", "choosing, none")
    T.eq(hint({ choosing = true, chosenCount = 1 }), "1 chosen. Pick another.", "choosing, one")
    T.eq(hint({ choosing = true, chosenCount = 4 }), "4 chosen. Tap again to remove.", "choosing, four")
    T.eq(hint({ chosenCount = 3 }), "3 take turns. Tap to change.", "a live set says take turns")
    T.eq(hint({ chosenCount = 3, ordered = false }), "3 in the set, shown in any order. Tap to change.", "a set not set to take turns says so")
    T.eq(hint({ chosenCount = 1, selectedThisSession = true, choice = { tookOver = true, previousName = "Book cover" } }),
        "Was Book cover, now wallpapers.", "after a takeover")
    T.eq(hint({ warning = "Card is low on space. Saves may fail." }), "Card is low on space. Saves may fail.", "warning shows when nothing else does")
    -- the words shuffle and random never promise what the platform does not (turns, in order)
    for _, m in ipairs({ { chosenCount = 3 }, { choosing = true, chosenCount = 3 }, { choosing = true }, {} }) do
        local line = hint(m):lower()
        T.ok(not line:find("shuffle") and not line:find("random"), "no promise of shuffling: " .. line)
    end
    -- no em dashes anywhere in the strings
    local all = { hint({}), hint({ chosenCount = 3 }), Core.deleteConsequence(true, true), Core.deleteConsequence(false, true),
                  Core.reachHint("blocked"), Core.reachHint("message_over") }
    local clean = true
    for _i, s in ipairs(all) do if s:find("\226\128\148") then clean = false end end
    T.ok(clean, "no em dashes in user text")
end

-- ---------------------------------------------------------------------------
-- The pack and BMP decoding
-- ---------------------------------------------------------------------------
local function readAll(path)
    local f = assert(io.open(path, "rb"))
    local d = f:read("*a")
    f:close()
    return d
end

local fixture = readAll(ROOT .. "/tools/crossplay/shelf/gen/wallpapers/fixture_pack.dat")
T.eq(Core.packCount(#fixture), 3, "the fixture pack holds three images")
T.eq(Core.packCount(Core.IMAGE_BYTES * 21), 21, "21 images")
T.eq(Core.packCount(Core.IMAGE_BYTES * 21 + 5), nil, "a pack with a stray byte is refused")
T.eq(Core.packCount(100), nil, "too short to be a pack")
T.eq(Core.packCount(0), nil, "empty")
T.eq(Core.packOffset(1), 0, "first image at 0")
T.eq(Core.packOffset(3), 2 * Core.IMAGE_BYTES, "third image at two strides")

local function packImage(data, i) return data:sub(Core.packOffset(i) + 1, Core.packOffset(i) + Core.IMAGE_BYTES) end

do
    local info = Core.parseBmp(packImage(fixture, 1))
    T.ok(info ~= nil, "fixture image 1 parses")
    T.eq(info.width, 480, "width 480")
    T.eq(info.height, 800, "height 800")
    T.eq(info.offset, 62, "pixel data at 62")
    T.eq(info.rowbytes, 60, "60 bytes a row")
    T.ok(info.black == 0 and info.white == 255, "black and white palette")
    T.eq(select(2, Core.parseBmp("junk")), "too short to be a bitmap", "junk refused")
    T.eq(select(2, Core.parseBmp(("x"):rep(100))), "not a bitmap", "not a BM refused")
    local cut = packImage(fixture, 1):sub(1, 30000)
    T.eq(select(2, Core.parseBmp(cut)), "bitmap data is cut short", "truncated bitmap refused")
    local rgb = packImage(fixture, 1):sub(1, 28) .. string.char(24, 0) .. packImage(fixture, 1):sub(31)
    T.eq(select(2, Core.parseBmp(rgb)), "not a plain 1-bit bitmap", "24-bit bitmap refused")
end

-- decoding: checker(x, y) = ((x // 40) + (y // 40)) % 2, 1 = white; BMP rows are bottom-up
do
    local img = assert(Convert.fromBmp(packImage(fixture, 1)))
    T.eq(img.w, 480, "decoded width")
    T.eq(img.h, 800, "decoded height")
    local bad = 0
    for y = 0, 799, 7 do
        for x = 0, 479, 5 do
            local want = (math.floor(x / 40) + math.floor(y / 40)) % 2 == 1 and 255 or 0
            if img.buf[y * 480 + x] ~= want then bad = bad + 1 end
        end
    end
    T.ok(bad == 0, "decoded pixels match the checker pattern (rows read bottom-up)")
    local white = 0
    for i = 0, 480 * 800 - 1 do if img.buf[i] == 255 then white = white + 1 end end
    T.eq(white, 480 * 800 / 2, "half the checker is white")
end

-- ---------------------------------------------------------------------------
-- Conversion: sharp (integer) and smooth
-- ---------------------------------------------------------------------------
do
    T.eq(Convert.sharpFactor(480, 800, 1072, 1448), 2, "Verta: 2x")
    T.eq(Convert.sharpFactor(480, 800, 480, 800), 1, "X4 screen: 1x")
    T.eq(Convert.sharpFactor(480, 800, 1448, 1072), 1, "landscape canvas: never more than 12 percent taller than the screen")
    T.eq(Convert.sharpFactor(480, 800, 1000, 1000), 1, "a squarish canvas backs off to 1x")
    T.eq(Convert.sharpFactor(480, 800, 200, 300), 1, "a small canvas never goes below 1")
    local w, h = Convert.smoothSize(480, 800, 1072, 1448)
    T.ok(w == 869 and h == 1448, "smooth size is the whole picture at 1448 high (" .. w .. "x" .. h .. ")")

    local src = assert(Convert.fromBmp(packImage(fixture, 1)))
    local t0 = os.clock()
    local sharp = Convert.compose(src, 1072, 1448, "sharp")
    print(string.format("TIME sharp compose %.3fs", os.clock() - t0))
    T.ok(sharp.w == 1072 and sharp.h == 1448, "sharp canvas is the screen size")
    -- every pixel inside the picture equals the source pixel it came from; margins are white
    local x0, y0 = math.floor((1072 - 960) / 2), math.floor((1448 - 1600) / 2)
    local bad = 0
    for y = 0, 1447, 3 do
        for x = 0, 1071, 3 do
            local sx, sy = math.floor((x - x0) / 2), math.floor((y - y0) / 2)
            local want = 255
            if sx >= 0 and sx < 480 and sy >= 0 and sy < 800 then want = src.buf[sy * 480 + sx] end
            if sharp.buf[y * 1072 + x] ~= want then bad = bad + 1 end
        end
    end
    T.ok(bad == 0, "sharp: every pixel is an exact 2 x 2 block of a source pixel, margins white")
    local grays = 0
    for i = 0, 1072 * 1448 - 1, 7 do local v = sharp.buf[i] if v ~= 0 and v ~= 255 then grays = grays + 1 end end
    T.eq(grays, 0, "sharp: no gray pixels invented from black and white art")

    t0 = os.clock()
    local smooth = Convert.compose(src, 1072, 1448, "smooth")
    print(string.format("TIME smooth compose %.3fs", os.clock() - t0))
    T.ok(smooth.w == 1072 and smooth.h == 1448, "smooth canvas is the screen size")
    T.eq(smooth.buf[0], 255, "smooth: margin is white")
    local picture_x = math.floor((1072 - w) / 2)
    T.ok(smooth.buf[700 * 1072 + picture_x + 5] <= 255, "smooth: picture starts after the margin")
    local midgray = 0
    for i = 0, 1072 * 1448 - 1, 11 do local v = smooth.buf[i] if v > 40 and v < 215 then midgray = midgray + 1 end end
    T.ok(midgray > 0, "smooth: edges are filtered to gray")

    -- fill (the default from CrossPlay 0.4.2): the whole screen, no margin, even line widths
    local fs, fdw, fdh, fox, foy = Convert.fillLayout(480, 800, 1072, 1448)
    T.ok(math.abs(fs - 1072 / 480) < 1e-9 and fdw == 1072 and fdh == 1787 and fox == 0 and foy == -169,
        string.format("fill covers the Verta: %.4f, %dx%d at %d,%d", fs, fdw, fdh, fox, foy))
    for stem, keep in pairs(Convert.KEEP) do
        local ks, kdw, kdh, kox, koy = Convert.fillLayout(480, 800, 1072, 1448, keep)
        local y0, y1 = keep[1] * ks + koy, (keep[2] + 1) * ks + koy
        T.ok(y0 >= -0.5 and y1 <= 1448.5 and kdw <= 1072 and kdh >= 1448 and kox == math.floor((1072 - kdw) / 2),
            string.format("fill keeps %s rows %d to %d on screen (y %.1f to %.1f, %dx%d)", stem, keep[1], keep[2], y0, y1, kdw, kdh))
    end
    local ds, ddw = Convert.fillLayout(480, 800, 1072, 1448, Convert.KEEP.dragonflies)
    T.ok(ddw == 888 and ds < 1.86, "dragonflies stays whole: 888 wide (" .. ddw .. ")")
    local _ss, sdw = Convert.fillLayout(480, 800, 1072, 1448, Convert.KEEP.sunburst)
    T.eq(sdw, 1072, "sunburst still fills: its rows fit, the window moves down to them")
    local _xs, xdw, xdh, xox, xoy = Convert.fillLayout(480, 800, 480, 800)
    T.ok(xdw == 480 and xdh == 800 and xox == 0 and xoy == 0, "fill on the X4's own screen is 1:1")
    t0 = os.clock()
    local fill = Convert.compose(src, 1072, 1448, "fill")
    print(string.format("TIME fill compose %.3fs", os.clock() - t0))
    T.ok(fill.w == 1072 and fill.h == 1448, "fill canvas is the screen size")
    local function hasInk(xs, ys)
        for _i, x in ipairs(xs) do for _j, y in ipairs(ys) do if fill.buf[y * 1072 + x] < 128 then return true end end end
        return false
    end
    local all_y, all_x = {}, {}
    for y = 0, 1447, 7 do all_y[#all_y + 1] = y end
    for x = 0, 1071, 7 do all_x[#all_x + 1] = x end
    T.ok(hasInk({ 0 }, all_y) and hasInk({ 1071 }, all_y) and hasInk(all_x, { 0 }) and hasInk(all_x, { 1447 }),
        "fill: the picture reaches all four edges (no white margin)")
    local fgray = 0
    for i = 0, 1072 * 1448 - 1, 5 do local v = fill.buf[i] if v ~= 0 and v ~= 255 then fgray = fgray + 1 end end
    T.ok(fgray / (1072 * 1448 / 5) < 0.06, string.format("fill: crisp, gray only along edges (%.1f%%)", 100 * fgray / (1072 * 1448 / 5)))
    -- the checker's 40-pixel cells become even 89 to 90 pixel runs (nearest-neighbour at 2.23x would mix 2 and 3)
    local runs, run, last = {}, 0, nil
    for x = 0, 1071 do
        local b = fill.buf[724 * 1072 + x] < 128
        if last ~= nil and b ~= last then runs[#runs + 1] = run; run = 0 end
        run, last = run + 1, b
    end
    local even = true
    for i = 2, #runs do if runs[i] < 88 or runs[i] > 91 then even = false end end
    T.ok(#runs >= 10 and even, "fill: cells keep an even width (" .. table.concat(runs, " ", 2, math.min(#runs, 6)) .. ")")

    -- thumbnails
    local th = Convert.thumb(src, 300, 500)
    T.ok(th.w == 300 and th.h == 500, "thumb of 480x800 into 300x500 is exactly 300x500")
    th = Convert.thumb(src, 300, 300)
    T.ok(th.h == 300 and th.w == 180, "thumb keeps the aspect ratio (180x300)")
    -- the average gray of the checker survives area averaging (half white)
    local sum = 0
    for i = 0, th.w * th.h - 1 do sum = sum + th.buf[i] end
    local mean = sum / (th.w * th.h)
    T.ok(math.abs(mean - 127.5) < 2.5, "thumb keeps the tone of the picture (mean " .. string.format("%.1f", mean) .. ")")
    local small = Convert.new(100, 50, 7)
    T.ok(Convert.thumb(small, 300, 500) == small, "a picture smaller than the box is not enlarged")
end

-- PNG round trip
local TMP = (os.getenv("TMPDIR") or "/tmp") .. "/wptest-" .. os.time() .. "-" .. math.random(1000, 9999)
os.execute("mkdir -p '" .. TMP .. "'")
do
    local src = assert(Convert.fromBmp(packImage(fixture, 3)))
    local canvas = Convert.compose(src, 1072, 1448, "sharp")
    local path = TMP .. "/gradient.png"
    local t0 = os.clock()
    local ok, err = Convert.savePng(canvas, path)
    print(string.format("TIME savePng 1072x1448 %.3fs", os.clock() - t0))
    T.ok(ok, "PNG written " .. tostring(err))
    T.ok(lfs.attributes(path, "size") > 1000, "PNG has a size (" .. tostring(lfs.attributes(path, "size")) .. " bytes)")
    local back = assert(Convert.loadPng(path))
    T.ok(back.w == 1072 and back.h == 1448, "PNG reads back at the same size")
    local same = ffi.C.memcmp(back.buf, canvas.buf, 1072 * 1448) == 0
    T.ok(same, "PNG round trip is lossless")
end

-- the real pack, when it is at hand
do
    local real = os.getenv("WALLPAPERS_PACK")
    if real and lfs.attributes(real, "mode") == "file" then
        local data = readAll(real)
        local n = Core.packCount(#data)
        T.eq(n, 21, "the real pack holds 21 images")
        local bad, blank = 0, 0
        local t0 = os.clock()
        for i = 1, n or 0 do
            local img = Convert.fromBmp(packImage(data, i))
            if not img or img.w ~= 480 or img.h ~= 800 then bad = bad + 1 else
                local white = 0
                for p = 0, 480 * 800 - 1, 13 do if img.buf[p] == 255 then white = white + 1 end end
                local frac = white / (480 * 800 / 13)
                if frac < 0.02 or frac > 0.98 then blank = blank + 1 end
            end
        end
        T.eq(bad, 0, "every picture in the real pack decodes at 480x800")
        T.eq(blank, 0, "no picture in the real pack is blank")
        print(string.format("TIME decode 21 real images %.3fs", os.clock() - t0))
    else
        print("(no WALLPAPERS_PACK given: skipped the real pack)")
    end
end

-- ---------------------------------------------------------------------------
-- The sleep folder and the settings (a fake settings object, a real temporary folder)
-- ---------------------------------------------------------------------------
do
    local settings = { data = {} }
    function settings:readSetting(k) return self.data[k] end
    function settings:saveSetting(k, v) self.data[k] = v end
    function settings:delSetting(k) self.data[k] = nil end
    function settings:flush() end

    local root = TMP .. "/storage"
    os.execute("mkdir -p '" .. root .. "'")
    local env = { root = root, settings = settings, lfs = lfs }
    local paths = Sleep.paths(root)
    T.eq(paths.sleep, root .. "/wallpapers/.sleep", "sleep folder path")
    T.ok(Sleep.mkdirs(env, paths.library, paths.sleep, paths.pack, paths.thumbs), "folders are made")
    T.eq(lfs.attributes(paths.sleep, "mode"), "directory", "sleep folder exists")

    -- three library pictures: two of the user's, one built-in, plus clutter that must not be listed
    for _, n in ipairs({ "zebra.png", "apple.jpg", "bauhaus.png" }) do
        local f = io.open(paths.library .. "/" .. n, "wb") f:write(("pic " .. n):rep(500)) f:close()
    end
    for _, n in ipairs({ "readme.txt", ".hidden.png", "half.png.part" }) do
        local f = io.open(paths.library .. "/" .. n, "wb") f:write("x") f:close()
    end
    T.eq(Sleep.listLibrary(env, paths), { "apple.jpg", "zebra.png", "bauhaus.png" }, "the library lists pictures, own first, no clutter")

    -- one chosen
    settings.data = { screensaver_type = "cover", screensaver_show_message = true }
    T.ok(Sleep.commit(env, paths, { "zebra.png" }), "commit one")
    T.eq(Sleep.listChosen(env, paths), { "zebra.png" }, "the sleep folder holds the one")
    local choice, prev = Sleep.applySettings(env, paths, 1, nil)
    T.eq(settings.data.screensaver_type, "random_image", "screensaver type set")
    T.eq(settings.data.screensaver_dir, paths.sleep, "screensaver folder set")
    T.eq(settings.data.screensaver_show_message, false, "message switched off")
    T.ok(choice.tookOver and choice.previousName == "Book cover", "reports what it replaced")
    T.eq(prev.values.screensaver_type, "cover", "remembers the previous type")
    T.eq(prev.unset, { "screensaver_dir", "screensaver_cycle_images_alphabetically", "screensaver_images_crop_to_fit" },
        "remembers which settings were unset")
    T.eq(settings.data.screensaver_images_crop_to_fit, true, "a picture of another shape is cropped to fill the screen")
    T.eq(Core.reachOf(Sleep.readSettings(env), paths.sleep), "always", "reach is now always")

    -- copies are self-contained: deleting from the library leaves the sleep copy
    os.remove(paths.library .. "/zebra.png")
    T.eq(Sleep.listChosen(env, paths), { "zebra.png" }, "deleting from the library leaves the sleep copy")
    local f = io.open(paths.library .. "/zebra.png", "wb") f:write(("pic zebra.png"):rep(500)) f:close()

    -- grow to a set, in order
    T.ok(Sleep.commit(env, paths, { "zebra.png", "apple.jpg", "bauhaus.png" }), "commit three")
    T.eq(Sleep.listChosen(env, paths), { "apple.jpg", "bauhaus.png", "zebra.png" }, "three copies, sorted")
    choice, prev = Sleep.applySettings(env, paths, 3, prev)
    T.eq(settings.data.screensaver_cycle_images_alphabetically, true, "a set takes turns in order")
    T.eq(prev.values.screensaver_type, "cover", "the first previous settings are kept, not overwritten by our own")
    T.ok(not choice.tookOver, "second apply is not a takeover")
    T.eq(settings.data.screensaver_cycle_index, 0, "the turns start from the first picture")

    -- the copy is byte-identical
    T.eq(readAll(paths.sleep .. "/apple.jpg"), readAll(paths.library .. "/apple.jpg"), "copy is byte-identical")

    -- the landscape folder: a picture of the reader's own is copied as it is; a supplied landscape copy is
    -- used when there is one; a supplied picture made for portrait only has no landscape copy
    T.eq(sortedNames(Sleep.listPictures(env, paths.sleep_wide)), { "apple.jpg", "bauhaus.png", "zebra.png" },
        "the landscape folder holds one copy per chosen picture")
    Sleep.mkdirs(env, paths.wide)
    local wf = io.open(paths.wide .. "/zebra.png", "wb") wf:write(string.rep("W", 100)) wf:close()
    local pf = io.open(paths.wide .. "/.portrait-only", "w") pf:write("apple.jpg\n") pf:close()
    T.ok(Sleep.commit(env, paths, { "apple.jpg", "zebra.png" }), "commit with a landscape copy and a portrait-only picture")
    T.eq(readAll(paths.sleep_wide .. "/zebra.png"), string.rep("W", 100), "the landscape copy is what the landscape folder gets")
    T.eq(sortedNames(Sleep.listPictures(env, paths.sleep_wide)), { "zebra.png" }, "a portrait-only picture has no landscape copy")
    os.remove(paths.wide .. "/zebra.png")
    os.remove(paths.wide .. "/.portrait-only")
    T.ok(Sleep.commit(env, paths, { "zebra.png", "apple.jpg", "bauhaus.png" }), "back to the three")
    T.eq(sortedNames(Sleep.listPictures(env, paths.sleep_wide)), { "apple.jpg", "bauhaus.png", "zebra.png" },
        "without a landscape copy the portrait file is used, as before")

    -- shrink back to one
    T.ok(Sleep.commit(env, paths, { "bauhaus.png" }), "commit one again")
    T.eq(Sleep.listChosen(env, paths), { "bauhaus.png" }, "back to one file")

    -- a missing source fails without touching the set
    T.ok(not Sleep.commit(env, paths, { "bauhaus.png", "ghost.png" }), "a missing picture fails the commit")
    T.eq(Sleep.listChosen(env, paths), { "bauhaus.png" }, "and the set is as it was")

    -- stray .part files are swept
    local pf = io.open(paths.sleep .. "/zzz.png.part", "wb") pf:write("half") pf:close()
    T.eq(Sleep.sweepPartFiles(env, paths), 1, "the leftover part file is swept (commit had already swept the library one)")
    T.eq(lfs.attributes(paths.sleep .. "/zzz.png.part", "mode"), nil, "sleep part file gone")

    -- restore
    Sleep.clearSleepFolder(env, paths)
    T.eq(Sleep.listChosen(env, paths), {}, "clearing empties the sleep folder")
    T.ok(Sleep.restoreSettings(env, prev), "restore")
    T.eq(settings.data.screensaver_type, "cover", "type is back")
    T.eq(settings.data.screensaver_show_message, true, "message is back")
    T.eq(settings.data.screensaver_dir, nil, "folder setting is unset again")
    T.eq(settings.data.screensaver_cycle_images_alphabetically, nil, "turns setting is unset again")
    T.eq(settings.data.screensaver_images_crop_to_fit, nil, "crop setting is unset again")
    T.ok(not Sleep.restoreSettings(env, nil), "nothing to restore without a record")

    -- A record from before crop-to-fit was managed (0.4.1): applying again learns it before changing it.
    settings.data = { screensaver_type = "random_image", screensaver_dir = paths.sleep, screensaver_images_crop_to_fit = false }
    local old = { values = { screensaver_type = "cover" }, unset = { "screensaver_dir" } }
    choice, prev = Sleep.applySettings(env, paths, 1, old)
    T.eq(prev.values.screensaver_images_crop_to_fit, false, "an older record learns the crop setting as it was")
    T.eq(prev.values.screensaver_type, "cover", "... keeping what it had")
    T.eq(settings.data.screensaver_images_crop_to_fit, true, "... then crop-to-fit is on")
    Sleep.restoreSettings(env, prev)
    T.eq(settings.data.screensaver_images_crop_to_fit, false, "... and stopping puts it back as it was")

    -- Pictures made again reach the sleep screen: the chosen copies are refreshed from the library.
    local lf = io.open(paths.library .. "/zebra.png", "wb") lf:write(("new zebra"):rep(300)) lf:close()
    T.ok(Sleep.commit(env, paths, { "zebra.png" }), "commit for the refresh")
    lf = io.open(paths.library .. "/zebra.png", "wb") lf:write(("remade zebra"):rep(300)) lf:close()
    T.eq(Sleep.refreshChosen(env, paths), 1, "one chosen copy refreshed")
    local rf = io.open(paths.sleep .. "/zebra.png", "rb") local got = rf:read("*a") rf:close()
    T.eq(got, ("remade zebra"):rep(300), "the copy is the remade picture")
    os.remove(paths.library .. "/zebra.png")
    T.eq(Sleep.refreshChosen(env, paths), 0, "a chosen picture gone from the library is left as it is")
    T.ok(lfs.attributes(paths.sleep .. "/zebra.png", "mode") == "file", "... still on the sleep screen")
    Sleep.clearSleepFolder(env, paths)

    -- the other direction: the user already had their own random folder
    settings.data = { screensaver_type = "random_image", screensaver_dir = "/mine" }
    choice, prev = Sleep.applySettings(env, paths, 1, nil)
    T.ok(choice.tookOver, "replacing their own folder is reported")
    Sleep.restoreSettings(env, prev)
    T.eq(settings.data.screensaver_dir, "/mine", "their folder is back")

    -- copying refuses an unreadable source
    T.ok(not Sleep.copyFile(TMP .. "/nope.png", TMP .. "/out.png"), "copying a missing file fails")
    T.eq(lfs.attributes(TMP .. "/out.png.part", "mode"), nil, "and leaves no part file")
end

os.execute("rm -rf '" .. TMP .. "'")
T.done()
