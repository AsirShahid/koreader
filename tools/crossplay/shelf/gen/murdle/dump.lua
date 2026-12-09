-- Lua side of the C++ cross-check: same output format as dump.cpp.
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/gen/murdle/dump.lua   (cases per tier as MURDLE_N, default 10)
local Core = require("shelf/items/murdle/core")
local Cast = require("shelf/items/murdle/cast")
local Text = require("shelf/items/murdle/text")
local n = tonumber(os.getenv("MURDLE_N")) or 10
for t = 0, 3 do
    local shape = Core.shapeOf(t)
    for s = 1, n do
        local seed = (s * 2654435761 + 101) % 4294967296
        local cast = Cast.drawCast(seed, shape)
        local p = cast and Core.generate(t, seed, cast, Cast.attrMasksFor(cast, shape))
        if not p then
            print(string.format("%d %d FAILED", t, seed))
        else
            local parts = { string.format("%d %d %d %d %d %d", t, seed, Core.fingerprint(p), #p.clues, p.rounds, p.murderRow) }
            for c = 0, shape.cats - 1 do
                local l = {}
                for i = 0, shape.items - 1 do l[#l + 1] = tostring(p.cast[c][i]) end
                parts[#parts + 1] = string.format("c%d=%s", c, table.concat(l, ","))
            end
            local line = table.concat(parts, " ")
            for i = 1, #p.clues do line = line .. " | " .. Text.clueLine(p, i) end
            print(line)
        end
    end
end
