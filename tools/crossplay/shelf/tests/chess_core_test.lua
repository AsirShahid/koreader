-- Pure-logic tests for Chess. Run with KOReader's LuaJIT:
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/chess_core_test.lua
-- Vectors are ported from CrossPlay host-tests/chess/test_chess.cpp (perft, castling, en passant, SAN,
-- search, repetition) plus tests for the game layer (undo, draws, save and resume) and the computer player.
-- tools/crossplay/shelf/gen/chess/compare.sh checks the engine against the C++ one move for move.
local Core = require("shelf/items/chess/core")
local Engine = require("shelf/items/chess/engine")
local T = require("testlib")
local bit = require("bit")

local START = Core.START_FEN

local function pos(fen)
    local p = Core.parseFen(fen)
    assert(p, "bad fen " .. fen)
    return p
end

local function legal(p)
    local list = {}
    local n = Core.legalMoves(p, list)
    local names = {}
    for i = 1, n do names[Core.moveToString(list[i])] = list[i] end
    return names, n, list
end

local function has(p, name) return (legal(p))[name] ~= nil end
local function count(fen) local _names, n = legal(pos(fen)); return n end

local function playLan(p, name)
    local names = legal(p)
    local m = names[name]
    if not m then return false end
    Core.make(p, m)
    return true
end

-- FEN ---------------------------------------------------------------------
do
    local p = pos(START)
    T.ok(p.white, "start: white to move")
    T.eq(p.castling, 15, "start: all four castling rights")
    T.eq(p.ep, 0, "start: no en passant square")
    T.eq(p.sq[1], Core.ROOK, "a1 is a white rook")
    T.eq(p.sq[5], Core.KING, "e1 is the white king")
    T.eq(p.sq[61], Core.KING + Core.BLACK, "e8 is the black king")
    T.eq(p.sq[64], Core.ROOK + Core.BLACK, "h8 is a black rook")
    T.eq(p.sq[25], 0, "a4 is empty")
    T.ok(Core.parseFen("8/8/8/8/8/8/8/K6k w - -") ~= nil, "FEN without clocks parses")
    T.ok(Core.parseFen("this is not a fen") == nil, "garbage FEN refused")
    T.ok(Core.parseFen("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP w KQkq - 0 1") == nil, "FEN with too few ranks refused")

    for _i, fen in ipairs({
        START,
        "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
        "rnbqkbnr/ppp1pppp/8/3pP3/8/8/PPPP1PPP/RNBQKBNR w KQkq d6 0 3",
        "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1",
        "6k1/5ppp/8/8/8/8/8/4R2K b - - 12 34",
    }) do
        T.eq(Core.toFen(pos(fen)), fen, "FEN round trip: " .. fen:sub(1, 24))
    end
end

-- Movement, check, pins ---------------------------------------------------------
T.eq(count(START), 20, "20 moves from the start")
T.eq(count("8/8/8/3K4/8/8/8/7k w - -"), 8, "lone king in the middle has 8 moves")
T.eq(count("8/8/8/8/8/8/8/K6k w - -"), 3, "lone king in the corner has 3 moves")

do
    local p = pos("4k3/8/8/8/8/8/8/4R2K b - -")
    T.ok(Core.inCheck(p), "rook on the e-file gives check")
    T.ok(not has(p, "e8e7"), "king may not stay on the checked file")
    T.ok(has(p, "e8d7") and has(p, "e8f7"), "king may step off the file")

    p = pos("3r3k/8/8/8/8/8/3N4/3K4 w - -")
    T.ok(not Core.inCheck(p), "pinned knight position is not check")
    T.ok(not has(p, "d2f3") and not has(p, "d2b3"), "pinned knight cannot move")

    p = pos("rnb1kbnr/pppp1ppp/8/4p3/6Pq/5P2/PPPPP2P/RNBQKBNR w KQkq -")
    T.eq(select(2, legal(p)), 0, "fool's mate: no legal moves")
    T.ok(Core.inCheck(p), "fool's mate: in check")
    p = pos("7k/5Q2/6K1/8/8/8/8/8 b - -")
    T.eq(select(2, legal(p)), 0, "stalemate: no legal moves")
    T.ok(not Core.inCheck(p), "stalemate: not in check")
