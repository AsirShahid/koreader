--[[--
The michi engine, in Lua. Port of the michi-c2 build CrossPlay vendors in src/apps_local/go/michi/ (Denis
Blumstein's C recoding of Petr Baudis's michi, MIT licence) and its bridge (GoMichi, MichiBridge).

What is ported, faithfully: the MCTS with RAVE (tree_search, tree_descend, tree_update, rave_urgency,
expand with its priors), the playout policy (capture heuristic through fix_atari and the ladder reader,
the MoGo 3x3 patterns, random moves with self-atari rejection, true-eye avoidance), the early-stop tests,
and every constant from params.c. Left out: michi's large-pattern tables (CrossPlay does not vendor them
either), dynamic komi, time management and the tree dump code.

Two deliberate differences from the C build:
  * the capture and pattern priors in expand() look at every point of the board. CrossPlay's bridge hands
    michi a list of only the points that were EMPTY at the root, which leaves the capture prior with
    nothing to see at the root; upstream michi uses every point.
  * the search stops on a simulation count AND on a CPU-time deadline (os.clock), so a move never freezes
    the screen on a slow device.

Pure Lua: no KOReader modules. LuaJIT is Lua 5.1, so no integer division operator here.

Board model (inside this file only): colours 0 empty, 1 black, 2 white, 3 off board. A board of `size`
sits in an array of stride W = size + 1 with a one point border; michi point = row * W + col + 1 with row
and col counted from 1. Callers use the rules module's points (1..size*size); the engine converts.
]]

local Pat = require("shelf/items/go/data_patterns")

local floor = math.floor
local clock = os.clock

local Michi = {}

-- Constants (params.c) ---------------------------------------------------------------------------

local RAVE_EQUIV = 3500
local EXPAND_VISITS = 8
local PRIOR_EVEN = 10
local PRIOR_SELFATARI = 10
local PRIOR_CAPTURE_ONE = 15
local PRIOR_CAPTURE_MANY = 30
local PRIOR_PAT3 = 10
local PRIOR_CFG = { 24, 22, 8 }
local PRIOR_EMPTYAREA = 10
local PROB_HEURISTIC_CAPTURE = 0.9
local PROB_HEURISTIC_PAT3 = 0.95
local PROB_SSAREJECT = 0.9
local PROB_RSAREJECT = 0.5
local FASTPLAY20_THRES = 0.8
local FASTPLAY5_THRES = 0.95
local LADDER_MAX = 12 -- MICHI_LADDER_MAX

Michi.constants = {
    RAVE_EQUIV = RAVE_EQUIV, EXPAND_VISITS = EXPAND_VISITS, PRIOR_EVEN = PRIOR_EVEN,
    PRIOR_SELFATARI = PRIOR_SELFATARI, PRIOR_CAPTURE_ONE = PRIOR_CAPTURE_ONE,
    PRIOR_CAPTURE_MANY = PRIOR_CAPTURE_MANY, PRIOR_PAT3 = PRIOR_PAT3, PRIOR_EMPTYAREA = PRIOR_EMPTYAREA,
    PROB_HEURISTIC_CAPTURE = PROB_HEURISTIC_CAPTURE, PROB_HEURISTIC_PAT3 = PROB_HEURISTIC_PAT3,
    PROB_SSAREJECT = PROB_SSAREJECT, PROB_RSAREJECT = PROB_RSAREJECT,
    FASTPLAY20_THRES = FASTPLAY20_THRES, FASTPLAY5_THRES = FASTPLAY5_THRES,
}

-- Random numbers: michi's qdrandom (a Park-Miller style LCG) -------------------------------------

local idum = 1

local function rnd(n) -- random integer in 0..n-1
    idum = (1664525 * idum + 1013904223) % 4294967296
    return floor(idum * n / 4294967296)
end

function Michi.seed(s) idum = s % 4294967296 end

-- 3x3 pattern lookup, expanded once from the compact generated table -----------------------------
-- PAT4[index] where index = sum over NW N NE W E SW S SE of colour * 4^i (0 empty, 1 black, 2 white,
-- 3 off board). The generated table is symmetric under swapping the colours, so absolute colours work.

local PAT4

