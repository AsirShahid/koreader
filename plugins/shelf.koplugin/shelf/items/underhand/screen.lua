--[[--
Underhand screen: a port of CrossPlay's UnderhandActivity (the card game by Spoopy Squad, Cornell GDIAC, 2017).

One screen carries a run. The card's words sit at the top, its options stack under them and what you hold is a
bar of symbols along the bottom. Tap an option to take it. Where something can pay a cost more than one way, the
option shows a chip per way; a tap on the black one (or anywhere else on the option) pays that way, a tap on
another chip pays that way. When the chips do not fit, a tap on CHOOSE opens a paying panel where you tap the
symbols in the bar. Tap the bar for how to play.

Views: the menu (gods summoned, how to play, give up or start over), the card, the end of a run and the guide.
Back goes one step: paying -> the card's options, how to play -> where it was opened from, the card or the end
-> the menu, the menu -> out.

Page buttons: on the card, the back button moves a marker over the options and the forward button takes the
marked one; on panels and pages the forward button carries on and the back button goes back.

The rules are core.lua, the words are view.lua, the drawing is paint.lua.
]]

local Core = require("shelf/items/underhand/core")
local View = require("shelf/items/underhand/view")
local Paint = require("shelf/items/underhand/paint")
local Ui = require("shelf/items/underhand/ui")
local data = require("shelf/items/underhand/data")
local GameScreen = require("shelf/lib/screen")
local Store = require("shelf/lib/store")
local _ = require("gettext")

local RESOURCES = 6

local Underhand = GameScreen:extend{
    item_id = "underhand",
    title = _("Underhand"),
}

-- Models --------------------------------------------------------------------------------------------

-- Capitals for the notes under an option, but "3 x" keeps its lower-case x.
local function capitals(text)
    return (text:upper():gsub("(%d) X ", "%1 x "))
end

-- A card whose only open options end the run: no card follows, so no warning.
local function lastCard(cards, g)
    local card = cards:card(g.card)
    if not card or g.phase ~= "choosing" then return false end
    for k, o in ipairs(card.options) do
        if not o.lose and View.optionState(g, cards, k) == "open" then return false end
    end
    return true
end

-- Whether the choice just made changed the deck or lost something at random: those show a panel.
local function notable(g)
    if #g.added > 0 or g.reshuffled then return true end
    for r = 1, RESOURCES do
        if g.lost[r] > 0 then return true end
    end
    return false
end