end

-- Castling ----------------------------------------------------------------------
do
    local p = pos("r3k2r/8/8/8/8/8/8/R3K2R w KQkq -")
    T.ok(has(p, "e1g1") and has(p, "e1c1"), "both castles available")
    p = pos("4r3/8/8/8/8/8/8/R3K2R w KQ -")
    T.ok(not has(p, "e1g1") and not has(p, "e1c1"), "no castling out of check")
    p = pos("5r2/8/8/8/8/8/8/R3K2R w KQ -")
    T.ok(not has(p, "e1g1") and has(p, "e1c1"), "no castling through an attacked square")
    p = pos("1r6/8/8/8/8/8/8/R3K2R w KQ -")
    T.ok(has(p, "e1c1"), "queen side legal when only b1 is attacked")
    p = pos("r3k2r/8/8/8/8/8/8/R3K2R w - -")
    T.ok(not has(p, "e1g1"), "castling needs the right")
    p = pos("r3k2r/8/8/8/8/8/8/RN2K2R w KQkq -")
    T.ok(not has(p, "e1c1") and has(p, "e1g1"), "castling needs empty squares between")

    p = pos("r3k2r/8/8/8/8/8/8/R3K2R w KQkq -")
    local before = Core.toFen(p)
    local names = legal(p)
    local cap, oc, oe, oh = Core.make(p, names.e1e2)
    T.eq(bit.band(p.castling, 3), 0, "king move clears both white rights")
    Core.unmake(p, names.e1e2, cap, oc, oe, oh)
    T.eq(Core.toFen(p), before, "unmake restores the rights")

    cap, oc, oe, oh = Core.make(p, names.e1g1)
    T.eq(p.sq[7], Core.KING, "castling: king on g1")
    T.eq(p.sq[6], Core.ROOK, "castling: rook on f1")
    T.eq(p.sq[8], 0, "castling: h1 empty")
    Core.unmake(p, names.e1g1, cap, oc, oe, oh)
    T.eq(Core.toFen(p), before, "unmake restores a castle")
    names = legal(p)
    cap, oc, oe, oh = Core.make(p, names.e1c1)
    T.ok(p.sq[3] == Core.KING and p.sq[4] == Core.ROOK and p.sq[1] == 0, "queen-side castle moves king and rook")
    Core.unmake(p, names.e1c1, cap, oc, oe, oh)
    T.eq(Core.toFen(p), before, "unmake restores a queen-side castle")

    -- A captured rook forfeits that side's right.
    p = pos("r3k2r/8/8/8/8/8/6B1/R3K2R w KQkq -")
    names = legal(p)
    Core.make(p, names.g2a8)
    T.eq(bit.band(p.castling, Core.BQ), 0, "capturing the a8 rook removes black's queen-side right")
end

-- En passant and promotion ----------------------------------------------------------------
do
    local p = pos("rnbqkbnr/ppp1pppp/8/3pP3/8/8/PPPP1PPP/RNBQKBNR w KQkq d6")
    T.ok(has(p, "e5d6"), "en passant offered")
    local before = Core.toFen(p)
    local names = legal(p)
    local cap, oc, oe, oh = Core.make(p, names.e5d6)
    T.eq(p.sq[44], Core.PAWN, "en passant: pawn lands on d6")
    T.eq(p.sq[36], 0, "en passant: captured pawn removed from d5")
    Core.unmake(p, names.e5d6, cap, oc, oe, oh)
    T.eq(Core.toFen(p), before, "unmake restores en passant")
    T.eq(p.sq[36], Core.PAWN + Core.BLACK, "captured pawn is back on d5")

    p = pos("8/8/8/r2pP2K/8/8/8/k7 w - d6")
    T.ok(not has(p, "e5d6"), "en passant that exposes the king along the rank is illegal")

    T.eq(count("8/P6k/8/8/8/8/8/K7 w - -"), 7, "four promotions plus three king moves")
    p = pos("8/P6k/8/8/8/8/8/K7 w - -")
    T.ok(has(p, "a7a8q") and has(p, "a7a8r") and has(p, "a7a8b") and has(p, "a7a8n"), "all four promotion choices")
    local names2 = legal(p)
    cap, oc, oe, oh = Core.make(p, names2.a7a8n)
    T.eq(p.sq[57], Core.KNIGHT, "underpromotion puts a knight on a8")
    Core.unmake(p, names2.a7a8n, cap, oc, oe, oh)
    T.eq(p.sq[49], Core.PAWN, "unmake puts the pawn back")

    -- Double push sets the en passant square; the next move clears it.
    p = pos(START)
    playLan(p, "e2e4")
    T.eq(Core.sqName(p.ep), "e3", "double push sets the en passant square")
    playLan(p, "g8f6")
    T.eq(p.ep, 0, "any other move clears it")
