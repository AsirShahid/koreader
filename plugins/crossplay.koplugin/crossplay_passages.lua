--[[--
What a row of the search list says (Asir, Dec 19: "I was trying to search for some mentions of the psychologist
Tversky in my book. It'd be nice to be able to see every time he was mentioned in one screen or a few pages
instead of having to go through every occurrence one by one").

KOReader's own list gives each result five words either side, so a mention cannot be read without going to its
page, and a name that comes up three times in one paragraph is three rows of nearly the same words.

Here a row is a passage: the sentence the result is in, from its first word to its full stop, and results that
sit close together in one paragraph share a row, each of them in bold. The text is KOReader's own (the words
its search returns around a result, asked for in a larger number); nothing is read from the book a second time.

The chapter's name stands above the rows of each chapter; `Passages.pages` keeps such a name on the page of its
first row.

Pure Lua, no KOReader: `tools/crossplay/search/run_test.sh` runs its checks.
]]
local Passages = {
    CONTEXT_WORDS = 36, -- the words asked of KOReader on each side of a result
    HEAD_WORDS = 18, -- at most this many words before the first result of a row
    TAIL_WORDS = 18, -- ... and after its last
    GAP_WORDS = 30, -- two results of one paragraph with no more than this between them share a row
    SPAN_WORDS = 40, -- ... as long as the first and the last of the row are no further apart than this
    ROW_WORDS = 56, -- about what a row of the list holds: a long stretch of results leaves less for the words around
    SIDE_WORDS = 5, -- ... but never less than this on either side
    MIN_WORDS = 6, -- a sentence shorter than this takes its neighbour along
    CUT = "…",
    CUT_BEFORE = "…\u{00A0}", -- (a no-break space: the mark never stands on a line by itself)
    CUT_AFTER = "\u{00A0}…",
}

-- Words a full stop does not end a sentence after.
local ABBREVIATIONS = {}
for word in ([[mr mrs ms dr prof st sr jr vs etc cf no nos vol vols fig figs eq ch chap sec ed eds al inc co ltd
    gen col lt sgt capt cmdr rev hon mt ft pp ca approx dept est ibid viz]]):gmatch("%a+") do
    ABBREVIATIONS[word] = true
end
local CLOSERS = { '"', "'", ")", "]", "”", "’", "»" }
local OPENERS = { '"', "'", "(", "[", "“", "‘", "«" }
-- What a word can follow, or be followed by, without a blank between them inside one paragraph.
local JOINS_BEFORE = { "(", "[", "{", "“", "‘", "«", '"', "'", "-", "–", "—", "/", "…" }
local JOINS_AFTER = { "”", "’", "»", "–", "—", "…" }

local function countWords(s)
    local _s, n = s:gsub("%S+", "")
    return n
end
Passages.countWords = countWords

