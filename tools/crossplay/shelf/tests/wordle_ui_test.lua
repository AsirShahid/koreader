-- UI test for Wordle in headless KOReader (does a real download of the public answer archive):
--   KO_DISPLAY=:114 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/wordle_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/wordle/core")
local Layout = require("shelf/items/wordle/layout")
local Store = require("shelf/lib/store")
local DataStorage = require("datastorage")

Store.clear("wordle")
for _i, f in ipairs({ "answers.dat", "words.dat" }) do
    os.remove(DataStorage:getSettingsDir() .. "/shelf/wordle/" .. f)
end

local S

local function tapKey(key)
    local w, h = S:bodySize()
    local L = S:gameLayout(w, h)
    local r
    if key == "ENTER" then r = Layout.enterRect(L.kb)
    elseif key == "DEL" then r = Layout.deleteRect(L.kb)
    else
        for row = 1, 3 do
            local i = Core.KEY_ROWS[row]:find(key, 1, true)
            if i then r = Layout.keyRect(L.kb, row, i) end
        end
    end
    H.tapBody(r.x + r.w / 2, r.y + r.h / 2)
end

local function typeWord(word)
    for i = 1, #word do tapKey(word:sub(i, i)) end
end

local function guess(word)
    typeWord(word)
    tapKey("ENTER")
end

-- A valid word, not the answer, that gives a mix of marks against `answer` (needs wants).
local function pickWord(answer, wants, used)
    for i = 0, S.word_count - 1 do
        local word = S.words:sub(i * 5 + 1, i * 5 + 5)
        if word ~= answer and not used[word] then
            local m = Core.score(word, answer)
            local has = { [Core.CORRECT] = false, [Core.PRESENT] = false, [Core.ABSENT] = false }
            for _j, x in ipairs(m) do has[x] = true end
            local ok = true
            for _j, want in ipairs(wants) do if not has[want] then ok = false end end
            if ok then used[word] = true return word end
        end
    end
end

local function anyOther(answer, used)
    for i = 0, S.word_count - 1 do
        local word = S.words:sub(i * 5 + 1, i * 5 + 5)
        if word ~= answer and not used[word] then used[word] = true return word end
    end
end

