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

--- Newest published release. Runs in a subprocess.
-- @treturn table {ok, version, tag, url, notes, err}
function Updater.latest()
    local body, err = Net.getJSON("https://api.github.com/repos/" .. Updater.repo .. "/releases?per_page=20",
        { ["Accept"] = "application/vnd.github+json" }, "UPDATE")
    if not body then return { ok = false, err = err } end
    local best
    for _, rel in ipairs(body) do
        local version = type(rel.tag_name) == "string" and rel.tag_name:match("^crossplay%-v(.+)$")
        if version and not rel.draft and not rel.prerelease then
            for _, asset in ipairs(rel.assets or {}) do
                if asset.name == Updater.asset and type(asset.browser_download_url) == "string" then
                    if not best or Updater.newer(version, best.version) then
                        best = {
                            ok = true, version = version, tag = rel.tag_name,
                            url = asset.browser_download_url, bytes = asset.size,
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

--- Downloads and unpacks a release into a staging folder. Runs in a subprocess.
-- @treturn table {ok, plugins = {names}, err}
function Updater.fetch(release, plugins_dir)
    local staging = plugins_dir .. "/.crossplay-staging"
    ffiutil.purgeDir(staging)
    util.makePath(staging)
    local zip = staging .. "/" .. Updater.asset
    local ok, err = Net.download(release.url, zip, nil, release.bytes, "UPDATE")
    if not ok then return { ok = false, err = err } end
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
    os.remove(zip)
    if #plugins == 0 then
        return { ok = false, err = "the update holds no plugins" }
    end
    for _, name in ipairs(plugins) do
        if lfs.attributes(staging .. "/" .. name .. "/main.lua", "mode") ~= "file" then
            return { ok = false, err = name .. " is missing main.lua" }
        end
    end
    return { ok = true, plugins = plugins }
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
