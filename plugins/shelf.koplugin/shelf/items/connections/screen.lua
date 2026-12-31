--[[--
Connections screen. Port of CrossPlay's ConnectionsActivity and ConnectionsScreens.

Views: menu (today's puzzle, record, last 16 days, how to play, archive, get puzzles), the board,
the archive calendar and a how-to page. Puzzles are downloaded once from the public archive and
cached under settings/shelf/connections/, so playing works offline afterwards.
]]

local Core = require("shelf/items/connections/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Net = require("shelf/items/connections/net")
local Store = require("shelf/lib/store")
local DataStorage = require("datastorage")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local Blitbuffer = require("ffi/blitbuffer")
local TextBoxWidget = require("ui/widget/textboxwidget")
local _ = require("gettext")

local ARCHIVE_URL = "https://raw.githubusercontent.com/Eyefyre/NYT-Connections-Answers/main/connections.json"

local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local MONTH_NAMES = { "January", "February", "March", "April", "May", "June", "July", "August", "September",
                      "October", "November", "December" }

local Connections = GameScreen:extend{
    item_id = "connections",
    title = _("Connections"),
    rules = _([[Sixteen words hide four groups of four. Tap four words that share something, then tap Submit.

If all four belong together, the group closes up and its name is shown. If not, you lose one of your four mistakes. When three of your four belong together, you are told "One away".

Four wrong guesses and the game is over: the groups you missed are shown. Sending the same four words again costs nothing.

Shuffle only moves the tiles. Clear lets go of your picks.

A new puzzle comes every day. The Archive keeps the older ones.]]),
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

-- Storage ---------------------------------------------------------------------------------------------

local function cacheDir()
    local base = DataStorage:getSettingsDir() .. "/shelf"
    if lfs.attributes(base, "mode") ~= "directory" then lfs.mkdir(base) end
    local dir = base .. "/connections"
    if lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
    return dir
end

local function cachePath() return cacheDir() .. "/connections.txt" end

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

local function formatDate(date)
    local y, m, d = Core.splitDate(date)
    return string.format("%d %s %d", d, MONTHS[m] or "?", y)
end

-- Setup and persistence -------------------------------------------------------------------------------

function Connections:setup()
    local saved = Store.load(self.item_id) or {}
    self.results = saved.results or {}   -- result index -> record byte
    self.games = saved.games or {}       -- "YYYYMMDD" -> Game:save()
    self.view = "menu"
    self.toast = nil
    self.game = nil
    self.puzzle = nil
    self.busy = false
    self.fit_cache = {}
    self.text_cache = {}
    self:loadArchive()
    self.cal_year, self.cal_month = nil, nil
    self.status = self:menuStatus()
end

function Connections:save()
    self:storeGame()
    Store.save(self.item_id, { results = self.results, games = self.games })
end

--- Loads the cached archive into self.index. Returns true when puzzles are available.
function Connections:loadArchive()
    self.index = nil
    local text = readFile(cachePath())
    if not text then return false end
    local puzzles, err = Core.decodeCache(text)
    if not puzzles then
        logger.warn("connections: cache unreadable:", err)
        return false
    end
    self.index = Core.index(puzzles)
    return true
end

function Connections:newestIndex()
    if not self.index then return nil end
    return self.index:indexOnOrBefore(Core.today())
end

function Connections:newestDate()
    if not self.index then return nil end
    return self.index:lastDate()
end

function Connections:recordFor(date)
    return Core.decodeRecord(self.results[Core.resultIndex(date)])
end

-- Starting, resuming and storing games ---------------------------------------------------------

function Connections:startPuzzle(i)
    local puzzle = self.index and self.index.puzzles[i]
    if not puzzle then return false end
    self:storeGame()
    self.puzzle = puzzle
    self.game = Core.newGame(puzzle, Core.seedFor(puzzle))
    local saved = self.games[tostring(puzzle.date)]
    if saved then self.game:restore(saved) end
    self.toast = nil
    self:enterView("board")
    return true
end

--- Keeps progress for the open puzzle (only when something happened).
function Connections:storeGame()
    local g = self.game
    if not g then return end
    if g.solved > 0 or g.mistakes > 0 then
        self.games[tostring(g.puzzle.date)] = g:save()
    end
end

function Connections:finishIfOver()
    local g = self.game
    if g.result == "playing" then return end
    local rec = {
        played = true,
        lost = g.result == "lost",
        mistakes = g.mistakes,
        hardestFirst = g.result == "won" and g.solved > 0 and g:solvedGroup(1).level == 3,
    }
    local at = Core.resultIndex(g.puzzle.date)
    if at >= 0 then self.results[at] = Core.encodeRecord(rec) end
    self:storeGame()
    Store.save(self.item_id, { results = self.results, games = self.games })
end

-- Views ----------------------------------------------------------------------------------------------------

function Connections:menuStatus()
    if not self.index then return _("No puzzles yet") end
    return string.format(_("%d puzzles on this device"), self.index:count())
end

function Connections:enterView(view)
    self.view = view
    if view == "menu" then
        self:setStatusQuiet(self:menuStatus())
    elseif view == "board" then
        self:setStatusQuiet(formatDate(self.puzzle.date))
    elseif view == "archive" then
        if not self.cal_year then self:showMonthOf(self:newestDate() and math.min(Core.today(), self:newestDate()) or Core.today()) end
        self:setStatusQuiet(self:archiveStatus())
    elseif view == "howto" then
        self:setStatusQuiet(_("How to play"))
    end
    self:rebuild()
    self:refresh("full")
end

-- Sets the status line without scheduling its own repaint (the caller repaints).
function Connections:setStatusQuiet(text)
    self.status = text or ""
    if self.title_bar then self.title_bar:setSubTitle(self.status, true) end
end

function Connections:close()
    if self.view ~= "menu" then
        if self.view == "board" then self:storeGame() end
        self:enterView("menu")
        return
    end
    GameScreen.close(self)
end

function Connections:getButtons()
    if self.view == "board" and self.game then
        if self.game.result == "playing" then
            return {
                { text = _("Shuffle"), callback = function() self:doShuffle() end },
                { text = _("Clear"), callback = function() self:doClear() end },
                { text = _("Submit"), callback = function() self:doSubmit() end },
            }
        end
        return { { text = _("Back to list"), callback = function() self:enterView("menu") end } }
    end
    return nil
end

function Connections:getMenuItems()
    local items = {}
    if self.view ~= "menu" then
        table.insert(items, { text = _("Back to the list"), callback = function() if self.view == "board" then self:storeGame() end self:enterView("menu") end })
    end
    table.insert(items, { text = _("Archive"), callback = function()
        if self.index then self:enterView("archive") else self:message(_("Get the puzzles first.")) end
    end })
    table.insert(items, { text = _("Get puzzles (Wi-Fi)"), callback = function() self:getPuzzles() end })
    return items
end

-- Board actions ---------------------------------------------------------------------------------------------

function Connections:doShuffle()
    local g = self.game
    if not g or g.result ~= "playing" then return end
    self.toast = nil
    g:shuffle(Core.nextShuffleSeed(g.seed))
    self:refreshBody()
end

function Connections:doClear()
    local g = self.game
    if not g or g.result ~= "playing" then return end
    self.toast = nil
    g:deselectAll()
    self:refreshBody()
end

function Connections:doSubmit()
    local g = self.game
    if not g or g.result ~= "playing" then return end
    local verdict = g:submit()
    if verdict == "invalid" then
        self.toast = _("Pick four words first")
    elseif verdict == "already" then
        self.toast = _("Already guessed")
    elseif verdict == "one_away" then
        self.toast = _("One away")
    elseif verdict == "wrong" then
        self.toast = _("Not a group")
    else
        self.toast = nil
    end
    if g.result ~= "playing" then
        self:finishIfOver()
        self:rebuild()
        self:refresh("full")
        if g.result == "won" then
            self.toast = (g.mistakes == 0) and _("Perfect!") or _("Solved!")
        else
            self.toast = _("Out of mistakes")
        end
        self:refreshBody()
        return
    end
    self:refreshBody()
end

-- Download ---------------------------------------------------------------------------------------------------

function Connections:getPuzzles()
    if self.busy then return end
    require("shelf/lib/netmeter").runOnline(function() self:fetchArchive() end, "Connections puzzle download")
end

function Connections:fetchArchive()
    if self.busy then return end
    self.busy = true
    self:setStatus(_("Downloading puzzles\u{2026}"))
    UIManager:forceRePaint()
    self:later(0.1, function()
        local ok, err = pcall(function() self:fetchArchiveNow() end)
        self.busy = false
        if not ok then
            logger.warn("connections: import failed:", err)
            self:setStatusQuiet(self:menuStatus())
            self:message(_("The puzzles could not be read. Nothing was changed."))
            self:refresh()
        end
    end)
end

function Connections:fetchArchiveNow()
    local body, err = Net.get(ARCHIVE_URL, 15, 120)
    if not body then
        self:setStatusQuiet(self:menuStatus())
        self:refresh()
        self:message(string.format(_("Could not download the puzzles: %s.\n\nYour saved puzzles are unchanged."), tostring(err)))
        return
    end
    self:setStatus(_("Reading puzzles\u{2026}"))
    UIManager:forceRePaint()
    local rapidjson = require("rapidjson")
    local okd, decoded = pcall(rapidjson.decode, body)
    if not okd or type(decoded) ~= "table" then
        self:setStatusQuiet(self:menuStatus())
        self:refresh()
        self:message(_("The download was not a puzzle list. Nothing was changed."))
        return
    end
    local puzzles, stats = Core.importArchive(decoded)
    if #puzzles == 0 then
        self:setStatusQuiet(self:menuStatus())
        self:refresh()
        self:message(_("The download held no usable puzzles. Nothing was changed."))
        return
    end
    if not writeFileAtomic(cachePath(), Core.encodeCache(puzzles)) then
        self:setStatusQuiet(self:menuStatus())
        self:refresh()
        self:message(_("Could not save the puzzles on this device."))
        return
    end
    logger.info("connections: imported", stats.accepted, "skipped", stats.skippedUnrenderable, stats.skippedMalformed)
    self:loadArchive()
    self.cal_year, self.cal_month = nil, nil
    self:setStatusQuiet(self:menuStatus())
    self:refresh("full")
    self:message(string.format(_("%d puzzles are ready. They work without a network now."), #puzzles))
end

-- Text measuring (cached) ---------------------------------------------------------------------------------------

function Connections:textW(str, size, bold)
    local key = size .. (bold and "b" or "n") .. str
    local v = self.text_cache[key]
    if not v then
        v = (Draw.textSize(str, { size = size, bold = bold }))
        self.text_cache[key] = v
    end
    return v
end

function Connections:lineH(size, bold)
    local key = "h" .. size .. (bold and "b" or "n")
    local v = self.text_cache[key]
    if not v then
        local _w, h = Draw.textSize("Ag", { size = size, bold = bold })
        v = h
        self.text_cache[key] = v
    end
    return v
end

--- Greedy wrap of `word` at spaces into lines no wider than maxw. nil when a single piece is too wide.
function Connections:wrapWord(word, size, bold, maxw)
    if self:textW(word, size, bold) <= maxw then return { word } end
    local lines, cur = {}, nil
    for piece in word:gmatch("%S+") do
        if self:textW(piece, size, bold) > maxw then return nil end
        if not cur then cur = piece
        elseif self:textW(cur .. " " .. piece, size, bold) <= maxw then cur = cur .. " " .. piece
        else lines[#lines + 1] = cur cur = piece end
    end
    if cur then lines[#lines + 1] = cur end
    return lines
end

--- One font size for the whole board: the largest at which every word fits its tile.
function Connections:chooseTileSize(words, tw, th)
    local key = tw .. "x" .. th .. ":" .. table.concat(words, "|")
    if self.fit_cache[key] then return self.fit_cache[key] end
    local pad = Draw.S(8)
    local maxw, maxh = tw - 2 * pad, th - 2 * pad
    local chosen = 8
    for size = Draw.px2size(56), 8, -1 do
        local fits = true
        for _i, word in ipairs(words) do
            local lines = self:wrapWord(word, size, true, maxw)
            if not lines or #lines * self:lineH(size, true) > maxh then fits = false break end
        end
        if fits then chosen = size break end
    end
    self.fit_cache[key] = chosen
    return chosen
end

-- Board painting ----------------------------------------------------------------------------------------------------

function Connections:boardLayout(w, h)
    local margin = Draw.S(8)
    local gap = Draw.S(3)
    local pips_h = Draw.S(30)
    local tile_w = math.floor((w - 2 * margin - 3 * gap) / 4)
    local avail = h - pips_h - margin
    local row_h = math.min(tile_w, math.floor((avail - 3 * gap) / 4))
    local block_h = 4 * row_h + 3 * gap
    local top = math.floor((avail - block_h) / 2) + margin
    return { margin = margin, gap = gap, tile_w = tile_w, row_h = row_h, top = top, block_h = block_h, pips_h = pips_h }
end

-- The puzzle's own colours, easiest group first, by the level each group carries (0 to 3; -1 when it is not known).
local LEVEL_HUE = { [0] = { "yellow", 0xD0 }, { "green", 0xB0 }, { "blue", 0xB4 }, { "purple", 0xB0 } }

function Connections:drawSolvedRow(bb, x, y, w, h, group)
    local ground, ink = Draw.BLACK, Draw.WHITE
    local hue = LEVEL_HUE[group.level or -1]
    if hue and Draw.colour() then ground, ink = Draw.ink(hue[1], Draw.BLACK, hue[2]), Draw.BLACK end
    Draw.rect(bb, x, y, w, h, ground)
    local words = table.concat(group.members, ", ")
    local pad = Draw.S(6)
    local inner = w - 2 * pad
    local key = "row" .. w .. "x" .. h .. group.name .. words
    local fit = self.fit_cache[key]
    if not fit then
        fit = { 10, 9 }
        for size = Draw.px2size(52), 10, -1 do
            local lsize = math.max(8, size - 2)
            local hn = Draw.paraHeight(group.name, inner, { size = size, bold = true })
            local hl = Draw.paraHeight(words, inner, { size = lsize })
            if hn + hl + Draw.S(3) <= h - 2 * pad then fit = { size, lsize } break end
        end
        self.fit_cache[key] = fit
    end
    local hn = Draw.paraHeight(group.name, inner, { size = fit[1], bold = true })
    local hl = Draw.paraHeight(words, inner, { size = fit[2] })
    local top = y + math.floor((h - hn - hl - Draw.S(3)) / 2)
    paraOn(bb, group.name, x + pad, top, inner, { size = fit[1], bold = true, align = "center", color = ink, bgcolor = ground })
    paraOn(bb, words, x + pad, top + hn + Draw.S(3), inner, { size = fit[2], align = "center", color = ink, bgcolor = ground })
end

function Connections:paintBoard(bb, x, y, w, h)
    local g = self.game
    if not g then return end
    local L = self:boardLayout(w, h)
    local revealed = g:revealedCount()
    for i = 1, revealed do
        local ry = y + L.top + (i - 1) * (L.row_h + L.gap)
        self:drawSolvedRow(bb, x + L.margin, ry, w - 2 * L.margin, L.row_h, g:solvedGroup(i))
    end
    if g.result ~= "lost" and g.tiles > 0 then
        local words = {}
        for i = 1, g.tiles do words[i] = g:tileWord(i) end
        local size = self:chooseTileSize(words, L.tile_w, L.row_h)
        local lh = self:lineH(size, true)
        local border = Draw.S(2)
        for i = 1, g.tiles do
            local col = (i - 1) % 4
            local row = revealed + math.floor((i - 1) / 4)
            local tx = x + L.margin + col * (L.tile_w + L.gap)
            local ty = y + L.top + row * (L.row_h + L.gap)
            local chosen = g:isSelected(i)
            if chosen then
                Draw.rect(bb, tx, ty, L.tile_w, L.row_h, Draw.BLACK)
            else
                Draw.rect(bb, tx, ty, L.tile_w, L.row_h, Draw.WHITE)
                Draw.frame(bb, tx, ty, L.tile_w, L.row_h, border, Draw.BLACK)
            end
            local pad = Draw.S(8)
            local lines = self:wrapWord(words[i], size, true, L.tile_w - 2 * pad) or { words[i] }
            local top = ty + math.floor((L.row_h - #lines * lh) / 2)
            for li, line in ipairs(lines) do
                Draw.text(bb, line, tx + L.tile_w / 2, top + (li - 1) * lh,
                    { size = size, bold = true, align = "center", color = chosen and Draw.WHITE or Draw.BLACK })
            end
        end
    end
    -- Mistakes: four pips that empty out, or the last verdict.
    local py = y + L.top + L.block_h + Draw.S(5)
    local label = self.toast or _("Mistakes left")
    Draw.text(bb, label, x + L.margin + Draw.S(4), py + L.pips_h / 2 - Draw.S(2),
        { size = Draw.px2size(Draw.S(24)), bold = self.toast ~= nil, valign = "middle", maxw = w - 2 * L.margin - Draw.S(120) })
    local pip = Draw.S(9)
    for i = 1, Core.MAX_MISTAKES do
        local cx = x + w - L.margin - Draw.S(8) - (Core.MAX_MISTAKES - i) * (2 * pip + Draw.S(5)) - pip
        local cy = py + L.pips_h / 2 - Draw.S(2)
        if i <= g:mistakesLeft() then Draw.disc(bb, cx, cy, pip, Draw.BLACK)
        else Draw.circle(bb, cx, cy, pip, Draw.S(1) + 1, Draw.BLACK) end
    end
end

-- Menu painting ---------------------------------------------------------------------------------------------------------

function Connections:menuLayout(w, h)
    local margin = Draw.S(14)
    local row_h = Draw.S(52)
    local rows_top = h - margin - 3 * (row_h + Draw.S(3))
    return { margin = margin, row_h = row_h, rows_top = rows_top, gap = Draw.S(3) }
end

function Connections:menuState()
    local idx = self:newestIndex()
    local puzzle = idx and self.index.puzzles[idx]
    if not puzzle then return nil end
    local rec = self:recordFor(puzzle.date)
    local state
    if rec.played then state = rec.lost and _("Not solved") or _("Solved")
    elseif self.games[tostring(puzzle.date)] then state = _("In progress")
    else state = _("Not started") end
    return puzzle, idx, state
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

function Connections:paintMenu(bb, x, y, w, h)
    local L = self:menuLayout(w, h)
    local puzzle, idx, state = self:menuState()
    local m = L.margin
    Draw.text(bb, puzzle and formatDate(puzzle.date) or _("None yet"), x + m, y + Draw.S(10),
        { size = Draw.px2size(Draw.S(52)), bold = true })
    Draw.text(bb, puzzle and state or _("Tap Get puzzles to download them"), x + m, y + Draw.S(66),
        { size = Draw.px2size(Draw.S(22)) })
    Draw.rect(bb, x + m, y + Draw.S(100), w - 2 * m, Draw.S(2), Draw.BLACK)

    if puzzle then
        local summary = Core.summarise(self.results, Core.resultIndex(puzzle.date))
        Draw.text(bb, string.format(_("%d played    %d perfect    Streak %d"), summary.played, summary.perfect, summary.streak),
            x + m, y + Draw.S(108), { size = Draw.px2size(Draw.S(21)) })
        -- The last sixteen days, oldest first: your own record as a board.
        local cap_h = Draw.S(30)
        local top = y + Draw.S(150)
        local avail = L.rows_top - top - cap_h - Draw.S(8)
        local gap = Draw.S(4)
        local cell = math.min(Draw.S(66), math.floor((avail - 3 * gap) / 4))
        local gw = 4 * cell + 3 * gap
        local gx = x + math.floor((w - gw) / 2)
        for i = 0, 15 do
            local cx = gx + (i % 4) * (cell + gap)
            local cy = top + math.floor(i / 4) * (cell + gap)
            local r = summary.recent[i + 1]
            if r == Core.DAY_PERFECT then
                Draw.rect(bb, cx, cy, cell, cell, Draw.ink("green", Draw.BLACK, 0x60))
            elseif r == Core.DAY_WON then
                Draw.rect(bb, cx, cy, cell, cell, Draw.ink("yellow", Draw.DARK, 0xC4))
                Draw.frame(bb, cx, cy, cell, cell, Draw.S(1), Draw.BLACK)
            elseif r == Core.DAY_LOST then
                Draw.frame(bb, cx, cy, cell, cell, Draw.S(1) + 1, Draw.BLACK)
                Draw.line(bb, cx + 4, cy + 4, cx + cell - 5, cy + cell - 5, Draw.S(1) + 1, Draw.BLACK)
                Draw.line(bb, cx + cell - 5, cy + 4, cx + 4, cy + cell - 5, Draw.S(1) + 1, Draw.BLACK)
            else
                Draw.frame(bb, cx, cy, cell, cell, 1, Draw.GRAY)
            end
        end
        Draw.text(bb, Draw.colour() and _("Last 16 days: green is perfect, yellow has mistakes, crossed is lost")
            or _("Last 16 days: solid is perfect, gray has mistakes, crossed is lost"), x + w / 2,
            top + 4 * cell + 3 * gap + Draw.S(6), { size = Draw.px2size(Draw.S(17)), align = "center", maxw = w - 2 * m })
        self._menu_grid = { x = gx - x, y = top - y, w = gw, h = 4 * cell + 3 * gap }
    else
        self._menu_grid = nil
    end

    local count = self.index and tostring(self.index:count()) or ""
    local up_to_date = self.index and self:newestDate() >= Core.today()
    drawRow(bb, x + m, y + L.rows_top, w - 2 * m, L.row_h, _("How to play"))
    drawRow(bb, x + m, y + L.rows_top + (L.row_h + L.gap), w - 2 * m, L.row_h, _("Archive"), count, self.index ~= nil)
    drawRow(bb, x + m, y + L.rows_top + 2 * (L.row_h + L.gap), w - 2 * m, L.row_h,
        up_to_date and _("All caught up") or _("Get puzzles"), up_to_date and "" or _("Wi-Fi"), not up_to_date)
end

function Connections:tapMenu(lx, ly, w, h)
    local L = self:menuLayout(w, h)
    local m = L.margin
    if ly >= L.rows_top and lx >= m and lx <= w - m then
        local row = math.floor((ly - L.rows_top) / (L.row_h + L.gap))
        if row == 0 then self:enterView("howto")
        elseif row == 1 then
            if self.index then self:enterView("archive") else self:message(_("Get the puzzles first.")) end
        elseif row == 2 then
            local up_to_date = self.index and self:newestDate() >= Core.today()
            if up_to_date then self:message(_("You have today's puzzle already.")) else self:getPuzzles() end
        end
        return false
    end
    local grid = self._menu_grid
    if grid and lx >= grid.x and lx <= grid.x + grid.w and ly >= grid.y and ly <= grid.y + grid.h then
        self:enterView("archive")
        return false
    end
    if ly < Draw.S(100) then
        local idx = self:newestIndex()
        if idx then self:startPuzzle(idx) else self:message(_("Get the puzzles first.")) end
    end
    return false
end

-- Archive calendar -------------------------------------------------------------------------------------------------------------

function Connections:showMonthOf(date)
    self.cal_year, self.cal_month = Core.splitDate(date)
    self.cal_year = math.floor(date / 10000)
end

function Connections:canStepMonth(delta)
    if not self.index then return false end
    local year, month = self.cal_year, self.cal_month + delta
    if month < 1 then month, year = 12, year - 1 elseif month > 12 then month, year = 1, year + 1 end
    local first = year * 10000 + month * 100 + 1
    local last = first + Core.daysInMonth(year, month) - 1
    return last >= self.index:firstDate() and first <= self.index:lastDate()
end

function Connections:canStepYear(delta)
    if not self.index then return false end
    local year = self.cal_year + delta
    return year >= math.floor(self.index:firstDate() / 10000) and year <= math.floor(self.index:lastDate() / 10000)
end

function Connections:stepMonth(delta)
    if not self:canStepMonth(delta) then return end
    self.cal_month = self.cal_month + delta
    if self.cal_month < 1 then self.cal_month, self.cal_year = 12, self.cal_year - 1
    elseif self.cal_month > 12 then self.cal_month, self.cal_year = 1, self.cal_year + 1 end
end

function Connections:stepYear(delta)
    if self:canStepYear(delta) then self.cal_year = self.cal_year + delta end
end

function Connections:archiveStatus()
    if not (self.index and self.cal_year) then return _("Archive") end
    local played, total = 0, 0
    for d = 1, Core.daysInMonth(self.cal_year, self.cal_month) do
        local date = self.cal_year * 10000 + self.cal_month * 100 + d
        if self.index:indexOfDate(date) then
            total = total + 1
            if self:recordFor(date).played then played = played + 1 end
        end
    end
    return string.format(_("%d of %d played this month"), played, total)
end

function Connections:calLayout(w, h)
    local margin = Draw.S(8)
    local head_h = Draw.S(40)
    local wk_h = Draw.S(22)
    local foot_h = Draw.S(42)
    local cell = math.floor((w - 2 * margin) / 7)
    local grid_h = 6 * cell
    -- shrink the cell if the body is short
    local avail = h - head_h - wk_h - foot_h - margin
    if grid_h > avail then cell = math.floor(avail / 6) grid_h = 6 * cell end
    local gx = math.floor((w - 7 * cell) / 2)
    return { margin = margin, head_h = head_h, wk_h = wk_h, cell = cell, gx = gx, gy = head_h + wk_h,
             grid_h = grid_h, foot_y = head_h + wk_h + grid_h + margin, foot_h = foot_h }
end

function Connections:calButtons(w, L)
    local bw = math.floor((w - 2 * L.margin) / 6)
    local y = Draw.S(2)
    local bh = L.head_h - Draw.S(4)
    return {
        { id = "year-", x = L.margin, y = y, w = bw, h = bh, label = "\u{00AB}" },
        { id = "month-", x = L.margin + bw, y = y, w = bw, h = bh, label = "\u{2039}" },
        { id = "month+", x = w - L.margin - 2 * bw, y = y, w = bw, h = bh, label = "\u{203A}" },
        { id = "year+", x = w - L.margin - bw, y = y, w = bw, h = bh, label = "\u{00BB}" },
    }
end

function Connections:paintArchive(bb, x, y, w, h)
    local L = self:calLayout(w, h)
    for _i, b in ipairs(self:calButtons(w, L)) do
        local enabled = (b.id == "year-" and self:canStepYear(-1)) or (b.id == "year+" and self:canStepYear(1))
            or (b.id == "month-" and self:canStepMonth(-1)) or (b.id == "month+" and self:canStepMonth(1))
        Draw.box(bb, x + b.x, y + b.y, b.w - Draw.S(2), b.h, { fill = Draw.WHITE, border = enabled and (Draw.S(1) + 1) or 1,
            border_color = enabled and Draw.BLACK or Draw.GRAY, r = Draw.S(3) })
        Draw.text(bb, b.label, x + b.x + (b.w - Draw.S(2)) / 2, y + b.y + b.h / 2,
            { size = Draw.px2size(Draw.S(26)), bold = true, align = "center", valign = "middle", color = enabled and Draw.BLACK or Draw.GRAY, face = "bold" })
    end
    Draw.text(bb, string.format("%s %d", MONTH_NAMES[self.cal_month], self.cal_year), x + w / 2, y + L.head_h / 2,
        { size = Draw.px2size(Draw.S(26)), bold = true, align = "center", valign = "middle" })
    local initials = { _("S"), _("M"), _("T"), _("W"), _("T"), _("F"), _("S") }
    for c = 0, 6 do
        Draw.text(bb, initials[c + 1], x + L.gx + c * L.cell + L.cell / 2, y + L.head_h + L.wk_h / 2,
            { size = Draw.px2size(Draw.S(15)), align = "center", valign = "middle", color = Draw.DARK })
    end
    local first = self.cal_year * 10000 + self.cal_month * 100 + 1
    local lead = Core.dayOfWeek(first)
    local count = Core.daysInMonth(self.cal_year, self.cal_month)
    local today = Core.today()
    for d = 1, count do
        local i = lead + d - 1
        local col, row = i % 7, math.floor(i / 7)
        local cx = x + L.gx + col * L.cell
        local cy = y + L.gy + row * L.cell
        local date = first + d - 1
        local inside = self.index:indexOfDate(date) ~= nil
        local pad = Draw.S(2)
        local bx, by, bs = cx + pad, cy + pad, L.cell - 2 * pad
        local numsize = Draw.px2size(Draw.S(22))
        if not inside then
            Draw.text(bb, tostring(d), cx + L.cell / 2, cy + L.cell / 2, { size = numsize, align = "center", valign = "middle", color = Draw.GRAY })
        else
            local rec = self:recordFor(date)
            local ink = Draw.BLACK
            if rec.played and not rec.lost and rec.mistakes == 0 then
                Draw.rect(bb, bx, by, bs, bs, Draw.ink("green", Draw.BLACK, 0x60))
                ink = Draw.WHITE
            elseif rec.played and not rec.lost then
                Draw.rect(bb, bx, by, bs, bs, Draw.ink("yellow", Draw.DARK, 0xC4))
                Draw.frame(bb, bx, by, bs, bs, Draw.S(1), Draw.BLACK)
                ink = Draw.colour() and Draw.BLACK or Draw.WHITE
            else
                Draw.frame(bb, bx, by, bs, bs, Draw.S(1) + 1, Draw.BLACK)
                if rec.lost then
                    Draw.line(bb, bx + 5, by + 5, bx + bs - 6, by + bs - 6, Draw.S(1), Draw.GRAY)
                    Draw.line(bb, bx + bs - 6, by + 5, bx + 5, by + bs - 6, Draw.S(1), Draw.GRAY)
                end
            end
            Draw.text(bb, tostring(d), cx + L.cell / 2, cy + L.cell / 2, { size = numsize, bold = true, align = "center", valign = "middle", color = ink })
            if not rec.played and self.games[tostring(date)] then
                Draw.disc(bb, bx + bs - Draw.S(6), by + Draw.S(6), Draw.S(3), Draw.BLACK)
            end
            if date == today then
                Draw.frame(bb, cx, cy, L.cell, L.cell, Draw.S(3), Draw.BLACK)
            end
        end
    end
    -- Footer: Today button and legend.
    local fy = y + L.foot_y
    local bw = math.floor(w * 0.26)
    Draw.box(bb, x + L.margin, fy, bw, L.foot_h, { fill = Draw.WHITE, border = Draw.S(1) + 1, r = Draw.S(3) })
    Draw.text(bb, _("Today"), x + L.margin + bw / 2, fy + L.foot_h / 2, { size = Draw.px2size(Draw.S(22)), bold = true, align = "center", valign = "middle" })
    Draw.text(bb, Draw.colour() and _("Green: perfect   Yellow: mistakes   Crossed: lost   Dot: started")
        or _("Solid: perfect   Gray: mistakes   Crossed: lost   Dot: started"), x + L.margin + bw + Draw.S(10), fy + L.foot_h / 2,
        { size = Draw.px2size(Draw.S(16)), valign = "middle", maxw = w - bw - 2 * L.margin - Draw.S(10) })
end

function Connections:tapArchive(lx, ly, w, h)
    local L = self:calLayout(w, h)
    for _i, b in ipairs(self:calButtons(w, L)) do
        if lx >= b.x and lx < b.x + b.w and ly >= b.y and ly < b.y + b.h then
            if b.id == "year-" then self:stepYear(-1) elseif b.id == "year+" then self:stepYear(1)
            elseif b.id == "month-" then self:stepMonth(-1) else self:stepMonth(1) end
            self:setStatusQuiet(self:archiveStatus())
            self:refresh()
            return false
        end
    end
    if ly >= L.foot_y and ly <= L.foot_y + L.foot_h and lx >= L.margin and lx <= L.margin + w * 0.26 then
        self:showMonthOf(math.min(Core.today(), self.index:lastDate()))
        self:setStatusQuiet(self:archiveStatus())
        self:refresh()
        return false
    end
    if lx >= L.gx and lx < L.gx + 7 * L.cell and ly >= L.gy and ly < L.gy + 6 * L.cell then
        local col = math.floor((lx - L.gx) / L.cell)
        local row = math.floor((ly - L.gy) / L.cell)
        local first = self.cal_year * 10000 + self.cal_month * 100 + 1
        local d = row * 7 + col - Core.dayOfWeek(first) + 1
        if d >= 1 and d <= Core.daysInMonth(self.cal_year, self.cal_month) then
            local i = self.index:indexOfDate(first + d - 1)
            if i then self:startPuzzle(i) end
        end
    end
    return false
end

-- How to play ----------------------------------------------------------------------------------------------------------------------

function Connections:paintHowto(bb, x, y, w, h)
    local m = Draw.S(14)
    local iw = w - 2 * m
    local cy = y + Draw.S(8)
    Draw.text(bb, _("Sixteen words, four groups"), x + m, cy, { size = Draw.px2size(Draw.S(26)), bold = true })
    cy = cy + Draw.S(36)
    cy = cy + Draw.para(bb, _("Tap four that share something, then Submit. Four wrong guesses and it is over."),
        x + m, cy, iw, { size = Draw.px2size(Draw.S(20)) }) + Draw.S(14)
    local board = {
        { "HAIL", "SLEET", "RAIN", "SNOW" }, { "BOB", "OTTO", "ANNA", "EWE" },
        { "REED", "PIPE", "DRUM", "HORN" }, { "MARS", "VENUS", "PLUTO", "CERES" },
    }
    local gap = Draw.S(3)
    local tw = math.floor((iw - 3 * gap) / 4)
    local th = Draw.S(44)
    Draw.rect(bb, x + m, cy, iw, th + Draw.S(14), Draw.BLACK)
    Draw.text(bb, _("WET WEATHER"), x + w / 2, cy + Draw.S(5), { size = Draw.px2size(Draw.S(20)), bold = true, align = "center", color = Draw.WHITE })
    Draw.text(bb, "HAIL, SLEET, RAIN, SNOW", x + w / 2, cy + Draw.S(5) + Draw.S(26), { size = Draw.px2size(Draw.S(17)), align = "center", color = Draw.WHITE })
    cy = cy + th + Draw.S(14) + gap
    for r = 2, 4 do
        for c = 1, 4 do
            local tx = x + m + (c - 1) * (tw + gap)
            Draw.frame(bb, tx, cy, tw, th, Draw.S(1) + 1, Draw.BLACK)
            Draw.text(bb, board[r][c], tx + tw / 2, cy + th / 2, { size = Draw.px2size(Draw.S(20)), bold = true, align = "center", valign = "middle" })
        end
        cy = cy + th + gap
    end
    cy = cy + Draw.S(10)
    cy = cy + Draw.para(bb, _("Wet weather is solved and has closed up. \"One away\" means three of your four were right."),
        x + m, cy, iw, { size = Draw.px2size(Draw.S(20)) }) + Draw.S(14)
    local pip = Draw.S(8)
    for i = 1, Core.MAX_MISTAKES do Draw.disc(bb, x + m + pip + (i - 1) * (2 * pip + Draw.S(5)), cy + pip, pip, Draw.BLACK) end
    Draw.text(bb, _("mistakes left"), x + m + Core.MAX_MISTAKES * (2 * pip + Draw.S(5)) + Draw.S(8), cy + pip,
        { size = Draw.px2size(Draw.S(20)), valign = "middle" })
    cy = cy + 2 * pip + Draw.S(16)
    cy = cy + Draw.para(bb, _("Shuffle only moves the tiles. It never changes the answer."), x + m, cy, iw, { size = Draw.px2size(Draw.S(20)) }) + Draw.S(14)
    Draw.text(bb, _("Tap anywhere to go back"), x + w / 2, y + h - Draw.S(30), { size = Draw.px2size(Draw.S(17)), align = "center", color = Draw.DARK })
end

-- Dispatch ----------------------------------------------------------------------------------------------------------------------------

function Connections:paintBody(bb, x, y, w, h)
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    if self.view == "board" then self:paintBoard(bb, x, y, w, h)
    elseif self.view == "archive" then self:paintArchive(bb, x, y, w, h)
    elseif self.view == "howto" then self:paintHowto(bb, x, y, w, h)
    else self:paintMenu(bb, x, y, w, h) end
end

function Connections:onBodyTap(lx, ly, w, h)
    if self.busy then return false end
    if self.view == "board" then
        local g = self.game
        if not g or g.result ~= "playing" then return false end
        local L = self:boardLayout(w, h)
        local revealed = g:revealedCount()
        for i = 1, g.tiles do
            local col = (i - 1) % 4
            local row = revealed + math.floor((i - 1) / 4)
            local tx = L.margin + col * (L.tile_w + L.gap)
            local ty = L.top + row * (L.row_h + L.gap)
            if lx >= tx and lx < tx + L.tile_w and ly >= ty and ly < ty + L.row_h then
                self.toast = nil
                g:toggleTile(i)
                return true
            end
        end
        return false
    elseif self.view == "archive" then return self:tapArchive(lx, ly, w, h)
    elseif self.view == "howto" then
        self:enterView("menu")
        return false
    end
    return self:tapMenu(lx, ly, w, h)
end

-- Page buttons: next submits, previous shuffles (touch does everything else).
function Connections:onKeyNext()
    if self.view == "board" then self:doSubmit() end
end

function Connections:onKeyPrev()
    if self.view == "board" then self:doShuffle() end
end

return Connections
