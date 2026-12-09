-- UI test for Minesweeper in headless KOReader.
--   KO_DISPLAY=:104 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/minesweeper_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local bit = require("bit")
local Core = require("shelf/items/minesweeper/core")
local Store = require("shelf/lib/store")

Store.clear("minesweeper")
local S
local saved_pack, saved_best

local function L()
    local w, h = S:bodySize()
    return S:layout(w, h)
end

local function centre(c, r)
    local l = L()
    return l.bx + (c + 0.5) * l.cell, l.by + (r + 0.5) * l.cell
end

local function tapCell(c, r) local x, y = centre(c, r); H.tapBody(x, y) end
local function holdCell(c, r) local x, y = centre(c, r); H.holdBody(x, y) end

local function has(c, r, flag) return bit.band(S.game.cell[c][r], flag) ~= 0 end

local function eachCell(fn)
    local g = S.game
    for c = 0, g.cols - 1 do for r = 0, g.rows - 1 do fn(c, r) end end
end

-- A mine cell, a covered safe cell.
local function findMine()
    local f
    eachCell(function(c, r) if not f and has(c, r, Core.MINE) and not has(c, r, Core.FLAGGED) then f = { c, r } end end)
    return f
end

local function findCovered()
    local f
    eachCell(function(c, r) if not f and not has(c, r, Core.MINE) and not has(c, r, Core.REVEALED) and not has(c, r, Core.FLAGGED) then f = { c, r } end end)
    return f
