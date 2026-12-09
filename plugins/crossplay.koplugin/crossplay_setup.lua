--[[--
One-time setup from crossplay-setup.lua.

A USB install can carry a file named crossplay-setup.lua in KOReader's data folder (on PocketBook,
applications/koreader/). On the first start CrossPlay merges it into KOReader's own settings and then
deletes it, because it holds the sync login. The file is a Lua table:

    return {
        kosync = { custom_server = "https://...", username = "...", userkey = "<md5 of password>",
                   auto_sync = true, checksum_method = 0, sync_forward = 2, sync_backward = 1, send_metadata = true },
        opds_servers = { { title = "...", url = "https://.../opds", username = "...", password = "..." } },
        reader_settings = { wifi_enable_action = "turn_on", ... },   -- merged into G_reader_settings
        folder_shortcuts = { ["/mnt/ext1/Books"] = { text = "Books" } },
        news = { dir = "/mnt/ext1/News/", feeds = { { "https://...", limit = 5, ... }, ... } },
        crossplay = { scope = "all", originals = true, ... },  -- this plugin's own settings
    }

Every section is optional. Existing settings are merged, never wiped.
]]

local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")

local Setup = {}

function Setup.path()
    return DataStorage:getDataDir() .. "/crossplay-setup.lua"
end

function Setup.pending()
    return lfs.attributes(Setup.path(), "mode") == "file"
end

local function serializeFeeds(feeds)
    local lines = { "return { --do NOT change this line",
        " -- Written by CrossPlay setup. Syntax: { \"url\", limit = n, download_full_article = true/false, include_images = true/false },",
        " -- Edit here or in Tools > News downloader > Settings > Edit news feeds.", "" }
    for _, feed in ipairs(feeds) do
        local fields = { string.format("%q", feed[1]) }
        for _, key in ipairs({ "limit", "download_full_article", "include_images", "enable_filter", "filter_element", "block_element", "max_age" }) do
            local v = feed[key]
            if v ~= nil then
                if type(v) == "string" then
                    table.insert(fields, string.format("%s = %q", key, v))
                else
                    table.insert(fields, string.format("%s = %s", key, tostring(v)))
                end
            end
        end
        local line = " { " .. table.concat(fields, ", ") .. " },"
        if feed.comment then line = line .. " -- " .. feed.comment end
        table.insert(lines, line)
    end
    table.insert(lines, "} --do NOT change this line")
    return table.concat(lines, "\n") .. "\n"
end

--- Applies the setup file. Returns a list of what changed, or nil plus an error.
function Setup.apply(plugin_settings)
    local ok, setup = pcall(dofile, Setup.path())
    if not ok or type(setup) ~= "table" then
        return nil, "crossplay-setup.lua could not be read: " .. tostring(setup)
    end
    local done = {}

    if type(setup.kosync) == "table" then
        local s = LuaSettings:open(DataStorage:getSettingsDir() .. "/kosync.lua")
        local cur = s:readSetting("settings") or {}
        for k, v in pairs(setup.kosync) do cur[k] = v end
        s:saveSetting("settings", cur)
        s:flush()
        table.insert(done, "progress sync")
    end

    if type(setup.opds_servers) == "table" then
        local s = LuaSettings:open(DataStorage:getSettingsDir() .. "/opds.lua")
        local servers = s:readSetting("servers") or setup.opds_defaults or {}
        for i = #setup.opds_servers, 1, -1 do
            local add = setup.opds_servers[i]
            local found = false
            for _, srv in ipairs(servers) do
                if srv.url == add.url then
                    for k, v in pairs(add) do srv[k] = v end
                    found = true
                end
            end
            if not found then table.insert(servers, 1, add) end
        end
        s:saveSetting("servers", servers)
        s:flush()
        table.insert(done, "OPDS catalog")
    end

    if type(setup.reader_settings) == "table" then
        for k, v in pairs(setup.reader_settings) do
            G_reader_settings:saveSetting(k, v)
        end
        table.insert(done, "reader settings")
    end

    if type(setup.folder_shortcuts) == "table" then
        local shortcuts = G_reader_settings:readSetting("folder_shortcuts", {})
        for folder, entry in pairs(setup.folder_shortcuts) do
            util.makePath(folder)
            if not shortcuts[folder] then
                shortcuts[folder] = { text = entry.text, time = os.time() }
            end
        end
        G_reader_settings:saveSetting("folder_shortcuts", shortcuts)
        table.insert(done, "folder shortcuts")
    end

    if type(setup.news) == "table" and type(setup.news.dir) == "string" then
        local dir = setup.news.dir:gsub("/+$", "") .. "/"
        util.makePath(dir)
        local s = LuaSettings:open(DataStorage:getSettingsDir() .. "/news_settings.lua")
        s:saveSetting("custom_dl_dir", dir)
        s:flush()
        if type(setup.news.feeds) == "table" and #setup.news.feeds > 0 then
            local config = dir .. "feed_config.lua"
            if lfs.attributes(config, "mode") == "file" then
                os.rename(config, config .. ".before-crossplay")
            end
            local fh = io.open(config, "w")
            if fh then
                fh:write(serializeFeeds(setup.news.feeds))
                fh:close()
            end
        end
        table.insert(done, "news feeds")
    end

    if type(setup.crossplay) == "table" then
        for k, v in pairs(setup.crossplay) do plugin_settings[k] = v end
        G_reader_settings:saveSetting("crossplay", plugin_settings)
    end

    G_reader_settings:flush()
    -- The file carries the sync login: remove it once its contents live in KOReader's settings.
    local removed = os.remove(Setup.path())
    if not removed then
        logger.warn("CrossPlay: could not delete", Setup.path())
    end
    return done
end

Setup.serializeFeeds = serializeFeeds

return Setup
