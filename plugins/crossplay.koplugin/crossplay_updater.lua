--[[--
Updates for this fork's plugins from GitHub releases.

KOReader itself keeps updating from upstream (Tools > Update, nightly channel), which is where the
Verta's device support lives. The fork's plugins are not in KOReader's package index, so an upstream
update leaves them alone; this module updates them from releases tagged crossplay-v<version> that carry
a crossplay-plugins.zip asset laid out as crossplay-plugins/<name>.koplugin/...

Third-party plugins (Kinda, Bookshelf) ride in the same zip with a .crossplay-thirdparty marker file. They
update themselves too, so the pinned copy is installed only when the plugin is missing or its _meta.lua
version is older; a newer copy already on the reader is kept as it is.
]]

local Archiver = require("ffi/archiver")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local Net = require("crossplay_net")

local Updater = {
    repo = "AsirShahid/koreader",
    asset = "crossplay-plugins.zip",
}

local function versionParts(v)
    local parts = {}
    for n in tostring(v):gmatch("%d+") do table.insert(parts, tonumber(n)) end
    return parts
end

--- True if version a is newer than b.
function Updater.newer(a, b)
    local pa, pb = versionParts(a), versionParts(b)
    for i = 1, math.max(#pa, #pb) do
        local x, y = pa[i] or 0, pb[i] or 0
        if x ~= y then return x > y end
    end
    return false
end

--- The KOReader package a git-rev stamp names: the part after its date ("pocketbookhf", "kobo", "kobov5",
--- "linux"), or nil when the stamp carries none. A reader takes a core update only for its own package.
function Updater.revPlatform(rev)
    if type(rev) ~= "string" then return nil end
    return rev:match("_%d%d%d%d%-%d%d%-%d%d_(%w+)%s*$")
end

--- The release asset that describes the KOReader core for platform. The PocketBook one keeps its first name
--- (koreader-ota.json), so a Verta on an older CrossPlay still finds it; the others are koreader-ota-<platform>.json.
function Updater.otaAssetName(platform)
    if type(platform) ~= "string" or platform == "" then return nil end
    if platform == "pocketbookhf" then return "koreader-ota.json" end
    return "koreader-ota-" .. platform .. ".json"
end

--- The running KOReader's git-rev ("" when it cannot be read): KOReader's own reading of the git-rev file in its
--- install folder, else the one in its data folder (the same folder on a reader).
function Updater.currentRev()
    local okv, Version = pcall(require, "version")
    local vrev = okv and type(Version) == "table" and Version.getCurrentRevision and Version:getCurrentRevision()
    if type(vrev) == "string" and vrev ~= "" then return (vrev:gsub("%s+$", "")) end
    local ok, DataStorage = pcall(require, "datastorage")
    if not ok or type(DataStorage) ~= "table" then return "" end
    local fh = io.open(DataStorage:getFullDataDir() .. "/git-rev", "r")
    if not fh then return "" end
    local rev = (fh:read("*l") or ""):gsub("%s+$", "")
    fh:close()
    return rev
end

--- True when a core update's description is for the package this reader runs (rev, default: its own git-rev).
--- A Kobo never stages a PocketBook core, and a reader whose stamp names no package takes none.
function Updater.otaFits(ota_meta, rev)
    if type(ota_meta) ~= "table" or type(ota_meta.version) ~= "string" then return false end
    local mine = Updater.revPlatform(rev or Updater.currentRev())
    return mine ~= nil and Updater.revPlatform(ota_meta.version) == mine
end

--- Newest published release. Runs in a subprocess.
-- @treturn table {ok, version, tag, url, notes, err}
function Updater.latest()
    local body, err = Net.getJSON("https://api.github.com/repos/" .. Updater.repo .. "/releases?per_page=20",
        { ["Accept"] = "application/vnd.github+json" }, "UPDATE")
    if not body then return { ok = false, err = err } end
    local best
    local want_ota = Updater.otaAssetName(Updater.revPlatform(Updater.currentRev()))
    for _, rel in ipairs(body) do
        local version = type(rel.tag_name) == "string" and rel.tag_name:match("^crossplay%-v(.+)$")
        if version and not rel.draft and not rel.prerelease then
            for _, asset in ipairs(rel.assets or {}) do
                if asset.name == Updater.asset and type(asset.browser_download_url) == "string" then
                    if not best or Updater.newer(version, best.version) then
                        local ota_url
                        for _, a2 in ipairs(rel.assets or {}) do
                            if want_ota and a2.name == want_ota and type(a2.browser_download_url) == "string" then
                                ota_url = a2.browser_download_url
                                break
                            end
                        end
                        best = {
                            ok = true, version = version, tag = rel.tag_name,
                            url = asset.browser_download_url, bytes = asset.size,
                            ota_url = ota_url,
                            -- Release notes are Markdown; the dialog shows plain text.
                            notes = type(rel.body) == "string"
                                and rel.body:gsub("%*%*", ""):gsub("`", ""):gsub("\r", ""):sub(1, 1500) or "",
                        }
                    end
                end
            end
        end
    end
    return best or { ok = false, err = "no CrossPlay release found on GitHub" }
end

--- Unpacks a local crossplay-plugins.zip into staging.
-- @treturn table {ok, plugins = {names}, version, err}
function Updater.unpackZip(zip, plugins_dir, remove_after)
    local staging = plugins_dir .. "/.crossplay-staging"
    ffiutil.purgeDir(staging)
    util.makePath(staging)
    local reader = Archiver.Reader:new()
    if not reader:open(zip) then
        return { ok = false, err = "the update file is not a valid zip" }
    end
    local plugins, seen = {}, {}
    for entry in reader:iterate() do
        local name, rest = entry.path:match("^crossplay%-plugins/([%w_%-]+%.koplugin)/(.+)$")
        if name and entry.mode == "file" and not rest:find("%.%.") then
            local content = reader:extractToMemory(entry.path)
            if not content then
                reader:close()
                return { ok = false, err = "could not unpack " .. entry.path }
            end
            local dest = staging .. "/" .. name .. "/" .. rest
            util.makePath(dest:match("^(.*)/[^/]+$"))
            local fh = io.open(dest, "wb")
            if not fh then
                reader:close()
                return { ok = false, err = "could not write " .. dest }
            end
            fh:write(content)
            fh:close()
            if not seen[name] then
                seen[name] = true
                table.insert(plugins, name)
            end
        end
    end
    reader:close()
    if remove_after then os.remove(zip) end
    if #plugins == 0 then
        return { ok = false, err = "the update holds no plugins" }
    end
    for _, name in ipairs(plugins) do
        if lfs.attributes(staging .. "/" .. name .. "/main.lua", "mode") ~= "file" then
            return { ok = false, err = name .. " is missing main.lua" }
        end
    end
    local ver
    local vfh = io.open(staging .. "/crossplay.koplugin/crossplay_version.lua", "r")
    if vfh then
        local vt = vfh:read("*a") or ""
        vfh:close()
        ver = vt:match('return%s+"([^"]+)"')
    end
    return { ok = true, plugins = plugins, version = ver }
end

--- Looks for an offline crossplay-plugins.zip placed over USB (e.g. on campus where Wi-Fi is unavailable).
function Updater.findLocalZip(plugins_dir)
    local env_zip = os.getenv("CROSSPLAY_USB_ZIP")
    local candidates = {}
    if type(env_zip) == "string" and env_zip ~= "" then
        table.insert(candidates, env_zip)
    end
    for _, dir in ipairs({ "/mnt/ext1", "/mnt/ext1/applications", plugins_dir and plugins_dir:match("^(.*)/plugins$") or nil }) do
        if dir then
            table.insert(candidates, dir .. "/crossplay-plugins.zip")
            table.insert(candidates, dir .. "/crossplay-plugins (1).zip")
        end
    end
    for _, p in ipairs(candidates) do
        if lfs.attributes(p, "mode") == "file" then return p end
    end
    return nil
end

--- Downloads and unpacks a release into a staging folder. Runs in a subprocess.
-- @treturn table {ok, plugins = {names}, err}
function Updater.fetch(release, plugins_dir)
    local tmp_dir = plugins_dir .. "/.crossplay-dl"
    ffiutil.purgeDir(tmp_dir)
    util.makePath(tmp_dir)
    local zip = tmp_dir .. "/" .. Updater.asset
    local ok, err = Net.download(release.url, zip, nil, release.bytes, "UPDATE")
    if not ok then
        ffiutil.purgeDir(tmp_dir)
        return { ok = false, err = err }
    end
    local res = Updater.unpackZip(zip, plugins_dir, true)
    ffiutil.purgeDir(tmp_dir)
    return res
end

--- Stages a verified upstream KOReader OTA tarball (`ota/update.tar.xz`) when `ota_meta` is newer than `current_rev`.
function Updater.stageKoreaderOta(ota_meta, ota_dir, current_rev)
    if type(ota_meta) ~= "table" or type(ota_meta.url) ~= "string" or type(ota_meta.sha256) ~= "string" then
        return false, "no ota metadata"
    end
    local rev = current_rev or Updater.currentRev()
    if not Updater.otaFits(ota_meta, rev) then
        return false, "KOReader core " .. tostring(ota_meta.version) .. " is not for this reader (" .. tostring(rev) .. ")"
    end
    if current_rev and ota_meta.version == current_rev then
        return false, "already at " .. tostring(current_rev)
    end
    util.makePath(ota_dir)
    local part = ota_dir .. "/update.tar.xz.part"
    local dest = ota_dir .. "/update.tar.xz"
    os.remove(part)
    local ok, err = Net.download(ota_meta.url, part, nil, ota_meta.bytes, "UPDATE")
    if not ok then
        os.remove(part)
        return false, err
    end
    local ok_sha, sha2 = pcall(require, "ffi/sha2")
    if ok_sha and sha2 and type(sha2.sha256) == "function" then
        local fh = io.open(part, "rb")
        if not fh then os.remove(part); return false, "could not reopen downloaded OTA" end
        local data = fh:read("*a")
        fh:close()
        local got = sha2.sha256(data)
        if got:lower() ~= ota_meta.sha256:lower() then
            os.remove(part)
            return false, "OTA checksum mismatch"
        end
    end
    os.remove(dest)
    local renamed, rerr = os.rename(part, dest)
    if not renamed then
        os.remove(part)
        return false, rerr
    end
    return true, ota_meta.version
end

Updater.MARKER = ".crossplay-thirdparty"

--- The version string in a plugin folder's _meta.lua (read as text: some _meta files require their own
-- modules, which are not on the path here).
function Updater.metaVersion(dir)
    local fh = io.open(dir .. "/_meta.lua", "r")
    if not fh then return nil end
    local text = fh:read("*a") or ""
    fh:close()
    return text:match("version%s*=%s*[\"']([^\"']+)[\"']")
