-- The medicine set of a Wikipedia pack: which of its blocks hold a medicine, anatomy, pharmacology, microbiology,
-- physiology, neuroscience or related article, so that those can be fetched on their own (Installer:startMedicine) when
-- the pack on the device is a part of the pack (Asir, Dec 27: "lets get every medicine/medicine related article
-- downloaded too. Given that I don't have space for all 10gb, I'm downloading 4gb rn").
--
-- The set is a bitmap with one bit per block of one build of the pack, made by gen/wikipedia/build_medicine_set.py
-- from the articles the English Wikipedia projects (Medicine, Anatomy, Pharmacology, ...) have tagged, and shipped in
-- sets/<build key>.bin beside this file. The key is the first 16 characters of the build's blocks.dir checksum
-- (Pack.fetchedKeyOf): a set is read for the pack it was made for and for no other, so a rebuilt pack numbering its
-- blocks differently never gets the old set's blocks (it gets no set until a new one ships).
local bit = require("bit")

local M = {}
M.MAGIC = "WKMS"
M.HEADER = 36

-- Where the sets are. Tests point it at a folder of their own.
M.DIR = nil

local function here()
    local src = debug.getinfo(1, "S").source or ""
    return (src:gsub("^@", ""):gsub("/[^/]*$", ""))
end

function M.dir() return M.DIR or (here() .. "/sets") end

local function u32(s, o)
    local a, b, c, d = s:byte(o, o + 3)
    return a + b * 256 + c * 65536 + d * 16777216
end

--- A set from its file's bytes: { key, blocks (in the pack), articles, count (blocks in the set), bits }, or nil and why.
function M.parse(data)
    if type(data) ~= "string" or #data < M.HEADER or data:sub(1, 4) ~= M.MAGIC or data:byte(5) ~= 1 then
        return nil, "not a medicine set"
    end
    local set = { key = data:sub(9, 24), blocks = u32(data, 25), articles = u32(data, 29), count = u32(data, 33) }
    if #data ~= M.HEADER + math.ceil(set.blocks / 8) then return nil, "the medicine set is cut short" end
    set.bits = data:sub(M.HEADER + 1)
    return setmetatable(set, { __index = M })
end

--- The set for the pack build `key` (Pack.fetchedKeyOf), or nil and why.
function M.load(key)
    if type(key) ~= "string" or not key:match("^[%w%.%-_]+$") then return nil, "no build key" end
    local f = io.open(M.dir() .. "/" .. key .. ".bin", "rb")
    if not f then return nil, "There is no medicine list for this build of the pack." end
    local data = f:read("*a")
    f:close()
    local set, why = M.parse(data)
    if not set then return nil, why end
    if set.key ~= key then return nil, "the medicine list is for another build of the pack" end
    return set
end

--- True when block `b` (from 0) is in the set.
function M.has(set, b)
    if b < 0 or b >= set.blocks then return false end
    local byte = set.bits:byte(math.floor(b / 8) + 1)
    return byte ~= nil and bit.band(bit.rshift(byte, b % 8), 1) == 1
end

--- Calls f(block) for every block of the set, in order, from `first` (default 0) to `last` (default every block).
function M.each(set, f, first, last)
    local lo, hi = first or 0, math.min(last or set.blocks - 1, set.blocks - 1)
    for b = lo, hi do
        local byte = set.bits:byte(math.floor(b / 8) + 1)
        if byte ~= 0 and bit.band(bit.rshift(byte, b % 8), 1) == 1 then f(b) end
    end
end

--- The bytes of a set file for the given 0-based `blocks` of a pack of `total` blocks (tests, and the builder's twin).
function M.encode(key, total, blocks, articles)
    local bits = {}
    for i = 1, math.ceil(total / 8) do bits[i] = 0 end
    local seen, n = {}, 0
    for _i, b in ipairs(blocks) do
        if not seen[b] then
            seen[b] = true
            n = n + 1
            local i = math.floor(b / 8) + 1
            bits[i] = bit.bor(bits[i], bit.lshift(1, b % 8))
        end
    end
    local function le(v) return string.char(v % 256, math.floor(v / 256) % 256, math.floor(v / 65536) % 256, math.floor(v / 16777216) % 256) end
    local out = {}
    for i = 1, #bits do out[i] = string.char(bits[i]) end
    return M.MAGIC .. "\1\0\0\0" .. key .. le(total) .. le(articles or n) .. le(n) .. table.concat(out)
end

return M
