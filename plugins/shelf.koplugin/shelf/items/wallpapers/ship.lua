--[[--
Wallpapers: the pictures CrossPlay brings with it.

The app's library is a folder on the card (`<root>/wallpapers`), so a picture only appears there if it is
put there, and over USB is the only way a reader can add one. The Pokémon set Asir asked for lives here
instead: four PNGs shipped in the plugin, copied into the folder the first time the app opens (and again
after a CrossPlay update brings more). A marker records what was copied, so a picture the reader deletes
stays deleted until the set itself changes.

    Ship.install(env, paths)   -- copies what is missing; returns how many files were written
    Ship.files()               -- { "Pokemon 1 Bulbasaur.png", ... } in the order shown
]]--

local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local Sleep = require("shelf/items/wallpapers/sleep")

local Ship = {}

-- Bump when the set changes, so an installed app re-copies on the next open.
-- 5 (Dec 15): a landscape copy for fourteen of the seventeen (crossplay/wide); Charizard, the Humpback and
-- Starry Night are portrait only.
-- 6: reposition Abra and restore Pikachu ears; populate .sleep-wide on older installs.
-- 7: Pikachu landscape re-cropped from the high-resolution source, ears kept, no painted extension.
-- 8: Pikachu is the full portrait scaled down and centred in landscape (ears and hands kept, no painted parts).
-- 9: the drawn tail extension returns at the scaled size.
-- 10: Peeking Cat starts flush at the left edge (was 24 px in).
Ship.VERSION = 10

Ship.files = {
    "Pokemon 1 Bulbasaur.png",
    "Pokemon 2 Starters.png",
    "Pokemon 3 Abra.png",
    "Pokemon 4 Snorlax.png",
    "Pokemon 5 Eevee.png",
    "Pokemon 6 Meowth.png",
    "Pokemon 7 Jigglypuff.png",
    "Pokemon 8 Spheal.png",
    "Pokemon 9 Slowpoke.png",
    "Pokemon 10 Piplup.png",
    "Pokemon 11 Psyduck.png",
    "Pokemon 12 Togepi.png",
    "Pokemon 13 Pikachu.png",
    "Pokemon 14 Charizard vs Blastoise.png",
    "Peeking Cat.png",
    "Humpback Whale.png",
    "Starry Night.png",
}

-- Supplied pictures made for the portrait page: they have no landscape copy (crossplay/wide) and the Verta
-- lock leaves the page alone when one of them would be due while the reader holds the Verta in landscape.
Ship.PORTRAIT_ONLY = {
    "Pokemon 14 Charizard vs Blastoise.png",
    "Humpback Whale.png",
    "Starry Night.png",
}

local function sameBytes(a, b)
    local fa, fb = io.open(a, "rb"), io.open(b, "rb")
    if not fa or not fb then
        if fa then fa:close() end
        if fb then fb:close() end
        return false
    end
    local same = true
    while true do
        local ca, cb = fa:read(65536), fb:read(65536)
        if ca ~= cb then same = false break end
        if not ca then break end
    end
    fa:close()
    fb:close()
    return same
end

-- The folder next to this file.
function Ship.dir()
    local here = debug.getinfo(1, "S").source:match("^@(.*)/[^/]+$")
    return (here or ".") .. "/crossplay"
end

local MARKER = ".crossplay-shipped"

local function readMarker(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local v = f:read("*l")
    f:close()
    return tonumber(v)
end

local function writeMarker(path, version)
    local f = io.open(path, "w")
    if not f then return false end
    f:write(tostring(version), "\n")
    f:close()
    return true
end

--- The set version already in the library, or nil when Wallpapers has never been opened on this reader.
function Ship.installed(paths)
    return readMarker(paths.library .. "/" .. MARKER)
end

--- Copies every shipped picture the library does not have, and copies again one whose bytes changed
-- since it was made (a picture given a new treatment). Also puts the landscape copies in .wide and writes the
-- list of supplied pictures made for portrait only (.wide/.portrait-only). Returns the number of library
-- pictures written (0 when up to date).
function Ship.install(env, paths)
    local src = Ship.dir()
    local marker = paths.library .. "/" .. MARKER
    local want = Ship.files
    local have = readMarker(marker)
    -- Same set: do nothing. A picture the reader deleted stays deleted; only a new set version
    -- fills gaps (that is what the marker is for).
    if have == Ship.VERSION then return 0 end
    local ok, err = Sleep.mkdirs(env, paths.library)
    if not ok then logger.warn("wallpapers: no library for shipped pictures", err); return 0 end
    local written = 0
    for _i, name in ipairs(want) do
        local dst = paths.library .. "/" .. name
        local srcf = src .. "/" .. name
        if lfs.attributes(dst, "mode") ~= "file" or not sameBytes(srcf, dst) then
            local copied, why = Sleep.copyFile(srcf, dst)
            if copied then
                written = written + 1
            else
                logger.warn("wallpapers: shipped picture not copied", name, why)
                return written
            end
        end
    end
    -- landscape copies (the Verta lock draws one in place of the portrait file when the reader is in
    -- landscape); the supplied pictures made for portrait only are named in .portrait-only instead
    local okw, errw = Sleep.mkdirs(env, paths.wide)
    if okw then
        local po = {}
        for _i, name in ipairs(Ship.PORTRAIT_ONLY) do po[name] = true end
        for _i, name in ipairs(want) do
            local wsrc = src .. "/wide/" .. name
            local wdst = paths.wide .. "/" .. name
            if not po[name] and lfs.attributes(wsrc, "mode") == "file" then
                if lfs.attributes(wdst, "mode") ~= "file" or not sameBytes(wsrc, wdst) then
                    local copied, why = Sleep.copyFile(wsrc, wdst)
                    if not copied then
                        logger.warn("wallpapers: landscape picture not copied", name, why)
                        return written
                    end
                end
            elseif lfs.attributes(wdst, "mode") == "file" then
                os.remove(wdst)
            end
        end
        local f = io.open(paths.wide .. "/.portrait-only", "w")
        if f then
            for _i, name in ipairs(Ship.PORTRAIT_ONLY) do f:write(name, "\n") end
            f:close()
        end
    else
        logger.warn("wallpapers: no landscape folder", errw)
        return written
    end
    -- One upgrade path for startup and the app. Even if no portrait changed, the selected
    -- wide copies may have changed. Only advance the marker after both folders are current.
    local _, refresh_err = Sleep.refreshChosen(env, paths)
    if refresh_err then
        logger.warn("wallpapers: chosen copies not refreshed, retrying next start", refresh_err)
        return written
    end
    writeMarker(marker, Ship.VERSION)
    if written > 0 then logger.info("wallpapers: added " .. written .. " shipped picture(s)") end
    return written
end

return Ship
