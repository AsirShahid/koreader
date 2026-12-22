--[[--
Measurements in a book: a held or selected measurement is shown converted on the first line of the highlight
menu ("8 km = 4.97 mi"). Asir, Dec 22: "I highlight like 8km, 84F, or 5 meters per second or whatever and then it
shows the me the conversions?"

Three hooks on the open book's ReaderHighlight, nothing in KOReader's own files:

  1. onShowHighlightMenu. After KOReader has built its menu, the selection is read (units.lua). A selection of
     several words is read as it is and must be mostly the measurement (a word or two around it is fine; a
     sentence that happens to hold a distance is left alone, so the menu for a highlight or an Anki card is the
     one he knows). A selection of one word is read with the five words before and after it in its own
     paragraph, list item or cell, and the measurement the word is part of counts: "km" in "8 km", the number,
     or the "per" of "5 meters per second". The words are read inside the block only: crengine gives the text
     up to the start of a paragraph with nothing between it and the paragraph above, so a heading "Chapter 4"
     over a line that begins "Miles" would otherwise read as 4 miles.
     When there is a measurement the menu gets it as its title; its buttons are KOReader's, in their places.
  2. lookupDictWord. A held word normally opens the dictionary. When the word is part of a measurement the
     menu of rule 1 opens instead (no dictionary has "8km"); its Dictionary button still looks the word up.
     A unit after a bare "a" or "an" is not taken from the dictionary ("a foot", "a yard").
  3. onHoldRelease only marks that a hold is ending, so rule 2 applies to a held word and never to the menu's
     own Dictionary button.

Off with the Calculator's menu > Conversions in books (setting shelf_units_in_books; nil is on). One log line per
conversion shown: the kind of measurement and how it was found, never the text.
]]

local Units = require("shelf/items/calculator/units")
local logger = require("logger")

local Reader = {
    SETTING = "shelf_units_in_books",
    CONTEXT_WORDS = 5,
    MAX_CHARS = 400, -- a longer selection is not read at all
}

function Reader.enabled()
    return G_reader_settings:nilOrTrue(Reader.SETTING)
end

-- True when the text has a space of any kind in it: more than one word.
local function hasSpace(text)
    return text:find("%s") ~= nil or text:find("\194\160", 1, true) ~= nil or text:find("\226\128\137", 1, true) ~= nil
        or text:find("\226\128\175", 1, true) ~= nil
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

--- The text of up to `words` words before pos0 and after pos1, inside the block the held word is in.
-- Two strings ("" where the block ends there), or nil when the positions do not point into text.
function Reader.neighbours(doc, pos0, pos1, words)
    local home = block(pos0)
    if not home then return nil end
    local from, to = pos0, pos1
    for _i = 1, words do
        local prev = doc:getPrevVisibleWordStart(from)
        if not prev or prev == from or block(prev) ~= home then break end
        from = prev
    end
    for _i = 1, words do
        local nxt = doc:getNextVisibleWordEnd(to)
        if not nxt or nxt == to or block(nxt) ~= home then break end
        to = nxt
    end
    local before = from ~= pos0 and doc:getTextFromXPointers(from, pos0) or ""
    local after = to ~= pos1 and doc:getTextFromXPointers(pos1, to) or ""
    -- Reading the neighbours dropped crengine's selection: the held word is drawn again.
    doc:getTextFromXPointers(pos0, pos1, true)
    return before or "", after or ""
end

--- The conversion lines for what is selected in `hl` (a ReaderHighlight), the measurements they are for, and
-- how they were found ("word" or "selection"). Nil when the selection is not a measurement.
function Reader.lines(hl)
    local st = hl.selected_text
    local text = st and st.text
    if type(text) ~= "string" or #text > Reader.MAX_CHARS then return nil end
    -- (crengine's word under the finger can come with the space after it)
    local trimmed = text:match("^%s*(.-)%s*$")
    if trimmed == "" then return nil end
    if hasSpace(trimmed) then
        local lines, found = Units.selectionLines(trimmed)
        return lines, found, "selection"
    end
    -- One word: with its neighbours, where the book can give them (EPUB and the like; a PDF's word stands alone).
    local before, after
    local doc = hl.ui and hl.ui.document
    if hl.ui and hl.ui.rolling and doc and type(doc.getPrevVisibleWordStart) == "function"
        and type(doc.getNextVisibleWordEnd) == "function" and type(st.pos0) == "string" and type(st.pos1) == "string" then
        local ok, b, a = pcall(Reader.neighbours, doc, st.pos0, st.pos1, Reader.CONTEXT_WORDS)
        if ok then
            before, after = b, a
        else
            pcall(doc.getTextFromXPointers, doc, st.pos0, st.pos1, true)
        end
    end
    local lines, found = Units.heldLines(before, text, after)
    return lines, found, "word"
end

local function kinds(found)
    local seen, out = {}, {}
    for _i, m in ipairs(found or {}) do
        local cat = m.unit and m.unit.cat or "?"
        if not seen[cat] then
            seen[cat] = true
            out[#out + 1] = cat
        end
    end
    return table.concat(out, ", ")
end

--- Hooks the open book's ReaderHighlight. Safe to call again for the same book.
function Reader.install(ui)
    local hl = ui and ui.highlight
    if not (hl and type(hl.onShowHighlightMenu) == "function" and type(hl.lookupDictWord) == "function"
        and type(hl.onHoldRelease) == "function") then
        return false
    end
    if hl._shelf_units then return true end
    hl._shelf_units = true
    local show, lookup, release = hl.onShowHighlightMenu, hl.lookupDictWord, hl.onHoldRelease

    hl.onHoldRelease = function(self, arg, ges)
        self._shelf_units_release = true
        local ok, ret = pcall(release, self, arg, ges)
        self._shelf_units_release = nil
        if not ok then error(ret, 0) end
        return ret
    end

    hl.lookupDictWord = function(self, ...)
        if self._shelf_units_release and Reader.enabled() then
            local ok, lines, found, how = pcall(Reader.lines, self)
            if ok and lines then
                self._shelf_units_found = { lines, found, how }
                self.is_word_selection = false -- as KOReader leaves it when a held word gets the menu (a very long press)
                return self:onShowHighlightMenu()
            elseif not ok then
                logger.warn("Shelf UNITS: could not read the held word: " .. tostring(lines))
            end
        end
        return lookup(self, ...)
    end

    hl.onShowHighlightMenu = function(self, index)
        local ready = self._shelf_units_found
        self._shelf_units_found = nil
        local ret = show(self, index)
        if not Reader.enabled() then return ret end
        local ok, err = pcall(function()
            local lines, found, how
            if ready then lines, found, how = ready[1], ready[2], ready[3] else lines, found, how = Reader.lines(self) end
            local dialog = self.highlight_dialog
            if not (lines and dialog and type(dialog.reinit) == "function") then return end
            -- Built again with a title, before it has been painted: KOReader's buttons stay as they are.
            dialog.title = table.concat(lines, "\n")
            dialog.title_align = "center"
            dialog:reinit()
            logger.info(string.format("Shelf UNITS: shown in the highlight menu (%s; %s; %d line%s)", kinds(found),
                ready and "a held word" or (how == "word" and "one word selected" or "a selection"), #lines, #lines == 1 and "" or "s"))
        end)
        if not ok then logger.warn("Shelf UNITS: " .. tostring(err)) end
        return ret
    end
    return true
end

return Reader
