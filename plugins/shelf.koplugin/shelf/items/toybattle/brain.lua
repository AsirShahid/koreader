--[[--
The Toy Battle opponent. Port of CrossPlay's ToyBattleBrain. Pure Lua.

It cannot cheat: `observe` builds a view from what a player opposite could see (the board, the discards, rack
sizes and the multiset the enemy rack must have been drawn from) and clears the seed, so neither reserve can be read.

Three rungs: RECRUIT (greedy on the hand-tuned evaluation), SERGEANT (beam 8 at depth 3, same evaluation),
GENERAL (the same search with the FITTED evaluation weights).

chooseMove takes an optional `slice` callback, called every few positions; the screen uses it to yield a
coroutine so a long computer turn never freezes painting.
]]

local bit = require("bit")
local band, bxor, lshift, rshift = bit.band, bit.bxor, bit.lshift, bit.rshift
local Core = require("shelf/items/toybattle/core")

local Brain = {}

Brain.RECRUIT, Brain.SERGEANT, Brain.GENERAL = 0, 1, 2
Brain.SKILL_COUNT = 3
Brain.SKILL_NAMES = { [0] = "Recruit", "Sergeant", "General" }
Brain.SKILL_BLURBS = { [0] = "Looks one move ahead", "Reads your reply", "Weighs both ways to win" }

local mix32, mul32, u32 = Core.mix32, Core.mul32, Core.u32
local popcount = Core.popcount
local rackSize, occupiedBy, reachable = Core.rackSize, Core.occupiedBy, Core.reachable
local clone, tryApply, isLegal = Core.clone, Core.tryApply, Core.isLegal

local DRAW, SHOVE, EXHUME, SUPPRESS, RECALL = Core.DRAW, Core.SHOVE, Core.EXHUME, Core.SUPPRESS, Core.RECALL

-- Scores far enough apart that no positional term can outweigh the result of the game.
local WIN, LOSS = 1000000, -1000000
-- Hanging an H.Q. loses next turn, so it is worth almost as much as losing, but not exactly.
local HANGS_HQ = -500000
-- Every terminal score is discounted by how deep it was found.
local PLY_PENALTY = 4

local MAX_CANDIDATES = 512
local MAX_PLACEMENTS_OFFERED = 96

local function other(seat) return 1 - seat end

local function terminalScore(g, seat, ply)
    if g.winner == 255 then return 0 end
    return g.winner == seat and (WIN - ply * PLY_PENALTY) or (LOSS + ply * PLY_PENALTY)
end

-- The policy the search assumes the opponent is playing. Greedy on purpose.
local MODEL = { beam = 0, depth = 2, material = true, fitted = false }

--- The policy behind a rung.
function Brain.policyFor(skill)
    if skill == Brain.RECRUIT then return { beam = 0, depth = 2, material = true, fitted = false } end
    local p = { beam = 8, depth = 3, material = true, fitted = false }
    if skill == Brain.SERGEANT then return p end
    p.fitted = true
    return p
end

-- Observing ---------------------------------------------------------------------

--- What `seat` can see of `game`: a playable view with the enemy rack reconstructed from the public multiset.
function Brain.observe(game, seat)
    local o = { seat = seat, unseen = {} }
    local foe = other(seat)
    o.opponentRackSize = rackSize(game, foe)

    local onBoard = { [0] = 0, 0, 0, 0, 0, 0, 0, 0 }
    for i = 1, game.placementCount do
        local tile = game.placeTile[i]
        if rshift(tile, 3) == foe then onBoard[band(tile, 7)] = onBoard[band(tile, 7)] + 1 end
    end
    for k = 0, 7 do
        local left = 3 - onBoard[k] - Core.discardCount(game, foe, k)
        o.unseen[k] = left > 0 and left or 0
    end

    local view = clone(game)
    -- The seed decides both shuffles: carrying it would hand over the enemy's reserve. Cleared.
    view.seed = 0
    local pool = {}
    for k = 0, 7 do
        pool[k] = o.unseen[k]
        view.rack[foe * 8 + k + 1] = 0
    end
    for _i = 1, o.opponentRackSize do
        local best = -1
        for k = 0, 7 do
            if pool[k] ~= 0 and (best < 0 or pool[k] > pool[best]) then best = k end
        end
        if best < 0 then break end
        pool[best] = pool[best] - 1
        view.rack[foe * 8 + best + 1] = view.rack[foe * 8 + best + 1] + 1
    end
    o.view = view
    return o
end

-- Threats -----------------------------------------------------------------------

local detail = {}
Brain.detail = detail

