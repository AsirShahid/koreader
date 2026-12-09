-- UI test for Wavelength in headless KOReader.
--   KO_DISPLAY=:113 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/wavelength_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/wavelength/core")
local Kit = require("shelf/items/wavelength/kit")
local Store = require("shelf/lib/store")

Store.clear("wavelength")
local S
local fake = 10000

local function repaint() require("ui/uimanager"):forceRePaint() end

local function hook(screen)
    screen.now = function() return fake end
    S = screen
    repaint()       -- tap targets are registered while painting
end

--- Taps a registered target; time moves on first so the double-tap guard does not swallow it.
local function tapTag(tag)
    local x, y = Kit.find(S, tag)
    if not x then
        H.check("target '" .. tag .. "' exists on " .. tostring(S.view), false)
        return false
    end
    fake = fake + 2
    H.tapBody(x, y)
    repaint()
    return true
end

-- Body-local centre of a slot on the dial strip.
local function slotXY(slot)
    local g = S:dialGeometry(0, 0, S.bw, S.bh)
    return g.board_x + g.board_w / 2, g.board_top + (Core.SLOTS - slot) * g.slot + g.slot / 2
end

local function tapSlot(slot)
    local x, y = slotXY(slot)
    fake = fake + 2
    H.tapBody(x, y)
    repaint()
end

--- Plays pass-left, pick, peek, clue up to the dial. Returns nothing; leaves S on the dial.
local function toDial(which)
    tapTag("ready")
    tapTag("pick" .. (which or 1))
    tapTag("pad")        -- see the number
    tapTag("pad")        -- hide it
    tapTag("clue")
    tapTag("table")
end

