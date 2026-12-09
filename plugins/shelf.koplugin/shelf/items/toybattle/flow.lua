--[[--
Composing a Toy Battle move, one question at a time. Port of CrossPlay's ToyBattleFlow (the draft machine; the
shell machine lives in the screen). Pure Lua.

A Draft is { move = { kind = "place", steps = {...} }, step = 0, slotChosen, effectAnswered, baseAnswered }.
`pending` says what the board is waiting for, derived from the draft and the position, never stored. Every
answer is applied to a copy first and kept only if the draft can still be finished into a legal move, so no
sequence of taps can commit a move the rules would refuse.
]]

local bit = require("bit")
local band, bor, lshift = bit.band, bit.bor, bit.lshift
local Core = require("shelf/items/toybattle/core")

local Flow = {}

local KWAK, SKULLY, CAPN, JUMBO, HOOK, XB42, STAR, ROXY = 0, 1, 2, 3, 4, 5, 6, 7
local RECALL, DRAW, SHOVE, EXHUME, SUPPRESS, GATE, NULLIFY = 1, 2, 3, 4, 5, 6, 7

-- What the board is waiting for.
Flow.TROOP = "troop"               -- pick one off your rack
Flow.SLOT = "slot"                 -- pick where it goes
Flow.JUMBO_VICTIM = "jumbo"        -- which adjacent enemy troop Jumbo discards
Flow.DRAW_OFFER = "drawoffer"      -- Skully or Star: take the draw or decline it
Flow.STEAL_OFFER = "stealoffer"    -- XB-42: shoot into their rack or decline
Flow.CHAIN_OFFER = "chainoffer"    -- Cap'n: place a second troop or decline
Flow.RECALL_FROM = "recallfrom"    -- which of your other troops comes home
Flow.SHOVE_FROM = "shovefrom"      -- which adjacent enemy troop gets moved
Flow.SHOVE_TO = "shoveto"          -- and where it goes
Flow.EXHUME_KIND = "exhume"        -- which of your discarded troops comes back
Flow.BASE_OFFER = "baseoffer"      -- a special base with nothing to choose: take it or decline
Flow.READY = "ready"               -- nothing left to decide

-- Why a tap was refused.
Flow.REFUSALS = { "none", "notyours", "pinned", "nopath", "tooweak", "ownhq", "gated", "nullified", "nottarget",
    "nothingasked" }

local other = function(seat) return 1 - seat end

function Flow.newDraft()
    return { move = { kind = "place", steps = {} }, step = 0, slotChosen = false, effectAnswered = false, baseAnswered = false }
end

function Flow.clear(d)
    d.move = { kind = "place", steps = {} }
    d.step, d.slotChosen, d.effectAnswered, d.baseAnswered = 0, false, false, false
end

function Flow.empty(d) return #d.move.steps == 0 and not d.slotChosen end

local function copyStep(s)
    return { slot = s.slot, kind = s.kind, useEffect = s.useEffect, target = s.target, useBase = s.useBase,
        baseFrom = s.baseFrom, baseTo = s.baseTo, baseKind = s.baseKind }
end

function Flow.copyDraft(d)
    local steps = {}
    for i, s in ipairs(d.move.steps) do steps[i] = copyStep(s) end
    return { move = { kind = d.move.kind, steps = steps }, step = d.step, slotChosen = d.slotChosen,
        effectAnswered = d.effectAnswered, baseAnswered = d.baseAnswered }
end

local function current(d) return d.move.steps[d.step + 1] end

-- Which question a troop's effect asks, or READY when it asks nothing. Hook is READY because its effect is the
-- connection waiver, spent on the placement itself.
local function effectAsk(kind)
    if kind == SKULLY or kind == STAR then return Flow.DRAW_OFFER end
    if kind == XB42 then return Flow.STEAL_OFFER end
    if kind == CAPN then return Flow.CHAIN_OFFER end
    if kind == JUMBO then return Flow.JUMBO_VICTIM end
    return Flow.READY
end

--- The position a draft has already brought about: what the board LOOKS like mid-move. Base effects are
--- deliberately not replayed (the engine defers them until after all troop effects).
function Flow.projected(game, draft)
    local g = Core.clone(game)
    local seat = game.turn
    local steps = draft.move.steps
    for i = 0, draft.step do
        if i >= #steps then break end
        local s = steps[i + 1]
        local isCurrent = i == draft.step
        if isCurrent and not draft.slotChosen then break end
        local kind = s.kind
        local one = Core.placeMove(s.slot, kind, false)
        local settled = true
        if isCurrent then settled = draft.effectAnswered end
        if s.useEffect and kind ~= CAPN and (settled or kind == HOOK) then
            one.steps[1].useEffect = true
            one.steps[1].target = s.target
        end
        if not Core.apply(g, one) then return g end
        g.turn = seat
    end
    return g
