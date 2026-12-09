--[[--
Study: Anki decks on the e-reader, scheduled with FSRS. Port of CrossPlay's StudyActivity and screens,
minus the Wi-Fi sync bridge (see main.lua) and the X4's custom CJK fonts (KOReader's own fonts are used).

Decks are converted from an Anki export (.apkg) by CrossPlay's tools or by the page
crossplay.ma-r-s.com/study, and live in <storage root>/study/<slug>/ (deck.dat, cards.dat, meta.dat,
revlog.dat, optional images.dat). Every answer is written to cards.dat and revlog.dat at once, in the
exact format CrossPlay's replay tool (deck_to_anki.py) reads back into Anki.

Views: the deck screen (count to go, record, two-week history and forecast, doors), the card (tap to
show the answer, then Again, Hard, Good or Easy with the next interval on each button; Undo on the
question side; long cards turn pages), the card's photograph, and an empty state that says how to get
a deck onto the device.
]]

local Cardface = require("shelf/items/study/cardface")
local Deck = require("shelf/items/study/deck")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Library = require("shelf/items/study/library")
local Scheduler = require("shelf/items/study/scheduler")
local Session = require("shelf/items/study/session")
local Stats = require("shelf/items/study/stats")
local Text = require("shelf/items/study/text")
local Store = require("shelf/lib/store")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

local S = Draw.S

local Study = GameScreen:extend{
    item_id = "study",
    title = _("Study"),
    -- Tests point this at a scratch folder; on the device it stays nil and the storage root is used.
    root_override = nil,
    rules = _([[Study is a flashcard app for decks you made in Anki. It schedules reviews with the same FSRS method and the same settings Anki uses, and every answer is saved at once so Anki can pick it up later.

Getting a deck onto the device
1. In Anki, export the deck as an .apkg file (File, Export, include scheduling).
2. Convert it with the page crossplay.ma-r-s.com/study (everything happens in your browser), or with tools_local/study/study.py setup from the CrossPlay repository.
3. Copy the resulting deck folder to the study folder in the device's main storage (study/<deck name>/ with deck.dat, cards.dat and meta.dat in it) over USB.
4. Open Study. Several decks can sit side by side; Change deck switches between them.

Reviewing
Tap anywhere to show the answer, then tap Again, Hard, Good or Easy. The time on each button is when the card comes back. New cards and reviews follow the limits of the deck's Anki settings, reviews first.
Undo (left of Show answer) takes back the last answer. If a card has a picture, tap the answer or Photo to see it full screen.
A long card turns pages: tap the arrows under it, swipe up or down, or use the page buttons. On the last page of a question, the next press shows the answer. Turning a page never grades a card.

Getting your answers back into Anki
Copy the deck folder back to your computer and run tools_local/study/study.py sync (or deck_to_anki.py <deck folder> <collection.anki2>) with Anki closed. Answers you undid are skipped. Running it twice changes nothing the second time.]]),
}

local NOTE_ROLES = {
    -- design-pixel line heights (scaled to the screen) and the face each role is drawn in
    headword = { face = "serif", px = 64 },
    reading = { face = "sans", px = 32 },
    meaning = { face = "sans", px = 29 },
    small = { face = "sans", px = 20 },
    sentence = { face = "serif", px = 33 },
    cloze = { face = "serif", px = 37 },
}

-- Setup -----------------------------------------------------------------------------------------------

--- The storage root: the device's home folder (on a PocketBook /mnt/ext1, the USB root).
function Study:storageRoot()
    if self.root_override then return self.root_override end
    local Device = require("device")
    local root = Device.home_dir
    if (not root or root == "") and G_reader_settings then root = G_reader_settings:readSetting("home_dir") end
    return root or "."
end

local TEXT_SIZES = { { name = _("Normal"), scale = 1 }, { name = _("Large"), scale = 1.3 }, { name = _("Extra large"), scale = 1.7 } }

function Study:setTextScale(scale)
    self.text_scale = scale
    self.measure_cache = {}
    self.session_cache = nil
end

