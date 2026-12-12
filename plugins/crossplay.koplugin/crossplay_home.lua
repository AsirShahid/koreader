--[[--
Home screen choice for CrossPlay: Kindle-style (Kinda), Bookshelf, or KOReader's own file browser.

Kinda (RodrickRK/kinda.koplugin) and Bookshelf (AndyHazz/bookshelf.koplugin) are third-party plugins that
ship with CrossPlay: pinned in tools/crossplay/thirdparty.txt, put in crossplay-plugins.zip, and installed
by the CrossPlay updater only when missing or older than the pinned copy (crossplay_updater.lua), so a copy
that updated itself is never downgraded. Both take over the start screen, so only one is active; the other
sits in KOReader's disabled-plugins list. A switch takes effect after a restart.

Defaults applied once (setting crossplay_home_rev), and again right after an update installs these plugins:
  * Kinda's bundled Z-Library and Anna's Archive store sources off (books come from the sync server).
  * Kinda's own update check off: it asks in a pop-up when Wi-Fi connects, and CrossPlay's rule is that
    nothing automatic shows a box. CrossPlay's update carries Kinda instead.
  * Home screen = Kinda when it is installed; Bookshelf stays disabled until picked in
    Tools > CrossPlay > Home screen (unless start_with was already bookshelf).
Settings the user already changed are kept.
]]
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local M = {}
M.REV = 1

local function plugin(dir, name)
    return dir ~= nil and lfs.attributes(dir .. "/" .. name .. ".koplugin/main.lua", "mode") == "file"
end
M.installed = plugin

local function disabled()
    local d = G_reader_settings:readSetting("plugins_disabled")
    if type(d) ~= "table" then d = {} end
    return d
end

local function kindaConf()
    local k = G_reader_settings:readSetting("kinda")
    if type(k) ~= "table" then k = {} end
    return k
end

--- "kinda", "bookshelf" or "filebrowser": what KOReader will show at the next start.
function M.current(dir)
    local d = disabled()
    if G_reader_settings:readSetting("start_with") == "bookshelf" and not d.bookshelf and plugin(dir, "bookshelf") then
        return "bookshelf"
    end
    if plugin(dir, "kinda") and not d.kinda and kindaConf().home ~= false then return "kinda" end
    return "filebrowser"
end

--- Apply the one-time defaults. Returns true when something changed.
function M.applyDefaults(dir, force)
    if not force and (tonumber(G_reader_settings:readSetting("crossplay_home_rev")) or 0) >= M.REV then return false end
    local changed = {}
    if plugin(dir, "kinda") then
        local k = kindaConf()
        for _i, key in ipairs({ "store_zlibrary", "store_annas", "auto_update_check" }) do
            if k[key] == nil then
                k[key] = false
                changed[#changed + 1] = "kinda." .. key .. "=false"
            end
        end
        G_reader_settings:saveSetting("kinda", k)
    end
    local d = disabled()
    if plugin(dir, "bookshelf") and d.bookshelf == nil and G_reader_settings:readSetting("start_with") ~= "bookshelf"
            and plugin(dir, "kinda") and not d.kinda then
        d.bookshelf = true
        G_reader_settings:saveSetting("plugins_disabled", d)
        changed[#changed + 1] = "bookshelf disabled (Kinda is the home screen)"
    end
    if plugin(dir, "kinda") or plugin(dir, "bookshelf") then
        G_reader_settings:saveSetting("crossplay_home_rev", M.REV)
    end
    if #changed > 0 then
        logger.info("CrossPlay HOME defaults: " .. table.concat(changed, ", "))
        G_reader_settings:flush()
    end
    return #changed > 0
end

--- Make `choice` the home screen at the next start.
function M.set(choice, dir)
    local d = disabled()
    local start = G_reader_settings:readSetting("start_with")
    if choice == "kinda" then
        d.kinda = nil
        d.bookshelf = true
        local k = kindaConf()
        k.home = true
        G_reader_settings:saveSetting("kinda", k)
        if start == "bookshelf" then G_reader_settings:saveSetting("start_with", "filemanager") end
    elseif choice == "bookshelf" then
        d.bookshelf = nil
        d.kinda = true
        -- Bookshelf draws its shelves from the cover browser's book data.
        d.coverbrowser = nil
        G_reader_settings:saveSetting("start_with", "bookshelf")
    else
        d.kinda = true
        d.bookshelf = true
        if start == "bookshelf" then G_reader_settings:saveSetting("start_with", "filemanager") end
    end
    G_reader_settings:saveSetting("plugins_disabled", d)
    G_reader_settings:flush()
    logger.info("CrossPlay HOME screen set to " .. tostring(choice))
end

return M