--- Can the seat that is not `seat` place a troop on one of `seat`'s H.Q. right now? Exact, from the board.
function detail.hqIsExposed(v, seat, unseen, opponentRackSize)
    if v.phase ~= 0 then return false end
    if opponentRackSize <= 0 then return false end
    local b = Core.terrainAt(v.terrain)
    local foe = other(seat)
    local reach = reachable(v, foe)
    for i = 0, b.hqCount - 1 do
        if b.hqSeat[i] == seat then
            local slot = b.baseCount + i
            if band(reach, lshift(1, slot)) ~= 0 then
                -- Any troop takes an H.Q., so reaching it is enough unless a gate is in the way.
                local admits = v.specialBases == 1 and b.gate[slot] or 0
                if admits == 0 then return true end
                for k = 0, 7 do
                    if band(admits, lshift(1, k)) ~= 0 and unseen[k] > 0 then return true end
                end
            end
        end
    end
    return false
end
local hqIsExposed = detail.hqIsExposed

-- Fitted by tools_local/toybattle/fit_eval.py over 28,823 self-play positions (logistic regression on win/loss,
-- scaled so a medal stays at 400). The features are distances to winning, not a description of the board.
local FIT_MEDALS_TO_GO = 400
local FIT_THEIR_MEDALS_TO_GO = 378
local FIT_REGIONS_READY = 164
local FIT_THEIR_REGIONS_READY = 109
local FIT_HQ_TAKEABLE = 2161
local FIT_MY_HQ_TAKEABLE = 536
local FIT_HQ_REACH = 477
local FIT_BASES = 300
local FIT_REACH = 32
local FIT_RACK = 347

-- Can `seat` capture an enemy H.Q. right now? Exact and cheap.
local function hqIsTakeable(v, seat)
    if v.phase ~= 0 then return false end
    local b = Core.terrainAt(v.terrain)
    local reach = reachable(v, seat)
    for i = 0, b.hqCount - 1 do
        if b.hqSeat[i] ~= seat then
            local slot = b.baseCount + i
            if band(reach, lshift(1, slot)) ~= 0 then
                local admits = v.specialBases == 1 and b.gate[slot] or 0
                if admits == 0 then return rackSize(v, seat) > 0 end
                for k = 0, 7 do
                    if band(admits, lshift(1, k)) ~= 0 and v.rack[seat * 8 + k + 1] > 0 then return true end
                end
            end
        end
    end
    return false
end
detail.hqIsTakeable = hqIsTakeable

local bnot = bit.bnot

local function fittedScore(v, seat, opponentRackSize)
    local b = Core.terrainAt(v.terrain)
    local foe = other(seat)
    local mine, theirs = occupiedBy(v, seat), occupiedBy(v, foe)
    local myReach, theirReach = reachable(v, seat), reachable(v, foe)

    local score = -(b.medalsObjective - v.medals[seat + 1]) * FIT_MEDALS_TO_GO
    score = score + (b.medalsObjective - v.medals[foe + 1]) * FIT_THEIR_MEDALS_TO_GO

    local ready, theirReady = 0, 0
    for r = 0, b.regionCount - 1 do
        if band(v.regionsTaken, lshift(1, r)) == 0 then
            local need = b.regions[r].bases
            if popcount(band(need, bnot(mine))) == 1 then ready = ready + b.regions[r].medals end
            if popcount(band(need, bnot(theirs))) == 1 then theirReady = theirReady + b.regions[r].medals end
        end
    end
    score = score + ready * FIT_REGIONS_READY
    score = score - theirReady * FIT_THEIR_REGIONS_READY

    if hqIsTakeable(v, seat) then
        score = score + FIT_HQ_TAKEABLE
    else
        for i = 0, b.hqCount - 1 do
            if b.hqSeat[i] ~= seat then
                if band(myReach, lshift(1, b.baseCount + i)) ~= 0 then
                    score = score + FIT_HQ_REACH
                    break
                end
            end
        end
    end
    for i = 0, b.hqCount - 1 do
        if b.hqSeat[i] == seat then
            if band(theirReach, lshift(1, b.baseCount + i)) ~= 0 then
                score = score - FIT_MY_HQ_TAKEABLE
                break
            end
        end
    end

    score = score + (popcount(mine) - popcount(theirs)) * FIT_BASES
    score = score + (popcount(myReach) - popcount(theirReach)) * FIT_REACH
    score = score + (rackSize(v, seat) - opponentRackSize) * FIT_RACK
    return score
end

function detail.evaluate(v, seat, unseen, opponentRackSize, policy)
    local foe = other(seat)
    if v.phase == 1 then
        if v.winner == 255 then return 0 end
        return v.winner == seat and WIN or LOSS
    end

    -- Every policy keeps the two reflexes: take the win in front of you, and do not leave your H.Q. open.
    local score = 0
    if hqIsExposed(v, seat, unseen, opponentRackSize) then score = score + HANGS_HQ end
    if not policy.material then return score end
    if policy.fitted then return score + fittedScore(v, seat, opponentRackSize) end

    -- Medals are permanent, so they dominate everything positional.
    score = score + (v.medals[seat + 1] - v.medals[foe + 1]) * 400

    local mine, theirs = occupiedBy(v, seat), occupiedBy(v, foe)
    score = score + (popcount(mine) - popcount(theirs)) * 25
    score = score + popcount(reachable(v, seat)) * 8
    score = score - popcount(reachable(v, foe)) * 8

    score = score + rackSize(v, seat) * 6
    score = score - opponentRackSize * 6
    return score