--- The model of the card screen for a game (see paint.lua). opts: show_outcome, paying_for, picked, guide.
local function cardModel(cards, g, opts)
    opts = opts or {}
    local card = cards:card(opts.show_outcome and g.played or g.card)
    local m = {
        guide = opts.guide or false,
        turn = g.turn,
        title = "", flavor = "",
        deck = #g.draw,
        held = Core.copy(g.held),
        odds = { greed = 0, police = 0, desperate = 0 },
        rolls = { greed = 0, police = 0, desperate = 0 },
        last_paid = {}, last_gained = {},
        panel = "options",
        option_count = 0, options = {},
        chose = "", paid = {}, gained = {}, lost = {}, outcome = "",
        seen_count = 0, seen_titles = {}, discard = {}, may_discard = false,
        paying_for = 0, picked = Core.zeros(), pickable = {}, picked_exactly = false, saves_last_food = false,
    }
    if card then
        m.title = card.title:upper()
        m.flavor = View.flavorText(cards, card)
    end
    if not opts.show_outcome and not lastCard(cards, g) then
        m.odds = View.chances(g)
        m.rolls = Core.punishmentOdds(g)
    end
    if not opts.show_outcome then
        local left = Core.copy(g.paid)
        for r = 1, RESOURCES do left[r] = left[r] + g.lost[r] end
        m.last_paid = View.tokensOf(left)
        m.last_gained = View.tokensOf(g.gained)
    end
    if not card then return m end

    m.option_count = #card.options
    for k = 1, #card.options do
        local row = {
            text = View.optionText(cards, card, k), state = "open", give = {}, get = {}, note = "",
            why = { words = "", tokens = {} }, ways = 0, way_parts = {}, chooses = false, guarded = false,
        }
        m.options[k] = row
        if not opts.show_outcome then
            row.state = View.optionState(g, cards, k)
            row.get = View.getTokens(g, k)
            row.give = View.giveTokens(g, cards, k)
            local open = row.state == "open"
            local ways = open and #View.choices(g, cards, k) or 0
            row.guarded = ways > 0 and View.buysNothing(g, cards, k)
            row.chooses = ways > 1 or row.guarded
            row.note = View.effectLine(g, cards, k)
            if not open then
                row.why = View.whyNot(g, cards, k)
            elseif row.guarded then
                row.note = "No suspicion: relics buy nothing"
            else
                local shown, parts = View.chips(g, cards, k, 4)
                row.ways = shown <= 4 and shown or 0
                row.way_parts = parts or {}
            end
            row.note = capitals(row.note)
        end
    end

    if opts.show_outcome then
        m.panel = "outcome"
        m.chose = g.played_option > 0 and View.optionText(cards, card, g.played_option) or ""
        m.paid = View.tokensOf(g.paid)
        m.gained = View.tokensOf(g.gained)
        m.lost = View.tokensOf(g.lost)
        m.outcome = View.deckSentence(g, cards)
    elseif g.phase == "foresight" then
        m.panel = "foresight"
        m.seen_count = #g.seen
        m.may_discard = g.may_discard
        for i = 1, #g.seen do
            local seen = cards:card(g.seen[i])
            m.seen_titles[i] = seen and seen.title or "?"
            m.discard[i] = g.seen_out[i] and true or false
        end
    elseif opts.paying_for and opts.paying_for >= 1 and opts.paying_for <= #card.options then
        m.panel = "paying"
        m.paying_for = opts.paying_for
        m.picked = Core.copy(opts.picked)
        for r = 1, RESOURCES do m.pickable[r] = View.canAdd(g, cards, opts.paying_for, opts.picked, r) end
        m.picked_exactly = Core.exact(g, cards, opts.paying_for, opts.picked)
        m.saves_last_food = View.savesLastFood(g, cards, opts.paying_for)
        if not lastCard(cards, g) then
            local after = Core.copy(g.held)
            for r = 1, RESOURCES do after[r] = after[r] - opts.picked[r] + g.gain[opts.paying_for][r] end
            m.rolls = Core.punishmentOdds(g, after)
        end
    end
    return m
end

--- The end screen model for a finished run.
local function endModel(cards, g, profile)
    local m = { won = g.phase == "won", headline = "", detail = { "", "" } }
    if m.won then
        local god = cards:god(g.god)
        m.headline = god.name:upper()
        local serving = Core.summonedCount(profile)
        m.detail[1] = string.format("has answered your call on turn %d. %d of %d gods now %s you.",
            g.turn, serving, cards:godCount(), serving == 1 and "serves" or "serve")
        local a, b = cards:card(god.unlock[1]), cards:card(god.unlock[2])
        m.detail[2] = string.format("Your next run's deck adds \"%s\" and \"%s\".", a and a.title or "?", b and b.title or "?")
        return m
    end
    if g.loss == "gaveup" then
        m.headline = "THE CULT DISBANDS"
        m.detail[1] = string.format("You gave the run up on turn %d.", g.turn)
        m.detail[2] = "The gods you have summoned stay summoned."
        return m
    end
    m.headline = "THE CULT FALLS"
    local card = cards:card(g.loss == "choice" and g.played or g.card)
    local title = card and card.title or "?"
    if g.loss == "choice" then
        m.detail[1] = string.format("%s: %s.", title, (card and g.played_option > 0) and View.optionText(cards, card, g.played_option) or "")
    elseif g.loss == "stuck" then
        m.detail[1] = string.format("Nothing \"%s\" asked for could be paid.", title)
    else
        m.detail[1] = "The deck ran out of cards."
    end
    m.detail[2] = string.format("It lasted %d turns.", g.turn)
    return m
end

-- State ---------------------------------------------------------------------------------------------

local function validProfile(p, cards)
    if type(p) ~= "table" then return nil end
    local gods = cards:godCount()
    local summoned = tonumber(p.summoned) or 0
    summoned = math.floor(summoned) % (2 ^ gods)  -- only bits of gods that exist
    local previous = tonumber(p.previous) or 0
    if previous < 0 or previous > gods then previous = 0 end
    return { summoned = summoned, previous = math.floor(previous), tutorial_done = p.tutorial_done == true }
end