end
local projected = Flow.projected

--- How many of `kind` are still in the mover's discard once the steps already composed have taken theirs.
function Flow.discardLeft(game, draft, kind)
    if kind < 0 or kind >= 8 then return 0 end
    local left = Core.discardCount(game, game.turn, kind)
    local b = Core.terrainAt(game.terrain)
    for i = 0, draft.step - 1 do
        local s = draft.move.steps[i + 1]
        if s and s.useBase then
            if s.slot < b.baseCount and b.special[s.slot] == EXHUME and s.baseKind == kind then left = left - 1 end
        end
    end
    return left > 0 and left or 0
end
local discardLeft = Flow.discardLeft

--- The question this draft still has to answer, given the position.
function Flow.pending(game, draft)
    if game.phase ~= 0 then return Flow.READY end
    local steps = draft.move.steps
    if #steps <= draft.step then return Flow.TROOP end
    if not draft.slotChosen then return Flow.SLOT end

    local s = current(draft)
    local kind = s.kind
    local b = Core.terrainAt(game.terrain)
    local seat = game.turn
    local slot = s.slot
    local g = projected(game, draft)
    local adjSlot = b.adj[slot]

    -- Landing on their H.Q. IS the win: nothing is left to ask.
    if slot >= b.baseCount then return Flow.READY end

    -- Station Metal-X: troop effects do not happen there, so there is no effect question to ask.
    local nullified = game.specialBases == 1 and Core.specialAt(b, slot) == NULLIFY

    if not draft.effectAnswered and not nullified then
        local ask = effectAsk(kind)
        if ask == Flow.JUMBO_VICTIM then
            for t = 0, b.baseCount - 1 do
                if band(adjSlot, lshift(1, t)) ~= 0 and Core.occupantSeat(g, t) == other(seat) then return Flow.JUMBO_VICTIM end
            end
        elseif ask == Flow.STEAL_OFFER then
            if Core.rackSize(g, other(seat)) > 0 then return Flow.STEAL_OFFER end
        elseif ask == Flow.DRAW_OFFER then
            if Core.reserveRemaining(g, seat) > 0 and Core.rackSize(g, seat) < Core.RACK_LIMIT then return Flow.DRAW_OFFER end
        elseif ask == Flow.CHAIN_OFFER then
            if draft.step + 1 < Core.MAX_CHAIN and #Core.legalPlacements(g, seat, 1) > 0 then return Flow.CHAIN_OFFER end
        end
    end

    if not draft.baseAnswered and game.specialBases == 1 then
        local sp = Core.specialAt(b, slot)
        if sp == DRAW then
            if Core.rackSize(g, seat) < Core.RACK_LIMIT and Core.reserveRemaining(g, seat) > 0 then return Flow.BASE_OFFER end
        elseif sp == SUPPRESS then
            if Core.rackSize(g, other(seat)) > 0 then return Flow.BASE_OFFER end
        elseif sp == EXHUME then
            if Core.rackSize(g, seat) < Core.RACK_LIMIT then
                for k = 0, 7 do
                    -- What is LEFT: an earlier grave in this same Cap'n chain may already have taken it.
                    if discardLeft(game, draft, k) > 0 then return Flow.EXHUME_KIND end
                end
            end
        elseif sp == RECALL then
            if Core.rackSize(g, seat) < Core.RACK_LIMIT then
                for t = 0, b.baseCount - 1 do
                    if t ~= slot and Core.occupantSeat(g, t) == seat then return Flow.RECALL_FROM end
                end
            end
        elseif sp == SHOVE then
            -- Two questions, and the second exists only once the first is answered.
            if s.useBase and s.baseFrom ~= nil then return Flow.SHOVE_TO end
            for t = 0, b.baseCount - 1 do
                if band(adjSlot, lshift(1, t)) ~= 0 and Core.occupantSeat(g, t) == other(seat) then return Flow.SHOVE_FROM end
            end
        end
    end

    -- A Cap'n that took its offer owes a second placement.
    if kind == CAPN and s.useEffect and draft.step + 1 >= #steps then return Flow.TROOP end

    return Flow.READY
end
local pending = Flow.pending

--- The troop kinds the rack should offer, as a bitmask over kinds.
function Flow.candidateTroops(game, draft)
    if pending(game, draft) ~= Flow.TROOP then return 0 end
    local g = projected(game, draft)
    local mask = 0
    for _i, st in ipairs(Core.legalPlacements(g, game.turn)) do mask = bor(mask, lshift(1, st.kind)) end
    return mask
