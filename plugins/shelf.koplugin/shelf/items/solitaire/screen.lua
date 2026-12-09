--[[--
Solitaire screen. Port of CrossPlay's SolitaireActivity and SolitaireScreens, redrawn for the portrait Verta.

Klondike, draw one or draw three. Tap a card or a run to pick it up, then tap where it goes. Tapping a card
that can go straight to a foundation sends it there. Tap the stock to turn cards; when it is empty a tap
recycles the waste. Undo goes back up to 96 steps. When nothing is face down and the stock is empty a
Finish button sends everything home. The record (played, cleared, streak, last sixteen) and the game in
progress are saved. The page buttons are a bonus: forward turns the stock, back is undo.
]]

local CardArt = require("shelf/items/solitaire/cardart")
local Core = require("shelf/items/solitaire/core")
local Deck = require("shelf/items/solitaire/deck")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Store = require("shelf/lib/store")
local _ = require("gettext")

local STOCK, WASTE, FF, FT = Core.STOCK, Core.WASTE, Core.FIRST_FOUNDATION, Core.FIRST_TABLEAU
local SAVE_EVERY = 10          -- moves between automatic saves (the C++ does the same to spare the SD card)
local MAX_RESULTS = 2048

local BRAGS = {
    _("%d moves. The deck never stood a chance."),
    _("%d moves, and not one of them wasted."),
    _("%d moves. Somebody has done this before."),
    _("%d moves. The stock is still recovering."),
}

local Solitaire = GameScreen:extend{
    item_id = "solitaire",
    title = _("Solitaire"),
    rules = _([[Klondike. Build the four foundations (top right) up from ace to king, one suit each.

The seven columns build down in alternating colours: a black seven goes on a red eight. Black suits are solid, red suits (hearts and diamonds) are outlined. You can move a whole run of cards that is already in order. An empty column takes a king and nothing else.

Tap a card (or the first card of a run) to pick it up, then tap the column or foundation where it goes. A card that can go straight to its foundation goes there when you tap it. Tap the picked-up pile again to put it down.

Tap the stock (top left) to turn over cards. Draw one turns a card at a time, draw three turns three and you can only play the top one. When the stock runs out, tap it to turn the waste over again.

Face-down cards turn over when they are uncovered. When every card is face up and the stock is empty the game is decided, and Finish sends everything home.

Undo goes back up to 96 moves. Page buttons: forward turns the stock, back is undo.

Draw one or three is chosen in the menu and applies to the next deal. Starting a new deal while one is in progress counts it as not cleared.]]),
}

-- Setup, saving and the record ----------------------------------------------

