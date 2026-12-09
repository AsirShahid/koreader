--[[--
Chess rules. Pure Lua: no KOReader modules, so tests run under plain LuaJIT.
Port of CrossPlay src/apps_local/chess/ChessCore.cpp (move generation, make/unmake, FEN, SAN, repetition),
plus a game layer (history, undo, draw rules) that follows ChessActivity.

Squares are 1..64: 1 = a1, 8 = h1, 64 = h8 (file = (sq - 1) % 8, rank = (sq - 1) // 8, both 0-based).
Pieces: 0 empty, 1 pawn, 2 knight, 3 bishop, 4 rook, 5 queen, 6 king; add 8 for black.
A move is one integer: from + 128 * to + 16384 * promotion type + 131072 * flags.
Move generation order matches the C++ so the computer player breaks ties the same way.
]]

local bit = require("bit")
local band, bor, bnot, rshift = bit.band, bit.bor, bit.bnot, bit.rshift

local Core = {
    EMPTY = 0, PAWN = 1, KNIGHT = 2, BISHOP = 3, ROOK = 4, QUEEN = 5, KING = 6, BLACK = 8,
    -- castling rights
    WK = 1, WQ = 2, BK = 4, BQ = 8,
    -- move flags
    CAP = 1, DOUBLE = 2, EP = 4, CASTLE = 8, PROMO = 16,
    START_FEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
}

-- Geometry ------------------------------------------------------------------

local FILE, RANK = {}, {}
for sq = 1, 64 do
    FILE[sq] = (sq - 1) % 8
    RANK[sq] = math.floor((sq - 1) / 8)
end
Core.FILE, Core.RANK = FILE, RANK

local function sqAt(file, rank) return rank * 8 + file + 1 end
Core.sqAt = sqAt

local KNIGHT_D = { { 1, 2 }, { 2, 1 }, { 2, -1 }, { 1, -2 }, { -1, -2 }, { -2, -1 }, { -2, 1 }, { -1, 2 } }
local KING_D = { { 0, 1 }, { 1, 1 }, { 1, 0 }, { 1, -1 }, { 0, -1 }, { -1, -1 }, { -1, 0 }, { -1, 1 } }
local ROOK_D = { { 0, 1 }, { 1, 0 }, { 0, -1 }, { -1, 0 } }
local BISHOP_D = { { 1, 1 }, { 1, -1 }, { -1, -1 }, { -1, 1 } }

local KNIGHT, KING, ROOK_RAYS, BISHOP_RAYS = {}, {}, {}, {}
local PAWN_FROM_W, PAWN_FROM_B = {}, {} -- squares a white / black pawn would attack `sq` from

local function steps(sq, deltas)
    local list = {}
    for _i, d in ipairs(deltas) do
        local f, r = FILE[sq] + d[1], RANK[sq] + d[2]
        if f >= 0 and f < 8 and r >= 0 and r < 8 then list[#list + 1] = sqAt(f, r) end
    end
    return list
end

local function rays(sq, deltas)
    local out = {}
    for _i, d in ipairs(deltas) do
        local ray = {}
        local f, r = FILE[sq] + d[1], RANK[sq] + d[2]
        while f >= 0 and f < 8 and r >= 0 and r < 8 do
            ray[#ray + 1] = sqAt(f, r)
            f, r = f + d[1], r + d[2]
        end
        out[#out + 1] = ray
    end
    return out
end

for sq = 1, 64 do
    KNIGHT[sq] = steps(sq, KNIGHT_D)
    KING[sq] = steps(sq, KING_D)
    ROOK_RAYS[sq] = rays(sq, ROOK_D)
    BISHOP_RAYS[sq] = rays(sq, BISHOP_D)
    PAWN_FROM_W[sq] = steps(sq, { { -1, -1 }, { 1, -1 } })
    PAWN_FROM_B[sq] = steps(sq, { { -1, 1 }, { 1, 1 } })
end

-- Castling rights lost when a piece moves from or to a square (rook homes and the kings' squares).
local KEEP = {}
for sq = 1, 64 do KEEP[sq] = 15 end
KEEP[1] = 13   -- a1: white queen side
KEEP[8] = 14   -- h1: white king side
KEEP[57] = 7   -- a8: black queen side
KEEP[64] = 11  -- h8: black king side

-- Moves ---------------------------------------------------------------------

local function encode(from, to, promo, flags)
    return from + to * 128 + promo * 16384 + flags * 131072
end
Core.encode = encode

local function moveFrom(m) return band(m, 127) end
local function moveTo(m) return band(rshift(m, 7), 127) end
local function movePromo(m) return band(rshift(m, 14), 7) end
local function moveFlags(m) return rshift(m, 17) end
Core.moveFrom, Core.moveTo, Core.movePromo, Core.moveFlags = moveFrom, moveTo, movePromo, moveFlags

local function sqName(sq)
    return string.char(97 + FILE[sq], 49 + RANK[sq])
end
Core.sqName = sqName

--- Long algebraic: "e2e4", "e7e8q".
function Core.moveToString(m)
    local s = sqName(moveFrom(m)) .. sqName(moveTo(m))
    if band(moveFlags(m), 16) ~= 0 then
        s = s .. ({ [2] = "n", [3] = "b", [4] = "r", [5] = "q" })[movePromo(m)]
    end
    return s
end

-- Positions -----------------------------------------------------------------

function Core.newPosition()
    local sq = {}
    for i = 1, 64 do sq[i] = 0 end
    return { sq = sq, white = true, castling = 0, ep = 0, half = 0, full = 1, wk = 0, bk = 0 }
end

function Core.copyPosition(p)
    local sq = {}
    local src = p.sq
    for i = 1, 64 do sq[i] = src[i] end
    return { sq = sq, white = p.white, castling = p.castling, ep = p.ep, half = p.half, full = p.full, wk = p.wk, bk = p.bk }
end

local function findKings(p)
    p.wk, p.bk = 0, 0
    for i = 1, 64 do
        if p.sq[i] == 6 then p.wk = i elseif p.sq[i] == 14 then p.bk = i end
    end
end

local LETTER_TYPE = { p = 1, n = 2, b = 3, r = 4, q = 5, k = 6 }

--- Parses FEN (clocks optional). Returns a position, or nil when malformed.
function Core.parseFen(fen)
    if type(fen) ~= "string" then return nil end
    local p = Core.newPosition()
    local placement, rest = fen:match("^%s*(%S+)%s*(.*)$")
    if not placement then return nil end
    local rank, file = 7, 0
    for i = 1, #placement do
        local c = placement:sub(i, i)
        if c == "/" then
            if file ~= 8 then return nil end
            rank = rank - 1
            file = 0
            if rank < 0 then return nil end
        elseif c:match("[1-8]") then
            file = file + tonumber(c)
            if file > 8 then return nil end
        else
            local t = LETTER_TYPE[c:lower()]
            if not t then return nil end
            if file > 7 or rank < 0 then return nil end
            p.sq[sqAt(file, rank)] = t + (c:match("%l") and 8 or 0)
            file = file + 1
        end
    end
    if rank ~= 0 or file ~= 8 then return nil end
    local side, castle, ep, half, full = rest:match("^(%S+)%s*(%S*)%s*(%S*)%s*(%S*)%s*(%S*)")
    if side == "w" then p.white = true elseif side == "b" then p.white = false else return nil end
    if castle ~= "" and castle ~= "-" then
        for i = 1, #castle do
            local c = castle:sub(i, i)
            local bitv = ({ K = 1, Q = 2, k = 4, q = 8 })[c]
            if not bitv then return nil end
            p.castling = bor(p.castling, bitv)
        end
    end
    if ep ~= "" and ep ~= "-" then
        local f, r = ep:match("^([a-h])([1-8])$")
        if not f then return nil end
        p.ep = sqAt(f:byte() - 97, r:byte() - 49)
    end
    if half ~= "" then p.half = math.min(255, tonumber(half) or 0) end
    if full ~= "" then p.full = tonumber(full) or 1 end
    findKings(p)
    return p
end

function Core.startPosition() return Core.parseFen(Core.START_FEN) end

function Core.toFen(p)
    local rows = {}
    for rank = 7, 0, -1 do
        local row, empty = {}, 0
        for file = 0, 7 do
            local piece = p.sq[sqAt(file, rank)]
            if piece == 0 then
                empty = empty + 1
            else
                if empty > 0 then row[#row + 1] = tostring(empty); empty = 0 end
                local letter = ("pnbrqk"):sub(band(piece, 7), band(piece, 7))
                row[#row + 1] = piece >= 8 and letter or letter:upper()
            end
        end
        if empty > 0 then row[#row + 1] = tostring(empty) end
        rows[#rows + 1] = table.concat(row)
    end
    local c = ""
    if band(p.castling, 1) ~= 0 then c = c .. "K" end
    if band(p.castling, 2) ~= 0 then c = c .. "Q" end
    if band(p.castling, 4) ~= 0 then c = c .. "k" end
    if band(p.castling, 8) ~= 0 then c = c .. "q" end
    if c == "" then c = "-" end
    return string.format("%s %s %s %s %d %d", table.concat(rows, "/"), p.white and "w" or "b", c,
        p.ep == 0 and "-" or sqName(p.ep), p.half, p.full)
end

-- Attacks -------------------------------------------------------------------

--- True when `sq` is attacked by any piece of the given colour.
local function isAttacked(p, sq, byWhite)
    local s = p.sq
    local off = byWhite and 0 or 8
    local pawn, knight, king, rook, bishop, queen = 1 + off, 2 + off, 6 + off, 4 + off, 3 + off, 5 + off
    local from = byWhite and PAWN_FROM_W[sq] or PAWN_FROM_B[sq]
    for i = 1, #from do
        if s[from[i]] == pawn then return true end
    end
    local list = KNIGHT[sq]
    for i = 1, #list do
        if s[list[i]] == knight then return true end
    end
    list = KING[sq]
    for i = 1, #list do
        if s[list[i]] == king then return true end
    end
    local rr = ROOK_RAYS[sq]
    for d = 1, 4 do
        local ray = rr[d]
        for i = 1, #ray do
            local piece = s[ray[i]]
            if piece ~= 0 then
                if piece == rook or piece == queen then return true end
                break
            end
        end
    end
    local br = BISHOP_RAYS[sq]
    for d = 1, 4 do
        local ray = br[d]
        for i = 1, #ray do
            local piece = s[ray[i]]
            if piece ~= 0 then
                if piece == bishop or piece == queen then return true end
                break
            end
        end
    end
    return false
end
Core.isAttacked = isAttacked

local function inCheck(p)
    local k = p.white and p.wk or p.bk
    if k == 0 then return false end
    return isAttacked(p, k, not p.white)
end
Core.inCheck = inCheck

-- Generation ----------------------------------------------------------------

local PROMO_ORDER = { 5, 4, 3, 2 }

--- Pseudo-legal moves into `list` (1..n). Returns n.
local function genPseudo(p, list)
    local s = p.sq
    local white = p.white
    local n = 0
    local lo, hi = 1, 6
    if not white then lo, hi = 9, 14 end
    local dir = white and 8 or -8
    local startRank = white and 1 or 6
    local promoRank = white and 7 or 0
    local ep = p.ep
    for from = 1, 64 do
        local piece = s[from]
        if piece >= lo and piece <= hi then
            local t = piece - (white and 0 or 8)
            if t == 1 then
                local one = from + dir
                if one >= 1 and one <= 64 then
                    if s[one] == 0 then
                        if RANK[one] == promoRank then
                            for k = 1, 4 do
                                n = n + 1
                                list[n] = encode(from, one, PROMO_ORDER[k], 16)
                            end
                        else
                            n = n + 1
                            list[n] = encode(from, one, 0, 0)
                            if RANK[from] == startRank and s[one + dir] == 0 then
                                n = n + 1
                                list[n] = encode(from, one + dir, 0, 2)
                            end
                        end
                    end
                    local f = FILE[from]
                    for df = -1, 1, 2 do
                        local cf = f + df
                        if cf >= 0 and cf < 8 then
                            local to = one + df
                            local target = s[to]
                            if target ~= 0 and ((white and target >= 9) or (not white and target <= 6)) then
                                if RANK[to] == promoRank then
                                    for k = 1, 4 do
                                        n = n + 1
                                        list[n] = encode(from, to, PROMO_ORDER[k], 17)
                                    end
                                else
                                    n = n + 1
                                    list[n] = encode(from, to, 0, 1)
                                end
                            elseif target == 0 and ep ~= 0 and to == ep then
                                n = n + 1
                                list[n] = encode(from, to, 0, 5)
                            end
                        end
                    end
                end
            elseif t == 2 or t == 6 then
                local targets = t == 2 and KNIGHT[from] or KING[from]
                for i = 1, #targets do
                    local to = targets[i]
                    local target = s[to]
                    if target == 0 then
                        n = n + 1
                        list[n] = encode(from, to, 0, 0)
                    elseif (white and target >= 9) or (not white and target <= 6) then
                        n = n + 1
                        list[n] = encode(from, to, 0, 1)
                    end
                end
            else
                for set = 0, 1 do
                    if not ((set == 0 and t == 3) or (set == 1 and t == 4)) then
                        local rs = set == 0 and ROOK_RAYS[from] or BISHOP_RAYS[from]
                        for d = 1, 4 do
                            local ray = rs[d]
                            for i = 1, #ray do
                                local to = ray[i]
                                local target = s[to]
                                if target == 0 then
                                    n = n + 1
                                    list[n] = encode(from, to, 0, 0)
                                else
                                    if (white and target >= 9) or (not white and target <= 6) then
                                        n = n + 1
                                        list[n] = encode(from, to, 0, 1)
                                    end
                                    break
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    -- Castling: rights, empty squares between, and the king may not start in, pass through or land in check.
    local ks = white and 5 or 61
    if s[ks] == (white and 6 or 14) and not isAttacked(p, ks, not white) then
        local kingRight, queenRight = white and 1 or 4, white and 2 or 8
        if band(p.castling, kingRight) ~= 0 and s[ks + 1] == 0 and s[ks + 2] == 0
            and not isAttacked(p, ks + 1, not white) and not isAttacked(p, ks + 2, not white) then
            n = n + 1
            list[n] = encode(ks, ks + 2, 0, 8)
        end
        if band(p.castling, queenRight) ~= 0 and s[ks - 1] == 0 and s[ks - 2] == 0 and s[ks - 3] == 0
            and not isAttacked(p, ks - 1, not white) and not isAttacked(p, ks - 2, not white) then
            n = n + 1
            list[n] = encode(ks, ks - 2, 0, 8)
        end
    end
    return n
end

--- Makes a move in place. Returns what unmake needs: captured piece, castling, ep, half-move clock.
local function make(p, m)
    local s = p.sq
    local from, to = band(m, 127), band(rshift(m, 7), 127)
    local promo, fl = band(rshift(m, 14), 7), rshift(m, 17)
    local piece = s[from]
    local white = p.white
    local cap = s[to]
    local oc, oe, oh = p.castling, p.ep, p.half
    s[from] = 0
    s[to] = piece
    if fl ~= 0 then
        if band(fl, 4) ~= 0 then
            local csq = white and to - 8 or to + 8
            cap = s[csq]
            s[csq] = 0
        elseif band(fl, 16) ~= 0 then
            s[to] = promo + (white and 0 or 8)
        elseif band(fl, 8) ~= 0 then
            if to > from then
                s[from + 1] = s[from + 3]
                s[from + 3] = 0
            else
                s[from - 1] = s[from - 4]
                s[from - 4] = 0
            end
        end
    end
    local t = piece - (white and 0 or 8)
    local castling = oc
    if t == 6 then
        castling = band(castling, white and 12 or 3)
        if white then p.wk = to else p.bk = to end
    end
    p.castling = band(castling, KEEP[from], KEEP[to])
    if band(fl, 2) ~= 0 then p.ep = (from + to) / 2 else p.ep = 0 end
    if t == 1 or cap ~= 0 then
        p.half = 0
    elseif oh < 255 then
        p.half = oh + 1
    end
    if not white then p.full = p.full + 1 end
    p.white = not white
    return cap, oc, oe, oh
end

local function unmake(p, m, cap, oc, oe, oh)
    local s = p.sq
    local from, to = band(m, 127), band(rshift(m, 7), 127)
    local fl = rshift(m, 17)
    p.white = not p.white
    local white = p.white
    if not white then p.full = p.full - 1 end
    local moved = s[to]
    if band(fl, 16) ~= 0 then moved = white and 1 or 9 end
    s[from] = moved
    s[to] = 0
    if band(fl, 4) ~= 0 then
        s[white and to - 8 or to + 8] = cap
    else
        s[to] = cap
    end
    if band(fl, 8) ~= 0 then
        if to > from then
            s[from + 3] = s[from + 1]
            s[from + 1] = 0
        else
            s[from - 4] = s[from - 1]
            s[from - 1] = 0
        end
    end
    if moved == 6 then p.wk = from elseif moved == 14 then p.bk = from end
    p.castling, p.ep, p.half = oc, oe, oh
end
Core.make, Core.unmake = make, unmake

--- Legal moves into `list` (1..n). Returns n. Order matches the C++ generator.
local function legalMoves(p, list)
    local n = genPseudo(p, list)
    local white = p.white
    local j = 0
    for i = 1, n do
        local m = list[i]
        local cap, oc, oe, oh = make(p, m)
        local k = white and p.wk or p.bk
        if k == 0 or not isAttacked(p, k, not white) then
            j = j + 1
            list[j] = m
        end
        unmake(p, m, cap, oc, oe, oh)
    end
    for i = j + 1, n do list[i] = nil end
    return j
end
Core.legalMoves = legalMoves

local perft_lists = {}
--- Node count at the given depth (the standard move generator check).
function Core.perft(p, depth, ply)
    if depth <= 0 then return 1 end
    ply = ply or 1
    local list = perft_lists[ply]
    if not list then list = {}; perft_lists[ply] = list end
    local n = legalMoves(p, list)
    if depth == 1 then return n end
    local nodes = 0
    for i = 1, n do
        local m = list[i]
        local cap, oc, oe, oh = make(p, m)
        nodes = nodes + Core.perft(p, depth - 1, ply + 1)
        unmake(p, m, cap, oc, oe, oh)
    end
    return nodes
end

-- Notation --------------------------------------------------------------------

--- Standard algebraic notation of move `m` in position `p` (the position BEFORE the move).
function Core.san(p, m)
    local from, to, promo, fl = moveFrom(m), moveTo(m), movePromo(m), moveFlags(m)
    local piece = p.sq[from]
    local t = band(piece, 7)
    local out
    if band(fl, 8) ~= 0 then
        out = FILE[to] == 2 and "O-O-O" or "O-O"
    elseif t == 1 then
        out = ""
        if band(fl, 1) ~= 0 then out = string.char(97 + FILE[from]) .. "x" end
        out = out .. sqName(to)
        if band(fl, 16) ~= 0 then out = out .. "=" .. ("PNBRQK"):sub(promo, promo) end
    else
        out = ("PNBRQK"):sub(t, t)
        local others = {}
        local n = legalMoves(p, others)
        local sameFile, sameRank, ambiguous = false, false, false
        for i = 1, n do
            local o = others[i]
            local of = moveFrom(o)
            if moveTo(o) == to and of ~= from and band(p.sq[of], 7) == t then
                ambiguous = true
                if FILE[of] == FILE[from] then sameFile = true end
                if RANK[of] == RANK[from] then sameRank = true end
            end
        end
        if ambiguous then
            if not sameFile then
                out = out .. string.char(97 + FILE[from])
            elseif not sameRank then
                out = out .. string.char(49 + RANK[from])
            else
                out = out .. sqName(from)
            end
        end
        if band(fl, 1) ~= 0 then out = out .. "x" end
        out = out .. sqName(to)
    end
    local cap, oc, oe, oh = make(p, m)
    if inCheck(p) then
        local replies = {}
        out = out .. (legalMoves(p, replies) == 0 and "#" or "+")
    end
    unmake(p, m, cap, oc, oe, oh)
    return out
end

-- Draw rules --------------------------------------------------------------------

--- Position identity for repetition: pieces, side to move, castling rights, en passant square.
function Core.positionKey(p)
    return string.char(unpack(p.sq, 1, 64)) .. string.char(p.white and 1 or 0, p.castling, p.ep)
end

--- How many times the last key already appears (itself included), looking back at most `window` keys.
function Core.repetitionCount(keys, count, window)
    if not keys or count <= 0 then return 0 end
    local current = keys[count]
    local seen = 1
    for back = 1, window do
        local index = count - back
        if index < 1 then break end
        if keys[index] == current then seen = seen + 1 end
    end
    return seen
end

--- True when neither side can ever mate: bare kings, one minor piece, or only same-coloured bishops.
function Core.insufficientMaterial(p)
    local minors, bishops_light, bishops_dark = 0, 0, 0
    for sq = 1, 64 do
        local t = band(p.sq[sq], 7)
        if t == 1 or t == 4 or t == 5 then return false end
        if t == 2 then minors = minors + 1 end
        if t == 3 then
            minors = minors + 1
            if (FILE[sq] + RANK[sq]) % 2 == 0 then bishops_dark = bishops_dark + 1 else bishops_light = bishops_light + 1 end
        end
    end
    if minors <= 1 then return true end
    -- Only bishops, all on one colour of square.
    local knights = 0
    for sq = 1, 64 do
        if band(p.sq[sq], 7) == 2 then knights = knights + 1 end
    end
    return knights == 0 and (bishops_light == 0 or bishops_dark == 0)
end

-- Game ----------------------------------------------------------------------------

--[[
A game: { pos, hist = { { move, san, cap, oc, oe, oh }, ... }, keys, legal, nlegal, over, result, reason }.
result: "white" | "black" | "draw"; reason: "checkmate" | "stalemate" | "repetition" | "fifty" | "material".
]]

local function refresh(g)
    local p = g.pos
    g.legal = {}
    g.nlegal = legalMoves(p, g.legal)
    g.over, g.result, g.reason = false, nil, nil
    g.check = inCheck(p)
    if g.nlegal == 0 then
        g.over = true
        if g.check then
            g.result = p.white and "black" or "white"
            g.reason = "checkmate"
        else
            g.result, g.reason = "draw", "stalemate"
        end
    elseif Core.repetitionCount(g.keys, #g.keys, p.half) >= 3 then
        g.over, g.result, g.reason = true, "draw", "repetition"
    elseif p.half >= 100 then
        g.over, g.result, g.reason = true, "draw", "fifty"
    elseif Core.insufficientMaterial(p) then
        g.over, g.result, g.reason = true, "draw", "material"
    end
end

--- A game from a FEN (nil when the FEN is bad). Used by tests; the app always starts from the standard position.
function Core.gameFromFen(fen)
    local pos = Core.parseFen(fen)
    if not pos then return nil end
    local g = { pos = pos, hist = {}, start_fen = fen }
    g.keys = { Core.positionKey(pos) }
    refresh(g)
    return g
end

function Core.newGame()
    return Core.gameFromFen(Core.START_FEN)
end

--- Plays a legal move (an integer from g.legal). Returns true.
function Core.play(g, m)
    if g.over then return false end
    local found = false
    for i = 1, g.nlegal do
        if g.legal[i] == m then found = true break end
    end
    if not found then return false end
    local san = Core.san(g.pos, m)
    local cap, oc, oe, oh = make(g.pos, m)
    g.hist[#g.hist + 1] = { move = m, san = san, cap = cap, oc = oc, oe = oe, oh = oh }
    g.keys[#g.keys + 1] = Core.positionKey(g.pos)
    refresh(g)
    return true
end

--- Takes back `plies` moves.
function Core.undo(g, plies)
    for _i = 1, plies or 1 do
        local h = g.hist[#g.hist]
        if not h then break end
        g.hist[#g.hist] = nil
        g.keys[#g.keys] = nil
        unmake(g.pos, h.move, h.cap, h.oc, h.oe, h.oh)
    end
    refresh(g)
end

--- The legal move from -> to (promo = type 2..5 when promoting), or nil.
function Core.findMove(g, from, to, promo)
    for i = 1, g.nlegal do
        local m = g.legal[i]
        if moveFrom(m) == from and moveTo(m) == to then
            if band(moveFlags(m), 16) == 0 then return m end
            if promo == movePromo(m) then return m end
        end
    end
    return nil
end

--- Legal moves from one square (list of integers).
function Core.movesFrom(g, from)
    local out = {}
    for i = 1, g.nlegal do
        if moveFrom(g.legal[i]) == from then out[#out + 1] = g.legal[i] end
    end
    return out
end

--- Rebuilds a game from a list of long-algebraic strings ("e2e4"). Stops at the first illegal entry.
function Core.replay(strings)
    local g = Core.newGame()
    for _i, str in ipairs(strings or {}) do
        local match
        for i = 1, g.nlegal do
            if Core.moveToString(g.legal[i]) == str then match = g.legal[i] break end
        end
        if not match or not Core.play(g, match) then break end
    end
    return g
end

--- The game's moves as long-algebraic strings (what the save file stores).
function Core.moveStrings(g)
    local out = {}
    for i, h in ipairs(g.hist) do out[i] = Core.moveToString(h.move) end
    return out
end

--- Pieces each side has lost, from the board: { white = { [type] = n }, black = { ... } } missing counts.
local START_COUNT = { 8, 2, 2, 2, 1 }
function Core.missing(p)
    local have = { white = { 0, 0, 0, 0, 0 }, black = { 0, 0, 0, 0, 0 } }
    for sq = 1, 64 do
        local piece = p.sq[sq]
        if piece ~= 0 then
            local t = band(piece, 7)
            if t <= 5 then
                local side = piece >= 8 and have.black or have.white
                side[t] = side[t] + 1
            end
        end
    end
    local out = { white = {}, black = {} }
    for _i, side in ipairs({ "white", "black" }) do
        for t = 1, 5 do out[side][t] = math.max(0, START_COUNT[t] - have[side][t]) end
    end
    return out
end

--- Full score sheet text: "1. e4 e5\n2. Nf3 ...".
function Core.moveListText(g)
    local lines = {}
    for i = 1, #g.hist, 2 do
        local line = (math.floor((i - 1) / 2) + 1) .. ". " .. g.hist[i].san
        if g.hist[i + 1] then line = line .. "  " .. g.hist[i + 1].san end
        lines[#lines + 1] = line
    end
    return table.concat(lines, "\n")
end

return Core