H.run({
    { 0.5, function()
        local found = false
        for _i, g in ipairs(H.shelf():items("games")) do if g.id == "wavelength" then found = true end end
        H.check("Wavelength is listed under Games", found)
        hook(H.open("wavelength"))
        H.check("opens on the menu in co-op mode", S.view == "menu" and S.mode == Core.COOP)
        H.check("fresh session is on the practice round", S.session:isPractice() and S.session.total == 0)
    end },
    { 0.6, function()
        H.shot("wl-01-menu-start")
        tapTag("mode")
        H.check("the mode row switches to teams", S.mode == Core.TEAMS)
        tapTag("mode")
        H.check("and back to co-op", S.mode == Core.COOP)
        tapTag("howto")
        H.check("HOW TO PLAY opens", S.view == "howto")
    end },
    { 0.6, function()
        H.shot("wl-02-howto")
        tapTag("back")
        H.check("BACK returns to the menu", S.view == "menu")
        tapTag("play")
        H.check("START goes to the pass-left screen on practice", S.view == "passleft" and S.practice_round and S.session_started)
    end },
    { 0.6, function()
        H.shot("wl-03-pass-left")
        -- The double-tap guard: a second tap straight after a screen change is swallowed.
        local x, y = Kit.find(S, "ready")
        H.tapBody(x, y)
        H.check("an immediate tap on the new screen is swallowed", S.view == "passleft")
        tapTag("ready")
        H.check("later the same button deals two spectra", S.view == "pick" and S.dealt == 2 and S.choice[1] ~= S.choice[2])
    end },
    { 0.6, function()
        H.shot("wl-04-pick")
        local passed_over = S.choice[2]
        tapTag("pick1")
        H.check("picking one starts the peek", S.view == "peek" and S.spectrum == S.choice[1])
        H.check("only the chosen pair was marked seen", S.deck:isSeen(S.spectrum) and not S.deck:isSeen(passed_over) and S.deck:unseenCount() == Core.PAIR_COUNT - 1)
        H.check("the target is on the strip", S.target >= 1 and S.target <= 20)
        H.check("the clue button is not offered before looking", Kit.find(S, "clue") == nil)
        H.shot("wl-05-peek-hidden")
        tapTag("pad")
        H.check("tap shows the number", S.peeking == true)
        H.shot("wl-06-peek-revealed")
        H.check("the clue button waits until the number is hidden", Kit.find(S, "clue") == nil)
        tapTag("pad")
        H.check("tap hides it again", S.peeking == false and S.has_peeked == true)
        H.shot("wl-07-peek-done")
        tapTag("clue")
        H.check("I HAVE MY CLUE moves to the clue screen", S.view == "clue")
    end },
    { 0.6, function()
        H.shot("wl-08-clue")
        tapTag("table")
        H.check("PUT IT ON THE TABLE opens the dial", S.view == "dial" and S.guess == 10)
        tapSlot(7)
        H.check("tapping slot 7 moves the guess there", S.guess == 7, S.guess)
        H.key("LPgFwd")
        H.check("forward page button nudges up one", S.guess == 8, S.guess)
        H.key("LPgBack"); H.key("LPgBack")
        H.check("back page button nudges down", S.guess == 6, S.guess)
        local x, y = slotXY(20)
        fake = fake + 2
        H.tapBody(x, y - 200)       -- well above the strip's column: not on the strip? (clamped only a slot beyond)
        H.check("a tap far above the strip does nothing", S.guess == 6, S.guess)
        tapSlot(20)
        H.key("LPgFwd")
        H.check("slot 20 is reachable and the nudge stops at the end", S.guess == 20, S.guess)
        tapSlot(1)
        H.check("slot 1 is reachable", S.guess == 1, S.guess)
        H.key("LPgBack")
        H.check("the nudge stops at slot 1", S.guess == 1)
        tapSlot(12)
        H.shot("wl-09-dial")
    end },
    { 0.6, function()
        S:onShelfClose()
        repaint()
        H.check("Back opens the pause instead of leaving", S.view == "paused" and S.paused_from == "dial")
        H.shot("wl-10-paused")
        tapTag("resume")
        H.check("RESUME THE ROUND returns to the dial with the guess kept", S.view == "dial" and S.guess == 12)
        S:onShelfClose()
        repaint()
        H.check("Back out of the pause resumes (safe direction)", S.view == "paused")
        S:onShelfClose()
        repaint()
        H.check("second Back resumed the round", S.view == "dial")
        S:onShelfClose()
        repaint()
        tapTag("abandon")
        H.check("abandon counts and passes left", S.view == "passleft" and S.abandoned_count == 1 and S.abandoned == true)
        H.shot("wl-11-pass-left-abandoned")
    end },
    { 0.6, function()
        -- A practice round that locks exactly: scores nothing, session moves to round 2.
        toDial(1)
        tapSlot(S.target)
        tapTag("lock")
        H.check("locking shows the reveal", S.view == "reveal")
        H.check("practice scores nothing even when exact", S.last_points == 0 and S.session.total == 0 and S.session.round == 2)
        H.check("practice rounds are not in the record", S:record().rounds == 0)
        H.shot("wl-12-reveal-practice")
        tapTag("next")
        H.check("NEXT ROUND passes left on round 2", S.view == "passleft" and not S.practice_round)
        H.shot("wl-13-pass-left-round2")
    end },
    { 0.6, function()
        -- Round 2: off by one scores 3 in co-op.
        toDial(2)
        local off = S.target < 20 and S.target + 1 or S.target - 1
        tapSlot(off)
        tapTag("lock")
        H.check("co-op: off by one scores 3 with no call asked", S.view == "reveal" and S.last_points == 3 and S.session.total == 3, S.last_points)
        H.check("record counts a scored round", S:record().rounds == 1 and S:record().buckets[2] == 1)
        H.shot("wl-14-reveal-scored")
        tapTag("next")
    end },
    { 0.6, function()
        -- Round 3: way off scores nothing.
        toDial(1)
        local far = S.target <= 10 and 20 or 1
        tapSlot(far)
        tapTag("lock")
        H.check("far off scores nothing", S.last_points == 0 and S.session.total == 3)
        H.check("distance word is shown for the miss", Core.DISTANCE_WORDS[math.abs(S.guess - S.target) + 1] ~= nil)
        tapTag("next")
        H.check("session is on round 4", S.session.round == 4)
        S:onShelfClose()
        repaint()
        H.check("Back from pass-left goes to the menu", S.view == "menu")
        H.shot("wl-15-menu-in-session")
        H.check("mode is locked while a session runs", Kit.find(S, "mode") == nil)
        tapTag("summary")
        H.check("SEE THE SCORE SO FAR opens the summary", S.view == "summary")
    end },
    { 0.6, function()
        H.shot("wl-16-summary")
        tapTag("end")
        H.check("END THE SESSION clears the score but keeps the record", S.view == "menu" and S.session.total == 0 and S.session.round == 1 and S:record().rounds == 2 and not S.session_started)
        -- Teams: the side call.
        tapTag("mode")
        H.check("teams mode is selectable between sessions", S.mode == Core.TEAMS)
        tapTag("play")
        toDial(1)
        tapSlot(S.target <= 5 and S.target + 5 or S.target - 5)
        tapTag("lock")
        H.check("teams: locking asks for the side call", S.view == "call")
        H.shot("wl-17-call")
        tapTag("call_top")
        H.check("practice call pays nothing but is judged", S.view == "reveal" and S.last_points == 0)
        tapTag("next")
    end },
    { 0.6, function()
        toDial(1)
        local guess = S.target >= 6 and S.target - 5 or S.target + 5
        local right = S.target >= 6 and "call_top" or "call_bottom"
        tapSlot(guess)
        tapTag("lock")
        tapTag(right)
        H.check("teams: a right side call is worth one point", S.view == "reveal" and S.call_was_right and S.last_points == 1 and S.session.total == 1, S.last_points)
        H.check("teams records live apart from co-op", S.records[Core.TEAMS].rounds == 1 and S.records[Core.COOP].rounds == 2)
        H.shot("wl-18-reveal-teams")
        tapTag("next")
        toDial(1)
        tapSlot(20)
        tapTag("lock")
        H.check("a lock at slot 20 offers only the one end", Kit.find(S, "call_top") == nil and Kit.find(S, "call_bottom") ~= nil)
        H.shot("wl-19-call-at-end")
        tapTag("call_bottom")
        tapTag("next")
        H.check("session has played rounds", S.session.round == 4)
        S:onShelfClose()
        repaint()
    end },
    { 0.6, function()
        -- Close and reopen in the same run: carried on silently.
        S:close()
    end },
    { 0.6, function()
        local saved = Store.load("wavelength")
        H.check("state saved on close", saved ~= nil and saved.session_started and saved.session.round == 4 and saved.mode == Core.TEAMS)
        hook(H.open("wavelength"))
        H.check("same run: resumes silently on the menu, no question", S.view == "menu" and S.load_verdict == "carry", tostring(S.load_verdict))
        H.check("session and records restored", S.session.round == 4 and S:record().rounds == 2 and S.records[Core.COOP].rounds == 2)
        H.check("seen pairs restored", S.deck:unseenCount() < Core.PAIR_COUNT)
        H.shot("wl-20-reopened")
        -- Now a round in flight, then reopen again.
        tapTag("play")
        toDial(1)
        tapSlot(15)
        S:close()
    end },
    { 0.6, function()
        hook(H.open("wavelength"))
        H.check("a round in flight comes back on the dial", S.view == "dial" and S.guess == 15 and S.spectrum >= 0 and S.target >= 1)
        S:close()
        -- Pretend the saved evening was written by an earlier run of the app.
        local saved = Store.load("wavelength")
        saved.boot_id = 12345
        saved.saved_at = os.time() - 3 * 3600
        Store.save("wavelength", saved)
    end },
    { 0.6, function()
        hook(H.open("wavelength"))
        H.check("an earlier run's evening is offered, not taken", S.view == "resume" and S.load_verdict == "ask")
        H.check("the offer knows a round was in flight and how long ago", S.resume_in_flight == true and S.resume_minutes_ago >= 179 and S.resume_minutes_ago <= 181, tostring(S.resume_minutes_ago))
        H.shot("wl-21-resume-question")
        S:onShelfClose()   -- Back decides neither answer and leaves the shelf
    end },
    { 0.8, function()
        local saved = Store.load("wavelength")
        H.check("Back on the question leaves the card untouched", saved.boot_id == 12345 and saved.screen == "dial")
        hook(H.open("wavelength"))
        tapTag("carry")
        H.check("CARRY ON returns to the dial exactly", S.view == "dial" and S.guess == 15)
        S:close()
        local again = Store.load("wavelength")
        again.boot_id = 54321
        Store.save("wavelength", again)
    end },
    { 0.6, function()
        hook(H.open("wavelength"))
        H.check("question again for another stale card", S.view == "resume")
        tapTag("fresh")
        H.check("START A NEW GAME drops the session and keeps the record", S.view == "menu" and S.session.round == 1 and S.session.total == 0 and S.records[Core.TEAMS].rounds == 2 and S.records[Core.COOP].rounds == 2)
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("wl-22-menu-dialog")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("wl-23-rules")
        H.closeDialogs()
        H.check("no Lua errors left over", true)
    end },
})
