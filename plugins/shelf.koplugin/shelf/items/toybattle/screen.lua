--[[--
Toy Battle screen. Port of CrossPlay's ToyBattleActivity and its screens, minus two-device (nearby) play.

One GameScreen with the shell of the C++ app as modes: menu (the front door), setup, maps, howto, board, brief
(the "?" card), result. Everything is drawn in the body and tapped through a hit list built while painting, the
way the C++ builds its interaction table.

Playing: tap a troop on your rack, then tap a marked base. Questions about effects appear as buttons (Skip, Take).
Page buttons: forward moves a marker through the choices on screen, back confirms the marked choice.
The computer thinks in slices (a coroutine resumed from timers) so the screen never freezes.
]]

local Art = require("shelf/items/toybattle/art")
local Brain = require("shelf/items/toybattle/brain")
local Core = require("shelf/items/toybattle/core")
local Draw = require("shelf/lib/draw")
local Flow = require("shelf/items/toybattle/flow")
local GameScreen = require("shelf/lib/screen")
local Howto = require("shelf/items/toybattle/howto")
local Store = require("shelf/lib/store")
local _ = require("gettext")

local bit = require("bit")
local band, lshift = bit.band, bit.lshift
local floor, max, min = math.floor, math.max, math.min
local BLACK, WHITE, LIGHT, GRAY = Draw.BLACK, Draw.WHITE, Draw.LIGHT, Draw.GRAY
local fs = Art.fs

local TB = GameScreen:extend{
    item_id = "toybattle",
    title = _("Toy Battle"),
    rules = Howto.RULES,
}

-- Where Back goes from each mode (the C++ `back()`).
local BACK = { setup = "menu", maps = "setup", howto = "menu", board = "menu", brief = "board", result = "menu" }

local SKILL_NAMES = {
    [0] = _("Recruit"), _("Sergeant"), _("General"),
}
local SKILL_BLURBS = {
    [0] = _("Looks one move ahead"), _("Reads your reply"), _("Weighs both ways to win"),
}
local SPECIAL_NAMES = {
    [Core.RECALL] = _("Recall"), [Core.DRAW] = _("Draw"), [Core.SHOVE] = _("Shove"), [Core.EXHUME] = _("Exhume"),
    [Core.SUPPRESS] = _("Pin"), [Core.GATE] = _("Gate"), [Core.NULLIFY] = _("No effects"),
}

local DEFAULT_OPTIONS = { terrain = Core.CASTLE_FIELD, skill = Brain.GENERAL, specialBases = true, side = 0 }

-- Titlecase for map names printed in capitals in the data.
local function titleCase(s)
    local out = s:lower():gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end)
    return (out:gsub(" Of ", " of "))
end

local function terrainName(index) return titleCase(Core.terrainAt(index).name) end

-- Setup and saving -------------------------------------------------------------------

function TB:setup()
    local saved = Store.load(self.item_id) or {}
    local o = saved.options or {}
    self.options = {
        terrain = (type(o.terrain) == "number" and o.terrain >= 0 and o.terrain < Core.TERRAIN_COUNT and o.terrain ~= Core.HIDDEN_TERRAIN)
            and floor(o.terrain) or DEFAULT_OPTIONS.terrain,
        skill = (o.skill == 0 or o.skill == 1 or o.skill == 2) and o.skill or DEFAULT_OPTIONS.skill,
        specialBases = o.specialBases ~= false,
        side = o.side == 1 and 1 or 0,
    }
    self.played = tonumber(saved.played) or 0
    self.won = tonumber(saved.won) or 0
    self.hits = {}
    self.mode = "menu"
    self.howtoPage, self.mapPage = 1, 1
    self.draft = Flow.newDraft()
    self.token = 0
    -- Continue means something the moment the app appears: load a game that was left in the middle.
    self.game, self.seat, self.recorded = nil, 0, false
    if saved.game and (saved.seat == 0 or saved.seat == 1) then
        local ok, good = pcall(Core.isWellFormed, saved.game)
        if ok and good and saved.game.phase == Core.PLAYING then
            self.game, self.seat = saved.game, saved.seat
        end
    end
end

function TB:save()
    local game = (self.game and self.game.phase == Core.PLAYING) and self.game or nil
    Store.save(self.item_id, {
        options = self.options, played = self.played, won = self.won,
        game = game, seat = self.seat,
    })
end

function TB:hasSave()
    return self.game ~= nil and self.game.phase == Core.PLAYING
end

-- Shell ------------------------------------------------------------------------------

function TB:go(mode)
    if self.mode == "board" and mode ~= "board" and mode ~= "brief" and mode ~= "result" then
        self.token = self.token + 1 -- stop a computer move that is still being thought about
        self.thinking = false
    end
    self.mode = mode
    self.cursor = nil
    self.hits = {}
    local status = ""
    if mode == "board" and self.game then status = terrainName(self.game.terrain) end
    if self.title_bar then self:setStatus(status) end
    if mode == "board" then self:afterChange() end
end

function TB:close()
    local mode = self.mode
    if mode == "menu" then return GameScreen.close(self) end
    if mode == "howto" and self.howtoPage > 1 then
        self.howtoPage = self.howtoPage - 1
        self:refreshBody()
        return
    end
    if mode == "board" then self:safeSave() end
    self:go(BACK[mode] or "menu")
    self:refresh("full")
end

