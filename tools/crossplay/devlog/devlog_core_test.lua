-- Pure-logic tests for crossplay_devlog (no UI, no network). Run:
--   tools/crossplay/devlog/run_test.sh
local DevLog = require("crossplay_devlog")
local checks, failed = 0, 0
local function check(cond, what)
    checks = checks + 1
    if not cond then failed = failed + 1; print("FAIL " .. what) end
end

local function lines(n, from)
    local t = {}
    for i = from or 1, (from or 1) + n - 1 do t[#t + 1] = string.format("12/09/26-14:%02d:%02d INFO line %05d padding padding\n", i % 60, i % 60, i) end
    return table.concat(t)
end

-- First upload: the last FIRST_TAIL_BYTES only.
do
    local big = lines(5000)
    local p = DevLog.relocate(big, nil)
    check(p.gen == 0 and p.offset == #big - DevLog.FIRST_TAIL_BYTES and not p.lost, "first upload starts at the tail")
    local small = lines(10)
    check(DevLog.relocate(small, nil).offset == 0, "a small first file is sent whole")
end

-- Same file, grown: the place holds and the generation does not move.
do
    local a = lines(100)
    local cur = { gen = 3, offset = #a, fp = DevLog.fingerprint(a, #a) }
    local grown = a .. lines(50, 101)
    local p = DevLog.relocate(grown, cur)
    check(p.gen == 3 and p.offset == #a and not p.lost, "a grown file keeps the offset and generation")
end

-- The launcher's tail -c 500000: the file is cut from the front, the fingerprint moves earlier.
do
    local a = lines(4000)
    local sent_to = #a - 1000
    local cur = { gen = 1, offset = sent_to, fp = DevLog.fingerprint(a, sent_to) }
    local cut = 30000
    local trimmed = a:sub(cut + 1) .. lines(20, 4001)
    local p = DevLog.relocate(trimmed, cur)
    check(p.offset == sent_to - cut, "after a front trim the same byte is found")
    check(p.gen == 2, "a relocation bumps the generation (the server's duplicate check)")
    check(not p.lost, "a found place is not reported lost")
    check(trimmed:sub(p.offset + 1, p.offset + 1000) == a:sub(sent_to + 1), "the next bytes are exactly the unsent ones")
end

-- Cut past the place: lost, tail again, generation bumped.
do
    local a = lines(4000)
    local cur = { gen = 0, offset = 2000, fp = DevLog.fingerprint(a, 2000) }
    local trimmed = a:sub(#a - 9000)
    local p = DevLog.relocate(trimmed, cur)
    check(p.lost and p.gen == 1, "a place cut away is reported lost with a new generation")
    check(p.offset == math.max(0, #trimmed - DevLog.FIRST_TAIL_BYTES), "lost restarts at the tail")
end

-- A repeated fingerprint: the last match wins.
do
    local rep = string.rep("x", 70) .. "\n"
    local a = rep .. "A\n" .. rep .. "B\n"
    local sent = #a - 2   -- just after the second rep
    local cur = { gen = 0, offset = sent, fp = DevLog.fingerprint(a, sent) }
    local trimmed = a:sub(3) .. "C\n"   -- shift by 2
    local p = DevLog.relocate(trimmed, cur)
    check(p.offset == sent - 2, "with a repeated fingerprint the last match is used")
end

-- Chunks end on a newline and never exceed the limit; together they cover every byte once.
do
    local a = lines(3000)
    local off, parts, rebuilt = 0, 0, {}
    while true do
        local c = DevLog.nextChunk(a, off, 8192)
        if not c then break end
        check(#c <= 8192, "chunk within limit")
        if off + #c < #a then check(c:sub(-1) == "\n", "a middle chunk ends on a newline") end
        rebuilt[#rebuilt + 1] = c
        off = off + #c
        parts = parts + 1
    end
    check(table.concat(rebuilt) == a, "chunks rebuild the file exactly")
    check(parts > 1, "a large file is split")
    check(DevLog.nextChunk(a, #a) == nil, "nothing to send at the end")
end

-- A line longer than half the chunk: the chunk is cut at the limit rather than shrinking to nothing.
do
    local a = string.rep("y", 20000) .. "\n" .. lines(10)
    local c = DevLog.nextChunk(a, 0, 8192)
    check(#c == 8192, "a long line is cut at the limit")
end

check(DevLog.deviceName("PB635") == "koreader-pb635", "device name from model")
check(DevLog.deviceName("PocketBook Verta (PB635)") == "koreader-pocketbook-verta-pb635", "device name sanitised")
check(DevLog.deviceName(nil) == "koreader-reader", "device name fallback")

print(string.format("devlog: %d checks, %d failed", checks, failed))
os.exit(failed == 0 and 0 or 1)
