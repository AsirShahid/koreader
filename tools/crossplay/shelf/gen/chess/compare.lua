-- Driven by compare.sh: compares Lua Engine.search with the C++ reference on sampled positions.
local Core = require("shelf/items/chess/core")
local Engine = require("shelf/items/chess/engine")
local ref = assert(os.getenv("CHESS_REF"))
math.randomseed(12345)
local cases = {}
for game = 1, 40 do
    local g = Core.newGame()
    local plies = 0
    while not g.over and plies < 120 do
        if plies > 4 and plies % 6 == 0 then
            cases[#cases + 1] = { fen = Core.toFen(g.pos), depth = ({ 1, 2, 3, 4 })[math.random(4)], budget = ({ 0, 60000, 3000, 500 })[math.random(4)] }
        end
        Core.play(g, g.legal[math.random(g.nlegal)])
        plies = plies + 1
    end
end
for _i, fen in ipairs({
    "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
    "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1",
    "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8",
    "6k1/5ppp/8/8/8/8/8/4R2K w - - 0 1",
    "8/P6k/8/8/8/8/8/K7 w - - 0 1",
}) do
    for d = 1, 4 do cases[#cases + 1] = { fen = fen, depth = d, budget = 0 } end
end
local input = {}
for _i, c in ipairs(cases) do input[#input + 1] = string.format("%d %d %s", c.depth, c.budget, c.fen) end
local f = io.open(os.getenv("TMPDIR") .. "/chess-ref-in.txt", "w")
f:write(table.concat(input, "\n"), "\n")
f:close()
local pipe = io.popen(ref .. " < " .. os.getenv("TMPDIR") .. "/chess-ref-in.txt")
local bad, total = 0, 0
for i, c in ipairs(cases) do
    local line = pipe:read("*l")
    local p = Core.parseFen(c.fen)
    local r = Engine.search(p, c.depth, c.budget)
    local mine = r and string.format("%s %d %d %d", Core.moveToString(r.move), r.score, r.nodes, r.exhausted and 1 or 0) or "none"
    total = total + 1
    if mine ~= line then
        bad = bad + 1
        if bad <= 10 then print("DIFF", c.fen, c.depth, c.budget, "lua:", mine, "c++:", line) end
    end
end
pipe:close()
print(string.format("COMPARED %d positions, %d differ", total, bad))
os.exit(bad == 0 and 0 or 1)
