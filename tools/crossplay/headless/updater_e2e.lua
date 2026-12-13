-- Plugin OTA end to end, headless: the updater as shipped asks GitHub for the newest crossplay release,
-- downloads crossplay-plugins.zip, and swaps it over a copy of the 0.3.2 plugins from the Verta USB bundle.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/updater_e2e.lua SHOTS 300
-- Needs: OLD_PLUGINS=<dir holding the *.koplugin folders of an older release> (copied, never touched in place).
-- Checks the version it starts from against the bundle the Verta got (0.3.2); change EXPECT_FROM to reuse.
-- OLD_UPDATER=1 runs the older release's own updater (the code a device updates with). 0.3.8+ also checks Kinda and
-- Bookshelf arrive with their .crossplay-thirdparty markers.
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local src = os.getenv("OLD_PLUGINS")
-- OLD_UPDATER=1: run the updater shipped in OLD_PLUGINS (what the device actually runs when it updates),
-- not this tree's.
if os.getenv("OLD_UPDATER") == "1" then
    package.path = src .. "/crossplay.koplugin/?.lua;" .. package.path
    package.loaded["crossplay_updater"] = nil
    package.loaded["crossplay_net"] = nil
end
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

local work = os.getenv("KO_HOME") .. "/updater-plugins"
os.execute("rm -rf '" .. work .. "' && mkdir -p '" .. work .. "' && cp -r '" .. src .. "'/*.koplugin '" .. work .. "'/")
local before = readVersion(work)
local expect = os.getenv("EXPECT_FROM") or "0.3.2"
check("starting from the older plugins", before == expect, "version=" .. tostring(before))
if os.getenv("OLD_UPDATER") == "1" then
    local info = debug.getinfo(Updater.newer, "S").source
    check("running the old plugins' own updater", info:find(src, 1, true) ~= nil, info)
end

local rel = Updater.latest()
check("GitHub answers with a crossplay release", rel.ok, tostring(rel.version or rel.err))
check("newest release is newer than the device's", rel.ok and Updater.newer(rel.version, before),
    tostring(rel.version) .. " vs " .. tostring(before))

-- The shipped bundles contain no audiobook plugin; make one so the "not in the release"
-- check has something to preserve (it used to depend on the caller's bundle).
do
    local d = work .. "/audiobook.koplugin"
    local f = io.open(d .. "/main.lua")
    if f then f:close() else
        lfs.mkdir(d)
        local w = io.open(d .. "/main.lua", "w")
        w:write("-- fixture: a plugin the release does not ship\nreturn { name = \"audiobook\" }\n")
        w:close()
    end
end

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
    -- 0.3.8 and later carry the home-screen plugins (thirdparty.txt "ota").
    if Updater.newer(rel.version, "0.3.7") then
        for _i, p in ipairs({ "kinda", "bookshelf" }) do
            local m = io.open(work .. "/" .. p .. ".koplugin/.crossplay-thirdparty")
            local marker = m and m:read("*l") or ""
            if m then m:close() end
            check(p .. " installed with its marker",
                lfs.attributes(work .. "/" .. p .. ".koplugin/main.lua", "mode") == "file" and marker:find(p, 1, true) ~= nil, marker)
        end
        check("home-screen module installed", lfs.attributes(work .. "/crossplay.koplugin/crossplay_home.lua", "mode") == "file")
        check("books module installed", lfs.attributes(work .. "/crossplay.koplugin/crossplay_books.lua", "mode") == "file")
    end
end
io.stderr:write(failed == 0 and "UPDATER E2E PASS\n" or ("UPDATER E2E FAIL " .. failed .. "\n"))
UIManager:quit()