end
local candidateTroops = Flow.candidateTroops

--- The slots a tap could legally land on right now, as a bitmask over slots (0 when the pending question is not
--- about a slot). The board draws markers from this and hit-tests against the same mask.
function Flow.candidateSlots(game, draft)
    local b = Core.terrainAt(game.terrain)
    local seat = game.turn
    local g = projected(game, draft)
    local mask = 0
    local ask = pending(game, draft)

    if ask == Flow.SLOT then
        local kind = current(draft).kind
        local reach = Core.reachable(g, seat)
        for s = 0, b.slotCount - 1 do
            if Core.placeableWith(g, seat, s, kind, true, reach) then mask = bor(mask, lshift(1, s)) end
        end
    elseif ask == Flow.JUMBO_VICTIM or ask == Flow.SHOVE_FROM then
        local from = current(draft).slot
        for t = 0, b.baseCount - 1 do
            if band(b.adj[from], lshift(1, t)) ~= 0 and Core.occupantSeat(g, t) == other(seat) then mask = bor(mask, lshift(1, t)) end
        end
    elseif ask == Flow.SHOVE_TO then
        local from = current(draft).baseFrom
        for t = 0, b.baseCount - 1 do
            if band(b.adj[from], lshift(1, t)) ~= 0 then mask = bor(mask, lshift(1, t)) end
        end
    elseif ask == Flow.RECALL_FROM then
        for t = 0, b.baseCount - 1 do
            if t ~= current(draft).slot and Core.occupantSeat(g, t) == seat then mask = bor(mask, lshift(1, t)) end
        end
    end
    return mask
end
local candidateSlots = Flow.candidateSlots

-- The answer functions without the completability gate. ------------------------------

local takeTroop, takeSlot, takeOffer, takeTarget

-- Finishes a draft the cheapest legal way: mandatory questions take the first candidate, optional ones are declined.
local function finishSomehow(game, d)
    for _i = 1, 24 do
        local a = pending(game, d)
        if a == Flow.READY then return end
        if a == Flow.TROOP then
            local offer = candidateTroops(game, d)
            if offer == 0 then return end
            local took = false
            for k = 0, 7 do
                if band(offer, lshift(1, k)) ~= 0 then
                    if not takeTroop(game, d, k) then return end
                    took = true
                    break
                end
            end
            if not took then return end
        elseif a == Flow.SLOT or a == Flow.SHOVE_TO then
            local mask = candidateSlots(game, d)
            if mask == 0 then return end
            for s = 0, 35 do
                if band(mask, lshift(1, s)) ~= 0 then
                    local ok
                    if a == Flow.SLOT then ok = takeSlot(game, d, s) else ok = takeTarget(game, d, s) end
                    if not ok then return end
                    break
                end
            end
        else
            -- Everything else is optional, and declining is the cheapest finish.
            if not takeOffer(game, d, false) then return end
        end
    end
end

local function completable(game, probe)
    finishSomehow(game, probe)
    return #probe.move.steps > 0 and Core.isLegal(game, probe.move)
end

takeTroop = function(game, draft, kind)
    if pending(game, draft) ~= Flow.TROOP then return false end
    local g = projected(game, draft)
    if g.rack[game.turn * 8 + kind + 1] == 0 then return false end

    -- A Cap'n chain advances to its next link before the troop lands on it.
    if #draft.move.steps > draft.step then
        if draft.step + 1 >= Core.MAX_CHAIN then return false end
        draft.step = draft.step + 1
        draft.slotChosen = false
        draft.effectAnswered = false
        draft.baseAnswered = false
    end
    draft.move.kind = "place"
    draft.move.steps[draft.step + 1] = { kind = kind, useEffect = false, useBase = false }
    return true
end

takeSlot = function(game, draft, slot)
    if pending(game, draft) ~= Flow.SLOT then return false end
    if band(candidateSlots(game, draft), lshift(1, slot)) == 0 then return false end
    local g = projected(game, draft)
    local s = current(draft)
    local kind = s.kind
    s.slot = slot
    -- Hook's waiver is not a separate choice: either the placement needed it or it did not.
    local reach = Core.reachable(g, game.turn)
    s.useEffect = kind == HOOK and not Core.placeableWith(g, game.turn, slot, kind, false, reach)
    draft.slotChosen = true
    return true
end

