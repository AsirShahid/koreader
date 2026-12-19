-- Pure-logic tests for crossplay_passages (what a row of the search list says). Run:
--   tools/crossplay/search/run_test.sh
-- PASSAGES_MUTANT=nomerge (every result a row of its own), nosentence (no sentence is told from the next) or
-- nokeep (the list's pages filled as KOReader fills them): the same checks on the code with that part taken out;
-- each must fail.
local P = require("crossplay_passages")
local MUTANT = os.getenv("PASSAGES_MUTANT") or ""
if MUTANT == "nomerge" then
    P.gap = function() return nil end
elseif MUTANT == "nosentence" then
    P.breaks = function() return {} end
elseif MUTANT == "nokeep" then
    P.pages = function(rows, room)
        local pages, page, used = {}, {}, 0
        for i, row in ipairs(rows) do
            if #page > 0 and used + row.height > room then
                pages[#pages + 1] = page
                page, used = {}, 0
            end
            page[#page + 1] = i
            used = used + row.height
        end
        if #page > 0 then pages[#pages + 1] = page end
        return pages
    end
end
local checks, failed = 0, 0
local function check(cond, what, got)
    checks = checks + 1
    if not cond then failed = failed + 1; print("FAIL " .. what .. (got ~= nil and ("   got: [" .. tostring(got) .. "]") or "")) end
end

-- Results as KOReader's findAllText gives them for a reflowable book: `text` is a run of paragraphs ("\n" between),
-- every `word` in it is a result, with up to `n` words of context either side. crengine counts words across
-- paragraphs and keeps the characters as they are, line breaks between paragraphs included; but the break between
-- a paragraph and a result that begins the next one is left out (seen in a real book), and here also the one
-- after a result that ends its paragraph.
local function results(text, word, n)
    n = n or P.CONTEXT_WORDS
    local out = {}
    local from = 1
    while true do
        local a, b = text:find(word, from, true)
        if not a then break end
        local before, after = text:sub(1, a - 1), text:sub(b + 1)
        local starts = {}
        for i in before:gmatch("()%S+") do starts[#starts + 1] = i end
        if #starts > n then before = before:sub(starts[#starts - n + 1]) end
        local ends = {}
        for i in after:gmatch("%S+()") do ends[#ends + 1] = i - 1 end
        if #ends > n then after = after:sub(1, ends[n]) end
        before, after = before:gsub("\n$", ""), after:gsub("^\n", "")
        out[#out + 1] = { matched_text = word, prev_text = before, next_text = after }
        from = b + 1
    end
    return out
end
-- The same for a fixed-layout book: words joined by single spaces, nothing between a result and its context.
local function pageResults(text, word, n)
    n = n or P.CONTEXT_WORDS
    local words = {}
    for w in text:gmatch("%S+") do words[#words + 1] = w end
    local out = {}
    for i, w in ipairs(words) do
        if w:find(word, 1, true) then
            local before, after = {}, {}
            for j = math.max(1, i - n), i - 1 do before[#before + 1] = words[j] end
            for j = i + 1, math.min(#words, i + n) do after[#after + 1] = words[j] end
            out[#out + 1] = { matched_text = w, prev_text = #before > 0 and table.concat(before, " ") or nil,
                next_text = #after > 0 and table.concat(after, " ") or nil }
        end
    end
    return out
end
local function rows(text, word, n) return P.build(results(text, word, n), { exact = true }) end
local function bolds(row)
    local n = 0
    for _i, part in ipairs(row.parts) do if part.bold then n = n + 1 end end
    return n
end

-- Where sentences meet.
do
    local function starts(text)
        local out = {}
        for _i, b in ipairs(P.breaks(text)) do out[#out + 1] = text:sub(b.start, b.start + 3) end
        return table.concat(out, "|")
    end
    check(starts("One two. Three four! Five? Six.") == "Thre|Five|Six.", "a stop, a mark, a question", starts("One two. Three four! Five? Six."))
    check(starts("He met Dr. Marlow and Mr. Hale. Then he left.") == "Then", "Dr. and Mr. end nothing", starts("He met Dr. Marlow and Mr. Hale. Then he left."))
    check(starts("A paper by A. Tversky and D. Kahneman. It was short.") == "It w", "initials end nothing", starts("A paper by A. Tversky and D. Kahneman. It was short."))
    check(starts("He came from the U.S. Army in 1957. She stayed.") == "She ", "U.S. ends nothing, a year does", starts("He came from the U.S. Army in 1957. She stayed."))
    check(starts("“Who are they?” he thought. “Nobody knows.” She laughed.") == "“N|She ", "a question inside a quote goes on in lower case",
        starts("“Who are they?” he thought. “Nobody knows.” She laughed."))
    check(starts("It cost 3.5 dollars, e.g. at noon. Fine.") == "Fine", "a decimal point and e.g. end nothing", starts("It cost 3.5 dollars, e.g. at noon. Fine."))
    check(starts("Taller than I. Then we left. See p. 12 and Fig. 3 there.") == "Then|See ", "I. ends a sentence, p. and Fig. do not",
        starts("Taller than I. Then we left. See p. 12 and Fig. 3 there."))
    check(starts("He waited... Then it came. (It always did.) So what?") == "Then|(It |So w", "dots, brackets", starts("He waited... Then it came. (It always did.) So what?"))
    check(#P.breaks("no stop here at all") == 0 and #P.breaks("") == 0, "nothing to find")
end

-- One result: its sentence, from the first word to the stop.
do
    local text = "The seminar was full. The people leading it that day were Amos Tversky and a colleague. They would soon be famous.\n"
        .. "The next paragraph is about something else entirely."
    local r = rows(text, "Tversky")
    check(#r == 1 and r[1].first == 1 and r[1].last == 1, "one result, one row")
    check(P.plain(r[1]) == "The people leading it that day were Amos Tversky and a colleague.", "the sentence, no more", P.plain(r[1]))
    check(#r[1].parts == 3 and r[1].parts[2].bold and r[1].parts[2].text == "Tversky" and not r[1].parts[1].bold and not r[1].parts[3].bold,
        "the result in bold, the rest not")
end

-- A paragraph ends the sentence on both sides; no stop is needed (a heading, a line of an index).
do
    local text = "Something before it.\nTversky, Amos, 73–74\nbackground, 73"
    local r = rows(text, "Tversky")
    check(P.plain(r[1]) == "Tversky, Amos, 73–74", "a line of its own stays a line of its own", P.plain(r[1]))
end

-- A result that begins or ends its paragraph: KOReader leaves the line break out, and the rows still keep apart.
do
    check(P.endsParagraph("at Zynga, 38") and P.endsParagraph("the end.") and P.endsParagraph("he said.”"), "words before that end a paragraph")
    check(not P.endsParagraph("were Amos ") and not P.endsParagraph("the Gilovich-") and not P.endsParagraph("larger than gains (")
        and not P.endsParagraph("or so “") and not P.endsParagraph(""), "words before that go on into the result")
    check(P.beginsParagraph("The first time") and P.beginsParagraph("accolades, 74") and P.beginsParagraph("Élan"), "words after that begin a paragraph")
    check(not P.beginsParagraph(" and Daniel") and not P.beginsParagraph(", a collection") and not P.beginsParagraph("’s partnership")
        and not P.beginsParagraph("—who else") and not P.beginsParagraph(""), "words after that go on from the result")
    local r = rows("Wozniak and, 13–14\nat Zynga, 38\nTversky, Amos. See also Kahneman and Tversky\naccolades, 74\nbackground, 73–74", "Tversky")
    check(#r == 1 and P.plain(r[1]) == "Tversky, Amos. See also Kahneman and Tversky", "an index entry: its own line, nothing of the lines around it",
        r[1] and P.plain(r[1]))
    r = rows("A heading about Tversky\nThe first time they met was in 1957, and Tversky wore a red beret.", "Tversky")
    check(#r == 2 and P.plain(r[1]) == "A heading about Tversky" and P.plain(r[2]) == "The first time they met was in 1957, and Tversky wore a red beret.",
        "a heading that ends with the result, then a paragraph", r[1] and (P.plain(r[1]) .. " || " .. tostring(r[2] and P.plain(r[2]))))
    r = rows("It is known as the Gilovich-Tversky paper to this day.", "Tversky")
    check(P.plain(r[1]) == "It is known as the Gilovich-Tversky paper to this day.", "a hyphen before the result is no paragraph", P.plain(r[1]))
end

-- An abbreviation before the result does not cut the sentence there.
do
    local r = rows("It was by no means obvious to Mr. Lestrade. You know me too well to think otherwise.", "Lestrade")
    check(P.plain(r[1]) == "It was by no means obvious to Mr. Lestrade.", "Mr. before the result", P.plain(r[1]))
    r = rows("See Kahneman, D., & Tversky, A. (1979). Prospect theory. Econometrica, 47.", "Tversky")
    check(P.plain(r[1]):find("^See Kahneman, D%., & Tversky, A%. %(1979%)%.") ~= nil, "initials in a reference", P.plain(r[1]))
end

-- A long sentence is cut to the words nearest the result, and says so at both ends.
do
    local long = {}
    for i = 1, 40 do long[#long + 1] = "before" .. i end
    long[#long + 1] = "Tversky"
    for i = 1, 40 do long[#long + 1] = "after" .. i end
    local r = rows(table.concat(long, " ") .. ".", "Tversky")
    local plain = P.plain(r[1])
    check(plain:sub(1, #P.CUT) == P.CUT and plain:sub(-#P.CUT) == P.CUT, "cut at both ends, marked", plain)
    check(plain:find("before" .. (40 - P.HEAD_WORDS + 1) .. " ", 1, true) ~= nil and plain:find("before" .. (40 - P.HEAD_WORDS) .. " ", 1, true) == nil,
        "the words before it: as many as allowed, the nearest", plain)
    check(plain:find("after" .. P.TAIL_WORDS, 1, true) ~= nil and plain:find("after" .. (P.TAIL_WORDS + 1), 1, true) == nil,
        "the words after it: as many as allowed", plain)
    check(P.countWords(plain) == P.HEAD_WORDS + P.TAIL_WORDS + 1, "no longer than that", P.countWords(plain))
    check(plain:sub(1, #P.CUT_BEFORE) == P.CUT_BEFORE and plain:sub(-#P.CUT_AFTER) == P.CUT_AFTER,
        "the marks keep to their words (a no-break space), so neither stands on a line alone")
end

-- Unknown ends are marked: the context ran out before a stop or the paragraph's edge was seen.
do
    local r = P.build({ { matched_text = "Tversky", prev_text = "one two three four five ", next_text = " six seven eight nine ten" } },
        { exact = true })
    check(P.plain(r[1]) == "one two three four five Tversky six seven eight nine ten", "a short context is the whole paragraph", P.plain(r[1]))
    local many = string.rep("word ", P.CONTEXT_WORDS)
    r = P.build({ { matched_text = "Tversky", prev_text = many, next_text = " " .. many:sub(1, -2) } }, { exact = true })
    local plain = P.plain(r[1])
    check(plain:sub(1, #P.CUT) == P.CUT and plain:sub(-#P.CUT) == P.CUT, "a context that is full and has no stop is marked as cut", plain)
end

-- Results close together in one paragraph share a row.
do
    local text = "He was only inventing an excuse to be around Tversky. If Tversky had sent him away that day, he would have forgotten "
        .. "the whole idea. Tversky could have told him that he was wrong. Nobody did.\nA new paragraph without the name."
    local r = rows(text, "Tversky")
    check(#r == 1 and r[1].first == 1 and r[1].last == 3, "three results in three sentences running: one row", #r)
    check(bolds(r[1]) == 3, "each of them in bold", bolds(r[1]))
    check(P.plain(r[1]) == "He was only inventing an excuse to be around Tversky. If Tversky had sent him away that day, he would have forgotten "
        .. "the whole idea. Tversky could have told him that he was wrong.", "from the first one's sentence to the last one's", P.plain(r[1]))
end

-- ... but not across a paragraph, however close.
do
    local r = rows("It ended with Tversky.\nTversky began the next one.", "Tversky")
    check(#r == 2 and P.plain(r[1]) == "It ended with Tversky." and P.plain(r[2]) == "Tversky began the next one.", "two paragraphs, two rows", #r)
end

-- ... and not when they are far apart: two rows, neither showing the other's result, no word shown twice.
do
    -- (a few words more between them than a row takes, and few enough for KOReader's context to reach across)
    local filler = {}
    for i = 1, P.GAP_WORDS + 1 do filler[#filler + 1] = "w" .. i .. "w" end
    local text = "First Tversky spoke and " .. table.concat(filler, " ") .. " then Tversky answered him at length."
    local res = results(text, "Tversky")
    check(P.gap(res[1], res[2]) ~= nil and P.countWords(P.gap(res[1], res[2])) == P.GAP_WORDS + 4, "the words between them are known", P.gap(res[1], res[2]))
    local r = rows(text, "Tversky")
    check(#r == 2, "more words between than a row takes: two rows", #r)
    check(bolds(r[1]) == 1 and bolds(r[2]) == 1, "one result in each")
    local a, b = P.plain(r[1]), P.plain(r[2])
    local _a, n1 = a:gsub("Tversky", "")
    local _b, n2 = b:gsub("Tversky", "")
    check(n1 == 1 and n2 == 1, "neither row shows the other's result unmarked", a .. " || " .. b)
    check(a:sub(-#P.CUT) == P.CUT and b:sub(1, #P.CUT) == P.CUT, "both say they are cut where they meet")
    local once, twice = 0, 0
    for _i, w in ipairs(filler) do
        local _c, n = (a .. " " .. b):gsub(w, "")
        if n == 1 then once = once + 1 elseif n > 1 then twice = twice + 1 end
    end
    check(twice == 0 and once == #filler, "the words between them are shared out: each shown once, none twice", once .. "/" .. twice)
    -- further apart than KOReader's context reaches: two rows again, each cut
    filler = {}
    for i = 1, P.CONTEXT_WORDS + 10 do filler[#filler + 1] = "w" .. i .. "w" end
    r = rows("First Tversky spoke and " .. table.concat(filler, " ") .. " then Tversky answered him at length.", "Tversky")
    check(#r == 2 and bolds(r[1]) == 1 and bolds(r[2]) == 1 and P.plain(r[1]):sub(-#P.CUT) == P.CUT and P.plain(r[2]):sub(1, #P.CUT) == P.CUT,
        "out of reach of each other: two rows, each cut", #r)
end

-- A long stretch of results leaves less room for the words around it: the row keeps to its length.
do
    local parts = { "The start of a long sentence with a good many words in it before the name comes up at last, Tversky" }
    for i = 1, 3 do parts[#parts + 1] = "said one thing and then another and then a third thing still to Tversky" end
    local text = table.concat(parts, " ") .. " and after that a good many more words follow the name until the sentence is finally over and done with."
    local r = rows(text, "Tversky")
    check(#r >= 1 and bolds(r[1]) >= 3, "several results in one row", bolds(r[1]))
    check(P.countWords(P.plain(r[1])) <= P.ROW_WORDS + 2, "the row keeps to its length", P.countWords(P.plain(r[1])))
    check(P.plain(r[1]):sub(1, #P.CUT) == P.CUT, "the words before are cut shorter for it, and marked", P.plain(r[1]))
end

-- A row does not grow without end: many results in one paragraph are several rows, every result in exactly one.
do
    local parts = {}
    for i = 1, 30 do parts[#parts + 1] = "Tversky said this and that about it" end
    local res = results(table.concat(parts, ", ") .. ".", "Tversky")
    local r = P.build(res, { exact = true })
    local seen, in_order, total_bold = 0, true, 0
    for _i, row in ipairs(r) do
        if row.first ~= seen + 1 or row.last < row.first then in_order = false end
        seen = row.last
        total_bold = total_bold + bolds(row)
        check(P.countWords(P.plain(row)) <= P.ROW_WORDS + 2, "a row stays within its length", P.countWords(P.plain(row)))
    end
    check(#res == 30 and #r > 1 and #r < 30, "thirty results in one paragraph: several rows, fewer than thirty", #r)
    check(in_order and seen == 30 and total_bold == 30, "every result in exactly one row, in order, in bold", seen .. "/" .. total_bold)
end

-- A very short sentence takes its neighbour along.
do
    local r = rows("The room went quiet for a long moment. Tversky nodded. Then everybody started talking at the same time again.", "Tversky")
    check(P.plain(r[1]) == "Tversky nodded. Then everybody started talking at the same time again.", "the sentence after it", P.plain(r[1]))
    r = rows("The room went quiet for a long moment. Tversky nodded.", "Tversky")
    check(P.plain(r[1]) == "The room went quiet for a long moment. Tversky nodded.", "or the one before, at the end of a paragraph", P.plain(r[1]))
end

-- The whole word is shown when only part of it was searched for, as in KOReader's own list.
do
    local r = P.build({ { matched_word_prefix = "T", matched_text = "versk", matched_word_suffix = "y’s", prev_text = "It was ", next_text = " idea." } },
        { exact = true })
    check(P.plain(r[1]) == "It was Tversky’s idea." and r[1].parts[2].text == "Tversky’s" and r[1].parts[2].bold, "prefix and suffix join the result", P.plain(r[1]))
end

-- A reflowable book's characters go together as they are: a bracket or a quote before the result keeps to it.
do
    local r = rows("Losses loom larger than gains (Tversky and a colleague, 1979), or so “Tversky” would say.", "Tversky")
    check(#r == 1 and P.plain(r[1]) == "Losses loom larger than gains (Tversky and a colleague, 1979), or so “Tversky” would say.", "no space is added", P.plain(r[1]))
end

-- A fixed-layout book: words without their spaces, no paragraphs; sentences still tell.
do
    local text = "Page 3, line 4: the quick brown fox again. Page 3, line 5: the keeper raised the lantern over the quiet road. Page 3, line 6: the quick brown fox."
    local r = P.build(pageResults(text, "lantern"), {})
    check(#r == 1 and P.plain(r[1]) == "Page 3, line 5: the keeper raised the lantern over the quiet road.", "its sentence, with the spaces back", P.plain(r[1]))
    r = P.build(pageResults("He lit the lantern, and the lantern went out. Then nothing.", "lantern"), {})
    check(#r == 1 and bolds(r[1]) == 2 and P.plain(r[1]) == "He lit the lantern, and the lantern went out.", "two in a sentence: one row, the comma kept to its word",
        P.plain(r[1]))
end

-- Whitespace inside a row is single spaces (the list writes a row as one run of text).
do
    local r = rows("One   two\tTversky   three.", "Tversky")
    check(P.plain(r[1]) == "One two Tversky three.", "runs of blanks become one", P.plain(r[1]))
    check(not P.plain(r[1]):find("\n", 1, true), "no line breaks")
end

-- The list's pages: rows as they come, and a chapter's name never left behind at the foot of a page.
do
    local function rows(spec)
        local out = {}
        for h, kind in spec:gmatch("(%d+)(%a?)") do out[#out + 1] = { height = tonumber(h), is_chapter = kind == "c" or nil } end
        return out
    end
    local function show(pages)
        local out = {}
        for i, page in ipairs(pages) do out[i] = table.concat(page, ",") end
        return table.concat(out, " | ")
    end
    check(show(P.pages(rows("40 40 40 40 40"), 100)) == "1,2 | 3,4 | 5", "rows fill a page until the next does not fit", show(P.pages(rows("40 40 40 40 40"), 100)))
    check(show(P.pages(rows("40 40 20c 40"), 100)) == "1,2 | 3,4", "a name that would be last on its page goes over with its passage",
        show(P.pages(rows("40 40 20c 40"), 100)))
    check(show(P.pages(rows("20c 40 20c 40"), 120)) == "1,2,3,4", "... and stays when its passage fits too", show(P.pages(rows("20c 40 20c 40"), 120)))
    check(show(P.pages(rows("20c 20c 20c 20c 20c 20c"), 100)) == "1,2,3,4,5 | 6", "names alone (the chapters by themselves) fill the page",
        show(P.pages(rows("20c 20c 20c 20c 20c 20c"), 100)))
    check(show(P.pages(rows("40 300 40"), 100)) == "1 | 2 | 3", "a row higher than the page has a page to itself", show(P.pages(rows("40 300 40"), 100)))
    check(#P.pages({}, 100) == 0, "no rows, no pages")
    -- many rows of mixed heights: every row once and in order, no page over its room, no name last on a page
    local spec, seed = {}, 7
    for i = 1, 400 do
        seed = (seed * 1103515245 + 12345) % 2147483648
        spec[i] = (seed % 9 == 0) and "24c" or tostring(30 + (seed % 5) * 24)
    end
    local list = rows(table.concat(spec, " "))
    local pages = P.pages(list, 900)
    local next_row, over, orphans = 1, 0, 0
    for _i, page in ipairs(pages) do
        local used = 0
        for _j, r in ipairs(page) do
            if r ~= next_row then next_row = -1 end
            if next_row > 0 then next_row = next_row + 1 end
            used = used + list[r].height
        end
        if used > 900 then over = over + 1 end
        local last = page[#page]
        if list[last].is_chapter and list[last + 1] and not list[last + 1].is_chapter then orphans = orphans + 1 end
    end
    check(next_row == 401, "every row on exactly one page, in order", next_row)
    check(over == 0, "no page holds more than its room", over)
    check(orphans == 0, "no page ends on a chapter's name", orphans)
end

-- Nothing to build from.
check(#P.build({}, {}) == 0, "no results, no rows")
do
    local r = P.build({ { matched_text = "Tversky" } }, { exact = true })
    check(#r == 1 and P.plain(r[1]) == "Tversky", "a result without context is its own word", r[1] and P.plain(r[1]))
end

print(string.format("%d checks, %d failed", checks, failed))
os.exit(failed == 0 and 0 or 1)
