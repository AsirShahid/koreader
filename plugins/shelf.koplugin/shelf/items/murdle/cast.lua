--[[--
Murdle: who and what a case is made of (port of MurdleCast.cpp). Pure Lua.

Categories: 0 suspects, 1 weapons, 2 places, 3 motives. All category, item and cast indices are
0-based, as in the C++, so a seed builds the same case in both versions. Cast entry tables are
0-indexed too: Cast.suspects[e] with e in 0 .. Cast.count[0] - 1.
]]

local bit = require("bit")
local Data = require("shelf/items/murdle/data")
local Rng = require("shelf/items/murdle/rng")

local Cast = {}

local function zero(list, make)
    local t = {}
    for i, v in ipairs(list) do t[i - 1] = make(v) end
    return t
end

Cast.suspects = zero(Data.suspects, function(r)
    return { name = r[1], handed = r[2], eyes = r[3], hair = r[4], inches = r[5] }
end)
Cast.weapons = zero(Data.weapons, function(r)
    return { name = r[1], phrase = r[2], trait = r[3], heavy = r[4] }
end)
Cast.places = zero(Data.places, function(r)
    return { name = r[1], phrase = r[2], trait = r[3], indoors = r[4] }
end)
Cast.motives = zero(Data.motives, function(r)
    return { name = r[1], phrase = r[2] }
end)