local today, used, today_answer

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        local ids = {}
        for _i, d in ipairs(shelf:items("games")) do ids[d.id] = true end
        H.check("Wordle is listed under Games", ids.wordle == true)
        shelf:showFolder("games")
    end },
    { 1, function()
        H.shot("wordle-00-games-shelf")
        H.closeDialogs()
        S = H.open("wordle")
        H.check("screen opened", S and S.item_id == "wordle")
        H.check("starts on the menu with no puzzles", S.view == "menu" and S:newestDay() < 0)
        H.shot("wordle-01-menu-empty")
        local w, h = S:bodySize()
        local L = S:menuLayout(w, h)
        H.tapBody(w / 2, 40)
        H.check("playing with no puzzles gives a message, not a crash", S.view == "menu")
        H.closeDialogs()
        H.tapBody(w / 2, L.rows_top + 2 * (L.row_h + L.gap) + L.row_h / 2)
    end },
    { 1, function()
        if S.busy or S:newestDay() < 0 then return "wait" end
        today = S:today()
        H.check("download produced answers up to today", S:newestDay() == today, tostring(S:newestDay()) .. " vs " .. tostring(today))
        H.check("the word list was downloaded", S.word_count == 14855, S.word_count)
        H.check("the skipped day was filled in", Core.answerFor(S.answers, 1992) ~= nil)
        H.check("no day is missing", #Core.missingDays(S.answers) == 0, #Core.missingDays(S.answers))
        H.check("files were cached", io.open(DataStorage:getSettingsDir() .. "/shelf/wordle/words.dat", "rb") ~= nil)
        H.shot("wordle-02-after-download")
        H.closeDialogs()
    end },
    { 0.8, function()
        S:refresh("full")
        H.shot("wordle-03-menu")
        local w = S:bodySize()
        H.tapBody(w / 2, 40)
        H.check("tapping the date opens today's game", S.view == "game" and S.game.day == today)
        today_answer = S.game.answer
        used = {}
        H.shot("wordle-04-game-start")
    end },
    { 0.4, function()
        typeWord("XXXXX")
        H.check("five taps type five letters", S.game:typed() == 5 and S.game.typing == "XXXXX")
        tapKey("ENTER")
        H.check("a non-word is rejected and stays in its row", S.message_text == "Not in the word list." and S.game:guesses() == 0)
        H.shot("wordle-05-not-a-word")
        for _i = 1, 3 do tapKey("DEL") end
        H.check("delete takes letters back", S.game:typed() == 2)
        tapKey("DEL") tapKey("DEL") tapKey("DEL")
        H.check("delete on an empty row does nothing", S.game:typed() == 0)
        -- Enter with fewer than five letters does nothing.
        typeWord("AB")
        tapKey("ENTER")
        H.check("short enter is ignored", S.game:guesses() == 0 and S.game:typed() == 2)
        tapKey("DEL") tapKey("DEL")
    end },
    { 0.4, function()
        local w1 = pickWord(today_answer, { Core.CORRECT, Core.PRESENT, Core.ABSENT }, used)
        H.check("found a guess with correct, present and absent letters", w1 ~= nil)
        guess(w1)
        H.check("first guess scored", S.game:guesses() == 1)
        local w2 = pickWord(today_answer, { Core.PRESENT, Core.ABSENT }, used) or anyOther(today_answer, used)
        guess(w2)
        local w3 = pickWord(today_answer, { Core.CORRECT, Core.ABSENT }, used) or anyOther(today_answer, used)
        guess(w3)
        H.check("three guesses in, game still open", S.game:guesses() == 3 and not S.game:over())
        H.shot("wordle-06-mid-game")
        -- Page keys: type with taps then use the page buttons for enter/delete.
        typeWord("AB")
        H.key("LPgBack")
        H.check("previous page key deletes a letter", S.game:typed() == 1)
        H.key("LPgBack")
    end },
    { 0.4, function()
        guess(today_answer)
        H.check("the answer wins in four", S.game.status == "won" and S.game:guesses() == 4)
        local rec = S.results[today]
        H.check("result recorded on the day", Core.resultValue(rec) == 4 and Core.onTheDay(rec), tostring(rec))
        local stats = Core.statsFor(S.results, today)
        H.check("record counts one win and a streak of one", stats.played == 1 and stats.won == 1 and stats.streak == 1 and stats.wins[4] == 1)
        H.check("status line shows the answer", tostring(S.status):find(today_answer, 1, true) ~= nil, S.status)
        H.shot("wordle-07-won")
    end },
    { 0.4, function()
        -- The keyboard is gone once the game is over: taps do nothing.
        local before = S.game:guesses()
        tapKey("A")
        H.check("no typing after the end", S.game:guesses() == before and S.game:typed() == 0)
        H.press("Archive")
        H.check("Archive opens the calendar on that month", S.view == "archive" and S.cal_month == 12 and S.cal_year == 2026)
        H.shot("wordle-08-archive")
    end },
    { 0.4, function()
        -- Play yesterday from the archive and lose it.
        local w, h = S:bodySize()
        local L = S:calLayout(w, h)
        local first = Core.dayIndex(2026, 12, 1)
        local lead = Core.weekday(first)
        local d = 8
        local i = lead + d - 1
        H.tapBody(L.gx + (i % 7) * L.cell + L.cell / 2, L.gy + math.floor(i / 7) * L.cell + L.cell / 2)
        H.check("tapping a day opens it", S.view == "game" and S.game.day == today - 1, tostring(S.game and S.game.day))
        used = {}
    end },
    { 0.4, function()
        local answer = S.game.answer
        for _i = 1, 6 do guess(anyOther(answer, used)) end
        H.check("six misses lose the game", S.game.status == "lost" and S.game:guesses() == 6)
        local rec = S.results[today - 1]
        H.check("a lost archive day is recorded but not on the day", Core.resultValue(rec) == Core.LOST and not Core.onTheDay(rec), tostring(rec))
        local stats = Core.statsFor(S.results, today)
        H.check("archive play does not touch the record", stats.played == 1 and stats.streak == 1)
        H.shot("wordle-09-lost")
    end },
    { 0.4, function()
        H.press("Next")
        H.check("Next opens the newest unfinished day", S.view == "game" and S.game.day == today - 2, tostring(S.game and S.game.day))
        used = {}
        local answer = S.game.answer
        guess(anyOther(answer, used))
        guess(anyOther(answer, used))
        H.check("two guesses made on the unfinished day", S.game:guesses() == 2)
        H.shot("wordle-10-in-progress")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("wordle-11-screen-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("wordle-12-rules")
        H.closeDialogs()
        H.key("Back")
        H.check("Back from a game returns to the menu", S.view == "menu")
        local w, h = S:bodySize()
        local L = S:menuLayout(w, h)
        H.tapBody(w / 2, L.rows_top + L.row_h / 2)
        H.check("How to play row opens the page", S.view == "howto")
        H.shot("wordle-13-howto")
        H.tapBody(100, 100)
        H.check("a tap leaves the page", S.view == "menu")
        H.shot("wordle-14-menu-with-record")
    end },
    { 0.5, function()
        S:close()
    end },
    { 0.8, function()
        local saved = Store.load("wordle")
        H.check("results and games saved on close", saved and saved.results and saved.games and saved.games[today - 2] ~= nil)
        S = H.open("wordle")
        H.check("reopened with the archive from cache", S:newestDay() == today and S.words ~= nil)
        H.check("results restored", Core.resultValue(S.results[today]) == 4 and Core.resultValue(S.results[today - 1]) == Core.LOST)
        H.check("menu shows today solved", S:menuState(today) == "Solved in 4", S:menuState(today))
        S:openDay(today - 2)
        H.check("an unfinished day resumes with its two guesses", S.game:guesses() == 2 and not S.game:over())
        H.shot("wordle-15-resumed")
        S:openDay(today)
        H.check("a finished day reopens finished", S.game:over() and S.game.status == "won")
        H.shot("wordle-16-finished-reopened")
    end },
    { 0.5, function()
        -- A failed download keeps the cache and says why.
        local Net = require("shelf/items/wordle/net")
        Net.get = function() return nil, "no network connection" end
        S:enterView("menu")
        S.busy = false
        S.answers = S.answers:sub(1, (today - 20) * 5) -- pretend the archive is far behind, to force a full fetch
        S:fetchPuzzles()
    end },
    { 0.8, function()
        if S.busy then return "wait" end
        H.check("a failed download shows a message", H.top() ~= S)
        H.shot("wordle-17-download-failed")
        H.closeDialogs()
    end },
})
