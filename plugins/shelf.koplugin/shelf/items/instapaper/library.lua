--[[--
Instapaper: the queue on the card. The index (index.tsv), one a<id>.txt per article, and `.bridge`
(pairing token, account name, last sync). Port of InstapaperLibrary.cpp.

The folder is a cache the app manages (everything comes back from a sync), so it lives under the
KOReader data folder rather than the home folder; the token inside stays out of the file browser.
Downloads land beside the real name as .part and are renamed on success.
]]

local Core = require("shelf/items/instapaper/core")

local Library = {}
Library.__index = Library

local function readWhole(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

local function writeWhole(path, text)
    local f = io.open(path, "wb")
    if not f then return false end
    local ok = f:write(text)
    f:close()
    return ok ~= nil
end

local function writeAtomically(path, text)
    local part = path .. ".part"
    if not writeWhole(part, text) then return false end
    os.remove(path)
    return os.rename(part, path) and true or false
end

function Library.defaultDir()
    return require("datastorage"):getDataDir() .. "/instapaper-shelf"
end

function Library.new(dir)
    return setmetatable({ dir = dir or Library.defaultDir(), articles = {}, loaded = false }, Library)
end

function Library:ensureDir()
    local lfs = require("libs/libkoreader-lfs")
    if lfs.attributes(self.dir, "mode") ~= "directory" then lfs.mkdir(self.dir) end
end

function Library:pathFor(id) return self.dir .. "/" .. Core.articleFileName(id) end
function Library:partPathFor(id) return self:pathFor(id) .. ".part" end

function Library:load()
    if self.loaded then return end
    self.loaded = true
    local text = readWhole(self.dir .. "/index.tsv")
    if not text then return end
    local list = Core.parseIndex(text)
    if not list then self.articles = {} return end
    self.articles = list
    Core.sortForQueue(self.articles)
end

function Library:find(id) return Core.find(self.articles, id) end

function Library:saveIndex()
    self:ensureDir()
    return writeAtomically(self.dir .. "/index.tsv", Core.serializeIndex(self.articles))
end

function Library:readArticle(id) return readWhole(self:pathFor(id)) end

function Library:hasArticle(id)
    local lfs = require("libs/libkoreader-lfs")
    local size = lfs.attributes(self:pathFor(id), "size")
    return size ~= nil and size > 0
end

function Library:presentIds()
    local out = {}
    for _i, a in ipairs(self.articles) do
        if self:hasArticle(a.id) then out[#out + 1] = a.id end
    end
    return out
end

function Library:commitPart(id)
    os.remove(self:pathFor(id))
    if os.rename(self:partPathFor(id), self:pathFor(id)) then return true end
    os.remove(self:partPathFor(id))
    return false
end

function Library:discardPart(id) os.remove(self:partPathFor(id)) end

function Library:removeArticle(id)
    os.remove(self:pathFor(id))
    os.remove(self:partPathFor(id))
end

--- { token, user, last_sync } or nil when not paired.
function Library:loadBridgeState()
    local raw = readWhole(self.dir .. "/.bridge")
    if not raw then return nil end
    local state = {}
    for k, v in raw:gmatch("([%w_]+)=([^\n]*)") do state[k] = v end
    if not state.token or state.token == "" then return nil end
    state.last_sync = tonumber(state.last_sync) or 0
    state.user = state.user or ""
    return state
end

function Library:saveBridgeState(state)
    self:ensureDir()
    local text = "token=" .. (state.token or "") .. "\n"
    if (state.last_sync or 0) > 0 then text = text .. "last_sync=" .. string.format("%d", state.last_sync) .. "\n" end
    if (state.user or "") ~= "" then text = text .. "user=" .. state.user:gsub("[\r\n]", "") .. "\n" end
    return writeAtomically(self.dir .. "/.bridge", text)
end

function Library:clearBridgeState() os.remove(self.dir .. "/.bridge") end

--- Disconnect: erase the token, the index and every article, so the app is as before pairing.
function Library:wipeAccount()
    self:load()
    for _i, a in ipairs(self.articles) do self:removeArticle(a.id) end
    os.remove(self.dir .. "/index.tsv")
    os.remove(self.dir .. "/index.tsv.part")
    os.remove(self.dir .. "/.bridge")
    os.remove(self.dir .. "/.bridge.part")
    local lfs = require("libs/libkoreader-lfs")
    if lfs.attributes(self.dir, "mode") == "directory" then
        -- Sweep orphaned .part files a cancelled download left behind, then the folder.
        for name in lfs.dir(self.dir) do
            if name ~= "." and name ~= ".." then os.remove(self.dir .. "/" .. name) end
        end
        lfs.rmdir(self.dir)
    end
    self.articles = {}
    self.loaded = true
end

return Library