function TB:getMenuItems()
    local items = {}
    if self.mode ~= "menu" then
        table.insert(items, { text = _("Main menu"), callback = function() self:safeSave() self:go("menu") self:refresh("full") end })
    end
    table.insert(items, { text = _("Reset record"), callback = function()
        self.played, self.won = 0, 0
        self:refreshBody()
    end })
    return items
end

function TB:newGame()
    local o = self.options
    local seed = Core.mix32(os.time() + floor(os.clock() * 1000000) + (self.played + 1) * 7919)
    self.game = Core.newGame(seed, o.terrain, 0, o.specialBases)
    self.seat = o.side
    self.draft = Flow.newDraft()
    self.notice, self.event = nil, nil
    self.recorded = false
    self.thinking = false
    self.token = self.token + 1
    self:safeSave()
    self:go("board")
    self:refresh("full")
end

-- Records the finish once: the game stops being resumable and the record line changes.
function TB:recordResult()
    if self.recorded then return end
    self.recorded = true
    self.played = self.played + 1
    if self.game.winner == self.seat then self.won = self.won + 1 end
    self:safeSave()
end

-- The computer's turn ------------------------------------------------------------------

function TB:isMyTurn()
    local g = self.game
    return g ~= nil and g.phase == Core.PLAYING and g.turn == self.seat
end

-- Called after any change to the position: records a finish, or sets the computer thinking.
function TB:afterChange()
    local g = self.game
    if not g then return end
    if g.phase == Core.GAME_OVER then
        self:recordResult()
        return
    end
    if g.turn ~= self.seat and not self.thinking and self.mode == "board" then self:startThinking() end
end

function TB:startThinking()
    self.thinking = true
    self.token = self.token + 1
    local token = self.token
    self:later(0.15, function()
        if token ~= self.token or not self.game or self.game.phase ~= Core.PLAYING then self.thinking = false return end
        local seat = self.game.turn
        local obs = Brain.observe(self.game, seat)
        local skill = self.options.skill
        self.think_co = coroutine.create(function()
            return Brain.chooseMove(obs, skill, function()
                if os.clock() - self.slice_start > 0.08 then coroutine.yield() end
            end)
        end)
        self:thinkStep(token)
    end)
end

function TB:thinkStep(token)
    if token ~= self.token then self.thinking = false return end
    self.slice_start = os.clock()
    local ok, move = coroutine.resume(self.think_co)
    if not ok then
        self.thinking = false
        error(move)
    end
    if coroutine.status(self.think_co) ~= "dead" then
        self:later(0.02, function() self:thinkStep(token) end)
        return
    end
    self.thinking = false
    local g = self.game
    local before = g
    local desc = self:describeMove(g, move)
    if not Core.apply(g, move) then
        -- Cannot happen (the brain only offers legal moves); fall back to a draw rather than stalling.
        if not Core.apply(g, Core.drawMove()) then
            local steps = Core.legalPlacements(g, g.turn, 1)
            if steps[1] then Core.apply(g, Core.placeMove(steps[1].slot, steps[1].kind, steps[1].useEffect)) end
        end
        desc = _("They played.")
    end
    self.event = desc
    self.notice = nil
    self:afterChange()
    self:refreshBody()
end

local TROOP_LOWER = { [0] = "Kwak", "Skully", "Cap'n", "Jumbo", "Hook", "XB-42", "Star", "Roxy" }

