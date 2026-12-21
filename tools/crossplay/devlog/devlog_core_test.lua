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

-- upload: the file and the loop are real, the network is a stand-in that keeps what it was sent.
do
    local sent, fail_at = {}, nil
    package.loaded["rapidjson"] = { encode = function(t) sent.pending = t; return t.log end }
    package.loaded["crossplay_net"] = { putJSON = function()
        if fail_at and #sent + 1 == fail_at then return nil, "connection refused" end
        sent[#sent + 1] = { from = sent.pending.from, gen = sent.pending.gen, log = sent.pending.log }
        return { ok = true }
    end }
    local path = os.tmpname()
    local function put(text) local fh = assert(io.open(path, "wb")); fh:write(text); fh:close() end
    local function upload(cursor)
        return DevLog.upload({ path = path, cursor = cursor, creds = { server = "http://x", username = "u", userkey = "k" },
            dev = "koreader-test", fw = "test", boot = 1 })
    end
    local function joined(from_part)
        local t, at, gapless = {}, sent[from_part or 1] and sent[from_part or 1].from, true
        for i = from_part or 1, #sent do
            if sent[i].from ~= at then gapless = false end
            at = at + #sent[i].log
            t[#t + 1] = sent[i].log
        end
        return table.concat(t), gapless
    end
    local never = { gen = 3, offset = 0, fp = "" }

    -- All the launcher keeps of crash.log over a start (tail -c 500000) in one upload.
    local kept = lines(12000):sub(1, 500000)
    put(kept)
    local r = upload(never)
    local text, gapless = joined()
    check(r.ok and r.remaining == 0 and r.cursor.offset == #kept, "upload: a reader 500 KB behind is up to date after one upload"
        .. string.format("  [%d parts, %d left]", r.chunks or -1, r.remaining or -1))
    check(text == kept and gapless and r.sent_bytes == #kept, "upload: ... every byte once, in order, each part starting where the last ended")
    check(r.chunks <= DevLog.MAX_CHUNKS and DevLog.MAX_CHUNKS * (DevLog.CHUNK_BYTES - 256) >= 500000,
        "upload: the parts of one upload cover the 500,000 bytes the launcher keeps, lines kept whole")
    check(r.cursor.gen == 3 and r.cursor.fp == kept:sub(-DevLog.FINGERPRINT_BYTES), "upload: the place it left off is the end of the file")

    -- Nothing new: nothing is sent.
    local before = #sent
    r = upload(r.cursor)
    check(r.ok and r.chunks == 0 and r.sent_bytes == 0 and #sent == before, "upload: nothing new sends nothing")

    -- More than one upload's worth (a long run without a restart): the rest goes with the next, no gap, no repeat.
    sent = {}
    local long = lines(16000)
    put(long)
    r = upload(never)
    check(r.ok and r.chunks == DevLog.MAX_CHUNKS and r.remaining == #long - r.cursor.offset and r.remaining > 0,
        "upload: a longer log stops at the most parts of one upload and says what is left")
    local r2 = upload(r.cursor)
    text, gapless = joined()
    check(r2.ok and r2.remaining == 0 and text == long and gapless, "upload: ... and the next one goes on from there to the end")

    -- A part that does not get through: the place stays at the last part the server took.
    sent, fail_at = {}, 3
    r = upload(never)
    check(r.ok == false and r.chunks == 2 and r.cursor.offset == #sent[1].log + #sent[2].log, "upload: a part that fails leaves the place after the last one taken")
    fail_at = nil
    r2 = upload(r.cursor)
    text, gapless = joined()
    check(r2.ok and text == long:sub(1, r2.cursor.offset) and gapless, "upload: ... and the next upload repeats nothing")
    os.remove(path)
    package.loaded["rapidjson"], package.loaded["crossplay_net"] = nil, nil
end

check(DevLog.deviceName("PB635") == "koreader-pb635", "device name from model")
check(DevLog.deviceName("PocketBook Verta (PB635)") == "koreader-pocketbook-verta-pb635", "device name sanitised")
check(DevLog.deviceName(nil) == "koreader-reader", "device name fallback")

print(string.format("devlog: %d checks, %d failed", checks, failed))
os.exit(failed == 0 and 0 or 1)
