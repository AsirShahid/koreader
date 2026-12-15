--[[--
Wallpapers: the card side. Folders, copying, and turning a selection into KOReader screensaver settings.
No UI. `env` is { root = storage root, settings = a settings object (G_reader_settings), lfs = lfs }.

    <root>/wallpapers/           the library
    <root>/wallpapers/.sleep/    copies of the chosen pictures (what the sleep screen reads)
    <root>/wallpapers/.pack/     the downloaded pack, kept so a deleted built-in can come back offline
    <root>/wallpapers/.thumbs/   small pictures for the grid
]]

local Core = require("shelf/items/wallpapers/core")

local Sleep = {}

function Sleep.paths(root)
    local lib = root .. "/wallpapers"
    return {
        library = lib,
        sleep = lib .. "/.sleep",
        wide = lib .. "/.wide",
        sleep_wide = lib .. "/.sleep-wide",
        pack = lib .. "/.pack",
        pack_file = lib .. "/.pack/wallpapers.dat",
        thumbs = lib .. "/.thumbs",
    }
end

local function mode(lfs, path) return lfs.attributes(path, "mode") end

local function readList(path)
    local out = {}
    local f = io.open(path, "r")
    if not f then return out end
    for line in f:lines() do
        if line ~= "" then out[line] = true end
    end
    f:close()
    return out
end

--- Puts the landscape copy of one chosen picture in place (or takes it out):
--  * a supplied picture with a landscape file: that file;
--  * a picture of the reader's own: the picture itself (the lock places it in landscape);
--  * a supplied picture made for portrait only (listed in .wide/.portrait-only): nothing, so the lock leaves
--    the page alone in landscape.
function Sleep.syncWide(env, paths, name, portrait_only)
    local dst = paths.sleep_wide .. "/" .. name
    local src = paths.wide .. "/" .. name
    if mode(env.lfs, src) ~= "file" then
        src = (not (portrait_only or {})[name]) and (paths.library .. "/" .. name) or nil
    end
    if not src or mode(env.lfs, src) ~= "file" then
        os.remove(dst)
        return true
    end
    return Sleep.copyFile(src, dst)
end

function Sleep.mkdirs(env, ...)
    for _i, p in ipairs({ ... }) do
        if mode(env.lfs, p) ~= "directory" then
            -- create parents too
            local acc = ""
            for part in p:gmatch("[^/]+") do
                acc = acc .. "/" .. part
                if mode(env.lfs, acc) ~= "directory" then
                    local ok = env.lfs.mkdir(acc)
                    if not ok and mode(env.lfs, acc) ~= "directory" then return false, "could not create " .. acc end
                end
            end
        end
    end
    return true
end

