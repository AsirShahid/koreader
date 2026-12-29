-- CrossPlay core updates go only to the KOReader package they were built for: a Kobo never stages the Verta's
-- PocketBook core, and each reader is pointed at its own koreader-ota*.json (GitHub and the download stubbed).
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/updater_platform_test.lua SHOTS 60
local UIManager = require("ui/uimanager")
local util = require("util")
local ffiutil = require("ffi/util")

local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    io.stderr:write(string.format("CHECK %-60s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

local Updater = require("crossplay_updater")
local Net = require("crossplay_net")
local H = "https://github.com/AsirShahid/koreader/releases/download/crossplay-v9.0.0/" -- never fetched: every download below is stubbed

local PB = "v2026.07.2-411-g0fddd7f_2026-12-12_pocketbookhf"
local KOBO = "v2026.07.2-411-g0fddd7f_2026-12-12_kobo"
local KOBO5 = "v2026.07.2-411-g0fddd7f_2026-12-12_kobov5"

check("platform of a PocketBook stamp", Updater.revPlatform(PB) == "pocketbookhf", tostring(Updater.revPlatform(PB)))
check("platform of a Kobo stamp", Updater.revPlatform(KOBO) == "kobo", tostring(Updater.revPlatform(KOBO)))
check("platform of a Kobo v5 stamp", Updater.revPlatform(KOBO5) == "kobov5", tostring(Updater.revPlatform(KOBO5)))
check("no platform in a bare version", Updater.revPlatform("v2026.07.2") == nil)
check("trailing newline ignored", Updater.revPlatform(KOBO .. "\n") == "kobo")
check("PocketBook asset keeps its name", Updater.otaAssetName("pocketbookhf") == "koreader-ota.json")
check("Kobo asset name", Updater.otaAssetName("kobo") == "koreader-ota-kobo.json")
check("no asset without a platform", Updater.otaAssetName(nil) == nil)
check("Kobo refuses a PocketBook core", not Updater.otaFits({ version = PB }, KOBO))
check("Kobo 4.x refuses a Kobo v5 core", not Updater.otaFits({ version = KOBO5 }, KOBO))
check("Kobo takes a newer Kobo core", Updater.otaFits({ version = "v2026.07.2-464-g02980a8_2026-12-28_kobo" }, KOBO))
check("Verta takes a newer PocketBook core", Updater.otaFits({ version = "v2026.07.2-464-g02980a8_2026-12-28_pocketbookhf" }, PB))
check("a reader with no stamp takes none", not Updater.otaFits({ version = PB }, ""))
check("headless KOReader reads its own stamp", Updater.revPlatform(Updater.currentRev()) == "linux", Updater.currentRev())

-- latest(): each reader is pointed at its own core description.
local releases = {
    { tag_name = "crossplay-v9.0.0", body = "notes", assets = {
        { name = "crossplay-plugins.zip", browser_download_url = H .. "p.zip", size = 10 },
        { name = "koreader-ota.json", browser_download_url = H .. "pb.json" },
        { name = "koreader-ota-kobo.json", browser_download_url = H .. "kobo.json" },
        { name = "koreader-ota-kobov5.json", browser_download_url = H .. "kobov5.json" },
    } },
}
local real_getJSON, real_rev, real_download = Net.getJSON, Updater.currentRev, Net.download
Net.getJSON = function() return releases end
local function latestOn(rev)
    Updater.currentRev = function() return rev end
    return Updater.latest()
end
local r = latestOn(KOBO)
check("Kobo: release found", r.ok == true and r.version == "9.0.0", tostring(r.err))
check("Kobo: points at koreader-ota-kobo.json", r.ota_url == H .. "kobo.json", tostring(r.ota_url))
r = latestOn(KOBO5)
check("Kobo v5: points at koreader-ota-kobov5.json", r.ota_url == H .. "kobov5.json", tostring(r.ota_url))
r = latestOn(PB)
check("Verta: still points at koreader-ota.json", r.ota_url == H .. "pb.json", tostring(r.ota_url))
r = latestOn("v2026.07.2-411-g0fddd7f_2026-12-12_linux")
check("emulator: plugins offered, no core description", r.ok == true and r.ota_url == nil, tostring(r.ota_url))
releases[1].assets[4] = nil -- a release made before Kobo support: only koreader-ota.json
releases[1].assets[3] = nil
r = latestOn(KOBO)
check("Kobo on an older release: plugins only, no PocketBook core", r.ok == true and r.ota_url == nil, tostring(r.ota_url))

-- stageKoreaderOta refuses another package before any download.
local downloads = 0
Net.download = function() downloads = downloads + 1; return false, "stubbed" end
local dir = os.getenv("KO_SHOTS") .. "/ota-platform"
ffiutil.purgeDir(dir)
Updater.currentRev = function() return KOBO end
local ok_s, why = Updater.stageKoreaderOta({ version = PB, url = H .. "pb.tar.xz", sha256 = "00" }, dir)
check("Kobo: PocketBook core not staged, nothing downloaded", ok_s == false and downloads == 0, tostring(why))
check("Kobo: the reason names the mismatch", type(why) == "string" and why:find("not for this reader", 1, true) ~= nil, tostring(why))
ok_s = Updater.stageKoreaderOta({ version = "v2026.07.2-464-g02980a8_2026-12-28_kobo", url = H .. "k.tar.xz", sha256 = "00" }, dir)
check("Kobo: its own core goes on to the download", downloads == 1, "downloads=" .. downloads)
check("nothing left in the ota folder", not util.fileExists(dir .. "/update.tar.xz"))
Updater.currentRev = function() return PB end
ok_s = Updater.stageKoreaderOta({ version = KOBO, url = H .. "k.tar.xz", sha256 = "00" }, dir)
check("Verta: Kobo core not staged", ok_s == false and downloads == 1, "downloads=" .. downloads)

Net.getJSON, Updater.currentRev, Net.download = real_getJSON, real_rev, real_download
ffiutil.purgeDir(dir)
io.stderr:write((failed == 0 and checks > 0) and "UPDATER PLATFORM PASS\n" or ("UPDATER PLATFORM FAIL " .. failed .. "\n"))
UIManager:quit()
