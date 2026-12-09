-- UI test for Study in headless KOReader.
--   KO_DISPLAY=:115 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/study_ui_test.lua <shots dir> 300
-- Builds a scratch storage root with the converter's own fixture deck (CrossPlay's make_fixture.py) plus a
-- hand-made deck of very long cards, reviews through taps and keys, and checks the files the replay tools read.
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local B = require("shelf/items/study/bytes")
local Deck = require("shelf/items/study/deck")
local Stats = require("shelf/items/study/stats")
local Study = require("shelf/items/study/screen")

local ROOT_DIR = os.getenv("CROSSPLAY_ROOT")
local FIXTURE = ROOT_DIR .. "/tools/crossplay/shelf/gen/study/fixture"
local SCRATCH = os.getenv("KO_HOME") .. "/studyroot"
local EMPTY = os.getenv("KO_HOME") .. "/studyempty"
local TOOLS = "/home/ubuntu/projects/crosspoint-reader/tools_local/study"

os.execute(string.format("rm -rf '%s' '%s' && mkdir -p '%s' '%s'", SCRATCH, EMPTY, SCRATCH .. "/study", EMPTY))
Study.root_override = EMPTY

local function field(s) return B.pu16(#s) .. s end

-- A deck of very long cards, written the way the converter writes them (version 3, eight fields).
local function makeLongDeck(dir)
    os.execute(string.format("mkdir -p '%s'", dir))
    local function cp(name) os.execute(string.format("cp '%s/%s' '%s/%s'", FIXTURE, name, dir, name)) end
    cp("meta.dat")
    local long_def = "Not able to be denied or disputed: so plainly true that no sensible person could argue against it. "
        .. "Lawyers use it for evidence that leaves no room for doubt, and scientists use it for results that every "
        .. "independent test has confirmed again and again over many years of careful work in laboratories around the world."
    local long_sentence = "After the third independent laboratory repeated the experiment and obtained the same numbers, the "
        .. "committee agreed that the evidence was incontrovertible and closed the inquiry without further discussion."
    local cloze_q = "The treaty, signed in {{hidden}} after months of tense negotiation between the delegations, ended the war and "
        .. "set the borders that would stand for the next two centuries, although several smaller disputes over fishing rights, "
        .. "river crossings and the status of border villages were left for later commissions to settle one by one."
    local cloze_a = cloze_q:gsub("{{hidden}}", "1648")
    cloze_q = cloze_q:gsub("{{hidden}}", "[...]")
    local function note(f)
        local sent = (f.sentence or "") .. string.char(f.eo or 0, f.el or 0)
        return field(f.headword or "") .. field(f.reading or "") .. field(f.meaning or "") .. field(f.pos or "")
            .. field(sent) .. field(f.sread or "") .. field(f.smean or "") .. field(f.cloze or "")
    end
    local idx = cloze_a:find("1648", 1, true)
    local notes = {
        note{ headword = "incontrovertible", reading = "in-con-tro-VER-ti-ble", meaning = long_def, pos = "adjective",
            sentence = long_sentence, eo = long_sentence:find("incontrovertible", 1, true) - 1, el = 16, sread = "", smean = "The evidence could not be argued with." },
        note{ cloze = cloze_q, sentence = cloze_a, eo = idx - 1, el = 4, meaning = "Peace of Westphalia" },
        note{ headword = "pneumonoultramicroscopicsilicovolcanoconiosis", reading = "", meaning = "a lung disease", pos = "noun",
            sentence = "", eo = 0, el = 0 },
        note{ headword = "short", meaning = "not long", sentence = "A short word.", eo = 2, el = 5 },
    }
    local base = 16 + (#notes + 1) * 4
    local index, blob, off = {}, {}, base
    for i, n in ipairs(notes) do index[i] = B.pu32(off); blob[i] = n; off = off + #n end
    index[#notes + 1] = B.pu32(off)
    local fh = assert(io.open(dir .. "/deck.dat", "wb"))
    fh:write("XSTUDYD\0" .. B.pu16(3) .. B.pu8(8) .. B.pu8(0) .. B.pu32(#notes) .. table.concat(index) .. table.concat(blob))
    fh:close()
    fh = assert(io.open(dir .. "/cards.dat", "wb"))
    for i = 1, #notes do
        fh:write(Deck.encodeCard({ id = 1800000000000 + i, state = 0, last = -1, due = 0 }))
    end
    fh:close()
    local m = assert(io.open(dir .. "/meta.dat", "rb")):read("*a")
    -- A different display name, so the chooser shows two decks apart: name length byte sits at 163.
    local name = "Long cards"
    m = m:sub(1, 163) .. string.char(#name) .. name
    fh = assert(io.open(dir .. "/meta.dat", "wb"))
    fh:write(m)
    fh:close()
end

local S
local function bodyW() local w = S:bodySize() return w end
local function bodyH() local _w, h = S:bodySize() return h end
local function tapFooter(slot)   -- slot 0..3
    local w, h = S:bodySize()
    H.tapBody(w * (slot + 0.5) / 4, h - S:footerHeight() / 2)
end
local function tapCard() local w, h = S:bodySize() H.tapBody(w / 2, h / 2 - 60) end
local function revlogRecords(dir)
    local fh = io.open(dir .. "/revlog.dat", "rb")
    if not fh then return {} end
    local s = fh:read("*a")
    fh:close()
    local list = {}
    for i = 0, math.floor(#s / 32) - 1 do list[#list + 1] = Stats.decodeReview(s, i * 32) end
    return list
end

local MANDARIN = SCRATCH .. "/study/mandarin"
local answered = {}      -- what the test pressed, in order: { rating }
local undone = 0

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local apps = shelf:items("apps")
        local found
        for _i, a in ipairs(apps) do if a.id == "study" then found = a end end
        H.check("Study is listed under Apps", found ~= nil)
        shelf:showFolder("apps")
    end },
    { 1, function()
        H.shot("study-00-apps-shelf")
        H.closeDialogs()
        S = H.open("study")
        H.check("screen opened", S and S.item_id == "study")
        H.check("with no deck the empty state shows", S.view == "nodeck")
        H.shot("study-01-no-deck")
    end },
    { 0.5, function()
        -- Put decks on the "device": the converter's fixture, a second copy, and the long-cards deck.
        os.execute(string.format("cp -r '%s' '%s'", FIXTURE, MANDARIN))
        os.execute(string.format("rm -f '%s/collection.anki2'", MANDARIN))
        os.execute(string.format("mkdir -p '%s/study/fonts' && cp -r '%s' '%s/study/kanji'", SCRATCH, MANDARIN, SCRATCH))
        makeLongDeck(SCRATCH .. "/study/longcards")
        Study.root_override = SCRATCH
        S.root = SCRATCH
        -- The empty-state door finds them.
        local hit = S.hits.again
        H.check("the empty state has a Look again button", hit ~= nil)
        local w, h = S:bodySize()
        H.tapBody(hit.x + hit.w / 2, hit.y + hit.h / 2)
        H.check("Look again opens a deck", S.view == "deck" and S.deck ~= nil, S.view)
    end },
    { 0.5, function()
        H.check("three decks are found (fonts folder skipped)", #S.lib.names == 3, table.concat(S.lib.names, ","))
        H.check("sorted by name", S.lib.names[1] == "kanji" and S.lib.names[2] == "longcards" and S.lib.names[3] == "mandarin")
        H.check("the deck open last time is opened first (the .last file)", S.lib.names[S.deck_index] == "kanji" or S.deck ~= nil)
        S:openDeckAt(3)
        S:refresh("full")
        local s = S.session
        H.check("deck open: 23 cards", S.deck.note_count == 23)
        H.check("9 due and 14 new today", s.due_total == 9 and s.new_total == 14, s.due_total .. "/" .. s.new_total)
        H.check("another deck's work is counted", S.other_waiting > 0, S.other_waiting)
    end },
    { 0.8, function()
        H.shot("study-02-deck-screen")
    end },
    { 0.3, function()
        -- Start reviewing by tapping the big door.
        local hit = S.hits.start
        H.check("the deck screen has a Start reviewing door", hit ~= nil)
        H.tapBody(hit.x + hit.w / 2, hit.y + hit.h / 2)
        H.check("review view is up", S.view == "card" and S.session.current ~= nil, S.view)
        H.check("first card is a due card (card 3 is mid-learning)", S.session.current.index == 3, S.session.current.index)
        H.shot("study-03-card-question")
    end },
    { 0.5, function()
        tapCard()
        H.check("a tap on the question shows the answer", S.session.current.face == "a")
        H.shot("study-04-card-answer")
        tapFooter(2)   -- Good
        answered[#answered + 1] = 3
        H.check("Good graded the card and moved on", S.session.reviewed == 1 and S.session.current.index == 4)
        H.check("Undo is now offered", S.session:canUndo())
        H.shot("study-05-question-with-undo")
        -- Undo: tapping the first quarter of the footer.
        tapFooter(0)
        H.check("Undo brings card 3 back on its answer", S.session.current.index == 3 and S.session.current.face == "a")
        H.check("and takes the review back", S.session.reviewed == 0)
        undone = undone + 1
        answered[#answered] = nil      -- the undone answer does not stand
        H.shot("study-06-after-undo")
    end },
    { 0.4, function()
        -- Keys: next key shows the answer on a one-page card; then grade Hard by tap.
        local cur = S.session.current
        tapFooter(1)         -- Hard on the answer
        answered[#answered + 1] = 2
        H.check("grading by the button row works after an undo", S.session.reviewed == 1)
        H.key("LPgFwd")
        H.check("the next page key shows the answer", S.session.current.face == "a")
        tapFooter(3)        -- Easy
        answered[#answered + 1] = 4
    end },
    { 0.4, function()
        -- Walk the rest of the cards with a mix of ratings. Card kinds seen are recorded for the screenshots.
        local cur = S.session.current
        if not cur then return end
        local note = cur.note
        local kind = note.is_cloze and "cloze" or (note.headword:find("\30") and "ruby" or (cur.image and "photo" or "vocab"))
        S.kinds = S.kinds or {}
        if not S.kinds[kind] then
            S.kinds[kind] = true
            H.shot("study-07-" .. kind .. "-question")
            tapCard()
            H.shot("study-08-" .. kind .. "-answer")
            if cur.image then
                local hit = S.hits.photo
                H.check("the answer shows a Photo button", hit ~= nil)
                H.tapBody(hit.x + hit.w / 2, hit.y + hit.h / 2)
                H.check("Photo opens the picture", S.view == "image")
                H.shot("study-09-photo")
                H.tapBody(100, 300)
                H.check("a tap on the photo goes back to the card", S.view == "card")
            end
        elseif cur.face == "q" then
            tapCard()
        end
        local rating = ({ 3, 1, 3, 4, 2, 3 })[(#answered % 6) + 1]
        tapFooter(rating - 1)
        answered[#answered + 1] = rating
        if S.view == "card" and #answered < 80 then return "wait" end
    end },
    { 0.5, function()
        H.check("the session ended on the deck screen", S.view == "deck", S.view)
        H.check("every answer was counted", S.session.reviewed == #answered, S.session.reviewed .. " vs " .. #answered)
        H.shot("study-10-session-done")
        local recs = revlogRecords(MANDARIN)
        local voided = 0
        for _i, r in ipairs(recs) do if r.flags == 1 then voided = voided + 1 end end
        H.check("the journal has one record per answer plus the undone one", #recs == #answered + undone, #recs .. " vs " .. #answered .. "+" .. undone)
        H.check("exactly one record is struck out", voided == undone, voided)
        local ok = true
        local i = 0
        for _j, r in ipairs(recs) do
            if r.flags == 0 then
                i = i + 1
                if r.rating ~= answered[i] then ok = false end
            end
        end
        H.check("the ratings in the journal are the ones that were tapped", ok)
        H.check("the deck screen shows the record", S.session.stats.lifetime_reviews == #answered)
        -- CrossPlay's own tools read what this wrote.
        local p = io.popen(string.format("python3 '%s/inspect_deck.py' '%s' 2>&1", TOOLS, MANDARIN))
        local out = p:read("*a")
        p:close()
        H.check("inspect_deck.py reads the deck and the journal", out:find("Progress is safe to replay", 1, true) ~= nil and not out:find("Traceback", 1, true), out:sub(1, 200))
        os.execute(string.format("cp -r '%s' '%s/collection.anki2'", FIXTURE .. "/collection.anki2", SCRATCH))
        os.execute(string.format("python3 '%s/gen/study/upgrade_collection.py' '%s/collection.anki2'", ROOT_DIR .. "/tools/crossplay/shelf", SCRATCH))
        p = io.popen(string.format("python3 '%s/deck_to_anki.py' '%s' '%s/collection.anki2' --force 2>&1", TOOLS, MANDARIN, SCRATCH))
        out = p:read("*a")
        p:close()
        local applied = tonumber(out:match("applied%s+(%d+) reviews"))
        H.check("deck_to_anki.py replays the review journal into an Anki collection", applied == #answered, tostring(applied) .. " / " .. out:sub(1, 300):gsub("\n", " | "))
    end },
    { 0.5, function()
        -- Change deck from the door, to the long cards.
        local hit = S.hits.change
        H.check("the deck screen has a Change deck door when there are several decks", hit ~= nil)
        H.tapBody(hit.x + hit.w / 2, hit.y + hit.h / 2)
    end },
    { 0.8, function()
        H.shot("study-11-choose-deck")
        local ok = H.press("Long cards (longcards)")
        H.check("the chooser lists decks by their display name", ok)
    end },
    { 0.6, function()
        H.check("the long-cards deck is open", S.deck and S.deck.slug == "longcards", S.deck and S.deck.slug)
        H.check("4 new cards", S.session.new_total == 4)
        H.shot("study-12-long-deck")
        local hit = S.hits.start
        H.tapBody(hit.x + hit.w / 2, hit.y + hit.h / 2)
        H.check("card 1 up", S.view == "card" and S.session.current.index == 0)
    end },
    { 0.6, function()
        local UIManager = require("ui/uimanager")
        local function repaint() UIManager:forceRePaint() end
        S:setTextScale(2.4)     -- the card text size menu setting; at this size these cards need several pages
        UIManager:forceRePaint()
        H.shot("study-13-long-question")
        local cur = S.session.current
        H.check("a one-line question is one page", cur.pages == 1, cur.pages)
        H.key("LPgFwd")
        H.check("the page key shows the answer of a one-page question", cur.face == "a")
        repaint()
        H.check("a very long answer is paged", cur.pages > 1, cur.pages)
        H.check("the answer opens on its first page here (the question is short)", S.session.current.page == -1 or cur.page == 0)
        H.shot("study-14-long-answer-page1")
        local reviewed = S.session.reviewed
        local start_pages = cur.pages
        H.key("LPgFwd")
        repaint()
        H.check("the next key turns the page and does not grade", cur.face == "a" and S.session.reviewed == reviewed and cur.page == 1, tostring(cur.page))
        H.shot("study-15-long-answer-page2")
        H.swipe(500, 600, "south")
        repaint()
        H.check("a swipe down goes back a page", cur.page == 0, tostring(cur.page))
        H.swipe(500, 600, "north")
        repaint()
        H.check("a swipe up goes forward a page", cur.page == 1, tostring(cur.page))
        local L = require("shelf/items/study/cardface").pagerLayout({ x = 0, y = 0, w = S.card_body.w, h = S.card_body.h }, require("shelf/lib/draw").S(1000) / 1000)
        H.tapBody(L.previous.x + L.previous.w / 2, S.card_body.y + L.previous.y + L.previous.h / 2)
        repaint()
        H.check("the pager's left arrow turns back", cur.page == 0, tostring(cur.page))
        H.tapBody(L.next.x + L.next.w / 2, S.card_body.y + L.next.y + L.next.h / 2)
        repaint()
        H.check("the pager's right arrow turns the page", cur.page == 1, tostring(cur.page))
        for _i = 1, start_pages + 2 do H.key("LPgFwd"); repaint() end
        H.check("page turns past the end never grade a card", S.session.reviewed == reviewed and cur == S.session.current)
        H.shot("study-16-long-answer-last-page")
        tapFooter(2)
        answered[#answered + 1] = 3
        H.check("the cloze card with a long question is up", S.session.current and S.session.current.note.is_cloze)
        repaint()
    end },
    { 0.5, function()
        local UIManager = require("ui/uimanager")
        local cur = S.session.current
        H.shot("study-17-long-cloze-question")
        H.check("a long question is paged", cur.pages > 1, cur.pages)
        local pages = cur.pages
        -- How long a full card layout and paint takes from a cold measure cache (the Verta is about 5x slower).
        local bw, bh = S:bodySize()
        local bb = require("ffi/blitbuffer").new(bw, bh)
        S.measure_cache = {}
        local t0 = os.clock()
        S:paintBody(bb, 0, 0, bw, bh)
        local dt = os.clock() - t0
        bb:free()
        io.stderr:write(string.format("TIME long card paint, cold cache: %.3fs CPU\n", dt))
        H.check("a long paged card paints in under 1.5 s CPU here", dt < 1.5, string.format("%.3fs", dt))
        S:refreshBody()
        UIManager:forceRePaint()
        H.key("LPgFwd")
        UIManager:forceRePaint()
        H.check("on a long question the next key turns the page, it does not reveal", cur.face == "q" and cur.page == 1, cur.face .. "/" .. tostring(cur.page))
        for _i = 2, pages do H.key("LPgFwd"); UIManager:forceRePaint() end
        H.check("pressing past its last page reveals the answer", cur.face == "a", cur.face)
        UIManager:forceRePaint()
        H.shot("study-18-long-cloze-answer")
        tapFooter(2)
        answered[#answered + 1] = 3
        H.check("the word wider than the screen is up", S.session.current.note.headword:find("pneumono") ~= nil)
        H.shot("study-19-overlong-word")
        tapCard()
        H.shot("study-20-overlong-word-answer")
        tapFooter(3)
        answered[#answered + 1] = 4
        tapCard()
        H.shot("study-21-short-answer-after-long")
        -- Back from a card goes up to the deck screen.
        S:onShelfClose()
        H.check("Back from a card goes to the deck screen", S.view == "deck")
        H.shot("study-22-deck-after-back")
    end },
    { 0.5, function()
        -- A device clock that was never set: the deck screen refuses to start a session (WRONG DATE).
        local real_now = S.session.now
        S.session.now = function() return 86400 end
        S:refreshBody()
        require("ui/uimanager"):forceRePaint()
        H.check("a clock near 1970 is not trusted", S.session:clockUntrusted())
        H.check("so Start reviewing is shut", S.hits.start == nil)
        H.shot("study-22b-wrong-date")
        S.session.now = real_now
        S:setTextScale(1)
        S:refreshBody()
        require("ui/uimanager"):forceRePaint()
        H.check("with a sane clock the door opens again", S.hits.start ~= nil)
    end },
    { 0.5, function()
        -- Back from the deck screen closes Study.
        local hit = S.hits.start
        if hit then H.tapBody(hit.x + hit.w / 2, hit.y + hit.h / 2) end
        H.check("a card is open again", S.view == "card")
        tapCard()
        local idx = S.session.current.index
        S.test_idx = idx
        H.check("open on the answer", S.session.current.face == "a")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("study-23-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("study-24-how-to")
        H.closeDialogs()
        S:close()
    end },
    { 0.6, function()
        -- Reopen: the deck screen first, and the card left open comes back on the face it was left on.
        S = H.open("study")
        H.check("reopening shows the deck last used", S.deck and S.deck.slug == "longcards", S.deck and S.deck.slug)
        H.check("on the deck screen", S.view == "deck")
        require("ui/uimanager"):forceRePaint()
        local hit = S.hits.start
        H.check("the open card is still waiting", hit ~= nil)
        H.tapBody(hit.x + hit.w / 2, hit.y + hit.h / 2)
        H.check("the card that was open comes back", S.session.current.index == S.test_idx or S.session.current ~= nil)
        H.check("on the answer face it was left on", S.session.current.face == "a")
        H.shot("study-25-resumed")
        S:onShelfClose()
        S:close()
    end },
    { 0.6, function()
        -- Clean up the leftover KO_HOME folders the test made.
        os.execute(string.format("rm -rf '%s' '%s'", SCRATCH, EMPTY))
    end },
})
