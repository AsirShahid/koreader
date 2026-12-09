-- UI test for Toy Battle in headless KOReader.
--   KO_DISPLAY=:111 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/toybattle_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local UIManager = require("ui/uimanager")
local Store = require("shelf/lib/store")
local Core = require("shelf/items/toybattle/core")
local Flow = require("shelf/items/toybattle/flow")
local Howto = require("shelf/items/toybattle/howto")
local bit = require("bit")
local band, lshift = bit.band, bit.lshift

Store.clear("toybattle")
math.randomseed(7)
local S

local function repaint() UIManager:forceRePaint() end

local function hit(id, arg)
    for _i, h in ipairs(S.hits) do
        if h.id == id and (arg == nil or h.arg == arg) then return h end
    end
end

local function press(id, arg)
    repaint()
    local h = hit(id, arg)
    if not h then
        H.check("control '" .. id .. "' is on screen", false, tostring(arg))
        return false
    end
    H.tapBody(h.x + h.w / 2, h.y + h.h / 2)
    repaint()
    return true
end

local function tapSlot(slot)
    repaint()
    H.tap(S.geo.px[slot], S.geo.py[slot])
    repaint()
end

local function place(g, seat, base, kind)
    g.placementCount = g.placementCount + 1
    g.placeSlot[g.placementCount] = base
    g.placeTile[g.placementCount] = seat * 8 + kind
end

-- A crafted position on `terrain`, empty racks and board, you (seat 0) to move.
local function crafted(terrain)
    local g = Core.newGame(1, terrain, 0, true)
    for k = 0, 7 do Core.setRack(g, 0, k, 0) Core.setRack(g, 1, k, 0) end
    g.placementCount, g.placeSlot, g.placeTile = 0, {}, {}
    g.reserveTaken = { 0, 0 }
    return g
end

local function show(g)
    S.game = g
    S.seat = 0
    S.draft = Flow.newDraft()
    S.notice, S.event = nil, nil
    S.thinking = false
    S:go("board")
    S:refresh("full")
    repaint()
end

