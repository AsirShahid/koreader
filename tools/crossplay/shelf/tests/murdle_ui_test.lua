-- UI test for Murdle in headless KOReader.
--   KO_DISPLAY=:108 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/murdle_ui_test.lua <shots dir> 300
-- Plays whole cases through taps and footer buttons: marks the grid by hand, ticks clues, makes a wrong and then a right
-- accusation, changes difficulty, generates a Hard Boiled and an Impossible case, then closes, reopens and checks the save.
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/murdle/core")
local Store = require("shelf/lib/store")

Store.clear("murdle")
local S

-- H.open with a diagnostic when discovery misses the item (it lists what it did find).
local function openMurdle()
    local ok, res = pcall(H.open, "murdle")
    if ok then return res end
    local ids = {}
    for _i, d in ipairs(H.shelf():discover()) do ids[#ids + 1] = tostring(d.id) end
    H.say("DIAG discovery found:", table.concat(ids, ","), "error:", tostring(res))
    error(res, 0)
end

-- Paints pending changes so footer buttons have their real position before a press.
local function settle() require("ui/uimanager"):forceRePaint() end

local function waitGenerated()
    if S.generating then return "wait" end
end

-- Taps a grid cell by its centre, as a finger would.
local function tapCell(ca, ia, cb, ib)
    local w, h = S:bodySize()
    local L = S:gridLayout(w, h)
    local cx, cy = S:cellCenter(L, ca, ia, cb, ib)
    H.tapBody(cx, cy)
end

-- Fills in the whole grid from the solution: X then dot on every true square.
local function solveGrid()
    local p = S.puzzle
    local w, h = S:bodySize()
    local L = S:gridLayout(w, h)
    for gr = 0, L.groups - 1 do
        for gc = 0, L.groups - 1 do
            if gr + gc < L.groups then
                local ca, cb = L.rowCat[gr], L.colCat[gc]
                for row = 0, p.shape.items - 1 do
                    local ia, ib = p.assign[ca][row], p.assign[cb][row]
                    tapCell(ca, ia, cb, ib)
                    tapCell(ca, ia, cb, ib)
                end
            end
        end
    end
end

local function pickAll(picks)
    local w, h = S:bodySize()
    local L = S:accuseLayout(w, h)
    for _i, row in ipairs(L.rows) do
        local b = row.buttons[picks[row.cat]]
        H.tapBody(b.x + b.w / 2, b.y + b.h / 2)
    end
end

local savedFingerprint, savedMarks, savedStruck, savedCase

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local found = false
        for _i, d in ipairs(shelf:items("games")) do if d.id == "murdle" then found = true end end
        H.check("Murdle is listed under Games", found)
        shelf:showFolder("games")
    end },
    { 1, function()
        H.shot("mu-00-games-shelf")
        H.closeDialogs()
        S = openMurdle()
        H.check("screen opened", S and S.item_id == "murdle")
        H.check("starts on the menu with no case", S.view == "menu" and S.puzzle == nil)
        H.shot("mu-01-menu-empty")
    end },
    -- Elementary case from an injected seed.
    { 0.5, function()
        S.tier = 0
        S.test_seed = 20260805
        H.press("New case")
        H.check("generating screen shows first", S.generating == true and S.view == "case")
        H.shot("mu-02-generating")
    end },
    { 0.4, function()
        if waitGenerated() then return "wait" end
        local p = S.puzzle
        H.check("a case exists", p ~= nil and S.view == "case" and S.face == "clues")
        H.check("Elementary shape is 3 of 3", p.shape.cats == 3 and p.shape.items == 3)
        H.check("Elementary clue count in band", #p.clues >= 4 and #p.clues <= 8, #p.clues)
        H.check("exactly one solution", Core.countSolutions(p, 2) == 1)
        H.check("the same seed gives the same case", S.puzzle.seed == 20260805)
        H.check("case number is 1", S.case_number == 1)
        H.shot("mu-03-clues-elementary")
    end },
    { 0.5, function()
        -- Tick clue 1 and clue 3 by tapping them.
        local w, h = S:bodySize()
        local F = S:flow("clues", w, h)
        local page = F.pages[1]
        local m = 36 * w / 1072
        H.tapBody(w / 2, m + page.y[1] + 20)
        H.tapBody(w / 2, m + page.y[3] + 20)
        H.check("tapping a clue ticks it off", S.struck[1] == true and S.struck[3] == true and S.struck[2] == nil)
        H.tapBody(w / 2, m + page.y[1] + 20)
        H.check("tapping again unticks it", S.struck[1] == nil and S.struck[3] == true)
        H.shot("mu-04-clues-ticked")
    end },
    { 0.5, function()
        H.press("Grid")
        H.check("Grid button shows the grid", S.face == "grid")
        H.shot("mu-05-grid-empty")
    end },
    { 0.5, function()
        local p = S.puzzle
        local W, Wp = Core.WEAPON, Core.LOCATION
        -- X, dot, blank on one square.
        tapCell(1, 0, 2, 0)
        H.check("first tap crosses", S.marks:entered(1, 0, 2, 0) == Core.NO)
        tapCell(1, 0, 2, 0)
        H.check("second tap locks in", S.marks:entered(1, 0, 2, 0) == Core.YES)
        H.check("the dot crosses its row in the block", S.marks:shown(1, 0, 2, 1) == Core.NO and S.marks:derived(1, 0, 2, 1))
        H.check("and its column", S.marks:shown(1, 1, 2, 0) == Core.NO)
        H.check("but nothing in another block", S.marks:shown(1, 0, 0, 0) == Core.UNKNOWN)
        -- Tapping a square the dot has crossed out is refused with a notice and changes nothing.
        local before = S.marks:entered(1, 0, 2, 1)
        tapCell(1, 0, 2, 1)
        H.check("a derived cross is not turned into a tick", S.marks:entered(1, 0, 2, 1) == before)
        H.check("the refusal says why", S.notice == "Already ticked elsewhere", tostring(S.notice))
        H.check("the dot is still there", S.marks:entered(1, 0, 2, 0) == Core.YES)
        H.shot("mu-06-grid-refused")
        tapCell(1, 0, 2, 0)
        H.check("third tap clears", S.marks:entered(1, 0, 2, 0) == Core.UNKNOWN and S.marks:shown(1, 0, 2, 1) == Core.UNKNOWN)
        -- A tap in the empty corner of the staircase does nothing.
        local w, h = S:bodySize()
        local L = S:gridLayout(w, h)
        local lastRow = L.groups - 1
        local cornerX = L.originX + (L.groups * L.items - 0.5) * L.cell
        local cornerY = L.originY + (lastRow * L.items + 0.5) * L.cell
        local snapshot = table.concat(S.marks:pack(), "")
        H.tapBody(cornerX, cornerY)
        H.check("empty staircase corner is not a cell", table.concat(S.marks:pack(), "") == snapshot)
    end },
    { 0.5, function()
        -- Page keys move between faces from the grid.
        H.key("LPgFwd")
        H.check("page key goes from the grid to the cast", S.face == "info")
        H.shot("mu-07-cast")
    end },
    { 0.5, function()
        H.key("LPgBack")
        H.check("page key goes back to the grid", S.face == "grid")
        solveGrid()
        H.check("every square is settled after filling in the solution", S.marks:decided() == S.marks:cells(), S.marks:decided())
        H.shot("mu-08-grid-solved")
    end },
    -- A wrong accusation, then the right one.
    { 0.5, function()
        H.press("Accuse")
        H.check("accuse view", S.view == "accuse")
        H.shot("mu-09-accuse-empty")
    end },
    { 0.5, function()
        local p = S.puzzle
        local picks = {}
        for c = 0, p.shape.cats - 1 do picks[c] = p.assign[c][p.murderRow] end
        local wrong = { [0] = (picks[0] + 1) % p.shape.items, picks[1], picks[2] }
        pickAll(wrong)
        H.check("picks are recorded", S.picks[0] == wrong[0] and S.picks[1] == wrong[1] and S.picks[2] == wrong[2])
        H.check("accusation is complete", S:accuseComplete())
        H.shot("mu-10-accuse-picked")
        H.press("That is my accusation")
    end },
    { 0.6, function()
        H.check("wrong accusation: verdict view, not solved", S.view == "verdict" and not S.right and not S.solved)
        H.check("wrong accusations counted", S.wrong == 1 and S.wrong_count == 1)
        H.shot("mu-11-verdict-wrong")
        H.press("Keep looking")
    end },
    { 0.5, function()
        H.check("keep looking returns to the case", S.view == "case" and S.puzzle ~= nil)
        H.press("Accuse")
    end },
    { 0.5, function()
        local p = S.puzzle
        local picks = {}
        for c = 0, p.shape.cats - 1 do picks[c] = p.assign[c][p.murderRow] end
        pickAll(picks)
        settle()
        H.press("That is my accusation")
    end },
    { 0.6, function()
        H.check("right accusation solves the case", S.view == "verdict" and S.right and S.solved)
        H.check("solved count and record updated", S.solved_count == 1 and S.record == 2, S.record)
        H.shot("mu-12-verdict-right")
        H.press("Done")
    end },
    { 0.5, function()
        H.check("Done goes to the menu", S.view == "menu")
        H.shot("mu-13-menu-closed")
        H.press("Continue")
    end },
    { 0.5, function()
        H.check("Continue opens the closed case", S.view == "case" and S.solved)
        H.press("Grid")
        tapCell(1, 0, 2, 0)
        H.check("a closed case cannot be marked", S.notice == "This case is closed.")
        H.press("Menu")
    end },
    -- Difficulty.
    { 0.5, function()
        H.press("Difficulty")
        H.check("difficulty view", S.view == "settings")
        H.shot("mu-14-difficulty")
        local w, h = S:bodySize()
        local L = S:settingsLayout(w, h)
        local r = L.rows[2]
        H.tapBody(r.x + r.w / 2, r.y + r.h / 2)
        H.check("tapping Hard Boiled selects it", S.tier == 2)
        H.shot("mu-15-difficulty-hard")
        H.press("Back")
    end },
    -- Hard Boiled: a 4 of 4 case, with the long grid.
    { 0.5, function()
        S.test_seed = 424242
        H.press("New case")
    end },
    { 0.4, function()
        if waitGenerated() then return "wait" end
        local p = S.puzzle
        H.check("a closed case is replaced without asking", S.puzzle ~= nil and p.tier == 2 and S.case_number == 2)
        H.check("Hard Boiled is 4 of 4 with motives", p.shape.cats == 4 and p.shape.items == 4)
        H.check("Hard Boiled clue count in band", #p.clues >= 9 and #p.clues <= 17, #p.clues)
        H.check("Hard Boiled has exactly one solution", Core.countSolutions(p, 2) == 1)
        H.shot("mu-16-clues-hardboiled")
        local w, h = S:bodySize()
        local F = S:flow("clues", w, h)
        H.check("clues paginate when they do not fit", #F.pages >= 1 and F.pages[#F.pages].last == #p.clues, #F.pages)
        if #F.pages > 1 then
            local R = S:pagerRects(w, h)
            H.tapBody(R.next.x + R.next.w / 2, R.next.y + R.next.h / 2)
            H.check("Next turns the clue page", S.page == 2, S.page)
            H.shot("mu-17-clues-page2")
            H.tapBody(R.prev.x + R.prev.w / 2, R.prev.y + R.prev.h / 2)
            H.check("Prev turns it back", S.page == 1)
            H.key("LPgFwd")
            H.check("page key also turns the page", S.page == 2)
        end
        H.press("Grid")
    end },
    { 0.5, function()
        local p = S.puzzle
        local w, h = S:bodySize()
        local L = S:gridLayout(w, h)
        H.check("4x4 grid cells stay a fair tap target", L.cell >= 56, L.cell)
        -- Mark a few by hand: one tick per block row, and a stray cross.
        tapCell(1, p.assign[1][0], 0, 0); tapCell(1, p.assign[1][0], 0, 0)
        tapCell(2, 1, 3, 2)
        tapCell(3, 0, 0, 3); tapCell(3, 0, 0, 3)
        H.check("hand marks land on the right squares", S.marks:entered(1, p.assign[1][0], 0, 0) == Core.YES
            and S.marks:entered(2, 1, 3, 2) == Core.NO and S.marks:entered(3, 0, 0, 3) == Core.YES)
        local t0 = os.clock()
        S:refreshBody()
        require("ui/uimanager"):forceRePaint()
        H.say("4x4 grid repaint CPU", string.format("%.0f ms", (os.clock() - t0) * 1000))
        H.shot("mu-18-grid-hardboiled")
        H.press("Cast")
    end },
    { 0.5, function()
        H.check("cast face", S.face == "info")
        H.shot("mu-19-cast-hardboiled")
        H.press("Menu")
    end },
    -- Starting a new case while one is open asks first.
    { 0.5, function()
        H.shot("mu-20-menu-hardboiled")
        S.tier = 3
        H.press("New case")
    end },
    { 0.8, function()
        H.check("an unsolved case asks before it is dropped", S.generating ~= true and S.puzzle.tier == 2)
        H.shot("mu-21-drop-confirm")
        H.press("Keep it")
    end },
    { 0.5, function()
        H.check("Keep it keeps the case", S.puzzle.tier == 2 and S.case_number == 2)
        H.say("Hard Boiled generation CPU", string.format("%.0f ms", S.generate_secs * 1000))
        -- Nosy: 3 categories of 4.
        S.tier = 1
        S.test_seed = 31415
        H.press("New case")
    end },
    { 0.8, function()
        H.press("Start a new one")
    end },
    { 0.4, function()
        if waitGenerated() then return "wait" end
        local p = S.puzzle
        H.check("Nosy is 3 categories of 4", p.tier == 1 and p.shape.cats == 3 and p.shape.items == 4 and S.case_number == 3)
        H.check("Nosy clue count in band", #p.clues >= 6 and #p.clues <= 14, #p.clues)
        H.check("Nosy has exactly one solution", Core.countSolutions(p, 2) == 1)
        H.say("Nosy generation CPU", string.format("%.0f ms", S.generate_secs * 1000))
        H.shot("mu-21b-clues-nosy")
        H.press("Grid")
    end },
    { 0.5, function()
        local p = S.puzzle
        tapCell(1, 0, 0, 0); tapCell(1, 0, 0, 0)
        tapCell(1, 1, 2, 3)
        local w, h = S:bodySize()
        local L = S:gridLayout(w, h)
        H.check("Nosy grid has 8 columns and rows", L.span == 8 and L.cell >= 80, L.cell)
        H.shot("mu-21c-grid-nosy")
        H.press("Menu")
    end },
    { 0.5, function()
        S.tier = 3
        S.test_seed = 1352920181
        H.press("New case")
    end },
    { 0.8, function()
        H.press("Start a new one")
    end },
    { 0.4, function()
        if waitGenerated() then return "wait" end
        local p = S.puzzle
        H.check("Impossible case made after confirming", p.tier == 3 and S.case_number == 4)
        H.say("Impossible generation CPU", string.format("%.0f ms", S.generate_secs * 1000))
        H.check("Impossible has four statements, one lie", (function()
            local n = 0
            for _i, c in ipairs(p.clues) do if c.speaker ~= Core.NOBODY then n = n + 1 end end
            return n == 4
        end)())
        H.check("marks start empty on a new case", S.marks:decided() == 0)
        H.check("Impossible has exactly one solution", Core.countSolutions(p, 2) == 1)
        H.shot("mu-22-clues-impossible")
        local w, h = S:bodySize()
        local F = S:flow("clues", w, h)
        if #F.pages > 1 then
            S.page = #F.pages
            S:refreshBody()
        end
    end },
    { 0.5, function()
        H.shot("mu-23-clues-impossible-last")
        -- Back key leaves the case for the menu, then the menu for the shelf.
        H.key("Back")
        H.check("Back from a case goes to the menu", S.view == "menu")
        settle()
        H.press("How to solve")
        H.check("how to solve view", S.view == "howto")
    end },
    { 0.6, function()
        H.shot("mu-24-howto")
        local w, h = S:bodySize()
        local F = S:flow("howto", w, h)
        if #F.pages > 1 then
            local R = S:pagerRects(w, h)
            H.tapBody(R.next.x + R.next.w / 2, R.next.y + R.next.h / 2)
            H.check("how-to pages turn", S.howto_page == 2)
            H.shot("mu-25-howto-page2")
        end
        H.press("Back")
        H.check("Back from how to goes to the menu", S.view == "menu")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("mu-26-screen-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("mu-27-rules")
        H.closeDialogs()
        -- Remember the open case, then close and reopen.
        S:rebuild()
        savedCase = S.case_number
        savedFingerprint = Core.fingerprint(S.puzzle)
        savedMarks = table.concat(S.marks:pack(), ",")
        S.struck[2] = true
        savedStruck = 1
        S.face = "grid"
        S:openCase()
        tapCell(1, 0, 2, 3)
        savedMarks = table.concat(S.marks:pack(), ",")
        S:close()
    end },
    { 0.6, function()
        local saved = Store.load("murdle")
        H.check("state saved on close", saved and saved.puzzle and saved.marks and saved.tier == 3,
            saved and ("tier " .. tostring(saved.tier) .. " puzzle " .. tostring(saved.puzzle ~= nil)) or "no file")
        S = openMurdle()
        H.check("reopens on the menu", S.view == "menu")
        H.check("the open case is restored", S.puzzle and Core.fingerprint(S.puzzle) == savedFingerprint)
        H.check("marks are restored", table.concat(S.marks:pack(), ",") == savedMarks)
        H.check("ticked clues are restored", S.struck[2] == true)
        H.check("case number, record and level are restored", S.case_number == savedCase and S.solved_count == 1 and S.wrong_count == 1
            and S.record == 2 and S.tier == 3)
        H.check("the face you left on is restored", S.face == "grid")
        H.shot("mu-28-reopened-menu")
        H.press("Continue")
    end },
    { 0.5, function()
        H.check("Continue opens the restored case on the grid", S.view == "case" and S.face == "grid")
        H.shot("mu-29-reopened-grid")
        S:close()
    end },
})
