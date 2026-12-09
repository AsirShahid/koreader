--[[--
Notes: the note format and layout rules. Port of CrossPlay's NotesCore (parse, toggle, counts, clear,
coerce, strip, kind, drawn lines) plus the pure parts of NotesLibrary (name rules, sort, preview) and of
NotesScreens (line breaking and page cutting). Pure Lua, no KOReader requires.

A note is a Markdown file. A line "- [ ] Milk" or "- [x] Milk" is a tick box. A note with any tick box is a
LIST, otherwise it is a PAGE of words. The kind belongs to the note, never to a line.

Lines are tables with 1-based inclusive byte positions into the document string:
    first, last      the line's bytes, a trailing CR excluded (last = first - 1 when the line is empty)
    text_first       first byte of the visible text ("- [ ] " skipped)
    mark_at          the byte between the brackets (tasks only)
    is_task, checked
A tick changes exactly one byte, so everything else in the file is kept as it was.
]]

local Core = {}

Core.NAME_MAX = 64        -- bytes, as the C++ library
Core.NOTE_MAX = 64 * 1024 -- bytes read; larger files are shown read-only (the C++ cap was 16 KB and cut silently)
Core.MAX_NOTES = 120
Core.PREVIEW_MAX = 80

local BULLET = { [45] = true, [42] = true, [43] = true } -- - * +

local function isSpace(c) return c == 32 or c == 9 end

local function classify(doc, line)
    local i = line.first
    local last = line.last
    while i <= last and isSpace(doc:byte(i)) do i = i + 1 end
    if i > last or not BULLET[doc:byte(i)] then return end
    i = i + 1
    if i > last or doc:byte(i) ~= 32 then return end
    i = i + 1
    if i > last or doc:byte(i) ~= 91 then return end -- [
    local mark = i + 1
    if mark + 1 > last then return end
    local m = doc:byte(mark)
    if m ~= 32 and m ~= 120 and m ~= 88 then return end -- space x X
    if doc:byte(mark + 1) ~= 93 then return end -- ]
    -- The marker must be followed by a space or end the line: "- [x]tra credit" is prose.
    local after = mark + 2
    if after <= last then
        if doc:byte(after) ~= 32 then return end
        after = after + 1
    end
    line.is_task = true
    line.checked = (m == 120 or m == 88)
    line.mark_at = mark
    line.text_first = after
end

