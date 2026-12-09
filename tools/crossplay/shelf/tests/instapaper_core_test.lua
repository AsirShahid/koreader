-- Pure-logic tests for Instapaper (index format, merge, pager, wrapping, verdict). Ported from
-- crosspoint-reader/host-tests/instapaper/test_index.cpp. Run with:
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/instapaper_core_test.lua
local Core = require("shelf/items/instapaper/core")
local T = require("testlib")

local function make(id, title, saved_at)
    return { id = id, hash = "HASH", sha = "0123456789abcdef", title = title, domain = "example.com",
        saved_at = saved_at or 1000, words = 900, minutes = 4, progress = 0, progress_at = 0,
        renderable = true, progress_dirty = false, archive_pending = false }
end
local function near(a, b) return math.abs(a - b) < 0.001 end

-- The format -------------------------------------------------------------------
do
    local written = { make(101, "The first article"), make(102, "Another", 2000) }
    written[1].progress = 0.375
    written[1].progress_at = 1756100000
    written[1].progress_dirty = true
    written[2].renderable = false
    written[2].archive_pending = true
    local read = Core.parseIndex(Core.serializeIndex(written))
    T.eq(#read, 2, "round trip keeps both rows")
    T.eq(read[1].id, 101, "id")
    T.eq(read[1].title, "The first article", "title")
    T.eq(read[1].domain, "example.com", "domain")
    T.ok(read[1].words == 900 and read[1].minutes == 4, "words and minutes")
    T.eq(read[1].progress_at, 1756100000, "progress stamp")
    T.ok(near(read[1].progress, 0.375), "progress")
    T.ok(read[1].progress_dirty and not read[1].archive_pending and read[1].renderable, "flags of row 1")
    T.ok(not read[2].renderable and read[2].archive_pending and not read[2].progress_dirty, "flags of row 2")
end

do
    T.eq(Core.parseIndex(""), nil, "empty text is not an index")
    T.eq(Core.parseIndex("something else\t1\n"), nil, "wrong magic is refused")
    T.eq(Core.parseIndex("instapaper\t99\n"), nil, "a future version is refused")
    local ok = Core.parseIndex("instapaper\t1\n")
    T.ok(ok ~= nil and #ok == 0, "header only is an empty queue")
end

do
    -- A torn row (a power cut) is skipped or tolerated, never fatal.
    local good = Core.serializeIndex({ make(101, "Good"), make(103, "Also good") })
    local lines = {}
    for l in good:gmatch("[^\n]+") do lines[#lines + 1] = l end
    local torn = table.concat({ lines[1], lines[2], "102\tHASH\t0123", lines[3] }, "\n") .. "\n"
    local out = Core.parseIndex(torn)
    T.eq(#out, 3, "a torn row does not cost the queue")
    T.eq(out[3].title, "Also good", "rows after a torn row survive")
    T.ok(out[2].id == 102 and out[2].title == "", "torn row keeps its id and has no title")
    local idless = Core.parseIndex("instapaper\t1\n\tHASH\tx\n104\tH\ts\t1\t1\t1\t0\t0\t1\tex.com\tTitle\n")
    T.ok(#idless == 1 and idless[1].id == 104, "a row with no id is dropped")
end

do
    local a = make(103, "Tabbed\ttitle\nwith breaks")
    a.domain = "ex\tample"
    local read = Core.parseIndex(Core.serializeIndex({ a }))
    T.eq(#read, 1, "tabs do not add rows")
    T.eq(read[1].title, "Tabbed title with breaks", "tabs and breaks collapse in the title")
    T.eq(read[1].domain, "ex ample", "tabs collapse in the domain")
    T.eq(Core.articleFileName(1234), "a1234.txt", "article file name")
end

do
    local odd = "instapaper\t1\n101\th\ts\t1\t1\t1\tnan\t0\t1\td\tt\n102\th\ts\t1\t1\t1\t7.5\t0\t1\td\tt\n103\th\ts\t1\t1\t1\t-3\t0\t1\td\tt\n"
    local out = Core.parseIndex(odd)
    T.eq(#out, 3, "odd progress rows parse")
    T.ok(out[1].progress == 0 and out[2].progress == 1 and out[3].progress == 0, "progress is clamped to 0..1")
end

do
    local a = make(101, "A headline the reader would recognise")
    a.hash = string.rep("a", 80)
    a.sha = "abc/../def"
    a.progress = 1e30
    local text = Core.serializeIndex({ a })
    T.ok(not text:find("..", 1, true) and not text:find("/", 1, true), "tokens carry no path characters")
    T.ok(text:find("\t1.0000\t", 1, true) ~= nil and not text:find("e+", 1, true), "a huge progress is written as 1.0000")
    local read = Core.parseIndex(text)
    T.eq(#read[1].hash, Core.TOKEN_LIMIT, "hash is cut to 32")
    T.eq(read[1].hash, string.rep("a", 32), "hash content")
    T.eq(read[1].sha, "abcdef", "sha loses its punctuation")
    T.eq(Core.serializeIndex(read), text, "serialize, parse, serialize is a fixed point")
    T.eq(Core.sanitizeToken("../../etc/passwd"), "etcpasswd", "path traversal is stripped")
end

do
    local long = string.rep("x", 400)
    local a = make(101, long)
    a.domain = string.rep("d", 300)
    a.hash = string.rep("h", 200)
    local read = Core.parseIndex(Core.serializeIndex({ a }))
    T.eq(read[1].title, long, "a long title survives whole")
    T.eq(read[1].domain, string.rep("d", 300), "a long domain survives whole")
    T.eq(#read[1].hash, Core.TOKEN_LIMIT, "a long hash is bounded")
end

-- The merge --------------------------------------------------------------------
do
    local loc = { make(101, "Known"), make(102, "Also known") }
    local changed = make(101, "Known, retitled")
    changed.sha = "ffffffffffffffff"
    local plan = Core.mergeSummary(loc, { make(103, "Brand new", 3000), changed }, {}, {}, { 101, 102 })
    T.eq(#loc, 3, "merge adds the new article")
    T.ok(Core.holds(plan.download, 103), "new article is downloaded")
    T.ok(Core.holds(plan.download, 101), "article with new words is downloaded")
    T.ok(not Core.holds(plan.download, 102), "untouched article is not downloaded")
    T.eq(Core.find(loc, 101).title, "Known, retitled", "retitle applied")
end

do
    local loc = { make(101, "Known") }
    local same = make(101, "Known")
    same.hash = "MOVED"
    local plan = Core.mergeSummary(loc, { same }, {}, {}, { 101 })
    T.eq(#plan.download, 0, "a metadata-only change downloads nothing")
    T.eq(Core.find(loc, 101).hash, "MOVED", "but the new hash is kept")
end

do
    local loc = { make(101, "Known") }
    local plan = Core.mergeSummary(loc, {}, {}, {}, {})
    T.ok(Core.holds(plan.download, 101), "a row with no file on the card is downloaded")
end

do
    local loc = { make(101, "On the card"), make(102, "Row without a file") }
    local have = Core.composeHave(loc, { 101 })
    T.ok(#have == 1 and have[1].id == 101, "have leaves out a row with no text")
    loc[1].progress, loc[1].progress_at, loc[1].progress_dirty = 0.5, 4242, true
    have = Core.composeHave(loc, { 101 })
    T.ok(have[1].progress_at == 4242 and have[1].progress > 0.4, "have carries the whole row")
end

do
    local loc = { make(101, "On the card"), make(102, "Row without a file") }
    for _i, a in ipairs(loc) do a.progress, a.progress_at, a.progress_dirty = 0.5, 4242, true end
    Core.mergeSummary(loc, {}, {}, {}, { 101 })
    T.ok(not Core.find(loc, 101).progress_dirty, "a claimed row's progress flag clears")
    T.ok(Core.find(loc, 102).progress_dirty, "an unclaimed row keeps its progress flag")
end

do
    local loc = { make(101, "Read here"), make(102, "Read on the phone") }
    loc[1].progress, loc[1].progress_at, loc[1].progress_dirty = 0.60, 2000, true
    loc[2].progress, loc[2].progress_at = 0.10, 1000
    local ours = make(101, "Read here")
    ours.progress, ours.progress_at = 0.20, 1500
    local theirs = make(102, "Read on the phone")
    theirs.progress, theirs.progress_at = 0.80, 5000
    Core.mergeSummary(loc, { ours, theirs }, {}, {}, { 101, 102 })
    T.ok(near(Core.find(loc, 101).progress, 0.6) and Core.find(loc, 101).progress_at == 2000, "our newer reading stands")
    T.ok(near(Core.find(loc, 102).progress, 0.8) and Core.find(loc, 102).progress_at == 5000, "the phone's newer reading wins")
    T.ok(not Core.find(loc, 101).progress_dirty, "nothing stays dirty after a sync")
end

do
    local loc = { make(101, "Archived here"), make(102, "Gone elsewhere"), make(103, "Still here") }
    loc[1].archive_pending = true
    local plan = Core.mergeSummary(loc, {}, { 102 }, { 101 }, { 101, 102, 103 })
    T.ok(#loc == 1 and loc[1].id == 103, "archived and deleted rows leave the queue")
    T.ok(Core.holds(plan.drop, 101) and Core.holds(plan.drop, 102) and not Core.holds(plan.drop, 103), "their files are dropped")
    T.ok(not Core.holds(plan.download, 101) and not Core.holds(plan.download, 102), "a dropped article is never downloaded")
end

do
    local loc = { make(101, "Archived here") }
    loc[1].archive_pending = true
    Core.mergeSummary(loc, { make(101, "Archived here") }, {}, {}, { 101 })
    T.ok(#loc == 1 and loc[1].archive_pending, "an unconfirmed archive stays pending")
end

do
    local loc, present = {}, {}
    for i = 0, Core.MAX_ARTICLES + 4 do
        loc[#loc + 1] = make(500 + i, "Article", 1000 + i)
        present[#present + 1] = 500 + i
    end
    local plan = Core.mergeSummary(loc, {}, {}, {}, present)
    T.eq(#loc, Core.MAX_ARTICLES, "the queue is capped at 120")
    T.eq(#plan.drop, 5, "five oldest are dropped")
    T.ok(loc[1].saved_at > loc[#loc].saved_at, "newest first")
    T.ok(Core.holds(plan.drop, 500), "the oldest is the one trimmed")
end

do
    local loc = { make(101, "Shown"), make(102, "Hidden") }
    loc[2].archive_pending = true
    local rows = Core.visible(loc)
    T.ok(#rows == 1 and rows[1].id == 101, "visible hides pending archives")
    local sorted = { make(1, "old", 10), make(2, "new", 30), make(3, "mid", 20), make(4, "tie", 20) }
    Core.sortForQueue(sorted)
    T.eq(sorted[1].id, 2, "newest saved is first")
    T.ok(sorted[2].id == 4 and sorted[3].id == 3, "ties break by newer id")
end

-- The pager --------------------------------------------------------------------
do
    local p, c = Core.pagesFor(0, 17, 36)
    T.ok(c == 3 and p == 1, "36 lines at 17 a page: 3 pages, page 1")
    T.eq((Core.pagesFor(17, 17, 36)), 2, "second page")
    T.eq(Core.maxTopLine(17, 36), 19, "max top line is 19")
    p, c = Core.pagesFor(19, 17, 36)
    T.ok(p == 3 and c == 3, "clamped last page reads 3 / 3")
    p, c = Core.pagesFor(0, 17, 10)
    T.ok(p == 1 and c == 1, "short article is one page")
    p, c = Core.pagesFor(0, 17, 17)
    T.ok(p == 1 and c == 1, "exactly one page")
    p, c = Core.pagesFor(0, 0, 0)
    T.ok(p == 1 and c == 1, "no layout yet: 1 / 1")
    p, c = Core.pagesFor(5, 17, 0)
    T.eq(c, 1, "no lines: one page")
    p, c = Core.pagesFor(0, 0, 40)
    T.eq(c, 1, "no visible lines: one page")
end

do
    local top = Core.turnedTopLine(0, 17, 36, 1)
    T.eq(top, 17, "forward one page")
    top = Core.turnedTopLine(top, 17, 36, 1)
    T.eq(top, 19, "forward clamps at the last page")
    top = Core.turnedTopLine(top, 17, 36, 1)
    T.eq(top, 19, "forward at the end stays")
    top = Core.turnedTopLine(top, 17, 36, -1)
    T.eq(top, 2, "back from the clamped page")
    top = Core.turnedTopLine(top, 17, 36, -1)
    T.eq(top, 0, "back to the top")
    T.eq(Core.turnedTopLine(0, 17, 36, -1), 0, "back at the top stays")
end

do
    T.eq(Core.progressFor(19, 17, 36), 1, "reaching the end is 1.0")
    T.eq(Core.progressFor(0, 17, 10), 1, "a one-page article is read at once")
    local middle = Core.progressFor(17, 17, 36)
    T.ok(middle > 0.46 and middle < 0.48, "middle page is about 47%")
    T.eq(Core.progressFor(0, 17, 36), 0, "the top is 0")
    T.eq(Core.topLineFor(1.0, 17, 36), 19, "a finished article resumes on its last page")
    T.eq(Core.topLineFor(0, 17, 36), 0, "no progress starts at the top")
    T.eq(Core.topLineFor(Core.progressFor(17, 17, 36), 17, 36), 17, "position round-trips")
    T.eq(Core.topLineFor(2.0, 17, 36), 19, "progress above 1 is clamped")
    T.eq(Core.topLineFor(1.0, 17, 10), 0, "short article resumes at the top")
end

-- Rows and verdicts ---------------------------------------------------------------
do
    local a = make(1, "")
    T.eq(Core.rowTitle(a), "example.com", "untitled shows its domain")
    a.title = "Hello"
    T.eq(Core.rowSubtitle(a), "4 min, example.com", "row subtitle")
    T.eq(Core.rowValue(a), "", "unread has no value")
    a.progress = 0.374
    T.eq(Core.rowValue(a), "37%", "37 percent")
    a.progress = 0.995
    T.eq(Core.rowValue(a), "DONE", "done")
    local t, b = Core.verdict{ archived = 0, positions = 0, downloaded = 3 }
    T.ok(t == "Synced" and b == "3 new or updated.", "plain verdict")
    t, b = Core.verdict{ archived = 2, positions = 1, downloaded = 0, withheld = 5, failed = 1, download_failures = 2 }
    T.eq(t, "Synced, mostly", "a gap makes it mostly")
    T.eq(b, "Sent up: 2 archived, 1 reading position. 0 new or updated. 5 more next sync. 1 Instapaper could not prepare. 2 did not arrive; sync again.", "full verdict")
    t, b = Core.verdict{ archived = 1, positions = 0, downloaded = 1 }
    T.eq(b, "Sent up: 1 archived. 1 new or updated.", "archive only verdict")
end

-- Wrapping -----------------------------------------------------------------------
do
    local function measure(s) return #s * 10 end   -- 10 px a character, fixed
    local lines = Core.wrap("one two three four five six", 100, measure)
    T.eq(#lines, 3, "wraps greedily")
    T.eq(lines[1], "one two", "line 1")
    T.eq(lines[2], "three four", "line 2")
    for _i, l in ipairs(lines) do T.ok(#l * 10 <= 100, "line fits: " .. l) end
    lines = Core.wrap("para one\n\npara two", 200, measure)
    T.ok(#lines == 3 and lines[2] == "", "a blank line stays a blank line")
    lines = Core.wrap("abcdefghijklmnopqrstuvwxyz ok", 100, measure)
    T.ok(#lines >= 3 and lines[1] == "abcdefghij", "a very long word breaks between characters")
    T.eq(lines[#lines], "uvwxyz ok", "the broken word's tail shares its line with the next word")
    T.eq(#Core.wrap("", 100, measure), 0, "empty text has no lines")
    lines = Core.wrap("caf\195\169 \226\130\172uro", 100, measure)
    T.ok(#lines >= 1, "utf-8 text wraps")
end

T.done()
