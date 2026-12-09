--[[--
Line breaking and paging for the card face, port of CrossPlay's StudyText.h and StudyPaging.h.

Pure Lua, no KOReader modules: measuring and drawing arrive through a `target` table, so the same
code is tested with a fake metric and run with real fonts.

    target.width                      screen width in pixels
    target.textWidth(font, str)       pixel width of one line of text
    target.textHeight(font)           line height of a font
    target.drawText(font, x, y, str)  y is the top of the line
    target.fillRect(x, y, w, h)       black rectangle

`font` is any value the target understands (here a string key). Codepoints are counted exactly as
the converter counts them (emphasis spans for cloze and for example sentences are codepoint
offsets over the text the reader sees; ruby markers and readings are not counted).

Furigana arrives encoded as RUBY_START base RUBY_SEP reading RUBY_END (control bytes 0x1e 0x1f 0x1d).
]]

local T = {}

T.RUBY_START, T.RUBY_SEP, T.RUBY_END = "\30", "\31", "\29"
local RS, RSEP, RE = 30, 31, 29
local sbyte, ssub = string.byte, string.sub

-- UTF-8 ---------------------------------------------------------------------------------

--- Bytes of the sequence starting at byte position i (never zero).
local function utf8Length(s, i)
    local c = sbyte(s, i)
    if not c or c < 0x80 then return 1 end
    if c >= 0xC0 and c < 0xE0 then return 2 end
    if c >= 0xE0 and c < 0xF0 then return 3 end
    if c >= 0xF0 and c < 0xF8 then return 4 end
    return 1
end
T.utf8Length = utf8Length

--- Codepoint at byte position i and the position after it.
local function nextCodepoint(s, i)
    local c = sbyte(s, i)
    local len = utf8Length(s, i)
    local v = c
    if len == 2 then v = c % 0x20 elseif len == 3 then v = c % 0x10 elseif len == 4 then v = c % 0x08 end
    for k = 1, len - 1 do
        local b = sbyte(s, i + k) or 0x80
        v = v * 64 + (b % 0x40)
    end
    return v, i + len
end
T.nextCodepoint = nextCodepoint

function T.codepointCount(s)
    local n, i = 0, 1
    while i <= #s do
        local cp
        cp, i = nextCodepoint(s, i)
        if cp == 0 then break end
        n = n + 1
    end
    return n
end

--- Bytes occupied by the first `count` codepoints of s.
function T.bytesForCodepoints(s, count)
    local i = 1
    local seen = 0
    while seen < count and i <= #s do
        local cp
        cp, i = nextCodepoint(s, i)
        if cp == 0 then break end
        seen = seen + 1
    end
    return i - 1
end

-- Scripts and kinsoku -----------------------------------------------------------------------

--- Full width and written without spaces, so a line may break beside it. Hangul is deliberately absent.
local function isWideScript(cp)
    return (cp >= 0x3000 and cp <= 0x303F) or (cp >= 0x3040 and cp <= 0x30FF) or (cp >= 0x31F0 and cp <= 0x31FF)
        or (cp >= 0x2E80 and cp <= 0x2FDF) or (cp >= 0x3400 and cp <= 0x4DBF) or (cp >= 0x4E00 and cp <= 0x9FFF)
        or (cp >= 0xF900 and cp <= 0xFAFF) or (cp >= 0xFF00 and cp <= 0xFFEF)
end
T.isWideScript = isWideScript

local NO_START = {}
for _i, cp in ipairs({ 0x3001, 0x3002, 0xFF0C, 0xFF0E, 0xFF1A, 0xFF1B, 0xFF01, 0xFF1F, 0x300D, 0x300F, 0xFF09,
    0x3009, 0x300B, 0x3011, 0xFF3D, 0xFF5D, 0x30FC, 0x3005, 0x309D, 0x309E }) do NO_START[cp] = true end
local NO_END = {}
for _i, cp in ipairs({ 0x300C, 0x300E, 0xFF08, 0x3008, 0x300A, 0x3010, 0x3014, 0xFF3B, 0xFF5B, 0x2018, 0x201C,
    0xFF04, 0xFFE5, 0xFF03 }) do NO_END[cp] = true end

