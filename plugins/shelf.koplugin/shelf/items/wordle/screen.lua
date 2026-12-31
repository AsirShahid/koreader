--[[--
Wordle screen. Port of CrossPlay's WordleActivity and WordleScreens.

Same shape as Connections: one download puts every past answer and the accepted-guess list on the
device, and after that playing never needs the network. A day is a day's word (there is no free
play): today's game is the way in from the menu, older days come from the archive calendar.
The on-screen keyboard is drawn in the body; page buttons also work (next = enter, previous = delete).

Marks, in black and white and gray:
  right letter, right spot : solid black with a white letter
  right letter, wrong spot : heavy border and a dot in the corner
  not in the word          : light gray fill
  unused key               : plain thin outline
]]

local Core = require("shelf/items/wordle/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Layout = require("shelf/items/wordle/layout")
local Net = require("shelf/items/wordle/net")
local Store = require("shelf/lib/store")
local DataStorage = require("datastorage")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local _ = require("gettext")

local ERA1_URL = "https://raw.githubusercontent.com/mfilej/wrdl/main/solutions-era1.txt"
local RECENT_URL = "https://raw.githubusercontent.com/mfilej/wrdl/main/solutions.txt"
local WORDS_URL = "https://raw.githubusercontent.com/mfilej/wrdl/main/valid.txt"
local DAILY_URL = "https://www.nytimes.com/svc/wordle/v2/%04d-%02d-%02d.json"
-- A gap longer than this is fetched from the archive rather than day by day.
local MAX_DAILY_FETCHES = 14

local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local MONTH_NAMES = { "January", "February", "March", "April", "May", "June", "July", "August", "September",
                      "October", "November", "December" }

local Wordle = GameScreen:extend{
    item_id = "wordle",
    title = _("Wordle"),
    rules = _([[Guess the five-letter word in six tries. It is the same word as the New York Times Wordle that day.

Tap letters, then Enter. Each letter is then marked:

Solid black: the letter is in the word, in this spot.
Heavy border and a dot: the letter is in the word, somewhere else.
Light gray: the letter is not in the word.

A guess must be a word from the list, or it stays in its row and you are told. A new word comes every day. Older days are in the Archive.

Only days finished on their own date count towards your record and streak. A day played from the archive is marked on the calendar and counts for nothing else.]]),
    rules_colour = {
        { _("Solid black: the letter"), _("Green: the letter") },
        { _("Heavy border and a dot: the letter"), _("Yellow with a dot: the letter") },
    },
}

-- Files ----------------------------------------------------------------------------------------------------

local function dataDir()
    local base = DataStorage:getSettingsDir() .. "/shelf"
    if lfs.attributes(base, "mode") ~= "directory" then lfs.mkdir(base) end
    local dir = base .. "/wordle"
    if lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
    return dir
end

local function readFile(path)
    local fh = io.open(path, "rb")
    if not fh then return nil end
    local text = fh:read("*a")
    fh:close()
    return text
end

local function writeFileAtomic(path, text)
    local tmp = path .. ".tmp"
    local fh = io.open(tmp, "wb")
    if not fh then return false end
    local ok = fh:write(text)
    fh:close()
    if not ok then os.remove(tmp) return false end
    os.remove(path)
    return os.rename(tmp, path) and true or false
end

local function formatDay(day, with_year)
    local y, m, d = Core.dateOfDay(day)
    if with_year then return string.format("%d %s %d", d, MONTHS[m], y) end
    return string.format("%s %d", MONTHS[m], d)
end

-- Setup and persistence -----------------------------------------------------------------------------------

function Wordle:setup()
    local saved = Store.load(self.item_id) or {}
    self.results = saved.results or {}   -- day -> result byte
    self.games = saved.games or {}       -- day -> "ANSWER GUESS GUESS"
    self.view = "menu"
    self.message_text = nil
    self.game = nil
    self.busy = false
    self:loadData()
    self.status = self:menuStatus()
end

function Wordle:loadData()
    self.answers = readFile(dataDir() .. "/answers.dat") or ""
    self.words = nil
    self.word_count = 0
    local text = readFile(dataDir() .. "/words.dat")
    if text and #text > 0 and #text % Core.LETTERS == 0 then
        self.words = text
        self.word_count = #text / Core.LETTERS
    end
end

function Wordle:save()
    self:storeGame()
    Store.save(self.item_id, { results = self.results, games = self.games })
end

function Wordle:storeGame()
    local g = self.game
    if g and g:guesses() > 0 then self.games[g.day] = g:save() end
end

--- Today's day index; with no trusted clock, the newest puzzle held stands in for today.
function Wordle:today()
    return Core.todayIndex() or Core.lastKnownDay(self.answers)
end

--- The puzzle the menu offers: today's, or the newest held when today's is not here yet.
function Wordle:newestDay()
    local last = Core.lastKnownDay(self.answers)
    local now = self:today()
    return last < now and last or now
end

function Wordle:nextUnfinished()
    for day = self:newestDay(), 0, -1 do
        if not Core.isFinished(self.results[day]) and Core.answerFor(self.answers, day) then return day end
    end
    return nil
end

function Wordle:menuStatus()
    if self:newestDay() < 0 then return _("No puzzles yet") end
    return string.format(_("%d puzzles on this device"), self:newestDay() + 1)
end

-- Playing a day --------------------------------------------------------------------------------------------------

function Wordle:openDay(day)
    local answer = Core.answerFor(self.answers, day)
    if not answer then return false end
    if not self.words then
        self:message(_("The word list is missing. Tap Get puzzles to download it again."))
        return false
    end
    self:storeGame()
    local saved = self.games[day]
    self.game = saved and Core.loadGame(day, saved) or Core.newGame(day, answer)
    if self.game.answer ~= answer then self.game = Core.newGame(day, answer) end
    if (self.results[day] or 0) == 0 then
        Core.putResult(self.results, day, Core.STARTED + (day == self:today() and Core.ON_THE_DAY or 0))
    end
    self.message_text = nil
    self:enterView("game")
    return true
end

function Wordle:isListed(word)
    return Core.isWord(self.words, self.word_count, word)
end

function Wordle:pressKey(key)
    local g = self.game
    if not g or g:over() then return false end
    self.message_text = nil
    if key == Layout.ENTER then
        self:doSubmit()
    elseif key == Layout.DELETE then
        g:erase()
    else
        g:type(key)
    end
    return true
end

function Wordle:doSubmit()
    local g = self.game
    local verdict = g:submit(function(word) return self:isListed(word) end)
    if verdict == "notaword" then
        self.message_text = _("Not in the word list.")
    elseif verdict == "scored" then
        self:storeGame()
    elseif verdict == "won" or verdict == "lost" then
        self:storeGame()
        -- The first finish is the one kept; a finish on the puzzle's own date is what the record counts.
        local before = Core.resultValue(self.results[g.day])
        if before == 0 or before == Core.STARTED then
            local value = verdict == "won" and g:guesses() or Core.LOST
            local on_day = g.day == self:today()
            Core.putResult(self.results, g.day, value + (on_day and Core.ON_THE_DAY or 0))
        end
        Store.save(self.item_id, { results = self.results, games = self.games })
        self:setStatusQuiet(self:gameStatus())
        self:rebuild()
        self:refresh("full")
    end
end

function Wordle:gameStatus()
    local g = self.game
    if not g then return "" end
    if g:over() then
        local how = g.status == "won" and string.format("%d / %d", g:guesses(), Core.ROWS) or string.format("X / %d", Core.ROWS)
        return string.format(_("The word: %s   %s"), g.answer, how)
    end
    return formatDay(g.day, true)
end

-- Views -------------------------------------------------------------------------------------------------------------

function Wordle:setStatusQuiet(text)
    self.status = text or ""
    if self.title_bar then self.title_bar:setSubTitle(self.status, true) end
end

function Wordle:enterView(view)
    self.view = view
    if view == "menu" then
        self:setStatusQuiet(self:menuStatus())
    elseif view == "game" then
        self:setStatusQuiet(self:gameStatus())
    elseif view == "archive" then
        if not self.cal_year then self:showMonthOf(self:newestDay()) end
        self:setStatusQuiet(self:archiveStatus())
    elseif view == "howto" then
        self:setStatusQuiet(_("How to play"))
    end
    self:rebuild()
    self:refresh("full")
end

function Wordle:close()
    if self.view ~= "menu" then
        if self.view == "game" then self:storeGame() end
        self:enterView("menu")
        return
    end
    GameScreen.close(self)
end

function Wordle:getButtons()
    if self.view == "game" and self.game and self.game:over() then
        return {
            { text = _("Archive"), callback = function()
                self:showMonthOf(self.game.day)
                self:enterView("archive")
            end },
            { text = _("Next"), enabled = self:nextUnfinished() ~= nil, callback = function()
                local nxt = self:nextUnfinished()
                if nxt then self:openDay(nxt) end
            end },
        }
    end
    return nil
end

function Wordle:getMenuItems()
    local items = {}
    if self.view ~= "menu" then
        table.insert(items, { text = _("Back to the menu"), callback = function() if self.view == "game" then self:storeGame() end self:enterView("menu") end })
    end
    table.insert(items, { text = _("Archive"), callback = function()
        if self:newestDay() >= 0 then self:showMonthOf(self:newestDay()) self:enterView("archive") else self:message(_("Get the puzzles first.")) end
    end })
    table.insert(items, { text = _("Get puzzles (Wi-Fi)"), callback = function() self:getPuzzles() end })
    return items
end

-- Download -------------------------------------------------------------------------------------------------------------

function Wordle:getPuzzles()
    if self.busy then return end
    require("shelf/lib/netmeter").runOnline(function() self:fetchPuzzles() end, "Wordle puzzle download")
end

function Wordle:progress(text)
    self:setStatus(text)
    UIManager:forceRePaint()
end

function Wordle:fetchPuzzles()
    if self.busy then return end
    self.busy = true
    self:progress(_("Downloading puzzles\u{2026}"))
    self:later(0.1, function()
        local ok, err = pcall(function() self:fetchPuzzlesNow() end)
        self.busy = false
        if not ok then
            logger.warn("wordle: download failed:", err)
            self:setStatusQuiet(self.view == "menu" and self:menuStatus() or self.status)
            self:refresh()
            self:message(_("The puzzles could not be read. Nothing was changed."))
        end
    end)
end

function Wordle:failed(text)
    self:setStatusQuiet(self.view == "menu" and self:menuStatus() or self.status)
    self:refresh()
    self:message(text)
end

function Wordle:fetchPuzzlesNow()
    local answers = self.answers
    local now = Core.todayIndex() or Core.lastKnownDay(answers)
    local held = Core.lastKnownDay(answers)
    local have_words = self.words ~= nil
    if not have_words or held < 0 or now - held > MAX_DAILY_FETCHES then
        -- The whole archive: both answer files and the guess list.
        local gathered = answers
        for i, url in ipairs({ ERA1_URL, RECENT_URL }) do
            self:progress(string.format(_("Downloading answers (%d of 3)\u{2026}"), i))
            local body, err = Net.get(url, 15, 90)
            if not body then
                return self:failed(string.format(_("Could not download the puzzles: %s.\n\nYour saved puzzles are unchanged."), tostring(err)))
            end
            gathered = Core.addAnswerLines(gathered, body)
        end
        self:progress(string.format(_("Downloading words (%d of 3)\u{2026}"), 3))
        local text, err = Net.get(WORDS_URL, 15, 90)
        if not text then
            return self:failed(string.format(_("Could not download the word list: %s.\n\nYour saved puzzles are unchanged."), tostring(err)))
        end
        local list, count = Core.buildWordList(text)
        if Core.lastKnownDay(gathered) < 0 or count < 1000 then
            return self:failed(_("The download did not look right. Nothing was changed."))
        end
        if not writeFileAtomic(dataDir() .. "/words.dat", list) then
            return self:failed(_("Could not save the word list on this device."))
        end
        self.words, self.word_count = list, count
        answers = gathered
    end

    -- The days the archive has not caught up with, never past today, so nothing here is a word
    -- nobody has played yet.
    local fetches = 0
    local day = Core.lastKnownDay(answers) + 1
    while day <= now and fetches < MAX_DAILY_FETCHES do
        local y, m, d = Core.dateOfDay(day)
        self:progress(string.format(_("Getting %s\u{2026}"), formatDay(day, false)))
        local body = Net.get(string.format(DAILY_URL, y, m, d), 15, 30)
        local got, word
        if body then got, word = Core.parseDailyJson(body) end
        if not got or got ~= day then
            logger.warn("wordle: day", day, "from NYT failed")
            break
        end
        answers = Core.putAnswer(answers, day, word)
        day = day + 1
        fetches = fetches + 1
    end

    -- A day the archive skipped (it happens): fill it from NYT too, newest first, within the same budget.
    local gaps = Core.missingDays(answers)
    for i = #gaps, 1, -1 do
        if fetches >= MAX_DAILY_FETCHES then break end
        local y, m, d = Core.dateOfDay(gaps[i])
        self:progress(string.format(_("Getting %s\u{2026}"), formatDay(gaps[i], false)))
        local body = Net.get(string.format(DAILY_URL, y, m, d), 15, 30)
        local got, word
        if body then got, word = Core.parseDailyJson(body) end
        if got and got == gaps[i] then answers = Core.putAnswer(answers, got, word) end
        fetches = fetches + 1
    end

    if not writeFileAtomic(dataDir() .. "/answers.dat", answers) then
        return self:failed(_("Could not save the puzzles on this device."))
    end
    self.answers = answers
    self.cal_year, self.cal_month = nil, nil
    self:setStatusQuiet(self:menuStatus())
    self:refresh("full")
    self:message(string.format(_("%d puzzles are ready. They work without a network now."), Core.lastKnownDay(answers) + 1))
end

-- Drawing helpers -------------------------------------------------------------------------------------------------------

--- One tile or key.
local function drawCell(bb, x, y, w, h, letter, mark, size, is_key)
    local ink = Draw.BLACK
    if mark == Core.CORRECT then
        Draw.rect(bb, x, y, w, h, Draw.ink("green", Draw.BLACK, 0x60))
        ink = Draw.WHITE
    elseif mark == Core.PRESENT then
        Draw.rect(bb, x, y, w, h, Draw.ink("yellow", Draw.WHITE, 0xC4))
        Draw.frame(bb, x, y, w, h, math.max(4, math.floor(h * 0.06)), Draw.BLACK)
        local r = math.max(5, math.floor(h * 0.07))
        Draw.disc(bb, x + w - r - math.floor(h * 0.1), y + r + math.floor(h * 0.1), r, Draw.BLACK)
    elseif mark == Core.ABSENT then
        Draw.rect(bb, x, y, w, h, Draw.LIGHT)
        Draw.frame(bb, x, y, w, h, 2, Draw.GRAY)
        ink = Draw.BLACK
    elseif mark == Core.TYPED then
        Draw.rect(bb, x, y, w, h, Draw.WHITE)
        Draw.frame(bb, x, y, w, h, math.max(3, math.floor(h * 0.045)), Draw.BLACK)
    else
        Draw.rect(bb, x, y, w, h, Draw.WHITE)
        Draw.frame(bb, x, y, w, h, is_key and 2 or 2, is_key and Draw.BLACK or Draw.GRAY)
    end
    if letter and letter ~= "" then
        Draw.text(bb, letter, x + w / 2, y + h / 2, { size = size, bold = true, align = "center", valign = "middle", color = ink })
    end
end

-- Game painting ----------------------------------------------------------------------------------------------------------------

function Wordle:gameLayout(w, h)
    local m = Draw.S(8)
    local msg_h = Draw.S(22)
    local key_h = Draw.S(50)
    local key_gap = Draw.S(3)
    local kb_h = 3 * key_h + 2 * key_gap
    local tgap = Draw.S(4)
    local tile = math.floor((h - msg_h - kb_h - 3 * m - 5 * tgap) / 6)
    tile = math.min(tile, Draw.S(80), math.floor((w - 2 * m - 4 * tgap) / 5))
    local grid_w = 5 * tile + 4 * tgap
    local grid_top = msg_h + m
    local grid_bottom = grid_top + 6 * tile + 5 * tgap
    -- Spare height goes to the keys.
    local spare = h - grid_bottom - kb_h - 2 * m
    if spare > 0 then key_h = key_h + math.min(Draw.S(10), math.floor(spare / 3)) end
    kb_h = 3 * key_h + 2 * key_gap
    local kb_top = h - kb_h - m
    local L = {
        m = m, msg_h = msg_h, tile = tile, tgap = tgap, grid_w = grid_w, grid_x = math.floor((w - grid_w) / 2),
        grid_top = grid_top, grid_bottom = grid_bottom, kb_top = kb_top,
    }
    L.kb = Layout.keyboard(w, kb_top, key_h, key_gap, m)
    return L
end

function Wordle:paintGame(bb, x, y, w, h)
    local g = self.game
    if not g then return end
    local L = self:gameLayout(w, h)
    if self.message_text then
        Draw.text(bb, self.message_text, x + w / 2, y + L.msg_h / 2 + Draw.S(2),
            { size = Draw.px2size(Draw.S(19)), bold = true, align = "center", valign = "middle" })
    end
    local size = Draw.px2size(math.floor(L.tile * 0.6))
    for r = 1, Core.ROWS do
        for c = 1, Core.LETTERS do
            local letter, mark = "", Core.EMPTY
            if r <= g:guesses() then
                letter, mark = g.rows[r]:sub(c, c), g.marks[r][c]
            elseif r == g:guesses() + 1 and not g:over() and c <= g:typed() then
                letter, mark = g.typing:sub(c, c), Core.TYPED
            end
            drawCell(bb, x + L.grid_x + (c - 1) * (L.tile + L.tgap), y + L.grid_top + (r - 1) * (L.tile + L.tgap),
                L.tile, L.tile, letter, mark, size, false)
        end
    end
    if g:over() then
        local top = L.grid_bottom + L.m
        local area_h = h - top
        local verdict = g.status == "won" and string.format(_("SOLVED IN %d"), g:guesses()) or _("NOT SOLVED")
        Draw.text(bb, verdict, x + w / 2, y + top + area_h * 0.34,
            { size = Draw.px2size(Draw.S(40)), bold = true, align = "center", valign = "middle" })
        Draw.text(bb, string.format(_("The word was %s"), g.answer), x + w / 2, y + top + area_h * 0.34 + Draw.S(44),
            { size = Draw.px2size(Draw.S(22)), align = "center", valign = "middle" })
        return
    end
    local k = L.kb
    local ksize = Draw.px2size(math.floor(k.keyH * 0.5))
    for row = 1, 3 do
        local letters = Core.KEY_ROWS[row]
        for i = 1, #letters do
            local rect = Layout.keyRect(k, row, i)
            local letter = letters:sub(i, i)
            drawCell(bb, x + rect.x, y + rect.y, rect.w, rect.h, letter, g:key(letter), ksize, true)
        end
    end
    local small = Draw.px2size(math.floor(k.keyH * 0.3))
    local e = Layout.enterRect(k)
    if g:typed() == Core.LETTERS then
        Draw.box(bb, x + e.x, y + e.y, e.w, e.h, { fill = Draw.BLACK, border = 2, r = Draw.S(3) })
        Draw.text(bb, _("Enter"), x + e.x + e.w / 2, y + e.y + e.h / 2, { size = small, bold = true, align = "center", valign = "middle", color = Draw.WHITE })
    else
        Draw.box(bb, x + e.x, y + e.y, e.w, e.h, { fill = Draw.LIGHT, border = 2, border_color = Draw.GRAY, r = Draw.S(3) })
        Draw.text(bb, _("Enter"), x + e.x + e.w / 2, y + e.y + e.h / 2, { size = small, align = "center", valign = "middle", color = Draw.GRAY })
    end
    local d = Layout.deleteRect(k)
    Draw.box(bb, x + d.x, y + d.y, d.w, d.h, { fill = Draw.WHITE, border = Draw.S(1) + 1, r = Draw.S(3) })
    Draw.text(bb, _("Delete"), x + d.x + d.w / 2, y + d.y + d.h / 2, { size = small, bold = true, align = "center", valign = "middle" })
end

function Wordle:tapGame(lx, ly, w, h)
    local g = self.game
    if not g or g:over() then return false end
    local L = self:gameLayout(w, h)
    local key = Layout.keyAt(L.kb, lx, ly)
    if not key then return false end
    return self:pressKey(key)
end

-- Menu ------------------------------------------------------------------------------------------------------------------------------

function Wordle:menuLayout(w, h)
    local margin = Draw.S(14)
    local row_h = Draw.S(52)
    local gap = Draw.S(3)
    return { margin = margin, row_h = row_h, gap = gap, rows_top = h - margin - 3 * (row_h + gap) }
end

local function drawRow(bb, x, y, w, h, label, value, enabled)
    Draw.box(bb, x, y, w, h, { fill = Draw.WHITE, border = Draw.S(1) + 1, r = Draw.S(3) })
    local size = Draw.px2size(math.floor(h * 0.42))
    local color = enabled == false and Draw.GRAY or Draw.BLACK
    Draw.text(bb, label, x + Draw.S(10), y + h / 2, { size = size, bold = true, valign = "middle", color = color })
    if value and value ~= "" then
        Draw.text(bb, value, x + w - Draw.S(10), y + h / 2, { size = size, align = "right", valign = "middle", color = color })
    end
end

function Wordle:menuState(day)
    local v = Core.resultValue(self.results[day])
    if v >= 1 and v <= Core.ROWS then return string.format(_("Solved in %d"), v) end
    if v == Core.LOST then return _("Not solved") end
    if v == Core.STARTED or self.games[day] then return _("In progress") end
    return _("Not started")
end

function Wordle:paintMenu(bb, x, y, w, h)
    local L = self:menuLayout(w, h)
    local m = L.margin
    local day = self:newestDay()
    Draw.text(bb, day >= 0 and formatDay(day, true) or _("None yet"), x + m, y + Draw.S(10),
        { size = Draw.px2size(Draw.S(52)), bold = true })
    Draw.text(bb, day >= 0 and self:menuState(day) or _("Tap Get puzzles to download them"), x + m, y + Draw.S(66),
        { size = Draw.px2size(Draw.S(22)) })
    Draw.rect(bb, x + m, y + Draw.S(100), w - 2 * m, Draw.S(2), Draw.BLACK)

    local stats = Core.statsFor(self.results, self:today())
    Draw.text(bb, string.format(_("%d played    %d won    Streak %d"), stats.played, stats.won, stats.streak),
        x + m, y + Draw.S(108), { size = Draw.px2size(Draw.S(21)) })
    -- Guesses per win, 1 to 6, as bars.
    local most = 1
    for _i, n in ipairs(stats.wins) do most = math.max(most, n) end
    local chart_top = y + Draw.S(150)
    local avail = L.rows_top - Draw.S(150) - Draw.S(40)
    local row_h = math.min(Draw.S(34), math.floor(avail / 6) - Draw.S(5))
    local label_w, count_w = Draw.S(22), Draw.S(36)
    local bar_max = w - 2 * m - label_w - count_w - Draw.S(12)
    for i = 1, 6 do
        local ry = chart_top + (i - 1) * (row_h + Draw.S(5))
        Draw.text(bb, tostring(i), x + m + label_w / 2, ry + row_h / 2, { size = Draw.px2size(row_h * 0.8), align = "center", valign = "middle", bold = true })
        local tx = x + m + label_w + Draw.S(6)
        Draw.frame(bb, tx, ry, bar_max, row_h, 2, Draw.BLACK)
        local n = stats.wins[i]
        if n > 0 then Draw.rect(bb, tx, ry, math.max(Draw.S(6), math.floor(bar_max * n / most)), row_h, Draw.ink("green", Draw.BLACK, 0x60)) end
        Draw.text(bb, tostring(n), tx + bar_max + Draw.S(6), ry + row_h / 2, { size = Draw.px2size(row_h * 0.8), valign = "middle" })
    end
    Draw.text(bb, _("Guesses per win"), x + w / 2, chart_top + 6 * (row_h + Draw.S(5)) + Draw.S(2),
        { size = Draw.px2size(Draw.S(17)), align = "center" })

    local up_to_date = day >= 0 and Core.lastKnownDay(self.answers) >= self:today()
    drawRow(bb, x + m, y + L.rows_top, w - 2 * m, L.row_h, _("How to play"))
    drawRow(bb, x + m, y + L.rows_top + (L.row_h + L.gap), w - 2 * m, L.row_h, _("Archive"), day >= 0 and tostring(day + 1) or "", day >= 0)
    drawRow(bb, x + m, y + L.rows_top + 2 * (L.row_h + L.gap), w - 2 * m, L.row_h,
        up_to_date and _("All caught up") or _("Get puzzles"), up_to_date and "" or _("Wi-Fi"), not up_to_date)
end

function Wordle:tapMenu(lx, ly, w, h)
    local L = self:menuLayout(w, h)
    local m = L.margin
    if ly >= L.rows_top and lx >= m and lx <= w - m then
        local row = math.floor((ly - L.rows_top) / (L.row_h + L.gap))
        if row == 0 then self:enterView("howto")
        elseif row == 1 then
            if self:newestDay() >= 0 then self:showMonthOf(self:newestDay()) self:enterView("archive")
            else self:message(_("Get the puzzles first.")) end
        elseif row == 2 then
            if self:newestDay() >= 0 and Core.lastKnownDay(self.answers) >= self:today() then
                self:message(_("You have today's puzzle already."))
            else
                self:getPuzzles()
            end
        end
        return false
    end
    if ly < Draw.S(100) then
        if self:newestDay() >= 0 then self:openDay(self:newestDay()) else self:message(_("Get the puzzles first.")) end
    end
    return false
end

-- Archive calendar ----------------------------------------------------------------------------------------------------------------------

function Wordle:showMonthOf(day)
    local y, m = Core.dateOfDay(day)
    self.cal_year, self.cal_month = y, m
end

function Wordle:canStep(months)
    local year, month = self.cal_year, self.cal_month + months
    while month < 1 do month, year = month + 12, year - 1 end
    while month > 12 do month, year = month - 12, year + 1 end
    local first = Core.dayIndex(year, month, 1)
    local last = first + Core.daysInMonth(year, month) - 1
    return last >= 0 and first <= self:newestDay()
end

function Wordle:step(months)
    if not self:canStep(months) then return end
    self.cal_month = self.cal_month + months
    while self.cal_month < 1 do self.cal_month, self.cal_year = self.cal_month + 12, self.cal_year - 1 end
    while self.cal_month > 12 do self.cal_month, self.cal_year = self.cal_month - 12, self.cal_year + 1 end
end

function Wordle:archiveStatus()
    if not self.cal_year then return _("Archive") end
    local first = Core.dayIndex(self.cal_year, self.cal_month, 1)
    local played, total = 0, 0
    for day = first, first + Core.daysInMonth(self.cal_year, self.cal_month) - 1 do
        if day >= 0 and day <= self:newestDay() and Core.answerFor(self.answers, day) then
            total = total + 1
            if Core.isFinished(self.results[day]) then played = played + 1 end
        end
    end
    return string.format(_("%d of %d finished this month"), played, total)
end

function Wordle:calLayout(w, h)
    local margin = Draw.S(8)
    local head_h = Draw.S(40)
    local wk_h = Draw.S(22)
    local foot_h = Draw.S(42)
    local cell = math.floor((w - 2 * margin) / 7)
    local avail = h - head_h - wk_h - foot_h - margin
    if 6 * cell > avail then cell = math.floor(avail / 6) end
    return { margin = margin, head_h = head_h, wk_h = wk_h, cell = cell, gx = math.floor((w - 7 * cell) / 2),
             gy = head_h + wk_h, foot_y = head_h + wk_h + 6 * cell + margin, foot_h = foot_h }
end

function Wordle:calButtons(w, L)
    local bw = math.floor((w - 2 * L.margin) / 6)
    local y = Draw.S(2)
    local bh = L.head_h - Draw.S(4)
    return {
        { id = "year-", x = L.margin, y = y, w = bw, h = bh, label = "\u{00AB}", months = -12 },
        { id = "month-", x = L.margin + bw, y = y, w = bw, h = bh, label = "\u{2039}", months = -1 },
        { id = "month+", x = w - L.margin - 2 * bw, y = y, w = bw, h = bh, label = "\u{203A}", months = 1 },
        { id = "year+", x = w - L.margin - bw, y = y, w = bw, h = bh, label = "\u{00BB}", months = 12 },
    }
end

function Wordle:paintArchive(bb, x, y, w, h)
    local L = self:calLayout(w, h)
    for _i, b in ipairs(self:calButtons(w, L)) do
        local enabled = self:canStep(b.months)
        Draw.box(bb, x + b.x, y + b.y, b.w - Draw.S(2), b.h, { fill = Draw.WHITE, border = enabled and (Draw.S(1) + 1) or 1,
            border_color = enabled and Draw.BLACK or Draw.GRAY, r = Draw.S(3) })
        Draw.text(bb, b.label, x + b.x + (b.w - Draw.S(2)) / 2, y + b.y + b.h / 2,
            { size = Draw.px2size(Draw.S(26)), bold = true, align = "center", valign = "middle", color = enabled and Draw.BLACK or Draw.GRAY })
    end
    Draw.text(bb, string.format("%s %d", MONTH_NAMES[self.cal_month], self.cal_year), x + w / 2, y + L.head_h / 2,
        { size = Draw.px2size(Draw.S(26)), bold = true, align = "center", valign = "middle" })
    local initials = { _("S"), _("M"), _("T"), _("W"), _("T"), _("F"), _("S") }
    for c = 0, 6 do
        Draw.text(bb, initials[c + 1], x + L.gx + c * L.cell + L.cell / 2, y + L.head_h + L.wk_h / 2,
            { size = Draw.px2size(Draw.S(15)), align = "center", valign = "middle", color = Draw.DARK })
    end
    local first = Core.dayIndex(self.cal_year, self.cal_month, 1)
    local lead = Core.weekday(first)
    local today = self:today()
    local newest = self:newestDay()
    for d = 1, Core.daysInMonth(self.cal_year, self.cal_month) do
        local day = first + d - 1
        local i = lead + d - 1
        local cx = x + L.gx + (i % 7) * L.cell
        local cy = y + L.gy + math.floor(i / 7) * L.cell
        local pad = Draw.S(2)
        local bx, by, bs = cx + pad, cy + pad, L.cell - 2 * pad
        local numsize = Draw.px2size(Draw.S(22))
        local inside = day >= 0 and day <= newest and Core.answerFor(self.answers, day) ~= nil
        if not inside then
            Draw.text(bb, tostring(d), cx + L.cell / 2, cy + L.cell / 2, { size = numsize, align = "center", valign = "middle", color = Draw.GRAY })
        else
            local v = Core.resultValue(self.results[day])
            local ink = Draw.BLACK
            if v >= 1 and v <= Core.ROWS then
                Draw.rect(bb, bx, by, bs, bs, Draw.ink("green", Draw.BLACK, 0x60))
                ink = Draw.WHITE
            else
                Draw.frame(bb, bx, by, bs, bs, Draw.S(1) + 1, Draw.BLACK)
                if v == Core.LOST then
                    Draw.line(bb, bx + 5, by + 5, bx + bs - 6, by + bs - 6, Draw.S(1), Draw.GRAY)
                    Draw.line(bb, bx + bs - 6, by + 5, bx + 5, by + bs - 6, Draw.S(1), Draw.GRAY)
                end
            end
            Draw.text(bb, tostring(d), cx + L.cell / 2, cy + L.cell / 2, { size = numsize, bold = true, align = "center", valign = "middle", color = ink })
            if v == Core.STARTED or (v == 0 and self.games[day]) then
                Draw.disc(bb, bx + bs - Draw.S(6), by + Draw.S(6), Draw.S(3), Draw.BLACK)
            end
            if day == today then Draw.frame(bb, cx, cy, L.cell, L.cell, Draw.S(3), Draw.BLACK) end
        end
    end
    local fy = y + L.foot_y
    local bw = math.floor(w * 0.26)
    Draw.box(bb, x + L.margin, fy, bw, L.foot_h, { fill = Draw.WHITE, border = Draw.S(1) + 1, r = Draw.S(3) })
    Draw.text(bb, _("Latest"), x + L.margin + bw / 2, fy + L.foot_h / 2, { size = Draw.px2size(Draw.S(22)), bold = true, align = "center", valign = "middle" })
    Draw.text(bb, Draw.colour() and _("Green: solved   Crossed: not solved   Dot: started") or _("Solid: solved   Crossed: not solved   Dot: started"), x + L.margin + bw + Draw.S(10), fy + L.foot_h / 2,
        { size = Draw.px2size(Draw.S(16)), valign = "middle", maxw = w - bw - 2 * L.margin - Draw.S(10) })
end

function Wordle:tapArchive(lx, ly, w, h)
    local L = self:calLayout(w, h)
    for _i, b in ipairs(self:calButtons(w, L)) do
        if lx >= b.x and lx < b.x + b.w and ly >= b.y and ly < b.y + b.h then
            self:step(b.months)
            self:setStatusQuiet(self:archiveStatus())
            self:refresh()
            return false
        end
    end
    if ly >= L.foot_y and ly <= L.foot_y + L.foot_h and lx >= L.margin and lx <= L.margin + w * 0.26 then
        self:showMonthOf(self:newestDay())
        self:setStatusQuiet(self:archiveStatus())
        self:refresh()
        return false
    end
    if lx >= L.gx and lx < L.gx + 7 * L.cell and ly >= L.gy and ly < L.gy + 6 * L.cell then
        local col = math.floor((lx - L.gx) / L.cell)
        local row = math.floor((ly - L.gy) / L.cell)
        local first = Core.dayIndex(self.cal_year, self.cal_month, 1)
        local d = row * 7 + col - Core.weekday(first) + 1
        if d >= 1 and d <= Core.daysInMonth(self.cal_year, self.cal_month) then
            local day = first + d - 1
            if day >= 0 and day <= self:newestDay() then self:openDay(day) end
        end
    end
    return false
end

-- How to play ------------------------------------------------------------------------------------------------------------------------------

function Wordle:paintHowto(bb, x, y, w, h)
    local m = Draw.S(14)
    local iw = w - 2 * m
    local cy = y + Draw.S(8)
    Draw.text(bb, _("Six guesses for one word"), x + m, cy, { size = Draw.px2size(Draw.S(26)), bold = true })
    cy = cy + Draw.S(36)
    cy = cy + Draw.para(bb, _("Type a five-letter word and tap Enter. Each letter is then marked."),
        x + m, cy, iw, { size = Draw.px2size(Draw.S(20)) }) + Draw.S(16)
    local tile = Draw.S(52)
    local examples = {
        { "P", Core.CORRECT, _("In the word, in this spot") },
        { "L", Core.PRESENT, _("In the word, somewhere else") },
        { "C", Core.ABSENT, _("Not in the word") },
    }
    for _i, e in ipairs(examples) do
        drawCell(bb, x + m, cy, tile, tile, e[1], e[2], Draw.px2size(math.floor(tile * 0.6)), false)
        Draw.text(bb, e[3], x + m + tile + Draw.S(12), cy + tile / 2, { size = Draw.px2size(Draw.S(21)), valign = "middle" })
        cy = cy + tile + Draw.S(10)
    end
    cy = cy + Draw.S(8)
    cy = cy + Draw.para(bb, _("A new word every day. Past days are in the archive. Only days finished on their own date count towards your streak."),
        x + m, cy, iw, { size = Draw.px2size(Draw.S(20)) })
    Draw.text(bb, _("Tap anywhere to go back"), x + w / 2, y + h - Draw.S(30), { size = Draw.px2size(Draw.S(17)), align = "center", color = Draw.DARK })
end

-- Dispatch -------------------------------------------------------------------------------------------------------------------------------------

function Wordle:paintBody(bb, x, y, w, h)
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    if self.view == "game" then self:paintGame(bb, x, y, w, h)
    elseif self.view == "archive" then self:paintArchive(bb, x, y, w, h)
    elseif self.view == "howto" then self:paintHowto(bb, x, y, w, h)
    else self:paintMenu(bb, x, y, w, h) end
end

function Wordle:onBodyTap(lx, ly, w, h)
    if self.busy then return false end
    if self.view == "game" then return self:tapGame(lx, ly, w, h)
    elseif self.view == "archive" then return self:tapArchive(lx, ly, w, h)
    elseif self.view == "howto" then
        self:enterView("menu")
        return false
    end
    return self:tapMenu(lx, ly, w, h)
end

-- Page buttons: next = Enter, previous = Delete.
function Wordle:onKeyNext()
    if self.view == "game" then return self:pressKey(Layout.ENTER) end
end

function Wordle:onKeyPrev()
    if self.view == "game" then return self:pressKey(Layout.DELETE) end
end

return Wordle