end
local evaluate = detail.evaluate

-- Candidate moves ---------------------------------------------------------------

detail.cost = { positions = 0, worstPerMove = 0, ceilingHits = 0 }
function detail.resetCost() detail.cost = { positions = 0, worstPerMove = 0, ceilingHits = 0 } end

local function placeStep(slot, kind, useEffect, target)
    return { kind = "place", steps = { { slot = slot, kind = kind, useEffect = useEffect or false, target = target, useBase = false } } }
end

--- Every move worth considering from here, effect and base-effect choices included. Bounded like the C++.
function detail.candidates(obs, max)
    local v = obs.view
    local b = Core.terrainAt(v.terrain)
    local seat = obs.seat
    local out, n = {}, 0
    local adj = b.adj

    local function add(m)
        if n < max and isLegal(v, m) then
            n = n + 1
            out[n] = m
        end
    end

    add(Core.drawMove())

    local steps = Core.legalPlacements(v, seat, MAX_PLACEMENTS_OFFERED)
    for i = 1, #steps do
        if n >= max then break end
        local kind, slot, forced = steps[i].kind, steps[i].slot, steps[i].useEffect

        add(placeStep(slot, kind, forced))
        if kind ~= 0 and kind ~= 7 and not forced then add(placeStep(slot, kind, true)) end

        -- Jumbo picks a victim. Every adjacent enemy troop is worth considering.
        if kind == 3 then
            local target = 0
            while target < b.baseCount and n < max do
                if band(adj[slot], lshift(1, target)) ~= 0 then add(placeStep(slot, kind, true, target)) end
                target = target + 1
            end
        end

        -- Cap'n's chain, generated against the position the Cap'n leaves. Bounded to the first few.
        if kind == 2 then
            local staged = clone(v)
            if Core.apply(staged, placeStep(slot, kind, false)) then
                staged.turn = seat
                local extra = Core.legalPlacements(staged, seat, MAX_PLACEMENTS_OFFERED)
                local cap = #extra < 24 and #extra or 24
                for j = 1, cap do
                    if n >= max then break end
                    local chained = placeStep(slot, kind, true)
                    Core.chain(chained, extra[j].slot, extra[j].kind, extra[j].useEffect)
                    add(chained)
                end
            end
        end

        -- The special base underneath, with the choices it needs.
        if v.specialBases == 1 and slot < b.baseCount then
            local sp = b.special[slot]
            if sp == DRAW or sp == SUPPRESS then
                local m = placeStep(slot, kind, forced)
                m.steps[1].useBase = true
                add(m)
            elseif sp == RECALL then
                local from = 0
                while from < b.baseCount and n < max do
                    if Core.occupantSeat(v, from) == seat then
                        local m = placeStep(slot, kind, forced)
                        m.steps[1].useBase = true
                        m.steps[1].baseFrom = from
                        add(m)
                    end
                    from = from + 1
                end
            elseif sp == EXHUME then
                local k = 0
                while k < 8 and n < max do
                    if Core.discardCount(v, seat, k) ~= 0 then
                        local m = placeStep(slot, kind, forced)
                        m.steps[1].useBase = true
                        m.steps[1].baseKind = k
                        add(m)
                    end
                    k = k + 1
                end
            elseif sp == SHOVE then
                local from = 0
                while from < b.baseCount and n < max do
                    if band(adj[slot], lshift(1, from)) ~= 0 then
                        local to = 0
                        while to < b.baseCount and n < max do
                            if band(adj[from], lshift(1, to)) ~= 0 then
                                local m = placeStep(slot, kind, forced)
                                m.steps[1].useBase = true
                                m.steps[1].baseFrom = from
                                m.steps[1].baseTo = to
                                add(m)
                            end
                            to = to + 1
                        end
                    end
                    from = from + 1
                end
            end
        end
    end
    if n >= max then detail.cost.ceilingHits = detail.cost.ceilingHits + 1 end
    return out, n
end
local candidates = detail.candidates

-- Choosing ----------------------------------------------------------------------