local function buildPat()
    local pat = {}
    for i = 0, 65535 do pat[i] = false end
    local order = { { -1, -1 }, { -1, 0 }, { -1, 1 }, { 0, -1 }, { 0, 1 }, { 1, -1 }, { 1, 0 }, { 1, 1 } }
    local bits, offset = Pat.bits, Pat.offset
    for cls = 0, 8 do
        local clsy, clsx = floor(cls / 3), cls % 3
        local live = {}
        for i, d in ipairs(order) do
            local rowOk = (clsy == 0 and d[1] >= 0) or (clsy == 1) or (clsy == 2 and d[1] <= 0)
            local colOk = (clsx == 0 and d[2] >= 0) or (clsx == 1) or (clsx == 2 and d[2] <= 0)
            if rowOk and colOk then live[#live + 1] = i end
        end
        local count = 3 ^ #live
        for index = 0, count - 1 do
            local bit = offset[cls + 1] * 8 + index
            local byte = bits[floor(bit / 8) + 1]
            if floor(byte / 2 ^ (bit % 8)) % 2 == 1 then
                local values = {}
                for i = 1, 8 do values[i] = 3 end
                local rest = index
                for _k, i in ipairs(live) do
                    values[i] = rest % 3 -- 0 empty, 1 mine (black), 2 theirs (white)
                    rest = floor(rest / 3)
                end
                local idx, mult = 0, 1
                for i = 1, 8 do
                    idx = idx + values[i] * mult
                    mult = mult * 4
                end
                pat[idx] = true
            end
        end
    end
    return pat
end

--- The 3x3 table as a function of eight neighbour colours (0 empty, 1 black, 2 white, 3 off board).
function Michi.patternMatches(nw, n, ne, w, e, sw, s, se)
    PAT4 = PAT4 or buildPat()
    return PAT4[nw + n * 4 + ne * 16 + w * 64 + e * 256 + sw * 1024 + s * 4096 + se * 16384]
end

-- One engine per board size ------------------------------------------------------------------------

local function build(size)
    PAT4 = PAT4 or buildPat()
    local PAT = PAT4
    local W = size + 1
    local L = (size + 2) * W + 2
    local NPTS = size * size
    local DN, DE, DS, DW = -W, 1, W, -1
    local DNE, DSE, DSW, DNW = -W + 1, W + 1, W - 1, -W - 1

    local col, rcol = {}, {}
    for i = 1, L do col[i] = 3; rcol[i] = 3 end

    local pts, lh = {}, {}
    local c2m, m2c = {}, {}
    for r = 1, size do
        for c = 1, size do
            local m = r * W + c + 1
            pts[#pts + 1] = m
            local rr, cc = r, c
            if rr > floor(size / 2) then rr = size + 1 - rr end
            if cc > floor(size / 2) then cc = size + 1 - cc end
            lh[m] = (rr < cc and rr or cc) - 1
            local core = (r - 1) * size + c
            c2m[core], m2c[m] = m, core
        end
    end

    -- Position state ------------------------------------------------------------------------------
    local tp, ko, last, last2, last3, nmoves = 1, 0, 0, 0, 0, 0
    local depth, captop = 0, 0
    local u_pt, u_ko, u_l1, u_l2, u_l3, u_cs, cap = {}, {}, {}, {}, {}, {}, {}
    local rtp, rko, rlast, rnmoves = 1, 0, 0, 0
    local komi = 7.5

    local mk, stamp = {}, 0
    local mk2, stamp2 = {}, 0
    for i = 1, L do mk[i] = 0; mk2[i] = 0 end
    local st, lb, nst = {}, {}, 0

    -- Flood fill from p: collects stones into st[1..nst] and liberties into lb[1..n]. Stops as soon as
    -- `maxl` liberties are found (the stone list is then partial). Returns the liberty count found.
    local function flood(p, maxl)
        local c = col[p]
        stamp = stamp + 1
        local s = stamp
        st[1] = p
        mk[p] = s
        local top, head, nl = 1, 1, 0
        while head <= top do
            local q = st[head]
            head = head + 1
            local n = q + DN
            if mk[n] ~= s then
                mk[n] = s
                local v = col[n]
                if v == c then top = top + 1; st[top] = n
                elseif v == 0 then
                    nl = nl + 1; lb[nl] = n
                    if nl >= maxl then nst = top; return nl end
                end
            end
            n = q + DE
            if mk[n] ~= s then
                mk[n] = s
                local v = col[n]
                if v == c then top = top + 1; st[top] = n
                elseif v == 0 then
                    nl = nl + 1; lb[nl] = n
                    if nl >= maxl then nst = top; return nl end
                end
            end
            n = q + DS
            if mk[n] ~= s then
                mk[n] = s
                local v = col[n]
                if v == c then top = top + 1; st[top] = n
                elseif v == 0 then
                    nl = nl + 1; lb[nl] = n
                    if nl >= maxl then nst = top; return nl end
                end
            end
            n = q + DW
            if mk[n] ~= s then
                mk[n] = s
                local v = col[n]
                if v == c then top = top + 1; st[top] = n
                elseif v == 0 then
                    nl = nl + 1; lb[nl] = n
                    if nl >= maxl then nst = top; return nl end
                end
            end
        end
        nst = top
        return nl
    end

    local function removeGroup()
        -- st[1..nst] is the captured group; lift it and remember it for undo.
        for i = 1, nst do
            local q = st[i]
            col[q] = 0
            captop = captop + 1
            cap[captop] = q
        end
        return nst
    end

    local function nEmpty(p)
        local n = 0
        if col[p + DN] == 0 then n = n + 1 end
        if col[p + DE] == 0 then n = n + 1 end
        if col[p + DS] == 0 then n = n + 1 end
        if col[p + DW] == 0 then n = n + 1 end
        return n
    end

    -- play_move: returns false (and changes nothing) for ko or suicide.
    local function play(pt)
        if pt == ko then return false end
        local me = tp
        local op = 3 - me
        col[pt] = me
        local cs = captop
        local ncap = 0
        local n = pt + DN
        if col[n] == op and nEmpty(n) == 0 and flood(n, 1) == 0 then ncap = ncap + removeGroup() end
        n = pt + DE
        if col[n] == op and nEmpty(n) == 0 and flood(n, 1) == 0 then ncap = ncap + removeGroup() end
        n = pt + DS
        if col[n] == op and nEmpty(n) == 0 and flood(n, 1) == 0 then ncap = ncap + removeGroup() end
        n = pt + DW
        if col[n] == op and nEmpty(n) == 0 and flood(n, 1) == 0 then ncap = ncap + removeGroup() end
        if ncap == 0 and col[pt + DN] ~= 0 and col[pt + DE] ~= 0 and col[pt + DS] ~= 0 and col[pt + DW] ~= 0
            and flood(pt, 1) == 0 then
            col[pt] = 0
            return false
        end
        local newko = 0
        if ncap == 1 then
            local friends, empties, empty = 0, 0, 0
            local v = col[pt + DN]
            if v == me then friends = 1 elseif v == 0 then empties = empties + 1; empty = pt + DN end
            v = col[pt + DE]
            if v == me then friends = 1 elseif v == 0 then empties = empties + 1; empty = pt + DE end
            v = col[pt + DS]
            if v == me then friends = 1 elseif v == 0 then empties = empties + 1; empty = pt + DS end
            v = col[pt + DW]
            if v == me then friends = 1 elseif v == 0 then empties = empties + 1; empty = pt + DW end
            if friends == 0 and empties == 1 then newko = empty end
        end
        depth = depth + 1
        u_pt[depth] = pt; u_ko[depth] = ko; u_l1[depth] = last; u_l2[depth] = last2; u_l3[depth] = last3
        u_cs[depth] = cs
        ko = newko
        last3 = last2; last2 = last; last = pt
        tp = op
        nmoves = nmoves + 1
        return true
    end

    local function passMove()
        depth = depth + 1
        u_pt[depth] = 0; u_ko[depth] = ko; u_l1[depth] = last; u_l2[depth] = last2; u_l3[depth] = last3
        u_cs[depth] = captop
        ko = 0
        last3 = last2; last2 = last; last = 0
        tp = 3 - tp
        nmoves = nmoves + 1
    end

    local function undo()
        local d = depth
        local pt = u_pt[d]
        tp = 3 - tp
        if pt ~= 0 then
            col[pt] = 0
            local opp = 3 - tp
            for i = u_cs[d] + 1, captop do col[cap[i]] = opp end
            captop = u_cs[d]
        end
        ko = u_ko[d]; last = u_l1[d]; last2 = u_l2[d]; last3 = u_l3[d]
        nmoves = nmoves - 1
        depth = d - 1
    end

    -- Eyes -------------------------------------------------------------------------------------------
    local function eyeish(pt)
        local eyecolor = 0
        local v = col[pt + DN]
        if v ~= 3 then
            if v == 0 then return 0 end
            eyecolor = v
        end
        v = col[pt + DE]
        if v ~= 3 then
            if v == 0 then return 0 end
            if eyecolor == 0 then eyecolor = v elseif v ~= eyecolor then return 0 end
        end
        v = col[pt + DS]
        if v ~= 3 then
            if v == 0 then return 0 end
            if eyecolor == 0 then eyecolor = v elseif v ~= eyecolor then return 0 end
        end
        v = col[pt + DW]
        if v ~= 3 then
            if v == 0 then return 0 end
            if eyecolor == 0 then eyecolor = v elseif v ~= eyecolor then return 0 end
        end
        return eyecolor
    end

    local function isEye(pt)
        local ec = eyeish(pt)
        if ec == 0 then return 0 end
        local falsec = 3 - ec
        local atEdge, falseCount = false, 0
        local v = col[pt + DNE]
        if v == 3 then atEdge = true elseif v == falsec then falseCount = falseCount + 1 end
        v = col[pt + DSE]
        if v == 3 then atEdge = true elseif v == falsec then falseCount = falseCount + 1 end
        v = col[pt + DSW]
        if v == 3 then atEdge = true elseif v == falsec then falseCount = falseCount + 1 end
        v = col[pt + DNW]
        if v == 3 then atEdge = true elseif v == falsec then falseCount = falseCount + 1 end
        if atEdge then falseCount = falseCount + 1 end
        if falseCount >= 2 then return 0 end
        return ec
    end

    local function pat3(p)
        return PAT[col[p + DNW] + col[p + DN] * 4 + col[p + DNE] * 16 + col[p + DW] * 64 + col[p + DE] * 256
            + col[p + DSW] * 1024 + col[p + DS] * 4096 + col[p + DSE] * 16384]
    end

    -- Atari and ladder reading (fix_atari, fix_atari_r, read_ladder_attack) -------------------------------

    -- Sorts a move list ascending, keeping the parallel sizes in step.
    local function sortMoves(m)
        local sz = m.sz
        for i = 2, m.n do
            local v, s = m[i], sz[i]
            local j = i - 1
            while j >= 1 and m[j] > v do
                m[j + 1] = m[j]; sz[j + 1] = sz[j]
                j = j - 1
            end
            m[j + 1] = v; sz[j + 1] = s
        end
    end

    -- Unique insert of (item, size) into list `m` (fields n, sz).
    local function insert(m, item, sz)
        for i = 1, m.n do if m[i] == item then return false end end
        local n = m.n + 1
        m.n = n; m[n] = item; m.sz[n] = sz
        return true
    end

    local function newList() return { n = 0, sz = {} } end

    local OWN, LM = {}, {}
    for d = 0, LADDER_MAX + 2 do OWN[d] = {}; LM[d] = newList() end
    local ladderDepth = 0
    local readLadder -- forward

    -- Collects the lone liberties of opponent blocks (of colour `oc`) in atari touching own[1..n].
    local function counterCaptures(own, n, oc, moves)
        stamp2 = stamp2 + 1
        local s2 = stamp2
        for i = 1, n do
            local q = own[i]
            for k = 1, 4 do
                local nb = q + (k == 1 and DN or (k == 2 and DE or (k == 3 and DS or DW)))
                if col[nb] == oc and mk2[nb] ~= s2 then
                    local nl = flood(nb, 2)
                    if nl == 1 then
                        for j = 1, nst do mk2[st[j]] = s2 end
                        insert(moves, lb[1], nst)
                    else
                        mk2[nb] = s2
                    end
                end
            end
        end
    end

    -- Returns 1 when the group at pt is in atari; `moves` receives capturing / saving moves.
    local function fixAtariR(pt, moves)
        moves.n = 0
        local c = col[pt]
        local nl = flood(pt, 2)
        if nl >= 2 then return 0 end
        local lib1, size = lb[1], nst
        if c == 3 - tp then
            moves.n = 1; moves[1] = lib1; moves.sz[1] = size
            return 1
        end
        -- Our group in atari: first, can a neighbouring block be taken instead?
        local own = OWN[ladderDepth]
        for i = 1, size do own[i] = st[i] end
        counterCaptures(own, size, 3 - c, moves)
        sortMoves(moves)
        if not play(lib1) then return 1 end
        local k = flood(lib1, 3)
        if k >= 2 then
            if moves.n > 0 or k >= 3 then
                insert(moves, lib1, size + 1)
            elseif k == 2 then
                local a, b = lb[1], lb[2]
                if a > b then a, b = b, a end
                if readLadder(lib1, a, b) == 0 then insert(moves, lib1, size + 1) end
            end
        end
        undo()
        return 1
    end

    local function readLadderR(pt, a, b)
        local d = ladderDepth
        local l1, l2
        local direct = false
        if nEmpty(a) == 3 then l2 = a; direct = true
        elseif nEmpty(b) == 3 then l2 = b; direct = true
        elseif lh[a] > 0 then l1, l2 = a, b
        else l1, l2 = b, a end
        if not direct then
            if play(l1) then
                local isAtari = fixAtariR(pt, LM[d])
                undo()
                if isAtari == 1 and LM[d].n == 0 then return l1 end
            end
        end
        if play(l2) then
            local isAtari = fixAtariR(pt, LM[d])
            undo()
            if isAtari == 1 and LM[d].n == 0 then return l2 end
        end
        return 0
    end

    readLadder = function(pt, a, b)
        if ladderDepth >= LADDER_MAX then return 0 end
        ladderDepth = ladderDepth + 1
        local m = readLadderR(pt, a, b)
        ladderDepth = ladderDepth - 1
        return m
    end

    local bmk, bsess = {}, 0
    for i = 1, L do bmk[i] = 0 end

    -- fix_atari: returns 1 when the group at pt is in atari. `out` receives the moves (out[i]) and block
    -- sizes (out.sz[i]) that capture it (opponent group) or save it (own group).
    local function fixAtari(pt, singleptOk, twolibTest, twolibEdgeOnly, out, markBlocks)
        out.n = 0
        local c = col[pt]
        if singleptOk and col[pt + DN] ~= c and col[pt + DE] ~= c and col[pt + DS] ~= c and col[pt + DW] ~= c then
            return 0
        end
        if nEmpty(pt) >= 3 then
            -- a group has at least as many liberties as one of its stones has empty neighbours
            if markBlocks then bmk[pt] = bsess end
            return 0
        end
        local nl = flood(pt, 3)
        if markBlocks then
            for i = 1, nst do bmk[st[i]] = bsess end
        end
        if nl >= 2 then
            if twolibTest and nl == 2 and nst > 1 then
                local a, b = lb[1], lb[2]
                if a > b then a, b = b, a end
                if twolibEdgeOnly and (lh[a] > 0 or lh[b] > 0) then return 0 end
                local sz = nst
                local m = readLadder(pt, a, b)
                if m ~= 0 then insert(out, m, sz) end
            end
            return 0
        end
        local lib1, size = lb[1], nst
        if c == 3 - tp then
            insert(out, lib1, size)
            return 1
        end
        local own = OWN[0]
        for i = 1, size do own[i] = st[i] end
        counterCaptures(own, size, 3 - c, out)
        sortMoves(out)
        if not play(lib1) then return 1 end
        local k = flood(lib1, 3)
        if k >= 2 then
            if out.n > 0 or k >= 3 then
                insert(out, lib1, size + 1)
            elseif k == 2 then
                local a, b = lb[1], lb[2]
                if a > b then a, b = b, a end
                if readLadder(lib1, a, b) == 0 then insert(out, lib1, size + 1) end
            end
        end
        undo()
        return 1
    end

    -- Playout policy ---------------------------------------------------------------------------------
    local N9a, N9b, LN = {}, {}, {}
    local fmv, dsv = newList(), newList()
    local pmk, psess = {}, 0
    for i = 1, L do pmk[i] = 0 end
    local patList = {}

    local function shuffle(t, n)
        for k = n, 2, -1 do
            local j = rnd(k) + 1
            t[k], t[j] = t[j], t[k]
        end
    end

    -- Shuffled points around the last move, then around the one before it (unmarked ones only).
    local function lastNeighbors()
        local n = 0
        stamp2 = stamp2 + 1
        local s2 = stamp2
        if last ~= 0 then
            local l = last
            local a = N9a
            a[1] = l; a[2] = l + DN; a[3] = l + DE; a[4] = l + DS; a[5] = l + DW
            a[6] = l + DNE; a[7] = l + DSE; a[8] = l + DSW; a[9] = l + DNW
            for i = 1, 9 do mk2[a[i]] = s2 end
            shuffle(a, 9)
            for i = 1, 9 do LN[i] = a[i] end
            n = 9
        end
        if last2 ~= 0 then
            local l = last2
            local a = N9b
            a[1] = l; a[2] = l + DN; a[3] = l + DE; a[4] = l + DS; a[5] = l + DW
            a[6] = l + DNE; a[7] = l + DSE; a[8] = l + DSW; a[9] = l + DNW
            shuffle(a, 9)
            for i = 1, 9 do
                if mk2[a[i]] ~= s2 then n = n + 1; LN[n] = a[i] end
            end
        end
        return n
    end

    -- choose_from: plays the first suggested move that is legal and not rejected as a self-atari.
    local function chooseFrom(list, n)
        for i = 1, n do
            local pt = list[i]
            if pmk[pt] ~= psess then
                pmk[pt] = psess
                if play(pt) then
                    if rnd(10000) <= 10000 * PROB_SSAREJECT then
                        fixAtari(pt, true, true, true, dsv, false)
                        if dsv.n > 0 then
                            undo()
                        else
                            return pt
                        end
                    else
                        return pt
                    end
                end
            end
        end
        return 0
    end

    local function chooseCapture(n)
        if rnd(10000) > 10000 * PROB_HEURISTIC_CAPTURE then return 0 end
        psess = psess + 1
        bsess = bsess + 1
        for i = 1, n do
            local pt = LN[i]
            local v = col[pt]
            if (v == 1 or v == 2) and bmk[pt] ~= bsess then
                fixAtari(pt, false, true, true, fmv, true)
                shuffle(fmv, fmv.n)
                local move = chooseFrom(fmv, fmv.n)
                if move ~= 0 then return move end
            end
        end
        return 0
    end

    local function choosePat3(n)
        if rnd(10000) > 10000 * PROB_HEURISTIC_PAT3 then return 0 end
        local m = 0
        for i = 1, n do
            local pt = LN[i]
            if col[pt] == 0 and pat3(pt) then m = m + 1; patList[m] = pt end
        end
        if m == 0 then return 0 end
        psess = psess + 1
        return chooseFrom(patList, m)
    end

    local function chooseRandom()
        local start = rnd(NPTS)
        local me = tp
        for i = 0, NPTS - 1 do
            local idx = start + i
            if idx >= NPTS then idx = idx - NPTS end
            local pt = pts[idx + 1]
            if col[pt] == 0 and isEye(pt) ~= me then
                if play(pt) then
                    if rnd(10000) <= 10000 * PROB_RSAREJECT then
                        fixAtari(pt, true, true, true, dsv, false)
                        if dsv.n > 0 then
                            undo()
                        else
                            return pt
                        end
                    else
                        return pt
                    end
                end
            end
        end
        return 0
    end

    -- AMAF bookkeeping: amaf[pt] = 1 / -1 for the first colour that played pt in this simulation.
    local amaf, amafList, namaf = {}, {}, 0
    for i = 1, L do amaf[i] = 0 end

    local function noteAmaf(move)
        if amaf[move] == 0 then
            amaf[move] = (tp == 2) and 1 or -1 -- called after the move: tp is the opponent of the mover
            namaf = namaf + 1
            amafList[namaf] = move
        end
    end

    local MAXLEN = NPTS * 3

    -- Plays the position out to the end (two passes). The position is left final.
    local function playoutRun()
        local passes = 0
        if nmoves > 0 and last == 0 then passes = 1 end
        while passes < 2 and nmoves < MAXLEN do
            local n = lastNeighbors()
            local move = chooseCapture(n)
            if move == 0 then move = choosePat3(n) end
            if move == 0 then move = chooseRandom() end
            if move == 0 then
                passMove()
                passes = passes + 1
            else
                noteAmaf(move)
                passes = 0
            end
        end
    end

    -- Score from Black's point of view (stones plus single-point eyes, minus komi).
    local function playoutScore()
        local s = 0
        for i = 1, NPTS do
            local pt = pts[i]
            local c = col[pt]
            if c == 0 then c = eyeish(pt) end
            if c == 1 then s = s + 1 elseif c == 2 then s = s - 1 end
        end
        return s - komi
    end

    -- Tree ------------------------------------------------------------------------------------------------
    local function newNode(move)
        return { v = 0, w = 0, pv = PRIOR_EVEN, pw = PRIOR_EVEN / 2, av = 0, aw = 0, n = 0, mv = move, ch = nil }
    end

    local cfg, fringe = {}, {}
    for i = 1, L do cfg[i] = -1 end

    local function computeCfg(start)
        for i = 1, NPTS do cfg[pts[i]] = -1 end
        cfg[start] = 0
        fringe[1] = start
        local head, tail = 2, 1
        while head > tail do
            local p = fringe[tail]
            tail = tail + 1
            local cp = cfg[p]
            local colp = col[p]
            for k = 1, 4 do
                local n = p + (k == 1 and DN or (k == 2 and DE or (k == 3 and DS or DW)))
                local c = col[n]
                if c ~= 3 then
                    local cn = cfg[n]
                    if not (cn >= 0 and cn <= cp) then
                        if c ~= 0 and c == colp then cfg[n] = cp else cfg[n] = cp + 1 end
                        if cn < 0 or cn > cfg[n] then
                            fringe[head] = n
                            head = head + 1
                        end
                    end
                end
            end
        end
    end

    local function emptyArea(pt, dist)
        for k = 1, 4 do
            local n = pt + (k == 1 and DN or (k == 2 and DE or (k == 3 and DS or DW)))
            local v = col[n]
            if v == 1 or v == 2 then return false end
            if v == 0 and dist > 1 and not emptyArea(n, dist - 1) then return false end
        end
        return true
    end

    local childAt = {}
    local capMoves, tmpMoves = newList(), newList()

    local function expand(node)
        local hadLast = last ~= 0
        if hadLast then computeCfg(last) end
        local me = tp
        local children, nch = {}, 0
        for i = 1, NPTS do
            local pt = pts[i]
            if col[pt] == 0 and isEye(pt) ~= me and play(pt) then
                undo()
                local child = newNode(pt)
                nch = nch + 1
                children[nch] = child
                childAt[pt] = child
            end
        end
        -- Capture prior: every block in atari (or a capturable two-liberty block).
        capMoves.n = 0
        bsess = bsess + 1
        for i = 1, NPTS do
            local pt = pts[i]
            local v = col[pt]
            if (v == 1 or v == 2) and bmk[pt] ~= bsess then
                fixAtari(pt, false, true, false, tmpMoves, true)
                for j = 1, tmpMoves.n do insert(capMoves, tmpMoves[j], tmpMoves.sz[j]) end
            end
        end
        for j = 1, capMoves.n do
            local child = childAt[capMoves[j]]
            if child then
                local bonus = capMoves.sz[j] == 1 and PRIOR_CAPTURE_ONE or PRIOR_CAPTURE_MANY
                child.pv = child.pv + bonus
                child.pw = child.pw + bonus
            end
        end
        -- 3x3 pattern prior.
        for i = 1, NPTS do
            local pt = pts[i]
            if col[pt] == 0 and pat3(pt) then
                local child = childAt[pt]
                if child then
                    child.pv = child.pv + PRIOR_PAT3
                    child.pw = child.pw + PRIOR_PAT3
                end
            end
        end
        -- Second pass: each child once.
        for k = 1, nch do
            local child = children[k]
            local pt = child.mv
            local height = lh[pt]
            local emptyAround = height <= 2 and emptyArea(pt, 3)
            play(pt)
            if hadLast then
                local cf = cfg[pt] - 1
                if cf >= 0 and cf < 3 then
                    child.pv = child.pv + PRIOR_CFG[cf + 1]
                    child.pw = child.pw + PRIOR_CFG[cf + 1]
                end
            end
            if emptyAround then
                -- No stones around: negative prior for the first and second line, positive for the third.
                child.pv = child.pv + PRIOR_EMPTYAREA
                if height == 2 then child.pw = child.pw + PRIOR_EMPTYAREA end
            end
            fixAtari(pt, true, true, false, tmpMoves, false)
            if tmpMoves.n > 0 then child.pv = child.pv + PRIOR_SELFATARI end
            undo()
        end
        for k = 1, nch do childAt[children[k].mv] = nil end
        if nch <= 2 then
            nch = nch + 1
            children[nch] = newNode(0) -- a pass child, useful in seki and at the very end
        end
        node.ch = children
        node.n = nch
    end

    local function raveUrgency(node)
        local v = node.v + node.pv
        local expectation = (node.w + node.pw) / v
        if node.av == 0 then return expectation end
        local raveExpectation = node.aw / node.av
        local beta = node.av / (node.av + v + v * node.av / RAVE_EQUIV)
        return beta * raveExpectation + (1 - beta) * expectation
    end

    local function mostUrgent(children, n)
        shuffle(children, n)
        local urgent, umax = children[1], 0
        for i = 1, n do
            local node = children[i]
            local u = raveUrgency(node)
            if u > umax then umax = u; urgent = node end
        end
        return urgent
    end

    local path = {}

    local function descend(root)
        local last_i = 1
        path[1] = root
        local node = root
        local passes = 0
        while node.ch and passes < 2 do
            local nxt = mostUrgent(node.ch, node.n)
            last_i = last_i + 1
            path[last_i] = nxt
            local move = nxt.mv
            if move == 0 then
                passes = passes + 1
                passMove()
            else
                passes = 0
                if play(move) then noteAmaf(move) else passMove() end
            end
            if not nxt.ch and nxt.v >= EXPAND_VISITS then expand(nxt) end
            node = nxt
        end
        return last_i
    end

    local function update(last_i, score)
        local amafValue = 1
        if rtp == 2 then amafValue = -1; score = -score end
        for k = 1, last_i do
            local n = path[k]
            n.v = n.v + 1
            if score < 0 then n.w = n.w + 1 end
            local ch = n.ch
            if ch then
                local win = score > 0
                for i = 1, n.n do
                    local child = ch[i]
                    local mv = child.mv
                    if mv ~= 0 and amaf[mv] == amafValue then
                        if win then child.aw = child.aw + 1 end
                        child.av = child.av + 1
                    end
                end
            end
            score = -score
            amafValue = -amafValue
        end
    end

    local function resetToRoot()
        for i = 1, L do col[i] = rcol[i] end
        tp, ko, last, last2, last3, nmoves = rtp, rko, rlast, 0, 0, rnmoves
        depth, captop = 0, 0
        for i = 1, namaf do amaf[amafList[i]] = 0 end
        namaf = 0
    end

    local E = {}

    --- Sets the root position from the rules module's board.
    function E.setup(cell, toMove, komiHalves, koPoint, lastMove, moveNumber)
        for i = 1, L do rcol[i] = 3 end
        for core = 1, NPTS do rcol[c2m[core]] = cell[core] end
        rtp = toMove
        rko = (koPoint and koPoint > 0) and c2m[koPoint] or 0
        rlast = (lastMove and lastMove > 0) and c2m[lastMove] or 0
        rnmoves = moveNumber or 0
        komi = komiHalves / 2
        resetToRoot()
    end

    --- What the engine believes it was told (rules points): ko, last move, move number.
    function E.context()
        return { ko = rko ~= 0 and m2c[rko] or 0, lastMove = rlast ~= 0 and m2c[rlast] or 0, moveNumber = rnmoves }
    end

    local function winrate(node)
        if node.v > 0 then return node.w / node.v end
        return -0.1
    end

    --- tree_search. Returns the root node and the number of simulations done.
    function E.search(sims, deadline, earlyFloor)
        local root = newNode(0)
        resetToRoot()
        expand(root)
        local done = 0
        local v1, v2, b1 = -1, -1, nil
        local half = floor(sims / 2)
        local i = 0
        while i < sims do
            if deadline and clock() >= deadline then break end
            resetToRoot()
            local l = descend(root)
            playoutRun()
            update(l, playoutScore())
            done = done + 1
            local child = path[2]
            if child then
                local nv = child.v
                if child == b1 then v1 = nv
                elseif nv > v1 then v2 = v1; b1 = child; v1 = nv
                elseif nv > v2 then v2 = nv end
            end
            if i < half then
                -- first half: stop early when the best move is already clearly winning
                if b1 and i > math.max(sims * 0.05, earlyFloor or 0) then
                    local wr = winrate(b1)
                    if wr > FASTPLAY5_THRES or (wr > FASTPLAY20_THRES and i > sims * 0.2) then break end
                end
            elseif v2 + sims - i < v1 then
                break -- the second most visited move can no longer catch up
            end
            i = i + 1
        end
        return root, done
    end

    --- The search's ranked moves (rules points, never a pass), most visited first.
    function E.ranked(root, max)
        local out, used = {}, {}
        local ch = root.ch or {}
        for _r = 1, max do
            local best, vmax = nil, -1
            for i = 1, root.n do
                local c = ch[i]
                if c.mv ~= 0 and not used[c] and c.v > vmax then vmax = c.v; best = c end
            end
            if not best then break end
            used[best] = true
            out[#out + 1] = m2c[best.mv]
        end
        return out
    end

    --- Who owns each point at the end of one playout from the root: 0 / 1 / 2, indexed by rules point.
    -- (The region an empty point belongs to is the colour that alone surrounds it.)
    function E.ownerOfPlayout()
        resetToRoot()
        -- the root is a finished game position: ignore its history, ask what happens if play CONTINUES
        last, last2, last3, nmoves, ko = 0, 0, 0, 0, 0
        playoutRun()
        local owner = {}
        local seen = {}
        for core = 1, NPTS do owner[core] = col[c2m[core]] end
        for core = 1, NPTS do
            local m = c2m[core]
            if col[m] == 0 and not seen[m] then
                local region, n = { m }, 1
                seen[m] = true
                local black, white = false, false
                local i = 1
                while i <= n do
                    local q = region[i]
                    i = i + 1
                    for k = 1, 4 do
                        local nb = q + (k == 1 and DN or (k == 2 and DE or (k == 3 and DS or DW)))
                        local v = col[nb]
                        if v == 1 then black = true
                        elseif v == 2 then white = true
                        elseif v == 0 and not seen[nb] then
                            seen[nb] = true
                            n = n + 1
                            region[n] = nb
                        end
                    end
                end
                local who = (black and not white) and 1 or ((white and not black) and 2 or 0)
                for j = 1, n do owner[m2c[region[j]]] = who end
            end
        end
        return owner
    end

    --- One playout from the root (for tests): the final area score for Black minus komi.
    function E.playout()
        resetToRoot()
        playoutRun()
        return playoutScore()
    end

    return E
end

local engines = {}

function Michi.engine(size)
    local e = engines[size]
    if not e then
        e = build(size)
        engines[size] = e
    end
    return e
end

--- Drops the cached engines (their tables are the memory the search used).
function Michi.forget() engines = {} end

--[[--
Searches `game` (a rules-module game) and returns the best moves.
  opts.sims      simulation count (michi's N_SIMS)
  opts.seconds   CPU-time budget (os.clock); nil for none
  opts.early     fewest simulations before the 5% early-stop test may fire (michi's own is 5% of the count)
Returns bestPoint (nil when the search found no real move), ranked (list of up to 8 rules points), info
({ sims = n, cpu = seconds }).
]]
function Michi.search(game, opts)
    local E = Michi.engine(game.size)
    E.setup(game.cell, game.toMove, game.komiHalves, game.ko, game.lastMove, game.moveNumber)
    local began = clock()
    local deadline = opts.seconds and (began + opts.seconds) or nil
    local root, done = E.search(opts.sims, deadline, opts.early)
    local ranked = E.ranked(root, 8)
    return ranked[1], ranked, { sims = done, cpu = clock() - began }
end

return Michi
