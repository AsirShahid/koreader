--[[--
A hold on part of a hyphenated term looks up the whole term, and a drag that stays inside one term does too.

KOReader's word under the finger ends at a hyphen: a hold on "HLA-A3" selects "HLA", "-" or "A3". To look the
term up the reader had to drag from one half to the other, and a drag is a text selection, which gets the
highlight menu, so the dictionary was one more tap (Asir, Dec 17: "This should've automatically opened the
dictionary", and "because of the hyphen, doing a quick single press is difficult? I have to press and then
drag").

Two rules, both on the open book's ReaderHighlight:

  1. Hold. When the held word is one part of a hyphen-joined term (letters and digits joined by "-", U+2010 or
     U+2011, no space) and a dictionary of this book has an entry for the whole term, the whole term is selected
     (it greys while the finger is still down) and looked up. The term is read inside its own paragraph, list item
     or cell only (through links and other inline elements, never across into the next block). When no dictionary knows the whole term the hold
     is KOReader's own: "well" in "well-lit" still looks up "well". The question costs one exact sdcv lookup and
     is only asked for hyphenated terms.
  2. Drag. A selection that holds no space is one word, however the finger got there: it opens the dictionary
     as a held word does. A selection of two words or more gets the menu as before.

KOReader's own choices still apply to both: "Dictionary on single word selection" off, or a very long press,
gives the highlight menu. Nothing of the text goes to the log, only lengths.
]]
local logger = require("logger")
local UIManager = require("ui/uimanager")

local WordHold = {
    MAX_CHARS = 48, -- a term longer than this is not looked for
}

local JOINERS = { ["-"] = true, ["\226\128\144"] = true, ["\226\128\145"] = true } -- "-", U+2010, U+2011

-- One UTF-8 character that can be part of a term: a letter or a digit (any script), not a space, not punctuation.
local function isWordChar(ch)
    local b1, b2 = ch:byte(1, 2)
    if not b1 then return false end
    if b1 < 0x80 then return ch:match("^[%w]$") ~= nil end
    if b1 == 0xC2 and b2 and b2 <= 0xBF and b2 >= 0xA0 and b2 ~= 0xB5 and b2 ~= 0xAA and b2 ~= 0xBA then
        return false -- U+00A0..U+00BF: no-break space, signs and marks (micro sign and the ordinals are letters)
    end
    if b1 == 0xE2 and b2 and (b2 == 0x80 or b2 == 0x81) then return false end -- U+2000..U+207F: spaces, dashes, quotes
    if b1 == 0xE2 and b2 and (b2 == 0x86 or b2 == 0x87) then return false end -- U+2190..U+21FF: arrows
    return true
end

local function chars(text)
    local out = {}
    for ch in text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do out[#out + 1] = ch end
    return out
end

--- True when `text` is one word for the dictionary: no space in it, some letter or digit, not too long.
function WordHold.oneToken(text)
    if type(text) ~= "string" then return false end
    local list = chars(text)
    if #list == 0 or #list > WordHold.MAX_CHARS then return false end
    local has_word = false
    for _i, ch in ipairs(list) do
        if ch:match("^%s$") or ch == "\194\160" or ch == "\226\128\175" or ch == "\226\128\137" then return false end
        if isWordChar(ch) then has_word = true end
    end
    return has_word
end

-- Elements that sit inside a line of text. Anything else in an XPointer is a block: a paragraph, a list item, a cell.
local INLINE = {}
for tag in ("a span b i em strong sub sup u small big mark abbr cite code font s q dfn kbd var ins del tt"):gmatch("%a+") do
    INLINE[tag] = true
end

-- The block an XPointer's text is in: the XPointer without its text node, its offset and the inline elements
-- around it. Nil when it does not point into text.
local function block(xp)
    local path = type(xp) == "string" and xp:match("^(.*)/text%(%)%[?%d*%]?%.%d+$") or nil
    while path do
        local parent, tag = path:match("^(.*)/([%w]+)%[?%d*%]?$")
        if not parent or not INLINE[tag:lower()] then break end
        path = parent
    end
    return path
end

-- The character after (dir = 1) or before (dir = -1) `xp` and the position past it, inside the same block only.
-- Where one element ends and the next begins crengine first gives an empty step: inside a line ("HLA" in a
-- link, "-DR5" after it) the walk goes on, into another list item or paragraph it stops, so the last word of
-- the item above is never read into the term.
local function step(doc, xp, dir)
    local home, cur = block(xp), xp
    if not home then return nil end
    for _try = 1, 4 do
        local nxt = dir > 0 and doc:getNextVisibleChar(cur) or doc:getPrevVisibleChar(cur)
        if not nxt or nxt == cur or block(nxt) ~= home then return nil end
        local ch = dir > 0 and doc:getTextFromXPointers(cur, nxt) or doc:getTextFromXPointers(nxt, cur)
        if ch and ch ~= "" then
            if #chars(ch) ~= 1 then return nil end
            return ch, nxt
        end
        cur = nxt
    end
    return nil
end

--- The hyphen-joined term around the word at pos0..pos1: text, start, end. Nil when the word stands alone.
function WordHold.term(doc, pos0, pos1, word)
    local list = chars(word)
    if #list == 0 then return nil end
    for _i, ch in ipairs(list) do
        if not (isWordChar(ch) or JOINERS[ch]) then return nil end
    end
    local n = #list
    -- To the right, then to the left; `good` is the last place the term may end (after a letter or digit).
    local function walk(from, dir, edge_is_word)
        local got, pos = {}, from
        local good_n, good_pos = (edge_is_word and 0 or nil), (edge_is_word and from or nil)
        while n + #got < WordHold.MAX_CHARS do
            local ch, nxt = step(doc, pos, dir)
            if not ch or not (isWordChar(ch) or JOINERS[ch]) then break end
            got[#got + 1] = ch
            pos = nxt
            if isWordChar(ch) then good_n, good_pos = #got, pos end
        end
        if not good_n then return nil end
        local text = {}
        for i = 1, good_n do text[i] = got[i] end
        return text, good_pos
    end
    local right, p1 = walk(pos1, 1, isWordChar(list[#list]))
    if not right then return nil end
    n = n + #right
    local left, p0 = walk(pos0, -1, isWordChar(list[1]))
    if not left then return nil end
    if #left == 0 and #right == 0 then return nil end
    local parts = {}
    for i = #left, 1, -1 do parts[#parts + 1] = left[i] end
    parts[#parts + 1] = word
    for i = 1, #right do parts[#parts + 1] = right[i] end
    local text = table.concat(parts)
    local joined = false
    for _i, ch in ipairs(chars(text)) do
        if JOINERS[ch] then joined = true break end
    end
    if not joined then return nil end
    return text, p0, p1
end

--- The form of `term` a dictionary of this book has an entry for (the term itself, or with plain hyphens), or nil.
function WordHold.known(rd, term)
    local forms = { term }
    local plain = term:gsub("\226\128[\144\145]", "-")
    if plain ~= term then forms[2] = plain end
    for _i, form in ipairs(forms) do
        local ok, res = pcall(rd.startSdcv, rd, form, rd.enabled_dict_names, false)
        if ok and type(res) == "table" and not res.lookup_cancelled and res[1] and not res[1].no_result
            and res[1].dict ~= "" then
            return form
        end
    end
    return nil
end

-- After KOReader has selected the held word: the whole term instead, when a dictionary knows it.
local function widen(hl)
    local doc, st = hl.ui.document, hl.selected_text
    if not (hl.ui.rolling and doc and st and type(st.pos0) == "string" and type(st.pos1) == "string") then return end
    local rd = hl.ui.dictionary
    if not (rd and type(rd.startSdcv) == "function") then return end
    if G_reader_settings:isTrue("highlight_action_on_single_word") then return end -- a held word is not looked up
    local term, p0, p1 = WordHold.term(doc, st.pos0, st.pos1, st.text or "")
    local form = term and WordHold.known(rd, term)
    if not form then
        -- Reading the neighbours dropped crengine's selection: the held word is drawn again.
        doc:getTextFromXPointers(st.pos0, st.pos1, true)
        return
    end
    local boxes = doc:getScreenBoxesFromPositions(p0, p1, true)
    if not boxes or #boxes == 0 then
        doc:getTextFromXPointers(st.pos0, st.pos1, true)
        return
    end
    doc:getTextFromXPointers(p0, p1, true)
    hl.selected_text = { text = form, pos0 = p0, pos1 = p1, sboxes = boxes }
    hl.selected_text_start_xpointer = p0
    UIManager:setDirty(hl.dialog, "ui")
    logger.info(string.format("CrossPlay WORDHOLD: whole term selected (%d characters, held part %d)",
        #chars(form), #chars(st.text or "")))
end

--- Hooks the open book's ReaderHighlight. Safe to call again for the same book.
function WordHold.install(ui)
    local hl = ui and ui.highlight
    if not (hl and type(hl.onHold) == "function" and type(hl.onHoldRelease) == "function") then return false end
    if hl._cp_wordhold then return true end
    hl._cp_wordhold = true
    local hold, release = hl.onHold, hl.onHoldRelease
    hl.onHold = function(self, arg, ges)
        local ret = hold(self, arg, ges)
        if ret and self.is_word_selection and self.selected_text then
            local ok, err = pcall(widen, self)
            if not ok then logger.warn("CrossPlay WORDHOLD: " .. tostring(err)) end
        end
        return ret
    end
    hl.onHoldRelease = function(self, arg, ges)
        local from_keys = ges and ges.from_keyselection or false
        if not self.clear_id and not self.select_mode and not self.is_word_selection and self.hold_pos
            and (self._hold_from_keyselection == nil or self._hold_from_keyselection == from_keys)
            and self.selected_text and WordHold.oneToken(self.selected_text.text) then
            self.is_word_selection = true -- a drag inside one word: KOReader's single-word rules decide
        end
        return release(self, arg, ges)
    end
    return true
end

return WordHold
