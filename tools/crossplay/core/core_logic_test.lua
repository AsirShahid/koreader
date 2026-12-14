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

local STOCK = "local M = {}\nfunction M.a() return 1 end\nfunction M.who() return 'stock' end\nreturn M\n"
local FIXED = "local M = {}\nfunction M.a() return 1 end\nfunction M.who() return 'fixed' end\nreturn M\n"
local DIFF = "diff --git a/frontend/mod/a.lua b/frontend/mod/a.lua\nindex 1..2 100644\n--- a/frontend/mod/a.lua\n+++ b/frontend/mod/a.lua\n"
    .. "@@ -2,3 +2,3 @@\n function M.a() return 1 end\n-function M.who() return 'stock' end\n+function M.who() return 'fixed' end\n return M\n"

--- A core folder and a KOReader folder; returns what Loader.apply made of it.
local n = 0
local function case(o)
    n = n + 1
    local core, ko = TMP .. "/case" .. n .. "/core", TMP .. "/case" .. n .. "/ko"
    if o.fixes ~= false then
        write(core .. "/fixes.txt", o.fixes or ("# a comment\nmod/a   frontend/mod/a.lua   " .. fakehash(o.base or STOCK) .. "\n"))
    end
    if o.diff ~= false then write(core .. "/diffs/frontend/mod/a.lua.diff", o.diff or DIFF) end
    if o.stock ~= false then write(ko .. "/frontend/mod/a.lua", o.stock or STOCK) end
    local preload, loaded = {}, o.loaded or {}
    local state = Loader.apply(core, {
        sha256 = fakehash, preload = preload, loaded = loaded,
        searchpath = function(module)
            local p = ko .. "/frontend/" .. module .. ".lua"
            return read(p) and p or nil
        end,
    })
    return state, preload, ko .. "/frontend/mod/a.lua"
end
local function reason(state) return tostring(state.skipped["mod/a"]) end

do
    local state, preload, path = case({})
    check("loader: KOReader's file is the base: the fixed module is registered", type(preload["mod/a"]) == "function")
    check("loader: and it is the fixed code", preload["mod/a"] and preload["mod/a"]().who() == "fixed")
    check("loader: the rest of KOReader's file is kept", preload["mod/a"] and preload["mod/a"]().a() == 1)
    check("loader: under KOReader's own file name (tracebacks point at the real file)",
        preload["mod/a"] and debug.getinfo(preload["mod/a"], "S").source == "@" .. path)
    check("loader: state says active, 1 block, not on a newer file", state.active["mod/a"] ~= nil and state.blocks["mod/a"] == 1
        and not state.newer["mod/a"] and next(state.skipped) == nil)
    local line = Loader.lines(state)[1] or ""
    check("loader: one log line, as the device-log watcher reads it", #Loader.lines(state) == 1
        and line:find("CrossPlay CORE mod/a: the fixed file is in use", 1, true) == 1 and line:find("(1 block)", 1, true) ~= nil, line)
end
do
    local state, preload = case({ stock = "-- upstream moved on\n" .. STOCK .. "-- and here\n" })
    check("loader: upstream edited elsewhere in the file: the fix still applies (item 67)", preload["mod/a"] and preload["mod/a"]().who() == "fixed",
        reason(state))
    check("loader: and the log says it is a newer file than the fix was made on", state.newer["mod/a"] == true
        and (Loader.lines(state)[1] or ""):find("newer KOReader file", 1, true) ~= nil, Loader.lines(state)[1])
end
do
    local state, preload = case({ stock = STOCK:gsub("return 1 end", "return 2 end") })
    check("loader: upstream changed the code where the fix goes (its context): KOReader's own file is kept",
        preload["mod/a"] == nil and reason(state):find("changed where this fix goes", 1, true) ~= nil, reason(state))
    check("loader: the log line says which file runs", (Loader.lines(state)[1] or ""):find("KOReader's own file is in use", 1, true) ~= nil)
end
do
    local state, preload = case({ stock = STOCK .. "function M.a() return 1 end\nfunction M.who() return 'stock' end\nreturn M\n" })
    check("loader: a block that is in the file twice is never applied (ambiguous)",
        preload["mod/a"] == nil and reason(state):find("more than once", 1, true) ~= nil, reason(state))
end
do
    local state, preload = case({ stock = FIXED, base = STOCK })
    check("loader: KOReader's file already has the fix: own file kept, said so",
        preload["mod/a"] == nil and reason(state):find("already has this fix", 1, true) ~= nil, reason(state))
end
do
    local state, preload = case({ diff = false })
    check("loader: no diff: own file kept", preload["mod/a"] == nil and reason(state):find("missing", 1, true) ~= nil, reason(state))
