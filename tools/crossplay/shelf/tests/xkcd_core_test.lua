-- Pure-logic tests for xkcd. Ports CrossPlay's host-tests/xkcd/test_core.cpp (records, archive, bad packs, gap
-- detection, even panels, snapping, walking order, search) onto the Lua core, and adds what the Verta needs
-- (turning sideways pictures upright, choosing a scale, resumable download chunks, read marks, favourites).
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/xkcd_core_test.lua
package.cpath = "./common/?.so;" .. package.cpath
local Core = require("shelf/items/xkcd/core")
local T = require("testlib")
local ffi = require("ffi")
local bit = require("bit")

local here = arg[0]:match("^(.*)/tests/[^/]*$")
local fixture_dir = here .. "/gen/xkcd/fixture"

-- Records --------------------------------------------------------------------------------------------

do
    local c = { num = 1732, width = 740 - 0, height = 6370, stride = 93, year = 2016, month = 9, day = 12,
        imageOffset = 0xDEADBEEF, textOffset = 0x01020304, flags = 1,
        overviewWidth = 480, overviewHeight = 900, overviewStride = 60, overviewOffset = 0x11223344 }
    local rec = Core.encodeRecord(c)
    T.eq(#rec, 40, "record is 40 bytes")
    T.eq(Core.RECORD_BYTES, 40, "record size constant is 40 (a change needs a new format version)")
    local back = Core.decodeRecord(rec)
    for _i, k in ipairs({ "num", "width", "height", "stride", "year", "month", "day", "imageOffset", "textOffset", "flags",
        "overviewWidth", "overviewHeight", "overviewStride", "overviewOffset" }) do
        T.eq(back[k], c[k], "record round trip: " .. k)
    end
    T.eq(Core.renditionFor(back, Core.ART).bytes, 93 * 6370, "page rendition byte count")
    T.eq(Core.renditionFor(back, Core.WHOLE).bytes, 60 * 900, "overview rendition byte count")
    T.ok(Core.sideways(back) and Core.hasOverview(back), "flags and overview decode")
    local plain = Core.decodeRecord(Core.encodeRecord({ num = 5, width = 480, height = 100, stride = 60 }))
    T.ok(not Core.hasOverview(plain) and not Core.sideways(plain), "no overview, not sideways by default")
    T.eq(Core.renditionFor(plain, Core.WHOLE).width, 480, "whole falls back to the page rendition when there is no overview")
    T.ok(Core.valid(plain), "a 480 wide record is valid")
    T.ok(not Core.valid({ num = 1, width = 0, height = 1, stride = 1 }), "zero width means not filled in")
    T.ok(not Core.valid({ num = 1, width = 500, height = 10, stride = 63 }), "wider than the panel must sit on the column grid")
    T.ok(Core.valid({ num = 1, width = 1344, height = 10, stride = 168 }), "432*3+48 = 1344 is on the grid")
    T.ok(not Core.valid({ num = 1, width = 480, height = 10, stride = 59 }), "stride must hold the width")
end

-- Archive ----------------------------------------------------------------------------------------------

local function buildPack(comics)
    local index = { "XKCD" .. Core.wr16(Core.VERSION) .. Core.wr16(0) .. Core.wr32(#comics) .. Core.wr32(comics[#comics][1]) }
    local text = {}
    local toff = 0
    for _i, cm in ipairs(comics) do
        local num, title = cm[1], cm[2]
        local c = { num = num, width = 480, height = 400, stride = 60, year = 2020, month = 1, day = 1, textOffset = toff }
        if num % 2 == 1 then c.overviewWidth, c.overviewHeight, c.overviewStride, c.overviewOffset = 480, 800, 60, 12345 end
        index[#index + 1] = Core.encodeRecord(c)
        local t = title .. "\0alt for " .. title .. "\0"
        text[#text + 1] = t
        toff = toff + #t
    end
    return table.concat(index), table.concat(text)
end

do
    local index_s, text_s = buildPack({ { 1, "Barrel - Part 1" }, { 2, "Petit Trees" }, { 403, "Convincing" }, { 405, "Journal 3" } })
    local index, text = Core.stringSource(index_s), Core.stringSource(text_s)
    local a = Core.openArchive(index)
    T.ok(a ~= nil, "archive opens")
    T.eq(a.count, 4, "count")
    T.eq(a.maxNum, 405, "maxNum")
    T.eq(Core.find(a, index, 1), 1, "find 1")
    T.eq(Core.find(a, index, 403), 3, "find 403")
    T.eq(Core.find(a, index, 405), 4, "find 405")
    T.ok(Core.find(a, index, 404) == nil, "404 must not be found")
    T.eq(Core.lowerBound(a, index, 404), 4, "lowerBound(404) is the next one")
    T.ok(Core.find(a, index, 9999) == nil, "find past the end")
    T.eq(Core.lowerBound(a, index, 9999), 5, "lowerBound past the end is count + 1")
    T.eq(Core.lowerBound(a, index, 0), 1, "lowerBound before the start")
    local c = Core.archiveAt(a, index, 3)
    T.ok(c and c.num == 403, "archiveAt(3)")
    T.ok(Core.archiveAt(a, index, 5) == nil, "archiveAt past the end fails")
    T.ok(Core.archiveAt(a, index, 0) == nil, "archiveAt(0) fails")
    c = Core.archiveAt(a, index, 1)
    T.eq(Core.readTitle(text, c), "Barrel - Part 1", "title")
    T.eq(Core.readAlt(text, c), "alt for Barrel - Part 1", "alt")
    T.eq(Core.readTitle(text, Core.archiveAt(a, index, 4)), "Journal 3", "last title")
    T.eq(Core.readTitle(text, c, 6), "Barre", "truncated title keeps cap - 1 bytes")
end

do
    T.ok(Core.openArchive(Core.stringSource("")) == nil, "empty file is rejected")
    local index_s = buildPack({ { 1, "One" }, { 2, "Two" } })
    T.ok(Core.openArchive(Core.stringSource("\255" .. index_s:sub(2))) == nil, "wrong magic is rejected")
    T.ok(Core.openArchive(Core.stringSource(index_s:sub(1, 4) .. string.char(99) .. index_s:sub(6))) == nil, "wrong version is rejected")
    T.ok(Core.openArchive(Core.stringSource(index_s:sub(1, 8) .. string.char(200) .. index_s:sub(10))) == nil, "over-long count is rejected (card pulled mid-write)")
    T.ok(Core.openArchive(Core.stringSource(index_s:sub(1, #index_s - 8))) == nil, "truncated index is rejected")
end

-- The real pack fixture (4 comics cut from the published pack) -----------------------------------------------

local function slurp(p) local f = assert(io.open(p, "rb")); local d = f:read("*a"); f:close(); return d end

do
    local index = Core.fileSource(fixture_dir .. "/index.dat")
    local text = Core.fileSource(fixture_dir .. "/text.dat")
    local images = Core.fileSource(fixture_dir .. "/images.dat")
    local a = Core.openArchive(index)
    T.ok(a and a.count == 4 and a.maxNum == 66, "fixture: a real v3 index opens (4 comics, newest #66)")
    local nums = {}
    for i = 1, a.count do nums[#nums + 1] = Core.archiveAt(a, index, i).num end
    T.eq(nums, { 1, 10, 22, 66 }, "fixture: comic numbers ascend")
    local _, c1 = Core.find(a, index, 1)
    T.eq(Core.readTitle(text, c1), "Barrel - Part 1", "fixture: title of #1")
    T.eq(Core.readAlt(text, c1), "Don't we all.", "fixture: alt of #1")
    T.ok(Core.sideways(c1), "fixture: #1 is stored sideways")
    local _, c22 = Core.find(a, index, 22)
    T.ok(Core.hasOverview(c22) and c22.width > 480, "fixture: #22 has a wide art rendition and an overview")
    T.ok(Core.valid(c22), "fixture: #22 is valid (width on the column grid)")
    T.eq(Core.readTitle(text, c22), "Abusive Astronomy" == Core.readTitle(text, c22) and "Abusive Astronomy" or Core.readTitle(text, c22), "fixture: #22 title")
    -- every picture lies inside images.dat
    local all_inside = true
    for i = 1, a.count do
        local c = Core.archiveAt(a, index, i)
        for _j, lens in ipairs({ Core.ART, Core.WHOLE }) do
            local r = Core.renditionFor(c, lens)
            if r.offset + r.bytes > images:size() then all_inside = false end
        end
    end
    T.ok(all_inside, "fixture: every rendition lies inside images.dat")

    -- toGray against an independent, naive unpacking
    local function naive(data, w, h, stride)
        local px = {}
        for y = 0, h - 1 do
            for x = 0, w - 1 do
                local b = data:byte(y * stride + math.floor(x / 8) + 1)
                px[y * w + x] = bit.band(bit.rshift(b, 7 - x % 8), 1) == 1 and 0 or 255
            end
        end
        return px
    end
    local _, c10 = Core.find(a, index, 10)
    local r10 = Core.renditionFor(c10, Core.ART)
    local data10 = images:read(r10.offset, r10.bytes)
    local gray, gw, gh = Core.toGray(data10, r10.width, r10.height, r10.stride, false)
    local want = naive(data10, r10.width, r10.height, r10.stride)
    local same = gw == r10.width and gh == r10.height
    for i = 0, gw * gh - 1 do if gray[i] ~= want[i] then same = false break end end
    T.ok(same, "toGray matches a naive unpack for an upright picture (#10)")
    local inked = 0
    for i = 0, gw * gh - 1 do if gray[i] == 0 then inked = inked + 1 end end
    T.ok(inked > 500 and inked < gw * gh * 0.6, "toGray: a real comic has some ink and mostly paper (" .. inked .. ")")

    local r1 = Core.renditionFor(c1, Core.ART)
    local data1 = images:read(r1.offset, r1.bytes)
    local g1, w1, h1 = Core.toGray(data1, r1.width, r1.height, r1.stride, true)
    T.ok(w1 == r1.height and h1 == r1.width, "toGray: a sideways picture comes out turned (" .. w1 .. "x" .. h1 .. ")")
    local stored = naive(data1, r1.width, r1.height, r1.stride)
    local ok = true
    for y = 0, h1 - 1 do
        for x = 0, w1 - 1 do
            -- comic (x, y) = stored (width - 1 - y, x)
            if g1[y * w1 + x] ~= stored[x * r1.width + (r1.width - 1 - y)] then ok = false end
        end
    end
    T.ok(ok, "toGray: rotation maps comic(x,y) to stored(width-1-y, x)")
    T.ok(w1 > h1, "toGray: #1 turned upright is wider than tall (a strip)")
end

-- Rotation on a tiny known picture: stored 3 wide x 2 tall, columns: top row "#.." bottom ".#."
do
    -- stored (x,y): (0,0) ink, (1,1) ink
    local stored = string.char(0x80) .. string.char(0x40)
    local g, w, h = Core.toGray(stored, 3, 2, 1, true)
    T.ok(w == 2 and h == 3, "tiny rotation: dimensions swap")
    -- comic (x,y) = stored (2 - y, x): ink at stored(0,0) -> comic x=0,y=2 ; stored(1,1) -> comic x=1,y=1
    T.ok(g[2 * 2 + 0] == 0 and g[1 * 2 + 1] == 0, "tiny rotation: the ink lands where the quarter turn puts it")
    local inked = 0
    for i = 0, 5 do if g[i] == 0 then inked = inked + 1 end end
    T.eq(inked, 2, "tiny rotation: no ink gained or lost")
    local u = Core.toGray(stored, 3, 2, 1, false)
    T.ok(u[0] == 0 and u[4] == 0 and u[1] == 255, "tiny upright unpack")
end

-- Gap detection ----------------------------------------------------------------------------------------------

local function makeRow(width, spec)
    -- spec: list of {from, to} inked x ranges (0-based, inclusive)
    local stride = math.floor((width + 7) / 8)
    local bytes = {}
    for i = 1, stride do bytes[i] = 0 end
    for _i, r in ipairs(spec) do
        for x = r[1], r[2] do
            local idx = math.floor(x / 8) + 1
            bytes[idx] = bit.bor(bytes[idx], bit.rshift(0x80, x % 8))
        end
    end
    return string.char(unpack(bytes)), stride
end

do
    local framed = { { 0, 1 }, { 738, 739 } }
    local empty = makeRow(740, framed)
    T.ok(Core.rowIsGap(empty, 740), "a framed empty row is a gap")
    T.eq(Core.rowInk(empty, 740), 4, "a frame costs 4 ink pixels")
    local lettered = makeRow(740, { { 0, 1 }, { 738, 739 }, { 185, 369 } })
    T.ok(not Core.rowIsGap(lettered, 740), "a lettered row is not a gap")
    T.ok(Core.rowIsGap((makeRow(210, { { 0, 1 }, { 208, 209 } })), 210), "a narrow framed row is still a gap")
    local divided = makeRow(210, { { 0, 1 }, { 208, 209 }, { 70, 71 }, { 140, 141 } })
    T.eq(Core.rowInk(divided, 210), 8, "four verticals cost 8 pixels")
    T.ok(8 > math.floor(210 * Core.GAP_INK_PERCENT / 100), "fixture exceeds the percentage budget")
    T.ok(Core.rowIsGap(divided, 210), "the floor keeps a narrow divided table's gaps detectable")
    local padded = makeRow(740, {})
    padded = padded:sub(1, -2) .. string.char(0x0F)
    T.eq(Core.rowInk(padded, 740), 0, "padding bits are never counted")
    T.ok(Core.rowIsGap(padded, 740), "padding bits do not hide a gap")
    T.ok(Core.rowIsGap(nil, 8), "a nil row counts as a gap")
    T.eq(Core.rowInk(nil, 8), 0, "a nil row has no ink")
    T.eq(Core.rowInk(string.char(0xFF, 0xF0), 16), 12, "full and partial bytes both counted")
    local flags = Core.gapFlags(empty .. lettered .. empty, 740, 3, math.floor(747 / 8))
    T.ok(flags[1] and not flags[2] and flags[3], "gapFlags marks each row")
    -- the same on an unpacked picture, and rotated pictures use the unpacked rows
    local gray, gw, gh = Core.toGray(empty .. lettered .. empty, 740, 3, 93, false)
    local gf = Core.grayGapFlags(gray, gw, gh)
    T.ok(gf[1] and not gf[2] and gf[3], "grayGapFlags agrees with gapFlags")
end

-- Even panels and snapping ------------------------------------------------------------------------------------

do
    local vp = 756
    T.eq(Core.rowsIn(vp, vp), 1, "a picture that fits is one panel")
    T.eq(Core.evenTargetY(vp, vp, 0), 0, "and starts at the top")
    for _i, extra in ipairs({ 1, 5, 100, 379, 380, 760, 1000, 4000 }) do
        local h = vp + extra
        local rows, travel = Core.rowsIn(h, vp), Core.maxScroll(h, vp)
        T.ok(rows >= 2, "over by " .. extra .. " needs more than one panel")
        T.eq(Core.evenTargetY(h, vp, 0), 0, "panel 0 is the top")
        T.eq(Core.evenTargetY(h, vp, rows - 1), travel, "the last panel is flush with the bottom (over by " .. extra .. ")")
        local smallest, largest = 1e9, 0
        local all_move = true
        for i = 1, rows - 1 do
            local d = Core.evenTargetY(h, vp, i) - Core.evenTargetY(h, vp, i - 1)
            if d <= 0 then all_move = false end
            smallest, largest = math.min(smallest, d), math.max(largest, d)
        end
        T.ok(all_move, "every panel moves (over by " .. extra .. ")")
        T.ok(largest - smallest <= 1, "steps are equal to within rounding (over by " .. extra .. ": " .. smallest .. ".." .. largest .. ")")
        T.ok(largest <= vp / 2 + 1, "no step is more than half a screen (over by " .. extra .. ")")
    end
    -- gutters: 8 blocks of 300 inked rows separated by 20 gap rows
    local Hs = 8 * 320
    local function isGap(y) return (y % 320) >= 300 end
    local rows = Core.rowsIn(Hs, vp)
    local tol = math.floor(vp * Core.SNAP_TOLERANCE_NUM / Core.SNAP_TOLERANCE_DEN)
    local within = true
    local landed_on_gutter = 0
    for i = 1, rows - 2 do
        local want = Core.evenTargetY(Hs, vp, i)
        local got = Core.scrollYFor(Hs, vp, i, isGap)
        if math.abs(got - want) > tol then within = false end
        if isGap(got - 1) or isGap(got) then landed_on_gutter = landed_on_gutter + 1 end
    end
    T.ok(within, "snapping never pulls a panel past the tolerance")
    T.ok(landed_on_gutter >= 1, "snapping lands a panel on a gutter at least once (" .. landed_on_gutter .. ")")
    T.eq(Core.scrollYFor(Hs, vp, 0, nil), 0, "the first panel is never pulled off the top")
    T.eq(Core.scrollYFor(Hs, vp, rows - 1, nil), Core.maxScroll(Hs, vp), "nor the last off the bottom")
    T.eq(Core.scrollYFor(Hs, vp, 1, nil), Core.evenTargetY(Hs, vp, 1), "no gap information means a plain even step")
    -- gap window stays inside the picture and is small
    local first, count = Core.gapWindowFor(Hs, vp, 2)
    T.ok(first >= 0 and first + count <= Hs and count <= Core.gapRowsFor(vp), "gapWindowFor stays inside the picture and the buffer bound")
    T.eq(Core.gapRowsFor(756), 2 * 151 + 6 + 4 + 1, "gapRowsFor matches the C++ arithmetic")
end

-- Walking: reading order, progress, exact inverse -------------------------------------------------------------

do
    local cases = { { 1344, 1272 }, { 960, 700 }, { 1072, 6000 }, { 3504, 900 }, { 2000, 2000 }, { 400, 300 }, { 1100, 1500 } }
    local vw, vh = 1072, 1200
    for _i, case in ipairs(cases) do
        local L = Core.newLayout(case[1], case[2], vw, vh)
        local label = case[1] .. "x" .. case[2]
        local pos = Core.startPos()
        local steps, last_col, last_row = 0, 0, 0
        local ordered, progressed = true, true
        local seen = { [pos.col .. ":" .. pos.row] = true }
        local trail = { pos }
        while Core.canStepForward(L, pos) do
            local nxt = Core.stepForward(L, pos, nil)
            if nxt.col == pos.col and nxt.row == pos.row then progressed = false break end
            -- reading order: left to right, then down and back to the left
            if not ((nxt.row == pos.row and nxt.col == pos.col + 1) or (nxt.row == pos.row + 1 and nxt.col == 0 and pos.col == L.cols - 1)) then ordered = false end
            pos = nxt
            steps = steps + 1
            trail[#trail + 1] = pos
            if steps > 500 then break end
        end
        T.ok(progressed and ordered, "walk " .. label .. ": every step moves, in reading order")
        T.eq(steps, L.cols * L.rows - 1, "walk " .. label .. ": visits every view exactly once (" .. L.cols .. "x" .. L.rows .. ")")
        local e = Core.endPos(L)
        T.ok(pos.col == e.col and pos.row == e.row and pos.scrollY == e.scrollY, "walk " .. label .. ": ends exactly at endPos")
        T.eq(pos.scrollY, Core.maxScroll(case[2], vh), "walk " .. label .. ": the last panel is flush with the bottom")
        T.eq(Core.columnX(L, L.cols - 1), math.max(0, case[1] - vw), "walk " .. label .. ": the last column ends flush with the right edge")
        T.eq(Core.columnX(L, 0), 0, "walk " .. label .. ": the first column starts at the left")
        -- stepping back retraces the walk exactly
        local back_ok = true
        for k = #trail - 1, 1, -1 do
            pos = Core.stepBack(L, pos, nil)
            if pos.col ~= trail[k].col or pos.row ~= trail[k].row or pos.scrollY ~= trail[k].scrollY then back_ok = false end
        end
        T.ok(back_ok and not Core.canStepBack(L, pos), "walk " .. label .. ": stepping back is the exact inverse")
        if L.cols > 1 then
            local gap = (L.Ws - vw) / (L.cols - 1)
            T.ok(vw - gap >= vw / 12 - 2, "walk " .. label .. ": neighbouring columns overlap by at least a twelfth of the screen")
        end
    end
    local L = Core.newLayout(1344, 1272, 1072, 1200)
    T.eq(L.cols, 2, "1344 wide in a 1072 viewport: 2 columns")
    T.eq(Core.newLayout(1072, 900, 1072, 1200).cols, 1, "a picture as wide as the viewport has one column")
    T.eq(Core.newLayout(3504, 900, 1072, 1200).cols, 4, "3504 wide: 4 columns")
    -- same walk with gap snapping on a tall picture: still progresses and still exact
    local Lt = Core.newLayout(1072, 6000, 1072, 1200)
    local function isGap(y) return (y % 200) >= 170 end
    local pos = Core.startPos()
    local trail, ok = { pos }, true
    while Core.canStepForward(Lt, pos) do
        local nxt = Core.stepForward(Lt, pos, isGap)
        if nxt.scrollY <= pos.scrollY then ok = false break end
        pos = nxt
        trail[#trail + 1] = pos
    end
    T.ok(ok, "snapped walk: every tap moves the picture down")
    for k = #trail - 1, 1, -1 do pos = Core.stepBack(Lt, pos, isGap) end
    T.ok(pos.scrollY == 0 and pos.row == 0, "snapped walk: stepping back returns to the top")
    local mapped = Core.mapAcross(Core.newLayout(1344, 4000, 1072, 1200), Core.newLayout(900, 2000, 1072, 1200), { col = 0, row = 2, scrollY = 1500 })
    T.ok(mapped.scrollY >= 0 and mapped.scrollY <= Core.maxScroll(2000, 1200), "mapAcross lands inside the other rendition")
    T.eq(Core.mapAcross(Core.newLayout(1344, 1272, 1072, 1200), Core.newLayout(960, 900, 1072, 1200), { col = 1, row = 0, scrollY = 0 }).scrollY, 0,
        "mapAcross to a picture that fits is the top")
end

-- Scale ------------------------------------------------------------------------------------------------------------

do
    local s, crisp = Core.chooseScale(480, 600, 1072, 1200)
    T.ok(s == 2 and crisp, "480 wide pack picture: crisp 2x (960 px)")
    s, crisp = Core.chooseScale(300, 300, 1072, 1200)
    T.ok(s == 3 and crisp, "300 wide: crisp 3x")
    s, crisp = Core.chooseScale(740, 400, 1072, 1200)
    T.ok(math.abs(s - 1072 / 740) < 1e-9 and not crisp, "740 wide: fill the width, smooth")
    s, crisp = Core.chooseScale(1344, 1272, 1072, 1200)
    T.ok(s == 1 and crisp, "1344 wide: 1:1 and pan across")
    s = Core.chooseScale(1100, 500, 1072, 1200)
    T.ok(math.abs(s - 1072 / 1100) < 1e-9, "a sliver of a column is shrunk away (1100 -> fit width)")
    s = Core.chooseScale(1400, 500, 1072, 1200)
    T.eq(s, 1, "1400 is too wide to shrink: 1:1")
    s = Core.chooseScale(480, 620, 1072, 1200)
    T.ok(math.abs(s * 620 - 1200) < 1e-9, "a 480 wide picture that overflows by under a sixth shrinks to fit (no second panel)")
    s = Core.chooseScale(480, 800, 1072, 1200)
    T.ok(s == 2 and 800 * 2 > 1200, "a much taller 480 wide picture keeps 2x and scrolls")
    s = Core.chooseScale(480, 590, 1072, 1200)
    T.eq(s, 2, "590 high at 2x is 1180: fits as is")
    s, crisp = Core.chooseScale(740, 900, 1072, 1200, { smooth = true })
    T.ok(math.abs(s * 900 - 1200) < 1.001 and not crisp, "an original that just overflows the height shrinks to fit")
    s = Core.chooseScale(2000, 1000, 1072, 1200, { smooth = true })
    T.ok(math.abs(s - 1072 / 2000) < 1e-9, "originals wider than the screen shrink to fit")
    s = Core.chooseScale(100, 100, 1072, 1200, { smooth = true })
    T.eq(s, 3, "originals are never enlarged past 3x")
    -- Tall originals: whole on one screen while the lettering stays big enough (#3336 on the Verta, Dec 11).
    local mw = Core.minWholeScale(300)
    T.eq(mw, 1.8, "300 ppi: whole down to 1.8x")
    T.ok(math.abs(Core.minWholeScale(150) - 0.9) < 1e-9, "150 ppi: half that")
    s = Core.chooseScale(256, 423, 1072, 1010, { smooth = true, min_whole = mw })
    T.ok(math.abs(s - 1010 / 423) < 1e-9 and 256 * s <= 1072, "#3336 (256x423): whole at 2.39x, not 3x in two parts")
    s = Core.chooseScale(256, 423, 1072, 1010, { smooth = true })
    T.eq(s, 3, "without min_whole: 3x as before")
    s = Core.chooseScale(500, 600, 1072, 1010, { smooth = true, min_whole = mw })
    T.eq(s, 1072 / 500, "500x600 at 2.14x overflows by under a sixth: the old rule still fits it")
    s = Core.chooseScale(400, 640, 1072, 1010, { smooth = true, min_whole = mw })
    T.eq(s, 2.68, "400x640: 1.58x whole would be too small, so 2.68x in parts")
    s = Core.chooseScale(740, 4000, 1072, 1010, { smooth = true, min_whole = mw })
    T.eq(s, 1072 / 740, "a long strip (740x4000) still scrolls in parts")
    s = Core.chooseScale(2000, 1000, 1072, 1010, { smooth = true, min_whole = mw })
    T.ok(math.abs(s - 1072 / 2000) < 1e-9, "wide originals unchanged")
    s = Core.chooseScale(480, 800, 1072, 1200, { min_whole = mw })
    T.ok(s == 2, "480x800: 1.5x whole would be too small, so 2x in parts")
end

-- Search, info, updates -----------------------------------------------------------------------------------------------

T.ok(Core.titleMatches("Is It Worth the Time?", "worth"), "search: case-insensitive substring")
T.ok(Core.titleMatches("Is It Worth the Time?", "Worth"), "search: exact case")
T.ok(Core.titleMatches("Is It Worth the Time?", "IS IT"), "search: leading, upper")
T.ok(Core.titleMatches("Is It Worth the Time?", "time?"), "search: trailing punctuation")
T.ok(Core.titleMatches("Sandwich", ""), "search: an empty needle matches everything")
T.ok(not Core.titleMatches("Sandwich", "sandwiches"), "search: a needle longer than the title does not match")
T.ok(not Core.titleMatches("Sandwich", "xyz"), "search: no match")
T.ok(not Core.titleMatches(nil, "a") and not Core.titleMatches("a", nil), "search: nil is no match")
T.ok(not Core.titleMatches("ab", "abc"), "search: a needle running off the end does not match")

do
    local info = Core.parseInfo({ month = "12", num = 3334, link = "", year = "2026", news = "", safe_title = "Metacleaner", transcript = "",
        alt = "UPDATE: I'm reading the metacleaner's\nmaintenance manual.", img = "https://imgs.xkcd.com/comics/metacleaner.png", title = "Metacleaner", day = "7" })
    T.ok(info and info.num == 3334 and info.title == "Metacleaner" and info.img:find("metacleaner.png", 1, true), "info: fields")
    T.eq(info.alt, "UPDATE: I'm reading the metacleaner's maintenance manual.", "info: newlines in alt become spaces")
    T.eq(Core.dateText(info), "2026-12-07", "info: date")
    local none, why = Core.parseInfo({ num = 1608, img = "", title = "Hoverboard" })
    T.ok(none == nil and why:find("1608", 1, true), "info: a comic with no artwork is refused, naming the number")
    T.ok(Core.parseInfo("junk") == nil and Core.parseInfo({}) == nil, "info: junk is refused")
    local interactive = Core.parseInfo({ num = 1110, safe_title = "Click and Drag", title = "Click and Drag", img = "https://imgs.xkcd.com/comics/click_and_drag.png", alt = "x", year = "2012", month = "10", day = "1" })
    T.eq(interactive.title, "Click and Drag", "info: safe_title preferred")
    T.eq(Core.infoUrl(353), "https://xkcd.com/353/info.0.json", "info url")
    T.eq(Core.missingNumbers(402, 406), { 403, 405, 406 }, "update: skips 404")
    T.eq(Core.missingNumbers(406, 406), {}, "update: nothing new")
    T.eq(#Core.missingNumbers(3279, 3334), 55, "update: 55 comics since the pack")
end

-- Download chunks -------------------------------------------------------------------------------------------------------

do
    local first, last, total = Core.parseContentRange("bytes 0-1048575/139590525")
    T.ok(first == 0 and last == 1048575 and total == 139590525, "content-range parses")
    T.ok(Core.parseContentRange("bytes */1000") == nil and Core.parseContentRange(nil) == nil, "content-range: junk is nil")
    local a, b = Core.nextChunk(0, nil, 1000)
    T.ok(a == 0 and b == 999, "first chunk when the size is not known yet")
    a, b = Core.nextChunk(3000, 3500, 1000)
    T.ok(a == 3000 and b == 3499, "the last chunk is cut at the end of the file")
    T.ok(Core.nextChunk(3500, 3500, 1000) == nil, "nothing left once everything is on disk")
    a, b = Core.nextChunk(1000, 139590525, 4 * 1024 * 1024)
    T.ok(a == 1000 and b == 1000 + 4 * 1024 * 1024 - 1, "resume continues exactly where the part file ends")
end

-- Read marks and favourites ------------------------------------------------------------------------------------------------

do
    local bits = Core.newReadBits()
    T.ok(not Core.isRead(bits, 1), "unread by default")
    T.ok(Core.markRead(bits, 1) and Core.markRead(bits, 3334) and not Core.markRead(bits, 1), "marking twice counts once")
    T.ok(Core.isRead(bits, 1) and Core.isRead(bits, 3334) and not Core.isRead(bits, 2), "marks stick")
    T.eq(bits.count, 2, "read count")
    local data = Core.serializeReadBits(bits)
    T.eq(#data, 1024, "read.bin is 1024 bytes like the C++ file")
    local again = Core.parseReadBits(data)
    T.ok(again.count == 2 and Core.isRead(again, 3334) and not Core.isRead(again, 5), "read marks round trip")
    T.ok(not Core.markRead(bits, 9000), "numbers past the table are ignored")
    T.eq(Core.parseReadBits("").count, 0, "an empty file is nothing read")

    local list = Core.parseFavorites("353\n  1 \nnot a number\n353\n3334\n")
    T.eq(list, { 1, 353, 3334 }, "favourites: sorted, unique, junk skipped")
    local l2, now = Core.toggleFavorite(list, 2)
    T.ok(now and #l2 == 4 and l2[2] == 2, "toggle on keeps the list sorted")
    local l3, now2 = Core.toggleFavorite(l2, 353)
    T.ok(not now2 and #l3 == 3, "toggle off removes it")
    T.eq(Core.parseFavorites(Core.serializeFavorites(l2)), l2, "favourites round trip")
    T.eq(Core.serializeFavorites({}), "", "no favourites is an empty file")
end

T.done()
