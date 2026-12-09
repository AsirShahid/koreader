--[[--
The title fold of docs/apps/wikipedia-pack-format.md ("Sort key: the fold"). Pure Lua. Port of
WikipediaFold.h: `_` becomes a space, whitespace runs collapse, leading and trailing spaces go, ASCII
letters lowercase, and U+00C0..U+024F, Greek and Cyrillic fold through the generated table (accents
stripped, lowercased). Everything else passes through. The pack's indexes are sorted by this key, so
the device must produce exactly the builder's bytes (tests/wikipedia_fold_vectors.lua proves it).
]]

local data = require("shelf/items/wikipedia/fold_data")

local MAP = {}
for i = 1, #data, 2 do MAP[data[i]] = data[i + 1] end

local floor = math.floor
local char = string.char

local function in_range(cp)
    return (cp >= 0x00C0 and cp <= 0x024F) or (cp >= 0x0370 and cp <= 0x03FF) or (cp >= 0x0400 and cp <= 0x04FF)
end

local function encode(cp)
    if cp < 0x80 then return char(cp) end
    if cp < 0x800 then return char(0xC0 + floor(cp / 64), 0x80 + cp % 64) end
    if cp < 0x10000 then return char(0xE0 + floor(cp / 4096), 0x80 + floor(cp / 64) % 64, 0x80 + cp % 64) end
    return char(0xF0 + floor(cp / 262144), 0x80 + floor(cp / 4096) % 64, 0x80 + floor(cp / 64) % 64, 0x80 + cp % 64)
end

local function is_space(cp)
    return cp == 0x20 or cp == 0x5F or (cp >= 0x09 and cp <= 0x0D)
end

--- Folds a display title into its sort and lookup key.
local function fold(title)
    if not title:find("[\128-\255]") then
        local s = title:gsub("[ _\t\n\v\f\r]+", " ")
        s = s:gsub("%u", function(c) return char(c:byte() + 32) end)
        s = s:gsub("^ ", ""):gsub(" $", "")
        return s
    end
    local out = {}
    local n = 0
    local pending = false
    local i, len = 1, #title
    local byte = string.byte
    while i <= len do
        local c = byte(title, i)
        local cp, size
        if c < 0x80 then
            cp, size = c, 1
        else
            local need, v
            if c >= 0xC0 and c < 0xE0 then need, v = 1, c - 0xC0
            elseif c >= 0xE0 and c < 0xF0 then need, v = 2, c - 0xE0
            elseif c >= 0xF0 and c < 0xF8 then need, v = 3, c - 0xF0
            end
            if need and i + need <= len then
                local ok = true
                for k = 1, need do
                    local cc = byte(title, i + k)
                    if cc < 0x80 or cc >= 0xC0 then ok = false break end
                    v = v * 64 + (cc - 0x80)
                end
                if ok then cp, size = v, need + 1 end
            end
        end
        if not cp then
            -- Not UTF-8: the byte passes through like any other symbol.
            if pending then n = n + 1 out[n] = " " pending = false end
            n = n + 1
            out[n] = char(c)
            i = i + 1
        elseif is_space(cp) then
            if n > 0 then pending = true end
            i = i + size
        else
            if cp >= 0x41 and cp <= 0x5A then
                cp = cp + 32
            elseif in_range(cp) then
                cp = MAP[cp] or cp
            end
            if pending then n = n + 1 out[n] = " " pending = false end
            n = n + 1
            out[n] = encode(cp)
            i = i + size
        end
    end
    return table.concat(out)
end

return fold