--- Sorted file names in a folder that pass `accept` (default: supported pictures). Files only.
function Sleep.listPictures(env, dir)
    local names = {}
    if mode(env.lfs, dir) ~= "directory" then return names end
    for name in env.lfs.dir(dir) do
        if Core.isSupportedWallpaper(name) and mode(env.lfs, dir .. "/" .. name) == "file" then
            names[#names + 1] = name
        end
    end
    return names
end

function Sleep.listLibrary(env, paths)
    local names = Sleep.listPictures(env, paths.library)
    table.sort(names, Core.sortsBefore)
    return names
end

function Sleep.listChosen(env, paths)
    local names = Sleep.listPictures(env, paths.sleep)
    table.sort(names, function(a, b) return a:lower() < b:lower() end)
    return names
end

--- Copies a file through <dst>.part and renames it, so a power cut never leaves half a picture.
function Sleep.copyFile(src, dst)
    local input = io.open(src, "rb")
    if not input then return false, "cannot open " .. src end
    local part = dst .. ".part"
    local out = io.open(part, "wb")
    if not out then input:close() return false, "cannot write " .. dst end
    local total = 0
    while true do
        local chunk = input:read(65536)
        if not chunk then break end
        local ok = out:write(chunk)
        if not ok then
            input:close(); out:close(); os.remove(part)
            return false, "write failed (card full?)"
        end
        total = total + #chunk
    end
    input:close()
    out:close()
    -- the copy must be the size of the original
    local rf = io.open(part, "rb")
    local size = rf and rf:seek("end") or -1
    if rf then rf:close() end
    if size ~= total or total == 0 then
        os.remove(part)
        return false, "the copy came out the wrong size"
    end
    os.remove(dst)
    local ok, err = os.rename(part, dst)
    if not ok then os.remove(part) return false, tostring(err) end
    return true
end

--- Removes leftover .part files from the folders this app writes to.
function Sleep.sweepPartFiles(env, paths)
    local swept = 0
    for _i, dir in ipairs({ paths.library, paths.sleep, paths.sleep_wide, paths.wide, paths.pack, paths.thumbs }) do
        if mode(env.lfs, dir) == "directory" then
            for name in env.lfs.dir(dir) do
                if name:sub(-5) == ".part" and mode(env.lfs, dir .. "/" .. name) == "file" then
                    os.remove(dir .. "/" .. name)
                    swept = swept + 1
                end
            end
        end
    end
    return swept
end

--- Reads the settings this app cares about.
function Sleep.readSettings(env)
    local s = {}
    for _i, k in ipairs(Core.SETTING_KEYS) do s[k] = env.settings:readSetting(k) end
    return s
end

--- Makes the sleep folder hold exactly `want` (library names), copying from the library. Adds happen
-- first, so a copy that fails leaves the set as it was. A name in `want` that is missing from both the
-- library and the sleep folder cannot be satisfied and fails the call.
-- @treturn boolean ok
-- @treturn string|nil reason
function Sleep.commit(env, paths, want)
    local ok, err = Sleep.mkdirs(env, paths.sleep)
    if not ok then return false, err end
    local have = Sleep.listChosen(env, paths)
    local add, remove = Core.diff(have, want)
    for _i, name in ipairs(add) do
        local copied, why = Sleep.copyFile(paths.library .. "/" .. name, paths.sleep .. "/" .. name)
        if not copied then return false, why end
    end
    for _i, name in ipairs(remove) do
        os.remove(paths.sleep .. "/" .. name)
    end
    -- the landscape copies the Verta lock reads when the reader is in landscape
    local okw, errw = Sleep.mkdirs(env, paths.sleep_wide)
    if not okw then return false, errw end
    local portrait_only = readList(paths.wide .. "/.portrait-only")
    local have_w = Sleep.listPictures(env, paths.sleep_wide)
    local _add_w, remove_w = Core.diff(have_w, want)
    for _i, name in ipairs(remove_w) do os.remove(paths.sleep_wide .. "/" .. name) end
    for _i, name in ipairs(want) do
        local okc, why = Sleep.syncWide(env, paths, name, portrait_only)
        if not okc then return false, why end
    end
    -- anything else in the folder that is not a picture we manage (stray .part files)
    Sleep.sweepPartFiles(env, paths)
    return true
end

--- Copies every chosen picture again from the library (when it is still there), so pictures made again at
-- another size reach the sleep screen, and puts the landscape copies in step. Returns how many were copied.
function Sleep.refreshChosen(env, paths)
    -- Older installs only have .sleep. A startup upgrade does not go through Sleep.commit.
    local ok, err = Sleep.mkdirs(env, paths.sleep_wide)
    if not ok then return 0, err end
    local n = 0
    local portrait_only = readList(paths.wide .. "/.portrait-only")
    for _i, name in ipairs(Sleep.listChosen(env, paths)) do
        local src = paths.library .. "/" .. name
        if mode(env.lfs, src) == "file" then
            local copied, why = Sleep.copyFile(src, paths.sleep .. "/" .. name)
            if not copied then return n, why end
            n = n + 1
        end
        local synced, why = Sleep.syncWide(env, paths, name, portrait_only)
        if not synced then return n, why end
    end
    return n
end

--- Points the screensaver at the sleep folder. `prev` is what the store remembers of the settings from
-- before the first time (nil the first time). Returns the choice table (Core.choiceFor) and the `prev`
-- to remember.
function Sleep.applySettings(env, paths, n, prev)
    local s = Sleep.readSettings(env)
    local choice = Core.choiceFor(s, paths.sleep, n)
    local ours = s.screensaver_type == "random_image" and s.screensaver_dir == paths.sleep
    if not ours or not prev then
        prev = { values = {}, unset = {} }
        for _i, k in ipairs(Core.SETTING_KEYS) do
            if s[k] == nil then prev.unset[#prev.unset + 1] = k else prev.values[k] = s[k] end
        end
    else
        -- A key added to SETTING_KEYS after the takeover: remember it now, before it is changed.
        local known = {}
        for k in pairs(prev.values or {}) do known[k] = true end
        for _i, k in ipairs(prev.unset or {}) do known[k] = true end
        prev.values, prev.unset = prev.values or {}, prev.unset or {}
        for _i, k in ipairs(Core.SETTING_KEYS) do
            if not known[k] then
                if s[k] == nil then prev.unset[#prev.unset + 1] = k else prev.values[k] = s[k] end
            end
        end
    end
    for k, v in pairs(choice.values) do env.settings:saveSetting(k, v) end
    -- start the turns from the first picture
    env.settings:saveSetting("screensaver_cycle_index", 0)
    if env.settings.flush then env.settings:flush() end
    return choice, prev
end

--- Puts the sleep screen settings back as they were before wallpapers took over.
function Sleep.restoreSettings(env, prev)
    if not prev then return false end
    for k, v in pairs(prev.values or {}) do env.settings:saveSetting(k, v) end
    for _i, k in ipairs(prev.unset or {}) do env.settings:delSetting(k) end
    env.settings:saveSetting("screensaver_cycle_index", 0)
    if env.settings.flush then env.settings:flush() end
    return true
end

--- Removes every copy from the sleep folders (portrait and landscape).
function Sleep.clearSleepFolder(env, paths)
    for _i, name in ipairs(Sleep.listChosen(env, paths)) do os.remove(paths.sleep .. "/" .. name) end
    if mode(env.lfs, paths.sleep_wide) == "directory" then
        for _i, name in ipairs(Sleep.listPictures(env, paths.sleep_wide)) do
            os.remove(paths.sleep_wide .. "/" .. name)
        end
    end
end

--- Free bytes on the storage root, or nil when it cannot be told.
function Sleep.freeBytes(env)
    if env.free_bytes then return env.free_bytes(env.root) end
    local ok, util = pcall(require, "util")
    if not ok then return nil end
    local usage = util.diskUsage(env.root)
    return usage and usage.available or nil
end

return Sleep