local function isProhibitedLineStart(cp) return NO_START[cp] == true end
local function isProhibitedLineEnd(cp) return NO_END[cp] == true end
T.isProhibitedLineStart, T.isProhibitedLineEnd = isProhibitedLineStart, isProhibitedLineEnd

--- A space or a newline, or wide script.
local function isBreakable(cp) return cp == 32 or cp == 10 or isWideScript(cp) end
T.isBreakable = isBreakable

local function lastCodepoint(s)
    if s == "" then return 0 end
    local start = #s
    while start > 1 and (sbyte(s, start) % 0x100) >= 0x80 and (sbyte(s, start) < 0xC0) do start = start - 1 end
    local cp = nextCodepoint(s, start)
    return cp
end

-- Ruby ---------------------------------------------------------------------------------------

--- Calls fn({ base, ruby (nil for plain text), codepoints }) for each segment. Malformed markers are plain.
local function forEachRubySegment(text, fn)
    if not text then return end
    local n = #text
    local p = 1
    local plain_start = 1
    local function flushPlain(stop)   -- stop: exclusive end position
        if stop <= plain_start then return end
        local base = ssub(text, plain_start, stop - 1)
        fn({ base = base, codepoints = T.codepointCount(base) })
    end
    while p <= n do
        if sbyte(text, p) ~= RS then
            p = p + 1
        else
            local sep = p + 1
            while sep <= n do
                local b = sbyte(text, sep)
                if b == RSEP or b == RS then break end
                sep = sep + 1
            end
            if sbyte(text, sep) ~= RSEP then
                p = p + 1
            else
                local stop = sep + 1
                while stop <= n do
                    local b = sbyte(text, stop)
                    if b == RE or b == RS then break end
                    stop = stop + 1
                end
                if sbyte(text, stop) ~= RE then
                    p = p + 1
                else
                    flushPlain(p)
                    local base = ssub(text, p + 1, sep - 1)
                    fn({ base = base, ruby = ssub(text, sep + 1, stop - 1), codepoints = T.codepointCount(base) })
                    p = stop + 1
                    plain_start = p
                end
            end
        end
    end
    flushPlain(n + 1)
end
T.forEachRubySegment = forEachRubySegment

function T.hasRuby(text)
    local found = false
    forEachRubySegment(text, function(seg) if seg.ruby then found = true end end)
    return found
end