--- Splits a document into lines (keeps the empty line a trailing newline produces).
function Core.parse(doc)
    local lines = {}
    local i = 1
    local n = #doc
    while i <= n + 1 do
        local j = doc:find("\n", i, true)
        local stop = j or (n + 1)
        local line = { first = i, last = stop - 1, is_task = false, checked = false }
        if line.last >= line.first and doc:byte(line.last) == 13 then line.last = line.last - 1 end
        line.text_first = line.first
        classify(doc, line)
        lines[#lines + 1] = line
        if not j then break end
        i = j + 1
    end
    return lines
end

local function isBlank(line) return line.first > line.last end

--- Flips one byte. Returns the new document, or nil when the line is not a task.
function Core.toggle(doc, line)
    if not line.is_task or line.mark_at > #doc then return nil end
    local c = line.checked and " " or "x"
    line.checked = not line.checked
    return doc:sub(1, line.mark_at - 1) .. c .. doc:sub(line.mark_at + 1)
end

--- { done, total, marked }: total counts every non-empty line, marked those with a tick box.
function Core.counts(lines)
    local c = { done = 0, total = 0, marked = 0 }
    for _i, line in ipairs(lines) do
        if not isBlank(line) then
            c.total = c.total + 1
            if line.is_task then c.marked = c.marked + 1 end
            if line.checked then c.done = c.done + 1 end
        end
    end
    return c
end

function Core.textOf(doc, line)
    if line.text_first > line.last then return "" end
    return doc:sub(line.text_first, line.last)
end

-- The line ending the file used after `line` (CRLF or LF), or "" for the last line.
local function eolAfter(doc, line, is_last)
    if is_last then return "" end
    if doc:byte(line.last + 1) == 13 then return "\r\n" end
    return "\n"
end

--- Removes every ticked line. Returns the new document and the removed texts.
function Core.clearChecked(doc)
    local lines = Core.parse(doc)
    local removed, kept = {}, {}
    for i, line in ipairs(lines) do
        local is_last = (i == #lines)
        if line.is_task and line.checked then
            removed[#removed + 1] = Core.textOf(doc, line)
        else
            kept[#kept + 1] = doc:sub(line.first, line.last) .. eolAfter(doc, line, is_last)
        end
    end
    return table.concat(kept), removed
end

--- Every non-empty line that is not already a tick box becomes one. Returns the new document, changed.
function Core.coerceToList(doc)
    local lines = Core.parse(doc)
    local out, changed = {}, false
    for i, line in ipairs(lines) do
        local is_last = (i == #lines)
        if not isBlank(line) and not line.is_task then
            out[#out + 1] = "- [ ] "
            changed = true
        end
        out[#out + 1] = doc:sub(line.first, line.last)
        out[#out + 1] = eolAfter(doc, line, is_last)
    end
    return table.concat(out), changed
end

--- Strips the tick box off every line, turning a list back into words. Returns the new document, changed.
function Core.stripMarkers(doc)
    local lines = Core.parse(doc)
    local out, changed = {}, false
    for i, line in ipairs(lines) do
        local is_last = (i == #lines)
        if line.is_task then
            out[#out + 1] = doc:sub(line.text_first, line.last)
            changed = true
        else
            out[#out + 1] = doc:sub(line.first, line.last)
        end
        out[#out + 1] = eolAfter(doc, line, is_last)
    end
    return table.concat(out), changed
end

Core.LIST, Core.PAGE = "list", "page"

--- "list" if any line has a tick box; "page" if it has words but none; an empty note takes `empty_kind`
--- (default "list"), the choice made when it was created.
function Core.kindOf(lines, empty_kind)
    local any = false
    for _i, line in ipairs(lines) do
        if not isBlank(line) then
            any = true
            if line.is_task then return Core.LIST end
        end
    end
    if any then return Core.PAGE end
    return empty_kind or Core.LIST
end

--- Indices of the lines a note draws: not blank lines, and not a marker with nothing after it.
function Core.drawnLines(doc, lines)
    local out = {}
    for i, line in ipairs(lines) do
        if not isBlank(line) then
            local text = Core.textOf(doc, line)
            if text:find("[^ \t]") then out[#out + 1] = i end
        end
    end
    return out
end

--- The rows of an open note: { { text, checked, line }, ... } plus the lines table index of each.
function Core.rows(doc, lines)
    local rows = {}
    for _i, idx in ipairs(Core.drawnLines(doc, lines)) do
        rows[#rows + 1] = { text = Core.textOf(doc, lines[idx]), checked = lines[idx].checked, line = idx }
    end
    return rows
end

--- Ticks (or unticks) the row's line. A line with no marker gets one, ticked ("ticking it is how it joins
--- the list"). Returns the new document, or nil.
function Core.toggleRow(doc, lines, row)
    local line = lines[row.line]
    if not line then return nil end
    local out = Core.toggle(doc, line)
    if out then return out end
    return doc:sub(1, line.first - 1) .. "- [x] " .. doc:sub(line.first)
end

--- Appends one line to a note: a tick box on a list, plain on a page.
function Core.appendLine(doc, text, kind)
    local out = doc
    if #out > 0 and out:sub(-1) ~= "\n" then out = out .. "\n" end
    if kind ~= Core.PAGE then out = out .. "- [ ] " end
    return out .. text .. "\n"
end

--- The words a person edits for a note: a list shows its items without tick boxes, a page its text as is.
function Core.editText(doc, lines, kind)
    if kind == Core.PAGE then return doc end
    local t = {}
    for _i, row in ipairs(Core.rows(doc, lines)) do t[#t + 1] = row.text end
    return table.concat(t, "\n")
end

local function splitLines(text)
    local out = {}
    text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
    for l in (text .. "\n"):gmatch("(.-)\n") do out[#out + 1] = l end
    return out
end

--- The document to write after the person edited `text` (what editText gave them, changed).
--- A page is kept as typed (with a final newline). A list becomes one tick box per non-blank line, and a line
--- whose words are unchanged keeps its tick (matched in order, then anywhere); a line that already starts
--- with "- [ ] " or "- [x] " keeps what it says.
function Core.docFromEdit(old_doc, old_lines, text, kind)
    if kind == Core.PAGE then
        local t = text:gsub("\r\n", "\n"):gsub("\r", "\n")
        if #t > 0 and t:sub(-1) ~= "\n" then t = t .. "\n" end
        return t
    end
    local old = Core.rows(old_doc, old_lines)
    local used = {}
    local p = 1
    local out = {}
    for _i, l in ipairs(splitLines(text)) do
        if l:find("[^ \t]") then
            local parsed = Core.parse(l)[1]
            if parsed.is_task then
                if Core.textOf(l, parsed):find("[^ \t]") then
                    out[#out + 1] = (parsed.checked and "- [x] " or "- [ ] ") .. Core.textOf(l, parsed)
                end
            else
                local checked = false
                local hit
                for k = p, #old do
                    if not used[k] and old[k].text == l then hit = k break end
                end
                if not hit then
                    for k = 1, #old do
                        if not used[k] and old[k].text == l then hit = k break end
                    end
                end
                if hit then
                    used[hit] = true
                    p = hit + 1
                    checked = old[hit].checked
                end
                out[#out + 1] = (checked and "- [x] " or "- [ ] ") .. (l:gsub("^%s+", ""):gsub("%s+$", ""))
            end
        end
    end
    if #out == 0 then return "" end
    return table.concat(out, "\n") .. "\n"
end

-- Names and the library list ---------------------------------------------------------------------

local BAD = { ["/"] = true, ["\\"] = true, [":"] = true, ["*"] = true, ["?"] = true, ['"'] = true,
              ["<"] = true, [">"] = true, ["|"] = true, ["\r"] = true, ["\n"] = true }

local UTF8_CHAR = "[%z\1-\127\194-\244][\128-\191]*"

--- What a note name may be: trimmed, no path or FAT-illegal characters (dropped), at most 64 bytes (cut on a
--- character), never "." or "..". May return "".
function Core.sanitise(name)
    name = tostring(name or "")
    name = name:gsub("^[ \t]+", ""):gsub("[ \t]+$", "")
    local out, n = {}, 0
    for ch in name:gmatch(UTF8_CHAR) do
        if not BAD[ch] then
            if n + #ch > Core.NAME_MAX then break end
            out[#out + 1] = ch
            n = n + #ch
        end
    end
    local s = table.concat(out)
    if s == "." or s == ".." then s = "" end
    return s
end

--- Is there already an entry with this name? Case-insensitive, because FAT is.
function Core.exists(entries, name, except)
    local wanted = Core.sanitise(name):lower()
    for _i, e in ipairs(entries) do
        if e.name ~= except and e.name:lower() == wanted then return true end
    end
    return false
end

--- Alphabetical, case-insensitive (the order a person can predict).
function Core.sortEntries(entries)
    table.sort(entries, function(a, b)
        local la, lb = a.name:lower(), b.name:lower()
        if la ~= lb then return la < lb end
        return a.name < b.name
    end)
end

--- The deck card's second line for a note: its first words (first line with something on it), cut at a word
--- with "..." when long.
function Core.preview(doc)
    for _i, line in ipairs(Core.parse(doc)) do
        local text = Core.textOf(doc, line):gsub("^[ \t]+", "")
        if text ~= "" then
            if #text > Core.PREVIEW_MAX then
                local cut = text:sub(1, Core.PREVIEW_MAX)
                local sp = cut:find("[ ][^ ]*$")
                if sp and sp > Core.PREVIEW_MAX / 2 then cut = cut:sub(1, sp - 1) end
                -- never end inside a UTF-8 sequence
                while #cut > 0 and cut:byte(#cut) >= 128 and cut:byte(#cut) < 192 do cut = cut:sub(1, #cut - 1) end
                if #cut > 0 and cut:byte(#cut) >= 192 then cut = cut:sub(1, #cut - 1) end
                return cut .. "..."
            end
            return text
        end
    end
    return ""
end

--- Summary of a document for the deck: { done, total, has_tasks, preview }.
function Core.summary(doc)
    local lines = Core.parse(doc)
    local c = Core.counts(lines)
    local s = { done = c.done, total = c.marked, has_tasks = c.marked > 0, preview = "" }
    if not s.has_tasks then s.preview = Core.preview(doc) end
    return s
end

-- Layout -------------------------------------------------------------------------------------------

--- Breaks `text` into lines no wider than `maxw`. `measure(str)` returns a width. Every line is chosen here
--- by measuring whole candidate lines. A word wider than a line is split at a character boundary.
function Core.breakWords(text, maxw, measure)
    local lines = {}
    local cur = ""
    local function pushWord(word)
        local cand = cur == "" and word or (cur .. " " .. word)
        if measure(cand) <= maxw then
            cur = cand
            return
        end
        if cur ~= "" then
            lines[#lines + 1] = cur
            cur = ""
        end
        if measure(word) <= maxw then
            cur = word
            return
        end
        -- Too long for a line: split at character boundaries.
        local piece = ""
        for ch in word:gmatch(UTF8_CHAR) do
            if piece ~= "" and measure(piece .. ch) > maxw then
                lines[#lines + 1] = piece
                piece = ""
            end
            piece = piece .. ch
        end
        cur = piece
    end
    for word in text:gmatch("[^ \t]+") do pushWord(word) end
    if cur ~= "" then lines[#lines + 1] = cur end
    return lines
end

--- Keeps the first `n` lines; the last one ends in "..." when something was cut.
function Core.limitLines(lines, n)
    if #lines <= n then return lines end
    local out = {}
    for i = 1, n do out[i] = lines[i] end
    local last = out[n]
    while #last > 0 and last:byte(#last) >= 128 and last:byte(#last) < 192 do last = last:sub(1, #last - 1) end
    if #last > 0 and last:byte(#last) >= 192 then last = last:sub(1, #last - 1) end
    out[n] = last:gsub("[ ]+$", "") .. "..."
    return out
end

--- Pages of a list cut by height: `heights[i]` is item i's height. Returns the first item index of each page.
--- An item never splits across pages; one taller than a page gets a page of its own.
function Core.listPages(heights, capacity)
    local starts = { 1 }
    local acc = 0
    for i, h in ipairs(heights) do
        if acc + h > capacity and acc > 0 then
            starts[#starts + 1] = i
            acc = 0
        end
        acc = acc + h
    end
    return starts
end

--- Pages of a flowing note. `lines[i] = { h = height, para = paragraph id, first = bool, last = bool }`.
--- Cut by height, but a paragraph never leaves one line alone at the foot of a page or at the head of the
--- next. Returns the first line index of each page.
function Core.flowPages(lines, capacity)
    local starts = { 1 }
    local start, acc = 1, 0
    local i = 1
    local n = #lines
    while i <= n do
        local h = lines[i].h
        if acc + h > capacity and i > start then
            local brk = i
            -- the next page would begin with the last line of a paragraph that continues from this one
            if lines[brk].last and not lines[brk].first and lines[brk - 1].para == lines[brk].para and brk - 1 > start then
                brk = brk - 1
            end
            -- this page would end with just the first line of a paragraph that goes on
            if brk - 1 > start and lines[brk - 1].first and not lines[brk - 1].last then
                brk = brk - 1
            end
            starts[#starts + 1] = brk
            start = brk
            acc = 0
            for k = brk, i do acc = acc + lines[k].h end
            i = i + 1
        else
            acc = acc + h
            i = i + 1
        end
    end
    return starts
end

--- The index of the page (1-based) that item/line `index` is on, given page starts.
function Core.pageOf(starts, index)
    local page = 1
    for p, s in ipairs(starts) do
        if s <= index then page = p end
    end
    return page
end

return Core