end

-- Perft (published node counts) --------------------------------------------------------------
do
    local function perft(fen, depth, want, name)
        T.eq(Core.perft(pos(fen), depth), want, "perft " .. name .. " depth " .. depth)
    end
    perft(START, 1, 20, "start"); perft(START, 2, 400, "start"); perft(START, 3, 8902, "start")
    perft(START, 4, 197281, "start"); perft(START, 5, 4865609, "start")
    local kiwi = "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq -"
    perft(kiwi, 1, 48, "kiwipete"); perft(kiwi, 2, 2039, "kiwipete"); perft(kiwi, 3, 97862, "kiwipete")
    perft(kiwi, 4, 4085603, "kiwipete")
    local p3 = "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - -"
    perft(p3, 1, 14, "position3"); perft(p3, 2, 191, "position3"); perft(p3, 3, 2812, "position3")
    perft(p3, 4, 43238, "position3"); perft(p3, 5, 674624, "position3")
    local p4 = "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq -"
    perft(p4, 1, 6, "position4"); perft(p4, 2, 264, "position4"); perft(p4, 3, 9467, "position4")
    perft(p4, 4, 422333, "position4")
    local p5 = "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ -"
    perft(p5, 1, 44, "position5"); perft(p5, 2, 1486, "position5"); perft(p5, 3, 62379, "position5")
    local p6 = "r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10"
    perft(p6, 1, 46, "position6"); perft(p6, 2, 2079, "position6"); perft(p6, 3, 89890, "position6")
end

-- make/unmake is exactly reversible --------------------------------------------------------------
do
    local ok = true
    for _i, fen in ipairs({
        START,
        "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq -",
        "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq -",
    }) do
        local p = pos(fen)
        local original = Core.toFen(p)
        local _names, n, list = legal(p)
        for i = 1, n do
            local cap, oc, oe, oh = Core.make(p, list[i])
            local after = Core.toFen(p)
            local _n2, n2, replies = legal(p)
            for j = 1, n2 do
                local c2, o2c, o2e, o2h = Core.make(p, replies[j])
                Core.unmake(p, replies[j], c2, o2c, o2e, o2h)
                if Core.toFen(p) ~= after then ok = false end
            end
            Core.unmake(p, list[i], cap, oc, oe, oh)
            if Core.toFen(p) ~= original then ok = false end
        end
    end
    T.ok(ok, "make then unmake restores every position to depth 2")
end

-- SAN -------------------------------------------------------------------------------------------
do
    local function sanSeq(fen, moves)
        local p = pos(fen)
        local out = {}
        for i, name in ipairs(moves) do
            local m = legal(p)[name]
            out[i] = m and Core.san(p, m) or "ILLEGAL"
            if m then Core.make(p, m) end
        end
        return out
    end
    T.eq(sanSeq(START, { "e2e4", "e7e5", "g1f3", "b8c6", "f1b5" }), { "e4", "e5", "Nf3", "Nc6", "Bb5" }, "opening SAN")
    T.eq(sanSeq("r3k2r/8/8/8/8/8/8/R3K2R w KQkq -", { "e1g1" }), { "O-O" }, "SAN king-side castle")
    T.eq(sanSeq("r3k2r/8/8/8/8/8/8/R3K2R w KQkq -", { "e1c1" }), { "O-O-O" }, "SAN queen-side castle")
    T.eq(sanSeq("rnbqkbnr/ppp1pppp/8/3pP3/8/8/PPPP1PPP/RNBQKBNR w KQkq d6", { "e5d6" }), { "exd6" }, "SAN en passant")
    T.eq(sanSeq("8/P6k/8/8/8/8/8/K7 w - -", { "a7a8q" }), { "a8=Q" }, "SAN promotion")
    T.eq(sanSeq("4k3/8/8/8/8/8/8/1N1N1K2 w - -", { "b1c3" }), { "Nbc3" }, "SAN file disambiguation")
    T.eq(sanSeq("4k3/8/8/R7/8/8/8/R4K2 w - -", { "a1a3" }), { "R1a3" }, "SAN rank disambiguation")
    T.eq(sanSeq("6k1/5ppp/8/8/8/8/8/4R2K w - -", { "e1e8" }), { "Re8#" }, "SAN mate")
    T.eq(sanSeq("4k3/8/8/8/8/8/8/4R2K w - -", { "e1e7" }), { "Re7+" }, "SAN check")
