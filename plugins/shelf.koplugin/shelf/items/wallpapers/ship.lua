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
Ship.VERSION = 3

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

--- The folder next to this file.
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

--- Copies every shipped picture the library does not have. Returns the number written (0 when up to date).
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
        if lfs.attributes(dst, "mode") ~= "file" then
            local copied, why = Sleep.copyFile(src .. "/" .. name, dst)
            if copied then
                written = written + 1
            else
                logger.warn("wallpapers: shipped picture not copied", name, why)
            end
        end
    end
    writeMarker(marker, Ship.VERSION)
    if written > 0 then logger.info("wallpapers: added " .. written .. " shipped picture(s)") end
    return written
end

return Ship
