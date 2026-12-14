--[[--
Core fixes, the rules (plain LuaJIT, KOReader's own): core/loader.lua and crossplay_core.lua.

    CORE_TMP=<empty dir> CORE_ROOT=<fork> [CORE_STAGED=<plugin dir staged by stage.sh> CORE_STOCK=<koreader dir>]
    luajit core_logic_test.lua
]]

local ROOT = assert(os.getenv("CORE_ROOT"))
local TMP = assert(os.getenv("CORE_TMP"))
local PLUGIN = ROOT .. "/plugins/crossplay.koplugin"

package.loaded["logger"] = { info = function() end, warn = function() end, dbg = function() end }
local Loader = assert(loadfile(PLUGIN .. "/core/loader.lua"))()
local Core = assert(loadfile(PLUGIN .. "/crossplay_core.lua"))()

local checks, failed = 0, 0
local function check(name, ok, detail)
    checks = checks + 1
    if not ok then failed = failed + 1 end
    print(string.format("CHECK %s %s%s", ok and "ok  " or "FAIL", name, (not ok and detail) and (" -- " .. tostring(detail)) or ""))
end

local function write(path, data)
    os.execute("mkdir -p '" .. path:match("^(.*)/[^/]+$") .. "'")
    local fh = assert(io.open(path, "wb"))
    fh:write(data)
    fh:close()
end
local function read(path)
    local fh = io.open(path, "rb")
    if not fh then return nil end
    local d = fh:read("*a")
    fh:close()
    return d
end

-- A stand-in hash (the real one is checked at the end, with KOReader's ffi/sha2).
local function fakehash(data)
    local sum = 0
    for i = 1, #data do sum = (sum * 31 + data:byte(i)) % 4294967296 end
    return string.format("%064x", sum)
end

local STOCK = "return { who = 'stock' }\n"
local FIXED = "return { who = 'fixed' }\n"

--- A core folder and a KOReader folder; returns what Loader.apply made of it.
local n = 0
local function case(o)
    n = n + 1
    local core, ko = TMP .. "/case" .. n .. "/core", TMP .. "/case" .. n .. "/ko"
    if o.fixes ~= false then
        write(core .. "/fixes.txt", o.fixes or ("# a comment\nmod/a   frontend/mod/a.lua   " .. fakehash(o.base or STOCK) .. "\n"))
    end
    if o.fixed ~= false then write(core .. "/frontend/mod/a.lua", o.fixed or FIXED) end
    if o.stock ~= false then write(ko .. "/frontend/mod/a.lua", o.stock or STOCK) end
    local preload, loaded = {}, o.loaded or {}
    local state = Loader.apply(core, {
        sha256 = fakehash, preload = preload, loaded = loaded,
        searchpath = function(module)
            local p = ko .. "/frontend/" .. module .. ".lua"
            return read(p) and p or nil
        end,
    })
    return state, preload
end

do
    local state, preload = case({})
    check("loader: KOReader's file is the base: the fixed file is registered", type(preload["mod/a"]) == "function")
    check("loader: and it is the fixed one", preload["mod/a"] and preload["mod/a"]().who == "fixed")
    check("loader: state says active", state.active["mod/a"] ~= nil and next(state.skipped) == nil)
    check("loader: one log line", #Loader.lines(state) == 1 and Loader.lines(state)[1]:find("the fixed file is in use", 1, true) ~= nil)
end
do
    local state, preload = case({ stock = "return { who = 'newer upstream' }\n" })
    check("loader: KOReader's file changed upstream: its own file is kept", preload["mod/a"] == nil)
    check("loader: and the reason names the update", tostring(state.skipped["mod/a"]):find("KOReader was updated", 1, true) ~= nil,
        state.skipped["mod/a"])
    check("loader: the log line says which file runs", Loader.lines(state)[1]:find("KOReader's own file is in use", 1, true) ~= nil)
end
do
    local state, preload = case({ fixed = false })
    check("loader: no fixed file: own file kept", preload["mod/a"] == nil and tostring(state.skipped["mod/a"]):find("missing", 1, true) ~= nil)
end
do
    local state, preload = case({ fixed = "return {{{ nope\n" })
    check("loader: a fixed file that does not parse is never registered",
        preload["mod/a"] == nil and tostring(state.skipped["mod/a"]):find("does not parse", 1, true) ~= nil, state.skipped["mod/a"])
end
do
    local state, preload = case({ stock = FIXED, base = STOCK })
    check("loader: KOReader's file already equals the fix: own file kept",
        preload["mod/a"] == nil and tostring(state.skipped["mod/a"]):find("already has this fix", 1, true) ~= nil, state.skipped["mod/a"])
end
do
    local state, preload = case({ stock = false })
    check("loader: no such KOReader file: nothing registered",
        preload["mod/a"] == nil and tostring(state.skipped["mod/a"]):find("not found", 1, true) ~= nil)
end
do
    local state, preload = case({ loaded = { ["mod/a"] = {} } })
    check("loader: module already loaded: too late, and said so",
        preload["mod/a"] == nil and tostring(state.skipped["mod/a"]):find("already loaded", 1, true) ~= nil)
end
do
    local state, preload = case({ fixes = false })
    check("loader: no fixes.txt: off, with a reason", state.error ~= nil and next(preload) == nil and #Loader.lines(state) == 1)
end
do
    local list = Loader.parse("# c\n\n  # indented\nmod/a  frontend/mod/a.lua  " .. string.rep("a", 64) .. "\n"
        .. "mod/b  frontend/mod/b.lua  abc\n"                                   -- short hash
        .. "mod/c  ../../etc/passwd  " .. string.rep("b", 64) .. "\n"           -- path walks out
        .. "only-two-fields  x\n"
        .. "mod/d\tfrontend/mod/d.lua\t" .. string.rep("C", 64) .. "\r\n")
    check("parse: comments, short hashes, walking paths and broken lines are dropped", #list == 2, #list)
    check("parse: hash is lowercased, tabs and CRLF are fine", list[2] and list[2].module == "mod/d" and list[2].base == string.rep("c", 64))
end

-- The fork's own list: every line names a file the fork has, and module and path agree.
do
    local list = Loader.parse(read(PLUGIN .. "/core/fixes.txt"))
    check("fixes.txt: at least one fix", #list >= 1, #list)
    local ok, why = true, nil
    for _, fix in ipairs(list) do
        if not read(ROOT .. "/" .. fix.path) then ok, why = false, fix.path .. " is not in the fork" end
        if fix.path ~= "frontend/" .. fix.module .. ".lua" then ok, why = false, fix.module .. " does not match " .. fix.path end
    end
    check("fixes.txt: each path is in the fork and matches its module", ok, why)
end

-- installShim
do
    local core, patches = TMP .. "/shim/core", TMP .. "/shim/home/patches"
    write(core .. "/" .. Core.SHIM, "-- one\n")
    local mk = function(dir) os.execute("mkdir -p '" .. dir .. "'") end
    local r1 = Core.installShim(core, patches, mk)
    check("shim: first time: installed, patches folder made", r1 == "installed" and read(patches .. "/" .. Core.SHIM) == "-- one\n", r1)
    check("shim: again: current", Core.installShim(core, patches, mk) == "current")
    write(core .. "/" .. Core.SHIM, "-- two\n")
    local r3 = Core.installShim(core, patches, mk)
    check("shim: plugin's copy changed: updated", r3 == "updated" and read(patches .. "/" .. Core.SHIM) == "-- two\n", r3)
    check("shim: no leftover temporary file", read(patches .. "/" .. Core.SHIM .. ".new") == nil)
    local r4, e4 = Core.installShim(core, TMP .. "/shim/nowhere/patches", nil)
    check("shim: cannot write: nil and a reason", r4 == nil and type(e4) == "string", e4)
    local r5, e5 = Core.installShim(TMP .. "/shim/empty", patches, mk)
    check("shim: plugin without the patch file: nil and a reason", r5 == nil and type(e5) == "string", e5)
end

-- plan
do
    local fixes = { { module = "device/pocketbook/device", path = "frontend/device/pocketbook/device.lua", base = "x" } }
    local M = "device/pocketbook/device"
    local function plan(o)
        return Core.plan({
            shim = o.shim, shim_err = o.shim_err, state = o.state, fixes = o.fixes or fixes,
            loaded = o.loaded or { [M] = {} }, sig = "sig1", restarted_sig = o.restarted_sig, patches_disabled = o.patches_disabled,
        })
    end
    local active = { active = { [M] = "/x" }, skipped = {}, order = { M } }
    local skipped = { active = {}, skipped = { [M] = "KOReader was updated" }, order = { M } }

    local p = plan({ shim = "installed" })
    check("plan: patch file just arrived on a PocketBook: one restart", p.restart == true and p.line:find("one restart", 1, true) ~= nil, p.line)
    p = plan({ shim = "installed", restarted_sig = "sig1" })
    check("plan: already restarted for this patch file: never twice", p.restart == false and p.line:find("not restarting twice", 1, true) ~= nil, p.line)
    p = plan({ shim = "installed", restarted_sig = "an older sig" })
    check("plan: a restart for an older patch file does not count", p.restart == true)
    p = plan({ shim = "installed", loaded = {} })
    check("plan: device that never loads the fixed file (emulator): no restart", p.restart == false and p.line:find("no fixed file is needed", 1, true) ~= nil, p.line)
    p = plan({ shim = "current", state = active })
    check("plan: fixed file in use: nothing to do, nothing to log", p.restart == false and p.line == nil)
    p = plan({ shim = "current", state = skipped })
    check("plan: loader kept KOReader's file (updated upstream): no restart", p.restart == false and p.line == nil)
    p = plan({ shim = "updated", state = active })
    check("plan: patch file text changed but the fix is in use: no restart", p.restart == false)
    p = plan({ shim = "current" })
    check("plan: patch file was there and did not run: no restart, said so", p.restart == false and p.line:find("did not run", 1, true) ~= nil, p.line)
    p = plan({ shim = "installed", patches_disabled = true })
    check("plan: patches switched off in KOReader: no restart, said so", p.restart == false and p.line:find("switched off", 1, true) ~= nil, p.line)
    p = plan({ shim = nil, shim_err = "could not write" })
    check("plan: patch file could not be written: off, with the reason", p.restart == false and p.line:find("could not write", 1, true) ~= nil, p.line)
    p = plan({ shim = "installed", fixes = {} })
    check("plan: no fixes in this version: nothing", p.restart == false)
end

-- The real thing: KOReader's sha256, the staged plugin folder and the stock KOReader of the test cache.
local staged, stock = os.getenv("CORE_STAGED"), os.getenv("CORE_STOCK")
if staged and stock then
    local preload = {}
    local state = Loader.apply(staged .. "/core", {
        sha256 = require("ffi/sha2").sha256, preload = preload, loaded = {},
        searchpath = function(module) return stock .. "/frontend/" .. module .. ".lua" end,
    })
    local M = "device/pocketbook/device"
    check("real: the Verta driver fix applies to this KOReader", state.active[M] ~= nil, state.skipped[M] or state.error)
    local src = preload[M] and debug.getinfo(preload[M], "S").source or ""
    check("real: and it is the staged copy", src:find("/core/frontend/device/pocketbook/device.lua", 1, true) ~= nil, src)
    check("real: the staged copy is the fork's file", read(staged .. "/core/frontend/device/pocketbook/device.lua") == read(ROOT .. "/frontend/device/pocketbook/device.lua"))
    check("real: and it carries the fix", (read(staged .. "/core/frontend/device/pocketbook/device.lua") or ""):find("wasHiddenByNetworkUI", 1, true) ~= nil)
else
    print("SKIP real checks (CORE_STAGED / CORE_STOCK not set)")
end

print(string.format("CORE LOGIC %s: %d checks, %d failed", failed == 0 and "PASS" or "FAIL", checks, failed))
os.exit(failed == 0 and 0 or 1)
