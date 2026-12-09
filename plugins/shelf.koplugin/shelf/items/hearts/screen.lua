--[[--
Hearts screen. Port of CrossPlay's HeartsActivity and HeartsScreens, redrawn for the portrait Verta.

You (South) and three computer players (West, North, East), standard American Hearts to 100, lowest score
wins. Pass three cards each hand (left, right, across, then nobody), the two of clubs leads, hearts must be
broken before they can lead, no points on the first trick, and shooting the moon scores 0 for the shooter and
26 for everybody else.

Tap a card to play it. A washed-out card is one the rules refuse, and tapping it says why. In the pass phase
tap three cards, then Pass. The computer plays on a short beat, and a finished trick stays on the table for
a moment before it is swept. The game, the opponents' level (Sharp or Rookie), the score sheet and the record
are saved.
]]

local Brain = require("shelf/items/hearts/brain")
local CardArt = require("shelf/items/solitaire/cardart")
local Core = require("shelf/items/hearts/core")
local Deck = require("shelf/items/solitaire/deck")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Store = require("shelf/lib/store")
local _ = require("gettext")

local S, W, N, E = Core.SOUTH, Core.WEST, Core.NORTH, Core.EAST
local NO_CARD = Core.NO_CARD

local SEAT_NAME = { _("You"), _("West"), _("North"), _("East") }
local SUIT_NAME = { [0] = _("clubs"), _("diamonds"), _("spades"), _("hearts") }
local PASS_NAME = { [0] = _("left"), _("right"), _("across"), _("nobody") }
local PLACES = { _("1st"), _("2nd"), _("3rd"), _("4th") }

local HOWTO = {
    { title = _("What it costs"), lines = {
        _("Every heart you take costs one point."), _("The queen of spades costs 13."),
        _("So 26 points go out every hand."), _("Lowest score wins. The game ends at 100.") } },
    { title = _("Taking a trick"), lines = {
        _("The two of clubs opens a hand."), _("Follow the suit led if you can."),
        _("The highest card of that suit takes the trick"), _("and leads the next one.") } },
    { title = _("The two that catch people"), lines = {
        _("You may not lead a heart until"), _("somebody has discarded one."), _("On trick one, no heart and no"),
        _("queen, unless that is all you hold."), _("A washed-out card is one the rules refuse.") } },
    { title = _("Passing, and the moon"), lines = {
        _("Each hand you pass three cards:"), _("left, right, across, then nobody."), _("Take all 26 and you score nothing"),
        _("while everyone else takes 26."), _("That is shooting the moon. It is rare.") } },
}

local Hearts = GameScreen:extend{
    item_id = "hearts",
    title = _("Hearts"),
    rules = _([[Four players: you (at the bottom) and three computer players. Thirteen cards each. Every heart costs one point and the queen of spades costs 13, so 26 points go out every hand. Lowest score wins, and the game ends when somebody reaches 100.

The two of clubs leads the first trick. Follow the suit led if you can; if not, play anything. The highest card of the suit led takes the trick and leads the next one.

You may not lead a heart until a heart has been discarded on another suit ("broken"), unless hearts are all you hold. On the first trick no heart and no queen of spades may be played, unless that is all you hold.

Before each hand you pass three cards: left, right, across, then a hand with no passing. Tap three cards, then Pass.

If one player takes all 26 points (shooting the moon) they score nothing and everybody else scores 26.

A washed-out card in your hand is one the rules refuse; tap it to see why. Sharp opponents count cards, read who is out of a suit, and will try for the moon. Rookies just follow suit low and dump their highest card.]]),
}

-- Timing (seconds, multiplied by self.pace; tests set a small pace).
local BOT_BEAT = 0.45
local TRICK_HOLD = 1.3

-- Setup, saving and the record ------------------------------------------------------------------------