--- Splits into a list of segments.
function T.rubySegments(text)
    local list = {}
    forEachRubySegment(text, function(seg) list[#list + 1] = seg end)
    return list
end

-- Width of one segment: the wider of its base and its reading (the narrower is centred).
local function segmentWidth(seg, measureBase, measureRuby)
    local bw = measureBase(seg.base)
    if not seg.ruby then return bw end
    local rw = measureRuby(seg.ruby)
    return bw > rw and bw or rw
end

local function measureRubyText(text, measureBase, measureRuby)
    local total = 0
    forEachRubySegment(text, function(seg) total = total + segmentWidth(seg, measureBase, measureRuby) end)
    return total
end

-- Wrapping -------------------------------------------------------------------------------------

T.LINE_BYTES = 256

--[[--
Breaks text into lines no wider than max_width. emit({ text, startCodepoint, codepoints }) is called per
line. measure(str) gives pixel width. A word wider than the line overhangs unless break_long is set, in
which case it is broken by codepoint at the width; either way flow.overlong is set (so the card can pick
a smaller size first). Kinsoku: a closing mark may not open a line (it overhangs), an opening bracket may
not end one (it moves down). Explicit newlines are hard breaks and still count as codepoints.
]]
function T.wrapText(text, max_width, measure, emit, break_long, flow)
    if not text or text == "" then return end
    local LB = T.LINE_BYTES
    local n = #text
    local line = ""
    local line_start_cp, cp_index = 0, 0
    local last_unit_offset, last_unit_src, last_unit_cp = 0, nil, 0

    local function flush()
        if #line == 0 then return end
        emit({ text = line, startCodepoint = line_start_cp, codepoints = cp_index - line_start_cp })
        line = ""
        line_start_cp = cp_index
        last_unit_offset, last_unit_src, last_unit_cp = 0, nil, 0
    end

    local p = 1
    while p <= n do
        local unit_end = p
        local unit_cps = -1
        if sbyte(text, p) == RS then
            local e = p
            while e <= n and sbyte(text, e) ~= RE do e = e + 1 end
            if e <= n then
                unit_end = e + 1
                unit_cps = 0
                local first = true
                forEachRubySegment(ssub(text, p, e), function(seg)
                    if first then unit_cps = seg.codepoints; first = false end
                end)
            end
        end
        if unit_end == p then
            local cp, nxt = nextCodepoint(text, p)
            unit_end = nxt
            if not isBreakable(cp) then
                while unit_end <= n do
                    if sbyte(text, unit_end) == RS then break end
                    local c2, n2 = nextCodepoint(text, unit_end)
                    if isBreakable(c2) then break end
                    unit_end = n2
                end
            end
        end
        local unit_bytes = unit_end - p
        if unit_bytes <= 0 then break end

        if sbyte(text, p) == 10 then
            flush()
            cp_index = cp_index + 1
            line_start_cp = line_start_cp + 1
            p = p + 1
        else
            local unit = ssub(text, p, unit_end - 1)
            local too_wide = false
            if (break_long or flow) and #line == 0 and sbyte(text, p) ~= RS and unit_bytes < LB then
                if measure(unit) > max_width then
                    if flow then flow.overlong = true end
                    too_wide = break_long and true or false
                end
            end

            if unit_bytes >= LB or too_wide then
                -- No break in it and longer than a line: break by codepoint.
                flush()
                local taken = 0
                local q = p
                while q <= n do
                    local at = q
                    local c
                    c, q = nextCodepoint(text, q)
                    if c == 0 then break end
                    local width = q - at
                    if taken + width >= LB then break end
                    local cand = ssub(text, p, at + width - 1)
                    if taken > 0 and measure(cand) > max_width then
                        if flow then flow.overlong = true end
                        break
                    end
                    taken = taken + width
                end
                if taken == 0 then break end
                unit_end = p + taken
                unit_bytes = taken
                unit = ssub(text, p, unit_end - 1)
            end

            local advance = true
            if #line > 0 and #line + unit_bytes < LB then
                local cand = line .. unit
                if sbyte(text, p) ~= RS and measure(cand) > max_width and isProhibitedLineStart((nextCodepoint(text, p))) then
                    -- Kinsoku: it stays on this line, one character of overhang.
                    line = cand
                    cp_index = cp_index + 1
                    p = unit_end
                    advance = false
                elseif measure(cand) > max_width then
                    if last_unit_src and last_unit_offset > 0
                        and isProhibitedLineEnd(lastCodepoint(ssub(line, last_unit_offset + 1))) then
                        -- This line must not end on an opening bracket: take that unit back down.
                        line = ssub(line, 1, last_unit_offset)
                        cp_index = cp_index - last_unit_cp
                        p = last_unit_src
                        flush()
                    else
                        flush()
                        -- A leading space after a break IS the break (it still counts as a codepoint).
                        while sbyte(text, p) == 32 do
                            p = p + 1
                            cp_index = cp_index + 1
                            line_start_cp = line_start_cp + 1
                        end
                    end
                    advance = false
                else
                    line = cand
                end
            elseif #line + unit_bytes >= LB then
                flush()
                advance = false
            else
                line = unit
            end

            if advance then
                local ucp = unit_cps
                if ucp < 0 then ucp = T.codepointCount(unit) end
                last_unit_offset = #line - unit_bytes
                last_unit_src = p
                last_unit_cp = ucp
                cp_index = cp_index + ucp
                p = unit_end
            end
        end
    end
    flush()
end

--- The part of the codepoint run [start, start+len) on a line, relative to the line: from, to (or nil).
local function spanOnLine(line_start, line_cps, span_start, span_len)
    if span_len <= 0 then return nil end
    local span_end = span_start + span_len
    local line_end = line_start + line_cps
    local from = span_start > line_start and span_start - line_start or 0
    local to = (span_end < line_end and span_end or line_end) - line_start
    if to > from then return from, to end
    return nil
end
T.spanOnLine = spanOnLine

-- Pages --------------------------------------------------------------------------------------------

local TextPages = {}
TextPages.__index = TextPages

function T.newPages()
    return setmetatable({ top = 0, height = 0, selected = 0, total = 1, last = -1, rule = -1 }, TextPages)
end

function TextPages:paging() return self.height > 0 end
function TextPages:pageOf(y)
    if self:paging() and y > self.top then return math.floor((y - self.top) / self.height) end
    return 0
end
function TextPages:count() return self.last < 0 and 1 or self.last + 1 end

--- Where a line `advance` tall that would start at y actually starts (a line is never split).
function TextPages:placeLine(y, advance)
    if not self:paging() then return y end
    local offset = (y - self.top) % self.height
    if offset > 0 and offset + advance > self.height then
        if self:pageOf(y) > self.last then y = y - offset else y = y + self.height - offset end
    end
    if self:pageOf(y) > self.last then self.last = self:pageOf(y) end
    return y
end

function TextPages:startPage(y)
    if not self:paging() then return y end
    local offset = (y - self.top) % self.height
    if offset > 0 then
        if self:pageOf(y) > self.last then y = y - offset else y = y + self.height - offset end
    end
    return y
end

function TextPages:visible(y) return not self:paging() or self:pageOf(y) == self.selected end
function TextPages:screenY(y)
    if self:paging() then return self.top + (y - self.top) % self.height end
    return y
end

function T.newFlow()
    local flow = { pages = T.newPages(), break_long = false, overlong = false, marking = false, mark_page = -1,
        mark_y = -1, mark_room = -1, break_at_mark = false, line_end = 0 }
    function flow:settleMarkBreak()
        if not self.pages:paging() or self.mark_y < 0 or self.mark_room < 0 then return end
        local answer = self.line_end - self.mark_y
        self.break_at_mark = not (answer <= self.mark_room or self.mark_room * 3 >= self.pages.height)
    end
    return flow
end

--[[--
Draws text centred, wrapped, with the codepoint run [span_start, span_start+span_len) underlined.
Returns the y below the last line. With measure_only nothing is drawn. flow (optional) pages the text:
y and the return value are then positions on the endless page and only lines on pages.selected are
drawn. ruby_font (optional) is the font for readings; without it readings are measured as nothing.
`bottom` is the lowest screen row a line may reach; a line past it is not drawn and flow.clipped is set.
]]
function T.drawWrapped(target, font, y, max_width, text, span_start, span_len, measure_only, ruby_font, bottom, flow)
    if not text or text == "" then return y end
    bottom = bottom or math.huge
    local line_height = target.textHeight(font)
    local ruby_height = ruby_font and target.textHeight(ruby_font) or 0
    local measureBase = function(s) return target.textWidth(font, s) end
    local measureRuby = function(s) return ruby_font and target.textWidth(ruby_font, s) or 0 end
    local measureLine = function(s) return measureRubyText(s, measureBase, measureRuby) end
    local pages = flow and flow.pages:paging() and flow.pages or nil
    local u = 1

    local function emit(laid)
        local above = (ruby_font and T.hasRuby(laid.text)) and ruby_height or 0
        local first_marked = flow and flow.marking and flow.mark_page < 0
        if pages and first_marked and (pages.last > 0 or flow.break_at_mark) then
            y = pages:startPage(y)
        elseif pages and first_marked then
            flow.mark_y = y
            flow.mark_room = pages.height - (y - pages.top) % pages.height
        end
        if pages then y = pages:placeLine(y, above + line_height) end
        if first_marked then flow.mark_page = flow.pages:pageOf(y) end
        local draw_y = pages and pages:screenY(y) or y
        local shown = not pages or pages:visible(y)
        if pages and pages.rule >= 0 then
            -- The rule between two fields, only on the page that also holds the line under it.
            if not measure_only and shown and pages.rule < y and pages:pageOf(pages.rule) == pages:pageOf(y) then
                target.fillRect(math.floor((target.width - max_width) / 2), pages:screenY(pages.rule), max_width, target.rule or 1)
            end
            pages.rule = -1
        end
        local past = shown and draw_y + above + line_height > bottom
        if past and flow then flow.clipped = true end
        if not measure_only and not past and shown then
            local total_width = measureLine(laid.text)
            local x = math.floor((target.width - total_width) / 2)
            local cp = laid.startCodepoint
            forEachRubySegment(laid.text, function(seg)
                local width = segmentWidth(seg, measureBase, measureRuby)
                local base_w = target.textWidth(font, seg.base)
                local base_x = x + math.floor((width - base_w) / 2)
                target.drawText(font, base_x, draw_y + above, seg.base)
                local from, to = spanOnLine(cp, seg.codepoints, span_start or 0, span_len or 0)
                if from then
                    local pre = ssub(seg.base, 1, T.bytesForCodepoints(seg.base, from))
                    local upto = ssub(seg.base, 1, T.bytesForCodepoints(seg.base, to))
                    local x0 = base_x + target.textWidth(font, pre)
                    local x1 = base_x + target.textWidth(font, upto)
                    if x1 > x0 then
                        target.fillRect(x0, draw_y + above + line_height - (target.underlineOffset or 2), x1 - x0, target.underlineThickness or 1)
                    end
                end
                if seg.ruby and ruby_font then
                    local rw = target.textWidth(ruby_font, seg.ruby)
                    target.drawText(ruby_font, x + math.floor((width - rw) / 2), draw_y, seg.ruby)
                end
                x = x + width
                cp = cp + seg.codepoints
            end)
        end
        y = y + line_height + above
        if flow then flow.line_end = y end
    end
    T.wrapText(text, max_width, measureLine, emit, flow and flow.break_long, flow)
    return y
end

--- Would this font draw text as the wrap lays it out: something painted, no run wider than the line?
function T.fitsAsDrawn(font, text, max_width, measure)
    if not text then return false end
    local run = {}
    local painted = 0
    local fits = true
    local function runFits()
        if #run == 0 then return true end
        local s = table.concat(run)
        run = {}
        local w = measure(font, s)
        painted = painted + w
        return w <= max_width
    end
    forEachRubySegment(text, function(seg)
        if not fits then return end
        local i, base = 1, seg.base
        while i <= #base do
            local at = i
            local cp
            cp, i = nextCodepoint(base, i)
            if cp == 0 then break end
            local ch = ssub(base, at, i - 1)
            if isBreakable(cp) then
                if not runFits() then fits = false; return end
                run[#run + 1] = ch
                if not runFits() then fits = false; return end
            else
                run[#run + 1] = ch
            end
        end
        if seg.ruby and not runFits() then fits = false end
    end)
    if not fits then return false end
    if not runFits() then return false end
    return painted > 0
end

-- Input routing ----------------------------------------------------------------------------------------

T.ANSWER_START_PAGE = -1

--- The page actually shown for a held page: ANSWER_START_PAGE resolves to where the answer begins.
function T.resolveCardPage(held, answer_start, pages)
    local last = pages > 1 and pages - 1 or 0
    local page = held == T.ANSWER_START_PAGE and answer_start or held
    return page < 0 and 0 or (page > last and last or page)
end

--[[--
What an input does on the review screen (StudyPaging.h). state = { answer, page, pages, can_undo, has_photo }.
input: "key_next" | "key_prev" | "swipe_next" | "swipe_prev" | "pager_next" | "pager_prev" | "pager" | "body" | "footer".
Returns { action = "none"|"turn"|"reveal"|"undo"|"grade"|"photo", page, rating }.
Grading is only ever a tap on the four buttons: no page turn grades a card.
]]
function T.routeCardInput(state, input, footer_slot)
    footer_slot = footer_slot or 0
    local last = state.pages > 1 and state.pages - 1 or 0
    local page = state.page < 0 and 0 or (state.page > last and last or state.page)
    local out = { action = "none", page = page, rating = 0 }
    local function turn(to)
        if to < 0 or to > last or to == page then return end
        out.action, out.page = "turn", to
    end
    local function reveal() out.action, out.page = "reveal", T.ANSWER_START_PAGE end

    if input == "key_next" then
        if page < last then turn(page + 1) elseif not state.answer then reveal() end
    elseif input == "key_prev" then
        if page > 0 then turn(page - 1) elseif not state.answer and last == 0 then reveal() end
    elseif input == "swipe_next" or input == "pager_next" then
        turn(page + 1)
    elseif input == "swipe_prev" or input == "pager_prev" then
        turn(page - 1)
    elseif input == "pager" then
        -- taken, does nothing
    elseif input == "body" then
        if not state.answer then reveal() elseif state.has_photo then out.action = "photo" end
    elseif input == "footer" then
        if not state.answer then
            if state.can_undo and footer_slot == 0 then out.action = "undo" else reveal() end
        else
            out.action = "grade"
            local slot = footer_slot < 0 and 0 or (footer_slot > 3 and 3 or footer_slot)
            out.rating = slot + 1
        end
    end
    return out
end

return T
