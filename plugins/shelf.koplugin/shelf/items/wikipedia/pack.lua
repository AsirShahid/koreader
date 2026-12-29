--[[--
The Wikipedia pack, read. Port of WikipediaCore.cpp and WikipediaPack.cpp over plain files: the format is
docs/apps/wikipedia-pack-format.md (version 1). Pure Lua except the zstd binding (zstd.lua).

    local Pack = require("shelf/items/wikipedia/pack")
    local packs = Pack.discover(root)               -- { {dir, pack, name, snapshot, articles, shards_present, ...} }
    local p, err = Pack.open(root, dir)             -- dir "" is `root` itself, "fr" is root/fr
    p:prefix("new y", 9)  p:find("Earth")  p:random()  p:readArticle(locator)

A locator is block << 12 | slot. Nothing here draws or touches the network.
]]

local J = require("shelf/items/wikipedia/json")
local fold = require("shelf/items/wikipedia/fold")

local byte, sub = string.byte, string.sub
local floor = math.floor

local M = {}

-- Small helpers -----------------------------------------------------------------

local function u16(s, i)
    local a, b = byte(s, i, i + 1)
    return a + b * 256
end

local function u32(s, i)
    local a, b, c, d = byte(s, i, i + 3)
    return a + b * 256 + c * 65536 + d * 16777216
end
M.u16, M.u32 = u16, u32

local function readWhole(path, max_bytes)
    local f = io.open(path, "rb")
    if not f then return nil end
    local size = f:seek("end")
    if size == 0 or (max_bytes and size > max_bytes) then f:close() return nil end
    f:seek("set", 0)
    local s = f:read("*a")
    f:close()
    return s
end
M.readWhole = readWhole

function M.makeLocator(block, slot) return block * 4096 + (slot % 4096) end
function M.locatorBlock(locator) return floor(locator / 4096) end
function M.locatorSlot(locator) return locator % 4096 end

-- Manifest ---------------------------------------------------------------------

local function readFile(v)
    local f = { file = "", bytes = 0, tier = 0, first_block = 0, blocks = 0, sha256 = "" }
    if type(v) ~= "table" then return f end
    f.file = type(v.file) == "string" and v.file or ""
    f.bytes = tonumber(v.bytes) or 0
    f.tier = tonumber(v.tier) or 0
    f.first_block = tonumber(v.firstBlock) or 0
    f.blocks = tonumber(v.blocks) or 0
    f.sha256 = type(v.sha256) == "string" and v.sha256 or ""
    return f
end

