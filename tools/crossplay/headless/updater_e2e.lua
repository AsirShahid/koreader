-- Plugin OTA end to end, headless: the updater as shipped asks GitHub for the newest crossplay release,
-- downloads crossplay-plugins.zip, and swaps it over a copy of the 0.3.2 plugins from the Verta USB bundle.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/updater_e2e.lua SHOTS 300
-- Needs: OLD_PLUGINS=<dir holding the *.koplugin folders of an older release> (copied, never touched in place).
-- Checks the version it starts from against the bundle the Verta got (0.3.2); change EXPECT_FROM to reuse.
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local Updater = require("crossplay_updater")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-52s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function readVersion(dir)
    local f = io.open(dir .. "/crossplay.koplugin/crossplay_version.lua")
    local s = f and f:read("*a") or ""
    if f then f:close() end
    return s:match('return "([^"]+)"')
end

local src = os.getenv("OLD_PLUGINS")
local work = os.getenv("KO_HOME") .. "/updater-plugins"
os.execute("rm -rf '" .. work .. "' && mkdir -p '" .. work .. "' && cp -r '" .. src .. "'/*.koplugin '" .. work .. "'/")
local before = readVersion(work)
local expect = os.getenv("EXPECT_FROM") or "0.3.2"
check("starting from the older plugins", before == expect, "version=" .. tostring(before))

local rel = Updater.latest()
check("GitHub answers with a crossplay release", rel.ok, tostring(rel.version or rel.err))
check("newest release is newer than the device's", rel.ok and Updater.newer(rel.version, before),
    tostring(rel.version) .. " vs " .. tostring(before))

local got = rel.ok and Updater.fetch(rel, work) or { ok = false, err = "no release" }
check("download and unpack", got.ok, got.ok and table.concat(got.plugins, ",") or tostring(got.err))
if got.ok then
    local ok, err = Updater.install(work, got.plugins)
    check("swap into place", ok, err)
    local after = readVersion(work)
    check("installed version is the release", after == rel.version, "version=" .. tostring(after))
    check("audiobook plugin (not in the release) left alone",
        lfs.attributes(work .. "/audiobook.koplugin/main.lua", "mode") == "file")
    check("no staging left behind", lfs.attributes(work .. "/.crossplay-staging", "mode") == nil)
    local f = io.open(work .. "/crossplay.koplugin/crossplay_meter.lua")
    local s = f and f:read("*a") or ""
    if f then f:close() end
    check("0.3.3 fix present after update", s:find("driver gives no reading", 1, true) ~= nil)
end
io.stderr:write(failed == 0 and "UPDATER E2E PASS\n" or ("UPDATER E2E FAIL " .. failed .. "\n"))
UIManager:quit()