end

-- Evaluation and search -------------------------------------------------------------------------------
do
    T.eq(Engine.evaluate(pos(START)), 0, "start position is level (white to move)")
    T.eq(Engine.evaluate(pos("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR b KQkq - 0 1")), 0, "start position is level (black to move)")
    T.ok(Engine.evaluate(pos("4k3/8/8/8/8/8/8/3QK3 w - -")) > 500, "extra white queen is good for white")
    T.ok(Engine.evaluate(pos("4k3/8/8/8/8/8/8/3QK3 b - -")) < -500, "and bad for black to move")

    local function best(fen, depth, budget)
        local p = pos(fen)
        local r = Engine.search(p, depth, budget or 0)
        return r and Core.moveToString(r.move), r, p
    end
    local mv, r = best("6k1/5ppp/8/8/8/8/8/4R2K w - -", 3)
    T.eq(mv, "e1e8", "search finds the back-rank mate")
    T.ok(r.score >= Engine.MATE_THRESHOLD, "mate outscores material")
    T.eq(best("7k/8/8/8/7q/8/8/K6R w - -", 3), "h1h4", "search takes a free queen")
    T.ok(best("rnb1kbnr/pppp1ppp/8/4p3/6Pq/5P2/PPPPP2P/RNBQKBNR w KQkq -", 3) == nil, "no move in checkmate")
    T.ok(best("7k/5Q2/6K1/8/8/8/8/8 b - -", 3) == nil, "no move in stalemate")

    for _i, fen in ipairs({ START, "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq -" }) do
        local p = pos(fen)
        local before = Core.toFen(p)
        local r2 = Engine.search(p, 3, 0)
        T.eq(Core.toFen(p), before, "search leaves the position untouched")
        local names = legal(p)
        T.ok(names[Core.moveToString(r2.move)] ~= nil, "search move is legal")
    end

    local kiwi = pos("r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq -")
    local limited = Engine.search(kiwi, 4, 200)
    T.ok(limited.exhausted and limited.move ~= nil, "a tiny budget trips but still returns a move")
    T.ok(limited.nodes <= 400, "budget stops the search near its cap (" .. limited.nodes .. ")")
    local full = Engine.search(kiwi, 4, 0)
    T.ok(not full.exhausted and full.nodes > limited.nodes, "without a cap the search completes")

    -- Depth 1 from the start is a pure one-ply evaluation, so check it by hand.
    local p = pos(START)
    local d1 = Engine.search(p, 1, 0)
    local bestByHand = -Engine.MATE
    local _names, n, list = legal(p)
    for i = 1, n do
        local cap, oc, oe, oh = Core.make(p, list[i])
        local score = -Engine.evaluate(p)
        Core.unmake(p, list[i], cap, oc, oe, oh)
        if score > bestByHand then bestByHand = score end
    end
    T.eq(d1.score, bestByHand, "depth 1 equals the best one-ply evaluation")

    -- Values recorded from the C++ engine (tools/crossplay/shelf/gen/chess/compare.sh runs 700+ such positions).
    local r3 = Engine.search(pos(START), 3, 0)
    T.eq(Core.moveToString(r3.move), "b1c3", "depth 3 opening move matches the C++")
    local r4 = Engine.search(pos(START), 4, 60000)
    T.eq(Core.moveToString(r4.move), "b1c3", "depth 4 opening move matches the C++")