-- One random answer to whatever the board is asking. Returns false when it is not your move.
local function moveRandomly()
    local g = S.game
    if g.phase ~= Core.PLAYING or not S:isMyTurn() then return false end
    repaint()
    local st = S:state()
    local ask = st.ask
    if ask == Flow.TROOP then
        local tiles = {}
        for pos, kind in ipairs(st.row) do
            if band(st.offer, lshift(1, kind)) ~= 0 then tiles[#tiles + 1] = pos end
        end
        if not st.picking and Core.canDraw(g, S.seat) and (#tiles == 0 or math.random() < 0.2) then return press("draw") end
        if #tiles == 0 then return false end
        return press("tile", tiles[math.random(#tiles)])
    elseif ask == Flow.SLOT or ask == Flow.JUMBO_VICTIM or ask == Flow.RECALL_FROM or ask == Flow.SHOVE_FROM or ask == Flow.SHOVE_TO then
        local slots = {}
        for s = 0, 35 do if band(st.cand, lshift(1, s)) ~= 0 then slots[#slots + 1] = s end end
        if ask ~= Flow.SLOT and math.random() < 0.3 then return press("skip") end
        if #slots == 0 then return press("cancel") end
        tapSlot(slots[math.random(#slots)])
        return true
    elseif ask == Flow.EXHUME_KIND then
        if #st.row == 0 then return press("skip") end
        return press("tile", math.random(#st.row))
    else
        return press(math.random() < 0.5 and "take" or "skip")
    end
end

local played_moves, mid_shot, end_shot = 0, false, false
local saved_count
local function playRound()
    local g = S.game
    if g.phase ~= Core.PLAYING then return end
    local n = 0
    while S:isMyTurn() and g.phase == Core.PLAYING and n < 14 do
        if not moveRandomly() then break end
        n = n + 1
        played_moves = played_moves + 1
    end
    if not mid_shot and g.placementCount >= 8 then
        mid_shot = true
        H.shot("tb-04-midgame")
    end
    if g.phase == Core.PLAYING then return "wait" end
end

local steps = {
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local found
        for _i, d in ipairs(shelf:items("games")) do if d.id == "toybattle" then found = d end end
        H.check("Toy Battle is listed under Games", found ~= nil)
    end },
    { 1, function()
        S = H.open("toybattle")
        H.check("screen opened", S and S.item_id == "toybattle")
        H.check("starts on the menu without a save", S.mode == "menu" and not S:hasSave())
        repaint()
        H.check("menu offers Play and How to play but not Continue", hit("play") and hit("howto") and not hit("continue"))
        H.shot("tb-00-menu")
    end },
    { 0.5, function()
        press("play")
        H.check("Play opens the setup", S.mode == "setup")
        H.shot("tb-01-setup")
        H.check("default opponent is General", S.options.skill == 2)
        press("row_skill")
        H.check("tapping the opponent row cycles it (General to Recruit)", S.options.skill == 0)
        press("row_skill")
        press("row_skill")
        H.check("it cycles through all three rungs", S.options.skill == 2)
        press("row_side")
        H.check("You move: second", S.options.side == 1)
        press("row_side")
        H.check("You move: first again", S.options.side == 0)
        press("row_bases")
        H.check("special bases switch off", S.options.specialBases == false)
        press("row_bases")
        H.check("and back on", S.options.specialBases == true)
    end },
    { 0.5, function()
        press("row_map")
        H.check("the Map row opens the map list", S.mode == "maps")
        repaint()
        H.shot("tb-02-maps")
        -- Every playable map must be reachable on some page, and PROVING GROUND must not be offered.
        local seen = {}
        for _page = 1, 6 do
            repaint()
            for _i, h in ipairs(S.hits) do if h.id == "pickmap" then seen[h.arg] = true end end
            if (S.map_pages or 1) <= 1 then break end
            press("mappage", 1)
        end
        local count = 0
        for index = 0, 9 do if seen[index] then count = count + 1 end end
        H.check("all nine playable maps are on the list", count == 9, count)
        H.check("the test-only PROVING GROUND is not offered", not seen[1])
        press("pickmap", 0)
        H.check("picking a map returns to setup with it chosen", S.mode == "setup" and S.options.terrain == 0)
        -- Computer opponent for the long game: Recruit is quick.
        S.options.skill = 0
    end },
    { 0.5, function()
        press("start")
        H.check("Start opens the board", S.mode == "board" and S.game ~= nil)
        H.check("you move first with three troops", S.seat == 0 and S.game.turn == 0 and Core.rackSize(S.game, 0) == 3)
        H.check("the other seat has four", Core.rackSize(S.game, 1) == 4)
        H.check("special bases are on in this game", S.game.specialBases == 1)
        repaint()
        H.shot("tb-03-start")
    end },
    -- A full game through taps (random answers), against Recruit.
    { 0.6, playRound }, { 0.6, playRound }, { 0.6, playRound }, { 0.6, playRound }, { 0.6, playRound },
    { 0.6, playRound }, { 0.6, playRound }, { 0.6, playRound }, { 0.6, playRound }, { 0.6, playRound },
    { 0.6, function()
        local g = S.game
        H.check("the game against the computer reached an end", g.phase == Core.GAME_OVER, "moves " .. played_moves)
        H.check("the finish was recorded once", S.played == 1 and S.recorded == true, S.played)
        H.check("the finished game is not offered as a save", not S:hasSave())
        local won = g.winner == S.seat
        H.check("the win is counted when you won", (S.won == 1) == won)
        repaint()
        H.shot("tb-05-ended")
        press("result")
        H.check("How it ended opens the result", S.mode == "result")
        H.shot("tb-06-result")
        press("showboard")
        H.check("Show the board returns to the finished board", S.mode == "board" and S.game.phase == Core.GAME_OVER)
        S:go("menu")
        repaint()
        H.check("the record line counts the battle", S.played == 1)
        H.shot("tb-07-menu-after")
    end },
    -- Crafted positions: the question flow for each effect.
    { 0.5, function()
        -- Cap'n chain on Castle Field: Cap'n, a base, Take, a Roxy, a base.
        local g = crafted(0)
        Core.setRack(g, 0, Core.CAPN, 1)
        Core.setRack(g, 0, Core.ROXY, 1)
        Core.setRack(g, 0, Core.SKULLY, 1)
        show(g)
        H.shot("tb-10-capn-start")
    end },
    { 0.3, function()
        local g = S.game
        local pos
        local st = S:state()
        for p, kind in ipairs(st.row) do if kind == Core.CAPN then pos = p end end
        press("tile", pos)
        H.check("Cap'n chosen: the board asks for a base", Flow.pending(g, S.draft) == Flow.SLOT)
        repaint()
        H.shot("tb-11-capn-slot")
        tapSlot(9)
        H.check("after the base, it offers a second troop", Flow.pending(g, S.draft) == Flow.CHAIN_OFFER, Flow.pending(g, S.draft))
        repaint()
        H.shot("tb-12-capn-offer")
        press("take")
        H.check("taking it asks for another troop", Flow.pending(g, S.draft) == Flow.TROOP and #S.draft.move.steps == 1)
        st = S:state()
        for p, kind in ipairs(st.row) do if kind == Core.ROXY then pos = p end end
        press("tile", pos)
        tapSlot(8)
        H.check("two troops landed in one turn", Core.occupantSeat(g, 9) == 0 and Core.occupantSeat(g, 8) == 0, g.placementCount)
        H.check("and the turn passed", g.turn == 1 or S.thinking)
        S.token = S.token + 1 S.thinking = false
    end },
    { 0.4, function()
        -- Refusal text and Jumbo's victim.
        local g = crafted(0)
        Core.setRack(g, 0, Core.JUMBO, 1)
        Core.setRack(g, 0, Core.SKULLY, 1)
        place(g, 1, 8, Core.SKULLY)   -- an enemy troop on base 8, next to base 9 (beside your H.Q.)
        place(g, 1, 4, Core.ROXY)
        g.reserveTaken = { 0, 0 }
        show(g)
        local st = S:state()
        local pos
        for p, kind in ipairs(st.row) do if kind == Core.JUMBO then pos = p end end
        press("tile", pos)
        tapSlot(3)   -- far from your H.Q.: refused, with a reason
        H.check("a refused base says why", S.notice ~= nil and S.notice ~= "", tostring(S.notice))
        H.check("and nothing was placed", #S.draft.move.steps == 1 and not S.draft.slotChosen)
        repaint()
        H.shot("tb-13-refusal")
        tapSlot(9)
        H.check("Jumbo next to an enemy asks who to remove", Flow.pending(g, S.draft) == Flow.JUMBO_VICTIM, Flow.pending(g, S.draft))
        repaint()
        H.shot("tb-14-jumbo")
        tapSlot(8)
        H.check("tapping the victim removes it", Core.occupantSeat(g, 8) == 255 and Core.discardCount(g, 1, Core.SKULLY) == 1)
        S.token = S.token + 1 S.thinking = false
    end },
    { 0.4, function()
        -- Cursed Cemetery: raise a troop from the discard.
        local g = crafted(4)
        Core.setRack(g, 0, Core.ROXY, 1)
        g.discarded[0 * 8 + Core.JUMBO + 1] = 1
        g.discarded[0 * 8 + Core.STAR + 1] = 1
        -- A line of Roxys from the H.Q. to the grave on base 3 (route 15-0-3).
        place(g, 0, 0, Core.ROXY)
        g.reserveTaken = { 0, 0 }
        show(g)
        local st = S:state()
        press("tile", 1)
        tapSlot(3)
        H.check("a grave asks which discarded troop to raise", Flow.pending(g, S.draft) == Flow.EXHUME_KIND, Flow.pending(g, S.draft))
        repaint()
        H.shot("tb-15-grave")
        -- The rack row now shows the discard: tap the Star.
        st = S:state()
        local pos
        for p, kind in ipairs(st.row) do if kind == Core.STAR then pos = p end end
        H.check("the rack row shows the discard while asking", #st.row == 2 and pos ~= nil)
        press("tile", pos)
        H.check("the raised troop is back on the rack", Core.rackCount(g, 0, Core.STAR) == 1 and Core.discardCount(g, 0, Core.STAR) == 0)
        S.token = S.token + 1 S.thinking = false
    end },
    { 0.4, function()
        -- Battlefield: a pinned troop is shown and refused with a reason.
        local g = crafted(5)
        Core.setRack(g, 0, Core.STAR, 1)
        Core.setRack(g, 0, Core.ROXY, 1)
        g.frozenKind[1] = Core.STAR
        show(g)
        local st = S:state()
        local pos
        for p, kind in ipairs(st.row) do if kind == Core.STAR then pos = p end end
        H.check("a pinned troop is not offered", band(st.offer, lshift(1, Core.STAR)) == 0 and band(st.offer, lshift(1, Core.ROXY)) ~= 0)
        press("tile", pos)
        H.check("tapping a pinned troop says it is pinned", S.notice == Howto.REFUSALS.pinned, tostring(S.notice))
        repaint()
        H.shot("tb-16-pinned")
    end },
    { 0.4, function()
        -- The gated map and the crowded map, for the gate tabs and badges.
        show(crafted(7))
        repaint()
        H.shot("tb-17-tropical-pool")
        show(crafted(8))
        repaint()
        H.shot("tb-18-station-metal-x")
        show(crafted(9))
        repaint()
        H.shot("tb-19-la-croisette")
        S.token = S.token + 1
    end },
    -- Playing second: the board is turned round and the computer opens.
    { 0.4, function()
        S.options.skill = 2
        S.options.side = 1
        S.options.terrain = 6
        S:go("setup")
        press("start")
        H.check("playing second: the computer holds seat 0", S.seat == 1 and S.game.turn == 0)
        H.check("the computer is thinking at first", S.thinking == true)
    end },
    { 0.6, function()
        if S.game.turn == 0 then return "wait" end
        H.check("the computer made its opening move", S.game.placementCount >= 1 or Core.rackSize(S.game, 0) > 3)
        H.check("then it is your turn (four troops, fewer if an XB-42 shot one)", S.game.turn == 1 and Core.rackSize(S.game, 1) <= 4)
        repaint()
        H.shot("tb-20-second-seat")
        -- Your H.Q. is at the bottom for seat 1 (the board is turned round).
        local b = Core.terrainAt(6)
        local mine = {}
        for i = 0, b.hqCount - 1 do if b.hqSeat[i] == 1 then mine[#mine + 1] = b.baseCount + i end end
        local lowest = true
        for _i, slot in ipairs(mine) do
            for other = 0, b.slotCount - 1 do
                if S.geo.py[slot] < S.geo.py[other] - 200 then lowest = false end
            end
        end
        H.check("your H.Q. sits in the lower half", S.geo.py[mine[1]] > S.geo.by + S.geo.bh / 2)
        -- One move through taps.
        moveRandomly()
        moveRandomly()
        moveRandomly()
    end },
    { 0.8, function()
        if S.thinking then return "wait" end
        -- Leave mid-game: the game must be saved and resumable.
        local n = S.game.placementCount
        saved_count = n
        S:go("menu")
        repaint()
        H.check("the menu offers Continue for a game in progress", hit("continue") ~= nil)
        H.shot("tb-30-menu-continue")
        S:close()
    end },
    { 0.6, function()
        local saved = Store.load("toybattle")
        H.check("state saved on close", saved ~= nil and saved.game ~= nil and saved.options ~= nil and saved.played ~= nil)
        H.check("the saved game is the unfinished one", saved.game.placementCount == saved_count and saved.seat == 1)
        S = H.open("toybattle")
        H.check("reopened on the menu with Continue", S.mode == "menu" and S:hasSave())
        H.check("record survives", S.played >= 1)
        H.check("the position survives exactly", S.game.placementCount == saved_count)
        H.check("and it is still a well-formed game", Core.isWellFormed(S.game))
        repaint()
        press("continue")
        H.check("Continue opens the board", S.mode == "board" and S.seat == 1)
        repaint()
        H.shot("tb-31-resumed")
    end },
    { 0.8, function()
        if S.thinking then return "wait" end
        -- Menu, rules text and how-to deck.
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("tb-40-hamburger-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("tb-41-rules-text")
        H.closeDialogs()
        S:go("menu")
        press("howto")
        H.check("How to play opens the deck", S.mode == "howto" and S.howtoPage == 1)
        repaint()
        H.shot("tb-42-howto-1")
        press("next")
        press("next")
        press("next")
        press("next")
        H.check("Next steps through the pages", S.howtoPage == 5)
        repaint()
        H.shot("tb-43-howto-5")
        press("next")
        press("next")
        H.check("page 7 is the troops page", S.howtoPage == 7 and Howto.pages[7].troops)
        repaint()
        H.shot("tb-44-howto-7")
        press("next")
        repaint()
        H.shot("tb-45-howto-8")
        press("next")
        H.check("Done on the last page returns to the menu", S.mode == "menu")
    end },
    { 0.5, function()
        -- The "?" card on a board with several special kinds (La Croisette) and on one with none.
        S.options.terrain = 9
        S.options.side = 0
        S.options.skill = 0
        S:go("setup")
        press("start")
        S.token = S.token + 1
        press("brief")
        H.check("? opens the briefing", S.mode == "brief")
        repaint()
        H.shot("tb-46-brief-croisette")
        press("back")
        H.check("Back to the game returns to the board", S.mode == "board")
        S.options.terrain = 6
        S:newGame()
        press("brief")
        repaint()
        H.shot("tb-47-brief-caribbean")
        press("back")
        -- Page keys walk the choices and confirm.
        H.key("LPgFwd")
        H.check("the forward page key puts a marker on a choice", S.cursor == 1)
        repaint()
        H.shot("tb-48-cursor")
        local before = #S.draft.move.steps
        H.key("LPgBack")
        repaint()
        H.check("the back page key confirms it", #S.draft.move.steps > before or S.game.turn ~= S.seat)
        S.token = S.token + 1 S.thinking = false
        -- Close from the board goes to the menu first, then leaves.
        S:close()
        H.check("Back on the board goes to the menu", S.mode == "menu")
        -- Leave while the computer is about to move (playing second): the game resumes with its move.
        S.options.side = 1
        S.options.skill = 2
        S.options.terrain = 0
        S:go("setup")
        press("start")
        H.check("the computer is on the move at the start", S.game.turn == 0)
        S:close()
        S:close()
    end },
    { 0.6, function()
        local saved = Store.load("toybattle")
        H.check("a game left on the computer's turn is saved", saved and saved.game and saved.game.turn == 0 and saved.seat == 1)
        S = H.open("toybattle")
        press("continue")
        H.check("resuming on the computer's turn sets it thinking", S.thinking == true)
    end },
    { 0.6, function()
        if S.game.turn == 0 then return "wait" end
        H.check("the computer plays its move after the resume", S.game.turn == 1 and S.game.placementCount + Core.discardSize(S.game, 0) + Core.rackSize(S.game, 0) > 3)
        repaint()
        H.shot("tb-32-resumed-computer-moved")
        S:close()
        S:close()
    end },
}

H.run(steps)
