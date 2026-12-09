-- UI test for Connections in headless KOReader (does one real download of the public archive):
--   KO_DISPLAY=:114 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/connections_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/connections/core")
local Store = require("shelf/lib/store")
local DataStorage = require("datastorage")

Store.clear("connections")
os.remove(DataStorage:getSettingsDir() .. "/shelf/connections/connections.txt")

local S

local function tileCenter(i)
    local w, h = S:bodySize()
    local L = S:boardLayout(w, h)
    local revealed = S.game:revealedCount()
    local col = (i - 1) % 4
    local row = revealed + math.floor((i - 1) / 4)
    return L.margin + col * (L.tile_w + L.gap) + L.tile_w / 2, L.top + row * (L.row_h + L.gap) + L.row_h / 2
end

local function tapTile(i)
    local x, y = tileCenter(i)
    H.tapBody(x, y)
end

-- Taps the four tiles of `group` (1..4).
local function tapGroup(group)
    local picks = {}
    for i = 1, S.game.tiles do
        if S.game:tileGroup(i) == group then picks[#picks + 1] = i end
    end
    for _i, i in ipairs(picks) do tapTile(i) end
end

-- Taps `count` tiles of `group` and fills up to four with others (a miss).
local function tapMixed(group, count)
    local taken = 0
    for i = 1, S.game.tiles do
        if taken < count and S.game:tileGroup(i) == group then tapTile(i) taken = taken + 1 end
    end
    for i = 1, S.game.tiles do
        if S.game.selected < 4 and S.game:tileGroup(i) ~= group and not S.game:isSelected(i) then tapTile(i) end
    end
end

local function calCellCenter(date)
    local w, h = S:bodySize()
    local L = S:calLayout(w, h)
    local y, m, d = Core.splitDate(date)
    local lead = Core.dayOfWeek(y * 10000 + m * 100 + 1)
    local i = lead + d - 1
    return L.gx + (i % 7) * L.cell + L.cell / 2, L.gy + math.floor(i / 7) * L.cell + L.cell / 2
end

local today_puzzle_date, played_date, lost_date

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local ids = {}
        for _i, d in ipairs(shelf:items("games")) do ids[d.id] = true end
        H.check("Connections is listed under Games", ids.connections == true)
        shelf:showFolder("games")
    end },
    { 1, function()
        H.shot("conn-00-games-shelf")
        H.closeDialogs()
        S = H.open("connections")
        H.check("screen opened", S and S.item_id == "connections")
        H.check("starts on the menu with no puzzles", S.view == "menu" and S.index == nil)
        H.shot("conn-01-menu-empty")
    end },
    { 0.5, function()
        -- Tap the Archive row with no puzzles: a clear message, no crash.
        local w, h = S:bodySize()
        local L = S:menuLayout(w, h)
        H.tapBody(w / 2, L.rows_top + L.row_h + L.gap + L.row_h / 2)
        H.check("archive with no puzzles stays on the menu", S.view == "menu")
        H.shot("conn-02-no-puzzles-message")
        H.closeDialogs()
    end },
    { 0.5, function()
        -- Real download through the Get puzzles row.
        local w, h = S:bodySize()
        local L = S:menuLayout(w, h)
        H.tapBody(w / 2, L.rows_top + 2 * (L.row_h + L.gap) + L.row_h / 2)
    end },
    { 1, function()
        if S.busy or not S.index then return "wait" end
        H.check("download produced an archive", S.index ~= nil and S.index:count() > 1100, S.index and S.index:count())
        H.check("newest puzzle is today's", S.index:lastDate() >= 20261209, S.index and S.index:lastDate())
        local cache = io.open(DataStorage:getSettingsDir() .. "/shelf/connections/connections.txt", "rb")
        H.check("archive cached on disk", cache ~= nil)
        if cache then cache:close() end
        H.shot("conn-03-after-download")
        H.closeDialogs()
    end },
    { 0.8, function()
        S:refresh("full")
        today_puzzle_date = S:newestDate()
        H.shot("conn-04-menu-with-puzzles")
        H.check("menu says not started", select(3, S:menuState()) == "Not started")
    end },
    { 0.5, function()
        -- Archive calendar.
        local w, h = S:bodySize()
        local L = S:menuLayout(w, h)
        H.tapBody(w / 2, L.rows_top + L.row_h + L.gap + L.row_h / 2)
        H.check("Archive row opens the calendar", S.view == "archive")
        H.check("calendar starts on today's month", S.cal_year == 2026 and S.cal_month == 12, tostring(S.cal_year) .. "-" .. tostring(S.cal_month))
        H.shot("conn-05-archive-dec")
    end },
    { 0.5, function()
        -- Month stepping with the buttons.
        local w, h = S:bodySize()
        local L = S:calLayout(w, h)
        local b
        for _i, x in ipairs(S:calButtons(w, L)) do if x.id == "month-" then b = x end end
        H.tapBody(b.x + b.w / 2, b.y + b.h / 2)
        H.check("month back button steps to November", S.cal_month == 11 and S.cal_year == 2026)
        for _i, x in ipairs(S:calButtons(w, L)) do if x.id == "year-" then b = x end end
        H.tapBody(b.x + b.w / 2, b.y + b.h / 2)
        H.check("year back button steps to 2025", S.cal_year == 2025 and S.cal_month == 11)
        H.tapBody(L.margin + 40, L.foot_y + L.foot_h / 2)
        H.check("Today button returns to this month", S.cal_year == 2026 and S.cal_month == 12)
        -- Go back to a month with a puzzle on a known date and play it: 2023-06-12 is puzzle 1.
        S.cal_year, S.cal_month = 2023, 6
        S:refresh()
    end },
    { 0.4, function()
        local x, y = calCellCenter(20230612)
        H.shot("conn-06-archive-jun-2023")
        H.tapBody(x, y)
        H.check("tapping a date opens that puzzle", S.view == "board" and S.puzzle.date == 20230612, S.view)
        H.check("the first puzzle is the original one", S.puzzle.groups[1].name == "WET WEATHER")
        played_date = 20230612
        H.shot("conn-07-board-start")
    end },
    { 0.4, function()
        -- Select and clear.
        tapGroup(1)
        H.check("four tiles selected", S.game.selected == 4)
        H.shot("conn-08-four-selected")
        H.press("Clear")
        H.check("Clear lets go of the picks", S.game.selected == 0)
        -- Submit with fewer than four.
        tapTile(1)
        H.press("Submit")
        H.check("submit with one pick is refused politely", S.game.mistakes == 0 and S.toast == "Pick four words first", S.toast)
        H.press("Clear")
        -- One away.
        tapMixed(2, 3)
        H.press("Submit")
        H.check("three of four reads as one away", S.toast == "One away" and S.game.mistakes == 1, tostring(S.toast))
        H.shot("conn-09-one-away")
        -- The same four again costs nothing.
        local before = S.game.mistakes
        H.press("Clear")
        tapMixed(2, 3)
        H.press("Submit")
        H.check("a repeat costs no mistake", S.game.mistakes == before and S.toast == "Already guessed", tostring(S.toast))
        H.press("Clear")
        -- Shuffle keeps the same words.
        local words = {}
        for i = 1, 16 do words[#words + 1] = S.game:tileWord(i) end
        table.sort(words)
        local first = S.game:tileWord(1) .. S.game:tileWord(2) .. S.game:tileWord(3)
        H.press("Shuffle")
        local after = {}
        for i = 1, 16 do after[#after + 1] = S.game:tileWord(i) end
        table.sort(after)
        H.check("shuffle keeps the same sixteen words", table.concat(words, ",") == table.concat(after, ","))
        H.check("shuffle changes the order", first ~= S.game:tileWord(1) .. S.game:tileWord(2) .. S.game:tileWord(3))
    end },
    { 0.4, function()
        tapGroup(3)
        H.press("Submit")
        H.check("first group solved", S.game.solved == 1 and S.game.tiles == 12)
        tapGroup(1)
        H.press("Submit")
        H.check("second group solved", S.game.solved == 2 and S.game.tiles == 8)
        H.shot("conn-10-two-solved")
    end },
    { 0.4, function()
        tapGroup(2)
        H.press("Submit")
        tapGroup(4)
        H.press("Submit")
        H.check("game won with one mistake", S.game.result == "won" and S.game.mistakes == 1, S.game.result)
        local rec = S:recordFor(played_date)
        H.check("result recorded once", rec.played and not rec.lost and rec.mistakes == 1)
        H.check("a finished game offers Back to list", S.view == "board")
        H.shot("conn-11-won")
    end },
    { 0.4, function()
        H.press("Back to list")
        H.check("Back to list returns to the menu", S.view == "menu")
        -- Play a puzzle and lose it: 2023-06-13.
        local i = S.index:indexOfDate(20230613)
        S:startPuzzle(i)
        lost_date = 20230613
        H.check("second puzzle opens", S.view == "board" and S.puzzle.date == lost_date)
    end },
    { 0.4, function()
        -- Four different wrong guesses lose. Pick two tiles each from two groups, varying the pair.
        local plans = { { 1, 1, 2, 1 }, { 1, 2, 2, 2 }, { 3, 1, 4, 1 }, { 3, 2, 4, 2 } }
        for _i, plan in ipairs(plans) do
            S.game:deselectAll()
            local taken = { [plan[1]] = 0, [plan[3]] = 0 }
            local skip = { [plan[1]] = plan[2] - 1, [plan[3]] = plan[4] - 1 }
            for t = 1, S.game.tiles do
                local g = S.game:tileGroup(t)
                if taken[g] ~= nil and taken[g] < 2 then
                    if skip[g] > 0 then skip[g] = skip[g] - 1 else tapTile(t) taken[g] = taken[g] + 1 end
                end
            end
            H.press("Submit")
        end
        H.check("four wrong guesses lose", S.game.result == "lost", S.game.result .. " m" .. S.game.mistakes)
        H.check("loss recorded", S:recordFor(lost_date).lost == true)
        H.shot("conn-12-lost-reveal")
    end },
    { 0.4, function()
        H.press("Back to list")
        H.shot("conn-13-menu-with-record")
        local sum = Core.summarise(S.results, Core.resultIndex(S:menuState().date))
        H.check("record counts two played games", sum.played == 2, sum.played)
    end },
    { 0.4, function()
        -- Leave a game half way through and come back.
        local i = S.index:indexOnOrBefore(Core.today())
        S:startPuzzle(i)
        H.check("today's puzzle opens", S.view == "board" and S.puzzle.date <= Core.today())
    end },
    { 0.4, function()
        tapGroup(2)
        H.press("Submit")
        tapMixed(1, 2)
        H.press("Submit")
        H.check("one solved and one mistake in today's puzzle", S.game.solved == 1 and S.game.mistakes == 1,
            string.format("solved %d mistakes %d toast %s", S.game.solved, S.game.mistakes, tostring(S.toast)))
        today_puzzle_date = S.puzzle.date
        H.shot("conn-14-mid-game")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("conn-15-screen-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("conn-16-rules")
        H.closeDialogs()
        -- Back button goes back one view, a second one closes.
        H.key("Back")
        H.check("Back from the board returns to the menu", S.view == "menu")
    end },
    { 0.5, function()
        local w, h = S:bodySize()
        local L = S:menuLayout(w, h)
        H.tapBody(w / 2, L.rows_top + L.row_h / 2)
        H.check("How to play row opens the page", S.view == "howto")
        H.shot("conn-17-howto")
        H.tapBody(200, 200)
        H.check("tap leaves the how-to page", S.view == "menu")
        H.shot("conn-18-menu-in-progress")
    end },
    { 0.5, function()
        -- (a Back key on the menu closes the screen; closing is called directly so the key release
        -- does not fall through to the file manager's own exit prompt)
        S:close()
    end },
    { 0.8, function()
        local saved = Store.load("connections")
        H.check("state saved on close", saved and saved.results and next(saved.results) ~= nil and saved.games ~= nil)
        H.check("in-progress game saved", saved.games[tostring(today_puzzle_date)] ~= nil and saved.games[tostring(today_puzzle_date)].mistakes == 1)
        S = H.open("connections")
        H.check("reopened screen has the archive from cache", S.index ~= nil and S.index:count() > 1100)
        H.check("results restored", S:recordFor(20230612).played and S:recordFor(20230613).lost)
        H.check("menu says in progress", select(3, S:menuState()) == "In progress", tostring(select(3, S:menuState())))
        H.shot("conn-19-reopened-menu")
        S:startPuzzle(S.index:indexOfDate(today_puzzle_date))
        H.check("resumed board has the solved group and the mistake", S.game.solved == 1 and S.game.mistakes == 1 and S.game.tiles == 12)
        H.shot("conn-20-resumed")
        -- The finished game from the archive shows its result and cannot be replayed.
        S:startPuzzle(S.index:indexOfDate(20230612))
        H.check("a finished puzzle reopens as finished", S.game.result == "won")
        H.shot("conn-21-finished-reopened")
    end },
    { 0.5, function()
        -- Offline behaviour: an unreachable archive must give a message, not an error.
        local Net = require("shelf/items/connections/net")
        local body, err = Net.get("http://127.0.0.1:9/nothing", 2, 4)
        H.check("an unreachable host returns an error string", body == nil and type(err) == "string", tostring(err))
        local old = Net.get
        Net.get = function() return nil, "no network connection" end
        S:enterView("menu")
        S.busy = false
        S:fetchArchive()
    end },
    { 0.8, function()
        if S.busy then return "wait" end
        H.check("failed download keeps the cache", S.index ~= nil and S.index:count() > 1100)
        H.check("failed download shows a message", H.top() ~= S, tostring(H.top()))
        H.shot("conn-22-download-failed")
        H.closeDialogs()
    end },
})