end

-- Repetition key and window --------------------------------------------------------------------------------
do
    local a, b = pos(START), pos(START)
    T.eq(Core.positionKey(a), Core.positionKey(b), "same position, same key")
    b = pos("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 7 12")
    T.eq(Core.positionKey(a), Core.positionKey(b), "move counters are not part of the key")
    b = pos("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR b KQkq - 0 1")
    T.ok(Core.positionKey(a) ~= Core.positionKey(b), "side to move is part of the key")
    b = pos("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w Kkq - 0 1")
    T.ok(Core.positionKey(a) ~= Core.positionKey(b), "castling rights are part of the key")
    local c = pos("rnbqkbnr/pp1ppppp/8/2p5/4P3/8/PPPP1PPP/RNBQKBNR w KQkq c6 0 2")
    local d = pos("rnbqkbnr/pp1ppppp/8/2p5/4P3/8/PPPP1PPP/RNBQKBNR w KQkq - 0 2")
    T.ok(Core.positionKey(c) ~= Core.positionKey(d), "en passant square is part of the key")

    local keys = { "a", "b", "a", "b", "a" }
    T.eq(Core.repetitionCount(keys, 5, 4), 3, "five plies: third occurrence")
    T.eq(Core.repetitionCount(keys, 5, 2), 2, "window of 2")
    T.eq(Core.repetitionCount(keys, 5, 1), 1, "window of 1")
    T.eq(Core.repetitionCount(keys, 5, 0), 1, "window of 0")
    T.eq(Core.repetitionCount(keys, 1, 99), 1, "one key")
    T.eq(Core.repetitionCount(keys, 0, 99), 0, "no keys")
    T.eq(Core.repetitionCount(nil, 5, 4), 0, "nil keys")
    T.eq(Core.repetitionCount(keys, 5, 400), 3, "window longer than the history")
end

