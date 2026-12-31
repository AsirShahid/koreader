--[[--
Trivia screen. Port of CrossPlay's TriviaActivity and TriviaScreens.

A pack of questions kept on the device, two ways to play them:
  Quizmaster: one clue on the screen, the room does the arguing, a tap turns the answer over.
  Solo: four options and a score for the round.
The pack (about 6.6 MB) is downloaded once from the public trivia-pack release; after that playing
never needs the network. Hiding a bad question, the US-questions switch, the difficulty and which
questions were already served are kept on the device.

Left out: sending hidden-question reports to the CrossPlay site (a write to a service, and there is
no account on this device). Reports and their reasons stay in settings/shelf/trivia.lua.
]]

local Core = require("shelf/items/trivia/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Net = require("shelf/items/trivia/net")
local Store = require("shelf/lib/store")
local DataStorage = require("datastorage")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local Blitbuffer = require("ffi/blitbuffer")
local TextBoxWidget = require("ui/widget/textboxwidget")
local _ = require("gettext")

local PACK_URL = "https://github.com/ma-r-s/crossplay/releases/download/trivia-pack/pack.dat"
local MANIFEST_URL = "https://github.com/ma-r-s/crossplay/releases/download/trivia-pack/pack.json"

local Trivia = GameScreen:extend{
    item_id = "trivia",
    title = _("Trivia"),
    rules = _([[A pack of quiz questions, two ways to play.

Quizmaster: the device shows one clue. Read it out, argue, then tap Reveal to turn the answer over. It works alone too, like a flashcard.

Solo: four options and a score. Tap an option; the right one turns black. End shows your score.

Difficulty (on the first screen) runs from level 1, the easiest, to level 5. Any difficulty mixes them. Not every question has options, so solo uses part of the pack.

After an answer, Hide takes a bad question out for good. You can say why, or Undo it. Settings shows how many are hidden and can bring them all back.

Questions only a US player would know are off by default. Settings has the switch.

There is no running score between rounds: a bar game's score belongs to the evening.]]),
}

--- A wrapped paragraph on any background (Draw.para always paints a white one).
local function paraOn(bb, str, x, y, w, opts)
    local tb = TextBoxWidget:new{
        text = tostring(str),
        face = Draw.face(opts),
        width = math.floor(w),
        alignment = opts.align or "left",
        fgcolor = opts.color or Draw.BLACK,
        bgcolor = opts.bgcolor or Blitbuffer.COLOR_WHITE,
    }
    local h = tb:getSize().h
    tb:paintTo(bb, math.floor(x), math.floor(y))
    tb:free()
    return h
end

-- Files ----------------------------------------------------------------------------------------------------

local function dataDir()
    local base = DataStorage:getSettingsDir() .. "/shelf"
    if lfs.attributes(base, "mode") ~= "directory" then lfs.mkdir(base) end
    local dir = base .. "/trivia"
    if lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
    return dir
end

local function packPath() return dataDir() .. "/pack.dat" end
local function statePath() return dataDir() .. "/pack.state" end

local function megabytes(n) return string.format("%.1f", n / 1048576) end

-- Setup -------------------------------------------------------------------------------------------------------

function Trivia:setup()
    local saved = Store.load(self.item_id) or {}
    self.difficulty = saved.difficulty or 0
    if self.difficulty < 0 or self.difficulty > Core.DIFFICULTIES then self.difficulty = 0 end
    self.us = saved.us == true
    self.meta = saved.meta           -- { id, count, bytes }: which build this device holds
    self.reports = saved.reports or {} -- index (as text) -> reason value (0 = none)
    self.rng = Core.newRng(os.time() * 1000 + math.floor(os.clock() * 1000000) % 1000)
    self.score = Core.newScore()
    self.view = "menu"
    self.busy = false
    self.fit_cache = {}
    self:openPack()
    if self.pack then
        self.status = self:menuStatus()
    else
        -- (the first layout happens right after setup, so just prepare the notice)
        self.view = "notice"
        self.status = _("Trivia")
        self.notice = self:noPackNotice()
    end
end

function Trivia:save()
    Store.save(self.item_id, { difficulty = self.difficulty, us = self.us, meta = self.meta, reports = self.reports })
end

function Trivia:closeFiles()
    if self.pack_source then self.pack_source:close() end
    if self.state_source then self.state_source:close() end
    self.pack_source, self.state_source, self.pack, self.state = nil, nil, nil, nil
end

function Trivia:onCloseWidget()
    GameScreen.onCloseWidget(self)
    self:closeFiles()
end

--- Opens pack.dat and its state file. Returns true when the pack is playable.
function Trivia:openPack()
    self:closeFiles()
    local source = Core.fileSource(packPath(), false)
    if not source then return false end
    local pack, err = Core.openPack(source)
    if not pack then
        logger.warn("trivia: pack unreadable:", err)
        source:close()
        return false
    end
    local state_source = Core.fileSource(statePath(), true)
    local state = state_source and Core.openState(state_source, pack:count())
    if not state then
        -- Missing, or a different length because the pack was replaced under it: start fresh. Keeping
        -- stale bytes would hide arbitrary questions with nothing on screen to say so.
        if state_source then state_source:close() end
        local fh = io.open(statePath(), "wb")
        if fh then
            fh:write(string.rep("\0", pack:count()))
            fh:close()
        end
        state_source = Core.fileSource(statePath(), true)
        state = state_source and Core.openState(state_source, pack:count())
        self.reports = {}
    end
    if not state then
        source:close()
        if state_source then state_source:close() end
        return false
    end
    self.pack_source, self.state_source, self.pack, self.state = source, state_source, pack, state
    -- A meta that no longer matches the pack on disk is discarded, never repaired.
    if self.meta and not Core.metaValid(self.meta, pack:count(), source:size()) then self.meta = nil end
    return true
end

function Trivia:menuStatus()
    if not self.pack then return _("No questions yet") end
    local seen, count = self.state:seenCount(), self.pack:count()
    if seen == 0 then
        return count == 1 and _("1 question on this device") or string.format(_("%d questions on this device"), count)
    end
    return string.format(_("%d of %d seen"), seen, count)
end

function Trivia:packLine()
    if not self.pack then return _("No pack on this device yet") end
    local count = self.pack:count()
    local what = count == 1 and _("1 question") or string.format(_("%d questions"), count)
    if self.meta then return string.format(_("%s, build %s"), what, self.meta.id) end
    return string.format(_("%s. Build unknown until you check"), what)
end

-- Notices -----------------------------------------------------------------------------------------------------------

--- A headline, a sentence and up to two rows of buttons: rows = { { { text, callback }, ... }, ... }.
function Trivia:showNotice(head, body, rows)
    self.notice = { head = head, body = body, rows = rows or {} }
    self.view = "notice"
    self:setStatusQuiet(_("Trivia"))
    self:rebuild()
    self:refresh("full")
end

function Trivia:noPackNotice()
    return {
        head = _("No questions"),
        body = _("There is no question pack on this device yet. Connect to Wi-Fi and fetch one; it is about 7 MB."),
        rows = { { { text = _("Get the questions"), callback = function() self:getPack() end } } },
    }
end

-- Views ---------------------------------------------------------------------------------------------------------------

function Trivia:setStatusQuiet(text)
    self.status = text or ""
    if self.title_bar then self.title_bar:setSubTitle(self.status, true) end
end

function Trivia:go(view)
    self.view = view
    if view == "menu" then
        self:setStatusQuiet(self:menuStatus())
    elseif view == "quizmaster" then
        self:setStatusQuiet(self.revealed and _("Answer") or _("Question"))
    elseif view == "solo" then
        self:setStatusQuiet(self.score.asked > 0 and string.format(_("Score %d/%d"), self.score.right, self.score.asked) or _("Solo"))
    elseif view == "settings" then
        self:setStatusQuiet(_("Settings"))
    elseif view == "reason" then
        self:setStatusQuiet(_("Why?"))
    end
    self:rebuild()
    self:refresh("full")
end

--- Back and the close X: one step out of wherever you are.
function Trivia:close()
    local v = self.view
    if v == "menu" then
        GameScreen.close(self)
    elseif v == "quizmaster" or v == "solo" then
        self:endRound()
    elseif v == "notice" then
        if self.pack then self:go("menu") else GameScreen.close(self) end
    elseif v == "reason" then
        self:go("notice")
    else
        self:go("menu")
    end
end

function Trivia:onNext()
    if self.view == "quizmaster" then
        if self.revealed then self:deal() else self:reveal() end
        return true
    elseif self.view == "solo" and self.picked then
        self:deal()
        return true
    end
    return false
end

function Trivia:onPrev()
    if self.view == "quizmaster" or self.view == "solo" or self.view == "reason" then
        self:close()
        return true
    end
    return false
end

function Trivia:getButtons()
    local v = self.view
    if v == "quizmaster" then
        if self.revealed then
            return {
                { text = _("Next"), callback = function() self:deal() end },
                { text = _("Hide"), callback = function() self:hideCurrent() end },
                { text = _("End"), callback = function() self:endRound() end },
            }
        end
        return {
            { text = _("Reveal"), callback = function() self:reveal() end },
            { text = _("End"), callback = function() self:endRound() end },
        }
    elseif v == "solo" then
        if self.chosen then
            return {
                { text = _("Next"), callback = function() self:deal() end },
                { text = _("Hide"), callback = function() self:hideCurrent() end },
                { text = _("End"), callback = function() self:endRound() end },
            }
        end
        return { { text = _("End"), callback = function() self:endRound() end } }
    elseif v == "notice" then
        return self.notice and #self.notice.rows > 0 and self.notice.rows or nil
    elseif v == "settings" then
        return { { text = _("Back to menu"), callback = function() self:go("menu") end } }
    elseif v == "reason" then
        return { { text = _("No reason"), callback = function() self:go("notice") end } }
    end
    return nil
end

function Trivia:getMenuItems()
    local items = {}
    if self.view ~= "menu" and self.pack then
        table.insert(items, { text = _("Back to the menu"), callback = function() self:go("menu") end })
    end
    if self.pack then
        table.insert(items, { text = _("Settings"), callback = function() self:openSettings() end })
    end
    table.insert(items, { text = _("Get the questions (Wi-Fi)"), callback = function() self:getPack() end })
    return items
end

-- Rounds -------------------------------------------------------------------------------------------------------------------

function Trivia:startMode(mode)
    if not self.pack then return end
    if mode == "solo" then self.score = Core.newScore() end
    self.mode = mode
    self.view = mode
    self:deal()
end

--- Deals the next question for the current mode (solo needs one with distractors).
function Trivia:deal()
    local solo = self.mode == "solo"
    self.revealed, self.chosen, self.q, self.choices, self.qindex = false, nil, nil, nil, nil
    local started = os.clock()
    local index, q = Core.chooseQuestion(self.pack, self.state, self.rng, { choice = solo, difficulty = self.difficulty, us = self.us })
    self.last_deal_cpu = os.clock() - started
    if index then
        self.qindex, self.q = index, q
        self.state:setFlag(index, Core.SEEN)
        if solo then self.choices = Core.buildChoices(q, self.rng) end
    end
    self:go(self.mode)
end

function Trivia:reveal()
    if self.view ~= "quizmaster" or not self.q then return end
    self.revealed = true
    self:go("quizmaster")
end

function Trivia:chooseOption(i)
    if self.view ~= "solo" or not self.choices or self.chosen then return false end
    self.chosen = i
    Core.record(self.score, i == self.choices.correct)
    self:go("solo")
    return false
end

function Trivia:endRound()
    if self.view == "quizmaster" then
        self:go("menu")
        return
    end
    local body
    if self.score.asked == 0 then
        body = _("No questions answered, so nothing to score.")
    else
        body = string.format(_("You got %d of %d."), self.score.right, self.score.asked)
    end
    self:showNotice(_("Round over"), body, { { { text = _("Back to menu"), callback = function() self:go("menu") end } } })
end

--- HIDE: takes the question out for good and says so. Offered only once the answer is showing.
function Trivia:hideCurrent()
    if not self.q then return end
    local index = self.qindex
    self.state:setFlag(index, Core.FLAGGED)
    self.reports[tostring(index)] = self.reports[tostring(index)] or 0
    self.reason_index = index
    self.return_mode = self.mode
    local body = string.format(_("That question will not come back. %d hidden so far."), self.state:flaggedCount())
    self:showNotice(_("Hidden"), body, {
        { { text = _("Why?"), callback = function() self:go("reason") end },
          { text = _("Undo"), callback = function() self:unhide() end } },
        { { text = _("Next question"), callback = function()
            self.view = self.return_mode
            self:deal()
        end } },
    })
end

function Trivia:unhide()
    if not self.reason_index then return end
    self.state:clearFlag(self.reason_index, Core.FLAGGED)
    self.reports[tostring(self.reason_index)] = nil
    self.reason_index = nil
    self.view = self.return_mode
    self:deal()
end

function Trivia:setReason(value)
    if self.reason_index and value > 0 then
        self.reports[tostring(self.reason_index)] = value
    end
    self:go("notice")
end

-- Settings ------------------------------------------------------------------------------------------------------------------------

function Trivia:openSettings()
    self:go("settings")
end

function Trivia:hiddenCount() return self.state and self.state:flaggedCount() or 0 end

function Trivia:showAllAgain()
    if self:hiddenCount() == 0 then return end
    local restored = 0
    for i = 0, self.state:count() - 1 do
        if self.state:isFlagged(i) then
            self.state:clearFlag(i, Core.FLAGGED)
            self.reports[tostring(i)] = nil
            restored = restored + 1
        end
    end
    logger.info("trivia: un-hid", restored)
end

function Trivia:settingsRows()
    local hidden = self:hiddenCount()
    return {
        { label = _("US questions"), value = self.us and _("ON") or _("OFF"),
          sub = _("Off hides clues only a US player would know"), id = "us" },
        { label = _("Check for a newer pack"), value = _("Wi-Fi"), sub = self:packLine(), id = "sync" },
        { label = _("Hidden questions"), value = tostring(hidden),
          sub = hidden == 0 and _("Nothing is hidden on this device") or _("Tap to show them all again"), id = "hidden" },
    }
end

-- Downloads ---------------------------------------------------------------------------------------------------------------------------

function Trivia:getPack()
    if self.busy then return end
    require("shelf/lib/netmeter").runOnline(function() self:fetchPack() end, "Trivia pack download")
end

function Trivia:fetchPack()
    if self.busy then return end
    -- Room first: the pack is about 7 MB and this device may be nearly full.
    local usage = require("util").diskUsage(dataDir())
    local room = Core.roomFor(usage.available ~= nil, usage.available or 0, Core.PACK_FREE_FLOOR_BYTES)
    if room == "toosmall" then
        self:showNotice(_("No room"),
            string.format(_("The questions need about %d MB free and this device has %d MB. Delete something, then try again. Nothing was written."),
                Core.PACK_FREE_FLOOR_BYTES / 1048576, math.floor(usage.available / 1048576)),
            { { { text = _("Try again"), callback = function() self:getPack() end } } })
        return
    end
    self.busy = true
    self:showNotice(_("Fetching"), _("Starting."), {})
    UIManager:forceRePaint()
    self:later(0.1, function()
        local ok, err = pcall(function() self:fetchPackNow() end)
        self.busy = false
        if not ok then
            logger.warn("trivia: download failed:", err)
            self:showNotice(_("No answer"), _("The download did not work. Nothing was changed."),
                { { { text = _("Try again"), callback = function() self:getPack() end } } })
        end
    end)
end

function Trivia:fetchPackNow()
    local last = 0
    local total
    local function progress(got)
        if got - last >= 524288 then
            last = got
            self.notice.body = string.format(_("Fetching the questions: %s MB so far."), megabytes(got))
            self:refreshBody()
            UIManager:forceRePaint()
        end
    end
    self:closeFiles()
    local bytes, err = Net.download(PACK_URL, packPath(), progress, 30, 900)
    if not bytes then
        self:openPack()
        self:showNotice(_("No answer"), string.format(_("The download did not work (%s). Nothing was changed."), tostring(err)),
            { { { text = _("Try again"), callback = function() self:getPack() end } } })
        return
    end
    if not self:openPack() then
        os.remove(packPath())
        self:showNotice(_("Bad pack"), _("Downloaded, but the pack did not open."),
            { { { text = _("Try again"), callback = function() self:getPack() end } } })
        return
    end
    -- The manifest in the same breath: without it the device cannot name the build it holds.
    local man = self:fetchManifest()
    if not self:adoptManifest(man) then logger.info("trivia: pack downloaded but its build is unknown") end
    local body = string.format(_("%d questions on this device. Ready when you are."), self.pack:count())
    self:showNotice(_("Ready"), body, { { { text = _("Play"), callback = function() self:go("menu") end } } })
end

function Trivia:fetchManifest()
    local body = Net.get(MANIFEST_URL, 15, 30)
    return Core.parseManifest(body)
end

--- Records the build id from a manifest that describes exactly the pack on this device (same count
-- and byte size). Anything else is refused: an id the device does not hold would mislabel its reports.
function Trivia:adoptManifest(man)
    if not man or not man.valid or not self.pack then return false end
    if man.count ~= self.pack:count() or man.bytes ~= self.pack_source:size() then return false end
    self.meta = { id = man.id, count = man.count, bytes = man.bytes }
    self:save()
    return true
end

--- Settings > check for a newer pack: fetches pack.json and says what it found.
function Trivia:sync()
    if self.busy then return end
    require("shelf/lib/netmeter").runOnline(function()
        self.busy = true
        self:showNotice(_("Checking"), _("Checking for a newer pack."), {})
        UIManager:forceRePaint()
        self:later(0.1, function()
            local ok, err = pcall(function() self:syncNow() end)
            self.busy = false
            if not ok then
                logger.warn("trivia: sync failed:", err)
                self:showNotice(_("Not checked"), _("Could not check for a newer pack."),
                    { { { text = _("Back"), callback = function() self:go("settings") end } } })
            end
        end)
    end)
end

function Trivia:syncNow()
    local man = self:fetchManifest()
    -- A device that does not know its build adopts the published one when it describes exactly this pack.
    if not self.meta then self:adoptManifest(man) end
    local verdict = Core.compare(self.meta, man)
    local back = { { { text = _("Back"), callback = function() self:go("settings") end } } }
    if verdict == "current" then
        self:showNotice(_("Up to date"), _("You have the newest questions."), back)
    elseif verdict == "newer" then
        self:showNotice(_("Newer pack"),
            string.format(_("A newer pack is ready: %d questions, %s MB. This takes a minute or two."), man.count, megabytes(man.bytes)),
            { { { text = _("Get it"), callback = function() self:getPack() end } }, back[1] })
    elseif verdict == "unknown" then
        self:showNotice(_("Different pack"),
            string.format(_("This device holds %d questions and a different pack is published. Fetching it will settle it."), self.pack:count()),
            { { { text = _("Get it"), callback = function() self:getPack() end } }, back[1] })
    else
        self:showNotice(_("Not checked"), _("Could not check for a newer pack. Try again when you are online."), back)
    end
end

-- Drawing helpers -----------------------------------------------------------------------------------------------------------------------

--- Largest font size (from max_px down) at which `text` wraps to fit w x h. Cached.
function Trivia:fitSize(text, w, h, max_px, min_px, bold)
    local key = w .. "x" .. h .. (bold and "b" or "n") .. text
    local v = self.fit_cache[key]
    if v then return v end
    v = Draw.px2size(min_px)
    for px = max_px, min_px, -2 do
        local size = Draw.px2size(px)
        if Draw.paraHeight(text, w, { size = size, bold = bold }) <= h then v = size break end
    end
    if #self.fit_cache_keys > 200 then self.fit_cache, self.fit_cache_keys = {}, {} end
    self.fit_cache[key] = v
    self.fit_cache_keys[#self.fit_cache_keys + 1] = key
    return v
end
Trivia.fit_cache_keys = {}

--- Prose in a box: fitted size, centred vertically when `middle`.
function Trivia:paintProse(bb, text, x, y, w, h, opts)
    opts = opts or {}
    local size = self:fitSize(text, w, h, opts.max_px or Draw.S(34), opts.min_px or Draw.S(12), opts.bold)
    local th = Draw.paraHeight(text, w, { size = size, bold = opts.bold })
    local top = y
    if opts.middle then top = y + math.max(0, math.floor((h - th) / 2)) end
    paraOn(bb, text, x, top, w, { size = size, bold = opts.bold, align = opts.align or "left", color = opts.color, bgcolor = opts.bgcolor })
    return th
end

local function drawPips(bb, x, y, level)
    if level <= 0 then return end
    local pip, gap = Draw.S(5), Draw.S(4)
    for i = 1, Core.DIFFICULTIES do
        local px = x + (i - 1) * (pip + gap)
        if i <= level then Draw.rect(bb, px, y, pip, pip, Draw.BLACK)
        else Draw.frame(bb, px, y, pip, pip, 2, Draw.BLACK) end
    end
    Draw.text(bb, _("Difficulty"), x + Core.DIFFICULTIES * (pip + gap) + Draw.S(4), y + pip / 2,
        { size = Draw.px2size(Draw.S(15)), valign = "middle" })
end

-- Menu --------------------------------------------------------------------------------------------------------------------------------

function Trivia:menuLayout(w, h)
    local m = Draw.S(14)
    local row_h = Draw.S(48)
    local gap = Draw.S(6)
    local rows_top = h - m - 2 * row_h - gap
    local card_h = math.floor((rows_top - m - gap - Draw.S(10)) / 2)
    card_h = math.min(card_h, Draw.S(130))
    local top = m + math.floor((rows_top - m - 2 * card_h - gap) / 2)
    return { m = m, row_h = row_h, gap = gap, rows_top = rows_top, card_h = card_h, top = top }
end

function Trivia:difficultyLine()
    if self.difficulty == 0 then return _("Any difficulty") end
    return string.format(_("Level %d of %d"), self.difficulty, Core.DIFFICULTIES)
end

function Trivia:paintMenu(bb, x, y, w, h)
    local L = self:menuLayout(w, h)
    local function card(cy, title, under, filled)
        local bx, bw = x + L.m, w - 2 * L.m
        if filled then Draw.rect(bb, bx, y + cy, bw, L.card_h, Draw.BLACK)
        else Draw.frame(bb, bx, y + cy, bw, L.card_h, Draw.S(1) + 1, Draw.BLACK) end
        local ink = filled and Draw.WHITE or Draw.BLACK
        Draw.text(bb, title, x + w / 2, y + cy + L.card_h / 2 - Draw.S(14),
            { size = Draw.px2size(Draw.S(36)), bold = true, align = "center", valign = "middle", color = ink })
        Draw.text(bb, under, x + w / 2, y + cy + L.card_h / 2 + Draw.S(24),
            { size = Draw.px2size(Draw.S(19)), align = "center", valign = "middle", color = ink })
    end
    card(L.top, _("Quizmaster"), _("Read it out, argue, reveal"), true)
    card(L.top + L.card_h + L.gap, _("Solo"), _("Four options, scored"), false)
    local function row(ry, label, value)
        Draw.box(bb, x + L.m, y + ry, w - 2 * L.m, L.row_h, { fill = Draw.WHITE, border = Draw.S(1) + 1, r = Draw.S(3) })
        local size = Draw.px2size(math.floor(L.row_h * 0.42))
        Draw.text(bb, label, x + L.m + Draw.S(10), y + ry + L.row_h / 2, { size = size, bold = true, valign = "middle" })
        if value then Draw.text(bb, value, x + w - L.m - Draw.S(10), y + ry + L.row_h / 2, { size = size, align = "right", valign = "middle" }) end
    end
    row(L.rows_top, _("Difficulty"), self:difficultyLine())
    row(L.rows_top + L.row_h + L.gap, _("Settings"))
end

function Trivia:tapMenu(lx, ly, w, h)
    local L = self:menuLayout(w, h)
    if lx < L.m or lx > w - L.m then return false end
    if ly >= L.top and ly < L.top + L.card_h then
        self:startMode("quizmaster")
    elseif ly >= L.top + L.card_h + L.gap and ly < L.top + 2 * L.card_h + L.gap then
        self:startMode("solo")
    elseif ly >= L.rows_top and ly < L.rows_top + L.row_h then
        -- Difficulty stays on the front door: a per-session mood, not a preference.
        self.difficulty = (self.difficulty + 1) % (Core.DIFFICULTIES + 1)
        self:save()
        return true
    elseif ly >= L.rows_top + L.row_h + L.gap and ly < L.rows_top + 2 * L.row_h + L.gap then
        self:openSettings()
    end
    return false
end

-- Question screens --------------------------------------------------------------------------------------------------------------------------

function Trivia:paintQuestion(bb, x, y, w, h)
    local m = Draw.S(14)
    local q = self.q
    if q then drawPips(bb, x + m, y + Draw.S(12), q.difficulty) end
    local top = y + Draw.S(34)
    if not q then
        local msg = self.mode == "solo" and _("No multiple-choice question is available at this difficulty. Try another level.")
            or _("No question available. Try another difficulty.")
        self:paintProse(bb, msg, x + m, top, w - 2 * m, h - Draw.S(60), { middle = true, align = "center" })
        return
    end
    if self.revealed then
        local answer_h = Draw.S(70)
        local alts = #q.alts > 0 and (_("Also accepted: ") .. table.concat(q.alts, "; ")) or nil
        local alts_h = alts and Draw.S(34) or 0
        local clue_h = h - (top - y) - answer_h - alts_h - Draw.S(30)
        self:paintProse(bb, q.clue, x + m, top, w - 2 * m, clue_h, { middle = true, align = "center" })
        local ay = y + h - answer_h - alts_h - Draw.S(8)
        Draw.rect(bb, x + m, ay - Draw.S(4), w - 2 * m, 2, Draw.BLACK)
        self:paintProse(bb, q.answer, x + m, ay, w - 2 * m, answer_h, { middle = true, align = "center", bold = true, max_px = Draw.S(40) })
        if alts then
            Draw.text(bb, alts, x + w / 2, ay + answer_h + Draw.S(2), { size = Draw.px2size(Draw.S(16)), align = "center", maxw = w - 2 * m })
        end
    else
        self:paintProse(bb, q.clue, x + m, top, w - 2 * m, h - (top - y) - Draw.S(16), { middle = true, align = "center" })
    end
end

function Trivia:optionLayout(w, h)
    local m = Draw.S(14)
    local gap = Draw.S(4)
    local opt_h = Draw.S(46)
    local total = Core.OPTIONS * opt_h + (Core.OPTIONS - 1) * gap
    return { m = m, gap = gap, opt_h = opt_h, top = h - total - m, total = total }
end

function Trivia:paintSolo(bb, x, y, w, h)
    local m = Draw.S(14)
    local q = self.q
    local L = self:optionLayout(w, h)
    if q then drawPips(bb, x + m, y + Draw.S(12), q.difficulty) end
    local top = y + Draw.S(34)
    if not q or not self.choices then
        self:paintProse(bb, _("No multiple-choice question is available at this difficulty. Try another level."), x + m, top,
            w - 2 * m, h - Draw.S(60), { middle = true, align = "center" })
        return
    end
    self:paintProse(bb, q.clue, x + m, top, w - 2 * m, L.top - (top - y) - Draw.S(10), { middle = true, align = "left" })
    for i = 1, Core.OPTIONS do
        local oy = y + L.top + (i - 1) * (L.opt_h + L.gap)
        local ox, ow = x + L.m, w - 2 * L.m
        local is_correct = self.chosen and i == self.choices.correct
        local wrong_pick = self.chosen == i and i ~= self.choices.correct
        local right = Draw.ink("green", Draw.BLACK, 0x60)
        local wrong = Draw.ink("red", Draw.BLACK, 0x58)
        if is_correct then
            Draw.rect(bb, ox, oy, ow, L.opt_h, right)
        else
            Draw.rect(bb, ox, oy, ow, L.opt_h, Draw.WHITE)
            Draw.frame(bb, ox, oy, ow, L.opt_h, wrong_pick and Draw.S(2) + 2 or 2, wrong_pick and wrong or Draw.BLACK)
        end
        local pad = Draw.S(12)
        self:paintProse(bb, self.choices.option[i], ox + pad + Draw.S(6), oy + Draw.S(3), ow - 2 * pad - Draw.S(12), L.opt_h - Draw.S(6),
            { middle = true, align = "center", max_px = Draw.S(24), min_px = Draw.S(11),
              color = is_correct and Draw.WHITE or Draw.BLACK, bgcolor = is_correct and right or Draw.WHITE })
        if self.chosen == i then
            -- The player's own pick: a tab on the left edge, white on the black box, black elsewhere.
            Draw.rect(bb, ox + Draw.S(3), oy + Draw.S(3), Draw.S(4), L.opt_h - Draw.S(6), is_correct and Draw.WHITE or wrong_pick and wrong or Draw.BLACK)
        end
    end
end

function Trivia:tapSolo(lx, ly, w, h)
    if not self.choices or self.chosen then return false end
    local L = self:optionLayout(w, h)
    if lx < L.m or lx > w - L.m then return false end
    for i = 1, Core.OPTIONS do
        local oy = L.top + (i - 1) * (L.opt_h + L.gap)
        if ly >= oy and ly < oy + L.opt_h then return self:chooseOption(i) end
    end
    return false
end

-- Notice, settings and reason screens -------------------------------------------------------------------------------------------------------

function Trivia:paintNotice(bb, x, y, w, h)
    local n = self.notice
    if not n then return end
    local m = Draw.S(14)
    Draw.text(bb, n.head, x + w / 2, y + Draw.S(70),
        { size = Draw.px2size(Draw.S(40)), bold = true, align = "center", valign = "middle", maxw = w - 2 * m })
    self:paintProse(bb, n.body, x + m + Draw.S(10), y + Draw.S(120), w - 2 * m - Draw.S(20), Draw.S(200), { align = "center", max_px = Draw.S(26) })
end

function Trivia:paintSettings(bb, x, y, w, h)
    local m = Draw.S(14)
    local row_h = Draw.S(70)
    for i, r in ipairs(self:settingsRows()) do
        local ry = y + m + (i - 1) * (row_h + Draw.S(5))
        Draw.box(bb, x + m, ry, w - 2 * m, row_h, { fill = Draw.WHITE, border = Draw.S(1) + 1, r = Draw.S(3) })
        Draw.text(bb, r.label, x + m + Draw.S(10), ry + Draw.S(14), { size = Draw.px2size(Draw.S(24)), bold = true, valign = "middle" })
        Draw.text(bb, r.value, x + w - m - Draw.S(10), ry + Draw.S(14), { size = Draw.px2size(Draw.S(24)), align = "right", valign = "middle" })
        Draw.text(bb, r.sub, x + m + Draw.S(10), ry + Draw.S(48), { size = Draw.px2size(Draw.S(15)), valign = "middle", maxw = w - 2 * m - Draw.S(20), color = Draw.DARK })
    end
end

function Trivia:tapSettings(lx, ly, w, h)
    local m = Draw.S(14)
    local row_h = Draw.S(70)
    local rows = self:settingsRows()
    for i, r in ipairs(rows) do
        local ry = m + (i - 1) * (row_h + Draw.S(5))
        if ly >= ry and ly < ry + row_h and lx >= m and lx <= w - m then
            if r.id == "us" then
                self.us = not self.us
                self:save()
            elseif r.id == "sync" then
                self:sync()
                return false
            elseif r.id == "hidden" then
                self:showAllAgain()
                self:save()
            end
            return true
        end
    end
    return false
end

function Trivia:reasonRowsList()
    return Core.reasonRows(self.mode == "solo", not self.us)
end

function Trivia:paintReason(bb, x, y, w, h)
    local m = Draw.S(14)
    local row_h = Draw.S(46)
    for i, r in ipairs(self:reasonRowsList()) do
        local ry = y + m + (i - 1) * (row_h + Draw.S(4))
        Draw.box(bb, x + m, ry, w - 2 * m, row_h, { fill = Draw.WHITE, border = Draw.S(1) + 1, r = Draw.S(3) })
        Draw.text(bb, _(r.label), x + m + Draw.S(12), ry + row_h / 2, { size = Draw.px2size(Draw.S(24)), valign = "middle", bold = true })
    end
end

function Trivia:tapReason(lx, ly, w, h)
    local m = Draw.S(14)
    local row_h = Draw.S(46)
    for i, r in ipairs(self:reasonRowsList()) do
        local ry = m + (i - 1) * (row_h + Draw.S(4))
        if ly >= ry and ly < ry + row_h and lx >= m and lx <= w - m then
            self:setReason(r.value)
            return false
        end
    end
    return false
end

-- Dispatch ------------------------------------------------------------------------------------------------------------------------------------

function Trivia:paintBody(bb, x, y, w, h)
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    local v = self.view
    if v == "quizmaster" then self:paintQuestion(bb, x, y, w, h)
    elseif v == "solo" then self:paintSolo(bb, x, y, w, h)
    elseif v == "notice" then self:paintNotice(bb, x, y, w, h)
    elseif v == "settings" then self:paintSettings(bb, x, y, w, h)
    elseif v == "reason" then self:paintReason(bb, x, y, w, h)
    else self:paintMenu(bb, x, y, w, h) end
end

function Trivia:onBodyTap(lx, ly, w, h)
    if self.busy then return false end
    local v = self.view
    if v == "solo" then return self:tapSolo(lx, ly, w, h)
    elseif v == "settings" then return self:tapSettings(lx, ly, w, h)
    elseif v == "reason" then return self:tapReason(lx, ly, w, h)
    elseif v == "menu" then return self:tapMenu(lx, ly, w, h)
    end
    return false
end

-- Page buttons: next question, or reveal.
function Trivia:onKeyNext()
    if self.view == "quizmaster" then
        if self.revealed then self:deal() else self:reveal() end
    elseif self.view == "solo" and self.chosen then
        self:deal()
    end
end

return Trivia
