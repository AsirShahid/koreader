-- Pure-logic tests for Notes: the C++ host-tests/notes vectors, plus names, library, layout.
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/notes_core_test.lua
local Core = require("shelf/items/notes/core")
local T = require("testlib")

local function lineOf(doc, i) return Core.parse(doc)[i] end
local function differing(a, b)
    if #a ~= #b then return -1 end
    local n = 0
    for i = 1, #a do if a:byte(i) ~= b:byte(i) then n = n + 1 end end
    return n
end

-- testWhatIsATask ------------------------------------------------------------------------------
do
    local doc = table.concat({
        "Shopping", "- [ ] Milk", "- [x] Eggs", "- [X] Bread", "  - [ ] Indented is still a task",
        "* [ ] Star bullet", "+ [ ] Plus bullet", "- [] No space is prose", "-[ ] No bullet space is prose",
        "- [ ]", "- [x]tra credit is prose", "Just a sentence with - [ ] inside it", "" }, "\n")
    local L = Core.parse(doc)
    T.ok(not L[1].is_task, "title line is prose")
    T.ok(L[2].is_task and not L[2].checked, "unticked task")
    T.ok(L[3].is_task and L[3].checked, "ticked task")
    T.ok(L[4].is_task and L[4].checked, "capital X ticks")
    T.ok(L[5].is_task and not L[5].checked, "indented task")
    T.ok(L[6].is_task, "star bullet")
    T.ok(L[7].is_task, "plus bullet")
    T.ok(not L[8].is_task, "'- [] ' is prose")
    T.ok(not L[9].is_task, "'-[ ] ' is prose")
    T.ok(L[10].is_task, "a box and nothing else is an empty task")
    T.eq(Core.textOf(doc, L[10]), "", "empty task has no text")
    T.ok(not L[11].is_task, "'- [x]tra' is prose")
    T.ok(not L[12].is_task, "a box mid-sentence is not a task")
    T.eq(Core.textOf(doc, L[2]), "Milk", "text of a task")
    T.eq(Core.textOf(doc, L[5]), "Indented is still a task", "text of an indented task")
    local c = Core.counts(L)
    T.eq(c.total, 12, "every non-empty line counts")
    T.eq(c.done, 2, "two ticked")
    T.eq(Core.counts(Core.parse("a\n\nb\n")).total, 2, "blank and trailing lines are not items")
    T.eq(Core.counts(Core.parse("")).total, 0, "empty document has no items")
end

-- testATickIsOneByte ---------------------------------------------------------------------------
do
    local original = table.concat({
        "# Packing", "", "Ferry leaves at 07:40 -- do not forget the tickets [in the drawer].",
        "- [ ] Passport", "- [x] Charger", "\tTabbed prose with trailing spaces   ", "- [ ] Toothbrush", "" }, "\n")
    local doc = original
    local L = Core.parse(doc)
    for _i, line in ipairs(L) do
        if line.is_task then
            local before = doc
            local was = line.checked
            doc = Core.toggle(doc, line)
            T.ok(doc ~= nil, "toggle works on a task")
            T.ok(line.checked ~= was, "line state flips")
            T.eq(differing(before, doc), 1, "a tick changes exactly one byte")
        end
    end
    for _i, line in ipairs(L) do
        if line.is_task then doc = Core.toggle(doc, line) end
    end
    T.ok(doc == original, "ticking everything twice restores the file exactly")
    local untouched = doc
    local prose = Core.parse(doc)[3]
    T.ok(Core.toggle(doc, prose) == nil, "prose cannot be ticked")
    T.ok(doc == untouched, "failed toggle changes nothing")
end

