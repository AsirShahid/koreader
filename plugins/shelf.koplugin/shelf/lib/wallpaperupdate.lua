--[[--
The Wallpapers set that comes with CrossPlay, kept up to date when the reader starts.

The app copies the set into the library when it is opened, and the sleep screen reads copies of the chosen
pictures. After an update that changes the set, a reader who goes straight back to a book would go on seeing
the pictures from before until the app was opened. This runs once per start from the shelf plugin: when
Wallpapers has been used on this reader (its set marker is there) and the set version moved, or a colour screen
still holds the gray files, the changed pictures are copied in and the chosen copies refreshed. A reader who
never opened Wallpapers is left alone.

    WallpaperUpdate.refresh([root])  -> how many pictures were copied in (0 when nothing to do)
]]--

local logger = require("logger")

local WallpaperUpdate = {}

function WallpaperUpdate.refresh(root)
    local ok, Ship = pcall(require, "shelf/items/wallpapers/ship")
    if not ok then return 0 end
    local Sleep = require("shelf/items/wallpapers/sleep")
    if not root then
        local okD, Device = pcall(require, "device")
        root = okD and (Device.home_dir or G_reader_settings:readSetting("home_dir"))
        if not root and DataStorage and DataStorage.getDataDir then
            root = DataStorage:getDataDir()
        end
    end
    if not root then return 0 end
    local paths = Sleep.paths(root)
    local have = Ship.installed(paths)
    local lfs = require("libs/libkoreader-lfs")
    local env = { root = root, settings = G_reader_settings, lfs = lfs }
    if not have or Ship.current(env, paths) then return 0 end
    local n = Ship.install(env, paths)
    if Ship.current(env, paths) then
        logger.info(string.format("wallpapers: set %s to %s at start, %d picture(s) copied in",
            tostring(have), tostring(Ship.VERSION), n))
    end
    return n
end

return WallpaperUpdate
