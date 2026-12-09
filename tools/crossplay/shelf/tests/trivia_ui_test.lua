-- UI test for Trivia in headless KOReader. By default the pack is copied from the porting run's download
-- folder; set TRIVIA_REAL_DOWNLOAD=1 to download the real pack (about 6.6 MB) through the screen instead.
--   [TRIVIA_REAL_DOWNLOAD=1] KO_DISPLAY=:114 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/trivia_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/trivia/core")
local Draw = require("shelf/lib/draw")
local Store = require("shelf/lib/store")
local DataStorage = require("datastorage")

local dir = DataStorage:getSettingsDir() .. "/shelf/trivia"
os.execute("mkdir -p '" .. dir .. "'")
Store.clear("trivia")
os.remove(dir .. "/pack.dat")
os.remove(dir .. "/pack.state")

local SEED = os.getenv("TRIVIA_SEED_PACK") or "/home/ubuntu/scratch/2026-12-09-verta-games/netdata/pack.dat"
local REAL = os.getenv("TRIVIA_REAL_DOWNLOAD") == "1"

local S

-- Buttons only know where they are once painted, so paint before pressing one.
local function press(text)
    require("ui/uimanager"):forceRePaint()
    return H.press(text)
end

local function tapOption(i)
    local w, h = S:bodySize()
    local L = S:optionLayout(w, h)
    H.tapBody(w / 2, L.top + (i - 1) * (L.opt_h + L.gap) + L.opt_h / 2)
end

local function tapMenu(which)
    local w, h = S:bodySize()
    local L = S:menuLayout(w, h)
    local y
    if which == "quiz" then y = L.top + L.card_h / 2
    elseif which == "solo" then y = L.top + L.card_h + L.gap + L.card_h / 2
    elseif which == "difficulty" then y = L.rows_top + L.row_h / 2
    elseif which == "settings" then y = L.rows_top + L.row_h + L.gap + L.row_h / 2 end
    H.tapBody(w / 2, y)
end

local function tapSetting(i)
    local m, row_h = Draw.S(14), Draw.S(70)
    local w = S:bodySize()
    H.tapBody(w / 2, m + (i - 1) * (row_h + Draw.S(5)) + row_h / 2)
end