end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local found = false
        for _i, d in ipairs(shelf:items("games")) do if d.id == "minesweeper" then found = true end end
        H.check("Minesweeper is listed under Games", found)
        shelf:showFolder("games")
    end },
    { 1, function()
        H.shot("ms-00-games-shelf")
        H.closeDialogs()
        S = H.open("minesweeper")
        H.check("screen opened", S and S.item_id == "minesweeper")
        H.check("starts on the Classic board, 8 x 10 with 10 mines", S.game.cols == 8 and S.game.rows == 10 and S.game.mines == 10 and S.game.status == "fresh")
        H.shot("ms-01-start")
    end },
    { 0.5, function()
        -- Every size must give tappable cells (at least ~60 px) on the 1072 px wide screen.
        local original = S.game
        for _i, size in ipairs(Core.SIZES) do
            S.game = Core.new(size.cols, size.rows, size.mines, 1)
            H.check(size.name .. " cells are at least 60 px", L().cell >= 60, L().cell)
        end
        S.game = original
        -- First tap: always safe, always floods.
        tapCell(4, 5)
        H.check("first tap starts the game", S.game.status == "playing")
        H.check("first tap is safe", not has(4, 5, Core.MINE) and has(4, 5, Core.REVEALED))
        H.check("ten mines were laid", (function() local n = 0 eachCell(function(c, r) if has(c, r, Core.MINE) then n = n + 1 end end) return n end)() == 10)
        H.check("the first tap opened an area", Core.revealedCount(S.game) > 1, Core.revealedCount(S.game))
        H.shot("ms-02-first-tap")
    end },
    { 0.5, function()
        -- Flags: hold, and flag mode.
        local t = findMine()
        holdCell(t[1], t[2])
        H.check("holding a covered cell plants a flag", has(t[1], t[2], Core.FLAGGED))
        H.check("the counter drops", Core.minesRemaining(S.game) == 9)
        tapCell(t[1], t[2])
        H.check("a flagged cell cannot be dug", has(t[1], t[2], Core.FLAGGED) and not has(t[1], t[2], Core.REVEALED) and S.game.status == "playing")
        holdCell(t[1], t[2])
        H.check("holding again lifts the flag", not has(t[1], t[2], Core.FLAGGED))
        -- Flag mode via the pill, then via the button.
        local l = L()
        H.tapBody(l.bx + l.bw - l.pill_w / 2, l.strip_y + l.strip / 2)
        H.check("tapping the DIG pill switches to flag mode", S.flag_mode == true)
        tapCell(t[1], t[2])
        H.check("in flag mode a tap plants a flag", has(t[1], t[2], Core.FLAGGED))
        H.shot("ms-03-flag-mode")
        H.press("Flag mode")
        H.check("the Flag mode button switches back", S.flag_mode == false)
        -- Page keys: cursor, then Dig / flag.
        H.key("LPgFwd")
        H.check("page key puts a cursor on the board", S.cursor ~= nil and S.cursor[1] == 0 and S.cursor[2] == 0, S.cursor and (S.cursor[1] .. "," .. S.cursor[2]) or "nil")
        H.key("LPgBack")
        H.check("previous page key wraps to the last cell", S.cursor[1] == 7 and S.cursor[2] == 9)
        -- Put the cursor on a covered safe cell.
        local cov = findCovered()
        S.cursor = { cov[1], cov[2] }
        H.press("Dig / flag")
        H.check("Dig / flag acts on the cursor", has(cov[1], cov[2], Core.REVEALED))
        S.cursor = nil
    end },
    { 0.5, function()
        -- Chord: flag every mine next to a revealed number, tap the number.
        local g = S.game
        local target
        for c = 0, g.cols - 1 do
            for r = 0, g.rows - 1 do
                if not target and has(c, r, Core.REVEALED) and Core.neighbouringMines(g, c, r) > 0 then
                    local covered = 0
                    for dc = -1, 1 do for dr = -1, 1 do
                        if not (dc == 0 and dr == 0) and Core.inside(g, c + dc, r + dr) and not has(c + dc, r + dr, Core.REVEALED) and not has(c + dc, r + dr, Core.MINE) then covered = covered + 1 end
                    end end
                    if covered > 0 then target = { c, r } end
                end
            end
        end
        if target then
            local c, r = target[1], target[2]
            for dc = -1, 1 do for dr = -1, 1 do
                local cc, rr = c + dc, r + dr
                if Core.inside(g, cc, rr) and has(cc, rr, Core.MINE) and not has(cc, rr, Core.FLAGGED) then holdCell(cc, rr) end
            end end
            local before = Core.revealedCount(g)
            tapCell(c, r)
            H.check("tapping a satisfied number chords", Core.revealedCount(g) > before and S.game.status ~= "lost", Core.revealedCount(g) - before)
        else
            H.check("found a number to chord", false)
        end
        H.shot("ms-04-after-chord")
    end },
    { 0.5, function()
        -- Win: dig every safe cell by tapping. The clock counts pauses of up to 30 s.
        S.stamp = os.time() - 12
        local guard = 0
        while S.game.status == "playing" and guard < 500 do
            guard = guard + 1
            local f = findCovered()
            if not f then break end
            tapCell(f[1], f[2])
        end
        H.check("clearing every safe cell wins", S.game.status == "won", S.game.status)
        H.check("the clock counted the time", S.elapsed >= 12, S.elapsed)
        local st = S.stats.classic
        H.check("win and best time are recorded", st and st.wins == 1 and st.best ~= nil and st.best >= 12, st and tostring(st.best))
        H.shot("ms-05-won")
        local l = L()
        H.tapBody(l.bx + l.bw / 2, l.capsule_y + l.capsule / 2)
    end },
    { 0.8, function()
        H.shot("ms-06-result-win")
        H.check("tapping the capsule opens the result", H.top() ~= S)
        H.press("Play again")
    end },
    { 0.5, function()
        H.check("Play again deals a fresh board", S.game.status == "fresh" and Core.revealedCount(S.game) == 0)
        -- Loss: plant one wrong flag, open a mine.
        tapCell(1, 1)
        local cov = findCovered()
        local wrong = findCovered()
        holdCell(wrong[1], wrong[2])
        H.check("a wrong flag is planted", has(wrong[1], wrong[2], Core.FLAGGED))
        local m = findMine()
        tapCell(m[1], m[2])
        H.check("opening a mine loses", S.game.status == "lost")
        H.check("loss is recorded", S.stats.classic.losses == 1)
        H.check("the struck mine is remembered", S.game.struck and S.game.struck[1] == m[1] and S.game.struck[2] == m[2])
        tapCell(wrong[1], wrong[2])
        H.check("a settled board accepts no more taps", has(wrong[1], wrong[2], Core.FLAGGED) and not has(wrong[1], wrong[2], Core.REVEALED))
        H.shot("ms-07-lost")
        local l = L()
        H.tapBody(l.bx + l.bw / 2, l.capsule_y + l.capsule / 2)
    end },
    { 0.8, function()
        H.shot("ms-08-result-loss")
        H.press("Choose a size")
    end },
    { 0.8, function()
        H.shot("ms-09-sizes")
        H.press("Large: 12 x 16, 30 mines")
    end },
    { 0.5, function()
        H.check("Large board dealt", S.game.cols == 12 and S.game.rows == 16 and S.game.mines == 30 and S.size_id == "large")
        tapCell(6, 8)
        H.check("Large: first tap safe", S.game.status == "playing" and not has(6, 8, Core.MINE))
        for _i = 1, 4 do
            local m = findMine()
            if m then holdCell(m[1], m[2]) end
        end
        H.shot("ms-10-large")
        H.check("Large cells are tappable size", L().cell >= 60, L().cell)
        -- Change to Medium and leave a game half played for the resume check.
        S:newGame("medium")
        tapCell(5, 6)
        local m = findMine()
        holdCell(m[1], m[2])
        S.elapsed = 33
        saved_pack = Core.pack(S.game)
        saved_best = S.stats.classic.best
        H.shot("ms-11-medium")
        S:close()
    end },
    { 0.5, function()
        local saved = Store.load("minesweeper")
        H.check("state saved on close", saved and saved.game and saved.stats and saved.size == "medium")
        S = H.open("minesweeper")
        H.check("reopened on the same size", S.size_id == "medium" and S.game.cols == 10 and S.game.rows == 13)
        local now = Core.pack(S.game)
        local same = now.status == saved_pack.status and now.rng == saved_pack.rng and #now.cells == #saved_pack.cells
        for i = 1, #now.cells do if now.cells[i] ~= saved_pack.cells[i] then same = false end end
        H.check("the board (mines, flags, opened cells) comes back exactly", same)
        H.check("the clock resumes", S.elapsed >= 33 and S.elapsed < 40, S.elapsed)
        H.check("records came back", S.stats.classic and S.stats.classic.best == saved_best and S.stats.classic.losses == 1)
        H.shot("ms-12-reopened")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("ms-13-menu")
        H.closeDialogs()
        S:showRecords()
    end },
    { 0.8, function()
        H.shot("ms-14-records")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("ms-15-rules")
        H.closeDialogs()
        -- Small board: a quick perfect win, then check records for that size.
        S:newGame("small")
        tapCell(3, 4)
        local guard = 0
        while S.game.status == "playing" and guard < 200 do
            guard = guard + 1
            local f = findCovered()
            if not f then break end
            tapCell(f[1], f[2])
        end
        H.check("Small board can be won", S.game.status == "won")
        H.check("per-size record kept", S.stats.small and S.stats.small.wins == 1 and S.stats.classic.wins == 1)
        H.shot("ms-16-small-won")
    end },
})
