--[[--
The card face: layout of a vocabulary or cloze card, the size ladder, the paging decision and the
pager controls. Port of drawCard / layoutVocabCard / layoutClozeCard in CrossPlay's StudyActivity.cpp.

Pure Lua. All drawing goes through the `target` of text.lua (width, textWidth, textHeight, drawText,
fillRect) plus `target.unit` (pixels per design pixel, for gaps) and `target.margin`.

Fonts are role keys, "<role>|<step>" or "<role>|t" (tiny): the target decides what that looks like.
Roles: headword, reading, meaning, small, sentence, cloze. Sizes step down the ladder (4 steps) while a
face does not fit; a word wider than a line even at the last step gets the tiny size when that holds it
whole, else it is broken at the edge. A face still too long for the body is read a page at a time.

Faces (from the C++):
  vocabulary  headword; on the answer: reading, meaning, part of speech; the sentence (answer side, or
              question side too when the deck says so) under a rule, its reading and meaning below;
              the card's own record (SEEN, LAPSED, NOW) at the foot of the answer.
  cloze       the question text with this hole as [...]; on the answer the filled text, hole underlined,
              Back Extra under a rule.
]]

local Text = require("shelf/items/study/text")

local Face = {}

Face.MAX_STEP = 3
Face.LADDER = { 1, 0.85, 0.72, 0.62 }
Face.TINY = 0.5
Face.PAGER_BAND = 56         -- design pixels
Face.PAGER_WIDTH, Face.PAGER_HEIGHT, Face.PAGER_ARROW = 230, 40, 64

local function key(role, step, tiny) return role .. "|" .. (tiny and "t" or tostring(step)) end

--- Splits a key made by this module: role, step (number), tiny (bool).
function Face.parseKey(k)
    local role, rest = k:match("^([^|]+)|(.*)$")
    if rest == "t" then return role, Face.MAX_STEP, true end
    return role, tonumber(rest) or 0, false
end

--- Ruby (reading) font key for a base font key: the reading is drawn smaller.
function Face.rubyKey(k) return "ruby@" .. k end

