--[[--
Notes screen. Port of CrossPlay's NotesActivity and NotesScreens, minus the phone web page and the sleep
screen (see main.lua).

Two views:
  deck  a card per note, alphabetical: a black badge with the tick tally and a progress bar for a list, an
        outlined badge with three rules and the first words for a note (a page of words). Tap to open.
  note  a list: tick boxes down the left, tap a row to tick it (written to the file at once), done lines are
        struck through, a "3 left of 4" strip with a bar on top. A page: the text flowing across pages.

Notes are plain Markdown files in <storage root>/notes (see library.lua). Edit text opens KOReader's own
full-screen editor on the whole note.
]]

local Core = require("shelf/items/notes/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local InputDialog = require("ui/widget/inputdialog")
local Library = require("shelf/items/notes/library")
local Store = require("shelf/lib/store")
local UIManager = require("ui/uimanager")
local Font = require("ui/font")
local _ = require("gettext")

local Notes = GameScreen:extend{
    item_id = "notes",
    title = _("Notes"),
    rules = _([[Notes are lists you tick and pages of words. They are saved as plain text files (Markdown) in the "notes" folder of your device, so you can also read and edit them over USB.

The deck lists your notes alphabetically. A black square with a tally is a list: tap a row to tick it, and the tick is saved straight away. A square with three lines is a note: just words.

+ List and + Note make a new one. Add types one item (or line) at a time and keeps the keyboard up, so you can write a whole shopping list in one go; tap Done when finished. Edit opens the whole note in a full-screen editor.

Clear done removes the ticked items from a list. In the menu you can rename a note, turn a list into a note or a note into a list, or delete it (it asks first, and there is no way back).

If a list is longer than one screen, swipe, tap the page strip at the bottom, or use the page buttons.]]),
}

local MARGIN = Draw.S(12)
local STRIP_H = Draw.S(34)   -- the "3 left of 4" strip above a list
local LABEL_H = Draw.S(26)   -- page label at the foot of the body

function Notes:setup()
    local saved = Store.load(self.item_id) or {}
    self.empty_kinds = saved.empty_kinds or {}
    self.lib = Library.new()
    local ok, msg = self.lib:begin()
    if not ok then self.fatal = msg end
    self.view = "deck"
    self.deck_page = 1
    self.note_page = 1
    self.lay_ver = 0
    self:enterDeck()
end

function Notes:save()
    -- Notes are files; what is kept here is the kind chosen for notes that are still empty.
    local keep = {}
    for name, kind in pairs(self.empty_kinds) do
        if self.lib and self.lib:find(name) then keep[name] = kind end
    end
    self.empty_kinds = keep
    Store.save(self.item_id, { empty_kinds = keep })
end

-- Chrome -----------------------------------------------------------------------------------------

function Notes:applyChrome()
    if self.title_bar then
        self:rebuild()
        self:refresh()
    end
end

function Notes:deckStatus()
    local n = self.lib:count()
    if n == 0 then return _("No notes yet") end
    return n == 1 and _("1 note") or string.format(_("%d notes"), n)
end

function Notes:noteStatus()
    if self.truncated then return _("Too large to edit here (read only)") end
    if self.kind == Core.LIST then
        local c = Core.counts(self.parsed)
        if c.marked == 0 then return _("Empty list") end
        return _("List")
    end
    return #self.rows == 0 and _("Empty note") or _("Note")
end

-- Navigation -------------------------------------------------------------------------------------

function Notes:enterDeck()
    self.view = "deck"
    self.name, self.doc, self.parsed, self.rows = nil, nil, nil, nil
    self.lay = nil
    self.deck_page = 1
    if self.lib and not self.fatal then self.lib:scan() end
    self.title = _("Notes")
    self.status = self.fatal and "" or self:deckStatus()
end

function Notes:openDeck()
    self:enterDeck()
    self:applyChrome()
end

function Notes:setDoc(doc, keep_layout)
    self.doc = doc
    self.parsed = Core.parse(doc)
    self.rows = Core.rows(doc, self.parsed)
    self.kind = Core.kindOf(self.parsed, self.empty_kinds[self.name])
    if not keep_layout then
        self.lay = nil
        self.lay_ver = self.lay_ver + 1
    end
end

function Notes:enterNote(name)
    local doc, truncated = self.lib:load(name)
    if not doc then
        self:message(_("That note could not be read."))
        return false
    end
    self.view = "note"
    self.name = name
    self.truncated = truncated
    self.note_page = 1
    self:setDoc(doc)
    self.title = name
    self.status = self:noteStatus()
    return true
end

function Notes:openNote(name)
    if self:enterNote(name) then self:applyChrome() end
end

--- The Back key and the title bar X: from a note go back to the deck, from the deck leave.
function Notes:close()
    if self.view == "note" then
        self:openDeck()
    else
        GameScreen.close(self)
    end
end

-- Writing ----------------------------------------------------------------------------------------

function Notes:canWrite()
    if self.truncated then
        self:message(_("This file is larger than 64 KB, so it is shown read only. Edit it on a computer."))
        return false
    end
    return true
end

--- Saves a new document for the open note. On failure shows why and keeps the old one.
function Notes:commit(doc, keep_layout)
    local ok, msg = self.lib:save(self.name, doc)
    if not ok then
        self:message(msg)
        return false
    end
    self:setDoc(doc, keep_layout)
    return true
end

function Notes:toggleRow(index)
    local row = self.rows[index]
    if not row or not self:canWrite() then return false end
    local doc = Core.toggleRow(self.doc, self.parsed, row)
    if not doc then return false end
    if not self:commit(doc, true) then return false end
    -- the rows (text and count) are unchanged by a tick, so the layout stays
    self.status = self:noteStatus()
    return true
end

function Notes:addLine(text)
    if not self:canWrite() then return false end
    local doc = Core.appendLine(self.doc, text, self.kind)
    if not self:commit(doc) then return false end
    self.empty_kinds[self.name] = nil
    -- show the page the new line begins on
    local w, h = self:bodySize()
    local lay = self:layout(w, h)
    self.note_page = lay.item_page[#self.rows] or #lay.starts
    self.status = self:noteStatus()
    return true
end

function Notes:clearDone()
    local c = Core.counts(self.parsed)
    if c.done == 0 then return end
    if not self:canWrite() then return end
    local doc = Core.clearChecked(self.doc)
    if self:commit(doc) then
        self.note_page = 1
        self.status = self:noteStatus()
        self:rebuild()
        self:refresh()
    end
end

function Notes:switchKind()
    if not self:canWrite() then return end
    local to_page = self.kind == Core.LIST
    local doc, changed
    if to_page then doc, changed = Core.stripMarkers(self.doc) else doc, changed = Core.coerceToList(self.doc) end
    local function apply()
        if changed then
            if not self:commit(doc) then return end
        end
        self.empty_kinds[self.name] = (to_page and Core.PAGE or Core.LIST)
        if not changed then self:setDoc(self.doc) end
        self.note_page = 1
        self.status = self:noteStatus()
        self:rebuild()
        self:refresh()
    end
    if to_page and Core.counts(self.parsed).done > 0 then
        self:ask(_("Turn this list into a note? The ticks are lost."), _("Make it a note"), apply)
    else
        apply()
    end
end

function Notes:askNewName(kind)
    self:input(kind == Core.LIST and _("Name this list") or _("Name this note"), "", function(text)
        local name, msg = self.lib:create(text)
        if not name then
            self:message(msg)
            return
        end
        self.empty_kinds[name] = kind
        self:save()
        self:openNote(name)
    end, _("Name"))
end

function Notes:askRename()
    self:input(_("Rename"), self.name, function(text)
        local from = self.name
        local name, msg = self.lib:rename(from, text)
        if not name then
            self:message(msg)
            return
        end
        if self.empty_kinds[from] then
            self.empty_kinds[name] = self.empty_kinds[from]
            if name ~= from then self.empty_kinds[from] = nil end
        end
        self.name = name
        self.title = name
        self:applyChrome()
    end, _("Name"))
end

function Notes:askDelete()
    self:ask(string.format(_("Delete \"%s\" and everything written in it? There is no way back."), self.name),
        _("Delete it"), function()
            self.lib:remove(self.name)
            self.empty_kinds[self.name] = nil
            self:openDeck()
        end, _("Keep it"))
end

--- One item (or line) at a time; reopens after each so a list can be written in one visit.
function Notes:askLine()
    if not self:canWrite() then return end
    local count = #self.rows
    local dialog
    local function take()
        local text = (dialog:getInputText() or ""):gsub("[\r\n]+", " "):gsub("^%s+", ""):gsub("%s+$", "")
        UIManager:close(dialog)
        return text
    end
    dialog = InputDialog:new{
        title = string.format("%s  (%d)", self.name, count),
        input = "",
        input_hint = self.kind == Core.LIST and _("Type an item") or _("Type a line"),
        buttons = { {
            { text = _("Done"), id = "close", callback = function()
                local text = take()
                if text ~= "" and self:addLine(text) then self:refresh() end
                self:refresh()
            end },
            { text = _("Add"), is_enter_default = true, callback = function()
                local text = take()
                if text == "" then
                    self:refresh()
                    return
                end
                if self:addLine(text) then
                    self:applyChrome()
                    self:askLine()
                else
                    self:refresh()
                end
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
    self.line_dialog = dialog
end

--- Whole-note editor: KOReader's full-screen InputDialog with its own Save and Close buttons.
function Notes:editText()
    if not self:canWrite() then return end
    local initial = Core.editText(self.doc, self.parsed, self.kind)
    local dialog
    dialog = InputDialog:new{
        title = self.name,
        input = initial,
        input_face = Font:getFace("cfont", Draw.px2size(Draw.S(24))),
        fullscreen = true,
        condensed = true,
        allow_newline = true,
        cursor_at_end = true,
        scroll_by_pan = true,
        reset_callback = function() return initial, _("Text reset to last saved content") end,
        save_callback = function(content)
            local doc = Core.docFromEdit(self.doc, self.parsed, content, self.kind)
            if not self:commit(doc) then return false, false end
            self.empty_kinds[self.name] = (doc == "" and self.kind) or nil
            initial = Core.editText(self.doc, self.parsed, self.kind)
            self.note_page = math.min(self.note_page, 1 + #(self:layout(self:bodySize()).starts) - 1)
            self.status = self:noteStatus()
            return true, _("Saved")
        end,
        close_callback = function()
            self.edit_dialog = nil
            self:applyChrome()
        end,
    }
    self.edit_dialog = dialog
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Notes:showWhere()
    self:message(_("Your notes are plain text files in:\n") .. self.lib.dir .. _("\n\nOne file per note; the file name is the note's name."))
end

-- Layout -----------------------------------------------------------------------------------------

local function measurer(px)
    local size = Draw.px2size(px)
    local cache = {}
    local function measure(s)
        local w = cache[s]
        if not w then
            w = Draw.textSize(s, { size = size })
            cache[s] = w
        end
        return w
    end
    return measure, size
end

function Notes:deckLayout(w, h)
    local n = self.lib:count()
    local card_h = Draw.S(70)
    local cap = math.max(1, math.floor((h - LABEL_H) / card_h))
    if n > 0 and n <= cap then
        card_h = math.min(Draw.S(80), math.floor((h - LABEL_H) / n))
        card_h = math.max(card_h, Draw.S(70))
    end
    local pages = math.max(1, math.ceil(n / cap))
    return { card_h = card_h, cap = cap, pages = pages }
end

--- Layout of the open note for a body of w x h (cached until the text changes).
function Notes:layout(w, h)
    local lay = self.lay
    if lay and lay.w == w and lay.h == h and lay.ver == self.lay_ver then return lay end
    lay = { w = w, h = h, ver = self.lay_ver, kind = self.kind }
    local list = self.kind == Core.LIST
    lay.strip_h = (list and Core.counts(self.parsed).marked > 0) and STRIP_H or 0
    lay.cap = h - lay.strip_h - LABEL_H
    local line_px = Draw.S(30)
    local measure, size = measurer(line_px)
    lay.size = size
    local _w, text_h = Draw.textSize("Ag", { size = size })
    lay.line_h = text_h
    lay.pad = Draw.S(10)
    if list then
        lay.box = Draw.S(26)
        lay.text_x = MARGIN + lay.box + Draw.S(14)
        lay.text_w = w - lay.text_x - MARGIN
        local min_row = Draw.S(52)
        local max_lines = math.max(1, math.floor((lay.cap - 2 * lay.pad) / text_h))
        local items, heights = {}, {}
        for i, row in ipairs(self.rows) do
            local lines = Core.limitLines(Core.breakWords(row.text, lay.text_w, measure), max_lines)
            if #lines == 0 then lines = { "" } end
            local hh = math.max(min_row, #lines * text_h + 2 * lay.pad)
            items[i] = { index = i, lines = lines, h = hh }
            heights[i] = hh
        end
        lay.items = items
        lay.starts = Core.listPages(heights, lay.cap)
        if #lay.starts == 1 and #items > 0 then
            local total = 0
            for _i, hh in ipairs(heights) do total = total + hh end
            lay.spare = math.min(Draw.S(14), math.floor((lay.cap - total) / #items))
            if lay.spare < 0 then lay.spare = 0 end
        else
            lay.spare = 0
        end
        lay.item_page = {}
        for p, s in ipairs(lay.starts) do
            local e = (lay.starts[p + 1] or (#items + 1)) - 1
            for i = s, e do lay.item_page[i] = p end
        end
    else
        lay.text_x = MARGIN
        lay.text_w = w - 2 * MARGIN
        lay.gap = Draw.S(8)
        local flow = {}
        lay.item_first = {}
        for i, row in ipairs(self.rows) do
            local lines = Core.breakWords(row.text, lay.text_w, measure)
            if #lines == 0 then lines = { "" } end
            lay.item_first[i] = #flow + 1
            for k, text in ipairs(lines) do
                local extra = (k == 1 and i > 1) and lay.gap or 0
                flow[#flow + 1] = { text = text, h = text_h + extra, extra = extra, para = i, first = k == 1, last = k == #lines }
            end
        end
        lay.flow = flow
        lay.starts = Core.flowPages(flow, lay.cap)
        lay.item_page = {}
        for i = 1, #self.rows do lay.item_page[i] = Core.pageOf(lay.starts, lay.item_first[i]) end
        -- a paragraph begins on the page its first line is on
    end
    self.lay = lay
    return lay
end

-- Painting ---------------------------------------------------------------------------------------

function Notes:paintBody(bb, x, y, w, h)
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    if self.fatal then
        Draw.para(bb, self.fatal, x + MARGIN, y + Draw.S(20), w - 2 * MARGIN, { size = Draw.px2size(Draw.S(26)) })
        return
    end
    if self.view == "deck" then
        self:paintDeck(bb, x, y, w, h)
    else
        self:paintNote(bb, x, y, w, h)
    end
end

local function pageLabel(bb, x, y, w, h, page, pages)
    if pages <= 1 then return end
    local px = Draw.S(20)
    Draw.text(bb, string.format(_("Page %d of %d"), page, pages), x + w - MARGIN, y + h - LABEL_H / 2,
        { size = Draw.px2size(px), align = "right", valign = "middle", color = Draw.DARK })
    Draw.text(bb, _("swipe or tap here for the next page"), x + MARGIN, y + h - LABEL_H / 2,
        { size = Draw.px2size(px), valign = "middle", color = Draw.GRAY })
end

local function bar(bb, x, y, w, h, frac)
    Draw.frame(bb, x, y, w, h, math.max(2, Draw.S(1.5)), Draw.BLACK)
    local inner = math.floor((w - 2 * math.max(2, Draw.S(1.5))) * frac)
    Draw.rect(bb, x + math.max(2, Draw.S(1.5)), y + math.max(2, Draw.S(1.5)), inner, h - 2 * math.max(2, Draw.S(1.5)), Draw.BLACK)
end

function Notes:paintDeck(bb, x, y, w, h)
    local n = self.lib:count()
    if n == 0 then
        Draw.para(bb, _("No notes yet.\n\nTap + List for a checklist you tick, or + Note for a page of words."),
            x + MARGIN * 2, y + Draw.S(40), w - MARGIN * 4,
            { size = Draw.px2size(Draw.S(30)), align = "center" })
        return
    end
    local L = self:deckLayout(w, h)
    if self.deck_page > L.pages then self.deck_page = L.pages end
    local first = (self.deck_page - 1) * L.cap + 1
    for slot = 0, L.cap - 1 do
        local entry = self.lib.entries[first + slot]
        if not entry then break end
        local cy = y + slot * L.card_h
        local side = L.card_h - 2 * Draw.S(10)
        local bx, by = x + MARGIN, cy + Draw.S(10)
        if entry.has_tasks then
            Draw.box(bb, bx, by, side, side, { fill = Draw.BLACK, r = Draw.S(6) })
            local tally = string.format("%d/%d", entry.done, entry.total)
            local size = Draw.fitSize(tally, side - Draw.S(8), side * 0.5, { bold = true })
            Draw.text(bb, tally, bx + side / 2, by + side / 2,
                { size = size, bold = true, align = "center", valign = "middle", color = Draw.WHITE })
        else
            local t = math.max(3, Draw.S(2))
            Draw.box(bb, bx, by, side, side, { fill = Draw.WHITE, border = t, r = Draw.S(6) })
            local ix = bx + side * 0.2
            local iw = side * 0.6
            for k = 1, 3 do
                local rw = (k == 3) and iw * 0.55 or iw
                Draw.rect(bb, ix, by + side * (0.2 + 0.22 * k), rw, math.max(3, Draw.S(2)), Draw.BLACK)
            end
        end
        local tx = bx + side + Draw.S(16)
        local tw = x + w - MARGIN - tx
        local name_px = Draw.S(24)
        Draw.text(bb, entry.name, tx, cy + Draw.S(8), { size = Draw.px2size(name_px), bold = true, maxw = tw })
        local sub_y = cy + Draw.S(8) + name_px + Draw.S(6)
        if entry.has_tasks then
            local bar_h = Draw.S(9)
            local label = entry.done == entry.total and _("All done") or string.format(_("%d left"), entry.total - entry.done)
            local lw = Draw.text(bb, label, tx, sub_y, { size = Draw.px2size(Draw.S(18)), color = Draw.DARK })
            bar(bb, tx + lw + Draw.S(12), sub_y + Draw.S(7), math.min(tw - lw - Draw.S(12), Draw.S(220)), bar_h,
                entry.total > 0 and entry.done / entry.total or 0)
        else
            local text = entry.preview ~= "" and entry.preview or _("Empty")
            Draw.text(bb, text, tx, sub_y, { size = Draw.px2size(Draw.S(18)), color = Draw.DARK, maxw = tw })
        end
        if first + slot < n and slot < L.cap - 1 then
            Draw.rect(bb, x + MARGIN, cy + L.card_h - 1, w - 2 * MARGIN, 1, Draw.GRAY)
        end
    end
    pageLabel(bb, x, y, w, h, self.deck_page, L.pages)
end

function Notes:paintNote(bb, x, y, w, h)
    local lay = self:layout(w, h)
    if self.note_page > #lay.starts then self.note_page = #lay.starts end
    local page = self.note_page
    local ink = Draw.px2size(Draw.S(30))
    local oy = y
    if lay.strip_h > 0 then
        local c = Core.counts(self.parsed)
        local left = c.marked - c.done
        local label = left == 0 and _("All done") or string.format(_("%d left of %d"), left, c.marked)
        local tw = Draw.text(bb, label, x + MARGIN, y + lay.strip_h / 2, { size = Draw.px2size(Draw.S(20)), bold = true, valign = "middle" })
        bar(bb, x + MARGIN + tw + Draw.S(14), y + lay.strip_h / 2 - Draw.S(5), w - 2 * MARGIN - tw - Draw.S(14), Draw.S(10),
            c.marked > 0 and c.done / c.marked or 0)
        Draw.rect(bb, x, y + lay.strip_h - 2, w, 2, Draw.BLACK)
        oy = y + lay.strip_h
    end
    if #self.rows == 0 then
        local msg = self.kind == Core.LIST and _("This list is empty.\n\nTap Add to type the first item.")
            or _("This note is empty.\n\nTap Add to type a line, or Edit to write freely.")
        Draw.para(bb, msg, x + MARGIN * 2, y + Draw.S(60), w - MARGIN * 4,
            { size = Draw.px2size(Draw.S(28)), align = "center", color = Draw.DARK })
        return
    end
    if lay.kind == Core.LIST then
        local first = lay.starts[page]
        local last = (lay.starts[page + 1] or (#lay.items + 1)) - 1
        local cy = oy
        for i = first, last do
            local it = lay.items[i]
            local row = self.rows[i]
            local rh = it.h + lay.spare
            -- the box sits on the first line, as every checklist does
            local by = cy + lay.pad + math.floor((lay.line_h - lay.box) / 2) + math.floor(lay.spare / 2)
            local bx = x + MARGIN
            local t = math.max(3, Draw.S(2))
            Draw.frame(bb, bx, by, lay.box, lay.box, t, Draw.BLACK)
            if row.checked then
                local s = lay.box
                local th = math.max(5, Draw.S(3))
                Draw.line(bb, bx + s * 0.2, by + s * 0.55, bx + s * 0.42, by + s * 0.78, th, Draw.BLACK)
                Draw.line(bb, bx + s * 0.42, by + s * 0.78, bx + s * 0.84, by + s * 0.2, th, Draw.BLACK)
            end
            for k, text in ipairs(it.lines) do
                local ty = cy + lay.pad + math.floor(lay.spare / 2) + (k - 1) * lay.line_h
                local tw = Draw.text(bb, text, x + lay.text_x, ty, { size = lay.size })
                if row.checked then
                    -- one crisp rule through the middle of each line, the same line that was drawn
                    Draw.rect(bb, x + lay.text_x, ty + math.floor(lay.line_h * 0.55), tw, math.max(2, Draw.S(1.5)), Draw.BLACK)
                end
            end
            cy = cy + rh
            if i < last then Draw.rect(bb, x + MARGIN, cy - 1, w - 2 * MARGIN, 1, Draw.LIGHT) end
        end
    else
        local first = lay.starts[page]
        local last = (lay.starts[page + 1] or (#lay.flow + 1)) - 1
        local cy = oy + Draw.S(6)
        for i = first, last do
            local fl = lay.flow[i]
            -- no extra gap above the first line of a page
            local extra = (i == first) and 0 or fl.extra
            cy = cy + extra
            Draw.text(bb, fl.text, x + lay.text_x, cy, { size = lay.size })
            cy = cy + lay.line_h
        end
    end
    pageLabel(bb, x, y, w, h, page, #lay.starts)
end

-- Input ------------------------------------------------------------------------------------------

function Notes:pages()
    local w, h = self:bodySize()
    if self.view == "deck" then
        return self.deck_page, self:deckLayout(w, h).pages
    end
    return self.note_page, #self:layout(w, h).starts
end

function Notes:turn(delta)
    if self.fatal then return false end
    local page, pages = self:pages()
    local to = page + delta
    if to < 1 or to > pages then return false end
    if self.view == "deck" then self.deck_page = to else self.note_page = to end
    return true
end

function Notes:onBodyTap(lx, ly, w, h)
    if self.fatal then return false end
    -- the page strip at the foot turns pages: left half back, right half forward
    local page, pages = self:pages()
    if pages > 1 and ly >= h - Draw.S(44) then
        return self:turn(lx < w / 2 and -1 or 1)
    end
    if self.view == "deck" then
        local L = self:deckLayout(w, h)
        local slot = math.floor(ly / L.card_h)
        local entry = self.lib.entries[(self.deck_page - 1) * L.cap + slot + 1]
        if slot >= 0 and slot < L.cap and entry then
            self:openNote(entry.name)
        end
        return false
    end
    if self.kind ~= Core.LIST then return false end
    local lay = self:layout(w, h)
    local first = lay.starts[page]
    local last = (lay.starts[page + 1] or (#lay.items + 1)) - 1
    local cy = lay.strip_h
    for i = first, last do
        local rh = lay.items[i].h + lay.spare
        if ly >= cy and ly < cy + rh then
            return self:toggleRow(i)
        end
        cy = cy + rh
    end
    return false
end

function Notes:onBodySwipe(direction)
    if direction == "west" or direction == "north" then return self:turn(1) end
    if direction == "east" or direction == "south" then return self:turn(-1) end
    return false
end

function Notes:onKeyNext() return self:turn(1) end
function Notes:onKeyPrev() return self:turn(-1) end

function Notes:getButtons()
    if self.fatal then return nil end
    if self.view == "deck" then
        return {
            { text = _("+ List"), callback = function() self:askNewName(Core.LIST) end },
            { text = _("+ Note"), callback = function() self:askNewName(Core.PAGE) end },
        }
    end
    local buttons = {
        { text = _("Add"), callback = function() self:askLine() end },
        { text = _("Edit"), callback = function() self:editText() end },
    }
    if self.kind == Core.LIST then
        local any_done = self.parsed and Core.counts(self.parsed).done > 0
        table.insert(buttons, { text = _("Clear done"), enabled = any_done and true or false, callback = function() self:clearDone() end })
    end
    table.insert(buttons, { text = _("All notes"), callback = function() self:openDeck() end })
    return buttons
end

--- The left menu. Same as the framework's, but headed "Notes" (a long note name would be cut mid-word).
function Notes:showMenu()
    local entries = {}
    for _i, e in ipairs(self:getMenuItems() or {}) do table.insert(entries, e) end
    table.insert(entries, { text = _("How Notes works"), callback = function() self:showRules() end })
    table.insert(entries, { text = _("Refresh screen"), callback = function() self:refresh("full") end })
    table.insert(entries, { text = _("Close"), callback = function() GameScreen.close(self) end })
    self:choose(_("Notes"), entries)
end

function Notes:getMenuItems()
    local items = {}
    if self.fatal then return items end
    if self.view == "deck" then
        table.insert(items, { text = _("New list"), callback = function() self:askNewName(Core.LIST) end })
        table.insert(items, { text = _("New note"), callback = function() self:askNewName(Core.PAGE) end })
    else
        table.insert(items, { text = _("Edit text"), callback = function() self:editText() end })
        table.insert(items, {
            text = self.kind == Core.LIST and _("Make it a note") or _("Make it a list"),
            callback = function() self:switchKind() end,
        })
        table.insert(items, { text = _("Rename"), callback = function() self:askRename() end })
        table.insert(items, { text = _("Delete note"), callback = function() self:askDelete() end })
        table.insert(items, { text = _("All notes"), callback = function() self:openDeck() end })
    end
    table.insert(items, { text = _("Where are my notes?"), callback = function() self:showWhere() end })
    return items
end

return Notes