Cast.count = { [0] = #Data.suspects, #Data.weapons, #Data.places, #Data.motives }
Cast.SUSPECT_COUNT, Cast.WEAPON_COUNT, Cast.PLACE_COUNT, Cast.MOTIVE_COUNT =
    Cast.count[0], Cast.count[1], Cast.count[2], Cast.count[3]

local tables = { [0] = Cast.suspects, Cast.weapons, Cast.places, Cast.motives }

--- The table entry behind item `item` of category `cat` in a drawn cast.
function Cast.entry(cast, cat, item) return tables[cat][cast[cat][item]] end

--- The short uppercase name of table entry `entry` of category `cat`.
function Cast.castName(cat, entry) return tables[cat][entry].name end

-- Attribute tags (what produced a mask), as in MurdleCast.h.
Cast.ATTR_NONE = 0xFF
Cast.ATTR_TALLEST = 0xF0
Cast.ATTR_SHORTEST = 0xF1
Cast.ATTR_TALLER_THAN = 0x80
Cast.ATTR_SHORTER_THAN = 0x90
Cast.KIND_HANDED, Cast.KIND_EYES, Cast.KIND_HAIR = 0, 1, 2
function Cast.attrTag(kind, value) return kind * 16 + value end

local AXIS_HANDED, AXIS_EYES, AXIS_HAIR, AXIS_HEIGHT = 0, 1, 2, 3

local function letterIndex(name)
    local c = name:byte(1)
    if c >= 65 and c <= 90 then return c - 65 end
    if c >= 97 and c <= 122 then return c - 97 end
    return 0
end

local function motivesClash(a, b)
    for _i, pair in ipairs(Data.motive_clash) do
        if (pair[1] == a and pair[2] == b) or (pair[1] == b and pair[2] == a) then return true end
    end
    return false
end

local function newCast()
    local cast = {}
    for c = 0, 3 do
        cast[c] = {}
        for i = 0, 3 do cast[c][i] = 0 end
    end
    return cast
end

-- Draw order: scarcest category first (motives, places, weapons, suspects).
local ORDER = { 3, 2, 1, 0 }

local function drawOnce(seed, shape)
    local rng = Rng.new(bit.bxor(bit.tobit(seed), 0x5BF03635) % 4294967296)
    local cast = newCast()
    local used = 0
    for _i, cat in ipairs(ORDER) do
        if cat < shape.cats then
            local pool = {}
            local poolCount = 0
            local size = Cast.count[cat]
            for i = 0, size - 1 do
                local letter = letterIndex(Cast.castName(cat, i))
                if bit.band(used, bit.lshift(1, letter)) == 0 then
                    pool[poolCount] = i
                    poolCount = poolCount + 1
                end
            end
            if poolCount < shape.items then return nil end
            for i = 0, shape.items - 1 do
                local j = i + rng:below(poolCount - i)
                if cat == 3 then
                    for _t = 0, poolCount - i - 1 do
                        local clash = false
                        for k = 0, i - 1 do
                            if motivesClash(pool[j], cast[cat][k]) then clash = true break end
                        end
                        if not clash then break end
                        j = i + (j - i + 1) % (poolCount - i)
                    end
                end
                pool[i], pool[j] = pool[j], pool[i]
                cast[cat][i] = pool[i]
                used = bit.bor(used, bit.lshift(1, letterIndex(Cast.castName(cat, pool[i]))))
            end
        end
    end
    return cast
end

local function suspectAt(cast, i) return Cast.suspects[cast[0][i]] end

--- How many of the four dossier axes could carry a clue at all for this draw.
function Cast.dossierUsefulness(cast, shape)
    local items = shape.items
    local useful = 0
    for axis = 0, 2 do
        local splits = false
        for i = 0, items - 1 do
            if splits then break end
            local same = 0
            for j = 0, items - 1 do
                local a, b = suspectAt(cast, i), suspectAt(cast, j)
                local eq
                if axis == 0 then eq = a.handed == b.handed
                elseif axis == 1 then eq = a.eyes == b.eyes
                else eq = a.hair == b.hair end
                if eq then same = same + 1 end
            end
            if same > 0 and same < items then splits = true end
        end
        if splits then useful = useful + 1 end
    end
    local tallest, shortest = 0, 0
    for i = 1, items - 1 do
        if suspectAt(cast, i).inches > suspectAt(cast, tallest).inches then tallest = i end
        if suspectAt(cast, i).inches < suspectAt(cast, shortest).inches then shortest = i end
    end
    local tallTies, shortTies = 0, 0
    for i = 0, items - 1 do
        if suspectAt(cast, i).inches == suspectAt(cast, tallest).inches then tallTies = tallTies + 1 end
        if suspectAt(cast, i).inches == suspectAt(cast, shortest).inches then shortTies = shortTies + 1 end
    end
    if tallTies == 1 and shortTies == 1
        and suspectAt(cast, tallest).inches - suspectAt(cast, shortest).inches >= 4 then
        useful = useful + 1
    end
    return useful
end

local function copyCast(cast)
    local out = newCast()
    for c = 0, 3 do for i = 0, 3 do out[c][i] = cast[c][i] end end
    return out
end

--- Draws a cast for `shape` ({ cats, items }) from `seed`: no two items anywhere in the case share an
-- initial letter. Redraws (up to 12 times) while the dossier is decoration. Returns cast or nil.
function Cast.drawCast(seed, shape)
    local best, bestScore = nil, -1
    local function tiedHeights(c)
        for i = 0, shape.items - 1 do
            for j = i + 1, shape.items - 1 do
                if suspectAt(c, i).inches == suspectAt(c, j).inches then return true end
            end
        end
        return false
    end
    for attempt = 0, 11 do
        local cast = drawOnce((seed + Rng.mul32(attempt, 2654435761)) % 4294967296, shape)
        if not cast then return nil end
        local score = Cast.dossierUsefulness(cast, shape) - (tiedHeights(cast) and 2 or 0)
        if score > bestScore then
            bestScore = score
            best = copyCast(cast)
        end
        if score >= 3 then return cast end
    end
    return best
end

local function addMask(attrs, mask, tag, axis, full)
    if mask == 0 or mask == full then return end
    if attrs.count >= 16 then return end
    for i = 1, attrs.count do
        if attrs.mask[i] == mask then return end
    end
    attrs.count = attrs.count + 1
    attrs.mask[attrs.count] = mask
    attrs.tag[attrs.count] = tag
    attrs.axis[attrs.count] = axis
end

--- Every way this draw of suspects can be described without naming anybody. Lists are 1-based:
-- { count, mask[i], tag[i], axis[i] } for i = 1 .. count.
function Cast.attrMasksFor(cast, shape)
    local attrs = { count = 0, mask = {}, tag = {}, axis = {} }
    local items = shape.items
    local full = bit.lshift(1, items) - 1
    local function bitOf(i) return bit.lshift(1, i) end
    local function suspect(i) return suspectAt(cast, i) end

    for v = 0, 1 do
        local mask = 0
        for i = 0, items - 1 do
            if suspect(i).handed == v then mask = bit.bor(mask, bitOf(i)) end
        end
        addMask(attrs, mask, Cast.attrTag(Cast.KIND_HANDED, v), AXIS_HANDED, full)
    end
    for v = 0, 3 do
        local mask = 0
        for i = 0, items - 1 do
            if suspect(i).eyes == v then mask = bit.bor(mask, bitOf(i)) end
        end
        addMask(attrs, mask, Cast.attrTag(Cast.KIND_EYES, v), AXIS_EYES, full)
    end
    for v = 0, 4 do
        local mask = 0
        for i = 0, items - 1 do
            if suspect(i).hair == v then mask = bit.bor(mask, bitOf(i)) end
        end
        addMask(attrs, mask, Cast.attrTag(Cast.KIND_HAIR, v), AXIS_HAIR, full)
    end

    local tallest, shortest, tallTies, shortTies = 0, 0, 0, 0
    for i = 1, items - 1 do
        if suspect(i).inches > suspect(tallest).inches then tallest = i end
        if suspect(i).inches < suspect(shortest).inches then shortest = i end
    end
    for i = 0, items - 1 do
        if suspect(i).inches == suspect(tallest).inches then tallTies = tallTies + 1 end
        if suspect(i).inches == suspect(shortest).inches then shortTies = shortTies + 1 end
    end
    if tallTies == 1 then addMask(attrs, bitOf(tallest), Cast.ATTR_TALLEST, AXIS_HEIGHT, full) end
    if shortTies == 1 then addMask(attrs, bitOf(shortest), Cast.ATTR_SHORTEST, AXIS_HEIGHT, full) end

    -- Comparisons against a named suspect; a comparison against an extreme is a negation in disguise
    -- and is refused (`held < items - 1`).
    local useful = items - 1
    for i = 0, items - 1 do
        local taller, shorter, tallCount, shortCount = 0, 0, 0, 0
        for j = 0, items - 1 do
            if j ~= i then
                if suspect(j).inches > suspect(i).inches then
                    taller = bit.bor(taller, bitOf(j))
                    tallCount = tallCount + 1
                end
                if suspect(j).inches < suspect(i).inches then
                    shorter = bit.bor(shorter, bitOf(j))
                    shortCount = shortCount + 1
                end
            end
        end
        if tallCount < useful then addMask(attrs, taller, Cast.ATTR_TALLER_THAN + i, AXIS_HEIGHT, full) end
        if shortCount < useful then addMask(attrs, shorter, Cast.ATTR_SHORTER_THAN + i, AXIS_HEIGHT, full) end
    end
    return attrs
end

return Cast
