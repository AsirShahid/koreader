--[[--
The computer player and the dead-stone guess. Port of CrossPlay's GoMichi.cpp (chooseMove, the level
ladder, when to pass) and GoEngine.cpp (estimateDead, opinionOnDead). Pure Lua, no KOReader modules.

The three levels are one knob, the simulation count of the michi search (CrossPlay: Easy 60, Medium 500,
Hard 1,500 on a 9x9 board with up to 4 seconds). On the Verta a Lua search is far slower than C on a
microcontroller-class budget would suggest, so the counts here are scaled per board size to keep a move at
about 0.3 s of CPU on a fast machine (about 1.5 s on the device) and keep the same ordering. A CPU-time
deadline stops a search that is running slow, whatever the count says.
]]

local Core = require("shelf/items/go/core")
local Michi = require("shelf/items/go/michi")

local floor = math.floor
local clock = os.clock

local Brain = {
    LEVELS = { "easy", "medium", "hard" },
    -- Simulations a move, by board size and level. CrossPlay's values (60 / 500 / 1500, 9x9) are the
    -- ceiling; these keep a move near 0.3 s of CPU on a fast machine.
    SIMS = {
        [9] = { easy = 60, medium = 250, hard = 600 },
        [13] = { easy = 40, medium = 85, hard = 140 },
        [19] = { easy = 25, medium = 40, hard = 65 },
    },
    -- CrossPlay's early-stop test (best move winning more than 95% after 5% of the count) is about 3, 25
    -- and 75 simulations at its counts; with fewer simulations here the same absolute sample is kept.
    EARLY = { easy = 3, medium = 25, hard = 75 },
    -- Safety net: CPU seconds after which a search stops whatever its count says (the device is slower).
    DEADLINE = { easy = 2.0, medium = 3.0, hard = 4.0 },
    DEAD_TRIALS = 200,
    DEAD_DEADLINE = 2.5,
}

function Brain.settings(level, size)
    local sims = Brain.SIMS[size] or Brain.SIMS[9]
    return { sims = sims[level] or sims.medium, seconds = Brain.DEADLINE[level] or 3.0, early = Brain.EARLY[level] or 25 }
end

function Brain.nextLevel(level)
    if level == "easy" then return "medium" elseif level == "medium" then return "hard" end
    return "easy"
end

-- LuaJIT's default trace thresholds make a branchy random playout recompile endlessly (measured: 4x slower
-- than tuned, slower than the interpreter). Raise them for the length of a search, then put them back.
local function finish(tuning, jit, ok, ...)
    if tuning then pcall(jit.opt.start, "hotloop=56", "hotexit=10") end
    if not ok then error((...), 0) end
    return ...
end

local function tuned(fn, ...)
    local ok, jit = pcall(require, "jit")
    local tuning = ok and type(jit) == "table" and jit.opt and jit.status and jit.status()
    if tuning then pcall(jit.opt.start, "hotloop=100", "hotexit=200") end
    return finish(tuning, jit, pcall(fn, ...))
end

local function advance(state)
    state.seed = (state.seed * 1664525 + 1013904223) % 4294967296
    return state.seed
end

--[[--
The move this seat wants: a point, or Core.PASS. Always legal in `game`.
`state` is { seed = n } (advanced once a move, so a given starting seed replays exactly); on return
`state.last` = { sims, cpu, passed = reason } describes the search.
It passes only when nothing is worth playing: after the opponent passed and the margin already exceeds
every point still belonging to nobody, or when the only legal moves fill its own eyes. A move the rules
refuse (michi keeps its own simple-ko position) is answered with the search's next choice, never a pass.
]]
function Brain.chooseMove(game, level, state)
    state = state or { seed = 1 }
    Michi.seed(advance(state))
    state.last = { sims = 0, cpu = 0 }
    local colour = game.toMove
    if game.passes >= 1 then
        local neutral = Core.freePoints(game, colour)
        local b, w = Core.score(game)
        local margin = floor(math.abs(b - w) / 2)
        if margin > neutral then
            state.last.passed = "settled"
            return Core.PASS
        end
    end
    if not Core.hasUsefulMove(game, colour) then
        state.last.passed = "nothing left"
        return Core.PASS
    end
    local set = Brain.settings(level, game.size)
    local best, ranked, info = tuned(Michi.search, game, { sims = set.sims, seconds = set.seconds, early = set.early })
    state.last.sims, state.last.cpu = info.sims, info.cpu
    if best and Core.legal(game, best, colour) then return best end
    for _i, p in ipairs(ranked) do
        if Core.legal(game, p, colour) then return p end
    end
    for p = 1, game.points do
        if game.cell[p] == 0 and Core.legal(game, p, colour) and not Core.isEye(game, p, colour) then return p end
    end
    state.last.passed = "no move"
    return Core.PASS
end

--- What the engine believes it was told for the last search (rules points): ko, lastMove, moveNumber.
function Brain.lastContext(size)
    return Michi.engine(size).context()
end

-- Dead stones ----------------------------------------------------------------------------------------

-- A seed taken from the position itself, so the same board always gets the same opinion.
local function positionSeed(game)
    local h = 5381
    for p = 1, game.points do h = (h * 33 + game.cell[p]) % 4294967296 end
    h = (h * 33 + game.toMove) % 4294967296
    if h == 0 then h = 0x9E3779B9 end
    return h
end

--[[--
Which stones are probably dead, as a set { [point] = true }. Plays the position out `trials` times (default
200) and asks who OWNED each point at the end (a dead group is captured during a playout, so asking which
stone is on a point would answer nobody). The verdict is taken for the whole GROUP and needs 70% of the
trials, deliberately not a bare majority: calling a live group dead costs a player a game they won, and
calling a dead one live costs them one tap.
`seed` (a number or nil) seeds the playouts; `opts.seconds` stops the trials early on a slow board (the 70%
threshold then applies to the trials that ran).
]]
function Brain.estimateDead(game, seed, opts)
    opts = opts or {}
    local trials = opts.trials or Brain.DEAD_TRIALS
    local deadline = clock() + (opts.seconds or Brain.DEAD_DEADLINE)
    local points = game.points
    local blackness = {}
    for p = 1, points do blackness[p] = 0 end
    local done = tuned(function()
        local E = Michi.engine(game.size)
        E.setup(game.cell, game.toMove, game.komiHalves, 0, nil, 0)
        Michi.seed(seed or 1)
        local n = 0
        for _t = 1, trials do
            if n >= 20 and clock() >= deadline then break end
            local owner = E.ownerOfPlayout()
            for p = 1, points do
                local o = owner[p]
                if o == 1 then blackness[p] = blackness[p] + 1 elseif o == 2 then blackness[p] = blackness[p] - 1 end
            end
            n = n + 1
        end
        return n
    end)
    local threshold = floor(done * 7 / 10)
    local dead, judged = {}, {}
    for p = 1, points do
        local here = game.cell[p]
        if here ~= 0 and not judged[p] then
            local stones = Core.group(game, p)
            local total = 0
            for _i, s in ipairs(stones) do
                judged[s] = true
                total = total + blackness[s]
            end
            local average = total >= 0 and floor(total / #stones) or -floor(-total / #stones) -- C++ int division
            local isDead = here == 1 and average <= -threshold or (here == 2 and average >= threshold)
            if isDead then
                for _i, s in ipairs(stones) do dead[s] = true end
            end
        end
    end
    return dead
end

--- The engine's opinion about which stones are dead: seeded from the position, so asking twice agrees.
function Brain.opinionOnDead(game, opts)
    return Brain.estimateDead(game, positionSeed(game), opts)
end

return Brain