function Hearts:setup()
    local saved = Store.load(self.item_id) or {}
    self.skill = saved.skill == Brain.ROOKIE and Brain.ROOKIE or Brain.SHARP
    self.results = {}
    for _i, p in ipairs(saved.results or {}) do
        if type(p) == "number" and p >= 1 and p <= 4 then self.results[#self.results + 1] = p end
    end
    self.history = {}
    for _i, row in ipairs(saved.history or {}) do
        if type(row) == "table" and #row == 4 then self.history[#self.history + 1] = { row[1], row[2], row[3], row[4] } end
    end
    self.game = saved.game and Core.restore(saved.game) or nil
    if self.game and self.game.phase == Core.GAME_OVER then self.game = nil end
    self.has_game = self.game ~= nil
    if not self.has_game then self.history = {} end
    self.view = "menu"          -- "menu" | "howto" | "board" | "sheet"
    self.howto_page = 1
    self.picked = {}            -- hand indices chosen for the pass
    self.note = nil             -- one-off message (why a tap was refused)
    self.pace = 1
    self.footer_key = nil
    self.last_winner = nil
end

function Hearts:save()
    Store.save(self.item_id, {
        game = self.has_game and Core.save(self.game) or nil,
        skill = self.skill,
        results = self.results,
        history = self.has_game and self.history or nil,
    })
end

--- played, won, best place.
function Hearts:stats()
    local played, won, best = #self.results, 0, nil
    for _i, p in ipairs(self.results) do
        if p == 1 then won = won + 1 end
        if not best or p < best then best = p end
    end
    return { played = played, won = won, best = best }
end

function Hearts:pickedCount()
    local n = 0
    for _i in pairs(self.picked) do n = n + 1 end
    return n
end

function Hearts:setView(view)
    self.view = view
    self.note = nil
    self:syncFooter(true)
    self:refresh("full")
    if view == "board" then self:schedule(0.2) end
end

-- Game flow ------------------------------------------------------------------------------------------

--- Deal done: skip a pass this hand does not have, and clear per-hand state.
function Hearts:startHand()
    local g = self.game
    if g.phase == Core.PASSING and Core.passDirection(g) == Core.HOLD and Core.passReady(g) then Core.commitPass(g) end
    self.picked = {}
    self.last_winner = nil
    self.note = nil
end

function Hearts:newGame()
    self.game = Core.newGame(self.next_seed or Deck.freshSeed())
    self.next_seed = nil
    self.has_game = true
    self.history = {}
    self:startHand()
    self:save()
    self.view = "board"
    self:syncFooter(true)
    self:refresh("full")
    self:schedule(0.3)
end

function Hearts:schedule(delay)
    if self.timer then return end
    self.timer = self:later(delay * self.pace, function()
        self.timer = nil
        self:advance()
    end)
end

local function copyList(list)
    local out = {}
    for i, v in ipairs(list) do out[i] = v end
    return out
end

--- Moves whatever is not waiting on the player, one step per call so each card gets its own repaint.
function Hearts:advance()
    local g = self.game
    if self.view ~= "board" or not g then return end
    if g.phase == Core.PASSING then
        local changed = false
        for s = W, E do
            if g.passing_count[s] ~= Core.PASS_COUNT and Core.passDirection(g) ~= Core.HOLD then
                local obs = Brain.observe(g, s)
                Core.setPass(g, s, Brain.decidePass(obs, self.skill, g.rng))
                changed = true
            end
        end
        if Core.passReady(g) and (g.passing_count[S] == Core.PASS_COUNT or Core.passDirection(g) == Core.HOLD) then
            Core.commitPass(g)
            self.picked = {}
            self:save()
            self:syncFooter()
            self:refreshBody()
            self:schedule(BOT_BEAT)
        elseif changed then
            self:refreshBody()
        end
    elseif g.phase == Core.PLAYING then
        if g.turn == S then return end
        local obs = Brain.observe(g, g.turn)
        local card = Brain.decidePlay(obs, self.skill, g.rng)
        if card == NO_CARD or not Core.isLegalPlay(g, g.turn, card) then
            -- The brain asks the rules for legality, so this needs the two to disagree; take the rules' answer.
            card = Core.legalPlays(g, g.turn)[1]
        end
        if card and Core.playCard(g, card) then
            self.note = nil
            if g.phase == Core.TRICK_TAKEN then self.last_winner = Core.trickWinner(g.trick) end
            self:refreshBody()
            self:schedule(g.phase == Core.TRICK_TAKEN and TRICK_HOLD or BOT_BEAT)
        end
    elseif g.phase == Core.TRICK_TAKEN then
        Core.sweepTrick(g)
        self.note = nil
        if g.phase == Core.HAND_OVER or g.phase == Core.GAME_OVER then
            self.history[#self.history + 1] = copyList(g.last_hand.scored)
            if g.phase == Core.GAME_OVER then
                -- Place is one plus however many finished strictly lower, so a tie for lowest is a shared first.
                self.results[#self.results + 1] = Core.placeOf(g, S)
                self.has_game = false
            end
            self:save()
            self:syncFooter()
            self:refresh("full")
        else
            self:save()          -- at every trick boundary: nothing is half-finished
            self:refreshBody()
            self:schedule(BOT_BEAT)
        end
    end
end

--- Why the rules refused a card, in the order the rules bite.
function Hearts:refusalFor(card)
    local g = self.game
    if g.turn ~= S then return _("Not your turn yet") end
    if Core.firstTrick(g) and g.trick.count == 0 then return _("The two of clubs opens") end
    if g.trick.count > 0 and Core.handHasSuit(g.hands[S], Core.ledSuit(g.trick)) and Deck.suitOf(card) ~= Core.ledSuit(g.trick) then
        return _("You still hold that suit")
    end
    if Core.firstTrick(g) and Core.penaltyOf(card) > 0 then return _("No points on trick one") end
    if g.trick.count == 0 and Core.isHeart(card) and not g.hearts_broken then return _("Hearts are not broken") end
    return _("The rules refuse that")
end

--- The human taps hand card `index`. Returns true when the screen needs repainting.
function Hearts:tapHandCard(index)
    local g = self.game
    local hand = g.hands[S]
    if index < 1 or index > #hand then return false end
    local card = hand[index]
    if g.phase == Core.PASSING then
        if self.picked[index] then
            self.picked[index] = nil
        elseif self:pickedCount() < Core.PASS_COUNT then
            self.picked[index] = true
        else
            -- A fourth tap replaces the first, which is what a hand of cards does.
            local first
            for i = 1, #hand do if self.picked[i] then first = i break end end
            if first then self.picked[first] = nil end
            self.picked[index] = true
        end
        self.note = nil
        return true
    end
    if g.phase ~= Core.PLAYING then return false end
    if g.turn ~= S then
        self.note = _("Not your turn yet")
        return true
    end
    if not Core.isLegalPlay(g, S, card) then
        self.note = self:refusalFor(card)
        return true
    end
    self.note = nil
    Core.playCard(g, card)
    if g.phase == Core.TRICK_TAKEN then self.last_winner = Core.trickWinner(g.trick) end
    self:schedule(g.phase == Core.TRICK_TAKEN and TRICK_HOLD or BOT_BEAT)
    return true
end

function Hearts:confirmPass()
    local g = self.game
    if not g or g.phase ~= Core.PASSING then return end
    if self:pickedCount() ~= Core.PASS_COUNT then
        self.note = _("Pick three cards first")
        self:refreshBody()
        return
    end
    local three = {}
    for i = 1, #g.hands[S] do
        if self.picked[i] then three[#three + 1] = g.hands[S][i] end
    end
    if Core.setPass(g, S, three) then
        self.picked = {}
        self.note = nil
        self:refreshBody()
        self:schedule(0.1)
    end
end

function Hearts:nextHand()
    local g = self.game
    if g.phase == Core.HAND_OVER then
        Core.nextHand(g)
        self:startHand()
        self:save()
        self:syncFooter(true)
        self:refresh("full")
        self:schedule(0.3)
    elseif g.phase == Core.GAME_OVER then
        self:newGame()
    end
end

-- Footer: it changes with the phase, so it is re-laid only when its key changes. -----------------------------

function Hearts:footerKeyNow()
    if self.view == "sheet" then return "sheet" end
    if self.view ~= "board" or not self.game then return "none" end
    if self.game.phase == Core.PASSING then return "pass" end
    if self.game.phase == Core.HAND_OVER then return "next" end
    if self.game.phase == Core.GAME_OVER then return "again" end
    return "play"
end

function Hearts:syncFooter(force)
    local key = self:footerKeyNow()
    if key ~= self.footer_key or force then
        self.footer_key = key
        self:rebuild()
    end
end

function Hearts:getButtons()
    local key = self.footer_key
    if key == "none" or key == nil then return nil end
    local menu = { text = _("Menu"), callback = function() self:leaveBoard() end }
    if key == "sheet" then
        return { { text = _("Back to the table"), callback = function() self:setView(self.has_game and "board" or "menu") end } }
    elseif key == "pass" then
        return { menu, { text = _("Pass"), callback = function() self:confirmPass() end } }
    elseif key == "next" then
        return { menu, { text = _("Next hand"), callback = function() self:nextHand() end } }
    elseif key == "again" then
        return { menu, { text = _("Play again"), callback = function() self:nextHand() end } }
    end
    return { menu, { text = _("Score sheet"), callback = function() self:setView("sheet") end } }
end

function Hearts:leaveBoard()
    if self.has_game then self:save() end
    self:setView("menu")
end

-- Geometry (shared by drawing and tapping) -------------------------------------------------------------------

function Hearts:layout(w, h)
    local m = math.floor(w * 0.015)
    local gap = math.floor(w * 0.01)
    local plaque_h = math.floor(h * 0.078)
    local plaque_w = math.floor((w - 2 * m - 3 * gap) / 4)
    local cw = math.floor((w - 2 * m - 6 * gap) / 7)
    local ch = math.floor(cw * 1.4)
    local status_h = math.floor(h * 0.085)
    local hand_h = 2 * ch + gap
    local trick_y = m + plaque_h + gap * 2
    local trick_h = h - m - hand_h - gap * 2 - status_h - trick_y
    local th = math.min(math.floor(trick_h * 0.47), math.floor(cw * 1.15 * 1.4))
    local tw = math.floor(th / 1.4)
    return {
        m = m, gap = gap, plaque_h = plaque_h, plaque_w = plaque_w, cw = cw, ch = ch,
        status_y = trick_y + trick_h + gap, status_h = status_h,
        hand_y = h - m - hand_h, hand_h = hand_h,
        trick_y = trick_y, trick_h = trick_h, tw = tw, th = th,
    }
end

--- Rectangle of each of South's `n` cards: two centred rows when there are more than seven.
function Hearts:handRects(L, w, n)
    local rects = {}
    local rows
    if n <= 7 then rows = { n } else rows = { math.ceil(n / 2), n - math.ceil(n / 2) } end
    local pitch = L.cw + L.gap
    local idx = 1
    local first_row_y = L.hand_y
    if #rows == 1 then first_row_y = L.hand_y + L.ch + L.gap end      -- one row sits in the lower row
    for r, count in ipairs(rows) do
        local total = count * L.cw + (count - 1) * L.gap
        local x0 = math.floor((w - total) / 2)
        for c = 0, count - 1 do
            rects[idx] = { x = x0 + c * pitch, y = first_row_y + (r - 1) * (L.ch + L.gap), w = L.cw, h = L.ch }
            idx = idx + 1
        end
    end
    return rects
end

--- Where each seat's card lands in the trick diamond.
function Hearts:trickRects(L, w)
    local cx = w / 2
    local mid = L.trick_y + (L.trick_h - L.th) / 2
    return {
        [N] = { x = cx - L.tw / 2, y = L.trick_y, w = L.tw, h = L.th },
        [S] = { x = cx - L.tw / 2, y = L.trick_y + L.trick_h - L.th, w = L.tw, h = L.th },
        [W] = { x = cx - L.tw / 2 - L.gap * 2 - L.tw, y = mid, w = L.tw, h = L.th },
        [E] = { x = cx + L.tw / 2 + L.gap * 2, y = mid, w = L.tw, h = L.th },
    }
end

-- Drawing -------------------------------------------------------------------------------------------------------

local function button(bb, rect, label, opts)
    opts = opts or {}
    if opts.primary then
        Draw.box(bb, rect.x, rect.y, rect.w, rect.h, { fill = Draw.BLACK, r = Draw.S(6) })
    else
        Draw.box(bb, rect.x, rect.y, rect.w, rect.h, { fill = Draw.WHITE, border = Draw.S(2), r = Draw.S(6) })
    end
    Draw.text(bb, label, rect.x + rect.w / 2, rect.y + rect.h / 2, {
        size = opts.size or Draw.px2size(rect.h * 0.4), bold = true, align = "center", valign = "middle",
        color = opts.primary and Draw.WHITE or Draw.BLACK, maxw = rect.w - 20,
    })
end

local function shiftRect(r, x, y) return { x = r.x + x, y = r.y + y, w = r.w, h = r.h } end

--- Points a seat is shown as holding this hand, counting a trick still lying on the table.
function Hearts:takenShown(s)
    local g = self.game
    local taken = g.taken[s]
    if g.phase == Core.TRICK_TAKEN and Core.trickWinner(g.trick) == s then taken = taken + Core.trickPoints(g.trick) end
    return taken
end

function Hearts:paintPlaques(bb, x, y, L)
    local g = self.game
    for s = 1, 4 do
        local px = x + L.m + (s - 1) * (L.plaque_w + L.gap)
        local py = y + L.m
        local turn = g.phase == Core.PLAYING and g.turn == s
        local fg = turn and Draw.WHITE or Draw.BLACK
        if turn then
            Draw.box(bb, px, py, L.plaque_w, L.plaque_h, { fill = Draw.BLACK, r = Draw.S(5) })
        else
            Draw.box(bb, px, py, L.plaque_w, L.plaque_h, { fill = Draw.WHITE, border = s == S and Draw.S(2) or Draw.S(1), r = Draw.S(5) })
        end
        Draw.text(bb, SEAT_NAME[s], px + 14, py + L.plaque_h * 0.32, { size = Draw.px2size(L.plaque_h * 0.36), bold = true, valign = "middle", color = fg })
        Draw.text(bb, tostring(g.total[s]), px + L.plaque_w - 14, py + L.plaque_h * 0.32,
            { size = Draw.px2size(L.plaque_h * 0.46), bold = true, align = "right", valign = "middle", color = fg })
        local taken = self:takenShown(s)
        local sub = taken > 0 and string.format(_("+%d this hand"), taken) or _("no points yet")
        Draw.text(bb, sub, px + 14, py + L.plaque_h * 0.74, { size = Draw.px2size(L.plaque_h * 0.26), valign = "middle", color = fg, maxw = L.plaque_w - 28 })
    end
end

function Hearts:statusText()
    local g = self.game
    if self.note then return self.note end
    if g.phase == Core.PASSING then
        return string.format(_("Pick three cards to pass %s"), PASS_NAME[Core.passDirection(g)])
    elseif g.phase == Core.PLAYING then
        if g.turn ~= S then return string.format(_("%s is thinking"), SEAT_NAME[g.turn]) end
        if g.trick.count == 0 then
            return Core.firstTrick(g) and _("Lead the two of clubs") or _("Your lead")
        end
        return string.format(_("Follow %s"), SUIT_NAME[Core.ledSuit(g.trick)])
    elseif g.phase == Core.TRICK_TAKEN then
        local win = Core.trickWinner(g.trick)
        local pts = Core.trickPoints(g.trick)
        local who = win == S and _("You take it") or string.format(_("%s takes it"), SEAT_NAME[win])
        if pts > 0 then
            return who .. string.format(pts == 1 and _(", %d point") or _(", %d points"), pts)
        end
        return who
    elseif g.phase == Core.HAND_OVER then
        return _("Hand over")
    end
    return _("Game over")
end

function Hearts:subStatusText()
    local g = self.game
    if g.phase == Core.PASSING then
        return string.format(_("%d of 3 picked"), self:pickedCount())
    end
    local queen_seen = g.played[Deck.index(Deck.make(Deck.SPADES, Deck.QUEEN))]
    return (g.hearts_broken and _("Hearts broken") or _("Hearts not broken")) .. "     " ..
        (queen_seen and _("Queen of spades played") or _("Queen of spades not played"))
end

function Hearts:paintBoard(bb, x, y, w, h)
    local g = self.game
    local L = self:layout(w, h)
    self:paintPlaques(bb, x, y, L)

    -- The trick, where people sit.
    local tr = self:trickRects(L, w)
    for s = 1, 4 do
        local r = shiftRect(tr[s], x, y)
        local card = g.trick.played[s]
        if card ~= NO_CARD then
            CardArt.face(bb, r.x, r.y, r.w, r.h, card)
            if g.phase == Core.TRICK_TAKEN and Core.trickWinner(g.trick) == s then
                Draw.frame(bb, r.x - 4, r.y - 4, r.w + 8, r.h + 8, Draw.S(3), Draw.BLACK, 10)
            end
        else
            CardArt.slot(bb, r.x, r.y, r.w, r.h)
            Draw.text(bb, SEAT_NAME[s], r.x + r.w / 2, r.y + r.h / 2,
                { size = Draw.px2size(r.h * 0.17), bold = true, align = "center", valign = "middle", color = Draw.GRAY })
        end
    end

    -- Status lines.
    local sy = y + L.status_y
    Draw.text(bb, self:statusText(), x + w / 2, sy + L.status_h * 0.32,
        { size = Draw.px2size(L.status_h * 0.40), bold = true, align = "center", valign = "middle", maxw = w - 40 })
    Draw.text(bb, self:subStatusText(), x + w / 2, sy + L.status_h * 0.76,
        { size = Draw.px2size(L.status_h * 0.28), align = "center", valign = "middle", color = Draw.DARK, maxw = w - 40 })

    -- South's hand. A washed-out card is one the rules refuse, whoever's turn it is.
    local hand = g.hands[S]
    local rects = self:handRects(L, w, #hand)
    local received = {}
    if g.trick_number == 0 and g.phase ~= Core.PASSING then
        for i = 1, (g.received_count[S] or 0) do received[g.received[S][i]] = true end
    end
    for i, card in ipairs(hand) do
        local r = shiftRect(rects[i], x, y)
        local legal = g.phase == Core.PASSING or g.phase == Core.TRICK_TAKEN
            or Core.isLegalCard(hand, g.trick, g.hearts_broken, Core.firstTrick(g), card)
        local picked = g.phase == Core.PASSING and self.picked[i]
        CardArt.face(bb, r.x, r.y, r.w, r.h, card, { dim = not legal, selected = picked })
        local tag = picked and _("PASS") or (received[card] and _("new") or nil)
        if tag then
            local th = math.floor(r.h * 0.2)
            Draw.box(bb, r.x + 6, r.y + r.h - th - 6, r.w - 12, th, { fill = Draw.BLACK, r = 6 })
            Draw.text(bb, tag, r.x + r.w / 2, r.y + r.h - th / 2 - 6,
                { size = Draw.px2size(th * 0.62), bold = true, align = "center", valign = "middle", color = Draw.WHITE })
        end
    end
end

--- The score sheet and the end-of-hand screen. mode: "hand" | "game" | "sheet".
function Hearts:paintScore(bb, x, y, w, h, mode)
    local g = self.game
    local m = math.floor(w * 0.03)
    local cy = y + m
    local row_h = math.floor(h * 0.062)
    if mode ~= "sheet" then
        if g.last_hand.moon then
            Draw.box(bb, x + m, cy, w - 2 * m, math.floor(row_h * 0.9), { fill = Draw.BLACK, r = Draw.S(5) })
            Draw.text(bb, string.format(_("%s shot the moon"), SEAT_NAME[g.last_hand.shooter]),
                x + w / 2, cy + row_h * 0.45, { size = Draw.px2size(row_h * 0.5), bold = true, align = "center", valign = "middle", color = Draw.WHITE })
            cy = cy + row_h
        end
        for s = 1, 4 do
            local champion = mode == "game" and not Core.isTied(g) and s == Core.leader(g)
            local rx, rw = x + m, w - 2 * m
            if champion then
                Draw.box(bb, rx, cy, rw, row_h - 8, { fill = Draw.BLACK, r = Draw.S(5) })
            else
                Draw.box(bb, rx, cy, rw, row_h - 8, { fill = Draw.WHITE, border = s == S and Draw.S(2) or Draw.S(1), r = Draw.S(5) })
            end
            local fg = champion and Draw.WHITE or Draw.BLACK
            local mid = cy + (row_h - 8) / 2
            local fs = Draw.px2size(row_h * 0.46)
            Draw.text(bb, SEAT_NAME[s], rx + 18, mid, { size = fs, bold = true, valign = "middle", color = fg })
            Draw.text(bb, string.format("+%d", g.last_hand.scored[s]), rx + rw * 0.30, mid, { size = fs, valign = "middle", color = fg })
            if mode == "game" then
                Draw.text(bb, PLACES[Core.placeOf(g, s)], rx + rw * 0.58, mid, { size = fs, align = "center", valign = "middle", color = fg })
            else
                -- The race to a hundred.
                local bx, bw = rx + rw * 0.42, rw * 0.40
                local bar_h = math.floor(row_h * 0.26)
                local line = math.max(2, Draw.S(1))
                local filled = math.min(bw, math.floor(g.total[s] * bw / Core.TARGET_SCORE))
                if g.total[s] > 0 and filled < bar_h then filled = math.floor(bar_h) end
                if filled > 0 then Draw.rect(bb, bx, mid - bar_h / 2, filled, bar_h, Draw.DARK) end
                Draw.frame(bb, bx, mid - bar_h / 2, bw, bar_h, line, Draw.BLACK)
            end
            Draw.text(bb, tostring(g.total[s]), rx + rw - 18, mid, { size = Draw.px2size(row_h * 0.55), bold = true, align = "right", valign = "middle", color = fg })
            cy = cy + row_h
        end
        -- Where you stand.
        local best, tied = Core.leader(g), Core.isTied(g)
        local second
        for s = 1, 4 do
            if s ~= best and (not second or g.total[s] < g.total[second]) then second = s end
        end
        local margin = g.total[second] - g.total[best]
        local note
        if mode == "game" then
            if tied then
                note = string.format(_("Tied on %d"), g.total[best])
            elseif best == S then
                note = string.format(_("You win by %d"), margin)
            else
                note = string.format(_("%s wins by %d"), SEAT_NAME[best], margin)
            end
        elseif tied then
            local level = 0
            for s = 1, 4 do if g.total[s] == g.total[best] then level = level + 1 end end
            if g.total[S] == g.total[best] then
                note = string.format(_("Level on %d"), g.total[S])
            else
                note = string.format(_("%d level on %d. You are %d behind"), level, g.total[best], g.total[S] - g.total[best])
            end
        elseif best == S then
            note = string.format(_("You lead by %d"), margin)
        else
            note = string.format(_("%s leads. You are %d behind"), SEAT_NAME[best], g.total[S] - g.total[best])
        end
        Draw.text(bb, note, x + w / 2, cy + row_h * 0.4, { size = Draw.px2size(row_h * 0.52), bold = true, align = "center", valign = "middle", maxw = w - 2 * m })
        Draw.text(bb, string.format(_("Lowest wins. First to %d ends it."), Core.TARGET_SCORE), x + w / 2, cy + row_h * 0.95,
            { size = Draw.px2size(row_h * 0.34), align = "center", valign = "middle", color = Draw.DARK })
        cy = cy + row_h * 1.4
    else
        Draw.text(bb, _("Score sheet"), x + w / 2, cy + row_h * 0.5, { size = Draw.px2size(row_h * 0.7), bold = true, align = "center", valign = "middle" })
        cy = cy + row_h * 1.2
    end

    -- Hand by hand, newest last. Shows as many of the latest hands as fit.
    local th = math.floor(row_h * 0.62)
    local avail = y + h - cy - m - th * 2
    local rows = math.max(0, math.floor(avail / th))
    if #self.history > 0 and rows > 0 then
        local colw = (w - 2 * m) / 5
        Draw.rect(bb, x + m, cy, w - 2 * m, 2, Draw.BLACK)
        local fs = Draw.px2size(th * 0.62)
        Draw.text(bb, _("Hand"), x + m + 10, cy + th / 2, { size = fs, bold = true, valign = "middle" })
        for s = 1, 4 do
            Draw.text(bb, SEAT_NAME[s], x + m + colw * s + colw / 2, cy + th / 2, { size = fs, bold = true, align = "center", valign = "middle" })
        end
        cy = cy + th
        Draw.rect(bb, x + m, cy, w - 2 * m, 1, Draw.GRAY)
        local first = math.max(1, #self.history - rows + 1)
        for hnum = first, #self.history do
            local row = self.history[hnum]
            Draw.text(bb, tostring(hnum), x + m + 10, cy + th / 2, { size = fs, valign = "middle" })
            for s = 1, 4 do
                Draw.text(bb, tostring(row[s]), x + m + colw * s + colw / 2, cy + th / 2,
                    { size = fs, align = "center", valign = "middle", bold = row[s] == Core.MOON_POINTS })
            end
            cy = cy + th
        end
        Draw.rect(bb, x + m, cy, w - 2 * m, 2, Draw.BLACK)
        Draw.text(bb, _("Total"), x + m + 10, cy + th / 2, { size = fs, bold = true, valign = "middle" })
        for s = 1, 4 do
            Draw.text(bb, tostring(g.total[s]), x + m + colw * s + colw / 2, cy + th / 2, { size = fs, bold = true, align = "center", valign = "middle" })
        end
    elseif #self.history == 0 then
        Draw.text(bb, _("No hands scored yet"), x + w / 2, cy + th, { size = Draw.px2size(th * 0.7), align = "center", valign = "middle", color = Draw.DARK })
    end
end

--- Menu and how-to geometry: lists of button rectangles, body-local.
function Hearts:menuRects(w, h)
    local bw = math.min(w - 120, math.floor(w * 0.62))
    local bh = math.floor(h * 0.075)
    local x0 = math.floor((w - bw) / 2)
    local rects = {}
    if self.view == "howto" then
        rects.next = { x = x0, y = math.floor(h * 0.80), w = bw, h = bh }
        return rects
    end
    local n = 0
    local top = math.floor(h * 0.37)
    local function add(key, scale)
        local hh = math.floor(bh * (scale or 1))
        rects[key] = { x = x0, y = top + n, w = bw, h = hh }
        n = n + hh + math.floor(h * 0.02)
    end
    if self.has_game then add("resume") end
    add("new")
    add("skill", 0.82)
    add("howto", 0.82)
    return rects
end

function Hearts:paintMenu(bb, x, y, w, h)
    local cx = x + w / 2
    local st = self:stats()
    local g = self.game
    Draw.text(bb, self.has_game and _("Game in play") or _("New table"), cx, y + h * 0.075,
        { size = Draw.px2size(h * 0.05), bold = true, align = "center", valign = "middle" })
    local state = _("Three opponents, one deck, no mercy")
    if self.has_game then
        local part = (g.phase == Core.HAND_OVER) and _("done") or _("part played")
        state = string.format(_("Hand %d, %s"), g.hand_number + 1, part)
    end
    Draw.text(bb, state, cx, y + h * 0.125, { size = Draw.px2size(h * 0.03), align = "center", valign = "middle", maxw = w - 40 })
    local line
    if st.played == 0 then
        line = _("No games yet. Lowest score wins.")
    else
        line = string.format(_("%d played, %d won, best place %s"), st.played, st.won, PLACES[st.best])
    end
    Draw.text(bb, line, cx, y + h * 0.17, { size = Draw.px2size(h * 0.03), align = "center", valign = "middle", maxw = w - 40 })
    -- Your last eight places: filled = won, ring with the place = not won.
    Draw.text(bb, _("Your last eight places"), cx, y + h * 0.222,
        { size = Draw.px2size(h * 0.022), align = "center", valign = "middle", color = Draw.DARK, maxw = w - 40 })
    local cell = math.floor(h * 0.04)
    local pitch = math.floor(cell * 1.5)
    local gx = cx - (8 * pitch - (pitch - cell)) / 2
    for i = 1, 8 do
        local mx, my = gx + (i - 1) * pitch + cell / 2, y + h * 0.28
        local p = self.results[#self.results - 8 + i]
        if p == 1 then
            Draw.disc(bb, mx, my, cell / 2, Draw.BLACK)
        elseif p then
            Draw.circle(bb, mx, my, cell / 2, math.max(3, Draw.S(1.5)), Draw.BLACK)
            Draw.text(bb, tostring(p), mx, my, { size = Draw.px2size(cell * 0.7), bold = true, align = "center", valign = "middle" })
        else
            Draw.disc(bb, mx, my, math.max(4, cell * 0.14), Draw.GRAY)
        end
    end
    local R = self:menuRects(w, h)
    if R.resume then button(bb, shiftRect(R.resume, x, y), _("Pick it up"), { primary = true }) end
    button(bb, shiftRect(R.new, x, y), self.has_game and _("New game") or _("Deal"), { primary = not R.resume })
    button(bb, shiftRect(R.skill, x, y), self.skill == Brain.SHARP and _("Opponents: Sharp (tap for Rookie)") or _("Opponents: Rookie (tap for Sharp)"), {})
    button(bb, shiftRect(R.howto, x, y), _("How to play"), {})
end

function Hearts:paintHowTo(bb, x, y, w, h)
    local page = HOWTO[self.howto_page]
    local m = math.floor(w * 0.08)
    Draw.text(bb, page.title, x + m, y + h * 0.12, { size = Draw.px2size(h * 0.052), bold = true, valign = "middle", maxw = w - 2 * m })
    local ly = y + h * 0.22
    for _i, line in ipairs(page.lines) do
        Draw.text(bb, line, x + m, ly, { size = Draw.px2size(h * 0.034), valign = "middle", maxw = w - 2 * m })
        ly = ly + h * 0.065
    end
    -- Page marks.
    local mark = math.floor(h * 0.04)
    local total = #HOWTO * mark + (#HOWTO - 1) * 10
    local mx = x + (w - total) / 2
    for i = 1, #HOWTO do
        local rx, ry = mx + (i - 1) * (mark + 10), y + h * 0.70
        if i == self.howto_page then
            Draw.box(bb, rx, ry, mark, mark, { fill = Draw.BLACK, r = 6 })
            Draw.text(bb, tostring(i), rx + mark / 2, ry + mark / 2, { size = Draw.px2size(mark * 0.6), bold = true, align = "center", valign = "middle", color = Draw.WHITE })
        else
            Draw.box(bb, rx, ry, mark, mark, { fill = Draw.WHITE, border = 2, r = 6 })
            Draw.text(bb, tostring(i), rx + mark / 2, ry + mark / 2, { size = Draw.px2size(mark * 0.6), align = "center", valign = "middle" })
        end
    end
    local R = self:menuRects(w, h)
    button(bb, shiftRect(R.next, x, y), self.howto_page < #HOWTO and _("Next") or _("Got it"), { primary = true })
end

function Hearts:paintBody(bb, x, y, w, h)
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    if self.view == "howto" then
        self:paintHowTo(bb, x, y, w, h)
    elseif self.view == "sheet" and self.game then
        self:paintScore(bb, x, y, w, h, "sheet")
    elseif self.view == "board" and self.game then
        local phase = self.game.phase
        if phase == Core.HAND_OVER then
            self:paintScore(bb, x, y, w, h, "hand")
        elseif phase == Core.GAME_OVER then
            self:paintScore(bb, x, y, w, h, "game")
        else
            self:paintBoard(bb, x, y, w, h)
        end
    else
        self:paintMenu(bb, x, y, w, h)
    end
end

-- Input ---------------------------------------------------------------------------------------------------------------

local function inside(r, lx, ly)
    return r and lx >= r.x and lx < r.x + r.w and ly >= r.y and ly < r.y + r.h
end

function Hearts:onBodyTap(lx, ly, w, h)
    if self.view == "board" and self.game then
        local g = self.game
        if g.phase == Core.HAND_OVER or g.phase == Core.GAME_OVER then return false end
        local L = self:layout(w, h)
        local rects = self:handRects(L, w, #g.hands[S])
        for i = #rects, 1, -1 do
            local r = rects[i]
            if inside({ x = r.x - L.gap / 2, y = r.y - L.gap / 2, w = r.w + L.gap, h = r.h + L.gap }, lx, ly) then
                return self:tapHandCard(i)
            end
        end
        return false
    end
    local R = self:menuRects(w, h)
    if self.view == "howto" then
        if inside(R.next, lx, ly) then
            if self.howto_page < #HOWTO then
                self.howto_page = self.howto_page + 1
                return true
            end
            self:setView("menu")
        end
        return false
    end
    if self.view ~= "menu" then return false end
    if inside(R.resume, lx, ly) then
        self:setView("board")
    elseif inside(R.new, lx, ly) then
        if self.has_game then
            self:ask(_("Throw away the game in play and deal a new one?"), _("New game"), function() self:newGame() end)
        else
            self:newGame()
        end
    elseif inside(R.skill, lx, ly) then
        self.skill = self.skill == Brain.SHARP and Brain.ROOKIE or Brain.SHARP
        self:save()
        return true
    elseif inside(R.howto, lx, ly) then
        self.howto_page = 1
        self:setView("howto")
    end
    return false
end

function Hearts:getMenuItems()
    local items = {}
    if self.view == "board" then
        table.insert(items, { text = _("Menu"), callback = function() self:leaveBoard() end })
    end
    if self.game then
        table.insert(items, { text = _("Score sheet"), callback = function() self:setView("sheet") end })
    end
    table.insert(items, {
        text = _("Opponents: Sharp") .. (self.skill == Brain.SHARP and "  \u{2713}" or ""),
        callback = function() self.skill = Brain.SHARP; self:save(); self:refreshBody() end,
    })
    table.insert(items, {
        text = _("Opponents: Rookie") .. (self.skill == Brain.ROOKIE and "  \u{2713}" or ""),
        callback = function() self.skill = Brain.ROOKIE; self:save(); self:refreshBody() end,
    })
    table.insert(items, { text = _("Reset record"), callback = function()
        self:ask(_("Reset the record of games played?"), _("Reset"), function()
            self.results = {}
            self:save()
            self:refreshBody()
        end)
    end })
    return items
end

return Hearts