takeOffer = function(game, draft, take)
    local ask = pending(game, draft)
    local s = current(draft)
    if ask == Flow.DRAW_OFFER or ask == Flow.STEAL_OFFER or ask == Flow.CHAIN_OFFER then
        s.useEffect = take
        draft.effectAnswered = true
        return true
    elseif ask == Flow.JUMBO_VICTIM then
        if take then return false end -- taking it needs a target, not a yes
        s.useEffect = false
        draft.effectAnswered = true
        return true
    elseif ask == Flow.BASE_OFFER then
        s.useBase = take
        draft.baseAnswered = true
        return true
    elseif ask == Flow.RECALL_FROM or ask == Flow.SHOVE_FROM or ask == Flow.SHOVE_TO or ask == Flow.EXHUME_KIND then
        if take then return false end
        s.useBase = false
        s.baseFrom, s.baseTo, s.baseKind = nil, nil, nil
        draft.baseAnswered = true
        return true
    end
    return false
end

takeTarget = function(game, draft, slotOrKind)
    local ask = pending(game, draft)
    local s = current(draft)
    if ask == Flow.JUMBO_VICTIM then
        if band(candidateSlots(game, draft), lshift(1, slotOrKind)) == 0 then return false end
        s.useEffect = true
        s.target = slotOrKind
        draft.effectAnswered = true
        return true
    elseif ask == Flow.RECALL_FROM or ask == Flow.SHOVE_FROM then
        if band(candidateSlots(game, draft), lshift(1, slotOrKind)) == 0 then return false end
        s.useBase = true
        s.baseFrom = slotOrKind
        -- A shove still owes a destination; a recall does not.
        if ask == Flow.RECALL_FROM then draft.baseAnswered = true end
        return true
    elseif ask == Flow.SHOVE_TO then
        if band(candidateSlots(game, draft), lshift(1, slotOrKind)) == 0 then return false end
        s.baseTo = slotOrKind
        draft.baseAnswered = true
        return true
    elseif ask == Flow.EXHUME_KIND then
        if slotOrKind < 0 or slotOrKind >= 8 then return false end
        if discardLeft(game, draft, slotOrKind) == 0 then return false end
        s.useBase = true
        s.baseKind = slotOrKind
        draft.baseAnswered = true
        return true
    end
    return false
end

-- Each public answer is applied to a copy first and kept only if the draft could still be finished.
local function gated(take)
    return function(game, draft, arg)
        local probe = Flow.copyDraft(draft)
        if not take(game, probe, arg) or not completable(game, Flow.copyDraft(probe)) then return false end
        -- Copy the accepted probe back into the caller's draft table.
        draft.move, draft.step, draft.slotChosen = probe.move, probe.step, probe.slotChosen
        draft.effectAnswered, draft.baseAnswered = probe.effectAnswered, probe.baseAnswered
        return true
    end
end

Flow.answerTroop = gated(takeTroop)
Flow.answerSlot = gated(takeSlot)
Flow.answerOffer = gated(takeOffer)
Flow.answerTarget = gated(takeTarget)

-- Saying no, and saying why ------------------------------------------------------------

function Flow.whyNotTroop(game, draft, kind)
    if pending(game, draft) ~= Flow.TROOP then return "nothingasked" end
    local g = projected(game, draft)
    local seat = game.turn
    if g.rack[seat * 8 + kind + 1] == 0 then return "notyours" end
    if g.frozenKind[seat + 1] == kind then return "pinned" end
    if band(candidateTroops(game, draft), lshift(1, kind)) == 0 then return "nopath" end
    return "none"
end

function Flow.whyNotSlot(game, draft, slot)
    local ask = pending(game, draft)
    local b = Core.terrainAt(game.terrain)
    if slot < 0 or slot >= b.slotCount then return "nottarget" end
    if band(candidateSlots(game, draft), lshift(1, slot)) ~= 0 then return "none" end

    -- Everything past here is a refusal, and the job is to name which one.
    if ask ~= Flow.SLOT then return ask == Flow.READY and "nothingasked" or "nottarget" end

    local g = projected(game, draft)
    local seat = game.turn
    local kind = draft.move.steps[draft.step + 1].kind

    if slot >= b.baseCount and b.hqSeat[slot - b.baseCount] == seat then return "ownhq" end
    if game.specialBases == 1 then
        local admits = b.gate[slot]
        if admits ~= 0 and band(admits, lshift(1, kind)) == 0 then return "gated" end
    end
    local holder = slot < b.baseCount and Core.occupantSeat(g, slot) or 255
    if holder ~= 255 and holder ~= seat and not Core.covers(kind, Core.occupantTroop(g, slot)) then return "tooweak" end
    if game.specialBases == 1 and Core.specialAt(b, slot) == NULLIFY and kind == HOOK then return "nullified" end
    return "nopath"
end

return Flow
