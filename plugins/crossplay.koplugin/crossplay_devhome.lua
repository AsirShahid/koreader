-- Starts the reader straight into KOReader, in place of the PocketBook desktop.
--
-- PocketBook's home screen is not part of the firmware image: `bookshelf.app` is looked up in
-- system/bin before the read-only /ebrmain/cramfs/bin, so a user file of that name replaces the
-- desktop. This is the PocketBook equivalent of what a Kindle does with its framework, and it is the
-- one known way to keep KOReader in front: KOReader itself runs on InkView (it cannot run without the
-- firmware behind it), but with this in place nothing brings the PocketBook desktop back up at boot or
-- on Home.
--
-- Costs, from koreader/koreader#11742 (the trick's origin) and the firmware layout:
--   * USB file transfer stops working while it is on (the desktop is what answers the cable), so the
--     way back is this switch, not a cable.
--   * The rest of the firmware keeps running: taskmgr draws the lock screen, netagent owns Wi-Fi.
-- Reversible: the file is deleted, the desktop is back at the next start.
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local DeviceHome = {}

DeviceHome.STUB = "#!/bin/sh\nexec /mnt/ext1/applications/koreader.app \"$@\"\n"

-- The user-visible partition; a test points this elsewhere.
DeviceHome.base = "/mnt/ext1"

function DeviceHome.dir()
    return DeviceHome.base .. "/system/bin"
end

function DeviceHome.file()
    return DeviceHome.dir() .. "/bookshelf.app"
end

--- Is KOReader in the desktop's place right now?
function DeviceHome.enabled()
    return lfs.attributes(DeviceHome.file(), "mode") == "file"
end

--- Turn it on (write the stub) or off (delete it). Returns ok, why.
function DeviceHome.set(on)
    local f = DeviceHome.file()
    if not on then
        if not DeviceHome.enabled() then return true end
        local ok, err = os.remove(f)
        if not ok then return false, err or "could not delete" end
        logger.info("CrossPlay DEVHOME: desktop restored (" .. f .. " removed)")
        return true
    end
    -- The folder is made by the firmware; create it only if it is missing (some units do not have it),
    -- one level at a time, since lfs.mkdir does not make parents.
    local d = DeviceHome.dir()
    if lfs.attributes(d, "mode") ~= "directory" then
        local path = DeviceHome.base
        for part in d:sub(#DeviceHome.base + 1):gmatch("[^/]+") do
            path = path .. "/" .. part
            if lfs.attributes(path, "mode") ~= "directory" then
                local made, err = lfs.mkdir(path)
                if not made then return false, "cannot make " .. path .. ": " .. tostring(err) end
            end
        end
    end
    local tmp = f .. ".new"
    local fh, err = io.open(tmp, "w")
    if not fh then
        return false, "cannot write in " .. d .. ": " .. tostring(err)
            .. " (needs root; copy the file over USB instead)"
    end
    fh:write(DeviceHome.STUB)
    fh:close()
    if os.execute("chmod 755 '" .. tmp .. "'") ~= 0 then
        os.remove(tmp)
        return false, "cannot make " .. tmp .. " executable"
    end
    local ok, rerr = os.rename(tmp, f)
    if not ok then
        os.remove(tmp)
        return false, "cannot move into place: " .. tostring(rerr)
    end
    logger.info("CrossPlay DEVHOME: KOReader is the desktop (" .. f .. ")")
    return true
end

return DeviceHome
