--[[--
Murdle: turning a clue into a sentence (port of MurdleText.cpp). Pure Lua.

A clue is a mask; a sentence is a rendering of that mask. The wording lives only here.
]]

local bit = require("bit")
local Cast = require("shelf/items/murdle/cast")
local Core = require("shelf/items/murdle/core")

local band = bit.band
local NOBODY, NO_ATTR = Core.NOBODY, Core.NO_ATTR
local SUSPECT, WEAPON, LOCATION, MOTIVE = 0, 1, 2, 3

local Text = {}

--- Longest label (name) the cast tables produce, and the longest clue sentence (as in the C++).
Text.LABEL_MAX = 16
Text.LINE_MAX = 160

--- Shown when a tap could only be honoured by taking away a tick the player made.
Text.BLOCKED_NOTICE = "Already ticked elsewhere"

local function lowestBit(mask)
    for i = 0, 7 do
        if band(mask, bit.lshift(1, i)) ~= 0 then return i end
    end
    return 0
end

local function highestBit(mask)
    local found = 0
    for i = 0, 7 do
        if band(mask, bit.lshift(1, i)) ~= 0 then found = i end
    end
    return found
end

local function missingBit(mask, items)
    for i = 0, items - 1 do
        if band(mask, bit.lshift(1, i)) == 0 then return i end
    end
    return 0
end

local function suspectOf(p, item) return Cast.suspects[p.cast[SUSPECT][item]] end
local function weaponOf(p, item) return Cast.weapons[p.cast[WEAPON][item]] end
local function placeOf(p, item) return Cast.places[p.cast[LOCATION][item]] end
local function motiveOf(p, item) return Cast.motives[p.cast[MOTIVE][item]] end

-- The form a fixture takes inside a sentence, preposition and article attached.
local function phraseOf(p, cat, item)
    if cat == SUSPECT then return suspectOf(p, item).name end
    if cat == WEAPON then return weaponOf(p, item).phrase end
    if cat == LOCATION then return placeOf(p, item).phrase end
    return motiveOf(p, item).phrase
end

local function capitalise(s)
    return (s:gsub("^%l", string.upper))
end

--- The short uppercase label: what the legend, the accusation and the grid axes use.
function Text.label(p, cat, item)
    if cat == SUSPECT then return suspectOf(p, item).name end
    if cat == WEAPON then return weaponOf(p, item).name end
    if cat == LOCATION then return placeOf(p, item).name end
    return motiveOf(p, item).name
end

local CATEGORY_NAMES = { [0] = "Suspects", "Weapons", "Places", "Motives" }
--- Heading for a category.
function Text.categoryName(cat) return CATEGORY_NAMES[cat] or "" end

--- One letter per item of a category (its own initial; the draw guarantees they never collide).
function Text.axisLetters(p, cat)
    local out = {}
    for i = 0, p.shape.items - 1 do
        out[i] = Text.label(p, cat, i):sub(1, 1):upper()
    end
    return out
end

