-- The pictures CrossPlay ships into the Wallpapers library (shelf/items/wallpapers/ship.lua), headless:
--   tools/crossplay/headless/run.sh tools/crossplay/headless/wallpapers_ship_test.lua SHOTS 60
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-62s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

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

    -- Deleted on the device stays deleted while the set is the same.
    os.remove(paths.library .. "/" .. got[2])
    check("a deleted picture is not forced back", Ship.install(env, paths) == 0)
    check("... and stays gone", #Sleep.listLibrary(env, paths) == total - 1)

    -- A new set version restores what is missing.
    Ship.VERSION = Ship.VERSION + 1
    local added = Ship.install(env, paths)
    check("a newer set fills the gap", added == 1, tostring(added))
    check("... and the library is whole again", #Sleep.listLibrary(env, paths) == total)

    os.execute("rm -rf '" .. base .. "'")
    if failed == 0 then
        io.stderr:write("WALLPAPERS SHIP PASS\n")
    else
        io.stderr:write("WALLPAPERS SHIP FAIL " .. failed .. "\n")
    end
    UIManager:quit()
end)
