-- UI test for Sudoku in headless KOReader.
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/sudoku/core")
local Game = require("shelf/items/sudoku/game")
local Store = require("shelf/lib/store")

Store.clear("sudoku")
local S

local function cellXY(cell)
    local w, h = S:bodySize()
    local L = S:layout(w, h)
    local r, c = math.floor((cell - 1) / 9), (cell - 1) % 9
    return L.gx + c * L.cell + L.cell / 2, L.gy + r * L.cell + L.cell / 2
end
local function tapCell(cell) local x, y = cellXY(cell); H.tapBody(x, y) end
local function holdCell(cell) local x, y = cellXY(cell); H.holdBody(x, y) end
local function tapKey(d)
    local w, h = S:bodySize()
    local L = S:layout(w, h)
    H.tapBody(L.pad_x + (d - 0.5) * L.key_w, L.pad_y + L.key_h / 2)
end
local function firstEmpty(skip)
    for c = 1, 81 do
        if S.game.puzzle.given[c] == 0 and S.game.entry[c] == 0 and c ~= skip then return c end
    end
end
local function waitGenerated() if S.generating then return "wait" end end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        shelf:showFolder("games")
    end },
    { 1, function()
        H.closeDialogs()
        S = H.open("sudoku")
        H.check("screen opened", S and S.item_id == "sudoku")
        H.check("no saved game on first run", S.game == nil)
    end },
    { 0.8, function()
        H.shot("su-01-choose-level")
        H.check("a level chooser is offered", H.press("Easy"))
    end },
    { 0.5, function() return waitGenerated() end },
    { 0.5, function()
        H.check("an Easy puzzle was made", S.game ~= nil and S.game.puzzle.level == Core.EASY, S.game and S.game.puzzle.level)
        H.check("the clues re-solve to the stored answer", (function()
            local p = Core.puzzleFromClues(S.game.puzzle.given)
            if not p then return false end
            for i = 1, 81 do if p.solution[i] ~= S.game.puzzle.solution[i] then return false end end
            return true
        end)())
        H.shot("su-02-start")
    end },
    { 0.4, function()
        local g = S.game
        tapKey(5)
        H.check("tapping a pad key arms that digit", g.armed == 5)
        local c = firstEmpty()
        tapCell(c)
        H.check("tapping an empty cell writes the armed digit", g.entry[c] == 5)
        tapCell(c)
        H.check("tapping it again clears it", g.entry[c] == 0)
        local c2 = firstEmpty(c)
        tapKey(3)
        holdCell(c2)
        H.check("holding a cell pencils the armed digit", g.note[c2] == 4 and g.entry[c2] == 0, g.note[c2])
        S:togglePencil()
        tapKey(7)
        tapCell(c2)
        H.check("with Pencil on a tap pencils too", g.note[c2] == 4 + 64, g.note[c2])
        S:togglePencil()
        H.shot("su-03-pencil-marks")
        H.press("Undo")
        H.check("Undo steps back the last pencil mark", g.note[c2] == 4, g.note[c2])
        H.press("Hint")
        H.check("Hint names a cell and counts", g.hint_cell ~= 0 and g.hints_used == 1)
        H.check("Hint shows the rule in the strip", tostring(S.notice):find("Hint") ~= nil, S.notice)
        H.shot("su-04-hint")
        -- Page buttons step the pad digit.
        g.armed = 4
        H.key("LPgFwd")
        H.check("page forward arms the next digit", g.armed == 5)
        H.key("LPgBack"); H.key("LPgBack")
        H.check("page back arms the previous digit", g.armed == 3)
    end },
    { 0.4, function()
        -- Fill half the puzzle correctly, with one deliberate clash for the screenshot.
        local g = S.game
        local filled, empties = 0, {}
        for c = 1, 81 do if g.puzzle.given[c] == 0 then empties[#empties + 1] = c end end
        for i = 1, math.floor(#empties / 2) do
            local c = empties[i]
            tapKey(g.puzzle.solution[c])
            tapCell(c)
        end
        -- A clash: a digit equal to a clue in the same row, in another empty cell.
        local clash
        for i = math.floor(#empties / 2) + 1, #empties do
            local c = empties[i]
            local r = math.floor((c - 1) / 9)
            for cc = 0, 8 do
                local peer = r * 9 + cc + 1
                if g.puzzle.given[peer] ~= 0 and g.puzzle.solution[c] ~= g.puzzle.given[peer] then clash = { c, g.puzzle.given[peer] } break end
            end
            if clash then break end
        end
        tapKey(clash[2])
        tapCell(clash[1])
        H.check("a clashing digit is detected", Game.isClashing(g, clash[1]))
        H.shot("su-05-mid-game-clash")
        tapCell(clash[1])
        H.check("clearing the clash", not Game.isClashing(g, clash[1]) and g.entry[clash[1]] == 0)
        H.check("mid-game: not solved yet and cells remain", not g.solved and Game.emptyCount(g) > 0)
        H.snap = { empty = Game.emptyCount(g), armed = g.armed, notes = g.note[1], elapsed = g.elapsed_ms }
    end },
    { 0.5, function()
        -- Close and reopen mid-game: the saved puzzle comes back exactly.
        local snapshot = Game.serialize(S.game)
        H.saved = snapshot
        S:close()
    end },
    { 0.5, function()
        local saved = Store.load("sudoku")
        H.check("state saved on close", saved and saved.game and saved.game.given and #saved.game.given == 81)
        S = H.open("sudoku")
        local now = Game.serialize(S.game)
        H.check("reopened game restores clues, digits and marks", now.given == H.saved.given and now.entry == H.saved.entry and now.note == H.saved.note)
        H.check("reopened game restores hints and pad digit", S.game.hints_used == H.saved.hints_used and S.game.armed == H.saved.armed)
        H.check("reopened game does not offer a level chooser", H.top() == S)
        H.shot("su-06-reopened")
    end },
    { 0.4, function()
        -- Finish the puzzle by tapping.
        local g = S.game
        for c = 1, 81 do
            if g.puzzle.given[c] == 0 and g.entry[c] ~= g.puzzle.solution[c] then
                tapKey(g.puzzle.solution[c])
                tapCell(c)
            end
        end
        H.check("the grid is recognised as solved", g.solved == true)
        H.check("the solve is counted once in the record", S.record.solved[Core.EASY] == 1 and Game.totalSolved(S.record) == 1)
        H.check("a hinted solve sets no best time", S.record.best_ms[Core.EASY] == 0)
        H.check("strip says SOLVED", tostring(S:statusLine()):find("SOLVED") ~= nil, S:statusLine())
        H.shot("su-07-solved")
        local w, h = S:bodySize()
        H.tapBody(w * 0.75, 30)
        H.check("tapping the SOLVED strip opens the stats", S.view == "result")
    end },
    { 0.5, function()
        H.shot("su-08-result")
        local w, h = S:bodySize()
        local R = S:resultLayout(w, h)
        H.tapBody(R.back.x + 20, R.back.y + 20)
        H.check("BACK TO THE GRID returns to the board", S.view == "board")
        local x, y = cellXY(1)
        local before = Game.serialize(S.game).entry
        tapCell(1)
        H.check("a solved grid ignores cell taps", Game.serialize(S.game).entry == before)
        H.shot("su-09-solved-board")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("su-10-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("su-11-rules")
        H.closeDialogs()
        S:showRecord()
    end },
    { 0.8, function()
        H.shot("su-12-records")
        H.closeDialogs()
        -- Start a Hard puzzle from the New button; solved game so no confirmation is needed.
        H.press("New")
    end },
    { 0.8, function()
        H.check("Hard is on offer", H.press("Hard"))
    end },
    { 0.3, function()
        if S.generating then
            if not H.gen_shot then H.gen_shot = true; H.shot("su-13-making-hard") end
            return "wait"
        end
    end },
    { 0.5, function()
        H.check("a Hard puzzle was made and is graded Hard", S.game and S.game.puzzle.level == Core.HARD and not S.game.solved, S.game and S.game.puzzle.level)
        H.check("hard puzzle needs a rule above singles", S.game.puzzle.hardest >= Core.NAKED_PAIR)
        H.shot("su-14-hard-start")
        -- An unaided solve sets a best time.
        local g = S.game
        for c = 1, 81 do
            if g.puzzle.given[c] == 0 then tapKey(g.puzzle.solution[c]); tapCell(c) end
        end
        H.check("hard puzzle solved by taps", g.solved)
        H.check("an unhinted solve sets a best time", S.record.best_ms[Core.HARD] > 0 and S.record.solved[Core.HARD] == 1, S.record.best_ms[Core.HARD])
        H.check("two levels now counted", Game.totalSolved(S.record) == 2)
        S:close()
    end },
    { 0.5, function()
        S = H.open("sudoku")
        H.check("reopened solved game keeps its record", S.record.solved[Core.HARD] == 1 and S.game.solved and S.counted)
        H.check("solved game is not counted twice on reopen", Game.totalSolved(S.record) == 2)
        -- Expert too.
        S:startPuzzle(Core.EXPERT)
    end },
    { 0.3, function()
        if S.generating then return "wait" end
    end },
    { 0.5, function()
        H.check("an Expert puzzle was made", S.game.puzzle.level == Core.EXPERT, S.game.puzzle.level)
        H.shot("su-15-expert-start")
        S:close()
    end },
})