--- The detail a fixture is known by, for the case file. Only the category the body clue uses shows its
-- details (showing the crime scene's alone would name it). Empty for everything else.
function Text.trait(p, cat, item)
    local detailCat = -1
    for _i, clue in ipairs(p.clues) do
        if clue.anchor == 1 then detailCat = clue.targetCat end
    end
    if cat ~= detailCat then return "" end
    if cat == WEAPON then return weaponOf(p, item).trait end
    if cat == LOCATION then return placeOf(p, item).trait end
    return ""
end

-- "the killer", "ANNA", "the suspect with the hammer", "the one in the study", "the suspect driven by greed".
local function anchorPhrase(p, clue)
    if clue.anchor == 1 then return "the killer" end
    local cat, item = clue.anchorCat, clue.anchorItem
    if cat == SUSPECT then return suspectOf(p, item).name end
    if cat == WEAPON then return "the suspect with " .. weaponOf(p, item).phrase end
    if cat == LOCATION then return "the one " .. placeOf(p, item).phrase end
    return "the suspect driven by " .. motiveOf(p, item).phrase
end

local EYE_WORDS = { [0] = "brown", "blue", "green", "hazel" }
local HAIR_WORDS = { [0] = "black", "brown", "blond", "red", "grey" }

local function attributePhrase(p, attr)
    if attr == NO_ATTR then return nil end
    if attr == Cast.ATTR_TALLEST then return "was the tallest of them" end
    if attr == Cast.ATTR_SHORTEST then return "was the shortest of them" end
    if attr >= Cast.ATTR_TALLER_THAN and attr < Cast.ATTR_TALLER_THAN + 4 then
        return "was taller than " .. suspectOf(p, attr - Cast.ATTR_TALLER_THAN).name
    end
    if attr >= Cast.ATTR_SHORTER_THAN and attr < Cast.ATTR_SHORTER_THAN + 4 then
        return "was shorter than " .. suspectOf(p, attr - Cast.ATTR_SHORTER_THAN).name
    end
    local kind, value = math.floor(attr / 16), attr % 16
    if kind == Cast.KIND_HANDED then return "was " .. (value == 0 and "left-handed" or "right-handed") end
    if kind == Cast.KIND_EYES then return "had " .. EYE_WORDS[value % 4] .. " eyes" end
    if kind == Cast.KIND_HAIR then return "had " .. (HAIR_WORDS[value < 5 and value or 0]) .. " hair" end
    return nil
end

local FORMS = {
    [SUSPECT] = { positive = "was %s", negative = "was not %s", either = "was either %s or %s" },
    [WEAPON] = { positive = "carried %s", negative = "did not carry %s", either = "carried either %s or %s" },
    [LOCATION] = { positive = "was %s", negative = "was not %s", either = "was either %s or %s" },
    [MOTIVE] = { positive = "was driven by %s", negative = "was not driven by %s", either = "was driven by %s or by %s" },
}

-- "FELIX did not carry the pan", not "whoever carried the pan was not FELIX": clues about a suspect start with the person.
local function suspectSidePhrase(p, clue)
    if clue.targetCat ~= SUSPECT then return nil end
    if clue.attr ~= NO_ATTR or clue.anchor == 1 then return nil end
    local items = p.shape.items
    local set = Core.popcount(clue.targetMask)
    local what = phraseOf(p, clue.anchorCat, clue.anchorItem)
    local did, didNot
    if clue.anchorCat == WEAPON then
        did, didNot = "%s carried %s", "%s did not carry %s"
    elseif clue.anchorCat == LOCATION then
        did, didNot = "%s was %s", "%s was not %s"
    elseif clue.anchorCat == MOTIVE then
        did, didNot = "%s was driven by %s", "%s was not driven by %s"
    else
        return nil
    end
    if set == 1 then
        return string.format(did, suspectOf(p, lowestBit(clue.targetMask)).name, what)
    end
    if set == items - 1 then
        return string.format(didNot, suspectOf(p, missingBit(clue.targetMask, items)).name, what)
    end
    if set == 2 then
        local pair = string.format("%s or %s", suspectOf(p, lowestBit(clue.targetMask)).name,
            suspectOf(p, highestBit(clue.targetMask)).name)
        return "Either " .. string.format(did, pair, what)
    end
    return nil
end

local function predicatePhrase(p, clue)
    local attr = attributePhrase(p, clue.attr)
    if attr then return attr end
    local items = p.shape.items
    local mask = clue.targetMask
    local set = Core.popcount(mask)
    local forms = FORMS[clue.targetCat] or FORMS[SUSPECT]
    if set == 1 then return string.format(forms.positive, phraseOf(p, clue.targetCat, lowestBit(mask))) end
    if set == items - 1 then return string.format(forms.negative, phraseOf(p, clue.targetCat, missingBit(mask, items))) end
    return string.format(forms.either, phraseOf(p, clue.targetCat, lowestBit(mask)),
        phraseOf(p, clue.targetCat, highestBit(mask)))
end

--- Clue number `index` (1-based) as a sentence with its full stop.
function Text.clueLine(p, index)
    local clue = p.clues[index]
    if not clue then return "" end

    if clue.anchor == 1 then
        local which = lowestBit(clue.targetMask)
        if clue.targetCat == WEAPON then
            return string.format("The body was found beside the weapon with %s.", weaponOf(p, which).trait)
        end
        return string.format("The body was found where there was %s.", placeOf(p, which).trait)
    end

    if clue.speaker ~= NOBODY then
        local item = lowestBit(clue.targetMask)
        local weapon = clue.targetCat == WEAPON
        local body
        if clue.anchorItem == clue.speaker then
            body = string.format(weapon and "I carried %s" or "I was %s", phraseOf(p, clue.targetCat, item))
        else
            body = string.format(weapon and "%s carried %s" or "%s was %s", suspectOf(p, clue.anchorItem).name,
                phraseOf(p, clue.targetCat, item))
        end
        return string.format("%s says: \"%s.\"", suspectOf(p, clue.speaker).name, body)
    end

    local whole = suspectSidePhrase(p, clue)
    if whole then return capitalise(whole) .. "." end
    return capitalise(anchorPhrase(p, clue)) .. " " .. predicatePhrase(p, clue) .. "."
end

--- "left-handed, green eyes, black hair, 5'8\"": only the dossier columns this case's clues actually use.
function Text.suspectAttributes(p, item)
    local s = suspectOf(p, item)
    local used = {}
    for _i, clue in ipairs(p.clues) do
        local tag = clue.attr
        if tag ~= NO_ATTR then
            if tag >= Cast.ATTR_TALLER_THAN then
                used[3] = true
            else
                local kind = math.floor(tag / 16)
                if kind < 3 then used[kind] = true end
            end
        end
    end
    local parts = {}
    if used[0] then parts[#parts + 1] = s.handed == 0 and "left-handed" or "right-handed" end
    if used[1] then parts[#parts + 1] = EYE_WORDS[s.eyes] .. " eyes" end
    if used[2] then parts[#parts + 1] = HAIR_WORDS[s.hair] .. " hair" end
    if used[3] then parts[#parts + 1] = string.format("%d'%d\"", math.floor(s.inches / 12), s.inches % 12) end
    return table.concat(parts, ", ")
end

--- "It was ANNA with the hammer in the kitchen, driven by greed." picks[cat] is the chosen item.
function Text.accusationLine(p, picks)
    local tail = ""
    if p.shape.cats > MOTIVE then
        tail = ", driven by " .. motiveOf(p, picks[MOTIVE]).phrase
    end
    return string.format("It was %s with %s %s%s.", suspectOf(p, picks[SUSPECT]).name,
        weaponOf(p, picks[WEAPON]).phrase, placeOf(p, picks[LOCATION]).phrase, tail)
end

return Text