function Underhand:setup()
    self.cards = Core.Cards.new(data)
    local fits, why = self.cards:rulesFit()
    assert(fits, why)
    self.state = { profile = Core.newProfile(), in_run = false, show_outcome = false, game = nil }
    self.rng = nil
    self.view = "menu"
    self.paying_for, self.picked = nil, Core.zeros()
    self.help_from, self.help_page, self.guide_then_run = "menu", 1, false
    self.confirm_give_up, self.confirm_start_over, self.save_set_aside = false, false, false
    self.cursor = nil
    self.frames = 0
    self.hits = {}

    local saved = Store.load(self.item_id)
    if saved ~= nil then
        local profile = validProfile(saved.profile, self.cards)
        if not profile then
            self.save_set_aside = true
        else
            self.state.profile = profile
            -- A run these cards cannot continue is dropped and the profile kept.
            if saved.in_run and Core.valid(saved.game, self.cards)
                and (saved.game.phase == "choosing" or saved.game.phase == "foresight") then
                self.state.in_run = true
                self.state.game = saved.game
                self.state.show_outcome = saved.show_outcome == true and saved.game.phase == "choosing" and saved.game.played ~= 0
            end
            self.rng = Core.Rng.fromState(saved.rng)
        end
    end
    self.view = self.state.in_run and "play" or "menu"
    self.status = self.view == "play" and _("The card") or _("Menu")
end

function Underhand:save()
    local s = self.state
    local out = { profile = s.profile, in_run = s.in_run, rng = self.rng and self.rng:state() or nil }
    if s.in_run then
        out.game = s.game
        out.show_outcome = s.show_outcome
    end
    Store.save(self.item_id, out)
end

-- Actions -----------------------------------------------------------------------------------------

