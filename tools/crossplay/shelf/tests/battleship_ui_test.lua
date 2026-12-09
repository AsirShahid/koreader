-- UI test for Battleship in headless KOReader.
--   KO_DISPLAY=:104 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/battleship_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/battleship/core")
local Store = require("shelf/lib/store")

Store.clear("battleship")
local S
local saved_mine, saved_theirs, saved_hits

local function L()
    local w, h = S:bodySize()
    return S:layout(w, h)
end

local function tapCell(cell)
    local l = L()
    H.tapBody(l.gx + (Core.colOf(cell) + 0.5) * l.cell, l.gy + (Core.rowOf(cell) + 0.5) * l.cell)
end

local function tapCapsule()
    local l = L()
    H.tapBody(l.capsule_x + l.capsule_w / 2, l.capsule_y + l.capsule / 2)
end

local function tapAnywhere()
    local w, h = S:bodySize()
    H.tapBody(w / 2, h / 2)
end

-- A random cell the viewer has not fired at yet.
local function randomTarget()
    local theirs = S.game.side[S:opponent()]
    local open = {}
    for c = 0, Core.CELLS - 1 do if not Core.shotAt(theirs, c) then open[#open + 1] = c end end
    return open[math.random(#open)]
end

local function fleetLegal(f)
    for i = 1, 5 do if not Core.canPlace(f, i, f.ships[i]) then return false end end
    return true
end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local found = false
        for _i, d in ipairs(shelf:items("games")) do if d.id == "battleship" then found = true end end
        H.check("Battleship is listed under Games", found)
        shelf:showFolder("games")
    end },
    { 1, function()
        H.shot("bs-00-games-shelf")
        H.closeDialogs()
        S = H.open("battleship")
        H.check("screen opened", S and S.item_id == "battleship")
        H.check("starts on the placement screen against the computer", S.view == "place" and S.mode == "computer")
        H.check("the dealt fleet is legal", fleetLegal(S.fleet))
        H.shot("bs-01-place-start")
    end },
    { 0.5, function()
        -- Manual placement: pick up the carrier, move it, turn it.
        local carrier = S.fleet.ships[1]
        tapCell(carrier.bow)
        H.check("tapping a ship picks it up", S.selected == 1, tostring(S.selected))
        H.shot("bs-02-place-picked")
        -- Find an empty spot for the bow.
        local target
        for c = 0, Core.CELLS - 1 do
            local cand = { bow = c, horizontal = carrier.horizontal }
            if c ~= carrier.bow and Core.canPlace(S.fleet, 1, cand) and not Core.shipAt(S.fleet, c) then target = c break end
        end
        local before = S.fleet.ships[1].bow
        tapCell(target)
        H.check("tapping a free cell moves the picked ship", S.fleet.ships[1].bow == target and target ~= before, tostring(S.fleet.ships[1].bow))
        local was = S.fleet.ships[1].horizontal
        tapCell(S.fleet.ships[1].bow)
        H.check("tapping the picked ship again turns it", S.fleet.ships[1].horizontal ~= was or S.hint:find("will not turn") ~= nil)
        H.check("fleet is still legal after moves", fleetLegal(S.fleet))
        local was2 = S.fleet.ships[1].horizontal
        H.press("Turn")
        H.check("Turn button rotates the picked ship", S.fleet.ships[1].horizontal ~= was2 or S.hint:find("will not turn") ~= nil)
        -- A ship that will not fit.
        tapCell(S.fleet.ships[1].bow)  -- turn back / keep selected
        local c = L()
        -- Tap a roster row to pick the destroyer.
        H.tapBody(c.roster_x + 40, c.roster_y + c.roster_row * 4 + c.roster_row / 2)
        H.check("tapping a roster row picks that ship", S.selected == 5, tostring(S.selected))
        H.key("LPgFwd")
        H.check("page key cycles to the next ship", S.selected == 1, tostring(S.selected))
        local old = {}
        for i = 1, 5 do old[i] = S.fleet.ships[i].bow end
        H.press("Shuffle")
        local changed = false
        for i = 1, 5 do if old[i] ~= S.fleet.ships[i].bow then changed = true end end
        H.check("Shuffle deals a new fleet", changed and S.selected == nil)
        H.check("shuffled fleet is legal", fleetLegal(S.fleet))
    end },
    { 0.5, function()
        local mine = {}
        for i = 1, 5 do mine[i] = { S.fleet.ships[i].bow, S.fleet.ships[i].horizontal } end
        H.press("Ready")
        H.check("Ready starts the game", S.view == "play" and Core.bothPlaced(S.game))
        H.check("your fleet is in the game", S.game.side[0].fleet.ships[1].bow == mine[1][1])
        H.check("you fire first", S.game.turn == 0)
        H.shot("bs-03-play-start")
    end },
    { 0.5, function()
        -- Aim, then fire with a second tap.
        local c = randomTarget()
        tapCell(c)
        H.check("first tap aims", S.aim == c and Core.shotsTaken(S.game.side[1]) == 0)
        H.shot("bs-04-aimed")
        tapCell(c)
        H.check("second tap fires", Core.shotsTaken(S.game.side[1]) == 1 and S.game.turn == 1)
        H.check("status says the computer is firing", S.status:find("Computer") ~= nil, S.status)
    end },
    { 0.5, function()
        if S.game.turn == 1 then return "wait" end
        H.check("computer fired back", Core.shotsTaken(S.game.side[0]) == 1)
        H.check("both shots are narrated", S.log1 ~= "" and S.log2 ~= "", S.log1 .. " | " .. S.log2)
        -- Page keys move the aim, Fire button fires.
        H.key("LPgFwd")
        local a = S.aim
        H.check("page key sets an aim", a ~= nil)
        H.key("LPgFwd")
        H.check("page key moves the aim on", S.aim ~= a)
        local aimed = S.aim
        H.press("Fire")
        H.check("Fire button fires at the aim", Core.shotAt(S.game.side[1], aimed))
        -- A cell already fired at is refused with a message.
    end },
    { 0.5, function()
        if S.game.turn == 1 then return "wait" end
        local fired = nil
        for c = 0, Core.CELLS - 1 do if Core.shotAt(S.game.side[1], c) then fired = c break end end
        local n = Core.shotsTaken(S.game.side[1])
        tapCell(fired)
        H.check("tapping a cell already fired at is refused", Core.shotsTaken(S.game.side[1]) == n and S.log1:find("Already") ~= nil, S.log1)
        -- Play ten more shots by taps, then look at the mid-game screen.
        for _i = 1, 10 do
            if Core.over(S.game) then break end
            if S.game.turn == 1 then S:computerShot() end
            local c = randomTarget()
            tapCell(c); tapCell(c)
        end
        if S.game.turn == 1 then S:computerShot() end
        S:refreshBody()
        H.shot("bs-05-midgame")
        H.check("mid-game: both sides have been fired at", Core.shotsTaken(S.game.side[0]) >= 10 and Core.shotsTaken(S.game.side[1]) >= 10)
        saved_mine = Core.shotsTaken(S.game.side[0])
        saved_theirs = Core.shotsTaken(S.game.side[1])
        saved_hits = Core.hitsTaken(S.game.side[0])
        S:close()
    end },
    { 0.5, function()
        local saved = Store.load("battleship")
        H.check("state saved on close", saved and saved.game and saved.stats ~= nil)
        S = H.open("battleship")
        H.check("reopened game resumes play", S.view == "play" and Core.bothPlaced(S.game))
        H.check("your shots restored", Core.shotsTaken(S.game.side[1]) == saved_theirs, Core.shotsTaken(S.game.side[1]))
        H.check("their shots restored", Core.shotsTaken(S.game.side[0]) == saved_mine, Core.shotsTaken(S.game.side[0]))
        H.check("hits on your fleet restored", Core.hitsTaken(S.game.side[0]) == saved_hits)
        H.shot("bs-06-resumed")
    end },
    { 0.5, function()
        -- Finish the game with random taps.
        S.stats = { played = 0, won = 0, streak = 0 }
        local guard = 0
        while not Core.over(S.game) and guard < 400 do
            guard = guard + 1
            if S.game.turn == 1 then S:computerShot()
            else
                local c = randomTarget()
                tapCell(c); tapCell(c)
            end
        end
        S:refreshBody()
        H.check("game against the computer finished", Core.over(S.game))
        H.check("record counted once", S.stats.played == 1 and S.stats.won + (Core.winner(S.game) == 1 and 1 or 0) == 1,
            string.format("%d/%d/%d", S.stats.played, S.stats.won, S.stats.streak))
        local text = S:capsuleInfo()
        H.check("capsule offers play again", text == "PLAY AGAIN", text)
        H.shot("bs-07-finished")
        local saved = S.game
        S:save()
        H.check("a finished game is not saved for resume", Store.load("battleship").game == nil)
        -- Play again via the capsule.
        tapCapsule()
        H.check("capsule starts a new game", S.view == "place" and not Core.over(S.game) and not Core.bothPlaced(S.game))
    end },
    { 0.5, function()
        -- Two players on one device.
        S:newGame("two")
        H.check("two players: cover first", S.view == "cover" and S.cover.side == 0 and S.cover.action == "place")
        H.shot("bs-08-cover-p1")
        tapAnywhere()
        H.check("tap continues to Player 1's placement", S.view == "place" and S.placing == 0)
        H.shot("bs-09-two-place")
        H.press("Ready")
        H.check("Player 1 ready: cover for Player 2", S.view == "cover" and S.cover.side == 1 and S.cover.action == "place")
        H.check("the screen hides Player 1's fleet on the cover", S.view == "cover")
        tapAnywhere()
        H.check("Player 2 places", S.view == "place" and S.placing == 1)
        H.press("Shuffle")
        H.press("Ready")
        H.check("both placed: cover for Player 1 to fire", S.view == "cover" and S.cover.side == 0 and S.cover.action == "fire" and Core.bothPlaced(S.game))
        tapAnywhere()
        H.check("Player 1 fires", S.view == "play" and S.viewer == 0 and S:myTurn())
        local c = randomTarget()
        tapCell(c); tapCell(c)
        H.check("shot fired and device must be passed", S.passing and S.game.turn == 1 and Core.shotsTaken(S.game.side[1]) == 1)
        H.check("capsule says pass the device", (S:capsuleInfo()) == "PASS THE DEVICE")
        H.shot("bs-10-pass")
        tapCell(randomTarget())
        H.check("cannot fire while passing", Core.shotsTaken(S.game.side[1]) == 1 and Core.shotsTaken(S.game.side[0]) == 0)
        tapCapsule()
        H.check("cover for Player 2", S.view == "cover" and S.cover.side == 1 and S.cover.action == "fire")
        H.shot("bs-11-cover-p2")
        tapAnywhere()
        H.check("Player 2 sees what Player 1 did", S.viewer == 1 and S.log2:find("Player 1") ~= nil, S.log2)
        H.shot("bs-12-p2-view")
        local d = randomTarget()
        tapCell(d); tapCell(d)
        H.check("Player 2 fired", S.passing and Core.shotsTaken(S.game.side[0]) == 1)
    end },
    { 0.5, function()
        -- Close in the middle of a two-player game: it resumes on a cover.
        S:close()
    end },
    { 0.5, function()
        S = H.open("battleship")
        H.check("two-player game resumes behind a cover", S.view == "cover" and S.mode == "two" and Core.bothPlaced(S.game))
        H.check("cover names the player to move", S.cover.side == S.game.turn)
        tapAnywhere()
        H.check("viewer is the player to move", S.viewer == S.game.turn and S:myTurn())
        -- Play the rest with random shots.
        local guard = 0
        while not Core.over(S.game) and guard < 400 do
            guard = guard + 1
            if S.passing then tapCapsule(); tapAnywhere()
            else
                local c = randomTarget()
                tapCell(c); tapCell(c)
            end
        end
        S:refreshBody()
        H.check("two-player game finished", Core.over(S.game))
        H.check("status names the winner", S.status:find("wins") ~= nil, S.status)
        H.check("record untouched by two-player games", S.stats.played == 1, tostring(S.stats.played))
        H.shot("bs-13-two-finished")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("bs-14-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("bs-15-rules")
        H.closeDialogs()
        S:askNewGame()
    end },
    { 0.8, function()
        H.shot("bs-16-new-game")
        H.closeDialogs()
    end },
})