-- testCoercing ---------------------------------------------------------------------------------
do
    local d, ch = Core.coerceToList("Milk\nEggs\nBread flour\n")
    T.ok(ch and d == "- [ ] Milk\n- [ ] Eggs\n- [ ] Bread flour\n", "plain lines become a list")
    T.eq(Core.counts(Core.parse(d)).total, 3, "every coerced line is tickable")
    d, ch = Core.coerceToList("- [x] Milk\n- [ ] Eggs\n")
    T.ok(not ch and d == "- [x] Milk\n- [ ] Eggs\n", "a list is left byte for byte alone")
    d, ch = Core.coerceToList("- [x] Milk\nLemons\n")
    T.ok(ch and d == "- [x] Milk\n- [ ] Lemons\n", "mixed document")
    d, ch = Core.coerceToList("Milk\n\nEggs\n")
    T.ok(ch and d == "- [ ] Milk\n\n- [ ] Eggs\n", "blank line stays blank")
    d, ch = Core.coerceToList("Milk\r\nEggs\r\n")
    T.ok(ch and d == "- [ ] Milk\r\n- [ ] Eggs\r\n", "CRLF survives coercion")
    d, ch = Core.coerceToList("- [] milk\n- [x]tra\n")
    T.ok(ch and Core.counts(Core.parse(d)).marked == 2, "near misses are coerced")
    d, ch = Core.coerceToList("")
    T.ok(not ch and d == "", "empty stays empty")
end

-- testKind -------------------------------------------------------------------------------------
do
    T.eq(Core.kindOf(Core.parse("- [ ] Milk\nEggs\n")), "list", "one tick box makes a list")
    T.eq(Core.kindOf(Core.parse("Flour 500g\nWater 375g\n")), "page", "words only is a page")
    T.eq(Core.kindOf(Core.parse("Notes about the flat\n- [x] Ask about the boiler\n")), "list", "any box wins")
    T.eq(Core.kindOf(Core.parse("")), "list", "empty defaults to list")
    T.eq(Core.kindOf(Core.parse(""), "page"), "page", "empty takes the chosen kind")
    T.eq(Core.kindOf(Core.parse("\n\n"), "page"), "page", "blank lines are still empty")
    local page = Core.counts(Core.parse("Flour\nWater\n"))
    T.ok(page.total == 2 and page.marked == 0, "a page has lines but no marked lines")
    local list = Core.counts(Core.parse("- [x] Milk\n- [ ] Eggs\n"))
    T.ok(list.marked == 2 and list.done == 1, "list tally")
end

-- testSwitchingKind ----------------------------------------------------------------------------
do
    local d = Core.coerceToList("Milk\nEggs\n")
    T.eq(Core.kindOf(Core.parse(d)), "list", "now a list")
    local s, ch = Core.stripMarkers(d)
    T.ok(ch and s == "Milk\nEggs\n", "stripping restores the words")
    T.eq(Core.kindOf(Core.parse(s)), "page", "now a page")
    s, ch = Core.stripMarkers("- [x] Milk\n- [ ] Eggs\n")
    T.ok(ch and s == "Milk\nEggs\n", "ticks are lost on the way to a note")
    s, ch = Core.stripMarkers("Milk\r\nEggs\r\n")
    T.ok(not ch and s == "Milk\r\nEggs\r\n", "nothing to strip is not a change")
end