--- Parses manifest.json. Returns the manifest table, or nil when it is not a format-1 manifest.
function M.parseManifest(text)
    local root = J.decode(text)
    if type(root) ~= "table" or root.format ~= 1 then return nil end
    local m = {
        format = 1,
        pack = type(root.pack) == "string" and root.pack or "",
        lang = type(root.lang) == "string" and root.lang or "",
        name = type(root.name) == "string" and root.name or "",
        facts = type(root.facts) == "string" and root.facts or "",
        snapshot = type(root.snapshot) == "string" and root.snapshot or "",
        built = type(root.built) == "string" and root.built or "",
        base = type(root.base) == "string" and root.base or "",
        articles = tonumber(root.articles) or 0,
        entries = tonumber(root.entries) or 0,
        blocks = tonumber(root.blocks) or 0,
        dict = readFile(root.dict),
        blocksdir = readFile(root.blocksdir),
        titles = {},
        shards = {},
        tiers = {},
    }
    for _i, t in ipairs(type(root.titles) == "table" and root.titles or {}) do m.titles[#m.titles + 1] = readFile(t) end
    for _i, s in ipairs(type(root.shards) == "table" and root.shards or {}) do m.shards[#m.shards + 1] = readFile(s) end
    for _i, t in ipairs(type(root.tiers) == "table" and root.tiers or {}) do
        if type(t) == "table" then
            m.tiers[#m.tiers + 1] = {
                name = type(t.name) == "string" and t.name or "",
                shards = floor(tonumber(t.shards) or 0),
                articles = tonumber(t.articles) or 0,
                bytes = tonumber(t.bytes) or 0,
            }
        end
    end
    m.valid = m.dict.file ~= "" and m.blocksdir.file ~= "" and #m.titles > 0 and #m.shards > 0
    if not m.valid then return nil end
    return m
end

--- What the chooser and the install screen call a pack.
function M.packName(m)
    if m.name ~= "" then return m.name end
    if m.pack == "en" or m.pack == "" then return "English" end
    return m.pack:upper()
end

--- The heading over the infobox grid, which is not a section anchor.
function M.factsHeading(m) return m.facts ~= "" and m.facts or "Quick facts" end

function M.packLanguage(m) return m.lang ~= "" and m.lang or m.pack end

-- Many packs -------------------------------------------------------------------

-- German is retired from the offline app. Use the same rule for catalog entries,
-- old folders and manifest identities; never remove a pack or its reading state.
local function german(code)
    if type(code) ~= "string" then return false end
    local tag = code:lower()
    return tag == "de" or tag:match("^de[-_]") ~= nil
end

function M.supported(m, dir)
    return not (german(dir) or german(m.code) or german(m.pack) or german(m.lang))
end

function M.packPath(root, dir)
    if dir == nil or dir == "" then return root end
    return root .. "/" .. dir
end

--- A folder name that may be a pack: a lowercase letter, then lowercase letters, digits and '-', at most 15.
function M.isPackDirName(name)
    if type(name) ~= "string" or name == "" then return false end
    if name == "shards" or name == "overlay" then return false end
    if #name > 15 then return false end
    return name:match("^[a-z][a-z0-9%-]*$") ~= nil
end

local MONTHS = { "January", "February", "March", "April", "May", "June", "July", "August", "September",
    "October", "November", "December" }

--- "2026-10-10" -> "October 2026"; anything else as it came.
function M.snapshotMonth(snapshot)
    local y, mo = snapshot:match("^(%d+)%-(%d+)")
    mo = tonumber(mo)
    if y and mo and mo >= 1 and mo <= 12 then return MONTHS[mo] .. " " .. y end
    return snapshot
end

--- 7183042 -> "7,183,042"
function M.withCommas(n)
    local s = string.format("%d", n)
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (out:gsub("^,", ""))
end

-- A file read in pieces ----------------------------------------------------------

local Source = {}
Source.__index = Source

function Source.open(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local size = f:seek("end")
    return setmetatable({ f = f, size = size }, Source)
end

function Source:read(offset, length)
    if length == 0 then return "" end
    if offset < 0 or offset + length > self.size then return nil end
    self.f:seek("set", offset)
    local s = self.f:read(length)
    if not s or #s ~= length then return nil end
    return s
end

function Source:close()
    if self.f then self.f:close() self.f = nil end
end
M.Source = Source

-- blocks.dir ---------------------------------------------------------------------

local BlocksDir = {}
BlocksDir.__index = BlocksDir

--- 16 bytes a block, read from the file one record at a time (the full English pack has 657,085).
function BlocksDir.open(source)
    if source.size < 12 then return nil end
    local header = source:read(0, 12)
    if not header or sub(header, 1, 4) ~= "WKBD" or byte(header, 5) ~= 1 then return nil end
    local count = u32(header, 9)
    if count * 16 + 12 > source.size then return nil end
    return setmetatable({ source = source, count = count, cached = nil }, BlocksDir)
end

function BlocksDir:record(block)
    if block < 0 or block >= self.count then return nil end
    if self.cached_block == block then return self.cached end
    local p = self.source:read(12 + block * 16, 16)
    if not p then return nil end
    local rec = { shard = u16(p, 1), slots = u16(p, 3), offset = u32(p, 5), csize = u32(p, 9), usize = u32(p, 13) }
    self.cached, self.cached_block = rec, block
    return rec
end
M.BlocksDir = BlocksDir

-- titles.N.idx -------------------------------------------------------------------

local TitleIndex = {}
TitleIndex.__index = TitleIndex
local HEADER = 32

function TitleIndex.open(source)
    if source.size < HEADER then return nil end
    local h = source:read(0, HEADER)
    if not h or sub(h, 1, 4) ~= "WKTI" or byte(h, 5) ~= 1 then return nil end
    local idx = {
        source = source,
        entries = u32(h, 9),
        blocks = u32(h, 13),
        block_bytes = u32(h, 17),
    }
    local sampler_offset, sampler_bytes = u32(h, 21), u32(h, 25)
    if idx.block_bytes < 64 or idx.block_bytes > 65536 or idx.blocks == 0 then return nil end
    if sampler_offset + sampler_bytes > source.size or sampler_bytes < 4 then return nil end
    local s = source:read(sampler_offset, sampler_bytes)
    if not s or u32(s, 1) ~= idx.blocks then return nil end
    local sampler = {}
    local pos = 5
    for i = 1, idx.blocks do
        if pos > #s then return nil end
        local len = byte(s, pos)
        pos = pos + 1
        if pos + len - 1 > #s then return nil end
        sampler[i] = sub(s, pos, pos + len - 1)
        pos = pos + len
    end
    idx.sampler = sampler
    return setmetatable(idx, TitleIndex)
end

-- Zero-based index of the last sampler key <= key (0 when nothing is).
function TitleIndex:blockFor(key)
    local lo, hi = 1, #self.sampler + 1   -- first position whose key > key
    while lo < hi do
        local mid = floor((lo + hi) / 2)
        if self.sampler[mid] <= key then lo = mid + 1 else hi = mid end
    end
    if lo == 1 then return 0 end
    return lo - 2
end

-- Walks one block's entries in order; fn(entry, folded) returns false to stop. Returns false on damage.
function TitleIndex:scan(block, fn)
    if block < 0 or block >= self.blocks then return false end
    local buf = self.source:read(HEADER + block * self.block_bytes, self.block_bytes)
    if not buf then return false end
    local count = u16(buf, 1)
    local pos = 3
    local prev = ""
    for _i = 1, count do
        if pos + 7 > #buf then return false end
        local shared, suffix_len, flags = byte(buf, pos, pos + 2)
        local locator = u32(buf, pos + 4)
        pos = pos + 8
        if pos + suffix_len - 1 > #buf or shared > #prev then return false end
        local title = sub(prev, 1, shared) .. sub(buf, pos, pos + suffix_len - 1)
        pos = pos + suffix_len
        prev = title
        local entry = { title = title, locator = locator, redirect = flags % 2 == 1 }
        if fn(entry, fold(title)) == false then return true end
    end
    return true
end

--- Exact match on the folded title. A redirect resolves to the target's locator.
function TitleIndex:find(title)
    local key = fold(title)
    if key == "" then return nil end
    local found
    local block = self:blockFor(key)
    while block < self.blocks and not found do
        local past = false
        self:scan(block, function(entry, folded)
            if folded == key then found = entry return false end
            if folded > key then past = true return false end
        end)
        if past then break end
        block = block + 1
    end
    return found
end

--- Entries whose folded title starts with the folded query, in index order, at most `max`.
-- Appends to `out`; returns how many were added.
function TitleIndex:prefix(query, max, out)
    if max <= 0 then return 0 end
    local key = fold(query)
    if key == "" then return 0 end
    local added = 0
    local klen = #key
    local block = self:blockFor(key)
    local past = false
    while block < self.blocks and added < max and not past do
        self:scan(block, function(entry, folded)
            if sub(folded, 1, klen) == key then
                out[#out + 1] = entry
                added = added + 1
                return added < max
            end
            if folded > key then past = true return false end
        end)
        block = block + 1
    end
    return added
end

--- The entry at (block, ordinal), for tests.
function TitleIndex:entryAt(block, ordinal)
    local found
    local i = 0
    self:scan(block, function(entry)
        if i == ordinal then found = entry return false end
        i = i + 1
    end)
    return found
end
M.TitleIndex = TitleIndex

--- One row per article: an article and its redirects that all match a query are one row, shown by the
-- article's own title when that matched, else by the first name that did. Order is kept; at most `max`.
function M.oneRowPerArticle(entries, max)
    local kept = {}
    for _i, e in ipairs(entries) do
        local merged = false
        for k, row in ipairs(kept) do
            if row.locator == e.locator then
                if row.redirect and not e.redirect then kept[k] = e end
                merged = true
                break
            end
        end
        if not merged and #kept < max then kept[#kept + 1] = e end
    end
    return kept
end

-- A decoded block ------------------------------------------------------------------

function M.blockSlots(data)
    if not data or #data < 4 then return 0 end
    local slots = u16(data, 1)
    if #data < 4 + (slots + 1) * 4 then return 0 end
    return slots
end

--- Parses article `slot` out of a decoded block: { title, headings = {...}, xhtml }, or nil.
function M.blockArticle(data, slot)
    local slots = M.blockSlots(data)
    if slot >= slots then return nil end
    local start = u32(data, 5 + slot * 4)
    local stop = u32(data, 5 + (slot + 1) * 4)
    if start > stop or stop > #data then return nil end
    local p = start + 1                 -- 1-based
    local remaining = stop - start
    if remaining < 2 then return nil end
    local title_len = u16(data, p)
    p, remaining = p + 2, remaining - 2
    if remaining < title_len + 2 then return nil end
    local title = sub(data, p, p + title_len - 1)
    p, remaining = p + title_len, remaining - title_len
    local sections = u16(data, p)
    p, remaining = p + 2, remaining - 2
    local headings = {}
    for i = 1, sections do
        if remaining < 1 then return nil end
        local hl = byte(data, p)
        p, remaining = p + 1, remaining - 1
        if remaining < hl then return nil end
        headings[i] = sub(data, p, p + hl - 1)
        p, remaining = p + hl, remaining - hl
    end
    if remaining < 4 then return nil end
    local xhtml_len = u32(data, p)
    p, remaining = p + 4, remaining - 4
    if xhtml_len > remaining then return nil end
    return { title = title, headings = headings, xhtml = sub(data, p, p + xhtml_len - 1) }
end

-- state.json ------------------------------------------------------------------------

local MAX_RECENT = 10
M.MAX_RECENT = MAX_RECENT

local State = {}
State.__index = State

function M.newState()
    return setmetatable({ current = { title = "", locator = 0 }, current_page = 0, recent = {} }, State)
end

--- Moves `entry` to the front of recent, dropping duplicates and the tail.
function State:touch(entry)
    for i = #self.recent, 1, -1 do
        if self.recent[i].locator == entry.locator then table.remove(self.recent, i) end
    end
    table.insert(self.recent, 1, { title = entry.title, locator = entry.locator })
    while #self.recent > MAX_RECENT do table.remove(self.recent) end
end

function State:toJson()
    local recent = {}
    for i, r in ipairs(self.recent) do recent[i] = { locator = r.locator, title = r.title } end
    local arr = J.encode(recent)
    return string.format('{"continue":{"locator":%d,"page":%d,"title":%s},"recent":%s}',
        self.current.locator, self.current_page, J.encode(self.current.title), arr)
end

function State:fromJson(text)
    local root = J.decode(text)
    if type(root) ~= "table" then return false end
    self.current = { title = "", locator = 0 }
    self.current_page = 0
    self.recent = {}
    local c = root["continue"]
    if type(c) == "table" then
        self.current.locator = floor(tonumber(c.locator) or 0)
        self.current_page = floor(tonumber(c.page) or 0)
        self.current.title = type(c.title) == "string" and c.title or ""
    end
    for _i, r in ipairs(type(root.recent) == "table" and root.recent or {}) do
        if type(r) == "table" and type(r.title) == "string" and r.title ~= "" then
            self.recent[#self.recent + 1] = { locator = floor(tonumber(r.locator) or 0), title = r.title }
            if #self.recent >= MAX_RECENT then break end
        end
    end
    return true
end

-- The pack on disk ------------------------------------------------------------------

local Pack = {}
Pack.__index = Pack
M.Pack = Pack

local function fileSize(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local size = f:seek("end")
    f:close()
    return size
end
M.fileSize = fileSize

local function listDirs(root)
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    local out = {}
    if not ok then return out end
    if lfs.attributes(root, "mode") ~= "directory" then return out end
    for name in lfs.dir(root) do
        if name ~= "." and name ~= ".." and lfs.attributes(root .. "/" .. name, "mode") == "directory" then
            out[#out + 1] = name
        end
    end
    return out
end

--- Every pack under `root`: the root's own (dir "") first, then each folder holding a manifest, by name.
-- `lister(root)` returns the folder names (defaults to lfs; tests pass their own).
function M.discover(root, lister)
    local dirs = { "" }
    local found = {}
    for _i, name in ipairs((lister or listDirs)(root)) do
        if M.isPackDirName(name) and not german(name) then found[#found + 1] = name end
    end
    table.sort(found)
    for _i, d in ipairs(found) do dirs[#dirs + 1] = d end
    local packs = {}
    for _i, dir in ipairs(dirs) do
        if #packs >= 32 then break end
        local path = M.packPath(root, dir)
        local text = readWhole(path .. "/manifest.json", 256 * 1024)
        local m = text and M.parseManifest(text)
        if m and M.supported(m, dir) then
            local present = 0
            for _j, shard in ipairs(m.shards) do
                if fileSize(path .. "/" .. shard.file) == shard.bytes then present = present + 1 end
            end
            local state = M.newState()
            local st = readWhole(path .. "/state.json", 16 * 1024)
            local has_state = st and state:fromJson(st)
            packs[#packs + 1] = {
                dir = dir, pack = m.pack, name = M.packName(m), snapshot = m.snapshot,
                articles = m.articles, shards_present = present, shards_total = #m.shards,
                continue_title = has_state and state.current.title or "",
            }
        end
    end
    return packs
end

--- Opens the pack in `dir` under `root`. Returns the pack, or nil and a reason.
function M.open(root, dir)
    local self = setmetatable({ root = root, dir = dir or "", seed = 0 }, Pack)
    self.folder = M.packPath(root, self.dir)
    local text = readWhole(self.folder .. "/manifest.json", 256 * 1024)
    if not text then return nil, "no manifest" end
    self.manifest = M.parseManifest(text)
    if not self.manifest then return nil, "the manifest did not parse" end
    if not M.supported(self.manifest, dir) then return nil, "unsupported language" end
    -- Indexes: later tiers may not have arrived yet.
    self.indexes = {}
    self.sources = {}
    for _i, f in ipairs(self.manifest.titles) do
        local src = Source.open(self.folder .. "/" .. f.file)
        if not src then break end
        local idx = src.size == f.bytes and TitleIndex.open(src)
        if not idx then src:close() break end
        self.sources[#self.sources + 1] = src
        self.indexes[#self.indexes + 1] = idx
    end
    if #self.indexes == 0 then self:close() return nil, "no title index on the card" end
    -- Shards on the card at their manifest size.
    self.shard_present = {}
    self.shards_present = 0
    for i, shard in ipairs(self.manifest.shards) do
        local ok = fileSize(self.folder .. "/" .. shard.file) == shard.bytes
        self.shard_present[i - 1] = ok
        if ok then self.shards_present = self.shards_present + 1 end
    end
    self.warm_done = false
    return self
end

function Pack:close()
    for _i, s in ipairs(self.sources or {}) do s:close() end
    if self.dir_source then self.dir_source:close() end
    for _k, f in pairs(self.shard_handles or {}) do f:close() end
    self.sources, self.indexes, self.dir_source, self.blocksdir, self.dict, self.shard_handles = {}, {}, nil, nil, nil, nil
    self.warm_done = false
end

function Pack:shardsTotal() return #self.manifest.shards end

--- The essentials tier's shard count, 1 when the manifest names no tiers.
function Pack:essentialShards()
    if #self.manifest.tiers == 0 then return 1 end
    return math.max(1, self.manifest.tiers[1].shards)
end

--- Loads the dictionary and opens blocks.dir; the activity calls it once the search screen is up.
function Pack:warm()
    if self.warm_done then return true end
    local Z = require("shelf/items/wikipedia/zstd")
    local bytes = readWhole(self.folder .. "/" .. self.manifest.dict.file, 4 * 1024 * 1024)
    if not bytes then return false, "dictionary missing" end
    local okd, dict = pcall(Z.dict, bytes)
    if not okd then return false, tostring(dict) end
    self.dict = dict
    self.zstd = Z
    local src = Source.open(self.folder .. "/" .. self.manifest.blocksdir.file)
    local dir = src and BlocksDir.open(src)
    if not dir then
        if src then src:close() end
        return false, "blocks.dir missing or invalid"
    end
    self.dir_source, self.blocksdir = src, dir
    self.warm_done = true
    return true
end

function Pack:ensureWarm()
    if self.warm_done then return true end
    return self:warm()
end

--- Blocks fetched one at a time: an article that was not on the device, opened with Wi-Fi on (the installer's
-- fetchBlock writes them; nothing here touches the network). Each is the block's own compressed frame, as it
-- lies in its part: <pack folder>/fetched/<build>/<block div 1000>/<block>.blk. <build> names the pack's
-- block directory (the start of its checksum in the manifest): a newer pack put into the same folder numbers
-- its blocks differently, so what was kept for the pack before it must never be read as this one's.
function M.fetchedKeyOf(m)
    local sha = m.blocksdir and m.blocksdir.sha256 or ""
    if #sha >= 16 then return sub(sha, 1, 16) end
    local key = (m.snapshot .. "-" .. m.built):gsub("[^%w%.%-]", "_")
    return key ~= "-" and key or "pack"
end

function Pack:fetchedKey() return M.fetchedKeyOf(self.manifest) end

function Pack:fetchedPath(block)
    return string.format("%s/fetched/%s/%d/%d.blk", self.folder, self:fetchedKey(), floor(block / 1000), block)
end

--- True when `block` was fetched and its file is whole. Asked once per block per opening of the pack.
function Pack:hasFetched(block)
    self.fetched = self.fetched or {}
    local have = self.fetched[block]
    if have == nil then
        local rec = self:ensureWarm() and self.blocksdir:record(block)
        have = rec ~= nil and fileSize(self:fetchedPath(block)) == rec.csize
        self.fetched[block] = have
    end
    return have
end

function Pack:noteFetched(block)
    self.fetched = self.fetched or {}
    self.fetched[block] = nil
end

--- True when every title of the pack can be listed although parts of it are not on the device: a pack cut at a
-- middle size, the essentials with every title index, or one still arriving.
function Pack:hasMoreTitles()
    return self.manifest ~= nil and (self.shards_present or 0) < #self.manifest.shards and #self.indexes > 1
end

function Pack:onCard(locator)
    if not self:ensureWarm() then return false end
    local block = M.locatorBlock(locator)
    local rec = self.blocksdir:record(block)
    if rec == nil then return false end
    return self.shard_present[rec.shard] == true or self:hasFetched(block)
end

function Pack:find(title)
    for _i, idx in ipairs(self.indexes) do
        local e = idx:find(title)
        if e then return e end
    end
    return nil
end

--- Merged over every index file, sorted by folded title, one row per article, at most `max`. A pack with parts
-- missing keeps to the articles on the device unless `all` is set (the screen sets it: an article that is not on
-- the device is fetched when it is opened with Wi-Fi on, and its row says so).
function Pack:prefix(query, max, all)
    local merged
    local scan = max * 4
    while true do
        merged = {}
        local capped = false
        for _i, idx in ipairs(self.indexes) do
            if idx:prefix(query, scan, merged) >= scan then capped = true end
        end
        -- Stable sort by folded title (table.sort is not stable: break ties by position).
        local keyed = {}
        for i, e in ipairs(merged) do keyed[i] = { e = e, k = fold(e.title), i = i } end
        table.sort(keyed, function(a, b)
            if a.k ~= b.k then return a.k < b.k end
            return a.i < b.i
        end)
        merged = {}
        for i, kk in ipairs(keyed) do merged[i] = kk.e end
        -- A pack cut at a middle size (or still arriving) has every title of its later tiers in titles.1.idx
        -- but only some of their parts: keep to the articles on the card, so no row ends in "Not yet".
        if not all and self.manifest and (self.shards_present or 0) < #self.manifest.shards then
            local kept = {}
            for _i, e in ipairs(merged) do
                if self:onCard(e.locator) then kept[#kept + 1] = e end
            end
            merged = kept
        end
        merged = M.oneRowPerArticle(merged, max)
        if not capped or #merged >= max or scan >= max * 256 then break end
        scan = scan * 4
    end
    return merged
end

--- Reads and decodes one block. Returns the raw string, or nil and a reason.
function Pack:readBlock(block)
    if not self:ensureWarm() then return nil, "no directory" end
    local rec = self.blocksdir:record(block)
    if not rec then return nil, "no such block" end
    local frame
    if not self.shard_present[rec.shard] then
        -- Not in a part on the device: one fetched by itself, when there is one.
        if not self:hasFetched(block) then return nil, "not on the card" end
        local f = io.open(self:fetchedPath(block), "rb")
        frame = f and f:read(rec.csize)
        if f then f:close() end
        if not frame or #frame ~= rec.csize then return nil, "not on the card" end
    else
        self.shard_handles = self.shard_handles or {}
        local fh = self.shard_handles[rec.shard]
        if not fh then
            fh = io.open(self.folder .. "/" .. self.manifest.shards[rec.shard + 1].file, "rb")
            if not fh then return nil, "shard unreadable" end
            self.shard_handles[rec.shard] = fh
        end
        fh:seek("set", rec.offset)
        frame = fh:read(rec.csize)
        if not frame or #frame ~= rec.csize then return nil, "shard read failed" end
    end
    local raw, err = self.zstd.decompress(self.dict, frame, rec.usize)
    if not raw then
        if not self.shard_present[rec.shard] then
            -- A kept block that does not decode (damaged on the card) is dropped, so that opening the article
            -- with Wi-Fi on fetches it again; left in place it would hide the article for good.
            os.remove(self:fetchedPath(block))
            self.fetched[block] = false
            return nil, "not on the card"
        end
        return nil, "block corrupt: " .. tostring(err)
    end
    return raw
end

--- Returns { title, headings, xhtml } or nil and a reason ("not on the card", "block corrupt", ...).
function Pack:readArticle(locator)
    local raw, err = self:readBlock(M.locatorBlock(locator))
    if not raw then return nil, err end
    local article = M.blockArticle(raw, M.locatorSlot(locator))
    if not article then return nil, "block corrupt" end
    return article
end

--- A random article from the essentials (the first tier): { title, locator, redirect = false }, or nil.
function Pack:random()
    if not self:ensureWarm() then return nil end
    local blocks = 0
    local shards = math.min(self:essentialShards(), self:shardsTotal())
    for i = 1, shards do
        local s = self.manifest.shards[i]
        blocks = s.first_block + s.blocks
    end
    if blocks == 0 then blocks = self.blocksdir.count end
    if blocks == 0 then return nil end
    if not self.rng_seeded then
        math.randomseed(os.time() + floor(os.clock() * 1000000))
        self.rng_seeded = true
    end
    for _attempt = 1, 8 do
        local block = math.random(0, blocks - 1)
        local rec = self.blocksdir:record(block)
        if rec and rec.slots > 0 then
            local locator = M.makeLocator(block, math.random(0, rec.slots - 1))
            if self:onCard(locator) then
                local article = self:readArticle(locator)
                if article then return { title = article.title, locator = locator, redirect = false } end
            end
        end
    end
    return nil
end

function Pack:loadState()
    local state = M.newState()
    local text = readWhole(self.folder .. "/state.json", 16 * 1024)
    if text then state:fromJson(text) end
    return state
end

function Pack:saveState(state)
    local f = io.open(self.folder .. "/state.json", "wb")
    if not f then return false end
    f:write(state:toJson())
    f:close()
    return true
end

return M
