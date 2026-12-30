-- CrossPlay core fixes. Put here and kept current by the CrossPlay plugin (plugins/crossplay.koplugin/core).
--
-- Applies the CrossPlay fork's fixes to a few KOReader core files as they load (core/diffs: each block must be in
-- KOReader's own file exactly once, or that file is used as it is); KOReader's folders are not written.
-- To switch it off: Patch management in KOReader, or delete this file. What it did is in the log
-- ("CrossPlay CORE ...").
local lfs = require("libs/libkoreader-lfs")
local dir
for _, base in ipairs({ require("datastorage"):getDataDir(), "." }) do
    local candidate = base .. "/plugins/crossplay.koplugin/core"
    if lfs.attributes(candidate .. "/loader.lua", "mode") == "file" then
        dir = candidate
        break
    end
end
if not dir then return end

-- Kobo: a KOReader update puts its own enable-wifi.sh back. Where CrossPlay's Wi-Fi fix was on, it goes back
-- here, before anything can switch Wi-Fi on (crossplay_autostart.lua; nothing happens on other readers).
local kobo = dir:gsub("/core$", "") .. "/crossplay_autostart.lua"
if lfs.attributes((os.getenv("CPA_ROOT") or "") .. "/mnt/onboard/.adds/koreader/enable-wifi.sh.crossplay-stock", "mode") == "file" then
    local ok, err = pcall(function() assert(loadfile(kobo))().reapply() end)
    if not ok then require("logger").warn("CrossPlay AUTOSTART Wi-Fi fix check failed:", err) end
end

local Loader = assert(loadfile(dir .. "/loader.lua"))()
local state = Loader.apply(dir)
package.loaded["crossplay/core_state"] = state
local logger = require("logger")
for _, line in ipairs(Loader.lines(state)) do
    logger.info(line)
end