local hidden_index, seen_before_close, hidden_before_close, cpu_worst = nil, 0, 0, 0
local function note_cpu() cpu_worst = math.max(cpu_worst, S.last_deal_cpu or 0) end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        local ids = {}
        for _i, d in ipairs(shelf:items("games")) do ids[d.id] = true end
        H.check("Trivia is listed under Games", ids.trivia == true)
        shelf:showFolder("games")
    end },
    { 1, function()
        H.shot("trivia-00-games-shelf")
        H.closeDialogs()
        S = H.open("trivia")
        H.check("screen opened", S and S.item_id == "trivia")
        H.check("with no pack it shows the no-questions notice", S.view == "notice" and S.pack == nil and S.notice.head == "No questions")
        H.shot("trivia-01-no-pack")
        if REAL then
            press("Get the questions")
        else
            os.execute("cp '" .. SEED .. "' '" .. dir .. "/pack.dat'")
            S.busy = false
            S:openPack()
            if S.pack then S:go("menu") end
        end
    end },
    { 1, function()
        if S.busy or not S.pack then return "wait" end
        H.check("a pack is on the device", S.pack ~= nil and S.pack:count() > 40000, S.pack and S.pack:count())
        if REAL then
            H.check("the downloaded pack is the published one", S.meta ~= nil and S.pack:count() == 49958, tostring(S.meta and S.meta.id))
            H.shot("trivia-02-after-download")
            press("Play")
        end
        H.check("the state file was created with one byte per question", S.state:count() == S.pack:count())
        H.check("on the menu", S.view == "menu")
        H.shot("trivia-03-menu")
    end },
    { 0.4, function()
        tapMenu("difficulty")
        H.check("tapping difficulty cycles to level 1", S.difficulty == 1)
        tapMenu("difficulty") tapMenu("difficulty")
        H.check("and on to level 3", S.difficulty == 3)
        H.shot("trivia-04-menu-level-3")
        tapMenu("quiz")
        H.check("Quizmaster deals a question", S.view == "quizmaster" and S.q ~= nil and not S.revealed)
        H.check("at the chosen level", S.q.difficulty == 3, S.q and S.q.difficulty)
        note_cpu()
        H.shot("trivia-05-quizmaster-clue")
    end },
    { 0.4, function()
        press("Reveal")
        H.check("Reveal turns the answer over", S.revealed == true)
        H.shot("trivia-06-quizmaster-answer")
    end },
    { 0.4, function()
        local before = S.qindex
        press("Next")
        H.check("Next deals a different question", S.qindex ~= before and S.q ~= nil and not S.revealed)
        note_cpu()
        H.check("served questions are marked seen", S.state:seenCount() >= 2, S.state:seenCount())
        press("Reveal")
    end },
    { 0.4, function()
        hidden_index = S.qindex
        press("Hide")
        H.check("Hide shows the hidden notice", S.view == "notice" and S.notice.head == "Hidden")
        H.check("the question is flagged", S.state:isFlagged(hidden_index) and S.state:flaggedCount() == 1)
        H.shot("trivia-07-hidden-notice")
        press("Why?")
        H.check("Why? opens the reason list", S.view == "reason")
        H.shot("trivia-08-reasons")
        local rows = S:reasonRowsList()
        H.check("quizmaster list hides the options reason", #rows == 9, #rows)
        local w = S:bodySize()
        H.tapBody(w / 2, Draw.S(14) + Draw.S(23))
        H.check("choosing a reason records it and returns to the notice", S.view == "notice" and S.reports[tostring(hidden_index)] == 1, tostring(S.reports[tostring(hidden_index)]))
    end },
    { 0.4, function()
        press("Undo")
        H.check("Undo brings the question back", not S.state:isFlagged(hidden_index) and S.state:flaggedCount() == 0 and S.reports[tostring(hidden_index)] == nil)
        H.check("and deals the next one in quizmaster", S.view == "quizmaster")
        press("Reveal")
    end },
    { 0.4, function()
        hidden_index = S.qindex
        press("Hide")
        press("Next question")
        H.check("hiding then continuing keeps the question hidden", S.state:isFlagged(hidden_index) and S.view == "quizmaster" and S.qindex ~= hidden_index)
        H.check("report kept with no reason (a report with no reason is still a report)", S.reports[tostring(hidden_index)] == 0)
        press("End")
        H.check("End in quizmaster returns to the menu", S.view == "menu")
    end },
    { 0.4, function()
        -- Solo at level 5: options, score, round over.
        tapMenu("difficulty") tapMenu("difficulty") -- 3 -> 4 -> 5
        H.check("level 5 chosen", S.difficulty == 5)
        tapMenu("solo")
        H.check("solo deals a question with four options", S.view == "solo" and S.choices ~= nil and #S.choices.option == 4)
        H.check("at level 5", S.q.difficulty == 5)
        note_cpu()
        H.shot("trivia-09-solo-question")
        local right = S.choices.correct
        tapOption(right)
        H.check("tapping the right option scores it", S.chosen == right and S.score.asked == 1 and S.score.right == 1)
        H.check("status line shows the score", tostring(S.status):find("1/1", 1, true) ~= nil, S.status)
        H.shot("trivia-10-solo-right")
    end },
    { 0.4, function()
        local before = S.chosen
        tapOption(before == 1 and 2 or 1)
        H.check("a second tap after answering does nothing", S.chosen == before and S.score.asked == 1)
        press("Next")
        H.check("Next deals another solo question", S.chosen == nil and S.choices ~= nil)
        note_cpu()
        local wrong = S.choices.correct == 1 and 2 or 1
        tapOption(wrong)
        H.check("a wrong option is scored as a miss", S.chosen == wrong and S.score.asked == 2 and S.score.right == 1)
        H.shot("trivia-11-solo-wrong")
    end },
    { 0.4, function()
        S.difficulty = 0
        for _i = 1, 3 do
            press("Next")
            note_cpu()
            tapOption(S.choices.correct)
        end
        H.check("five questions answered, four right", S.score.asked == 5 and S.score.right == 4, S.score.right .. "/" .. S.score.asked)
        press("End")
        H.check("End in solo shows the round summary", S.view == "notice" and S.notice.head == "Round over" and S.notice.body == "You got 4 of 5.", tostring(S.notice and S.notice.body))
        H.shot("trivia-12-round-over")
        press("Back to menu")
        H.check("back on the menu", S.view == "menu")
    end },
    { 0.4, function()
        tapMenu("solo")
        tapOption(S.choices.correct)
        press("Hide")
        press("Why?")
        H.check("solo reason list has the options reason", #S:reasonRowsList() == 10, #S:reasonRowsList())
        H.shot("trivia-13-reasons-solo")
        press("No reason")
        H.check("No reason returns to the notice", S.view == "notice")
        press("Next question")
        H.check("and continues in solo", S.view == "solo" and S.choices ~= nil)
        press("End")
        press("Back to menu")
        hidden_before_close = S.state:flaggedCount()
        H.check("two questions are hidden now", hidden_before_close == 2, hidden_before_close)
    end },
    { 0.4, function()
        tapMenu("settings")
        H.check("Settings opens", S.view == "settings")
        H.shot("trivia-14-settings")
        tapSetting(1)
        H.check("the US switch turns on", S.us == true)
        H.shot("trivia-15-settings-us-on")
        tapSetting(1)
        H.check("and off again", S.us == false)
        S.us = true
        S:save()
    end },
    { 0.4, function()
        -- Check for a newer pack: a real fetch of the manifest (about 90 bytes).
        tapSetting(2)
    end },
    { 1, function()
        if S.busy then return "wait" end
        H.check("the pack check ends on a notice", S.view == "notice", S.view)
        local head = S.notice and S.notice.head
        H.check("the pack on this device is up to date", head == "Up to date", tostring(head))
        H.check("the build is now known", S.meta ~= nil and S.meta.id == "a17435136122", S.meta and S.meta.id)
        H.shot("trivia-16-sync")
        press("Back")
        H.check("Back returns to settings", S.view == "settings")
    end },
    { 0.4, function()
        -- No network: a message, not an error.
        local Net = require("shelf/items/trivia/net")
        Net.get = function() return nil, "no network connection" end
        S:sync()
    end },
    { 1, function()
        if S.busy then return "wait" end
        H.check("an unreachable manifest reads as not checked", S.view == "notice" and S.notice.head == "Not checked", S.notice and S.notice.head)
        H.shot("trivia-17-sync-offline")
        press("Back")
    end },
    { 0.4, function()
        tapSetting(3)
        H.check("Show them all again unhides everything", S.state:flaggedCount() == 0 and next(S.reports) == nil)
        S:go("menu")
        tapMenu("quiz")
        press("Reveal")
        press("Hide")
        press("Next question")
        press("Reveal")
        press("Hide")
        press("Next question")
        hidden_before_close = S.state:flaggedCount()
        H.check("two hidden before closing", hidden_before_close == 2, hidden_before_close)
        seen_before_close = S.state:seenCount()
        S.difficulty = 2
        press("End")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("trivia-18-screen-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("trivia-19-rules")
        H.closeDialogs()
        H.check("question deals stayed fast (worst " .. string.format("%.3f", cpu_worst) .. " s CPU)", cpu_worst < 0.3)
        S:close()
    end },
    { 0.8, function()
        local saved = Store.load("trivia")
        H.check("settings saved on close", saved and saved.difficulty == 2 and saved.us == true)
        S = H.open("trivia")
        H.check("reopened on the menu with the pack", S.view == "menu" and S.pack ~= nil)
        H.check("the seen count came back", S.state:seenCount() == seen_before_close, S.state:seenCount() .. " vs " .. seen_before_close)
        H.check("hidden questions came back", S.state:flaggedCount() == hidden_before_close)
        H.check("difficulty and US switch came back", S.difficulty == 2 and S.us == true)
        H.check("the build id came back", S.meta ~= nil)
        H.shot("trivia-20-reopened")
        -- A state file of the wrong length (a replaced pack) is replaced by a fresh one.
        S:closeFiles()
        local fh = io.open(dir .. "/pack.state", "wb")
        fh:write(string.rep("\3", 100))
        fh:close()
        H.check("the pack still opens when its state file has the wrong length", S:openPack() and S.state:seenCount() == 0 and S.state:flaggedCount() == 0)
        H.check("the stale state was replaced by a fresh file of the right size", S.state:count() == S.pack:count())
    end },
    { 0.4, function()
        -- A failed download keeps the pack and says so.
        local Net = require("shelf/items/trivia/net")
        Net.download = function() return nil, "no network connection" end
        S:go("menu")
        S.busy = false
        S:fetchPack()
    end },
    { 1, function()
        if S.busy then return "wait" end
        H.check("a failed download keeps the pack and shows a notice", S.pack ~= nil and S.view == "notice" and S.notice.head == "No answer", tostring(S.notice and S.notice.head))
        H.shot("trivia-21-download-failed")
    end },
})
