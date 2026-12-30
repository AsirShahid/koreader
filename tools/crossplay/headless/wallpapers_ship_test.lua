-- The pictures CrossPlay ships into the Wallpapers library (shelf/items/wallpapers/ship.lua), headless:
--   tools/crossplay/headless/run.sh tools/crossplay/headless/wallpapers_ship_test.lua SHOTS 60
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-62s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

-- The emulator has a colour screen; the gray set is what a gray one (the Verta) gets.
local Device = require("device")
local hasColorScreen = Device.hasColorScreen
Device.hasColorScreen = function() return false end

UIManager:scheduleIn(1.5, function()
    local Ship = require("shelf/items/wallpapers/ship")
    local Sleep = require("shelf/items/wallpapers/sleep")
    local base = (os.getenv("KO_HOME") or "/tmp") .. "/ship-case"
    os.execute("rm -rf '" .. base .. "'")
    local root = base .. "/card"
    os.execute("mkdir -p '" .. root .. "'")
    local env = { root = root, settings = G_reader_settings, lfs = lfs }
    local paths = Sleep.paths(root)

    local src = Ship.dir()
    check("the shipped set is next to the app", lfs.attributes(src .. "/" .. Ship.files[1], "mode") == "file", src)
    local n = 0
    for _i, f in ipairs(Ship.files) do
        local a = lfs.attributes(src .. "/" .. f)
        if a and a.size > 30000 then n = n + 1 end
    end
    local total = #Ship.files
    check("every picture in the set is there and real", n == total, tostring(n) .. " of " .. total)

    -- Every picture is see-through: clear pixels around the art. The Verta's lock only draws a picture over
    -- the page (and keeps the reader's rotation) when it has clear areas; an opaque one used to fall back to
    -- KOReader's sleep screen, which showed it on its side in landscape and hid the page.
    local RI = require("ui/renderimage")
    local thin = {}
    for _i, f in ipairs(Ship.files) do
        local im = RI:renderImageFile(src .. "/" .. f, false)
        local w, h = im:getWidth(), im:getHeight()
        local ns, clear = 0, 0
        for y = 0, h - 1, 23 do
            for x = 0, w - 1, 23 do
                ns = ns + 1
                if im:getPixel(x, y):getColorRGB32().alpha < 128 then clear = clear + 1 end
            end
        end
        im:free()
        if clear / ns < 0.02 then thin[#thin + 1] = string.format("%s %.3f", f, clear / ns) end
    end
    check("every shipped picture has clear areas (see-through)", #thin == 0, table.concat(thin, "; "))

    -- Landscape copies: crossplay/wide holds one 1448x1072 file for every supplied picture made for
    -- landscape; the three made for portrait only are named in Ship.PORTRAIT_ONLY and have none.
    local wide_n, wide_bad = 0, {}
    for _i, f in ipairs(Ship.files) do
        local wp = src .. "/wide/" .. f
        local po = false
        for _j, n in ipairs(Ship.PORTRAIT_ONLY) do if n == f then po = true end end
        if lfs.attributes(wp, "mode") == "file" then
            wide_n = wide_n + 1
            local im = RI:renderImageFile(wp, false)
            if not im or im:getWidth() ~= 1448 or im:getHeight() ~= 1072 then wide_bad[#wide_bad + 1] = f .. " (size)" end
            if po then wide_bad[#wide_bad + 1] = f .. " should be portrait only" end
            if im then im:free() end
        elseif not po then
            wide_bad[#wide_bad + 1] = f .. " (no landscape copy)"
        end
    end
    check("a 1448x1072 landscape copy for every picture made for landscape", #wide_bad == 0
        and wide_n == total - #Ship.PORTRAIT_ONLY, tostring(wide_n) .. " copies, " .. table.concat(wide_bad, "; "))

    check("first open copies them", Ship.install(env, paths) == total)
    local got = Sleep.listLibrary(env, paths)
    check("the library lists them all", #got == total, table.concat(got, ", "))
    local first = Ship.files[1]
    local has_first = false
    for _i, f in ipairs(got) do if f == first then has_first = true end end
    check("named as the set says", has_first, got[1])
    local function index_of(name)
        for _i, f in ipairs(got) do if f == name then return _i end end
    end
    local i9, i10 = index_of("Pokemon 9 Slowpoke.png"), index_of("Pokemon 10 Piplup.png")
    check("the library counts names as numbers", i9 and i10 and i9 < i10,
        tostring(i9) .. " before " .. tostring(i10))
    check("with the file's bytes", (lfs.attributes(paths.library .. "/" .. got[1]).size)
        == (lfs.attributes(src .. "/" .. got[1]).size))

    check("a second open copies nothing", Ship.install(env, paths) == 0)

    -- the landscape copies reached .wide; the portrait-only names are listed there
    local nwide = 0
    for f in lfs.dir(paths.wide) do if f:sub(-4) == ".png" then nwide = nwide + 1 end end
    check("the landscape copies are in .wide", nwide == total - #Ship.PORTRAIT_ONLY, tostring(nwide))
    local plist = {}
    local pfl = io.open(paths.wide .. "/.portrait-only", "r")
    if pfl then
        for line in pfl:lines() do if line ~= "" then plist[#plist + 1] = line end end
        pfl:close()
    end
    check("the portrait-only names are listed", #plist == #Ship.PORTRAIT_ONLY, table.concat(plist, ", "))

    -- Deleted on the device stays deleted while the set is the same.
    os.remove(paths.library .. "/" .. got[2])
    check("a deleted picture is not forced back", Ship.install(env, paths) == 0)
    check("... and stays gone", #Sleep.listLibrary(env, paths) == total - 1)

    -- A new set version restores what is missing.
    Ship.VERSION = Ship.VERSION + 1
    local added = Ship.install(env, paths)
    check("a newer set fills the gap", added == 1, tostring(added))
    check("... and the library is whole again", #Sleep.listLibrary(env, paths) == total)

    -- A picture whose bytes changed since it was copied (given a new treatment) is replaced on a new version.
    local again_dst = paths.library .. "/" .. got[1]
    local fo = io.open(again_dst, "wb") fo:write("old picture") fo:close()
    Ship.VERSION = Ship.VERSION + 1
    local replaced = Ship.install(env, paths)
    check("a picture made again is copied again", replaced == 1, tostring(replaced))
    check("... with the shipped bytes", (lfs.attributes(again_dst).size)
        == (lfs.attributes(src .. "/" .. got[1]).size))

    -- At reader start the set is brought up to date even if Wallpapers is never opened: the sleep screen reads
    -- copies, and the reader may go straight to a book after an update.
    local Update = require("shelf/lib/wallpaperupdate")
    check("nothing to do while the set is current", Update.refresh(root) == 0, "set " .. tostring(Ship.installed(paths)))
    Ship.VERSION = Ship.VERSION + 1
    local fo2 = io.open(paths.library .. "/" .. got[2], "wb") fo2:write("old picture") fo2:close()
    local refreshed = Update.refresh(root)
    check("at start, a changed set is copied in", refreshed == 1, tostring(refreshed))
    check("... and the set marker follows", Ship.installed(paths) == Ship.VERSION, tostring(Ship.installed(paths)))

    -- Legacy install: portrait chosen, no .sleep-wide directory. Only landscape art changed.
    local a, p = "Pokemon 3 Abra.png", "Pokemon 13 Pikachu.png"
    assert(Sleep.mkdirs(env, paths.sleep))
    for _, name in ipairs({a, p}) do
        assert(Sleep.copyFile(paths.library .. "/" .. name, paths.sleep .. "/" .. name))
        assert(Sleep.copyFile(paths.library .. "/" .. name, paths.wide .. "/" .. name))
    end
    Ship.VERSION = Ship.VERSION + 1
    Update.refresh(root)
    for _, name in ipairs({a, p}) do
        local dst = paths.sleep_wide .. "/" .. name
        check("upgrade without opening Wallpapers: " .. name, lfs.attributes(dst, "size") == lfs.attributes(src .. "/wide/" .. name, "size"))
    end
    local before = Ship.installed(paths)
    Ship.VERSION = Ship.VERSION + 1
    local sync = Sleep.syncWide
    Sleep.syncWide = function() return false, "simulated copy failure" end
    Update.refresh(root)
    check("failed landscape copy does not advance version", Ship.installed(paths) == before)
    Sleep.syncWide = sync
    Update.refresh(root)
    check("next start retries the landscape copy", Ship.installed(paths) == Ship.VERSION)
    local stack = RI:renderImageFile(src .. "/wide/" .. a, false)
    local edge = 0
    for y=0,1071 do if stack:getPixel(1447,y):getColorRGB32().alpha > 127 then edge = edge + 1 end end
    check("Abra: stack flush with right edge", edge > 400, tostring(edge))
    stack:free()
    local pika = RI:renderImageFile(src .. "/wide/" .. p, false)
    local first = {1072,1072}
    for y=0,400 do for x=0,1447 do
        local i = x < 724 and 1 or 2
        local c = pika:getPixel(x,y):getColorRGB32()
        if c.alpha > 127 and c.r < 100 then first[i] = math.min(first[i],y) end
    end end
    check("Pikachu: full portrait scaled down, both ears headroom", math.min(unpack(first)) >= 200 and math.max(unpack(first)) < 350, table.concat(first, ","))
    local tail = 0
    for y=250,1071 do for x=0,326 do if pika:getPixel(x,y):getColorRGB32().alpha > 127 then tail = tail + 1 end end end
    check("Pikachu: tail extends left of the portrait edge", tail > 200, tostring(tail))
    pika:free()
    local cat = RI:renderImageFile(src .. "/wide/Peeking Cat.png", false)
    local edge = 0
    for y=0,1071 do if cat:getPixel(0,y):getColorRGB32().alpha > 127 then edge = edge + 1 end end
    check("Peeking Cat: enters flush at the left edge", edge > 600, tostring(edge))
    cat:free()
    -- The colour files (crossplay/colour): full size for a Kobo Libra Colour, same transparency rules, and really
    -- in colour. A picture without a colour source has none and the gray file stands in.
    local gray_only = { ["Pokemon 13 Pikachu.png"] = true, ["Peeking Cat.png"] = true, ["Humpback Whale.png"] = true }
    local bad, count, bytes = {}, 0, 0
    for _i, f in ipairs(Ship.files) do
        local po = false
        for _j, name in ipairs(Ship.PORTRAIT_ONLY) do if name == f then po = true end end
        for _j, spec in ipairs({ { "", 1264, 1680 }, not po and { "wide/", 1680, 1264 } or nil }) do
            local path = src .. "/colour/" .. spec[1] .. f
            local size = lfs.attributes(path, "size")
            if gray_only[f] then
                if size then bad[#bad + 1] = spec[1] .. f .. " (not expected)" end
            elseif not size then
                bad[#bad + 1] = spec[1] .. f .. " (missing)"
            elseif f == "Pokemon 14 Charizard vs Blastoise.png" then
                count, bytes = count + 1, bytes + size -- the artist's own file, in its own size: checked below
            else
                count, bytes = count + 1, bytes + size
                local im = RI:renderImageFile(path, false)
                local n, colour, clear, soft = 0, 0, 0, 0
                if im:getWidth() ~= spec[2] or im:getHeight() ~= spec[3] then bad[#bad + 1] = spec[1] .. f .. " (size)" end
                for y = 0, im:getHeight() - 1, 7 do
                    for x = 0, im:getWidth() - 1, 7 do
                        local c = im:getPixel(x, y):getColorRGB32()
                        n = n + 1
                        if c.alpha == 0 then
                            clear = clear + 1
                        elseif c.alpha ~= 255 then
                            soft = soft + 1
                        elseif math.max(c.r, c.g, c.b) - math.min(c.r, c.g, c.b) > 40 then
                            colour = colour + 1
                        end
                    end
                end
                im:free()
                if clear / n < 0.02 or soft > 0 or colour / n < 0.01 then
                    bad[#bad + 1] = string.format("%s%s (clear %.3f soft %d colour %.3f)", spec[1], f, clear / n, soft, colour / n)
                end
            end
        end
    end
    check("colour files: full size, see-through, in colour", #bad == 0, count .. " files " .. table.concat(bad, "; "))
    -- The artist's own file: Blastoise solid and blue, the sky mostly clear (it keeps a faint paper tint).
    do
        local Lock = require("verta_lock")
        local path = src .. "/colour/Pokemon 14 Charizard vs Blastoise.png"
        local im = RI:renderImageFile(path, false)
        local function px(x, y) return im:getPixel(x, y):getColorRGB32() end
        local leg, sky = px(463, 560), px(343, 146)
        check("colour Charizard vs Blastoise: Blastoise solid and blue, sky see-through",
            leg.alpha == 255 and leg.b > leg.r + 20 and px(343, 500).alpha == 255 and sky.alpha < 128,
            string.format("%d,%d,%d,%d sky %d", leg.r, leg.g, leg.b, leg.alpha, sky.alpha))
        im:free()
        local over, how = Lock.overlayPicture(path, 1264, 1680, false)
        check("... and the sleep screen draws it over the page", over ~= nil, tostring(how))
        if over and os.getenv("WP_SHOT") then
            local BB = require("ffi/blitbuffer")
            local page = BB.new(1264, 1680, BB.TYPE_BBRGB32)
            page:fill(BB.COLOR_WHITE)
            for y = 60, 1600, 60 do page:paintRect(60, y, 1140, 8, BB.COLOR_BLACK) end
            page:pmulalphablitFrom(over, 0, 0, 0, 0, 1264, 1680)
            page:writePNG(os.getenv("WP_SHOT"))
        end
    end
    check("colour files: under 6 MB together", bytes < 6 * 1024 * 1024, tostring(bytes))
    Device.hasColorScreen = hasColorScreen
    os.execute("rm -rf '" .. base .. "'")
    if failed == 0 then
        io.stderr:write("WALLPAPERS SHIP PASS\n")
    else
        io.stderr:write("WALLPAPERS SHIP FAIL " .. failed .. "\n")
    end
    UIManager:quit()
end)
