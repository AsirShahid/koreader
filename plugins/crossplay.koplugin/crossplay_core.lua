--[[--
Core fixes, the plugin's side (CrossPlay, tier 3).

Some bugs are in KOReader's own files, where a plugin can only guess around them. Those are fixed in the file
itself, in this fork's git (the list: core/fixes.txt), and the fixed copies travel in this plugin's core/
folder, so they arrive with every CrossPlay update. KOReader's user-patch hook loads them before the device
driver starts: patches/1-crossplay-core.lua runs core/loader.lua, which uses a fixed copy only while
KOReader's own file is the one the fix was made from. An upstream KOReader update therefore never reverts a
fix (nothing in KOReader's folders is changed), and a fix never shadows a file upstream has since changed.

This module keeps the patch files in place and says what is in use. After the core patch file is first put
there (the first start after the CrossPlay update that brought it), KOReader has already loaded its own files,
so one restart is needed; `plan` asks for it once and never again for the same patch file and list of fixes.

Patch files (Core.PATCHES, each carried in core/): 1-crossplay-core.lua (the fixes, KOReader's "early" stage) and
8-crossplay-exit.lua (stops CrossPlay's background jobs at KOReader's "before exit" stage). One switched off by
hand in KOReader's Patch management (renamed to .disabled) stays off. One an older CrossPlay put there that this
version no longer carries is removed: KOReader runs every file in patches/, and an update only ever adds files.
Only files that carry CrossPlay's mark (Core.MARK) are ever removed.
]]

local logger = require("logger")

local Core = {
    SHIM = "1-crossplay-core.lua",
    PATCHES = { "1-crossplay-core.lua", "8-crossplay-exit.lua" },
    MARK = "Put here and kept current by the CrossPlay plugin",
    STATE = "crossplay/core_state",
}

local function readAll(path)
    local fh = io.open(path, "rb")
    if not fh then return nil end
    local data = fh:read("*a")
    fh:close()
    return data
end

--- What the patch file did at this start (nil when it did not run).
function Core.state()
    return package.loaded[Core.STATE]
end

--- Keeps <patches_dir>/<name> (default 1-crossplay-core.lua) the same as the plugin's copy.
-- @treturn string "current", "installed", "updated" or "disabled" (switched off in Patch management); or nil and why
function Core.installShim(core_dir, patches_dir, mkdir, name)
    name = name or Core.SHIM
    local want = readAll(core_dir .. "/" .. name)
    if not want then return nil, "the plugin has no " .. name end
    if readAll(patches_dir .. "/" .. name .. ".disabled") ~= nil then return "disabled" end
    local dest = patches_dir .. "/" .. name
    local have = readAll(dest)
    if have == want then return "current" end
    if mkdir then mkdir(patches_dir) end
    local tmp = dest .. ".new"
    local fh, err = io.open(tmp, "wb")
    if not fh then return nil, "could not write " .. tmp .. ": " .. tostring(err) end
    fh:write(want)
    fh:close()
    local ok, rerr = os.rename(tmp, dest)
    if not ok then
        os.remove(tmp)
        return nil, "could not put " .. dest .. " in place: " .. tostring(rerr)
    end
    return have and "updated" or "installed"
end

--- Removes CrossPlay patch files (N-crossplay-*.lua, switched off or not) that this version does not carry.
-- `entries` lists the folder (tests); default: the folder's files. Returns the names removed.
function Core.pruneRetired(patches_dir, entries)
    if not entries then
        entries = {}
        local ok, lfs = pcall(require, "libs/libkoreader-lfs")
        if ok and lfs.attributes(patches_dir, "mode") == "directory" then
            for e in lfs.dir(patches_dir) do entries[#entries + 1] = e end
        end
    end
    local keep = {}
    for _, n in ipairs(Core.PATCHES) do keep[n] = true end
    local removed = {}
    for _, e in ipairs(entries) do
        local base = e:match("^(%d+%-crossplay%-[%w_%-]+%.lua)")
        if base and not keep[base] then
            local path = patches_dir .. "/" .. e
            local body = readAll(path)
            if body and body:find(Core.MARK, 1, true) and os.remove(path) then removed[#removed + 1] = e end
        end
    end
    table.sort(removed)
    return removed
end

--- Decides what this start has to do. Pure: everything it looks at is passed in.
-- @tparam table a { shim = result of installShim, shim_err, state = Core.state(), fixes = Loader.parse(...),
--                   loaded = package.loaded, sig = signature of patch file + fixes, restarted_sig = setting,
--                   patches_disabled = bool }
-- @treturn table { restart = bool, line = string for the log }
function Core.plan(a)
    local fixes = a.fixes or {}
    if #fixes == 0 then return { restart = false, line = "CrossPlay CORE no fixes in this version" } end
    if not a.shim then
        return { restart = false, line = "CrossPlay CORE off: " .. tostring(a.shim_err or "the patch file is not in place") }
    end
    if a.shim == "disabled" then
        return { restart = false, line = "CrossPlay CORE off: its patch file is switched off in KOReader (Patch management)" }
    end
    local state = a.state
    -- A fix waits for a restart when KOReader runs its own copy of that file right now, and the patch file
    -- has not had its say about it at this start.
    local waiting = {}
    for _, fix in ipairs(fixes) do
        local decided = state and (state.active[fix.module] or state.skipped[fix.module])
        if not decided and a.loaded[fix.module] ~= nil then waiting[#waiting + 1] = fix.module end
    end
    if #waiting == 0 then
        if state then return { restart = false, line = nil } end -- the loader logged each fix at start
        return { restart = false, line = "CrossPlay CORE patch file " .. a.shim .. "; no fixed file is needed on this device" }
    end
    local names = table.concat(waiting, ", ")
    if a.patches_disabled then
        return { restart = false, line = "CrossPlay CORE off: patches are switched off in KOReader (Patch management); waiting: " .. names }
    end
    if a.shim == "current" then
        -- The patch file was there at start and still did not run: KOReader skipped it, or it failed.
        return { restart = false, line = "CrossPlay CORE off: the patch file did not run at this start; waiting: " .. names }
    end
    if a.restarted_sig == a.sig then
        return { restart = false, line = "CrossPlay CORE patch file " .. a.shim .. " again after a restart for it; not restarting twice; waiting: " .. names }
    end
    return { restart = true, line = "CrossPlay CORE patch file " .. a.shim .. "; one restart to bring in: " .. names }
end

--- Runs once per start, from the plugin's init. `restart` is called (later, by the caller's own means) when
-- one restart is needed. Returns the plan.
function Core.check(plugin_dir, settings, save, restart)
    local core_dir = plugin_dir .. "/core"
    local Loader = assert(loadfile(core_dir .. "/loader.lua"))()
    local fixes_text = readAll(core_dir .. "/fixes.txt") or ""
    local DataStorage = require("datastorage")
    local patches_dir = DataStorage:getPatchesDir()
    local mk = function(dir) require("util").makePath(dir) end
    local shim, shim_err = Core.installShim(core_dir, patches_dir, mk)
    for _, name in ipairs(Core.PATCHES) do
        if name ~= Core.SHIM then
            local r, e = Core.installShim(core_dir, patches_dir, mk, name)
            if not r then logger.warn("CrossPlay CORE patch file " .. name .. ": " .. tostring(e))
            elseif r ~= "current" then logger.info("CrossPlay CORE patch file " .. name .. ": " .. r) end
        end
    end
    for _, e in ipairs(Core.pruneRetired(patches_dir)) do
        logger.info("CrossPlay CORE removed a patch file this version no longer carries: " .. e)
    end
    local sig = require("ffi/sha2").sha256((readAll(core_dir .. "/" .. Core.SHIM) or "") .. fixes_text)
    local ok_up, userpatch = pcall(require, "userpatch")
    local plan = Core.plan({
        shim = shim, shim_err = shim_err,
        state = Core.state(),
        fixes = Loader.parse(fixes_text),
        loaded = package.loaded,
        sig = sig,
        restarted_sig = settings.core_restarted_sig,
        patches_disabled = ok_up and type(userpatch.arePatchesDisabled) == "function" and userpatch.arePatchesDisabled() or false,
    })
    if plan.line then logger.info(plan.line) end
    if plan.restart then
        -- Remember it first: whatever happens next, this patch file never asks for a second restart.
        settings.core_restarted_sig = sig
        save()
        restart()
    end
    return plan
end

return Core
