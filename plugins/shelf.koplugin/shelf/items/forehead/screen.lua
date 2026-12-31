--[[--
Forehead screen. Port of CrossPlay's ForeheadActivity and ForeheadScreens.

One player holds the device against their forehead, screen out. Everyone else shouts clues.
Bottom half of the screen (or the forward page button) is GOT IT, top half (or the back page
button) is PASS. The word is as large as the screen allows so it reads across a table. The clock
is a bar of eight segments, repainted only when a segment moves (a per-second countdown would be
sixty partial refreshes in a round).

Differences from the X4 build: the Verta stays in portrait (the word gets the full 1072 px width),
touch zones and page buttons replace the two side keys, and there is no link play.
]]

local Core = require("shelf/items/forehead/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Geom = require("ui/geometry")
local Kit = require("shelf/items/forehead/kit")
local Store = require("shelf/lib/store")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

local ROWS_PER_PAGE = 9        -- categories per page in the picker
local RESULTS_PER_PAGE = 16    -- two columns of eight

local HOWTO = {
    { title = _("THE GAME"), figure = "card",
      body = _("One player holds the device flat against their forehead, screen facing out. They cannot see it.\n\nEverybody else can, and shouts clues until they get it. One point for every word.") },
    { title = _("PASS AND GOT IT"), figure = "zones",
      body = _("Tap the bottom half of the screen for GOT IT and the top half for PASS. The page buttons work too: forward is GOT IT, back is PASS.\n\nThe screen labels both edges so the room can call them out. The tap zones stay clear of the edges where your fingers hold the device.") },
    { title = _("THE SCOREBOARD"), figure = "marks",
      body = _("Giving up costs nothing but the seconds it took. The word in your hand when the clock runs out is neither, and the results say so rather than quietly counting it against you. The marks there mean:") },
}

local Forehead = GameScreen:extend{
    item_id = "forehead",
    title = _("Forehead"),
    rules = _([[One player holds the device against their forehead, screen out, and cannot see it. Everybody else can, and shouts clues until they get the word. Get as many words as you can before the clock runs out.

Pick a category and a round length (30, 60, 90 or 120 seconds). Tap anywhere on the ready card to start.

During the round: tap the bottom half for GOT IT, the top half for PASS. The page buttons work as well: forward is GOT IT, back is PASS.

Passing costs nothing but the seconds it took. The word in your hand when the clock runs out is neither got nor passed.

The clock is a bar of eight segments, so the screen only updates when a segment moves. When it empties, the round ends with a full refresh.

Each category keeps its own best score, and the device remembers the words it has dealt so you do not see the same one twice in an evening.]]),
}

-- Setup, save -----------------------------------------------------------------------------------

function Forehead:setup()
    local saved = Store.load(self.item_id) or {}
    self.category = saved.category or 0
    if self.category < 0 or self.category >= Core.CATEGORY_COUNT then self.category = 0 end
    self.round_seconds = Core.DEFAULT_ROUND_SECONDS
    for _i, len in ipairs(Core.ROUND_LENGTHS) do
        if len == saved.round_seconds then self.round_seconds = len end
    end
    self.deck = Core.Deck.new()
    self.deck:setMask(saved.deck)
    self.record = Core.Record.from(saved.record)
    self.round = Core.Round.new()
    self.view = "menu"
    self.picker_page, self.howto_page, self.result_page = 1, 1, 1
    self.confirming_reset = false
    self.armed_shown = false
    self.now = function() return require("socket").gettime() end   -- replaced by tests
    self.settle_secs = 0.8        -- taps this soon after the round ends are ignored
    self.hits = {}
    self:updateStatus()
end

function Forehead:save()
    Store.save(self.item_id, {
        category = self.category,
        round_seconds = self.round_seconds,
        deck = self.deck:mask(),
        record = self.record:data(),
    })
end

function Forehead:updateStatus()
    local v = self.view
    local text
    if v == "play" or v == "ready" then text = Core.category(self.category).title
    elseif v == "result" then text = Core.category(self.category).title
    elseif v == "picker" then text = string.format(_("Page %d of %d"), self.picker_page, self:pickerPages())
    elseif v == "howto" then text = string.format(_("%d of %d"), self.howto_page, #HOWTO)
    elseif v == "settings" then text = _("Settings")
    else text = string.format(_("%s, %d seconds"), Core.category(self.category).title, self.round_seconds) end
    if self.title_bar then self:setStatus(text) else self.status = text end
end

function Forehead:go(view, mode)
    self.view = view
    if view ~= "play" then self:stopClock() end
    self:updateStatus()
    self:refresh(mode)
end

-- Round flow ------------------------------------------------------------------------------------

function Forehead:startRound()
    self.round:begin(self.category, self.round_seconds, self.deck, Core.Rng.new(Core.seed()))
    self.start_time = self.now()
    self.last_tick = -1
    self.result_page = 1
    self.view = "play"
    self:updateStatus()
    self:refresh("full")
    self:scheduleTick()
end

function Forehead:secondsLeft()
    local elapsed = self.now() - (self.start_time or self.now())
    return math.max(0, self.round_seconds - math.floor(elapsed))
end

function Forehead:scheduleTick()
    self:stopClock()
    self.tick_fn = self:later(1, function() self:tick() end)
end

function Forehead:stopClock()
    if self.tick_fn then self:cancel(self.tick_fn) end
    self.tick_fn = nil
end

--- Once a second: end the round at zero, otherwise repaint only when a bar segment moved.
function Forehead:tick()
    self.tick_fn = nil
    if self.view ~= "play" then return end
    local left = self:secondsLeft()
    if left <= 0 then return self:endRound() end
    if (self.round_seconds - left) % 20 == 0 then   -- keep the device awake mid-round
        pcall(function() UIManager.event_hook:execute("InputEvent") end)
    end
    local seg = Core.barSegments(left, self.round_seconds)
    if seg ~= self.last_tick then
        self.last_tick = seg
        self:refreshClock()
    end
    self:scheduleTick()
end

function Forehead:refreshClock()
    local r = self.clock_box
    if not r or not self.body_dimen then return self:refreshBody("fast") end
    local b = self.body_dimen
    UIManager:setDirty(self, function()
        return self:refreshMode("fast"), Geom:new{ x = b.x + r.x, y = b.y + r.y, w = r.w, h = r.h }
    end)
end

function Forehead:answer(got)
    if self.view ~= "play" or not self.round:live() then return end
    local rng = Core.Rng.new(Core.seed())
    if got then self.round:got(self.deck, rng) else self.round:missed(self.deck, rng) end
    if not self.round:live() then
        self:endRound()
    else
        self:refreshBody()
    end
end

function Forehead:endRound()
    self:stopClock()
    self.round:expire()
    self.record:push(self.round:category(), self.round:score())
    self:save()
    self.result_page = 1
    self.swallow_until = self.now() + self.settle_secs
    self:go("result", "full")   -- the buzzer is the full-refresh blink
end

-- Painting --------------------------------------------------------------------------------------

function Forehead:paintBody(bb, x, y, w, h)
    Kit.begin(self, x, y, w, h)
    local v = self.view
    if v == "menu" then self:paintMenu(bb, x, y, w, h)
    elseif v == "picker" then self:paintPicker(bb, x, y, w, h)
    elseif v == "settings" then self:paintSettings(bb, x, y, w, h)
    elseif v == "howto" then self:paintHowTo(bb, x, y, w, h)
    elseif v == "ready" then self:paintReady(bb, x, y, w, h)
    elseif v == "play" then self:paintPlay(bb, x, y, w, h)
    elseif v == "result" then self:paintResult(bb, x, y, w, h)
    end
    self.armed_shown = self.view == "settings" and self.confirming_reset
end

-- A tappable row: label at the left, value at the right.
local function row(self, bb, x, y, w, h, label, value, fn, tag, style)
    Kit.button(self, bb, x, y, w, h, "", { style = style or "outline", fn = fn, tag = tag })
    local fg = style == "solid" and Draw.WHITE or Draw.BLACK
    local pad = Draw.S(20)
    local vw = 0
    if value then
        local size = Draw.fitSize(value, w * 0.5, h * 0.46, { max = Draw.px2size(h * 0.46) })
        local tw = Draw.text(bb, value, x + w - pad, y + h / 2, { size = size, align = "right", valign = "middle", color = fg })
        vw = tw + pad
    end
    local lsize = Draw.fitSize(label, w - 2 * pad - vw, h * 0.46, { bold = true, max = Draw.px2size(h * 0.46) })
    Draw.text(bb, label, x + pad, y + h / 2, { size = lsize, bold = true, align = "left", valign = "middle", color = fg })
end

function Forehead:paintMenu(bb, x, y, w, h)
    local m = Draw.S(24)
    local info = Core.category(self.category)
    -- The play card: a box with a play mark, not a line of type that happens to be tappable.
    local ch = Draw.S(150)
    local cy = y + Draw.S(14)
    Draw.frame(bb, x + m, cy, w - 2 * m, ch, Draw.S(3), Draw.BLACK, Draw.S(10))
    local mark = Draw.S(52)
    local mx = x + w - m - Draw.S(24) - mark
    Kit.triangle(bb, mx, cy + (ch - mark) / 2, mark, mark, "right")
    local tx, tw = x + m + Draw.S(20), mx - (x + m + Draw.S(20)) - Draw.S(16)
    Kit.fit(bb, info.title, tx, cy + Draw.S(14), tw, Draw.S(50), { bold = true, align = "left" })
    Kit.line(bb, info.hint, tx, cy + Draw.S(70), tw, Draw.S(24), { align = "left" })
    local state = self.record:everPlayed(self.category) and string.format(_("BEST %d"), self.record:bestIn(self.category)) or _("NEW")
    Kit.line(bb, state, tx, cy + Draw.S(104), tw, Draw.S(26), { align = "left", bold = true })
    Kit.hit(self, x + m, cy, w - 2 * m, ch, function() self:go("ready") end, "play")

    local ry = cy + ch + Draw.S(14)
    Kit.rule(bb, x + m, ry, w - 2 * m)
    local r = self.record
    local total = r.rounds > 0
        and string.format(_("TOTAL  %d %s  %d %s"), r.rounds, r.rounds == 1 and _("ROUND") or _("ROUNDS"), r.words, r.words == 1 and _("WORD") or _("WORDS"))
        or _("NO ROUNDS PLAYED YET")
    Kit.line(bb, total, x + m, ry + Draw.S(12), w - 2 * m, Draw.S(26), { align = "left", bold = true })

    -- Rows from the bottom
    local rh, rg = Draw.S(54), Draw.S(8)
    local top_of_rows = y + h - m - 3 * rh - 2 * rg
    row(self, bb, x + m, top_of_rows, w - 2 * m, rh, _("CATEGORY"), info.title, function()
        self.picker_page = math.floor(self.category / ROWS_PER_PAGE) + 1
        self:go("picker")
    end, "category")
    row(self, bb, x + m, top_of_rows + rh + rg, w - 2 * m, rh, _("SETTINGS"), string.format(_("%d SECONDS"), self.round_seconds), function()
        self.confirming_reset, self.armed_shown = false, false
        self:go("settings")
    end, "settings")
    row(self, bb, x + m, top_of_rows + 2 * (rh + rg), w - 2 * m, rh, _("HOW TO PLAY"), nil, function()
        self.howto_page = 1
        self:go("howto")
    end, "howto")

    -- The ornament: your last sixteen scores (a chart that is nobody else's evening).
    local py = ry + Draw.S(60)
    local ph = top_of_rows - Draw.S(16) - py
    Kit.brackets(bb, x + m, py, w - 2 * m, ph, Draw.S(22))
    if #r.recent > 0 then
        local inset = Draw.S(26)
        local plot_w, plot_h = w - 2 * m - 2 * inset, ph - 2 * inset - Draw.S(8)
        local count = Core.RECENT_COUNT
        local step = math.floor(plot_w / count)
        local left = x + m + inset + math.floor((plot_w - step * count) / 2)
        local base = py + inset + plot_h
        local peak = r:recentPeak()
        Draw.rect(bb, left, base, step * count, 2, Draw.BLACK)
        for i = 0, count - 1 do
            local score = r:recentAt(i)
            if score >= 0 then
                local bx = left + i * step + 3
                local bh = score <= 0 and 6 or 6 + math.floor(score * (plot_h - 6) / peak)
                local newest = i == count - 1
                Draw.rect(bb, bx, base - bh, step - 6, bh, newest and Draw.BLACK or Draw.WHITE)
                Draw.frame(bb, bx, base - bh, step - 6, bh, 3, Draw.BLACK)
            end
        end
    else
        Kit.line(bb, _("Your scores show up here"), x, py + ph / 2 - Draw.S(14), w, Draw.S(28), { color = Draw.DARK })
    end
end

function Forehead:pickerPages() return math.ceil(Core.CATEGORY_COUNT / ROWS_PER_PAGE) end

function Forehead:paintPicker(bb, x, y, w, h)
    local m = Draw.S(24)
    local pips_h = Draw.S(60)
    local first = (self.picker_page - 1) * ROWS_PER_PAGE
    local rh = math.floor((h - pips_h - 2 * Draw.S(10)) / ROWS_PER_PAGE) - Draw.S(6)
    for i = 0, ROWS_PER_PAGE - 1 do
        local category = first + i
        if category >= Core.CATEGORY_COUNT then break end
        local info = Core.category(category)
        local ry = y + Draw.S(10) + i * (rh + Draw.S(6))
        local current = category == self.category
        local value = self.record:everPlayed(category) and string.format(_("BEST %d"), self.record:bestIn(category)) or _("NEW")
        row(self, bb, x + m, ry, w - 2 * m, rh, info.title, value, function()
            self.category = category
            self:save()
            self:go("menu")
        end, "cat" .. category, current and "solid" or "outline")
    end
    self:paintPips(bb, x, y + h - pips_h, w, pips_h, self:pickerPages(), self.picker_page, function(p)
        self.picker_page = p
        self:updateStatus()
        self:refreshBody()
    end)
end

--- Page pips; every pip is a tap target.
function Forehead:paintPips(bb, x, y, w, h, pages, page, on_page)
    if pages < 2 then return end
    local dot, gap = Draw.S(18), Draw.S(26)
    local row_w = pages * dot + (pages - 1) * gap
    local sx = x + (w - row_w) / 2
    for p = 1, pages do
        local cx = sx + (p - 1) * (dot + gap) + dot / 2
        if p == page then
            Draw.disc(bb, cx, y + h / 2, dot / 2, Draw.BLACK)
        else
            Draw.circle(bb, cx, y + h / 2, dot / 2, 3, Draw.BLACK)
        end
        Kit.hit(self, cx - (dot + gap) / 2, y, dot + gap, h, function() on_page(p) end, "pip" .. p)
    end
end

function Forehead:paintSettings(bb, x, y, w, h)
    local m = Draw.S(24)
    local rh = Draw.S(70)
    local ry = y + Draw.S(20)
    row(self, bb, x + m, ry, w - 2 * m, rh, _("ROUND"), string.format(_("%d SECONDS"), self.round_seconds), function()
        local index = 1
        for i, len in ipairs(Core.ROUND_LENGTHS) do if len == self.round_seconds then index = i end end
        self.round_seconds = Core.ROUND_LENGTHS[index % #Core.ROUND_LENGTHS + 1]
        self.confirming_reset, self.armed_shown = false, false
        self:save()
        self:updateStatus()
        self:refreshBody()
    end, "length")
    Kit.line(bb, _("Tap to cycle 30, 60, 90, 120"), x + m, ry + rh + Draw.S(10), w - 2 * m, Draw.S(24), { align = "left", color = Draw.DARK })

    local ry2 = ry + rh + Draw.S(70)
    local anything = self:anythingToClear()
    local label = self.confirming_reset and _("TAP AGAIN TO WIPE") or _("RESET EVERYTHING")
    row(self, bb, x + m, ry2, w - 2 * m, rh, label, nil, function()
        local tap = Core.resetTap(self:anythingToClear(), self.confirming_reset, self.armed_shown)
        if tap == "ignore" then return end
        if tap == "arm" then
            self.confirming_reset, self.armed_shown = true, false
        else
            self.record = Core.Record.new()
            self.deck:reset()
            self.category = 0
            self.round_seconds = Core.DEFAULT_ROUND_SECONDS
            self.confirming_reset, self.armed_shown = false, false
            self:save()
            self:updateStatus()
        end
        self:refreshBody()
    end, "reset", self.confirming_reset and "solid" or (anything and "outline" or "disabled"))
    local sub = not anything and _("Nothing to clear yet")
        or (self.confirming_reset and _("This cannot be undone") or _("Scores, words dealt and settings"))
    Kit.line(bb, sub, x + m, ry2 + rh + Draw.S(10), w - 2 * m, Draw.S(24), { align = "left", color = Draw.DARK })
    if not anything then
        -- A disabled row cannot be tapped, but keep the explanation on screen.
    end
end

function Forehead:anythingToClear()
    return self.record.rounds > 0 or self.deck:anySeen() or self.category ~= 0 or self.round_seconds ~= Core.DEFAULT_ROUND_SECONDS
end

-- Draws the mini device used by the how-to pages.
local function miniDevice(bb, x, y, w, h, word, labelled)
    Draw.frame(bb, x, y, w, h, Draw.S(3), Draw.BLACK, Draw.S(8))
    local band = math.floor(h * 0.14)
    Draw.rect(bb, x + 3, y + 3, w - 6, band, Draw.BLACK)
    Draw.rect(bb, x + 3, y + h - 3 - band, w - 6, band, Draw.BLACK)
    if labelled then
        Draw.text(bb, "PASS", x + w / 2, y + 3 + band / 2, { size = Draw.px2size(band * 0.6), bold = true, align = "center", valign = "middle", color = Draw.WHITE })
        Draw.text(bb, "GOT IT", x + w / 2, y + h - 3 - band / 2, { size = Draw.px2size(band * 0.6), bold = true, align = "center", valign = "middle", color = Draw.WHITE })
    end
    Kit.fit(bb, word, x + Draw.S(8), y + h / 2 - Draw.S(20), w - Draw.S(16), Draw.S(40), { bold = true })
end

local function markGlyph(bb, mark, cx, cy, r)
    if mark == Core.GOT then
        Draw.disc(bb, cx, cy, r, Draw.BLACK)
    elseif mark == Core.MISSED then
        Draw.circle(bb, cx, cy, r, math.max(3, math.floor(r / 3)), Draw.BLACK)
    else
        Draw.rect(bb, cx - r, cy - r / 4, r * 2, r / 2, Draw.BLACK)
    end
end

function Forehead:paintHowTo(bb, x, y, w, h)
    local m = Draw.S(24)
    local page = HOWTO[self.howto_page]
    Kit.hit(self, x, y, w, h, function() self:nextHowTo() end, "next")
    local pips_h = Draw.S(60)
    Kit.fit(bb, page.title, x + m, y + Draw.S(16), w - 2 * m, Draw.S(48), { bold = true, align = "left" })
    local th = Kit.para(bb, page.body, x + m, y + Draw.S(80), w - 2 * m, Draw.S(26), { align = "left" })
    local fy = y + Draw.S(80) + th + Draw.S(24)
    local fh = y + h - pips_h - Draw.S(50) - fy
    if page.figure == "marks" then
        local marks = { { Core.GOT, _("You got it") }, { Core.MISSED, _("You passed") }, { Core.UNANSWERED, _("Time ran out") } }
        local rh = math.min(Draw.S(52), math.floor(fh / 3))
        for i, mk in ipairs(marks) do
            local cy = fy + (i - 1) * rh + rh / 2
            markGlyph(bb, mk[1], x + m + Draw.S(22), cy, Draw.S(14))
            Draw.text(bb, mk[2], x + m + Draw.S(60), cy, { size = Draw.px2size(rh * 0.5), valign = "middle" })
        end
    else
        local dh = math.min(fh, Draw.S(300))
        local dw = math.floor(dh * 0.62)
        miniDevice(bb, x + (w - dw) / 2, fy, dw, dh, "PENGUIN", page.figure == "zones")
    end
    Kit.line(bb, self.howto_page == #HOWTO and _("Tap to finish") or _("Tap to continue"), x, y + h - pips_h - Draw.S(36), w, Draw.S(24), { color = Draw.DARK })
    self:paintPips(bb, x, y + h - pips_h, w, pips_h, #HOWTO, self.howto_page, function(p)
        self.howto_page = p
        self:updateStatus()
        self:refreshBody()
    end)
end

function Forehead:nextHowTo()
    if self.howto_page < #HOWTO then
        self.howto_page = self.howto_page + 1
        self:updateStatus()
        self:refreshBody()
    else
        self:go("menu")
    end
end

-- The two key bands: this is the only screen where labels follow where the controls are.
local function keyBands(bb, x, y, w, h, band)
    Draw.rect(bb, x, y, w, band, Draw.BLACK)
    Draw.rect(bb, x, y + h - band, w, band, Draw.BLACK)
    Draw.text(bb, "PASS", x + w / 2, y + band / 2, { size = Draw.px2size(band * 0.56), bold = true, align = "center", valign = "middle", color = Draw.WHITE })
    Draw.text(bb, "GOT IT", x + w / 2, y + h - band / 2, { size = Draw.px2size(band * 0.56), bold = true, align = "center", valign = "middle", color = Draw.WHITE })
end

function Forehead:paintReady(bb, x, y, w, h)
    local band = Draw.S(54)
    keyBands(bb, x, y, w, h, band)
    local info = Core.category(self.category)
    local m = Draw.S(30)
    Kit.fit(bb, info.title, x + m, y + band + Draw.S(60), w - 2 * m, Draw.S(90), { bold = true })
    Kit.fit(bb, info.hint, x + m, y + band + Draw.S(170), w - 2 * m, Draw.S(40))
    Kit.line(bb, string.format(_("%d seconds"), self.round_seconds), x, y + band + Draw.S(230), w, Draw.S(30), { color = Draw.DARK })
    local by = y + h - band - Draw.S(160)
    Kit.fit(bb, _("HOLD IT ON YOUR FOREHEAD"), x + m, by, w - 2 * m, Draw.S(44), { bold = true })
    Kit.fit(bb, _("TAP OR PRESS A PAGE BUTTON"), x + m, by + Draw.S(60), w - 2 * m, Draw.S(44))
    -- Tapping the middle starts it, as the round does for the keys.
    Kit.hit(self, x, y + band, w, h - 2 * band, function() self:startRound() end, "start")
end

--- Largest size at which `text` fits in (w, h) on at most three lines, breaking on spaces only.
-- Cached by text and box, since measuring is the expensive part.
function Forehead:layOutCard(text, w, h)
    self.card_cache = self.card_cache or {}
    local key = text .. "|" .. w .. "|" .. h
    if self.card_cache[key] then return self.card_cache[key] end
    local words = {}
    for word in text:gmatch("%S+") do words[#words + 1] = word end
    local best
    local px = math.min(h, Draw.S(300))
    while px >= Draw.S(26) do
        local size = Draw.px2size(px)
        local lines, line = {}, ""
        local fits = true
        for _i, word in ipairs(words) do
            local try = line == "" and word or (line .. " " .. word)
            local tw = Draw.textSize(try, { size = size, bold = true })
            if tw <= w or line == "" then
                line = try
            else
                lines[#lines + 1] = line
                line = word
            end
        end
        lines[#lines + 1] = line
        local _w, lh = Draw.textSize("H", { size = size, bold = true })
        if #lines > 3 then fits = false end
        for _i, l in ipairs(lines) do
            if (Draw.textSize(l, { size = size, bold = true })) > w then fits = false end
        end
        if fits and #lines * lh <= h then
            best = { size = size, lines = lines, line_h = lh }
            break
        end
        px = math.floor(px * 0.9)
    end
    best = best or { size = Draw.px2size(Draw.S(26)), lines = { text }, line_h = Draw.S(40) }
    self.card_cache[key] = best
    return best
end

function Forehead:paintPlay(bb, x, y, w, h)
    local band = Draw.S(54)
    keyBands(bb, x, y, w, h, band)
    local left = self:secondsLeft()
    local segments = Core.barSegments(left, self.round_seconds)
    local m = Draw.S(40)
    local bar_y = y + band + Draw.S(24)
    local bar_h = Draw.S(30)
    local bar_w = w - 2 * m
    for i = 0, Core.BAR_SEGMENTS - 1 do
        local x0 = x + m + math.floor(bar_w * i / Core.BAR_SEGMENTS)
        local x1 = x + m + math.floor(bar_w * (i + 1) / Core.BAR_SEGMENTS)
        if i < segments then
            Draw.rect(bb, x0, bar_y, x1 - x0 - 6, bar_h, Draw.BLACK)
        else
            Draw.frame(bb, x0, bar_y, x1 - x0 - 6, bar_h, 3, Draw.BLACK)
        end
    end
    -- The score shares the bar's row group at its right edge.
    local score_h = Draw.S(44)
    Draw.text(bb, tostring(self.round:score()), x + w - m, bar_y + bar_h + Draw.S(10), {
        size = Draw.px2size(score_h), bold = true, align = "right" })
    self.clock_box = { x = m - Draw.S(8), y = (bar_y - y) - Draw.S(8), w = w - 2 * m + Draw.S(16), h = bar_h + score_h + Draw.S(36) }
    -- The word: centred in the white area between the two bands, fitted to that area minus the chrome.
    local white_top, white_h = y + band, h - 2 * band
    local chrome = Draw.S(24) + bar_h + Draw.S(10) + score_h + Draw.S(20)
    local fit_h = white_h - 2 * chrome
    local layout = self:layOutCard(self.round:cardText(), w - 2 * m, fit_h)
    local block = #layout.lines * layout.line_h
    local ty = white_top + (white_h - block) / 2
    for i, line in ipairs(layout.lines) do
        Draw.text(bb, line, x + w / 2, ty + (i - 1) * layout.line_h, { size = layout.size, bold = true, align = "center" })
    end
    -- Touch zones: bands across the middle of each half, clear of the edges the fingers hold.
    local ix, iy = math.floor(w * 0.12), Draw.S(40)
    Kit.hit(self, x + ix, y + iy, w - 2 * ix, h / 2 - iy, function() self:answer(false) end, "pass")
    Kit.hit(self, x + ix, y + h / 2, w - 2 * ix, h / 2 - iy, function() self:answer(true) end, "got")
end

function Forehead:paintResult(bb, x, y, w, h)
    local m = Draw.S(24)
    local round = self.round
    local cards = round:cards()
    local score = round:score()
    -- Score block
    local sy = y + Draw.S(10)
    Draw.text(bb, tostring(score), x + w / 2 - Draw.S(90), sy, { size = Draw.px2size(Draw.S(150)), bold = true, align = "center" })
    Draw.text(bb, score == 1 and _("WORD") or _("WORDS"), x + w / 2 + Draw.S(100), sy + Draw.S(34), { size = Draw.px2size(Draw.S(42)), bold = true, align = "left" })
    Draw.text(bb, string.format(_("OUT OF %d"), cards), x + w / 2 + Draw.S(100), sy + Draw.S(86), { size = Draw.px2size(Draw.S(30)), align = "left" })
    Kit.rule(bb, x + m, sy + Draw.S(178), w - 2 * m)

    -- Buttons and pips from the bottom
    local bh = Draw.S(58)
    local bw = math.floor((w - 2 * m - Draw.S(12)) / 2)
    local by = y + h - m - bh
    Kit.button(self, bb, x + m, by, bw, bh, _("PLAY AGAIN"), { style = "solid", fn = function() self:go("ready") end, tag = "again" })
    Kit.button(self, bb, x + m + bw + Draw.S(12), by, bw, bh, _("DONE"), { style = "outline", fn = function() self:go("menu") end, tag = "done" })
    local pips_h = Draw.S(50)
    local pages = self:resultPages()
    local page = math.min(self.result_page, pages)
    self:paintPips(bb, x, by - Draw.S(8) - pips_h, w, pips_h, pages, page, function(p)
        self.result_page = p
        self:refreshBody()
    end)

    -- The list: this is the screen people argue over, so it gets the room.
    local list_top = sy + Draw.S(200)
    local list_bottom = by - Draw.S(8) - pips_h
    local on_page = math.min(RESULTS_PER_PAGE, cards - (page - 1) * RESULTS_PER_PAGE)
    local rows = 8
    local left_count = math.min(rows, math.ceil(on_page / 2))
    local row_h = math.floor((list_bottom - list_top) / rows)
    local col_w = math.floor((w - 2 * m) / 2)
    for slot = 0, on_page - 1 do
        local index = (page - 1) * RESULTS_PER_PAGE + slot
        local col = slot < left_count and 0 or 1
        local r = slot < left_count and slot or slot - left_count
        local cx = x + m + col * col_w
        local cy = list_top + r * row_h
        markGlyph(bb, round:markAt(index), cx + Draw.S(14), cy + row_h / 2, Draw.S(9))
        Kit.fit(bb, round:textAt(index), cx + Draw.S(38), cy + row_h / 2, col_w - Draw.S(46), math.floor(row_h * 0.62), { align = "left", valign = "middle" })
    end
    if cards == 0 then
        Kit.line(bb, _("No words this round"), x, list_top + Draw.S(40), w, Draw.S(30), { color = Draw.DARK })
    end
end

function Forehead:resultPages()
    return math.max(1, math.ceil(self.round:cards() / RESULTS_PER_PAGE))
end

-- Input -----------------------------------------------------------------------------------------

function Forehead:onBodyTap(lx, ly)
    if self.view == "result" and self.swallow_until and self.now() < self.swallow_until then
        return false   -- the tap that was meant for the last card
    end
    Kit.tap(self, lx, ly)
    return false
end

--- Page buttons. Play: forward is GOT IT, back is PASS. Elsewhere they page or start.
function Forehead:onKeyNext()
    local v = self.view
    if v == "play" then self:answer(true)
    elseif v == "ready" then self:startRound()
    elseif v == "menu" then self:go("ready")
    elseif v == "picker" then self:pagePicker(1)
    elseif v == "howto" then self:nextHowTo()
    elseif v == "result" then
        if self.swallow_until and self.now() < self.swallow_until then return end
        local pages = self:resultPages()
        if pages > 1 then
            self.result_page = Core.pageAfter(self.result_page, 1, pages)
            self:refreshBody()
        else
            self:go("ready")
        end
    end
end

function Forehead:onKeyPrev()
    local v = self.view
    if v == "play" then self:answer(false)
    elseif v == "ready" then self:startRound()
    elseif v == "picker" then self:pagePicker(-1)
    elseif v == "howto" and self.howto_page > 1 then
        self.howto_page = self.howto_page - 1
        self:updateStatus()
        self:refreshBody()
    elseif v == "result" then
        if self.swallow_until and self.now() < self.swallow_until then return end
        local pages = self:resultPages()
        if pages > 1 then
            self.result_page = Core.pageAfter(self.result_page, -1, pages)
            self:refreshBody()
        end
    end
end

function Forehead:pagePicker(step)
    self.picker_page = Core.pageAfter(self.picker_page, step, self:pickerPages())
    self:updateStatus()
    self:refreshBody()
end

--- Back: from the round it ends nothing (no record), everywhere else it goes to the menu.
function Forehead:onShelfClose()
    if self.view ~= "menu" then
        self.confirming_reset, self.armed_shown = false, false
        if self.view == "play" then self.round:expire() end
        self:go("menu")
    else
        self:close()
    end
    return true
end

function Forehead:getMenuItems()
    local items = {}
    if self.view ~= "menu" then
        table.insert(items, { text = _("Back to the menu"), callback = function() self:onShelfClose() end })
    end
    return items
end

function Forehead:onCloseWidget()
    self:stopClock()
    GameScreen.onCloseWidget(self)
end

return Forehead