-- Game layer: threefold repetition from a knight shuffle -----------------------------------------------------------
do
    local g = Core.newGame()
    local shuffle = { "g1f3", "b8c6", "f3g1", "c6b8", "g1f3", "b8c6", "f3g1", "c6b8" }
    for ply, name in ipairs(shuffle) do
        local m = Core.findMove(g, Core.sqAt(name:byte(1) - 97, name:byte(2) - 49), Core.sqAt(name:byte(3) - 97, name:byte(4) - 49))
        T.ok(m ~= nil and Core.play(g, m), "shuffle move " .. ply .. " is legal")
        T.eq(g.pos.half, ply, "knight moves keep counting the half-move clock")
        T.eq(g.over, ply == 8, "game ends at the third occurrence only (ply " .. ply .. ")")
    end
    T.eq(g.reason, "repetition", "ended by repetition")
    T.eq(g.result, "draw", "repetition is a draw")
    Core.undo(g, 1)
    T.ok(not g.over, "taking back the last move reopens the game")
    T.eq(#g.hist, 7, "history shrinks with undo")
end

-- Game layer: capture ends the repetition window ---------------------------------------------------------------------
do
    local p = pos("4k3/8/8/3p4/4P3/8/8/4K3 w - - 0 1")
    playLan(p, "e4d5")
    T.eq(p.half, 0, "capture resets the half-move clock")
    T.eq(Core.repetitionCount({ Core.positionKey(p) }, 1, p.half), 1, "nothing before a capture can repeat")
end

-- Game layer: mate, stalemate, fifty moves, insufficient material --------------------------------------------------------
do
    local g = Core.replay({ "f2f3", "e7e5", "g2g4", "d8h4" })
    T.ok(g.over and g.reason == "checkmate" and g.result == "black", "fool's mate: black wins by checkmate")
    T.eq(g.hist[4].san, "Qh4#", "mating move is written with #")
    T.ok(not Core.play(g, g.legal[1] or 0), "no moves after the game ends")
    T.eq(Core.moveListText(g), "1. f3  e5\n2. g4  Qh4#", "move list text")

    local function gameFrom(fen) return assert(Core.gameFromFen(fen)) end
    g = gameFrom("7k/5Q2/8/6K1/8/8/8/8 w - - 0 1")
    T.ok(not g.over, "queen and king v king: game still on")
    T.ok(Core.play(g, Core.findMove(g, 39, 47)), "Kg6")
    T.ok(g.over and g.reason == "stalemate" and g.result == "draw", "stalemate is a draw")
    T.eq(g.hist[1].san, "Kg6", "stalemating move has no suffix")

    -- Fifty-move rule counts 100 half-moves.
    g = gameFrom("4k3/8/8/8/8/8/R7/4K3 w - - 99 80")
    T.ok(Core.play(g, Core.findMove(g, 9, 17)), "rook move at clock 99")
    T.ok(g.over and g.reason == "fifty", "100 half-moves without a capture or pawn move is a draw")
    g = gameFrom("4k3/8/8/8/8/8/R7/4K3 w - - 98 80")
    Core.play(g, Core.findMove(g, 9, 17))
    T.ok(not g.over, "99 half-moves is not yet a draw")
    g = gameFrom("4k3/8/8/8/8/8/R7/4K3 w - - 0 80")
    Core.play(g, Core.findMove(g, 9, 17))
    T.ok(not g.over, "fresh clock is not a draw")
    -- Mate on the hundredth half-move is still mate.
    g = gameFrom("6k1/5ppp/8/8/8/8/8/4R2K w - - 99 80")
    Core.play(g, Core.findMove(g, 5, 61))
    T.ok(g.over and g.reason == "checkmate" and g.result == "white", "mate beats the fifty-move rule")

    T.ok(Core.insufficientMaterial(pos("4k3/8/8/8/8/8/8/4K3 w - -")), "K v K is a dead draw")
    T.ok(Core.insufficientMaterial(pos("4k3/8/8/8/8/8/8/3BK3 w - -")), "K+B v K is a dead draw")
    T.ok(Core.insufficientMaterial(pos("4k3/8/8/8/8/8/8/3NK3 w - -")), "K+N v K is a dead draw")
    T.ok(Core.insufficientMaterial(pos("2b1k3/8/8/8/8/8/8/3BK3 w - -")), "same-coloured bishops are a dead draw")
    T.ok(not Core.insufficientMaterial(pos("4kb2/8/8/8/8/8/8/3BK3 w - -")), "opposite-coloured bishops can still mate")
    T.ok(not Core.insufficientMaterial(pos("4k3/8/8/8/8/8/8/2NNK3 w - -")), "two knights are not counted as dead")
    T.ok(not Core.insufficientMaterial(pos("4k3/p7/8/8/8/8/8/4K3 w - -")), "a pawn is enough")
    T.ok(not Core.insufficientMaterial(pos("4k3/8/8/8/8/8/8/3RK3 w - -")), "a rook is enough")
    g = gameFrom("4k3/8/8/8/8/8/3b4/4K3 b - - 0 1")
    Core.play(g, Core.findMove(g, 12, 21))
    T.ok(g.over and g.reason == "material", "game ends when only kings and one minor piece remain")
end

-- Game layer: undo, history, save and resume ---------------------------------------------------------------------------------
do
    local g = Core.newGame()
    local moves = { "e2e4", "e7e5", "g1f3", "b8c6", "f1c4", "g8f6", "e1g1", "f6e4" }
    for _i, name in ipairs(moves) do
        local m = Core.findMove(g, Core.sqAt(name:byte(1) - 97, name:byte(2) - 49), Core.sqAt(name:byte(3) - 97, name:byte(4) - 49))
        assert(m and Core.play(g, m), name)
    end
    T.eq(Core.moveStrings(g), moves, "move strings round trip")
    local fen = Core.toFen(g.pos)
    local g2 = Core.replay(Core.moveStrings(g))
    T.eq(Core.toFen(g2.pos), fen, "replay rebuilds the same position")
    T.eq(#g2.hist, #moves, "replay rebuilds the history")
    T.eq(g2.hist[7].san, "O-O", "castling is written O-O in the sheet")
    Core.undo(g, 4)
    T.eq(Core.toFen(g.pos), Core.toFen(Core.replay({ "e2e4", "e7e5", "g1f3", "b8c6" }).pos), "undo 4 plies matches replay")
    T.eq(#g.keys, 5, "repetition keys shrink with undo")
    Core.undo(g, 99)
    T.eq(Core.toFen(g.pos), START, "undo past the start stops at the start")
    local bad = Core.replay({ "e2e4", "e7e5", "e4e6" })
    T.eq(#bad.hist, 2, "replay stops at an illegal move")

    local names = Core.missing(Core.replay({ "e2e4", "d7d5", "e4d5", "d8d5" }).pos)
    T.eq(names.black[1], 1, "black lost a pawn")
    T.eq(names.white[1], 1, "white lost a pawn")
end

-- Computer player: levels, speed, self-play ----------------------------------------------------------------------------------
do
    -- Takes a mate in one at normal and hard. Easy looks one move ahead with no mate check, as in the C++.
    for _i, level in ipairs({ "normal", "hard" }) do
        local r = Engine.choose(pos("6k1/5ppp/8/8/8/8/8/4R2K w - -"), level)
        T.eq(Core.moveToString(r.move), "e1e8", "level " .. level .. " plays the mate")
    end
    do
        local p0 = pos("6k1/5ppp/8/8/8/8/8/4R2K w - -")
        local r = Engine.choose(p0, "easy")
        T.ok(legal(p0)[Core.moveToString(r.move)] ~= nil, "easy plays a legal move")
        T.eq(r.depth, 1, "easy searches one ply")
    end
    -- Takes a hanging queen.
    local r = Engine.choose(pos("7k/8/8/8/7q/8/8/K6R w - -"), "easy")
    T.eq(Core.moveToString(r.move), "h1h4", "easy level still takes a free queen")
    -- Promotes to a queen rather than anything else when it wins by it.
    r = Engine.choose(pos("8/P6k/8/8/8/8/8/K7 w - -"), "hard")
    T.eq(Core.moveToString(r.move), "a7a8q", "promotes to a queen")

    -- Never mutates the position it is given and no move when there is none.
    local p = pos("r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq -")
    local before = Core.toFen(p)
    Engine.choose(p, "hard")
    T.eq(Core.toFen(p), before, "choose leaves the caller's position alone")
    T.ok(Engine.choose(pos("7k/5Q2/6K1/8/8/8/8/8 b - -"), "hard") == nil, "no move when stalemated")

    -- Self-play: hard vs normal; every move legal, game ends, time per move.
    for _i, pair in ipairs({ { "hard", "normal" }, { "easy", "hard" } }) do
        local g = Core.newGame()
        local worst, worst_nodes = 0, 0
        while not g.over and #g.hist < 300 do
            local level = (#g.hist % 2 == 0) and pair[1] or pair[2]
            local t0 = os.clock()
            local res = Engine.choose(g.pos, level)
            local dt = os.clock() - t0
            if dt > worst then worst = dt end
            if res.nodes > worst_nodes then worst_nodes = res.nodes end
            local ok = false
            for i = 1, g.nlegal do if g.legal[i] == res.move then ok = true break end end
            if not ok then T.ok(false, "engine move is legal") break end
            Core.play(g, res.move)
        end
        T.ok(g.over, string.format("self-play %s v %s finishes (%s, %d plies)", pair[1], pair[2], tostring(g.reason), #g.hist))
        print(string.format("TIME self-play %s v %s: slowest move %.3fs CPU (%d nodes)", pair[1], pair[2], worst, worst_nodes))
        T.ok(worst < 0.3, "slowest computer move stays under 0.3 s CPU")
    end

    -- A crowded middlegame is the slow case: time every level on it.
    for _i, level in ipairs(Engine.LEVELS) do
        local t0 = os.clock()
        local res = Engine.choose(p, level)
        print(string.format("TIME %-6s kiwipete: %.3fs CPU, %d nodes, depth %d -> %s", level, os.clock() - t0, res.nodes, res.depth, Core.moveToString(res.move)))
    end
    local t0 = os.clock()
    local res = Engine.choose(p, "hard", 1e9)
    print(string.format("TIME hard kiwipete with no cap: %.3fs CPU, %d nodes", os.clock() - t0, res.nodes))
end

T.done()