-- Anything that changes the screen (not just a card's contents) gets a full refresh, and so does every twelfth
-- frame, so a long run of fast refreshes does not leave ghosts of earlier cards.
function Underhand:changeView(view)
    self.view = view
    self.full_next = true
    self.cursor = nil
    local names = { menu = _("Menu"), play = _("The card"), ["end"] = _("Run over"), help = _("How to play") }
    if self.title_bar then self:setStatus(names[view] or "") end
end

function Underhand:newSeed()
    local clock = math.floor(os.clock() * 1000000)
    return (os.time() * 2654435 + clock * 40503 + self.state.profile.summoned * 977) % 4503599627370496 + 1
end

function Underhand:newRun()
    local seed = self.next_seed or self:newSeed()
    self.next_seed = nil
    self.rng = Core.Rng.new(seed)
    local s = self.state
    s.game = Core.start(self.cards, s.profile, self.rng)
    s.in_run = true
    s.show_outcome = false
    self.save_set_aside = false
    self.paying_for, self.picked = nil, Core.zeros()
    self.confirm_give_up, self.confirm_start_over = false, false
    self:changeView("play")
    self:afterChoice()
end

-- Takes option k: pays it at once when there is only one way, otherwise opens the paying panel.
function Underhand:take(k)
    local g = self.state.game
    if View.optionState(g, self.cards, k) ~= "open" then return end
    local ways = View.choices(g, self.cards, k)
    local guarded = #ways == 1 and View.buysNothing(g, self.cards, k)
    if #ways > 1 or guarded then
        self.paying_for = k
        self.picked = guarded and Core.zeros() or View.common(g, self.cards, k)
        return
    end
    self:pay(k, ways[1])
end

function Underhand:pay(k, offer)
    local g = self.state.game
    if not Core.choose(g, self.cards, k, offer, self.rng) then return end
    self.paying_for, self.picked = nil, Core.zeros()
    self:afterChoice()
end

-- After a choice, or a new run: the run ends, or the next card is on the table.
function Underhand:afterChoice()
    local s = self.state
    local g = s.game
    if g.phase == "won" or g.phase == "lost" then
        self.ended = g
        Core.finish(s.profile, g)
        s.in_run = false
        s.show_outcome = false
        self:changeView("end")
    else
        s.show_outcome = g.phase == "choosing" and g.played ~= 0 and notable(g)
    end
    self:save()
end

function Underhand:openHelp(from, then_run)
    self.guide_then_run = then_run or false
    self.help_from = from
    self.help_page = 1
    self:changeView("help")
end

--- One tap area's action. Returns nothing; the screen repaints afterwards.
function Underhand:route(action, value)
    local s = self.state
    local view = self.view
    if view == "menu" then
        if self.confirm_give_up then
            if action == "endrun" then
                self.confirm_give_up = false
                Core.giveUp(s.game)
                self:afterChoice()
            elseif action == "cancel" then
                self.confirm_give_up = false
                self:changeView("play")
            end
        elseif action == "main" then
            if s.in_run then
                self:changeView("play")
            elseif not s.profile.tutorial_done then
                self:openHelp("menu", true)
            else
                self:newRun()
            end
        elseif self.confirm_start_over then
            if action == "replay" or action == "forget" then
                if action == "replay" then Core.replayTutorial(s.profile) else Core.startOver(s.profile) end
                self:save()
            end
            if action == "replay" or action == "forget" or action == "cancel" then
                self.confirm_start_over = false
                self.full_next = true
            end
        elseif action == "startover" and not s.in_run then
            self.confirm_start_over = true
            self.full_next = true
        elseif action == "givegup" then
            self.confirm_give_up = true
            self.full_next = true
        elseif action == "help" then
            self:openHelp("menu", false)
        end
    elseif view == "play" then
        local g = s.game
        if action == "option" then
            self:take(value)
        elseif action == "way" then
            if not self.paying_for and View.optionState(g, self.cards, value.k) == "open" then
                local ways = View.choices(g, self.cards, value.k)
                if value.way <= #ways and value.way <= 4 then self:pay(value.k, ways[value.way]) end
            end
        elseif action == "pay" then
            if value == self.paying_for and Core.exact(g, self.cards, self.paying_for, self.picked) then
                self:pay(self.paying_for, self.picked)
            end
        elseif action == "pick" then
            if self.paying_for and View.canAdd(g, self.cards, self.paying_for, self.picked, value) then
                self.picked[value] = self.picked[value] + 1
            end
        elseif action == "unpick" then
            if self.paying_for and value >= 1 and value <= RESOURCES and self.picked[value] > 0 then
                self.picked[value] = self.picked[value] - 1
            end
        elseif action == "help" then
            self:openHelp("play", false)
        elseif action == "cancel" then
            self.paying_for, self.picked = nil, Core.zeros()
        elseif action == "continue" then
            if s.show_outcome then
                s.show_outcome = false
                self:save()
            elseif g.phase == "foresight" then
                Core.endForesight(g, self.cards, self.rng)
                self:afterChoice()
                s.show_outcome = false
                self:save()
            end
        elseif action == "seen" then
            Core.toggleDiscard(g, value)
            self:save()
        end
    elseif view == "end" then
        if action == "newrun" then
            self:newRun()
        elseif action == "menu" then
            self:changeView("menu")
        end
    elseif view == "help" then
        if action == "helppage" then
            if value < #View.GUIDE then
                self.help_page = value + 1
            elseif self.guide_then_run then
                self.guide_then_run = false
                self:newRun()
            else
                self:changeView(self.help_from)
            end
        end
    end
    self.cursor = nil
end

--- Back: one step out. True when there is nowhere left to go (the screen closes).
function Underhand:back()
    local view = self.view
    if view == "play" and self.paying_for then
        self.paying_for, self.picked = nil, Core.zeros()
    elseif view == "menu" and (self.confirm_give_up or self.confirm_start_over) then
        self.confirm_give_up, self.confirm_start_over = false, false
        self.full_next = true
    elseif view == "help" then
        self.guide_then_run = false
        self:changeView(self.help_from)
    elseif view == "play" or view == "end" then
        self:changeView("menu")
    else
        return true
    end
    return false
end

-- Drawing -----------------------------------------------------------------------------------------

function Underhand:menuModel()
    local s = self.state
    local m = {
        in_run = s.in_run,
        save_set_aside = self.save_set_aside and not s.in_run,
        confirm_give_up = self.confirm_give_up and s.in_run,
        may_start_over = not s.in_run and (s.profile.tutorial_done or s.profile.summoned ~= 0),
        tutorial = not s.profile.tutorial_done,
        turn = s.game and s.game.turn or 0,
        gods = {},
    }
    m.confirm_start_over = self.confirm_start_over and m.may_start_over
    for g = 1, self.cards:godCount() do
        m.gods[g] = { name = self.cards:god(g).name, summoned = Core.isSummoned(s.profile, g) }
    end
    return m
end

function Underhand:paintBody(bb, x, y, w, h)
    local P = Ui.Painter.new(bb, x, y, w, h)
    local s = self.state
    if self.view == "play" and s.game then
        local m = cardModel(self.cards, s.game, { show_outcome = s.show_outcome, paying_for = self.paying_for, picked = self.picked })
        Paint.card(P, w, h, m, self.cursor)
    elseif self.view == "menu" then
        Paint.menu(P, w, h, self:menuModel())
    elseif self.view == "end" and self.ended then
        Paint.finish(P, w, h, endModel(self.cards, self.ended, s.profile))
    elseif self.view == "help" then
        local lesson = View.GUIDE[self.help_page]
        local g = View.lessonGame(lesson, self.cards)
        local m = cardModel(self.cards, g, { guide = true })
        Paint.guide(P, w, h, {
            page = self.help_page, pages = #View.GUIDE, lesson = lesson.lesson, title = lesson.title,
            caption = lesson.caption, option = lesson.option, card = m,
        })
    end
    self.hits = P.hits
end

-- Input -------------------------------------------------------------------------------------------

-- Repaints after a change: a plain refresh of the body, or a full one for a change of screen and every twelfth frame.
function Underhand:repaint()
    self.frames = self.frames + 1
    if self.full_next or self.frames % 12 == 0 then
        self.full_next = false
        self:refresh("full")
    else
        self:refreshBody()
    end
end

function Underhand:onBodyTap(lx, ly)
    local area = Ui.hitAt(self.hits, lx, ly)
    if not area then return false end
    self:route(area.action, area.value)
    self:repaint()
    return false
end

function Underhand:onBodySwipe(direction)
    if self.view == "help" and direction == "east" and self.help_page > 1 then
        self.help_page = self.help_page - 1
        self:repaint()
    end
    return false
end

-- The options a marker can rest on.
function Underhand:openOptions()
    local out = {}
    local s = self.state
    if self.view ~= "play" or not s.game or s.show_outcome or self.paying_for or s.game.phase ~= "choosing" then return out end
    for k = 1, #self.cards:card(s.game.card).options do
        if View.optionState(s.game, self.cards, k) == "open" then out[#out + 1] = k end
    end
    return out
end

function Underhand:onKeyPrev()
    local s = self.state
    if self.view == "help" then
        if self.help_page > 1 then self.help_page = self.help_page - 1 self:repaint() end
    elseif self.view == "play" and self.paying_for then
        self:route("cancel")
        self:repaint()
    elseif self.view == "play" then
        local open = self:openOptions()
        if #open > 0 then
            local at = 0
            for i, k in ipairs(open) do if k == self.cursor then at = i end end
            self.cursor = open[(at - 2) % #open + 1]
            self:refreshBody("fast")
        end
    elseif self.view == "menu" or self.view == "end" then
        self:onShelfClose()
    end
    return false
end

function Underhand:onKeyNext()
    local s = self.state
    if self.view == "help" then
        self:route("helppage", self.help_page)
        self:repaint()
    elseif self.view == "play" then
        local g = s.game
        if self.paying_for then
            if Core.exact(g, self.cards, self.paying_for, self.picked) then
                self:route("pay", self.paying_for)
                self:repaint()
            end
        elseif s.show_outcome or g.phase == "foresight" then
            self:route("continue")
            self:repaint()
        elseif self.cursor then
            self:route("option", self.cursor)
            self:repaint()
        else
            local open = self:openOptions()
            if #open > 0 then
                self.cursor = open[1]
                self:refreshBody("fast")
            end
        end
    elseif self.view == "menu" then
        self:route("main")
        self:repaint()
    elseif self.view == "end" then
        self:route("newrun")
        self:repaint()
    end
    return false
end

-- The back key steps back; the title bar's X closes at once.
function Underhand:onShelfClose()
    if self:back() then
        self:close()
    else
        self:repaint()
    end
    return true
end

function Underhand:getMenuItems()
    local s = self.state
    local items = {}
    if self.view ~= "menu" then
        table.insert(items, { text = _("Menu"), callback = function()
            if self.view == "help" then self.guide_then_run = false end
            self.paying_for, self.picked = nil, Core.zeros()
            self:changeView("menu")
            self:repaint()
        end })
    end
    if self.view ~= "help" then
        table.insert(items, { text = _("How to play"), callback = function()
            self:openHelp(self.view == "play" and "play" or (self.view == "end" and "end" or "menu"), false)
            self:repaint()
        end })
    end
    if s.in_run and self.view ~= "end" then
        table.insert(items, { text = _("Give up this run"), callback = function()
            self:ask(_("Give up this run? It cannot be undone."), _("Give up"), function()
                if self.state.in_run then
                    Core.giveUp(self.state.game)
                    self:afterChoice()
                    self:repaint()
                end
            end)
        end })
    end
    return items
end

return Underhand