-- One short line about what the computer just did.
function TB:describeMove(g, move)
    if move.kind == "draw" then return _("They drew troops.") end
    local names = {}
    for _i, st in ipairs(move.steps) do names[#names + 1] = TROOP_LOWER[st.kind] end
    local text = string.format(_("They placed %s."), table.concat(names, _(" and ")))
    local b = Core.terrainAt(g.terrain)
    if move.steps[1].slot >= b.baseCount then return text end
    for _i, st in ipairs(move.steps) do
        if st.useEffect then
            if st.kind == Core.JUMBO and st.target then text = text .. " " .. _("They removed one of yours.") end
            if st.kind == Core.XB42 then text = text .. " " .. _("They shot a troop off your rack.") end
            if st.kind == Core.SKULLY or st.kind == Core.STAR then text = text .. " " .. _("They drew from the reserve.") end
        end
        if st.useBase then text = text .. " " .. _("They used the base.") end
    end
    return text
end

-- Playing a move ----------------------------------------------------------------------------

function TB:commit()
    local g = self.game
    if not Core.apply(g, self.draft.move) then
        Flow.clear(self.draft)
        return false
    end
    Flow.clear(self.draft)
    self.notice, self.event = nil, nil
    self.cursor = nil
    self:afterChange()
    return true
end

function TB:promptText()
    local g = self.game
    if g.phase ~= Core.PLAYING then
        local mine = g.winner == self.seat
        if g.winner == Core.NOSEAT then return _("A draw: nobody could move") end
        if g.ending == Core.END_HQ then
            return mine and _("You win: their H.Q. is taken") or _("You lose: your H.Q. is taken")
        elseif g.ending == Core.END_MEDALS then
            return mine and _("You win on medals") or _("They win on medals")
        elseif g.ending == Core.END_STUCK then
            return mine and _("You win: nobody could move") or _("You lose: nobody could move")
        end
        return mine and _("You win") or _("You lose")
    end
    if g.turn ~= self.seat then return _("They are thinking\u{2026}") end
    local ask = Flow.pending(g, self.draft)
    if ask == Flow.TROOP then
        return #self.draft.move.steps > self.draft.step and _("And one more") or _("Tap a troop, or draw two")
    elseif ask == Flow.SLOT then return _("Tap a base")
    elseif ask == Flow.JUMBO_VICTIM then return _("Remove an adjacent troop?")
    elseif ask == Flow.DRAW_OFFER then return _("Reinforcements?")
    elseif ask == Flow.STEAL_OFFER then return _("Shoot into their rack?")
    elseif ask == Flow.CHAIN_OFFER then return _("Place a second troop?")
    elseif ask == Flow.RECALL_FROM then return _("Call one of yours home?")
    elseif ask == Flow.SHOVE_FROM then return _("Shove one of theirs?")
    elseif ask == Flow.SHOVE_TO then return _("Shove it where?")
    elseif ask == Flow.EXHUME_KIND then return _("Raise one from the discard?")
    elseif ask == Flow.BASE_OFFER then return _("Use the base?")
    end
    return ""
end

-- What the board shows right now, computed once per pass.
function TB:state()
    local g, d = self.game, self.draft
    local st = { ask = Flow.pending(g, d) }
    st.shown = Flow.projected(g, d)
    st.mine = self:isMyTurn()
    st.cand = st.mine and Flow.candidateSlots(g, d) or 0
    st.offer = st.mine and Flow.candidateTroops(g, d) or 0
    st.picking = #d.move.steps > d.step or d.slotChosen
    -- What the rack row shows: your hand, or your discard while the graves ask.
    st.row = {}
    if st.mine and st.ask == Flow.EXHUME_KIND then
        st.raising = true
        for k = 0, 7 do
            for _j = 1, Flow.discardLeft(g, d, k) do st.row[#st.row + 1] = k end
        end
    else
        for k = 0, 7 do
            for _j = 1, Core.rackCount(st.shown, self.seat, k) do st.row[#st.row + 1] = k end
        end
    end
    return st
end

function TB:say(text)
    self.notice = text
end

function TB:tapTile(position)
    local st = self:state()
    local kind = st.row[position]
    if not kind or not st.mine then return false end
    local g, d = self.game, self.draft
    if st.ask == Flow.EXHUME_KIND then
        if Flow.answerTarget(g, d, kind) then
            self:say(Howto.TROOP_TOASTS[kind])
            if Flow.pending(g, d) == Flow.READY then self:commit() end
        end
        return true
    end
    if Flow.answerTroop(g, d, kind) then
        self:say(Howto.TROOP_TOASTS[kind])
    else
        self:say(Howto.REFUSALS[Flow.whyNotTroop(g, d, kind)])
    end
    return true
end

function TB:tapSlot(slot)
    local st = self:state()
    if not st.mine then return false end
    local g, d = self.game, self.draft
    local why = Flow.whyNotSlot(g, d, slot)
    if why ~= "none" then
        self:say(Howto.REFUSALS[why])
        return true
    end
    local took
    if st.ask == Flow.SLOT then took = Flow.answerSlot(g, d, slot) else took = Flow.answerTarget(g, d, slot) end
    if took then
        self.notice = nil
        if Flow.pending(g, d) == Flow.READY then self:commit() end
    end
    return true
end

-- Button and key actions -------------------------------------------------------------------

function TB:onAction(id, arg)
    local g, d = self.game, self.draft
    if id == "tile" then return self:tapTile(arg) end
    if id == "slot" then return self:tapSlot(arg) end
    -- Menu
    if id == "continue" then
        if self:hasSave() then self:go("board") self:refresh("full") end
        return false
    elseif id == "play" then
        self:go("setup") self:refresh("full")
        return false
    elseif id == "howto" then
        self.howtoPage = 1
        self:go("howto") self:refresh("full")
        return false
    -- Setup
    elseif id == "row_map" then
        self.mapPage = 1
        self:go("maps") self:refresh("full")
        return false
    elseif id == "row_skill" then
        self.options.skill = (self.options.skill + 1) % Brain.SKILL_COUNT
        return true
    elseif id == "row_side" then
        self.options.side = 1 - self.options.side
        return true
    elseif id == "row_bases" then
        self.options.specialBases = not self.options.specialBases
        return true
    elseif id == "start" or id == "again" then
        self:newGame()
        return false
    elseif id == "pickmap" then
        self.options.terrain = arg
        self:go("setup") self:refresh("full")
        return false
    elseif id == "mappage" then
        local pages = self.map_pages or 1
        self.mapPage = ((self.mapPage - 1 + arg) % pages) + 1
        return true
    -- How to play
    elseif id == "next" then
        if self.howtoPage >= Howto.pageCount then
            self:go("menu") self:refresh("full")
            return false
        end
        self.howtoPage = self.howtoPage + 1
        return true
    elseif id == "prev" then
        if self.howtoPage <= 1 then
            self:go("menu") self:refresh("full")
            return false
        end
        self.howtoPage = self.howtoPage - 1
        return true
    -- Board
    elseif id == "draw" then
        if not self:isMyTurn() or not Flow.empty(d) or not Core.canDraw(g, self.seat) then return false end
        local before = Core.rackSize(g, self.seat)
        d.move = Core.drawMove()
        d.slotChosen = true
        self:commit()
        local drew = Core.rackSize(g, self.seat) - before
        self.event = drew == 1 and _("You drew one.") or _("You drew two.")
        return true
    elseif id == "cancel" then
        Flow.clear(d)
        self.notice = nil
        return true
    elseif id == "skip" or id == "take" then
        if not self:isMyTurn() then return false end
        if Flow.answerOffer(g, d, id == "take") then
            self.notice = nil
            if Flow.pending(g, d) == Flow.READY then self:commit() end
        end
        return true
    elseif id == "brief" then
        self:go("brief") self:refresh("full")
        return false
    elseif id == "result" then
        self:go("result") self:refresh("full")
        return false
    elseif id == "showboard" then
        self:go("board") self:refresh("full")
        return false
    elseif id == "done" then
        self:go("menu") self:refresh("full")
        return false
    elseif id == "back" then
        self:go(BACK[self.mode] or "menu") self:refresh("full")
        return false
    end
    return false
end

-- What the page keys walk through on the board: tiles, bases and buttons that currently answer the question.
function TB:choices()
    local list = {}
    local g = self.game
    if not g then return list end
    if g.phase ~= Core.PLAYING then
        list[1] = { id = "result" }
        return list
    end
    if not self:isMyTurn() then return list end
    local st = self:state()
    local b = Core.terrainAt(g.terrain)
    local seen = {}
    if st.ask == Flow.TROOP then
        for pos, kind in ipairs(st.row) do
            if not seen[kind] and band(st.offer, lshift(1, kind)) ~= 0 then
                seen[kind] = true
                list[#list + 1] = { id = "tile", arg = pos }
            end
        end
        if st.picking then list[#list + 1] = { id = "cancel" }
        elseif Core.canDraw(g, self.seat) then list[#list + 1] = { id = "draw" } end
    elseif st.ask == Flow.SLOT then
        for slot = 0, b.slotCount - 1 do
            if band(st.cand, lshift(1, slot)) ~= 0 then list[#list + 1] = { id = "slot", arg = slot } end
        end
        list[#list + 1] = { id = "cancel" }
    elseif st.ask == Flow.EXHUME_KIND then
        for pos, kind in ipairs(st.row) do
            if not seen[kind] then
                seen[kind] = true
                list[#list + 1] = { id = "tile", arg = pos }
            end
        end
        list[#list + 1] = { id = "skip" }
        list[#list + 1] = { id = "cancel" }
    elseif st.ask == Flow.JUMBO_VICTIM or st.ask == Flow.RECALL_FROM or st.ask == Flow.SHOVE_FROM or st.ask == Flow.SHOVE_TO then
        for slot = 0, b.baseCount - 1 do
            if band(st.cand, lshift(1, slot)) ~= 0 then list[#list + 1] = { id = "slot", arg = slot } end
        end
        list[#list + 1] = { id = "skip" }
        list[#list + 1] = { id = "cancel" }
    elseif st.ask ~= Flow.READY then
        list[#list + 1] = { id = "take" }
        list[#list + 1] = { id = "skip" }
    end
    return list
end

function TB:onKeyNext()
    if self.mode == "howto" then return self:onAction("next") end
    if self.mode == "maps" and (self.map_pages or 1) > 1 then return self:onAction("mappage", 1) end
    if self.mode ~= "board" then return false end
    local list = self:choices()
    if #list == 0 then return false end
    self.cursor = ((self.cursor or 0) % #list) + 1
    return true
end

function TB:onKeyPrev()
    if self.mode == "howto" then return self:onAction("prev") end
    if self.mode == "maps" and (self.map_pages or 1) > 1 then return self:onAction("mappage", -1) end
    if self.mode ~= "board" then return false end
    local list = self:choices()
    local c = self.cursor and list[self.cursor]
    if not c then
        self.cursor = #list > 0 and 1 or nil
        return self.cursor ~= nil
    end
    self.cursor = nil
    return self:onAction(c.id, c.arg)
end

function TB:onBodyTap(lx, ly, w, h)
    local hits = self.hits or {}
    for i = #hits, 1, -1 do
        local hit = hits[i]
        if lx >= hit.x and lx < hit.x + hit.w and ly >= hit.y and ly < hit.y + hit.h then
            return self:onAction(hit.id, hit.arg)
        end
    end
    if self.mode == "board" and self.geo and self.body then
        local slot = Art.slotAt(self.geo, lx + self.body.x, ly + self.body.y)
        if slot then return self:onAction("slot", slot) end
    end
    return false
end

function TB:onBodySwipe(direction)
    if self.mode == "howto" then
        if direction == "west" then return self:onAction("next") end
        if direction == "east" then return self:onAction("prev") end
    elseif self.mode == "maps" and (self.map_pages or 1) > 1 then
        if direction == "west" then return self:onAction("mappage", 1) end
        if direction == "east" then return self:onAction("mappage", -1) end
    end
    return false
end

-- Drawing helpers ------------------------------------------------------------------------------

-- A button: registers its hit box in body-local coordinates. opts: inverted, disabled, sub, value, size.
function TB:button(bb, x, y, w, h, label, id, opts)
    opts = opts or {}
    local b = self.body
    local fill, ink, border = WHITE, BLACK, 4
    if opts.inverted then fill, ink = BLACK, WHITE end
    if opts.disabled then fill, ink, border = LIGHT, GRAY, 3 end
    Draw.box(bb, x, y, w, h, { fill = fill, border = border, border_color = opts.disabled and GRAY or BLACK, r = 16 })
    local size = opts.size or fs(h * 0.36)
    local cy = y + h / 2
    if opts.sub then cy = y + h * 0.40 end
    if opts.value then
        Draw.text(bb, label, x + 30, cy, { size = size, bold = true, valign = "middle", color = ink, maxw = w * 0.5 })
        Draw.text(bb, opts.value, x + w - 30, cy, { size = size, bold = true, valign = "middle", align = "right", color = ink, maxw = w * 0.5 })
    else
        Draw.text(bb, label, x + w / 2, cy, { size = size, bold = true, valign = "middle", align = "center", color = ink, maxw = w - 20 })
    end
    if opts.sub then
        Draw.text(bb, opts.sub, opts.value and (x + 30) or (x + w / 2), y + h * 0.74,
            { size = fs(h * 0.25), valign = "middle", align = opts.value and "left" or "center", color = ink, maxw = w - 60 })
    end
    if not opts.disabled and id then
        table.insert(self.hits, { x = x - b.x, y = y - b.y, w = w, h = h, id = id, arg = opts.arg })
    end
end

function TB:cursorFrame(bb, x, y, w, h)
    Draw.frame(bb, x - 8, y - 8, w + 16, h + 16, 5, BLACK, 16)
end

function TB:header(bb, x, y, w, text, right)
    Draw.text(bb, text, x + 24, y + 8, { size = fs(50), bold = true, maxw = w - 48 - (right and 160 or 0) })
    if right then Draw.text(bb, right, x + w - 24, y + 18, { size = fs(34), align = "right" }) end
    Draw.rect(bb, x + 24, y + 70, w - 48, 4, BLACK)
end

-- Menu -------------------------------------------------------------------------------------------

function TB:paintMenu(bb, x, y, w, h)
    local record = self.played == 0 and _("No battles yet") or string.format(_("%d played, %d won"), self.played, self.won)
    Draw.text(bb, record, x + w / 2, y + 18, { size = fs(40), align = "center" })
    Draw.rect(bb, x + 24, y + 74, w - 48, 4, BLACK)

    local rows = self:hasSave() and 3 or 2
    local bh, gap = 128, 18
    local listH = rows * bh + (rows - 1) * gap
    local listY = y + h - listH - 28
    local t = Core.terrainAt(self.options.terrain)
    local preview = self:hasSave() and self.game or Core.newGame(1, self.options.terrain, 0, self.options.specialBases)
    local areaTop = y + 96
    local capH = 48
    Art.miniBoard(bb, x + 120, areaTop, w - 240, listY - areaTop - capH - 22, t, preview, 0)
    Draw.text(bb, string.format(_("%s: %d to win, %d on the board"), terrainName(self.options.terrain), t.medalsObjective, Core.medalsOnBoard(t)),
        x + w / 2, listY - capH - 8, { size = fs(36), align = "center", maxw = w - 60 })

    local by = listY
    if self:hasSave() then
        local g = self.game
        local detail = string.format(_("%s, medals %d-%d"), terrainName(g.terrain), g.medals[self.seat + 1], g.medals[2 - self.seat])
        self:button(bb, x + 24, by, w - 48, bh, _("Continue"), "continue", { inverted = true, sub = detail })
        by = by + bh + gap
    end
    self:button(bb, x + 24, by, w - 48, bh, _("Play"), "play", { inverted = not self:hasSave() })
    by = by + bh + gap
    self:button(bb, x + 24, by, w - 48, bh, _("How to play"), "howto")
end

-- Setup ------------------------------------------------------------------------------------------

function TB:paintSetup(bb, x, y, w, h)
    self:header(bb, x, y, w, _("New game"))
    local o = self.options
    local t = Core.terrainAt(o.terrain)
    local rowH, gap = 118, 12
    local ry = y + 96
    self:button(bb, x + 24, ry, w - 48, rowH, _("Map"), "row_map", { value = terrainName(o.terrain) .. "  >" })
    ry = ry + rowH + gap
    self:button(bb, x + 24, ry, w - 48, rowH, _("Opponent"), "row_skill", { value = SKILL_NAMES[o.skill], sub = SKILL_BLURBS[o.skill] })
    ry = ry + rowH + gap
    self:button(bb, x + 24, ry, w - 48, rowH, _("You move"), "row_side", { value = o.side == 0 and _("First") or _("Second"),
        sub = o.side == 0 and _("You rack 3 troops") or _("You rack 4 troops") })
    ry = ry + rowH + gap
    self:button(bb, x + 24, ry, w - 48, rowH, _("Special bases"), "row_bases", { value = o.specialBases and _("On") or _("Off"),
        sub = o.specialBases and _("Badged bases have effects") or _("Every base is an ordinary one") })
    ry = ry + rowH + gap

    local startH = 136
    local startY = y + h - startH - 28
    self:button(bb, x + 24, startY, w - 48, startH, _("Start"), "start", { inverted = true, size = fs(52) })
    local capH = 46
    local boardH = startY - ry - capH - 24
    if boardH > 120 then
        Art.miniBoard(bb, x + 140, ry, w - 280, boardH, t, nil, 0)
        Draw.text(bb, string.format(_("%d medals to win, %d on the board"), t.medalsObjective, Core.medalsOnBoard(t)),
            x + w / 2, startY - capH - 10, { size = fs(36), align = "center" })
    end
end

-- Maps -------------------------------------------------------------------------------------------

function TB:paintMaps(bb, x, y, w, h)
    local cardH, gap = 132, 8
    local total = Core.PLAYABLE_TERRAIN_COUNT
    local avail = h - 96 - 24
    local perPage = max(1, floor((avail + gap) / (cardH + gap)))
    if perPage < total then
        avail = h - 96 - 24 - 100
        perPage = max(1, floor((avail + gap) / (cardH + gap)))
    end
    local pages = math.ceil(total / perPage)
    self.map_pages = pages
    if self.mapPage > pages then self.mapPage = pages end
    self:header(bb, x, y, w, _("Maps"), pages > 1 and string.format("%d/%d", self.mapPage, pages) or nil)
    local first = (self.mapPage - 1) * perPage
    for i = 0, perPage - 1 do
        local n = first + i + 1
        if n > total then break end
        local index = Core.playableTerrainAt(n)
        local t = Core.terrainAt(index)
        local cy = y + 96 + i * (cardH + gap)
        -- Which kinds of special base the map carries, counted.
        local counts, order = {}, {}
        for base = 0, t.baseCount - 1 do
            local sp = t.special[base]
            if sp ~= 0 then
                if not counts[sp] then counts[sp] = 0 order[#order + 1] = sp end
                counts[sp] = counts[sp] + 1
            end
        end
        local sp_text = #order == 0 and _("No special bases")
        if not sp_text then
            local parts = {}
            for _i, sp in ipairs(order) do parts[#parts + 1] = SPECIAL_NAMES[sp] .. " x" .. counts[sp] end
            sp_text = table.concat(parts, ", ")
        end
        self:button(bb, x + 24, cy, w - 48, cardH, "", "pickmap", { arg = index })
        Draw.text(bb, terrainName(index), x + 50, cy + 8, { size = fs(42), bold = true, maxw = w - 340 })
        Draw.text(bb, string.format(_("%d bases, win at %d of %d medals"), t.baseCount, t.medalsObjective, Core.medalsOnBoard(t)),
            x + 50, cy + 62, { size = fs(28), maxw = w - 340 })
        Draw.text(bb, sp_text, x + 50, cy + 94, { size = fs(28), maxw = w - 340 })
        Art.miniBoard(bb, x + w - 24 - 220, cy + 8, 200, cardH - 16, t, nil, 0)
    end
    if pages > 1 then
        local by = y + h - 92
        self:button(bb, x + 24, by, 240, 80, _("Previous"), "mappage", { arg = -1, size = fs(36) })
        self:button(bb, x + w - 24 - 240, by, 240, 80, _("Next"), "mappage", { arg = 1, size = fs(36) })
    end
end

-- How to play ----------------------------------------------------------------------------------------

function TB:paintHowto(bb, x, y, w, h)
    local page = Howto.pages[self.howtoPage]
    self:header(bb, x, y, w, page.title, string.format("%d/%d", self.howtoPage, Howto.pageCount))
    local btnH = 110
    local btnY = y + h - btnH - 24
    local half = floor((w - 48 - 18) / 2)
    self:button(bb, x + 24, btnY, half, btnH, self.howtoPage == 1 and _("Back") or _("Previous"), "prev")
    self:button(bb, x + 24 + half + 18, btnY, half, btnH, self.howtoPage == Howto.pageCount and _("Done") or _("Next"), "next", { inverted = true })
    -- The caption is measured and the picture gets what is left, so it can never overlap the buttons.
    local capSize = fs(36)
    local capH = 0
    for _i, p in ipairs(Howto.pages) do
        if p.caption ~= "" then capH = max(capH, Draw.paraHeight(p.caption, w - 80, { size = capSize, align = "center" })) end
    end
    local capY = btnY - capH - 20
    local picTop = y + 96
    local picH = capY - picTop - 10
    if page.troops then
        Art.troopReference(bb, x + 40, picTop + 8, w - 80, picH - 16, 1, Howto.TROOP_BLURBS)
    else
        local node = max(60, min(floor(picH / 7.5), 124))
        Art.drawScene(bb, x + 40, picTop, w - 80, picH, page, node, Howto)
        Draw.para(bb, page.caption, x + 40, capY, w - 80, { size = capSize, align = "center" })
    end
end

-- Brief (the ? card) --------------------------------------------------------------------------------

function TB:paintBrief(bb, x, y, w, h)
    local g = self.game
    local t = Core.terrainAt(g.terrain)
    self:header(bb, x, y, w, terrainName(g.terrain), string.format(_("%d to win"), t.medalsObjective))
    local btnH = 104
    self:button(bb, x + 24, y + h - btnH - 20, w - 48, btnH, _("Back to the game"), "back", { inverted = true })
    local cy = y + 96
    if g.specialBases ~= 1 then
        cy = cy + Draw.para(bb, _("Special bases are switched off for this game. Every base is an ordinary one."), x + 30, cy, w - 60, { size = fs(34) }) + 24
    else
        local counts, order = {}, {}
        for base = 0, t.baseCount - 1 do
            local sp = t.special[base]
            if sp ~= 0 then
                if not counts[sp] then counts[sp] = 0 order[#order + 1] = sp end
                counts[sp] = counts[sp] + 1
            end
        end
        -- Gated H.Q. count too.
        for slot = t.baseCount, t.slotCount - 1 do
            if t.gate[slot] ~= 0 then
                if not counts.hqgate then counts.hqgate = 0 end
                counts.hqgate = counts.hqgate + 1
            end
        end
        if #order == 0 then
            Draw.text(bb, _("This map has no special bases."), x + 30, cy + 10, { size = fs(34) })
            cy = cy + 76
        end
        local rowH = 82
        for _i, sp in ipairs(order) do
            local cx = x + 24 + 34
            Draw.disc(bb, cx, cy + rowH / 2, 28, BLACK)
            Art.glyph(bb, cx, cy + rowH / 2, 30, sp, true)
            Draw.text(bb, string.format("%d x %s", counts[sp], Howto.SPECIAL_BLURBS[sp]), x + 24 + 90, cy + rowH / 2,
                { size = fs(32), valign = "middle", maxw = w - 150 })
            cy = cy + rowH
        end
        if counts.hqgate then
            Draw.text(bb, string.format(_("%d x H.Q. that takes only the printed values"), counts.hqgate), x + 54, cy + 30, { size = fs(30), maxw = w - 90 })
            cy = cy + 70
        end
        if t.hqCount > 2 then
            local mine = 0
            for i = 0, t.hqCount - 1 do if t.hqSeat[i] == 0 then mine = mine + 1 end end
            Draw.text(bb, string.format(_("The player who moves first has %d H.Q. against %d."), mine, t.hqCount - mine), x + 54, cy + 14,
                { size = fs(30), maxw = w - 90 })
            cy = cy + 64
        end
    end
    Draw.rect(bb, x + 24, cy + 6, w - 48, 4, BLACK)
    cy = cy + 24
    local room = (y + h - btnH - 40) - cy
    Art.troopReference(bb, x + 36, cy, w - 72, room, 2, Howto.TROOP_BLURBS)
end

-- Result ----------------------------------------------------------------------------------------------

function TB:paintResult(bb, x, y, w, h)
    local g = self.game
    local won = g.winner == self.seat
    self:header(bb, x, y, w, won and _("You win") or _("You lose"))
    local how = ""
    if g.ending == Core.END_HQ then how = won and _("You took their H.Q.") or _("They took your H.Q.")
    elseif g.ending == Core.END_MEDALS then how = won and _("You reached the medals") or _("They reached the medals")
    elseif g.ending == Core.END_STUCK then how = _("Nobody could move. Medals decided it.") end
    Draw.text(bb, how, x + w / 2, y + 120, { size = fs(38), align = "center", maxw = w - 60 })
    Draw.text(bb, string.format(_("Medals %d - %d"), g.medals[self.seat + 1], g.medals[2 - self.seat]), x + w / 2, y + 200,
        { size = fs(96), bold = true, align = "center" })
    local bh, gap = 124, 16
    local by = y + h - 3 * bh - 2 * gap - 28
    Art.miniBoard(bb, x + 140, y + 330, w - 280, by - y - 330 - 20, Core.terrainAt(g.terrain), g, 0)
    self:button(bb, x + 24, by, w - 48, bh, _("Play again"), "again", { inverted = true })
    self:button(bb, x + 24, by + bh + gap, w - 48, bh, _("Show the board"), "showboard")
    self:button(bb, x + 24, by + 2 * (bh + gap), w - 48, bh, _("Done"), "done")
end

-- Board -------------------------------------------------------------------------------------------------

function TB:paintBoard(bb, x, y, w, h)
    local g, d = self.game, self.draft
    local st = self:state()
    local b = Core.terrainAt(g.terrain)
    local seat = self.seat
    local m = 16
    local over = g.phase ~= Core.PLAYING

    -- Layout, top to bottom.
    local headerH, promptH = 110, 100
    local tileW = floor((w - 2 * m) / 8)
    local tileH = floor(tileW * 1.2)
    local rackBlock = 40 + tileH + 36
    local actionH = 104
    local boardH = h - headerH - promptH - rackBlock - actionH - 5 * 10
    local boardY = y + headerH + promptH + 10
    local rackY = boardY + boardH + 10
    local actionY = y + h - actionH - 8

    -- Header: counts for both sides on the left, the medal tally on the right.
    local me, them = seat, 1 - seat
    local function line(label, s, yy)
        local out = Core.discardSize(st.shown, s)
        Draw.text(bb, label, x + m, yy, { size = fs(36), bold = true })
        Draw.text(bb, string.format(_("hand %d   to draw %d   out %d"), Core.rackSize(st.shown, s),
            Core.reserveRemaining(st.shown, s), out), x + m + 112, yy, { size = fs(36) })
    end
    line(_("Them"), them, y + 8)
    line(_("You"), me, y + 58)
    local medalsText = string.format("%d - %d", st.shown.medals[me + 1], st.shown.medals[them + 1])
    local medalWin = over and g.ending == Core.END_MEDALS
    local tw = Draw.textSize(medalsText, { size = fs(64), bold = true })
    local plateW = max(200, tw + 40)
    local plateX = x + w - m - plateW
    if medalWin then Draw.box(bb, plateX, y + 2, plateW, 76, { fill = BLACK, r = 12 }) end
    Draw.text(bb, medalsText, plateX + plateW / 2, y + 40, { size = fs(64), bold = true, align = "center", valign = "middle",
        color = medalWin and WHITE or BLACK })
    Draw.text(bb, string.format(_("first to %d"), b.medalsObjective), plateX + plateW / 2, y + 74, { size = fs(28), align = "center" })
    Draw.rect(bb, x + m, y + headerH - 4, w - 2 * m, 3, BLACK)

    -- Prompt: the question, and the last thing that happened (or why a tap did not work).
    Draw.text(bb, self:promptText(), x + w / 2, y + headerH + 4, { size = fs(46), bold = true, align = "center", maxw = w - 2 * m })
    local second = self.notice or self.event or ""
    if second ~= "" then
        Draw.text(bb, second, x + w / 2, y + headerH + 58, { size = fs(32), align = "center", maxw = w - 2 * m })
    end

    -- The board.
    local geo = Art.boardGeometry(b, x + m, boardY, w - 2 * m, boardH, seat)
    self.geo = geo
    local cursorChoice = self.cursor and self:choices()[self.cursor]
    local lastTaken = (over and g.ending == Core.END_HQ and g.placementCount > 0) and g.placeSlot[g.placementCount] or nil
    Art.drawBoard(bb, geo, st.shown, st.cand, seat, cursorChoice and cursorChoice.id == "slot" and cursorChoice.arg or nil, lastTaken)

    -- The rack: your hand, or your discard while a grave is asking.
    local caption = st.raising and _("Your discard: tap one to take it back") or _("Your hand")
    Draw.text(bb, caption, x + m, rackY + 2, { size = fs(30) })
    local ty = rackY + 40
    local pending_kind = nil
    if st.picking and d.move.steps[d.step + 1] then pending_kind = d.move.steps[d.step + 1].kind end
    local picking_troop = st.ask ~= Flow.TROOP and pending_kind
    local left = x + floor((w - tileW * 8) / 2)
    for pos = 1, 8 do
        local tx = left + (pos - 1) * tileW
        local ix, iy, iw, ih = tx + 4, ty + 3, tileW - 8, tileH - 6
        local kind = st.row[pos]
        if not kind then
            Draw.frame(bb, ix, iy, iw, ih, 3, GRAY, 12)
        else
            local live = st.raising or band(st.offer, lshift(1, kind)) ~= 0
            local frozen = (not st.raising) and g.frozenKind[seat + 1] == kind
            local chosen = picking_troop == kind
            local ground = frozen and GRAY or (live and LIGHT or WHITE)
            if not st.mine and not over then ground = WHITE end
            Art.cardFace(bb, ix, iy, iw, ih, kind, ground, chosen and 7 or 3)
            Draw.text(bb, frozen and _("pinned") or Core.TROOP_NAMES[kind], tx + tileW / 2, ty + tileH + 2,
                { size = fs(26), align = "center", maxw = tileW - 2, color = (live or frozen) and BLACK or Draw.DARK })
            if cursorChoice and cursorChoice.id == "tile" and cursorChoice.arg == pos then self:cursorFrame(bb, ix, iy, iw, ih) end
        end
        table.insert(self.hits, { x = tx - self.body.x, y = ty - self.body.y, w = tileW, h = tileH, id = "tile", arg = pos })
    end

    -- Action bar: one main control, and the ? card.
    local helpW = 120
    local mainW = w - 2 * m - helpW - 14
    local cur = cursorChoice and cursorChoice.id
    local function act(label, id, px, pw, opts)
        opts = opts or {}
        self:button(bb, px, actionY, pw, actionH, label, id, opts)
        if cur == id then self:cursorFrame(bb, px, actionY, pw, actionH) end
    end
    if over then
        act(_("How it ended"), "result", x + m, mainW, { inverted = true })
    elseif not st.mine then
        act(_("Wait"), "wait", x + m, mainW, { disabled = true })
    elseif st.ask == Flow.TROOP and not st.picking then
        act(_("Draw 2"), "draw", x + m, mainW, { disabled = not Core.canDraw(g, seat) })
    elseif st.ask == Flow.TROOP or st.ask == Flow.SLOT then
        act(_("Cancel"), "cancel", x + m, mainW)
    else
        local half = floor((mainW - 14) / 2)
        local targeted = st.ask == Flow.JUMBO_VICTIM or st.ask == Flow.RECALL_FROM or st.ask == Flow.SHOVE_FROM
            or st.ask == Flow.SHOVE_TO or st.ask == Flow.EXHUME_KIND
        act(_("Skip"), "skip", x + m, half)
        if targeted then act(_("Back"), "cancel", x + m + half + 14, half)
        else act(_("Take"), "take", x + m + half + 14, half, { inverted = true }) end
    end
    self:button(bb, x + w - m - helpW, actionY, helpW, actionH, "?", "brief", { size = fs(64) })
end

-- Entry point ---------------------------------------------------------------------------------------------

function TB:paintBody(bb, x, y, w, h)
    self.hits = {}
    self.body = { x = x, y = y, w = w, h = h }
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    local mode = self.mode
    if mode == "board" and not self.game then mode = "menu" end
    if (mode == "brief" or mode == "result") and not self.game then mode = "menu" end
    if mode == "menu" then self:paintMenu(bb, x, y, w, h)
    elseif mode == "setup" then self:paintSetup(bb, x, y, w, h)
    elseif mode == "maps" then self:paintMaps(bb, x, y, w, h)
    elseif mode == "howto" then self:paintHowto(bb, x, y, w, h)
    elseif mode == "brief" then self:paintBrief(bb, x, y, w, h)
    elseif mode == "result" then self:paintResult(bb, x, y, w, h)
    else self:paintBoard(bb, x, y, w, h) end
end

return TB