local function startsWith(text, i, set)
    for _i, s in ipairs(set) do
        if text:sub(i, i + #s - 1) == s then return #s end
    end
end

local function skip(text, i, set)
    while true do
        local n = startsWith(text, i, set)
        if not n then return i end
        i = i + n
    end
end

-- Can a sentence begin at `i`? A capital, a figure, an opening quote or bracket; a letter outside ASCII counts.
local function begins(text, i)
    local c = text:sub(i, i)
    if c == "" then return false end
    if c:find("[%u%d]") or c:byte() >= 0x80 then return true end
    return startsWith(text, i, OPENERS) ~= nil
end

-- Is the full stop at `dot` the end of an abbreviation ("Mr.", "U.S.", "p.") or of an initial ("A. Tversky")?
local function abbreviated(text, dot)
    local token = text:sub(1, dot - 1):match("([%a%.]+)$")
    if not token then return false end
    if #token == 1 then return token ~= "I" end
    if token:find(".", 1, true) then return true end
    return ABBREVIATIONS[token:lower()] == true
end

local function endsWith(text, set)
    for _i, s in ipairs(set) do
        if text:sub(-#s) == s then return true end
    end
    return false
end

--- Does a reflowable book's text before a result end where a paragraph ends? KOReader gives the words before a
-- result that begins its paragraph without the line break between the two: what is left ends on a letter, a
-- figure or a stop, where inside a paragraph there would be a blank (or a bracket, a quote, a hyphen).
function Passages.endsParagraph(before)
    if before == "" or before:find("%s$") then return false end
    return not endsWith(before, JOINS_BEFORE)
end

--- ... and the same for the text after a result that ends its paragraph: it begins on a letter or a figure.
function Passages.beginsParagraph(after)
    if after == "" or after:find("^[%s%p]") then return false end
    if after:byte() < 0x80 then return true end
    return startsWith(after, 1, JOINS_AFTER) == nil
end

--- Where the sentences of `text` meet: a list of { stop = the last character of one, start = the first of the next }.
function Passages.breaks(text)
    local out = {}
    local i = 1
    while true do
        local a, b = text:find("[%.!?]+", i)
        if not a then break end
        local after = skip(text, b + 1, CLOSERS)
        local _ws, ws_end = text:find("^%s+", after)
        if ws_end and begins(text, ws_end + 1) and not (a == b and text:sub(a, a) == "." and abbreviated(text, a)) then
            out[#out + 1] = { stop = after - 1, start = ws_end + 1 }
        end
        i = b + 1
    end
    return out
end

--- The whole word (or words) a result is in, as KOReader's own list shows it.
function Passages.word(item)
    return (item.matched_word_prefix or "") .. (item.matched_text or "") .. (item.matched_word_suffix or "")
end

local function rtrim(s) return (s:gsub("%s+$", "")) end
local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

--- The text between result `a` and the result after it, `b`, when `b` is within the words KOReader returned
-- after `a`; nil when it is further away or cannot be told.
function Passages.gap(a, b)
    local after, before = a.next_text, b.prev_text
    if not (after and before) then return nil end
    local wa, wb = Passages.word(a), Passages.word(b)
    if wa == "" or wb == "" then return nil end
    before = rtrim(before)
    local from = 1
    while true do
        local i = after:find(wb, from, true)
        if not i then return nil end
        local gap = after:sub(1, i - 1)
        local inner = trim(gap)
        -- What comes before `b` must end with `a` and then this same text.
        local rest = before
        local ok = true
        if inner ~= "" then
            ok = rest:sub(-#inner) == inner
            rest = rtrim(rest:sub(1, #rest - #inner))
        end
        if ok and rest:sub(-#wa) == wa then return gap end
        from = i + 1
    end
end

-- `text` cut to its last `n` words (true when something was left out).
local function lastWords(text, n)
    local starts = {}
    for i in text:gmatch("()%S+") do starts[#starts + 1] = i end
    if #starts <= n then return text, false end
    if n <= 0 then return "", true end
    return text:sub(starts[#starts - n + 1]), true
end

-- `text` cut to its first `n` words.
local function firstWords(text, n)
    local ends = {}
    for i in text:gmatch("%S+()") do ends[#ends + 1] = i - 1 end
    if #ends <= n then return text, false end
    if n <= 0 then return "", true end
    return text:sub(1, ends[n]), true
end

--- The rows for `results` (KOReader's findAllText, asked for CONTEXT_WORDS words of context).
-- opts.exact: the texts are the book's own characters and go together as they are (a reflowable book);
-- otherwise they are words without the spaces between them (a fixed-layout book).
-- Returns a list of rows: { first = k, last = k2, parts = { { text = "...", bold = true|nil }, ... } }.
function Passages.build(results, opts)
    opts = opts or {}
    local exact = opts.exact and true or false
    local rows = {}
    local n = #results
    local k = 1
    local carried -- the text between the last result of the row before and this one, when in one paragraph
    while k <= n do
        local first = results[k]
        local last_k = k
        local between = {} -- the text between the results of this row
        local span = 0
        local next_gap
        while last_k < n do
            local gap = Passages.gap(results[last_k], results[last_k + 1])
            next_gap = gap
            if not gap or gap:find("\n", 1, true) then next_gap = nil break end
            if exact and (Passages.endsParagraph(results[last_k + 1].prev_text or "")
                or Passages.beginsParagraph(results[last_k].next_text or "")) then next_gap = nil break end
            local words = countWords(gap)
            if words > Passages.GAP_WORDS or span + words + 1 > Passages.SPAN_WORDS then break end
            span = span + words + 1
            between[#between + 1] = gap
            last_k = last_k + 1
            next_gap = nil
        end
        local last = results[last_k]

        -- The paragraph around the row, as far as it is known: before, the results and what is between, after.
        local before = first.prev_text or ""
        local before_whole -- does `before` start where the paragraph starts?
        if carried then
            before, before_whole = carried, false
        elseif exact and Passages.endsParagraph(before) then
            before, before_whole = "", true
        else
            local nl = before:match(".*()\n")
            if nl then
                before, before_whole = before:sub(nl + 1), true
            else
                before_whole = countWords(before) < Passages.CONTEXT_WORDS
            end
        end
        local after = last.next_text or ""
        local after_whole -- does `after` end where the paragraph ends?
        if next_gap then
            after, after_whole = next_gap, false
        elseif exact and Passages.beginsParagraph(after) then
            after, after_whole = "", true
        else
            local nl = after:find("\n", 1, true)
            if nl then
                after, after_whole = after:sub(1, nl - 1), true
            else
                after_whole = countWords(after) < Passages.CONTEXT_WORDS
            end
        end
        if not exact then
            before = before ~= "" and (before .. " ") or before
            after = (after ~= "" and not after:find("^[%s%p]")) and (" " .. after) or after
        end

        local pieces = { before }
        local marks = {} -- { from, to } of each result in the joined text
        local at = #before
        for i = k, last_k do
            local word = Passages.word(results[i])
            marks[#marks + 1] = { at + 1, at + #word }
            pieces[#pieces + 1] = word
            at = at + #word
            if i < last_k then
                local gap = between[i - k + 1]
                if not exact then gap = (gap:find("^[%s%p]") and "" or " ") .. rtrim(gap) .. " " end
                pieces[#pieces + 1] = gap
                at = at + #gap
            end
        end
        pieces[#pieces + 1] = after
        local full = table.concat(pieces)
        local from_match, to_match = marks[1][1], marks[#marks][2]

        -- The sentence: from the last start at or before the first result to the first stop at or after the last.
        local breaks = Passages.breaks(full)
        local start, start_known = 1, before_whole
        local stop, stop_known = #full, after_whole
        local start_i, stop_i = 0, #breaks + 1
        for i, b in ipairs(breaks) do
            if b.start <= from_match then start, start_known, start_i = b.start, true, i end
        end
        for i = #breaks, 1, -1 do
            if breaks[i].stop >= to_match then stop, stop_known, stop_i = breaks[i].stop, true, i end
        end
        -- A very short one ("Tversky nodded.") takes the sentence after it along, or the one before.
        if countWords(full:sub(start, stop)) < Passages.MIN_WORDS then
            if breaks[stop_i + 1] then
                stop = breaks[stop_i + 1].stop
            elseif stop_i <= #breaks and stop < #full then
                stop, stop_known = #full, after_whole
            elseif start_i > 1 then
                start = breaks[start_i - 1].start
            elseif start_i == 1 then
                start, start_known = 1, before_whole
            end
        end

        -- How many words either side: what the row has room for beside its results; and two rows that meet
        -- inside a paragraph share the words between them, none shown twice.
        local side = math.max(Passages.SIDE_WORDS, math.floor((Passages.ROW_WORDS - countWords(full:sub(from_match, to_match))) / 2))
        local head_words, tail_words = math.min(Passages.HEAD_WORDS, side), math.min(Passages.TAIL_WORDS, side)
        if carried then head_words = math.min(head_words, math.floor(countWords(carried) / 2)) end
        if next_gap then tail_words = math.min(tail_words, math.ceil(countWords(next_gap) / 2)) end
        local head, head_cut = lastWords(full:sub(start, from_match - 1), head_words)
        local tail, tail_cut = firstWords(full:sub(to_match + 1, stop), tail_words)
        head = head:gsub("^%s+", "")
        tail = rtrim(tail)
        local parts = {}
        local function add(text, bold)
            if text == "" then return end
            text = text:gsub("%s+", " ")
            local prev = parts[#parts]
            if prev and (prev.bold or false) == (bold or false) then
                prev.text = prev.text .. text
            else
                parts[#parts + 1] = { text = text, bold = bold }
            end
        end
        if head_cut or not start_known then add(Passages.CUT_BEFORE) end
        add(head)
        for i, mark in ipairs(marks) do
            add(full:sub(mark[1], mark[2]), true)
            if marks[i + 1] then add(full:sub(mark[2] + 1, marks[i + 1][1] - 1)) end
        end
        add(tail)
        if tail_cut or not stop_known then add(Passages.CUT_AFTER) end
        rows[#rows + 1] = { first = k, last = last_k, parts = parts }

        carried = next_gap -- (the row after starts inside this paragraph, after this row's last result)
        k = last_k + 1
    end
    return rows
end

--- The pages of a list whose rows have heights of their own. Rows are taken as they come until the next one does
-- not fit, as KOReader's lists do it; but a chapter's name (`is_chapter`) is never the last row of a page when a
-- passage follows it: it goes over to the next page with that passage.
-- rows: { { height = h, is_chapter = true|nil }, ... }; returns a list of pages, each a list of row numbers.
function Passages.pages(rows, room)
    local pages, page, used = {}, {}, 0
    for i, row in ipairs(rows) do
        local need = row.height
        local after = rows[i + 1]
        if row.is_chapter and after and not after.is_chapter then need = need + after.height end
        if #page > 0 and used + need > room then
            pages[#pages + 1] = page
            page, used = {}, 0
        end
        page[#page + 1] = i
        used = used + row.height
    end
    if #page > 0 then pages[#pages + 1] = page end
    return pages
end

--- A row's words without the bold: for the tests.
function Passages.plain(row)
    local out = {}
    for i, part in ipairs(row.parts) do out[i] = part.text end
    return table.concat(out)
end

return Passages