--[[--
Lays out (and draws) one face of a card.
ctx = {
  target, note, answer (bool), card (current CardState, for the record line), interval_text (string or nil),
  sentence_on_question (bool), body = { x, y, w, h }, page (held page: number or Text.ANSWER_START_PAGE),
  draw = true | false (false: only measure, return the paging decision),
}
Returns { pages, start_page, page, step, tiny, clipped }.
]]
function Face.render(ctx)
    local target, note, body = ctx.target, ctx.note, ctx.body
    local u = target.unit or 1
    local function S(n) return math.floor(n * u + 0.5) end
    local margin = target.margin or S(8)
    local inset = S(8)
    local max_width = target.width - 2 * margin
    local answer = ctx.answer
    local flow = Text.newFlow()
    local step, tiny = 0, false
    local clip_bottom = math.huge

    local function sized(role) return key(role, step, tiny) end
    local function ruby(role) return Face.rubyKey(sized(role)) end

    local function wrapped(role, y, text, measure_only, span_start, span_len)
        return Text.drawWrapped(target, sized(role), y, max_width, text, span_start or 0, span_len or 0, measure_only,
            ruby(role), clip_bottom, flow)
    end

    local function fieldRule(y, measure_only)
        if flow.pages:paging() then flow.pages.rule = y; return end
        if not measure_only then target.fillRect(margin, y, max_width, target.rule or 1) end
    end

    local function layoutVocab(area, measure_only)
        local y = area.y + inset
        y = wrapped("headword", y, note.headword, measure_only)
        flow.marking = answer
        if answer then
            y = y + S(6)
            y = wrapped("reading", y, note.reading, measure_only)
            y = y + S(2)
            y = wrapped("meaning", y, note.meaning, measure_only)
            y = wrapped("small", y, note.part_of_speech, measure_only)
        end
        if note.sentence ~= "" and (answer or ctx.sentence_on_question) then
            y = y + S(20)
            fieldRule(y, measure_only)
            y = y + S(20)
            if answer then
                flow.marking = not ctx.sentence_on_question
                y = wrapped("sentence", y, note.sentence, measure_only, note.emphasis_offset, note.emphasis_length)
                flow.marking = true
            else
                y = wrapped("sentence", y, note.sentence, measure_only)
            end
            if answer then
                y = y + S(6)
                y = wrapped("meaning", y, note.sentence_reading, measure_only)
                y = y + S(2)
                y = wrapped("meaning", y, note.sentence_meaning, measure_only)
            end
        end
        if answer and not measure_only and ctx.card then
            local record
            if ctx.card.stability > 0 and ctx.card.difficulty > 0 then
                record = string.format("SEEN %d   LAPSED %d   NOW %s", ctx.card.reps, ctx.card.lapses, ctx.interval_text or "")
            else
                record = "NEW CARD"
            end
            local small = sized("small")
            local rw = target.textWidth(small, record)
            local record_y = area.y + area.h - target.textHeight(small) - margin
            local pages = flow.pages
            local last_page = not pages:paging() or pages.selected == pages.total - 1
            local stop = pages:paging() and y - pages.selected * pages.height or y
            -- Only if it clears the sentence.
            if last_page and record_y > stop + S(12) then
                target.drawText(small, math.floor((target.width - rw) / 2), record_y, record)
            end
        end
        return y
    end

    local function layoutCloze(area, measure_only)
        local y = area.y + inset
        if answer then
            y = wrapped("cloze", y, note.sentence, measure_only, note.emphasis_offset, note.emphasis_length)
            if note.meaning ~= "" then
                y = y + S(20)
                fieldRule(y, measure_only)
                y = y + S(20)
                y = wrapped("meaning", y, note.meaning, measure_only)
            end
        else
            y = wrapped("cloze", y, note.cloze_question, measure_only)
        end
        return y
    end

    local function layout(area, measure_only)
        flow.marking = false
        flow.mark_page = -1
        return note.is_cloze and layoutCloze(area, measure_only) or layoutVocab(area, measure_only)
    end

    -- Fit before drawing: step down the ladder while it would run past the foot or hold a too-wide word.
    local bottom = body.y + body.h - margin
    local end_y
    step = 0
    while true do
        flow.overlong = false
        flow.line_end = 0
        end_y = layout(body, true)
        if (end_y <= bottom and not flow.overlong) or step == Face.MAX_STEP then break end
        step = step + 1
    end
    if flow.overlong then
        -- A word wider than a line even at the last step: the tiny size when that holds it whole,
        -- else the last step again with the word broken at the width.
        tiny = true
        flow.overlong = false
        layout(body, true)
        tiny = not flow.overlong
        flow.break_long = true
        flow.line_end = 0
        layout(body, true)
    end

    -- Longer than the body even so: the pager takes the foot and the face flows onto pages.
    local area = body
    local foot = bottom
    local pages = 1
    local pager_band = S(Face.PAGER_BAND)
    if flow.line_end > bottom then
        area = { x = body.x, y = body.y, w = body.w, h = body.h - pager_band }
        foot = area.y + area.h - S(6)
        flow.pages.top = body.y + inset
        flow.pages.height = foot - flow.pages.top
        layout(area, true)
        flow:settleMarkBreak()
        if flow.break_at_mark then
            flow.pages.last = -1
            flow.pages.rule = -1
            flow.line_end = 0
            layout(area, true)
        end
        pages = flow.pages:count()
        if pages <= 1 then
            flow.pages = Text.newPages()
            area = body
            foot = bottom
            pages = 1
        end
    end
    local start = (pages > 1 and flow.mark_page > 0) and flow.mark_page or 0
    flow.pages.total = pages
    local page = Text.resolveCardPage(ctx.page or 0, start, pages)
    flow.pages.selected = page
    flow.pages.last = -1
    flow.pages.rule = -1

    local clipped = false
    if ctx.draw ~= false then
        clip_bottom = foot
        flow.clipped = false
        layout(area, false)
        clip_bottom = math.huge
        clipped = flow.clipped or false
        if clipped then
            local more = "\u{2026}"
            local mk = sized("meaning")
            target.drawText(mk, math.floor((target.width - target.textWidth(mk, more)) / 2), foot - target.textHeight(mk) + S(4), more)
        end
    end
    return { pages = pages, start_page = start, page = page, step = step, tiny = tiny, clipped = clipped }
end

-- The pager under a card longer than one screen: "< 2 / 3 >" -----------------------------------------------

--- Layout for a body rect { x, y, w, h }: band (the foot of the body), pill, previous / next tap targets.
function Face.pagerLayout(body, unit)
    local function S(n) return math.floor(n * (unit or 1) + 0.5) end
    local band_h = S(Face.PAGER_BAND)
    local band = { x = body.x, y = body.y + body.h - band_h, w = body.w, h = band_h }
    local width = math.min(body.w, S(Face.PAGER_WIDTH))
    local pill_h = S(Face.PAGER_HEIGHT)
    local pill = { x = body.x + math.floor((body.w - width) / 2), y = band.y + math.floor((band_h - pill_h) / 2), w = width, h = pill_h }
    local arrow = S(Face.PAGER_ARROW)
    local prev_end, next_start = pill.x + arrow, pill.x + pill.w - arrow
    return {
        band = band, pill = pill, arrow = arrow,
        previous = { x = band.x, y = band.y, w = prev_end - band.x, h = band.h },
        next = { x = next_start, y = band.y, w = band.x + band.w - next_start, h = band.h },
    }
end

local function inside(r, x, y) return x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h end

--- "outside" | "previous" | "next" | "between"
function Face.pagerHit(layout, x, y)
    if not inside(layout.band, x, y) then return "outside" end
    if inside(layout.previous, x, y) then return "previous" end
    if inside(layout.next, x, y) then return "next" end
    return "between"
end

return Face
