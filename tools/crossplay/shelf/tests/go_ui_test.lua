-- UI test for Go in headless KOReader.
--   KO_DISPLAY=:102 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/go_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/go/core")
local Store = require("shelf/lib/store")

Store.clear("go")
local S
local B, W = Core.BLACK, Core.WHITE

local function bodyWH() return S:bodySize() end
local function pointXY(p)
    local w, h = bodyWH()
    local L = S:boardLayout(w, h)
    return L.gx + Core.col(L.size, p) * L.pitch, L.gy + Core.row(L.size, p) * L.pitch
end
local function tapPoint(p) local x, y = pointXY(p); H.tapBody(x, y) end
local function tapRect(r) H.tapBody(r.x + r.w / 2, r.y + r.h / 2) end
local function menuRect(name) local w, h = bodyWH(); return S:menuLayout(w, h)[name] end
local function settingRect(i) local w, h = bodyWH(); return (S:settingsLayout(w, h))[i] end
local function busy() return S.thinking or (S.view == "board" and S:computerToMove()) end
local function pointOf(row, col) return Core.pointAt(S.game.size, row, col) end
local function stones(g, colour)
    local n = 0
    for p = 1, g.points do if g.cell[p] == colour then n = n + 1 end end
    return n
end
local cpu = {}
local function noteCpu(label)
    local last = S.brain and S.brain.last
    if last and last.sims and last.sims > 0 then cpu[#cpu + 1] = string.format("%s %d sims %.2fs", label, last.sims, last.cpu) end
end

-- A deterministic nearly finished 9x9 position, as a move list built by random legal play.
local function nearlyFinishedMoves(size, seed, count)
    local g = Core.new(size)
    local state = seed
    local function rnd(n) state = (state * 1103515245 + 12345) % 2147483648; return math.floor(state / 65536) % n + 1 end
    for _i = 1, count do
        local cands = {}
        for p = 1, g.points do
            if g.cell[p] == 0 and not Core.isEye(g, p, g.toMove) and Core.legal(g, p, g.toMove) then cands[#cands + 1] = p end
        end
        if #cands == 0 then break end
        Core.play(g, cands[rnd(#cands)])
    end
    return g.moves
end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local found = false
        for _i, d in ipairs(shelf:items("games")) do if d.id == "go" then found = true end end
        H.check("Go is listed under Games", found)
        shelf:showFolder("games")
    end },
    { 1, function()
        H.shot("go-00-games-shelf")
        H.closeDialogs()
        S = H.open("go")
        H.check("screen opened on the front door", S and S.item_id == "go" and S.view == "menu")
        H.check("defaults: computer, medium, 9x9, no handicap", S.opponent == "computer" and S.level == "medium" and S.boardSize == 9 and S.handicap == 0)
        H.shot("go-01-front-door-new")
        tapRect(menuRect("settings"))
    end },
    { 0.8, function()
        H.check("Settings row opens the settings view", S.view == "settings")
        H.shot("go-02-settings")
        -- level: medium -> hard -> easy
        tapRect(settingRect(2)); tapRect(settingRect(2))
        H.check("tapping the level row steps medium, hard, easy", S.level == "easy", S.level)
        tapRect(settingRect(3))
        H.check("handicap row steps to 2 stones", S.handicap == 2, S.handicap)
        H.check("colour row is dimmed with a handicap", S:settingRows()[4].enabled == false)
        tapRect(settingRect(3)); tapRect(settingRect(3)); tapRect(settingRect(3)); tapRect(settingRect(3))
        H.check("handicap steps through 5 and back to none", S.handicap == 0, S.handicap)
        tapRect(settingRect(5))
        H.check("board row steps 9 to 13", S.boardSize == 13, S.boardSize)
        tapRect(settingRect(5)); tapRect(settingRect(5))
        H.check("board row steps 13, 19, back to 9", S.boardSize == 9, S.boardSize)
        tapRect(settingRect(1))
        H.check("opponent row switches to two players", S.opponent == "human")
        H.check("level, handicap and colour dim with two players", not S:settingRows()[2].enabled and not S:settingRows()[3].enabled and not S:settingRows()[4].enabled)
        tapRect(settingRect(1))
        H.check("and back to the computer", S.opponent == "computer")
        H.press("Back")
    end },
    { 0.6, function()
        H.check("Back returns to the front door", S.view == "menu")
        tapRect(menuRect("play"))
    end },
    { 0.8, function()
        H.check("Play starts a game on the board", S.view == "board" and S.inProgress and S.game.size == 9)
        H.check("you are Black and move first", S.seat == B and S.game.toMove == B and S:humanTurn())
        H.shot("go-03-start-9x9")
        local p = pointOf(4, 4)
        tapPoint(p)
        H.check("first tap aims, nothing is placed", S.aimed == p and S.game.moveNumber == 0)
        H.shot("go-04-aim-9x9")
        local q = pointOf(2, 6)
        tapPoint(q)
        H.check("tapping elsewhere moves the aim", S.aimed == q and S.game.moveNumber == 0)
        tapPoint(q)
        H.check("tapping the aimed point again places the stone", S.game.cell[q] == B and S.game.moveNumber == 1)
    end },
    { 0.5, function()
        if busy() then return "wait" end
        noteCpu("9x9 easy")
        H.check("the computer replied with a white stone", S.game.moveNumber == 2 and stones(S.game, W) == 1, S.game.moveNumber)
        H.check("status says it is your move", tostring(S.status):find("Your move") ~= nil, S.status)
        H.shot("go-05-mid-9x9")
        -- page keys step the aim along the legal empty points; Place commits it
        H.key("LPgFwd")
        H.check("a page key aims at an empty legal point", S.aimed ~= nil and S.game.cell[S.aimed] == 0, S.aimed)
        local first = S.aimed
        H.key("LPgFwd")
        H.check("the next page key moves the aim on", S.aimed ~= first)
        H.key("LPgBack")
        H.check("the previous page key moves it back", S.aimed == first)
        local want = S.aimed
        H.press("Place")
        H.check("Place puts the stone at the aim", S.game.cell[want] == B, want)
    end },
    { 0.5, function()
        if busy() then return "wait" end
        local n = #S.game.moves
        H.check("moves so far: two each", n == 4, n)
        H.press("Undo")
    end },
    { 0.5, function()
        if busy() then return "wait" end
        H.check("Undo takes back your move and the reply", #S.game.moves == 2, #S.game.moves)
        H.check("and it is your move again", S:humanTurn())
        H.press("Undo")
    end },
    { 0.5, function()
        H.check("Undo again returns to the start", #S.game.moves == 0 and S.game.toMove == B, #S.game.moves)
        H.press("Undo")
        H.check("Undo with nothing to take back says so", tostring(S.status):find("Nothing to undo") ~= nil, S.status)
        -- a refused move explains itself: build a ko
        S.game = Core.new(9)
        S.game.cell[pointOf(1, 2)] = B; S.game.cell[pointOf(2, 1)] = B; S.game.cell[pointOf(3, 2)] = B
        S.game.cell[pointOf(1, 3)] = W; S.game.cell[pointOf(2, 4)] = W; S.game.cell[pointOf(3, 3)] = W
        S.game.cell[pointOf(2, 2)] = W
        S.game.toMove = B
        Core.rehash(S.game)
        S:refresh()
        tapPoint(pointOf(2, 3))
        tapPoint(pointOf(2, 3))
        H.check("black takes the ko with two taps", S.game.cell[pointOf(2, 2)] == 0 and S.game.cell[pointOf(2, 3)] == B)
        H.shot("go-06-ko-marker")
    end },
    { 0.8, function()
        if busy() then return "wait" end
        H.check("the computer did not retake the ko at once", S.game.cell[pointOf(2, 3)] == B or S.game.moveNumber >= 3)
        -- Caution: aiming at your own eye warns
        S:startGame()
    end },
    { 0.8, function()
        if busy() then return "wait" end
        local g = S.game
        for _i, p in ipairs({ pointOf(0, 3), pointOf(0, 5), pointOf(1, 3), pointOf(1, 4), pointOf(1, 5) }) do g.cell[p] = B end
        g.toMove = B
        Core.rehash(g)
        S:refresh()
        tapPoint(pointOf(0, 4))
        H.check("aiming at your own eye warns", S.caution == "eye" and tostring(S.status):find("own eye") ~= nil, S.status)
        H.shot("go-07-eye-caution")
        for p = 1, g.points do g.cell[p] = 0 end
        g.cell[pointOf(0, 1)] = W
        g.toMove = B
        Core.rehash(g)
        S:aim(pointOf(0, 0))
        H.check("a stone that would be in atari warns", S.caution == "atari" and tostring(S.status):find("atari") ~= nil, S.status)
        S:startGame()
    end },
    { 0.8, function()
        if busy() then return "wait" end
        -- Fast-forward: a nearly finished position, then finish by passing
        local moves = nearlyFinishedMoves(9, 4711, 130)
        S.game = Core.replay(S.game.start, moves)
        S.thinking = false
        S:clearAim()
        H.check("fast-forward position has stones on the board", stones(S.game, B) + stones(S.game, W) > 25)
        if S.game.toMove ~= S.seat then
            -- let the computer's turn pass by a pass of ours first
            S.game.toMove = S.seat
        end
        Core.rehash(S.game)
        S:refresh()
        H.shot("go-08-late-game-9x9")
        H.press("Pass")
    end },
    { 0.5, function()
        if busy() then return "wait" end
        if S.view == "board" and S:humanTurn() then H.press("Pass"); return "wait" end
        if S.view ~= "count" then return "wait" end
        H.check("two passes start the count", S.view == "count" and S.game.stage == "scoring")
        noteCpu("9x9 easy")
        H.shot("go-09-count")
        local g = S.game
        local deadBefore = 0
        for _p in pairs(g.dead) do deadBefore = deadBefore + 1 end
        local b0, w0 = S.blackHalves, S.whiteHalves
        -- flip one live-looking group: the score must move, flipping back restores it
        local target
        for p = 1, g.points do if g.cell[p] ~= 0 and not g.dead[p] then target = p break end end
        tapPoint(target)
        H.check("tapping a group marks it dead and moves the score", g.dead[target] and (S.blackHalves ~= b0 or S.whiteHalves ~= w0))
        H.shot("go-10-count-marked")
        tapPoint(target)
        H.check("tapping again restores the count exactly", not g.dead[target] and S.blackHalves == b0 and S.whiteHalves == w0)
        H.check("the machine's opinion is kept", S.opinion ~= nil)
        -- now mark differently from the computer and accept: it disagrees and play goes on
        tapPoint(target)
        H.press("Accept")
    end },
    { 0.6, function()
        if busy() then return "wait" end
        H.check("accepting a different marking resumes play", S.view == "board" and S.game.stage == "playing" and S.disagreed)
        H.shot("go-11-it-disagrees")
        H.check("the status says why", tostring(S.status):find("disagrees") ~= nil or S.thinking, S.status)
    end },
    { 0.5, function()
        if busy() then return "wait" end
        if S.view == "board" and S:humanTurn() then H.press("Pass"); return "wait" end
        if S.view ~= "count" then return "wait" end
        H.check("back in the count after two more passes", S.view == "count")
        H.press("Play on")
    end },
    { 0.5, function()
        if busy() then return "wait" end
        H.check("Play on goes back to the board", S.view == "board" and S.game.stage == "playing")
        if S:humanTurn() then H.press("Pass") end
    end },
    { 0.5, function()
        if busy() then return "wait" end
        if S.view == "board" and S:humanTurn() then H.press("Pass"); return "wait" end
        if S.view ~= "count" then return "wait" end
        H.press("Accept")
    end },
    { 0.6, function()
        if busy() then return "wait" end
        H.check("agreeing with the machine's marking ends the game", S.view == "result" and S.game.stage == "over", S.view)
        H.check("the result is in the record once", S.wins + S.losses == 1, S.wins .. "/" .. S.losses)
        H.check("the status names the winner", tostring(S.status):find(" by ") ~= nil, S.status)
        H.shot("go-12-result")
        H.press("Done")
    end },
    { 0.6, function()
        H.check("Done goes to the front door with the last game on it", S.view == "menu" and S.hasHistory)
        H.shot("go-13-front-door-last-game")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("go-14-title-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("go-15-rules")
        H.closeDialogs()
        -- Two players on one device
        S.opponent = "human"
        S:startGame()
    end },
    { 0.6, function()
        H.check("two players: Black first, status names the colour", S.view == "board" and tostring(S.status):find("Black to play") ~= nil, S.status)
        local function play(r, c) tapPoint(pointOf(r, c)); tapPoint(pointOf(r, c)) end
        play(4, 4)
        H.check("two players: White to play after Black", tostring(S.status):find("White to play") ~= nil, S.status)
        play(2, 2)
        play(6, 6)
        H.check("three stones are down, no computer reply", S.game.moveNumber == 3 and not S.thinking)
        H.shot("go-16-two-players")
        H.press("Pass")
        H.press("Pass")
    end },
    { 1, function()
        if S.view ~= "count" then return "wait" end
        H.check("two players: two passes start the count", S.view == "count")
        H.press("Accept")
    end },
    { 0.6, function()
        H.check("two players: Accept ends the game at once", S.view == "result" and S.game.stage == "over", S.view)
        H.check("two players: the status says Black wins or White wins", tostring(S.status):find("wins") ~= nil, S.status)
        H.press("Done")
    end },
    { 0.5, function()
        -- Handicap game, computer is White and moves first
        S.opponent = "computer"; S.handicap = 3; S.level = "easy"; S.boardSize = 9
        S:startGame()
    end },
    { 0.8, function()
        if busy() then return "wait" end
        H.check("handicap 3: black has 3 stones and white has replied", stones(S.game, B) == 3 and stones(S.game, W) == 1, stones(S.game, B) .. "/" .. stones(S.game, W))
        H.check("handicap: you are Black, komi is half a point", S.seat == B and S.game.komiHalves == 1)
        noteCpu("9x9 easy handicap")
        H.shot("go-17-handicap")
        -- play as White: the computer moves first
        S.handicap = 0; S.playAs = W
        S:startGame()
    end },
    { 0.8, function()
        if busy() then return "wait" end
        H.check("playing White: the computer opened", S.seat == W and S.game.moveNumber == 1 and stones(S.game, B) == 1, S.game.moveNumber)
        H.check("and it is your move", S:humanTurn())
        H.shot("go-18-play-white")
        H.press("Undo")
        H.check("Undo has nothing to take back before your first move", #S.game.moves == 1)
        -- 13x13
        S.playAs = B; S.boardSize = 13
        S:startGame()
    end },
    { 0.8, function()
        if busy() then return "wait" end
        H.check("13x13 board", S.game.size == 13 and S.game.points == 169)
        tapPoint(pointOf(3, 3)); tapPoint(pointOf(3, 3))
        H.check("a stone placed on 13x13", S.game.cell[pointOf(3, 3)] == B)
    end },
    { 0.5, function()
        if busy() then return "wait" end
        noteCpu("13x13 easy")
        H.shot("go-19-13x13")
        S.boardSize = 19; S.level = "hard"
        S:startGame()
    end },
    { 0.8, function()
        if busy() then return "wait" end
        H.check("19x19 board", S.game.size == 19 and S.game.points == 361)
        H.shot("go-20-19x19-start")
        local p = pointOf(15, 3)
        tapPoint(p)
        H.check("19x19: first tap aims", S.aimed == p)
        H.shot("go-21-19x19-aim")
        local nearby = pointOf(15, 4)
        local x, y = pointXY(nearby)
        local x0, y0 = pointXY(p)
        H.check("19x19 points are at least 50 px apart", x - x0 >= 50, x - x0)
        tapPoint(p)
        H.check("19x19: second tap places", S.game.cell[p] == B)
    end },
    { 0.5, function()
        if busy() then return "wait" end
        noteCpu("19x19 hard")
        H.check("19x19: the computer replied", S.game.moveNumber == 2, S.game.moveNumber)
        local moves = nearlyFinishedMoves(19, 99, 160)
        S.game = Core.replay(S.game.start, moves)
        S.game.toMove = B
        S.seat = B
        S:clearAim()
        S:refresh()
        H.shot("go-22-19x19-mid")
        -- leave this game in progress for the resume check
        S.level = "easy"
        S:save()
    end },
    { 0.5, function()
        S:close()
    end },
    { 0.8, function()
        local saved = Store.load("go")
        H.check("state saved on close", saved and saved.inProgress and #saved.moves > 100 and saved.boardSize == 19, saved and #saved.moves)
        S = H.open("go")
        H.check("reopened on the front door with Resume", S.view == "menu" and S.inProgress and S.game.size == 19)
        H.check("the game comes back exactly", #S.game.moves == #saved.moves and S.game.moveNumber > 100)
        H.shot("go-23-reopened-front-door")
        tapRect(menuRect("play"))
    end },
    { 0.8, function()
        if busy() then return "wait" end
        H.check("Resume goes straight back to the board", S.view == "board" and S.game.size == 19)
        H.shot("go-24-resumed-19x19")
        -- Discard
        H.press("Menu")
    end },
    { 0.5, function()
        H.check("Menu button goes to the front door and keeps the game", S.view == "menu" and S.inProgress)
        tapRect(menuRect("discard"))
        H.check("Discard throws the game away without asking", not S.inProgress)
        -- a settings change drops a game in progress
        S.boardSize = 9
        S:startGame()
        S.opponent = "human"
        S:go("settings")
        tapRect(settingRect(5))
        H.check("changing a setting drops the game in progress", not S.inProgress)
        S.opponent = "computer"
        local report = table.concat(cpu, "; ")
        io.stderr:write("HARNESS computer moves: " .. report .. "\n")
    end },
    { 0.5, function() S:close() end },
})