end
do
    local state, preload = case({ diff = DIFF:gsub("@@ %-2,3 %+2,3 @@", "@@ -2,5 +2,3 @@") })
    check("loader: a broken diff (hunk shorter than its header) is never applied",
        preload["mod/a"] == nil and reason(state):find("broken", 1, true) ~= nil, reason(state))
end
do
    local state, preload = case({ diff = DIFF:gsub("%+function M.who%(%) return 'fixed' end", "+function M.who( {{{ nope") })
    check("loader: a result that does not parse is never registered",
        preload["mod/a"] == nil and reason(state):find("does not parse", 1, true) ~= nil, reason(state))
end
do
    local state, preload = case({ stock = false })
    check("loader: no such KOReader file: nothing registered", preload["mod/a"] == nil and reason(state):find("not found", 1, true) ~= nil)
end
do
    local state, preload = case({ loaded = { ["mod/a"] = {} } })
    check("loader: module already loaded: too late, and said so",
        preload["mod/a"] == nil and reason(state):find("already loaded", 1, true) ~= nil)
end
do
    local state, preload = case({ fixes = false })
    check("loader: no fixes.txt: off, with a reason", state.error ~= nil and next(preload) == nil and #Loader.lines(state) == 1)
end
-- parseDiff and applyBlocks
do
    local b = Loader.parseDiff("--- a/x\n+++ b/x\n@@ -1,2 +1,2 @@\n a\n-b\n+B\n@@ -10 +10,2 @@\n j\n+k\n")
    check("diff: two hunks; a count left out means 1", b and #b == 2 and b[1].old == "a\nb\n" and b[1].new == "a\nB\n"
        and b[2].old == "j\n" and b[2].new == "j\nk\n", b and #b)
    b = Loader.parseDiff("@@ -1,2 +1,2 @@\n a\n-b\n\\ No newline at end of file\n+B\n\\ No newline at end of file\n")
    check("diff: 'No newline at end of file' on each side", b and b[1].old == "a\nb" and b[1].new == "a\nB", b and b[1].old)
    b = Loader.parseDiff("@@ -1,3 +1,3 @@\n a\n\n-c\n+C\n")
    check("diff: an empty context line whose space was trimmed", b and b[1].old == "a\n\nc\n" and b[1].new == "a\n\nC\n")
    local nb, why = Loader.parseDiff("@@ -1,3 +1,3 @@\n a\n-b\n+B\n")
    check("diff: a hunk shorter than its header: nil and why", nb == nil and type(why) == "string", why)
    check("diff: no hunks: nil", Loader.parseDiff("just text\n") == nil)
    local out = Loader.applyBlocks("1\n2\n3\n4\n", { { old = "1\n2\n", new = "1\nX\n" }, { old = "3\n4\n", new = "3\nY\n" } })
    check("apply: blocks next to each other are fine", out == "1\nX\n3\nY\n", out)
    local o2, w2 = Loader.applyBlocks("1\n2\n3\n", { { old = "1\n2\n", new = "A\n" }, { old = "2\n3\n", new = "B\n" } })
    check("apply: overlapping blocks are refused", o2 == nil and w2 == "changed", w2)
    local o3, w3 = Loader.applyBlocks("aaa\n", { { old = "aa", new = "b" } })
    check("apply: overlapping matches of one block count as twice", o3 == nil and w3 == "twice", w3)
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
        if not read(Loader.diffPath(PLUGIN .. "/core", fix.path)) then ok, why = false, fix.path .. " has no diff" end
    end
    check("fixes.txt: each path is in the fork, matches its module and has its diff", ok, why)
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
    -- Switched off by hand in KOReader's Patch management (it renames the file to .disabled): stays off.
    os.remove(patches .. "/" .. Core.SHIM)
    write(patches .. "/" .. Core.SHIM .. ".disabled", "-- two\n")
    check("shim: switched off in Patch management: left off, not put back", Core.installShim(core, patches, mk) == "disabled"
        and read(patches .. "/" .. Core.SHIM) == nil)
    write(core .. "/8-crossplay-exit.lua", "-- exit\n")
    check("shim: another patch file by name", Core.installShim(core, patches, mk, "8-crossplay-exit.lua") == "installed"
        and read(patches .. "/8-crossplay-exit.lua") == "-- exit\n")
end
-- Retired patch files: only CrossPlay's own (named N-crossplay-*.lua and carrying the mark) that this version lacks.
do
    local dir = TMP .. "/prune"
    local mark = "-- " .. Core.MARK .. "\n"
    local files = {
        ["1-crossplay-core.lua"] = mark, ["8-crossplay-exit.lua.disabled"] = mark,
        ["3-crossplay-old.lua"] = mark, ["5-crossplay-older.lua.disabled"] = mark,
        ["4-crossplay-mine.lua"] = "-- my own patch\n", ["2-other.lua"] = mark,
    }
    local entries = { ".", ".." }
    for name, body in pairs(files) do write(dir .. "/" .. name, body) entries[#entries + 1] = name end
    local removed = Core.pruneRetired(dir, entries)
    check("prune: an older CrossPlay's patch files are removed, switched off or not", #removed == 2 and removed[1] == "3-crossplay-old.lua"
        and removed[2] == "5-crossplay-older.lua.disabled" and read(dir .. "/3-crossplay-old.lua") == nil, table.concat(removed, ","))
    check("prune: this version's own are kept, also when switched off", read(dir .. "/1-crossplay-core.lua") ~= nil
        and read(dir .. "/8-crossplay-exit.lua.disabled") ~= nil)
    check("prune: a file without CrossPlay's mark is never removed", read(dir .. "/4-crossplay-mine.lua") ~= nil and read(dir .. "/2-other.lua") ~= nil)
end
-- The plugin's own patch files: all there and all marked (or pruning would not know them).
do
    local ok, why = true, nil
    for _, name in ipairs(Core.PATCHES) do
        local body = read(PLUGIN .. "/core/" .. name)
        if not body then ok, why = false, name .. " missing" elseif not body:find(Core.MARK, 1, true) then ok, why = false, name .. " has no mark" end
        if not name:match("^%d+%-crossplay%-[%w_%-]+%.lua$") then ok, why = false, name .. " is not named N-crossplay-*.lua" end
    end
    check("patch files: each the plugin keeps is in core/, named N-crossplay-*.lua and marked", ok, why)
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
    p = plan({ shim = "disabled" })
    check("plan: its patch file switched off in Patch management: no restart, said so", p.restart == false
        and p.line:find("Patch management", 1, true) ~= nil, p.line)
end

-- The real thing: KOReader's sha256, the staged plugin folder and the stock KOReader of the test cache (the fork's base).
local staged, stock = os.getenv("CORE_STAGED"), os.getenv("CORE_STOCK")
if staged and stock then
    local preload = {}
    local state = Loader.apply(staged .. "/core", {
        sha256 = require("ffi/sha2").sha256, preload = preload, loaded = {},
        searchpath = function(module) return stock .. "/frontend/" .. module .. ".lua" end,
    })
    for _, fix in ipairs(Loader.parse(read(PLUGIN .. "/core/fixes.txt"))) do
        local M = fix.module
        check("real: the " .. M .. " fix applies to this KOReader", state.active[M] ~= nil, state.skipped[M] or state.error)
        local blocks = Loader.parseDiff(read(Loader.diffPath(staged .. "/core", fix.path)))
        local fixed = blocks and Loader.applyBlocks(read(stock .. "/" .. fix.path), blocks)
        local is_base = require("ffi/sha2").sha256(read(stock .. "/" .. fix.path) or "") == fix.base
        check("real: " .. M .. ": 'newer' is said exactly when this KOReader's file is not the fix's base",
            state.active[M] ~= nil and (not state.newer[M]) == is_base)
        if is_base then
            check("real: " .. M .. ": what the reader loads is the fork's file byte for byte", fixed ~= nil and fixed == read(ROOT .. "/" .. fix.path))
        else
            -- A newer nightly (CI fetches the newest): upstream's other changes stay, and every fixed block is in.
            local all = fixed ~= nil
            for _i, blk in ipairs(blocks or {}) do
                if not (fixed and fixed:find(blk.new, 1, true)) then all = false end
            end
            check("real: " .. M .. ": on this newer KOReader file, every fixed block is in what the reader loads", all)
            print("NOTE " .. M .. ": this KOReader's file is newer than the fix's base; the fix applies to it")
        end
        check("real: " .. M .. ": registered under KOReader's own file", preload[M] and debug.getinfo(preload[M], "S").source == "@" .. stock .. "/" .. fix.path)
    end
    local drv = read(ROOT .. "/frontend/device/pocketbook/device.lua") or ""
    check("real: the driver fix is the network-UI one", drv:find("wasHiddenByNetworkUI", 1, true) ~= nil)
else
    print("SKIP real checks (CORE_STAGED / CORE_STOCK not set)")
end

print(string.format("CORE LOGIC %s: %d checks, %d failed", failed == 0 and "PASS" or "FAIL", checks, failed))
os.exit(failed == 0 and 0 or 1)