--- The move this rung (or policy table) would play. `slice` is an optional function called every few positions.
function Brain.chooseMove(obs, skillOrPolicy, slice)
    local policy = type(skillOrPolicy) == "table" and skillOrPolicy or Brain.policyFor(skillOrPolicy)
    local cost = detail.cost
    local startPositions = cost.positions
    local options, n = candidates(obs, MAX_CANDIDATES)
    if n == 0 then return Core.drawMove() end -- nothing is legal; the caller is about to end the game

    local seat = obs.seat
    local chosen = options[1]
    local bestScore = LOSS - 1
    local bestJitter = 0
    local scores = {}

    -- Ties are broken by a hash of the position and the candidate, not by board order: deterministic, but a
    -- flat score does not read as a machine walking a list.
    local view = obs.view
    local positionHash = bxor(view.seed, lshift(view.placementCount, 8))
    for i = 1, view.placementCount do
        positionHash = bit.tobit(mul32(positionHash, 31) + view.placeSlot[i] + lshift(view.placeTile[i], 5))
    end
    positionHash = u32(positionHash)

    local function tick()
        cost.positions = cost.positions + 1
        if slice and cost.positions % 24 == 0 then slice() end
    end

    for i = 1, n do
        local after = clone(view)
        if not tryApply(after, options[i]) then
            scores[i] = LOSS - 1
        else
            tick()
            local score
            if after.phase == 1 then
                score = terminalScore(after, seat, 1)
            else
                score = evaluate(after, seat, obs.unseen, obs.opponentRackSize, policy)
            end
            scores[i] = score
            local jitter = mix32(bxor(positionHash, mul32(i - 1, 2654435761)))
            if score > bestScore or (score == bestScore and jitter > bestJitter) then
                bestScore = score
                bestJitter = jitter
                chosen = options[i]
            end
        end
    end

    if policy.beam > 0 and n > 1 then
        -- Look at the reply, for the handful of moves that looked best without one. The greedy score above is the
        -- move ordering, so a move has to survive being answered rather than merely look good.
        local width = policy.beam < n and policy.beam or n
        local beam, beamOrder, taken = {}, {}, 0
        local used = {}
        for _slot = 1, width do
            local pick = -1
            for i = 1, n do
                if not used[i] and (pick < 0 or scores[i] > scores[pick]) then pick = i end
            end
            if pick < 0 then break end
            used[pick] = true
            taken = taken + 1
            beamOrder[taken] = pick
            beam[taken] = options[pick]
        end

        bestScore = LOSS - 1
        bestJitter = 0
        for i = 1, taken do
            local after = clone(view)
            if tryApply(after, beam[i]) then
                local score
                if after.phase == 1 then
                    score = terminalScore(after, seat, 1)
                else
                    -- Their turn, seen the way they would see it.
                    local foeObs = Brain.observe(after, other(seat))
                    local replies, m = candidates(foeObs, MAX_CANDIDATES)
                    local worstReply = after
                    local worstForThem = LOSS - 1
                    for j = 1, m do
                        local reply = clone(foeObs.view)
                        if tryApply(reply, replies[j]) then
                            tick()
                            local theirs
                            if reply.phase == 1 then
                                theirs = terminalScore(reply, foeObs.seat, 1)
                            else
                                theirs = evaluate(reply, foeObs.seat, foeObs.unseen, foeObs.opponentRackSize, MODEL)
                            end
                            if theirs > worstForThem then
                                worstForThem = theirs
                                worstReply = reply
                            end
                        end
                    end
                    if worstForThem == LOSS - 1 then
                        -- They have no reply at all, so the position stands as our move left it.
                        score = evaluate(after, seat, obs.unseen, obs.opponentRackSize, policy)
                    elseif worstReply.phase == 1 then
                        score = terminalScore(worstReply, seat, 2)
                    else
                        local back = Brain.observe(worstReply, seat)
                        score = evaluate(worstReply, seat, back.unseen, back.opponentRackSize, policy)
                        if policy.depth >= 3 then
                            -- My answer to their answer, greedy.
                            local mine, mm = candidates(back, MAX_CANDIDATES)
                            local bestCounter = LOSS - 1
                            for j = 1, mm do
                                local counter = clone(back.view)
                                if tryApply(counter, mine[j]) then
                                    tick()
                                    local val
                                    if counter.phase == 1 then
                                        val = terminalScore(counter, seat, 3)
                                    else
                                        val = evaluate(counter, seat, back.unseen, back.opponentRackSize, policy)
                                    end
                                    if val > bestCounter then bestCounter = val end
                                end
                            end
                            if bestCounter > LOSS - 1 then score = bestCounter end
                        end
                    end
                end
                local jitter = mix32(bxor(positionHash, mul32(beamOrder[i] - 1, 2654435761)))
                if score > bestScore or (score == bestScore and jitter > bestJitter) then
                    bestScore = score
                    bestJitter = jitter
                    chosen = beam[i]
                end
            end
        end
    end

    local spent = cost.positions - startPositions
    if spent > cost.worstPerMove then cost.worstPerMove = spent end
    return chosen
end

return Brain
