-- Core fixes arriving through the updater a reader already runs: tools/crossplay/core/run_update_e2e.sh, start A.
-- The live plugins are an older release's (no core fixes); its own updater unpacks and installs a
-- crossplay-plugins.zip built from this tree, with the fixed core files inside the crossplay plugin.
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-74s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function read(path)
    local fh = io.open(path, "rb")
    if not fh then return nil end
    local d = fh:read("*a")
    fh:close()
    return d
end
local function version(dir)
    return (read(dir .. "/crossplay.koplugin/crossplay_version.lua") or ""):match('return "([^"]+)"')
end

local plugins_dir = DataStorage:getDataDir() .. "/plugins"
local zip = os.getenv("CORE_ZIP")
local root = os.getenv("CROSSPLAY_ROOT")
local Updater = require("crossplay_updater")
local src = debug.getinfo(Updater.unpackZip, "S").source
local old = version(plugins_dir)
check("running the older release's own updater", src:find(plugins_dir, 1, true) ~= nil and old == os.getenv("CORE_FROM"), tostring(old) .. " " .. src)
check("the older release has no core folder", read(plugins_dir .. "/crossplay.koplugin/core/fixes.txt") == nil)

local res = Updater.unpackZip(zip, plugins_dir, false)
check("the update unpacks", res and res.ok ~= false and type(res.plugins) == "table", res and tostring(res.err))
local ok_i, err_i, done = Updater.install(plugins_dir, res.plugins or {})
local has_crossplay = false
for _, name in ipairs(done or {}) do has_crossplay = has_crossplay or name == "crossplay.koplugin" end
check("and installs, the crossplay plugin among them", ok_i == true and has_crossplay, tostring(err_i))
local core = plugins_dir .. "/crossplay.koplugin/core"
check("the new version is live", version(plugins_dir) == os.getenv("CORE_TO"), tostring(version(plugins_dir)))
check("the fixes arrived inside the plugin, as diffs (the driver's and the dispatcher's)",
    read(core .. "/diffs/frontend/device/pocketbook/device.lua.diff") == read(root .. "/plugins/crossplay.koplugin/core/diffs/frontend/device/pocketbook/device.lua.diff")
    and read(core .. "/diffs/frontend/dispatcher.lua.diff") ~= nil)
check("no whole-file copies any more", read(core .. "/frontend/device/pocketbook/device.lua") == nil)
check("with its list, loader and patch files", read(core .. "/fixes.txt") ~= nil and read(core .. "/loader.lua") ~= nil
    and read(core .. "/1-crossplay-core.lua") ~= nil and read(core .. "/8-crossplay-exit.lua") ~= nil)
check("nothing is in patches/ yet (the new plugin puts it there at its first start)",
    read(DataStorage:getPatchesDir() .. "/1-crossplay-core.lua") == nil)
check("no staging or old folders left behind", read(plugins_dir .. "/.crossplay-staging/crossplay.koplugin/main.lua") == nil
    and read(plugins_dir .. "/.crossplay-old/crossplay.koplugin/main.lua") == nil)
io.stderr:write(string.format("CORE UPDATE A %s\n", failed == 0 and "PASS" or ("FAIL " .. failed)))
UIManager:restartKOReader()
