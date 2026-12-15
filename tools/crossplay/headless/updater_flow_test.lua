-- CrossPlay "Check for CrossPlay updates" flow with third-party plugins, headless (GitHub and the download
-- stubbed; the plugins folder is a temp folder, never the real one).
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/updater_flow_test.lua SHOTS 90
local UIManager = require("ui/uimanager")
local FM = require("apps/filemanager/filemanager")
local NetworkMgr = require("ui/network/manager")
local Trapper = require("ui/trapper")
local util = require("util")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-60s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function write(path, text)
    util.makePath(path:match("^(.*)/[^/]+$"))
    local fh = assert(io.open(path, "w"))
    fh:write(text)
    fh:close()
end
local function plugin(dir, name, version, marker)
    write(dir .. "/" .. name .. ".koplugin/_meta.lua", 'return { version = "' .. version .. '" }\n')
    write(dir .. "/" .. name .. ".koplugin/main.lua", "-- " .. name .. " " .. version .. "\nreturn {}\n")
    if marker then write(dir .. "/" .. name .. ".koplugin/.crossplay-thirdparty", "o/r v" .. version .. "\n") end
end

local root = os.getenv("KO_SHOTS") .. "/flow"
ffiutil.purgeDir(root)
local pd = root .. "/plugins"
plugin(pd, "fakeown", "1.0.0")
plugin(pd, "kinda", "9.9.9") -- updated itself past the pinned copy
local cp = FM.instance.crossplay
cp.pluginsDir = function() return pd end

local Updater = require("crossplay_updater")
Updater.latest = function()
    return { ok = true, version = "9.0.0", tag = "crossplay-v9.0.0", url = "http://127.0.0.1:9/none", notes = "test", bytes = 10 }
end
Updater.fetch = function(_rel, dir)
    plugin(dir .. "/.crossplay-staging", "fakeown", "2.0.0")
    plugin(dir .. "/.crossplay-staging", "kinda", "2.5.0", true)
    plugin(dir .. "/.crossplay-staging", "bookshelf", "6.9.0", true)
    return { ok = true, plugins = { "fakeown.koplugin", "kinda.koplugin", "bookshelf.koplugin" } }
end
NetworkMgr.runWhenOnline = function(_self, cb) cb() end
Trapper.confirm = function() return true end
local texts = {}
local restarts = 0
local orig_restart = UIManager.restartKOReader
UIManager.restartKOReader = function(self) restarts = restarts + 1 end
local orig_show = UIManager.show
UIManager.show = function(self, w, ...)
    if type(w) == "table" and type(w.text) == "string" then texts[#texts + 1] = w.text end
    return orig_show(self, w, ...)
end

local ok, err = pcall(cp.checkForUpdates, cp)
check("checkForUpdates ran", ok, tostring(err))
UIManager:scheduleIn(8, function()
    local last = texts[#texts] or ""
    check("result box lists what was installed", last:find("CrossPlay 9.0.0 installed (fakeown.koplugin, bookshelf.koplugin)", 1, true) ~= nil, last:gsub("\n", " | "))
    check("result box says the newer Kinda was kept", last:find("Kept your newer copy of kinda.koplugin", 1, true) ~= nil)
    check("update restarts KOReader on its own (no Restart prompt)", restarts == 1
        and last:find("Restarting KOReader", 1, true) ~= nil
        and last:find("Restart KOReader to use it?", 1, true) == nil, "restarts=" .. restarts .. " text=" .. last:gsub("\n", " | "))
    local function ver(name)
        local fh = io.open(pd .. "/" .. name .. ".koplugin/main.lua")
        local t = fh and fh:read("*a") or ""
        if fh then fh:close() end
        return t:match("^%-%- %S+ (%S+)")
    end
    check("own plugin updated", ver("fakeown") == "2.0.0", ver("fakeown"))
    check("Kinda 9.9.9 kept", ver("kinda") == "9.9.9", ver("kinda"))
    check("Bookshelf installed", ver("bookshelf") == "6.9.0", ver("bookshelf"))
    local dis = G_reader_settings:readSetting("plugins_disabled") or {}
    check("Bookshelf disabled for the restart (Kinda is home)", dis.bookshelf == true, tostring(dis.bookshelf))
    check("no staging left", lfs.attributes(pd .. "/.crossplay-staging", "mode") == nil)
    ffiutil.purgeDir(root)
    io.stderr:write(failed == 0 and "UPDATER FLOW PASS\n" or ("UPDATER FLOW FAIL " .. failed .. "\n"))
    UIManager:quit()
end)