end

--- Should the staged copy of `name` replace what is installed? Always for CrossPlay's own plugins; for a
-- third-party one only when it is missing or older than the staged copy.
function Updater.shouldInstall(plugins_dir, name)
    local staged = plugins_dir .. "/.crossplay-staging/" .. name
    if lfs.attributes(staged .. "/" .. Updater.MARKER, "mode") ~= "file" then return true end
    local live = plugins_dir .. "/" .. name
    if lfs.attributes(live .. "/main.lua", "mode") ~= "file" then return true, "new" end
    local have, pinned = Updater.metaVersion(live), Updater.metaVersion(staged)
    if not (have and pinned) then return false, "version unknown, kept " .. tostring(have) end
    if Updater.newer(pinned, have) then return true, have .. " -> " .. pinned end
    return false, "kept " .. have .. " (update has " .. pinned .. ")"
end

--- Swaps the staged plugins into place. Runs in the main process (fast renames).
-- @treturn bool ok, string err, table names actually installed, table notes (name -> why)
function Updater.install(plugins_dir, plugins)
    local staging = plugins_dir .. "/.crossplay-staging"
    local old = plugins_dir .. "/.crossplay-old"
    ffiutil.purgeDir(old)
    util.makePath(old)
    local done, notes = {}, {}
    for _, name in ipairs(plugins) do
        local go, why = Updater.shouldInstall(plugins_dir, name)
        if why then notes[name] = why end
        if go then
            local live = plugins_dir .. "/" .. name
            if lfs.attributes(live, "mode") == "directory" then
                local ok, err = os.rename(live, old .. "/" .. name)
                if not ok then return false, "could not move " .. name .. " aside: " .. tostring(err) end
            end
            local ok, err = os.rename(staging .. "/" .. name, live)
            if not ok then
                -- Put the old copy back so KOReader still starts.
                os.rename(old .. "/" .. name, live)
                return false, "could not install " .. name .. ": " .. tostring(err)
            end
            table.insert(done, name)
        end
    end
    ffiutil.purgeDir(old)
    ffiutil.purgeDir(staging)
    return true, nil, done, notes
end

return Updater