function Solitaire:setup()
    local saved = Store.load(self.item_id) or {}
    self.results = {}
    for _i, r in ipairs(saved.results or {}) do
        if r == 1 or r == 2 then self.results[#self.results + 1] = r end
    end
    self.game = saved.game and Core.restore(saved.game) or nil
    self.has_game = self.game ~= nil and not Core.won(self.game)
    if not self.has_game then self.game = nil end
    if self.game then
        self.draw_three = self.game.draw_three
    else
        self.draw_three = saved.draw_three and true or false
    end
    self.view = "menu"          -- "menu" | "board" | "won"
    self.selected = nil         -- { pile = n, index = n } when something is picked up
    self.unsaved = 0
    self.recorded = false
    self.finish_shown = false
end

function Solitaire:save()
    Store.save(self.item_id, {
        game = (self.has_game and self.game) and Core.save(self.game) or nil,
        draw_three = self.draw_three,
        results = self.results,
    })
    self.unsaved = 0
end

function Solitaire:touchSave()
    self.unsaved = self.unsaved + 1
    if self.unsaved >= SAVE_EVERY then self:save() end
end

function Solitaire:recordResult(won)
    self.results[#self.results + 1] = won and 2 or 1
    while #self.results > MAX_RESULTS do table.remove(self.results, 1) end
end

--- played, wins, streak and the last sixteen results (oldest first).
function Solitaire:stats()
    local played, wins, streak = #self.results, 0, 0
    for _i, r in ipairs(self.results) do if r == 2 then wins = wins + 1 end end
    for i = #self.results, 1, -1 do
        if self.results[i] ~= 2 then break end
        streak = streak + 1
    end
    local recent = {}
    for i = 1, 16 do recent[i] = self.results[#self.results - 16 + i] or 0 end
    return { played = played, wins = wins, streak = streak, recent = recent }
end

function Solitaire:setView(view)
    self.view = view
    self.selected = nil
    self:rebuild()
    self:refresh("full")
end

-- Actions -------------------------------------------------------------------

function Solitaire:newDeal()
    if self.has_game and self.game and not Core.won(self.game) and self.game.moves > 0 then
        self:recordResult(false)     -- abandoning a game in progress is a result too
    end
    self.game = Core.new(self.next_seed or Deck.freshSeed(), self.draw_three)
    self.next_seed = nil
    self.has_game = true
    self.recorded = false
    self.selected = nil
    self:save()                  -- a fresh deal is saved at once
    self.view = "board"
    self:rebuild()
    self:refresh("full")
end

--- After anything that could have completed the game: records it once and shows the win screen.
function Solitaire:settleWin()
    if not Core.won(self.game) or self.recorded then return end
    self.recorded = true
    self:recordResult(true)
    self.has_game = false
    self.selected = nil
    self:save()                  -- saves the record and drops the finished game
    self.view = "won"
    self:rebuild()
    self:refresh("full")
end

--- FINISH only exists in the footer while the game is decided; re-lay the footer when that changes.
function Solitaire:syncFooter()
    local want = self.view == "board" and self.game ~= nil and Core.canAutoFinish(self.game)
    if want ~= self.finish_shown then
        self.finish_shown = want
        self:rebuild()
        self:refresh()
    end
end

function Solitaire:undo()
    if not self.game then return end
    self.selected = nil
    if Core.undo(self.game) then self:touchSave() end
    self:syncFooter()
    self:refreshBody()
end

function Solitaire:finish()
    if not (self.game and Core.canAutoFinish(self.game)) then return end
    self.selected = nil
    Core.autoPlay(self.game)
    self:touchSave()
    self:settleWin()
    if self.view == "board" then
        self:syncFooter()
        self:refreshBody()
    end
end

function Solitaire:drawStock()
    self.selected = nil
    Core.drawFromStock(self.game)
    self:touchSave()
end

--- A tap on a pile (card index `card` is the card under the finger, nil on an empty pile).
-- Port of SolitaireActivity::routePile. Returns true when the board needs repainting.
function Solitaire:routePile(pile, card)
    local g = self.game
    if pile == STOCK then
        self:drawStock()
        self:syncFooter()
        return true
    end
    local sel = self.selected
    if not sel then
        if not card then return false end
        -- A card that can go straight to a foundation is sent there rather than selected.
        local run = Core.runLength(g, pile, card)
        if run == 1 then
            local foundation = Core.foundationFor(g, pile)
            if foundation then
                Core.move(g, pile, foundation, 1)
                self:touchSave()
                self:settleWin()
                self:syncFooter()
                return self.view == "board"
            end
        end
        if run == 0 then return false end
        self.selected = { pile = pile, index = card }
        return true
    end
    -- A second tap on the pile already held puts it down again.
    if pile == sel.pile then
        self.selected = nil
        return true
    end
    local count = #g.piles[sel.pile] - sel.index + 1
    if Core.move(g, sel.pile, pile, count) then
        self.selected = nil
        self:touchSave()
        self:settleWin()
        self:syncFooter()
        return self.view == "board"
    end
    -- An illegal destination re-aims onto what you tapped; an empty pile keeps your hold on the card.
    local run = card and Core.runLength(g, pile, card) or 0
    if run > 0 then
        self.selected = { pile = pile, index = card }
    elseif #g.piles[pile] > 0 then
        self.selected = nil
    end
    return true
end

-- Geometry (shared by drawing and tapping) -------------------------------------

local INFO_H_FRAC = 0.04

function Solitaire:layout(w, h)
    local margin = math.floor(w * 0.012)
    local pitch = (w - 2 * margin) / 7
    local card_w = math.floor(pitch * 0.92)
    local card_h = math.floor(card_w * 1.5)
    local gap = pitch - card_w
    local info_h = math.max(40, math.floor(h * INFO_H_FRAC))
    local top_y = info_h + math.floor(gap)
    local tab_y = top_y + card_h + math.floor(card_h * 0.14)
    local bottom = math.floor(margin * 1.5)
    return {
        margin = margin, pitch = pitch, card_w = card_w, card_h = card_h, gap = gap,
        info_h = info_h, top_y = top_y, tab_y = tab_y,
        fan_room = h - tab_y - bottom - card_h,
        down = math.floor(card_h * 0.13),
        up = math.floor(card_h * 0.31),
        min_down = math.floor(card_h * 0.045),
        min_up = math.floor(card_h * 0.17),
        waste_fan = math.floor(card_w * 0.34),
    }
end

function Solitaire:colX(L, column) return math.floor(L.margin + column * L.pitch + L.gap / 2) end

--- How far apart cards sit in one column: face-down, the top open card, the open cards under it.
-- The whole column always fits and the top card is always whole (port of fanFor).
function Solitaire.fanFor(L, pile)
    local fan = { down = L.down, first_up = L.up, up = L.up }
    local n = #pile
    if n <= 1 then return fan end
    local down = 0
    for c = 1, n - 1 do
        if not Deck.isFaceUp(pile[c]) then down = down + 1 end
    end
    local open = (n - 1) - down                 -- open cards that are covered
    local first = open > 0 and 1 or 0
    local rest = open - first
    local function height() return down * fan.down + first * fan.first_up + rest * fan.up end
    local available = L.fan_room
    while height() > available and fan.down > L.min_down do fan.down = fan.down - 1 end
    while height() > available and fan.up > L.min_up do fan.up = fan.up - 1 end
    if height() <= available then return fan end
    local sharers = down + rest
    if sharers > 0 then
        local each = math.floor((available - first * fan.first_up) / sharers)
        fan.down = math.max(3, each)
        fan.up = fan.down
    end
    if height() <= available then return fan end
    local each = math.floor(available / (n - 1))
    fan.down = math.max(3, each)
    fan.up, fan.first_up = fan.down, fan.down
    return fan
end

--- Vertical offsets (px from the top of the column) of each card of tableau pile p.
function Solitaire:offsets(L, p)
    local pile = self.game.piles[p]
    local fan = self.fanFor(L, pile)
    local offs, y, seen_open = {}, 0, false
    for c = 1, #pile do
        offs[c] = y
        local step = fan.down
        if Deck.isFaceUp(pile[c]) then
            step = seen_open and fan.up or fan.first_up
            seen_open = true
        end
        y = y + step
    end
    return offs
end

--- Which pile (and card under the finger) a body-local tap lands on. Returns pile, card_index.
function Solitaire:hit(lx, ly, w, h)
    local L = self:layout(w, h)
    local column = math.floor((lx - (L.margin + L.gap / 2 - L.gap / 2)) / L.pitch)
    if column < 0 or column > 6 then return nil end
    if ly >= L.top_y - L.gap and ly < L.top_y + L.card_h + L.gap then
        local g = self.game
        if column == 0 then return STOCK, #g.piles[STOCK] > 0 and #g.piles[STOCK] or nil end
        if column == 1 or (column == 2 and #g.piles[WASTE] > 1 and
                lx < self:colX(L, 1) + L.card_w + (math.min(#g.piles[WASTE], g.draw_three and 3 or 1) - 1) * L.waste_fan) then
            return WASTE, #g.piles[WASTE] > 0 and #g.piles[WASTE] or nil
        end
        if column >= 3 then
            local p = FF + column - 3
            return p, #g.piles[p] > 0 and #g.piles[p] or nil
        end
        return nil
    end
    if ly >= L.tab_y - L.gap then
        local p = FT + column
        local pile = self.game.piles[p]
        if #pile == 0 then return p, nil end
        local offs = self:offsets(L, p)
        local local_y = ly - L.tab_y
        for c = #pile, 1, -1 do
            if local_y >= offs[c] then return p, c end
        end
        return p, 1
    end
    return nil
end

-- Drawing ---------------------------------------------------------------------

local function button(bb, rect, label, opts)
    opts = opts or {}
    local bw = Draw.S(opts.primary and 3 or 2)
    if opts.primary then
        Draw.box(bb, rect.x, rect.y, rect.w, rect.h, { fill = Draw.BLACK, r = Draw.S(6) })
    else
        Draw.box(bb, rect.x, rect.y, rect.w, rect.h, { fill = Draw.WHITE, border = bw, r = Draw.S(6) })
    end
    Draw.text(bb, label, rect.x + rect.w / 2, rect.y + rect.h / 2, {
        size = opts.size or Draw.px2size(rect.h * 0.4), bold = true, align = "center", valign = "middle",
        color = opts.primary and Draw.WHITE or Draw.BLACK, maxw = rect.w - 20,
    })
end

function Solitaire:paintBoard(bb, x, y, w, h)
    local L = self:layout(w, h)
    local g = self.game
    local sel = self.selected
    -- Info strip.
    local mode = g.draw_three and _("Turn three") or _("Turn one")
    Draw.text(bb, string.format(_("Moves %d"), g.moves), x + L.margin + 6, y + L.info_h / 2,
        { size = Draw.px2size(L.info_h * 0.62), bold = true, valign = "middle" })
    Draw.text(bb, mode, x + w - L.margin - 6, y + L.info_h / 2,
        { size = Draw.px2size(L.info_h * 0.62), align = "right", valign = "middle" })
    Draw.rect(bb, x, y + L.info_h - 2, w, 2, Draw.LIGHT)

    -- Stock: empty means the next tap recycles the waste, so it wears a ring.
    local sx, ty = x + self:colX(L, 0), y + L.top_y
    local stock = g.piles[STOCK]
    if #stock == 0 then
        CardArt.slot(bb, sx, ty, L.card_w, L.card_h)
        local ring = math.floor(L.card_w * 0.46)
        Draw.circle(bb, sx + L.card_w / 2, ty + L.card_h / 2, ring / 2, math.max(3, Draw.S(1.5)), Draw.BLACK)
    else
        CardArt.back(bb, sx, ty, L.card_w, L.card_h)
        local bw, bh = math.floor(L.card_w * 0.5), math.floor(L.card_h * 0.2)
        Draw.box(bb, sx + (L.card_w - bw) / 2, ty + (L.card_h - bh) / 2, bw, bh, { fill = Draw.WHITE, border = 2, r = 6 })
        Draw.text(bb, tostring(#stock), sx + L.card_w / 2, ty + L.card_h / 2,
            { size = Draw.px2size(bh * 0.7), bold = true, align = "center", valign = "middle" })
    end

    -- Waste: draw three shows the last three fanned sideways.
    local wx = x + self:colX(L, 1)
    local waste = g.piles[WASTE]
    if #waste == 0 then
        CardArt.slot(bb, wx, ty, L.card_w, L.card_h)
    else
        local shown = math.min(#waste, g.draw_three and 3 or 1)
        for i = shown - 1, 0, -1 do
            local cx = wx + (shown - 1 - i) * L.waste_fan
            local top = i == 0
            CardArt.face(bb, cx, ty, L.card_w, L.card_h, waste[#waste - i],
                { visible = top and L.card_w or L.waste_fan, fan = top and nil or "sideways" })
        end
        if sel and sel.pile == WASTE then
            local cx = wx + (shown - 1) * L.waste_fan
            Draw.frame(bb, cx - 2, ty - 2, L.card_w + 4, L.card_h + 4, Draw.S(3), Draw.BLACK, 8)
        end
    end

    -- Foundations.
    for f = 0, 3 do
        local p = FF + f
        local fx = x + self:colX(L, 3 + f)
        local pile = g.piles[p]
        if #pile == 0 then
            CardArt.slot(bb, fx, ty, L.card_w, L.card_h, "A")
        else
            CardArt.face(bb, fx, ty, L.card_w, L.card_h, pile[#pile])
            if sel and sel.pile == p then
                Draw.frame(bb, fx - 2, ty - 2, L.card_w + 4, L.card_h + 4, Draw.S(3), Draw.BLACK, 8)
            end
        end
    end

    -- Tableau.
    local tab_y = y + L.tab_y
    for column = 0, 6 do
        local p = FT + column
        local pile = g.piles[p]
        local cx = x + self:colX(L, column)
        if #pile == 0 then
            CardArt.slot(bb, cx, tab_y, L.card_w, L.card_h, "K")
        else
            local offs = self:offsets(L, p)
            for c = 1, #pile do
                local cy = tab_y + offs[c]
                local visible = c < #pile and (offs[c + 1] - offs[c]) or L.card_h
                if Deck.isFaceUp(pile[c]) then
                    CardArt.face(bb, cx, cy, L.card_w, L.card_h, pile[c], { visible = visible, fan = "down" })
                else
                    CardArt.back(bb, cx, cy, L.card_w, L.card_h)
                end
            end
            if sel and sel.pile == p then
                local top = tab_y + offs[sel.index]
                local bottom = tab_y + offs[#pile] + L.card_h
                Draw.frame(bb, cx - 2, top - 2, L.card_w + 4, bottom - top + 4, Draw.S(3), Draw.BLACK, 8)
            end
        end
    end
end

--- Menu and win-screen geometry: lists of buttons, centred in the body.
function Solitaire:menuRects(w, h)
    local bw = math.min(w - 120, math.floor(w * 0.62))
    local bh = math.floor(h * 0.085)
    local x0 = math.floor((w - bw) / 2)
    local rects = {}
    local top = math.floor(h * 0.60)
    local n = 0
    local function add(key, height)
        rects[key] = { x = x0, y = top + n, w = bw, h = height or bh }
        n = n + (height or bh) + math.floor(h * 0.022)
    end
    if self.view == "won" then
        top = math.floor(h * 0.50)
        add("again")
        add("table")
    else
        local has = self.has_game and self.game ~= nil
        if has then add("resume") end
        add("deal")
        add("mode", math.floor(bh * 0.8))
    end
    return rects
end

function Solitaire:paintMenu(bb, x, y, w, h)
    local st = self:stats()
    local has = self.has_game and self.game ~= nil
    local cx = x + w / 2
    Draw.text(bb, has and _("Deal in play") or _("Fresh deck"), cx, y + h * 0.075,
        { size = Draw.px2size(h * 0.05), bold = true, align = "center", valign = "middle" })
    local state = has and string.format(_("%d moves so far"), self.game.moves) or _("Shuffled and waiting")
    Draw.text(bb, state, cx, y + h * 0.125, { size = Draw.px2size(h * 0.03), align = "center", valign = "middle" })
    local stats_line = st.played == 0 and _("No games yet. No shame in that.")
        or string.format(_("%d dealt, %d cleared, %d in a row"), st.played, st.wins, st.streak)
    Draw.text(bb, stats_line, cx, y + h * 0.165, { size = Draw.px2size(h * 0.03), align = "center", valign = "middle", maxw = w - 40 })

    -- The last sixteen deals: filled = cleared, ring = not cleared, small dot = still to play.
    Draw.text(bb, st.played == 0 and _("Sixteen deals to fill") or _("Your last sixteen"), cx, y + h * 0.215,
        { size = Draw.px2size(h * 0.024), align = "center", valign = "middle", color = Draw.DARK })
    local cell = math.floor(h * 0.05)
    local pitch = math.floor(cell * 1.3)
    local gx = cx - (4 * pitch - (pitch - cell)) / 2
    local gy = y + h * 0.245
    for i = 1, 16 do
        local col, row = (i - 1) % 4, math.floor((i - 1) / 4)
        local mx, my = gx + col * pitch + cell / 2, gy + row * pitch + cell / 2
        local r = st.recent[i]
        if r == 2 then
            Draw.disc(bb, mx, my, cell / 2, Draw.BLACK)
        elseif r == 1 then
            Draw.circle(bb, mx, my, cell / 2, math.max(3, Draw.S(1.5)), Draw.BLACK)
        else
            Draw.disc(bb, mx, my, math.max(4, cell * 0.14), Draw.GRAY)
        end
    end

    local R = self:menuRects(w, h)
    if R.resume then button(bb, { x = x + R.resume.x, y = y + R.resume.y, w = R.resume.w, h = R.resume.h }, _("Pick it up"), { primary = true }) end
    button(bb, { x = x + R.deal.x, y = y + R.deal.y, w = R.deal.w, h = R.deal.h }, has and _("Deal fresh") or _("Deal"), { primary = not R.resume })
    button(bb, { x = x + R.mode.x, y = y + R.mode.y, w = R.mode.w, h = R.mode.h },
        self.draw_three and _("Turning three (tap for one)") or _("Turning one (tap for three)"), {})
end

function Solitaire:paintWon(bb, x, y, w, h)
    local cx = x + w / 2
    local st = self:stats()
    Draw.text(bb, _("All fifty-two home"), cx, y + h * 0.17,
        { size = Draw.px2size(h * 0.06), bold = true, align = "center", valign = "middle", maxw = w - 40 })
    local moves = self.game and self.game.moves or 0
    Draw.para(bb, string.format(BRAGS[moves % 4 + 1], moves), x + 60, y + h * 0.24, w - 120,
        { size = Draw.px2size(h * 0.03), align = "center" })
    Draw.text(bb, string.format(_("%d cleared, %d in a row"), st.wins, st.streak), cx, y + h * 0.37,
        { size = Draw.px2size(h * 0.032), bold = true, align = "center", valign = "middle" })
    local R = self:menuRects(w, h)
    button(bb, { x = x + R.again.x, y = y + R.again.y, w = R.again.w, h = R.again.h }, _("Deal again"), { primary = true })
    button(bb, { x = x + R.table.x, y = y + R.table.y, w = R.table.w, h = R.table.h }, _("Back to the table"), {})
end

function Solitaire:paintBody(bb, x, y, w, h)
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    if self.view == "board" and self.game then
        self:paintBoard(bb, x, y, w, h)
    elseif self.view == "won" then
        self:paintWon(bb, x, y, w, h)
    else
        self:paintMenu(bb, x, y, w, h)
    end
end

-- Input -------------------------------------------------------------------------

local function inside(r, lx, ly)
    return r and lx >= r.x and lx < r.x + r.w and ly >= r.y and ly < r.y + r.h
end

function Solitaire:onBodyTap(lx, ly, w, h)
    if self.view == "board" and self.game then
        local pile, card = self:hit(lx, ly, w, h)
        if not pile then return false end
        return self:routePile(pile, card)
    end
    local R = self:menuRects(w, h)
    if self.view == "won" then
        if inside(R.again, lx, ly) then self:newDeal() elseif inside(R.table, lx, ly) then self:setView("menu") end
        return false
    end
    if inside(R.resume, lx, ly) then
        self:setView("board")
    elseif inside(R.deal, lx, ly) then
        self:newDeal()
    elseif inside(R.mode, lx, ly) then
        -- Bites on the next deal, so it can sit beside Pick it up without threatening the game in play.
        self.draw_three = not self.draw_three
        return true
    end
    return false
end

function Solitaire:onKeyNext()
    if self.view == "board" and self.game then
        self:drawStock()
        self:syncFooter()
        return true
    elseif self.view == "menu" then
        if self.has_game then self:setView("board") else self:newDeal() end
    end
end

function Solitaire:onKeyPrev()
    if self.view == "board" then self:undo() end
end

function Solitaire:getButtons()
    if self.view ~= "board" then return nil end
    local row = {
        { text = _("Menu"), callback = function() self:save(); self:setView("menu") end },
        { text = _("Undo"), callback = function() self:undo() end },
        { text = _("New deal"), callback = function() self:askNewDeal() end },
    }
    if self.finish_shown then
        table.insert(row, { text = _("Finish"), callback = function() self:finish() end })
    end
    return row
end

function Solitaire:askNewDeal()
    if self.game and self.game.moves > 0 and not Core.won(self.game) then
        self:ask(_("Start a new deal? This one will count as not cleared."), _("New deal"), function() self:newDeal() end)
    else
        self:newDeal()
    end
end

function Solitaire:getMenuItems()
    local items = {}
    if self.view == "board" then
        table.insert(items, { text = _("Menu and record"), callback = function() self:save(); self:setView("menu") end })
    end
    table.insert(items, {
        text = _("Turn one card") .. (not self.draw_three and "  \u{2713}" or ""),
        callback = function() self.draw_three = false; self:refreshBody() end,
    })
    table.insert(items, {
        text = _("Turn three cards") .. (self.draw_three and "  \u{2713}" or ""),
        callback = function() self.draw_three = true; self:refreshBody() end,
    })
    table.insert(items, { text = _("Reset record"), callback = function()
        self:ask(_("Reset the record of played and cleared deals?"), _("Reset"), function()
            self.results = {}
            self:save()
            self:refreshBody()
        end)
    end })
    return items
end

return Solitaire