-- testClearing ---------------------------------------------------------------------------------
do
    local d, removed = Core.clearChecked("Shopping\n- [x] Milk\n- [ ] Bread flour\n- [x] Eggs\nRemember the deposit\n")
    T.eq(#removed, 2, "two removed")
    T.eq(removed[1], "Milk", "first removed")
    T.eq(removed[2], "Eggs", "second removed")
    T.ok(d == "Shopping\n- [ ] Bread flour\nRemember the deposit\n", "cleared document")
    d = Core.clearChecked("- [x] done\nnot a task\n")
    T.ok(d == "not a task\n", "prose is never removed")
    local same
    same, removed = Core.clearChecked("- [ ] a\r\nplain\r\n")
    T.ok(#removed == 0 and same == "- [ ] a\r\nplain\r\n", "nothing ticked is a no-op")
    d = Core.clearChecked("- [x] gone\r\n- [ ] stays\r\n")
    T.ok(d == "- [ ] stays\r\n", "CRLF survives a clear")
end

-- testDrawnLines -------------------------------------------------------------------------------
do
    local doc = "- [ ] milk\n\n- [x] \n   \n- [x] eggs\nbread\n"
    local L = Core.parse(doc)
    local drawn = Core.drawnLines(doc, L)
    T.eq(#drawn, 3, "three drawn lines")
    T.eq(Core.textOf(doc, L[drawn[1]]), "milk", "first drawn")
    T.eq(Core.textOf(doc, L[drawn[2]]), "eggs", "second drawn")
    T.ok(L[drawn[2]].checked, "eggs ticked")
    T.eq(Core.textOf(doc, L[drawn[3]]), "bread", "third drawn")
    T.eq(#Core.drawnLines("", Core.parse("")), 0, "empty draws nothing")
end

-- Rows, toggling by row, appending ---------------------------------------------------------------
do
    local doc = "- [ ] milk\n\n- [ ] eggs\nbread\n"
    local L = Core.parse(doc)
    local rows = Core.rows(doc, L)
    T.eq(#rows, 3, "three rows")
    local d = Core.toggleRow(doc, L, rows[2])
    T.ok(d == "- [ ] milk\n\n- [x] eggs\nbread\n", "toggle by row ticks the right line past a blank")
    d = Core.toggleRow(doc, Core.parse(doc), rows[3])
    T.ok(d == "- [ ] milk\n\n- [ ] eggs\n- [x] bread\n", "ticking a line with no marker writes one")
    T.ok(Core.appendLine("- [ ] a\n", "b", "list") == "- [ ] a\n- [ ] b\n", "append to a list")
    T.ok(Core.appendLine("a", "b", "page") == "a\nb\n", "append to a page adds the missing newline")
    T.ok(Core.appendLine("", "first", "list") == "- [ ] first\n", "append to an empty list")
end

-- Editing as words -----------------------------------------------------------------------------
do
    local doc = "- [x] Milk\n- [ ] Eggs\n- [x] Bread\n"
    local L = Core.parse(doc)
    T.eq(Core.editText(doc, L, "list"), "Milk\nEggs\nBread", "a list is edited without its boxes")
    T.ok(Core.docFromEdit(doc, L, "Milk\nEggs\nBread\n", "list") == doc, "unchanged text keeps every tick")
    T.ok(Core.docFromEdit(doc, L, "Bread\nMilk\nEggs", "list") == "- [x] Bread\n- [x] Milk\n- [ ] Eggs\n", "ticks follow their words when reordered")
    T.ok(Core.docFromEdit(doc, L, "Milk\nButter\nEggs\nBread", "list") == "- [x] Milk\n- [ ] Butter\n- [ ] Eggs\n- [x] Bread\n", "new line unticked, old ticks kept")
    T.ok(Core.docFromEdit(doc, L, "Milk\n\n  \nEggs", "list") == "- [x] Milk\n- [ ] Eggs\n", "blank lines are dropped from a list")
    T.ok(Core.docFromEdit(doc, L, "Milk\n- [x] Cheese\n- [ ] Eggs", "list") == "- [x] Milk\n- [x] Cheese\n- [ ] Eggs\n", "typed markers are honoured")
    T.ok(Core.docFromEdit(doc, L, "Milk\r\nEggs\r\n", "list") == "- [x] Milk\n- [ ] Eggs\n", "CRLF input is fine")
    T.ok(Core.docFromEdit(doc, L, "", "list") == "", "emptied list is an empty note")
    T.ok(Core.docFromEdit("a\n", Core.parse("a\n"), "one\ntwo", "page") == "one\ntwo\n", "page keeps its text and gets a final newline")
    T.ok(Core.docFromEdit("a\n", Core.parse("a\n"), "", "page") == "", "emptied page is empty")
    local dup = "- [x] a\n- [ ] a\n"
    T.ok(Core.docFromEdit(dup, Core.parse(dup), "a\na\n", "list") == dup, "duplicate words keep their own ticks in order")
end

-- Names ----------------------------------------------------------------------------------------
do
    T.eq(Core.sanitise("  Shopping  "), "Shopping", "trimmed")
    T.eq(Core.sanitise("a/b\\c:d*e?f\"g<h>i|j"), "abcdefghij", "illegal characters dropped")
    T.eq(Core.sanitise(".."), "", "dots only is unusable")
    T.eq(Core.sanitise("."), "", "single dot is unusable")
    T.eq(Core.sanitise("   "), "", "spaces only is unusable")
    T.eq(#Core.sanitise(string.rep("x", 100)), 64, "capped at 64 bytes")
    local long = Core.sanitise(string.rep("\u{00e9}", 50))
    T.ok(#long <= 64 and #long % 2 == 0, "cut on a character boundary")
    T.eq(Core.sanitise("Caf\u{00e9} list"), "Caf\u{00e9} list", "UTF-8 kept")
    local entries = { { name = "Shopping" }, { name = "todo" } }
    T.ok(Core.exists(entries, "shopping"), "exists ignores case")
    T.ok(Core.exists(entries, " TODO "), "exists trims")
    T.ok(not Core.exists(entries, "Packing"), "new name does not exist")
    T.ok(not Core.exists(entries, "SHOPPING", "Shopping"), "a note does not clash with itself")
    local sorted = { { name = "banana" }, { name = "Apple" }, { name = "cherry" }, { name = "Banana2" }, { name = "apple pie" } }
    Core.sortEntries(sorted)
    local names = {}
    for i, e in ipairs(sorted) do names[i] = e.name end
    T.eq(table.concat(names, ","), "Apple,apple pie,banana,Banana2,cherry", "alphabetical, case-insensitive")
end

-- Summary and preview --------------------------------------------------------------------------
do
    local s = Core.summary("- [x] a\n- [ ] b\n- [ ] c\n")
    T.ok(s.has_tasks and s.done == 1 and s.total == 3 and s.preview == "", "list summary")
    s = Core.summary("\n  First words here\nsecond line\n")
    T.ok(not s.has_tasks and s.preview == "First words here", "page preview is the first non-blank line")
    local long = string.rep("word ", 40)
    local p = Core.preview(long)
    T.ok(#p <= Core.PREVIEW_MAX + 3 and p:sub(-3) == "...", "long preview is cut with three periods")
    T.ok(p:sub(-4, -4) ~= " " and p:sub(1, #p - 3) == long:sub(1, #p - 3), "preview cut at a word boundary")
    T.eq(Core.preview(""), "", "empty preview")
end

-- Line breaking --------------------------------------------------------------------------------
do
    local function m(s) return #s * 10 end -- 10 px per byte
    local L = Core.breakWords("the quick brown fox jumps", 100, m)
    T.eq(table.concat(L, "|"), "the quick|brown fox|jumps", "words wrap by measured whole lines")
    T.eq(#Core.breakWords("", 100, m), 0, "empty text has no lines")
    L = Core.breakWords("a https://example.com/very/long/link/that/does/not/fit b", 100, m)
    local ok = true
    for _i, l in ipairs(L) do if m(l) > 100 then ok = false end end
    T.ok(ok and #L >= 5, "a long link is split at a character boundary")
    T.eq((table.concat(L, ""):gsub(" ", "")), "ahttps://example.com/very/long/link/that/does/not/fitb", "no characters lost in a split")
    L = Core.breakWords("\u{00e9}\u{00e9}\u{00e9}\u{00e9}\u{00e9}\u{00e9}\u{00e9}\u{00e9}", 30, function(s) return #s * 5 end)
    local good = true
    for _i, l in ipairs(L) do if #l % 2 ~= 0 then good = false end end
    T.ok(good, "split never lands inside a UTF-8 sequence")
    L = Core.limitLines({ "a", "b", "c", "d" }, 2)
    T.eq(table.concat(L, "|"), "a|b...", "limitLines ends with ...")
    T.eq(#Core.limitLines({ "a", "b" }, 3), 2, "limitLines keeps short items")
end

-- Paging ---------------------------------------------------------------------------------------
do
    local starts = Core.listPages({ 100, 100, 100, 100, 100 }, 250)
    T.eq(starts, { 1, 3, 5 }, "list pages cut by height")
    starts = Core.listPages({ 100, 300, 100 }, 250)
    T.eq(starts, { 1, 2, 3 }, "an item taller than a page gets its own page")
    T.eq(Core.listPages({}, 250), { 1 }, "empty list has one page")
    T.eq(Core.pageOf({ 1, 4, 9 }, 5), 2, "pageOf")
    T.eq(Core.pageOf({ 1, 4, 9 }, 9), 3, "pageOf on a start")

    -- Flow: paragraphs of various lengths; check the widow/orphan rule for every capacity.
    local function build(sizes)
        local lines = {}
        for p, n in ipairs(sizes) do
            for k = 1, n do lines[#lines + 1] = { h = 1, para = p, first = k == 1, last = k == n } end
        end
        return lines
    end
    local sizes = { 3, 1, 5, 2, 2, 4, 1, 6, 3, 2, 7, 1 }
    local lines = build(sizes)
    local all_ok = true
    local msg
    for cap = 3, 14 do
        local st = Core.flowPages(lines, cap)
        if st[1] ~= 1 then all_ok = false msg = "page 1 starts at " .. st[1] end
        for p = 1, #st do
            local a = st[p]
            local b = (st[p + 1] or (#lines + 1)) - 1
            if b < a then all_ok = false msg = "empty page cap " .. cap end
            if b - a + 1 > cap then all_ok = false msg = "page too tall cap " .. cap end
            -- foot: page ends with the first line of a paragraph that goes on
            if lines[b].first and not lines[b].last and b > a then all_ok = false msg = "orphan at foot, cap " .. cap .. " page " .. p end
            -- head: page begins with the last line of a paragraph that began earlier
            if p > 1 and lines[a].last and not lines[a].first then all_ok = false msg = "widow at head, cap " .. cap .. " page " .. p end
        end
    end
    T.ok(all_ok, "flow never leaves one line of a paragraph alone at a page break" .. (msg and (" (" .. msg .. ")") or ""))
    T.eq(Core.flowPages(build({ 2 }), 10), { 1 }, "short note is one page")
    -- Exact example: capacity 4, paragraphs 3 and 3: page 1 holds para 1 plus nothing of para 2 (a lone line would be left).
    T.eq(Core.flowPages(build({ 3, 3 }), 4), { 1, 4 }, "a paragraph that would leave one line moves whole")
    T.eq(Core.flowPages(build({ 3, 5 }), 7), { 1, 7 }, "next page does not start with a lone last line")
end

-- Library on a real folder ---------------------------------------------------------------------
do
    local Library = require("shelf/items/notes/library")
    local lfs = require("libs/libkoreader-lfs")
    local base = (os.getenv("TMPDIR") or "/tmp") .. "/notes_core_test_" .. os.time() .. "_" .. math.random(1, 99999)
    lfs.mkdir(base)
    Library.root_override = base
    T.eq(Library.notesDir(), base .. "/notes", "notes live in <storage root>/notes")
    local lib = Library.new()
    T.ok(lib:begin(), "first use creates the folder")
    T.eq(lfs.attributes(base .. "/notes", "mode"), "directory", "folder exists")
    T.eq(lib:count(), 0, "empty at first")

    -- Files dropped in over USB appear; stray .part files are swept; other files ignored.
    local function put(name, data) local f = io.open(base .. "/notes/" .. name, "wb") f:write(data) f:close() end
    put("Packing.md", "- [x] Passport\n- [ ] Charger\n- [ ] Socks\n")
    put("recipe.md", "Flour 500g\nWater 375g\n")
    put("Zed.md", "")
    put("torn.md.part", "half a wri")
    put("readme.txt", "not a note")
    put(".hidden.md", "x")
    lib:scan()
    T.eq(lib:count(), 3, "three notes found (txt, hidden and part files ignored)")
    T.eq(lfs.attributes(base .. "/notes/torn.md.part", "mode"), nil, "stray .part swept")
    T.eq(lib.entries[1].name, "Packing", "sorted: Packing first")
    T.eq(lib.entries[2].name, "recipe", "sorted case-insensitively")
    T.ok(lib.entries[1].has_tasks and lib.entries[1].done == 1 and lib.entries[1].total == 3, "list tally")
    T.eq(lib.entries[2].preview, "Flour 500g", "page preview")

    -- create
    T.eq(lib:create("Groceries"), "Groceries", "create")
    T.eq(lfs.attributes(base .. "/notes/Groceries.md", "mode"), "file", "create writes the file")
    local n, msg = lib:create("groceries")
    T.ok(n == nil and msg:find("already"), "case-insensitive duplicate refused")
    n, msg = lib:create("///")
    T.ok(n == nil and msg:find("cannot"), "unusable name refused")
    T.eq(lib.entries[1].name, "Groceries", "new note sorted in")

    -- save and load; the file is the whole truth
    T.ok(lib:save("Groceries", "- [ ] Milk\n- [x] Eggs\n"), "save")
    T.eq(lib:load("Groceries"), "- [ ] Milk\n- [x] Eggs\n", "load returns what was saved")
    T.eq(lfs.attributes(base .. "/notes/Groceries.md.part", "mode"), nil, "no .part left after a save")
    local _i, e = lib:find("Groceries")
    T.ok(e.has_tasks and e.done == 1 and e.total == 2, "save updates the tally")
    T.ok(not lib:save("missing_dir/x", "z"), "a save the storage refuses reports failure")

    -- big files are loaded capped and flagged
    local big = string.rep("x", Core.NOTE_MAX + 100)
    put("Big.md", big)
    local doc, truncated = lib:load("Big")
    T.ok(truncated and #doc == Core.NOTE_MAX, "oversize file is flagged truncated")
    local doc2, t2 = lib:load("Groceries")
    T.ok(not t2 and #doc2 > 0, "normal file is not truncated")
    T.eq(lib:load("nonexistent"), nil, "missing file loads as nil")

    -- rename
    local r
    r, msg = lib:rename("Groceries", "Shopping")
    T.eq(r, "Shopping", "rename")
    T.ok(lfs.attributes(base .. "/notes/Shopping.md", "mode") == "file" and not lfs.attributes(base .. "/notes/Groceries.md"), "rename moves the file")
    r, msg = lib:rename("Shopping", "packing")
    T.ok(r == nil and msg:find("already"), "rename onto another note refused")
    T.eq(lib:rename("Shopping", "Shopping"), "Shopping", "rename to itself is fine")
    T.eq(lib:rename("Shopping", "SHOPPING"), "SHOPPING", "case-only rename of itself is allowed")
    lib:rename("SHOPPING", "Shopping")

    -- remove
    T.ok(lib:remove("Shopping"), "remove")
    T.eq(lfs.attributes(base .. "/notes/Shopping.md", "mode"), nil, "file gone")
    T.ok(not lib:find("Shopping"), "entry gone")

    -- limit
    local many = Library.new(base .. "/many")
    many:begin()
    for k = 1, Core.MAX_NOTES do many:create("note" .. k) end
    n, msg = many:create("one too many")
    T.ok(n == nil and msg:find("too many"), "note limit enforced")
    many:scan()
    T.eq(many:count(), Core.MAX_NOTES, "scan stops at the limit")

    os.execute("rm -rf '" .. base .. "'")
    Library.root_override = nil
end

T.done()
