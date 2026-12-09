--[[--
Hacker News saved library and offline cache: plain files in a folder of their own, so they outlive this app.
Port of CrossPlay's HackerNewsLibrary (index saved.tsv plus one <id>.txt per article), plus a small cache of
what was opened (lists, articles, threads) so the app works offline.

Pure Lua apart from an optional lfs (used lazily for mkdir and listing). Everything touching the disk goes
through `fs`, so tests can run in a temp directory.

    local Library = require("shelf/items/hackernews/library")
    local lib = Library.new("/mnt/ext1/hackernews")
    lib:load()
    lib:save(url, title, text)   -- words first, then the index row
    lib:contains(url); lib:remove(url); lib:readArticle(article)

    local cache = Library.Cache.new("/mnt/ext1/hackernews/cache")
    cache:put("thread-123", { title = "...", text = "..." })
    cache:get("thread-123")      -- { title, text, saved = unix time } or nil
]]

local Core = require("shelf/items/hackernews/core")

local Library = {}

-- File system -------------------------------------------------------------------------------------

local function lazyLfs()
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if ok then return lfs end
    ok, lfs = pcall(require, "lfs")
    return ok and lfs or nil
end

local fs = {}

function fs.mkdirs(dir)
    local lfs = lazyLfs()
    if not lfs then return false end
    local path = ""
    for part in dir:gmatch("[^/]+") do
        path = path .. "/" .. part
        if lfs.attributes(path, "mode") ~= "directory" then lfs.mkdir(path) end
    end
    return lfs.attributes(dir, "mode") == "directory"
end

function fs.exists(path)
    local f = io.open(path, "rb")
    if f then f:close() return true end
    return false
end

function fs.read(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

function fs.write(path, data)
    local tmp = path .. ".tmp"
    local f = io.open(tmp, "wb")
    if not f then return false end
    local ok = f:write(data)
    f:close()
    if not ok then os.remove(tmp) return false end
    if not os.rename(tmp, path) then
        os.remove(path)
        if not os.rename(tmp, path) then os.remove(tmp) return false end
    end
    return true
end

function fs.remove(path) return os.remove(path) end

--- { { name = , mtime = , size = }, ... } for the files in a folder.
function fs.list(dir)
    local lfs = lazyLfs()
    local out = {}
    if not lfs or lfs.attributes(dir, "mode") ~= "directory" then return out end
    for name in lfs.dir(dir) do
        if name:sub(1, 1) ~= "." then
            local a = lfs.attributes(dir .. "/" .. name)
            if a and a.mode == "file" then out[#out + 1] = { name = name, mtime = a.modification, size = a.size } end
        end
    end
    return out
end

Library.fs = fs

-- Saved articles ----------------------------------------------------------------------------------

local Lib = {}
Lib.__index = Lib

function Library.new(dir, filesystem)
    return setmetatable({ dir = dir, fs = filesystem or fs, articles = {}, loaded = false }, Lib)
end

function Lib:indexPath() return self.dir .. "/saved.tsv" end
function Lib:articlePath(id) return self.dir .. "/" .. id .. ".txt" end

--- Reads the index once. Nothing saved yet is not an error. An index in some other format is left alone.
function Lib:load()
    if self.loaded then return end
    self.loaded = true
    local text = self.fs.read(self:indexPath())
    if not text then return end
    local parsed = Core.parseSavedIndex(text)
    if parsed then
        self.articles = parsed
    else
        self.articles = {}
        self.foreign_index = true -- do not overwrite what we cannot read
    end
end

function Lib:empty() return #self.articles == 0 end

function Lib:contains(url)
    if not url or url == "" then return false end
    local id = Core.savedIdFor(url)
    for _i, a in ipairs(self.articles) do
        if a.id == id then return true end
    end
    return false
end

function Lib:writeIndex()
    self.fs.mkdirs(self.dir)
    if self.foreign_index then return false end
    return self.fs.write(self:indexPath(), Core.serializeSavedIndex(self.articles))
end

--- Writes the words and adds or updates the row. The words go first: an index row pointing at a file
-- that is not there is the one state that would make the library look broken.
function Lib:save(url, title, text, now)
    if not url or url == "" then return false end
    self:load()
    local id = Core.savedIdFor(url)
    self.fs.mkdirs(self.dir)
    if not self.fs.write(self:articlePath(id), text) then return false end
    for _i, existing in ipairs(self.articles) do
        if existing.id == id then
            existing.title = title
            return self:writeIndex()
        end
    end
    self.articles[#self.articles + 1] = { id = id, title = title, url = url, savedAt = now or os.time() }
    return self:writeIndex()
end

--- Removes the row and then the file (the opposite order, for the same reason).
function Lib:remove(url)
    if not url or url == "" then return false end
    self:load()
    local id = Core.savedIdFor(url)
    for i, a in ipairs(self.articles) do
        if a.id == id then
            table.remove(self.articles, i)
            self:writeIndex()
            self.fs.remove(self:articlePath(id))
            return true
        end
    end
    return false
end

--- The stored text, or nil when the row exists and the file does not.
function Lib:readArticle(article)
    return self.fs.read(self:articlePath(article.id))
end

-- Cache of what was opened ------------------------------------------------------------------------

local Cache = {}
Cache.__index = Cache
Library.Cache = Cache

Cache.MAGIC = "hncache 1"

function Cache.new(dir, opts)
    opts = opts or {}
    return setmetatable({ dir = dir, fs = opts.fs or fs, limit = opts.limit or 60 }, Cache)
end

local function safeName(key) return (key:gsub("[^%w_%-]", "_")) end

function Cache:path(key) return self.dir .. "/" .. safeName(key) .. ".cache" end

--- Stores { title = one line, text = anything }. Prunes the oldest entries beyond the limit.
function Cache:put(key, entry, now)
    self.fs.mkdirs(self.dir)
    local title = (entry.title or ""):gsub("[\r\n]+", " ")
    local data = string.format("%s\n%d\n%s\n%s", Cache.MAGIC, now or os.time(), title, entry.text or "")
    local ok = self.fs.write(self:path(key), data)
    if ok then self:prune() end
    return ok
end

function Cache:get(key)
    local data = self.fs.read(self:path(key))
    if not data then return nil end
    local magic, saved, title, text = data:match("^([^\n]*)\n(%d+)\n([^\n]*)\n(.*)$")
    if magic ~= Cache.MAGIC then return nil end
    return { title = title, text = text, saved = tonumber(saved) }
end

function Cache:has(key) return self.fs.exists(self:path(key)) end

function Cache:remove(key) self.fs.remove(self:path(key)) end

function Cache:prune()
    local files = {}
    for _i, f in ipairs(self.fs.list(self.dir)) do
        if f.name:match("%.cache$") then files[#files + 1] = f end
    end
    if #files <= self.limit then return 0 end
    table.sort(files, function(a, b)
        if a.mtime ~= b.mtime then return a.mtime > b.mtime end
        return a.name < b.name
    end)
    local removed = 0
    for i = self.limit + 1, #files do
        self.fs.remove(self.dir .. "/" .. files[i].name)
        removed = removed + 1
    end
    return removed
end

--- Number of entries and total bytes, for the menu.
function Cache:stats()
    local n, bytes = 0, 0
    for _i, f in ipairs(self.fs.list(self.dir)) do
        if f.name:match("%.cache$") then n = n + 1; bytes = bytes + (f.size or 0) end
    end
    return n, bytes
end

function Cache:clear()
    for _i, f in ipairs(self.fs.list(self.dir)) do
        if f.name:match("%.cache$") then self.fs.remove(self.dir .. "/" .. f.name) end
    end
end

return Library