function Study:setup()
    local saved = Store.load(self.item_id) or {}
    self.text_scale = saved.text_scale or 1
    self.root = self:storageRoot()
    self.view = "nodeck"
    self.hits = {}
    self.measure_cache = {}
    self:scanDecks()
    if #self.lib.names > 0 then self:openDeckAt(self.lib.last_index) end
end

function Study:scanDecks()
    self.lib = Library.scan(self.root)
    self.deck_index = math.min(self.deck_index or self.lib.last_index, math.max(#self.lib.names, 1))
end

function Study:closeDeck()
    if self.session then
        local ok = pcall(self.session.close, self.session)
        self.session = nil
        if not ok then return end
    end
    if self.deck then pcall(self.deck.close, self.deck); self.deck = nil end
end

--- Opens deck number i of the library and starts its session. Returns true on success.
function Study:openDeckAt(i)
    self:closeDeck()
    local name = self.lib.names[i]
    if not name then self.view = "nodeck"; return false end
    self.deck_index = i
    Library.writeLast(self.root, name)
    local dir = Library.studyDir(self.root) .. "/" .. name
    local deck, why = Deck.openDir(dir)
    if not deck then
        self.view = "nodeck"
        self.open_error = string.format(_("Could not open the deck %s: %s."), name, tostring(why))
        return false
    end
    self.open_error = nil
    self.deck = deck
    self.deck.slug = name
    self.session = Session.new(deck)
    self.other_waiting = 0
    for j, other in ipairs(self.lib.names) do
        if j ~= i then
            self.other_waiting = self.other_waiting
                + Session.countWaiting(Library.studyDir(self.root) .. "/" .. other, self.session.today)
        end
    end
    self.view = "deck"
    self.face_cache = nil
    local shown = deck.meta.name ~= "" and deck.meta.name or name
    self.status = shown
    if self.title_bar then self:setStatus(shown) end
    return true
end

function Study:save()
    Store.save(self.item_id, { text_scale = self.text_scale })
    if self.session then
        self.session:flush()
        self.session:saveResume(self.view == "card")
    end
end

function Study:onCloseWidget()
    GameScreen.onCloseWidget(self)
    self:closeDeck()
end

-- Navigation --------------------------------------------------------------------------------------------

--- Back walks up, never out: card to deck screen; the deck screen closes.
function Study:onShelfClose()
    if self.view == "image" then
        self.view = "card"
        self:refreshBody()
    elseif self.view == "card" then
        self:leaveCard()
    else
        self:close()
    end
    return true
end

function Study:leaveCard()
    self.session:flush()
    self.session.current = nil
    self.session:buildQueue()
    self.session:refreshStats()
    self.session.undo_state = nil
    self.view = "deck"
    self:refreshBody()
end

function Study:startReviewing()
    local s = self.session
    if not s then return end
    -- Re-scan rather than resuming a stale queue: the day may have turned since the screen was drawn.
    s:buildQueue()
    if s:clockUntrusted() then self:refreshBody(); return end
    if s:takeNext() then
        s.reviewed, s.again = 0, 0
        self.view = "card"
        self.face_cache = nil
    end
    self:refreshBody()
end

function Study:deckLabel(i)
    local name = self.lib.names[i]
    local dir = Library.studyDir(self.root) .. "/" .. name
    local B = require("shelf/items/study/bytes")
    local src = B.openFile(dir .. "/meta.dat", "rb")
    local meta = src and Deck.parseMeta(src)
    if src then src:close() end
    return (meta and meta.name ~= "" and meta.name) or name
end

function Study:chooseDeck()
    if #self.lib.names < 2 then self:message(_("There is only one deck in the study folder.")); return end
    local entries = {}
    for i, slug in ipairs(self.lib.names) do
        local label = self:deckLabel(i)
        if label ~= slug then label = label .. " (" .. slug .. ")" end
        if i == self.deck_index then label = label .. "  \u{2713}" end
        entries[#entries + 1] = { text = label, callback = function()
            if i ~= self.deck_index then
                self:openDeckAt(i)
                self:refresh("full")
            end
        end }
    end
    self:choose(_("Change deck"), entries)
end

function Study:lookAgain()
    self:closeDeck()
    self:scanDecks()
    if #self.lib.names > 0 then self:openDeckAt(self.lib.last_index) else self.view = "nodeck" end
    self:refresh("full")
end

function Study:deckInfo()
    local d, m = self.deck, self.deck and self.deck.meta
    if not d then return end
    local steps = function(list)
        local t = {}
        for i, v in ipairs(list) do t[i] = string.format("%gm", v) end
        return #t > 0 and table.concat(t, ", ") or _("none")
    end
    self:message(string.format(_("%s\n\nCards: %d\nNew cards a day: %d\nReviews a day: %d\nTarget recall: %d%%\nLongest interval: %d days\nLearning steps: %s\nRelearning steps: %s\nFSRS settings: %s\nPhotos: %s\n\nFolder: %s"),
        m.name ~= "" and m.name or d.slug, d.note_count, m.new_per_day, m.reviews_per_day,
        math.floor(m.desired_retention * 100 + 0.5), m.maximum_interval, steps(m.learn_steps), steps(m.relearn_steps),
        m.has_params and _("from the deck") or _("Anki defaults"), self.session.images and self.session.images.count or 0, d.dir))
end

function Study:getMenuItems()
    local items = {}
    if self.view == "card" or self.view == "image" then
        table.insert(items, { text = _("Back to the deck screen"), callback = function()
            self.view = "card"
            self:leaveCard()
        end })
    end
    if #self.lib.names > 1 then table.insert(items, { text = _("Change deck"), callback = function() self:chooseDeck() end }) end
    if self.deck then table.insert(items, { text = _("Deck info"), callback = function() self:deckInfo() end }) end
    for _i, size in ipairs(TEXT_SIZES) do
        table.insert(items, { text = _("Card text: ") .. size.name .. (self.text_scale == size.scale and "  \u{2713}" or ""), callback = function()
            self:setTextScale(size.scale)
            self:refreshBody()
        end })
    end
    table.insert(items, { text = _("Look for decks again"), callback = function() self:lookAgain() end })
    return items
end

-- Text target for the card face ----------------------------------------------------------------------------

function Study:fontFor(key)
    local rest = key:match("^ruby@(.*)$")
    local ruby = rest ~= nil
    local role, step, tiny = Cardface.parseKey(rest or key)
    local r = NOTE_ROLES[role]
    local scale = tiny and Cardface.TINY or Cardface.LADDER[step + 1]
    local px = S(r.px) * scale * (self.text_scale or 1)
    local face = r.face
    if ruby then px = px * 0.55; face = "sans" end
    return { face = face, size = Draw.px2size(px) }
end

function Study:textTarget(bb, ox, oy, width)
    local me = self
    local cache = self.measure_cache
    local unit = S(1000) / 1000
    local function font(key)
        local f = cache["f:" .. key]
        if not f then f = me:fontFor(key); cache["f:" .. key] = f end
        return f
    end
    return {
        width = width,
        unit = unit,
        margin = S(10),
        rule = math.max(1, S(1)),
        underlineOffset = math.max(2, S(2)),
        underlineThickness = math.max(2, S(1.5)),
        textWidth = function(key, str)
            local ck = key .. "\0" .. str
            local w = cache[ck]
            if not w then
                local f = font(key)
                w = Draw.textSize(str, { face = f.face, size = f.size })
                cache[ck] = w
            end
            return w
        end,
        textHeight = function(key)
            local ck = "h:" .. key
            local h = cache[ck]
            if not h then
                local f = font(key)
                local _w
                _w, h = Draw.textSize("Ag", { face = f.face, size = f.size })
                cache[ck] = h
            end
            return h
        end,
        drawText = function(key, x, y, str)
            local f = font(key)
            Draw.text(bb, str, ox + x, oy + y, { face = f.face, size = f.size })
        end,
        fillRect = function(x, y, w, h) Draw.rect(bb, ox + x, oy + y, w, h, Draw.BLACK) end,
    }
end

-- Drawing: the deck screen ------------------------------------------------------------------------------------

local function brackets(bb, x, y, w, h, arm, t)
    Draw.rect(bb, x, y, arm, t); Draw.rect(bb, x, y, t, arm)
    Draw.rect(bb, x + w - arm, y, arm, t); Draw.rect(bb, x + w - t, y, t, arm)
    Draw.rect(bb, x, y + h - t, arm, t); Draw.rect(bb, x, y + h - arm, t, arm)
    Draw.rect(bb, x + w - arm, y + h - t, arm, t); Draw.rect(bb, x + w - t, y + h - arm, t, arm)
end

--- Two weeks of history (filled bars) then two weeks ahead (outlined), today between: one timeline.
local function timeline(bb, x, y, w, h, history, forecast)
    local H, F = Stats.HISTORY_DAYS, Session.FORECAST_DAYS
    local columns = H + F - 1
    local peak = 1
    for i = 1, H - 1 do if history[i] > peak then peak = history[i] end end
    for i = 1, F - 1 do if forecast[i] > peak then peak = forecast[i] end end
    local any = false
    for i = 0, H - 1 do if history[i] > 0 then any = true end end
    for i = 1, F - 1 do if forecast[i] > 0 then any = true end end
    if not any then
        Draw.text(bb, _("Nothing recorded yet"), x + w / 2, y + h / 2, { size = Draw.px2size(S(18)), align = "center", valign = "middle", color = Draw.GRAY })
        return
    end
    local gap = S(2)
    local bar_w = math.floor((w - gap * (columns - 1)) / columns)
    if bar_w <= 0 then return end
    local baseline = y + h
    local ceiling = math.floor(h * 0.9)
    local hair = math.max(2, S(1))
    for col = 0, columns - 1 do
        local is_history = col < H
        local is_today = col == H - 1
        local count = is_history and history[H - 1 - col] or forecast[col - H + 1]
        if count > 0 then
            local bx = x + col * (bar_w + gap)
            local bh = math.floor(count * ceiling / peak)
            bh = math.max(3, math.min(bh, ceiling))
            if is_history or is_today then
                Draw.rect(bb, bx, baseline - bh, bar_w, bh, Draw.BLACK)
            else
                Draw.rect(bb, bx, baseline - bh, bar_w, hair)
                Draw.rect(bb, bx, baseline - bh, hair, bh)
                Draw.rect(bb, bx + bar_w - hair, baseline - bh, hair, bh)
            end
        end
    end
    Draw.rect(bb, x, baseline, w, hair)
    Draw.rect(bb, x + (H - 1) * (bar_w + gap), baseline, bar_w, math.max(3, S(2)))
end

local function pill(bb, x, y, w, h, label, filled, enabled, size)
    local r = math.floor(h / 2)
    if filled and enabled then
        Draw.box(bb, x, y, w, h, { fill = Draw.BLACK, r = r })
        Draw.text(bb, label, x + w / 2, y + h / 2, { size = size, bold = true, align = "center", valign = "middle", color = Draw.WHITE })
    else
        Draw.box(bb, x, y, w, h, { fill = Draw.WHITE, border = math.max(2, S(1.5)), r = r, border_color = enabled and Draw.BLACK or Draw.GRAY })
        Draw.text(bb, label, x + w / 2, y + h / 2, { size = size, bold = true, align = "center", valign = "middle", color = enabled and Draw.BLACK or Draw.GRAY })
    end
end

function Study:paintDeck(bb, x, y, w, h)
    local s, meta = self.session, self.deck.meta
    local m = S(14)
    self.hits = {}
    local waiting = s.due_total + s.new_total
    local untrusted = s:clockUntrusted()
    local headline
    if untrusted then
        headline = _("Wrong date")
    elseif waiting > 0 then
        headline = string.format(_("%d to go"), waiting)
    elseif self.other_waiting > 0 then
        headline = s.reviewed > 0 and _("Deck done") or _("Deck clear")
    else
        headline = s.reviewed > 0 and _("Done") or _("All clear")
    end
    local state
    if untrusted then
        state = _("Set the date and time on this device")
    elseif waiting > 0 then
        state = string.format(_("%d due, %d new"), s.due_total, s.new_total)
    elseif s.reviewed > 0 then
        state = string.format(_("%d reviewed, %d%% right"), s.reviewed, math.floor((s.reviewed - s.again) * 100 / s.reviewed))
    else
        state = self.other_waiting > 0 and _("Nothing due in this deck") or _("Nothing due today")
    end

    local cy = y + S(8)
    Draw.text(bb, headline, x + m, cy, { size = Draw.px2size(S(62)), bold = true })
    cy = cy + S(66)
    Draw.text(bb, state, x + m, cy, { size = Draw.px2size(S(24)) })
    if waiting > 0 and not untrusted then
        self:addHit("start", x, y, w, cy + S(30) - y)
    end
    cy = cy + S(36)
    Draw.rect(bb, x + m, cy, w - 2 * m, math.max(3, S(2)))
    cy = cy + S(10)

    local st = s.stats
    local record
    if Stats.retention(st) >= 0 then
        record = string.format(_("Streak %d, %d%% recalled, %d review%s"), st.streak, Stats.retention(st), st.lifetime_reviews, st.lifetime_reviews == 1 and "" or "s")
    elseif st.lifetime_reviews > 0 then
        record = string.format(_("%d review%s, none in the last two weeks"), st.lifetime_reviews, st.lifetime_reviews == 1 and "" or "s")
    else
        record = string.format(_("%d cards"), self.deck.note_count)
    end
    Draw.text(bb, record, x + m, cy, { size = Draw.px2size(S(20)), maxw = w - 2 * m })
    cy = cy + S(26)
    local warning
    if s.write_failed then
        warning = _("Some reviews did not save")
    elseif self.lib.over_cap > 0 then
        warning = string.format(_("%d more deck folders are not shown (16 at most)"), self.lib.over_cap)
    elseif #self.lib.names > 1 and not untrusted then
        warning = self.other_waiting > 0 and string.format(_("%d waiting in your other decks"), self.other_waiting)
            or _("Today's counts are for this deck")
    end
    if warning then
        Draw.text(bb, warning, x + m, cy, { size = Draw.px2size(S(20)), color = s.write_failed and Draw.BLACK or Draw.DARK, bold = s.write_failed, maxw = w - 2 * m })
        cy = cy + S(26)
    end

    -- Doors, bottom-anchored where thumbs live.
    local doors = {}
    local elsewhere_only = waiting == 0 and self.other_waiting > 0
    doors[1] = {
        id = elsewhere_only and "change" or "start",
        label = untrusted and _("Review after the date is set") or waiting > 0 and _("Start reviewing")
            or elsewhere_only and _("Review another deck") or _("Nothing to review"),
        enabled = not untrusted and (waiting > 0 or elsewhere_only), filled = true,
    }
    if #self.lib.names > 1 then
        doors[#doors + 1] = { id = "change", label = string.format(_("Change deck: %d of %d"), self.deck_index, #self.lib.names), enabled = true }
    end
    local door_h, door_gap, door_m = S(60), S(12), S(24)
    local band = #doors * door_h + (#doors - 1) * door_gap
    local doors_top = y + h - door_m - band
    for i, door in ipairs(doors) do
        local dy = doors_top + (i - 1) * (door_h + door_gap)
        pill(bb, x + door_m, dy, w - 2 * door_m, door_h, door.label, door.filled, door.enabled, Draw.px2size(S(26)))
        if door.enabled then self:addHit(door.id, x + door_m, dy, w - 2 * door_m, door_h) end
    end

    -- The panel: bracketed, with what is left of the height between the words and the doors.
    local caption_h, drop = S(30), S(30)
    local panel_top = cy + S(30)
    local panel_h = doors_top - S(16) - drop - caption_h - panel_top
    panel_h = math.min(panel_h, S(190))
    if panel_h < S(84) then panel_h = S(84) end
    brackets(bb, x + m, panel_top - S(14), w - 2 * m, panel_h + S(14) + S(26), S(32), math.max(3, S(2)))
    timeline(bb, x + m + S(14), panel_top, w - 2 * m - S(28), panel_h - S(8), st.reviews_per_day, s.forecast)
    local ahead = 0
    for i = 1, Session.FORECAST_DAYS - 1 do ahead = ahead + s.forecast[i] end
    Draw.text(bb, string.format(_("2 weeks back   Today   %d due ahead"), ahead), x + w / 2, panel_top + panel_h + S(14),
        { size = Draw.px2size(S(18)), align = "center" })
end

-- Drawing: the card -----------------------------------------------------------------------------------------------

function Study:footerHeight() return S(84) end

function Study:paintFooter(bb, x, y, w, fh)
    local s, cur = self.session, self.session.current
    Draw.rect(bb, x, y, w, math.max(3, S(2)))
    local inner_y = y + math.max(3, S(2))
    local inner_h = fh - math.max(3, S(2))
    local hair = math.max(2, S(1))
    local label_size = Draw.px2size(S(26))
    if cur.face == "q" then
        if s:canUndo() then
            local split = math.floor(w / 4)
            Draw.rect(bb, x + split, inner_y, hair, inner_h)
            Draw.text(bb, _("Undo"), x + split / 2, inner_y + inner_h / 2, { size = label_size, bold = true, align = "center", valign = "middle" })
            Draw.text(bb, _("Show answer"), x + split + (w - split) / 2, inner_y + inner_h / 2, { size = label_size, bold = true, align = "center", valign = "middle" })
        else
            Draw.text(bb, _("Show answer"), x + w / 2, inner_y + inner_h / 2, { size = label_size, bold = true, align = "center", valign = "middle" })
        end
        return
    end
    local labels = { _("Again"), _("Hard"), _("Good"), _("Easy") }
    local slot = math.floor(w / 4)
    for i = 1, 4 do
        local sx = x + (i - 1) * slot
        if i > 1 then Draw.rect(bb, sx, inner_y, hair, inner_h) end
        local p = cur.preview[i]
        Draw.text(bb, Scheduler.formatDelay(p.delay_minutes, p.interval_days), sx + slot / 2, inner_y + S(8),
            { size = Draw.px2size(S(20)), align = "center" })
        Draw.text(bb, labels[i], sx + slot / 2, inner_y + inner_h - S(10), { size = label_size, bold = true, align = "center", valign = "bottom" })
    end
end

function Study:paintCard(bb, x, y, w, h)
    local s = self.session
    local cur = s.current
    if not cur then return end
    local fh = self:footerHeight()
    local header_h = S(40)
    local body = { x = 0, y = 0, w = w, h = h - fh - header_h }
    self.hits = {}

    -- Header: cards left, and the Photo button on an answer that has a picture.
    local left = s:remaining() + 1
    Draw.text(bb, string.format(_("%d left"), left), x + S(14), y + header_h / 2, { size = Draw.px2size(S(20)), bold = true, valign = "middle" })
    if cur.face == "a" and cur.image then
        local pw, ph = S(110), S(30)
        local px, py = x + w - S(14) - pw, y + math.floor((header_h - ph) / 2)
        pill(bb, px, py, pw, ph, _("Photo"), false, true, Draw.px2size(S(18)))
        self:addHit("photo", px - S(20), y, pw + S(40), header_h)
    end
    Draw.rect(bb, x, y + header_h - 1, w, math.max(1, S(1)), Draw.GRAY)

    local target = self:textTarget(bb, x, y + header_h, w)
    local ctx = {
        target = target, note = cur.note, answer = cur.face == "a", card = cur.card,
        interval_text = Scheduler.formatDelay(0, s.fsrs:intervalDays({ stability = cur.card.stability, difficulty = cur.card.difficulty, learned = cur.card.stability > 0 and cur.card.difficulty > 0 })),
        sentence_on_question = self.deck.meta.sentence_on_question,
        body = body, page = cur.page,
    }
    local res = Cardface.render(ctx)
    cur.pages, cur.start_page = res.pages, res.start_page
    if res.pages > 1 then
        self:paintPager(bb, x, y + header_h, body, res.page, res.pages)
    end
    self.card_body = { x = 0, y = header_h, w = body.w, h = body.h }   -- body-local, like taps
    self:paintFooter(bb, x, y + h - fh, w, fh)
end

function Study:paintPager(bb, x, y, body, page, pages)
    local L = Cardface.pagerLayout(body, S(1000) / 1000)
    local pill_r = L.pill
    local px, py = x + pill_r.x, y + pill_r.y
    local hair = math.max(2, S(1))
    Draw.box(bb, px, py, pill_r.w, pill_r.h, { fill = Draw.WHITE, border = hair, r = math.floor(pill_r.h / 2) })
    local arrow = L.arrow
    Draw.rect(bb, px + arrow, py + 1, hair, pill_r.h - 2)
    Draw.rect(bb, px + pill_r.w - arrow, py + 1, hair, pill_r.h - 2)
    -- A spent arrow keeps its place and goes grey; the chevrons point out of the pill.
    local cy = py + pill_r.h / 2
    local reach, depth = S(8), S(5)
    local lcx, rcx = px + arrow / 2, px + pill_r.w - arrow / 2
    local lc = page > 0 and Draw.BLACK or Draw.LIGHT
    local rc = page < pages - 1 and Draw.BLACK or Draw.LIGHT
    Draw.line(bb, lcx + depth, cy - reach, lcx - depth, cy, 4, lc)
    Draw.line(bb, lcx - depth, cy, lcx + depth, cy + reach, 4, lc)
    Draw.line(bb, rcx - depth, cy - reach, rcx + depth, cy, 4, rc)
    Draw.line(bb, rcx + depth, cy, rcx - depth, cy + reach, 4, rc)
    Draw.text(bb, string.format("%d / %d", page + 1, pages), px + pill_r.w / 2, cy, { size = Draw.px2size(S(20)), align = "center", valign = "middle" })
end

-- Drawing: photo and the empty state --------------------------------------------------------------------------------

function Study:paintImage(bb, x, y, w, h)
    local cur = self.session.current
    local header_h = S(40)
    self.hits = {}
    Draw.text(bb, _("Tap anywhere to go back"), x + w / 2, y + header_h / 2, { size = Draw.px2size(S(20)), align = "center", valign = "middle", color = Draw.DARK })
    local img, images = cur and cur.image, self.session.images
    if not img or not images then
        Draw.text(bb, _("No photo on this card."), x + w / 2, y + h / 2, { size = Draw.px2size(S(26)), align = "center", valign = "middle" })
        return
    end
    -- Whole-number scale keeps the dithered picture crisp.
    local scale = math.max(1, math.min(math.floor((w - S(20)) / img.width), math.floor((h - header_h - S(20)) / img.height)))
    local left = x + math.floor((w - img.width * scale) / 2)
    local top = y + header_h + math.floor((h - header_h - img.height * scale) / 2)
    Draw.rect(bb, left - 2, top - 2, img.width * scale + 4, img.height * scale + 4, Draw.WHITE)
    local row = 0
    while row < img.height do
        local band, rows = images:readBand(img, row)
        if not band or rows <= 0 then break end
        for r = 0, rows - 1 do
            local base = r * img.stride
            local run_start
            for px = 0, img.width do
                local black = false
                if px < img.width then
                    local byte = band:byte(base + math.floor(px / 8) + 1)
                    black = math.floor(byte / (2 ^ (7 - px % 8))) % 2 == 1
                end
                if black and not run_start then
                    run_start = px
                elseif not black and run_start then
                    Draw.rect(bb, left + run_start * scale, top + (row + r) * scale, (px - run_start) * scale, scale, Draw.BLACK)
                    run_start = nil
                end
            end
        end
        row = row + rows
    end
end

function Study:paintNoDeck(bb, x, y, w, h)
    local m = S(24)
    self.hits = {}
    local cy = y + S(24)
    Draw.text(bb, _("No deck yet"), x + w / 2, cy, { size = Draw.px2size(S(48)), bold = true, align = "center" })
    cy = cy + S(64)
    local folder = Library.studyDir(self.root) .. "/<deck name>/"
    local text = self.open_error and (self.open_error .. "\n\n") or ""
    text = text .. string.format(_("Study needs a deck converted from Anki. Put it on this device in:\n\n%s\n\nIt holds three files: deck.dat, cards.dat and meta.dat (revlog.dat and images.dat appear or come along).\n\nTo make a deck:\n1. In Anki, export the deck as an .apkg file with scheduling.\n2. Open crossplay.ma-r-s.com/study on a computer, drop the file there, and download the deck folder (or run tools_local/study/study.py setup from the CrossPlay repository).\n3. Copy the folder into the study folder over USB.\n\nThen tap Look again."), folder)
    local used = Draw.para(bb, text, x + m, cy, w - 2 * m, { size = Draw.px2size(S(22)) })
    local door_h, door_m = S(60), S(24)
    local dy = y + h - door_m - door_h
    pill(bb, x + door_m, dy, w - 2 * door_m, door_h, _("Look again"), true, true, Draw.px2size(S(26)))
    self:addHit("again", x + door_m, dy, w - 2 * door_m, door_h)
end

--- Registers a tap target given in absolute paint coordinates; stored body-local, which is what taps arrive in.
function Study:addHit(name, ax, ay, w, h)
    self.hits[name] = { x = ax - self.origin_x, y = ay - self.origin_y, w = w, h = h }
end

function Study:paintBody(bb, x, y, w, h)
    self.origin_x, self.origin_y = x, y
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    if self.view == "deck" and self.session then
        self:paintDeck(bb, x, y, w, h)
    elseif self.view == "card" and self.session and self.session.current then
        self:paintCard(bb, x, y, w, h)
    elseif self.view == "image" and self.session then
        self:paintImage(bb, x, y, w, h)
    else
        self:paintNoDeck(bb, x, y, w, h)
    end
end

-- Input -------------------------------------------------------------------------------------------------------------

local function inRect(r, lx, ly) return r and lx >= r.x and lx < r.x + r.w and ly >= r.y and ly < r.y + r.h end

--- Applies the routed action to the session. Returns true when the screen needs repainting.
function Study:applyCardInput(input, slot)
    local s = self.session
    local cur = s.current
    if not cur then return false end
    local out = Text.routeCardInput({
        answer = cur.face == "a", page = Text.resolveCardPage(cur.page, cur.start_page, cur.pages), pages = cur.pages,
        can_undo = s:canUndo(), has_photo = cur.image ~= nil,
    }, input, slot)
    if out.action == "none" then return false end
    if out.action == "turn" then
        cur.page = out.page
    elseif out.action == "reveal" then
        cur.face = "a"
        cur.page = Text.ANSWER_START_PAGE
        cur.pages = 1
        cur.start_page = 0
    elseif out.action == "undo" then
        s:undo()
    elseif out.action == "grade" then
        if not s:grade(out.rating) then
            self.view = "deck"
        end
    elseif out.action == "photo" then
        self.view = "image"
    end
    return true
end

function Study:onBodyTap(lx, ly, w, h)
    if self.view == "deck" then
        if inRect(self.hits.start, lx, ly) then self:startReviewing(); return false end
        if inRect(self.hits.change, lx, ly) then self:chooseDeck(); return false end
        return false
    elseif self.view == "image" then
        self.view = "card"
        return true
    elseif self.view == "nodeck" then
        if inRect(self.hits.again, lx, ly) then self:lookAgain() end
        return false
    elseif self.view == "card" then
        if not self.session.current then return false end
        local fh = self:footerHeight()
        if ly >= h - fh then
            return self:applyCardInput("footer", math.min(3, math.floor(lx * 4 / w)))
        end
        if inRect(self.hits.photo, lx, ly) then
            self.view = "image"
            return true
        end
        local input = "body"
        local cur = self.session.current
        if cur.pages > 1 and self.card_body then
            local L = Cardface.pagerLayout({ x = 0, y = 0, w = self.card_body.w, h = self.card_body.h }, S(1000) / 1000)
            local hit = Cardface.pagerHit(L, lx, ly - S(40))
            if hit == "previous" then input = "pager_prev"
            elseif hit == "next" then input = "pager_next"
            elseif hit == "between" then input = "pager" end
        end
        return self:applyCardInput(input)
    end
    return false
end

function Study:onBodySwipe(direction)
    if self.view ~= "card" then return false end
    if direction == "north" then return self:applyCardInput("swipe_next") end
    if direction == "south" then return self:applyCardInput("swipe_prev") end
    return false
end

function Study:onKeyNext()
    if self.view == "card" then return self:applyCardInput("key_next") end
    if self.view == "deck" and self.hits.start then self:startReviewing() end
    return false
end

function Study:onKeyPrev()
    if self.view == "card" then return self:applyCardInput("key_prev") end
    return false
end

return Study
