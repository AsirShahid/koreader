--[[--
Murdle screen. Port of CrossPlay's MurdleActivity and MurdleScreens: a murder-mystery logic grid.

Views: the menu (your board in miniature), the case (three faces: Clues, Grid, Cast), the accusation, the verdict,
difficulty and how to solve. The case itself comes from core.lua (same generator as the C++, seeded), and the grid is
the C++ staircase of blocks with tap-to-cycle marks: blank, X (ruled out), dot (locked in). A dot crosses out the
rest of its row and column in its block with a light X; the grid never takes back a mark you made yourself.

Footer buttons switch faces, the page buttons turn clue pages, Back goes to the parent view.
]]

local Art = require("shelf/items/murdle/art")
local Cast = require("shelf/items/murdle/cast")
local Core = require("shelf/items/murdle/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Store = require("shelf/lib/store")
local Text = require("shelf/items/murdle/text")
local _ = require("gettext")

local TIER_NAMES = { [0] = _("Elementary"), _("Nosy"), _("Hard Boiled"), _("Impossible") }
local TIER_SHAPES = {
    [0] = _("3 of each, plain clues"),
    _("4 of each, nothing said plainly"),
    _("4 of each, plus motives"),
    _("Motives, and the killer lies"),
}
local TIER_CLUES = { [0] = _("About 4 to 7 clues"), _("About 7 to 13 clues"), _("About 10 to 16 clues"), _("About 9 to 15 clues") }

-- How to solve: four beats, then the four states of a square. Also the text of the menu's "How to play".
local BEATS = {
    { title = _("Everyone has a place"),
      body = _("Each suspect carried one weapon and was in one place, and no two of them share. On the harder levels each also has one motive. One of them did it.") },
    { title = _("The grid is your pencil"),
      body = _("Every pair of things meets in one square. Tap a square once to rule it out, again to lock it in, a third time to clear it. Locking one in rules out the rest of its row and column in that block, in a lighter mark. The grid only ever takes back marks it made itself: yours stay until you clear them."),
      swatches = true },
    { title = _("The clues do the rest"),
      body = _("Read a clue, mark what it rules out, then tap the clue to tick it off. Clues never lie, unless the case says a suspect is speaking. On Impossible every statement is true except the murderer's, so solve the statements and the murderer together.") },
    { title = _("Then name them"),
      body = _("The last clue describes what was beside the body, not who left it there. Find that thing on your grid, then tap Accuse and name the suspect, the weapon, the place (and the motive). The Cast page lists everyone, with the details the clues use.") },
}

local function rulesText()
    local parts = {}
    for _i, b in ipairs(BEATS) do parts[#parts + 1] = b.title:upper() .. "\n" .. b.body end
    parts[#parts + 1] = _("The squares: blank means not sure, a dot means it was them, a heavy X is a square you ruled out, a light X is one the grid ruled out from your dots.")
    return table.concat(parts, "\n\n")
end

local Murdle = GameScreen:extend{
    item_id = "murdle",
    title = _("Murdle"),
    rules = rulesText(),
}

local FACES = { "clues", "grid", "info" }

---------------------------------------------------------------------------------------------------
-- State

function Murdle:setup()
    local saved = Store.load(self.item_id) or {}
    local tier = tonumber(saved.tier) or 0
    self.tier = (tier >= 0 and tier < Core.TIER_COUNT) and math.floor(tier) or 0
    self.case_number = tonumber(saved.case_number) or 0
    self.solved_count = tonumber(saved.solved_count) or 0
    self.wrong_count = tonumber(saved.wrong_count) or 0
    self.record = tonumber(saved.record) or 0
    self.view = "menu"
    self.face = "clues"
    self.page, self.info_page, self.howto_page = 1, 1, 1
    self.picks = {}
    self.struck = {}
    self.solved = false
    self.wrong = 0
    self._flow = {}
    local p = saved.puzzle and Core.unpack(saved.puzzle)
    if p then
        self.puzzle = p
        self.marks = Core.Marks.new(p.shape)
        self.marks:unpack(saved.marks)
        for _i, k in ipairs(saved.struck or {}) do
            if type(k) == "number" and k >= 1 and k <= #p.clues then self.struck[k] = true end
        end
        self.solved = saved.solved == true
        self.wrong = tonumber(saved.wrong) or 0
        if saved.face == "grid" or saved.face == "info" then self.face = saved.face end
        self.page = math.max(1, tonumber(saved.page) or 1)
    end
    self.status = self:statusText()
end

function Murdle:save()
    local data = {
        tier = self.tier, case_number = self.case_number, solved_count = self.solved_count,
        wrong_count = self.wrong_count, record = self.record,
    }
    if self.puzzle then
        data.puzzle = Core.pack(self.puzzle)
        data.marks = self.marks:pack()
        data.struck = {}
        for k in pairs(self.struck) do data.struck[#data.struck + 1] = k end
        table.sort(data.struck)
        data.solved = self.solved
        data.wrong = self.wrong
        data.face = self.face
        data.page = self.page
    end
    Store.save(self.item_id, data)
end

function Murdle:caseName()
    return string.format(_("Case %d, %s"), self.case_number, TIER_NAMES[self.puzzle and self.puzzle.tier or self.tier])
end

function Murdle:statusText()
    if self.generating then return _("Deducing a new case\u{2026}") end
    local v = self.view
    if v == "menu" then
        return TIER_NAMES[self.tier]
    elseif v == "case" then
        local face = ({ clues = _("clues"), grid = _("grid"), info = _("cast") })[self.face]
        return self:caseName() .. (self.solved and _(", closed") or "") .. ": " .. face
    elseif v == "accuse" then
        return _("Name the murderer, the weapon and the place")
    elseif v == "verdict" then
        return self:caseName()
    elseif v == "settings" then
        return _("Applies to the next case")
    end
    return _("How to solve")
end

--- Footer, status line and body for the current view. `mode` is the e-ink refresh ("ui" by default, "full" for page turns).
function Murdle:applyView(mode)
    self.notice = nil
    self.status = self:statusText()
    self:rebuild()
    self:refresh(mode)
end

function Murdle:counts()
    local done = 0
    for _k in pairs(self.struck) do done = done + 1 end
    return done, #self.puzzle.clues
end

---------------------------------------------------------------------------------------------------
-- The new-case funnel: the only place a case is made

function Murdle:requestNewCase()
    if self.puzzle and not self.solved then
        self:ask(_("Drop this case?\n\nThe marks you have made will go with it."), _("Start a new one"),
            function() self:startGeneration() end, _("Keep it"))
        return
    end
    self:startGeneration()
end

function Murdle:startGeneration()
    self.view = "case"
    self.face = "clues"
    self.generating = true
    self:applyView()
    -- The "A new case" frame is on the screen before the work starts.
    self:later(0.15, function() self:generateCase() end)
end

--- A fresh seed: the injected one (tests) or the clock mixed through the generator's own multiplier.
function Murdle:nextSeed()
    if self.test_seed then
        local s = self.test_seed
        self.test_seed = nil
        return s
    end
    local mixed = (os.time() % 4294967296) * 2654435761 + math.floor(os.clock() * 1000000)
    return Core.Rng.mul32(math.floor(mixed % 4294967296), 2246822519) + 1
end

function Murdle:generateCase()
    local t0 = os.clock()
    local p = Core.newCase(self.tier, self:nextSeed())
    self.generate_secs = os.clock() - t0 -- CPU time, for the log and the tests
    self.generating = false
    if not p then
        self:message(_("Could not make a fair case. Please try again."))
        self.view = self.puzzle and "case" or "menu"
        self:applyView()
        return
    end
    self.puzzle = p
    self.marks = Core.Marks.new(p.shape)
    self.struck = {}
    self.solved = false
    self.wrong = 0
    self.picks = {}
    self.case_number = self.case_number + 1
    self.face = "clues"
    self.page, self.info_page = 1, 1
    self.view = "case"
    self:applyView("full")
end

function Murdle:openCase()
    if not self.puzzle then
        self:requestNewCase()
        return
    end
    self.view = "case"
    self:applyView()
end

function Murdle:goMenu()
    self.view = "menu"
    self:applyView()
end

function Murdle:setFace(face, mode)
    self.face = face
    self:applyView(mode)
end

---------------------------------------------------------------------------------------------------
-- Accusation

function Murdle:openAccuse()
    if not self.puzzle or self.solved then return end
    self.picks = {}
    self.view = "accuse"
    self:applyView()
end

function Murdle:accuseComplete()
    for c = 0, self.puzzle.shape.cats - 1 do
        if self.picks[c] == nil then return false end
    end
    return true
end

function Murdle:pick(cat, item)
    local was = self:accuseComplete()
    self.picks[cat] = item
    if was ~= self:accuseComplete() then
        self:rebuild()
        self:refresh()
    else
        self:refreshBody()
    end
end

function Murdle:submitAccusation()
    if not self:accuseComplete() then
        self:message(_("Pick one in each row first."))
        return
    end
    local right = Core.isRightAccusation(self.puzzle, self.picks)
    if right then
        self.solved = true
        self.solved_count = self.solved_count + 1
        self.record = (self.record * 4 + (self.wrong == 0 and 1 or 2)) % 4294967296
    else
        self.wrong = self.wrong + 1
        self.wrong_count = self.wrong_count + 1
    end
    self.right = right
    self.view = "verdict"
    self:applyView("full")
end

---------------------------------------------------------------------------------------------------
-- Metrics and small drawing helpers

local metric_cache = {}

-- Sizes for a body `w` pixels wide, measured once per width (measuring creates text widgets).
local function metrics(w)
    if metric_cache[w] then return metric_cache[w] end
    local k = w / 1072
    local function px(n) return Draw.px2size(n * k) end
    local f = {
        m = math.floor(36 * k), body = px(52), small = px(40), label = px(48), head = px(64), big = px(104),
        icon = math.floor(40 * k), pager = math.floor(110 * k),
    }
    local function lh(size, bold)
        local _w, h = Draw.textSize("Hg", { size = size, bold = bold })
        return h
    end
    f.body_h, f.small_h, f.label_h, f.head_h, f.big_h = lh(f.body), lh(f.small), lh(f.label, true), lh(f.head, true), lh(f.big, true)
    metric_cache[w] = f
    return f
end

local function button(bb, x, y, w, h, label, opts)
    opts = opts or {}
    local fg = opts.inverted and Draw.WHITE or Draw.BLACK
    Draw.box(bb, x, y, w, h, { fill = opts.inverted and Draw.BLACK or Draw.WHITE, border = Draw.S(opts.thin and 1 or 2), r = Draw.S(7) })
    Draw.text(bb, label, x + w / 2, y + h / 2, { size = opts.size, bold = opts.bold ~= false, align = "center", valign = "middle",
        color = opts.dim and Draw.GRAY or fg, maxw = w - 16 })
end

local function inRect(r, x, y) return x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h end

---------------------------------------------------------------------------------------------------
-- Paged flows: the clue list, the cast and the how-to are lists of blocks cut into pages by measured height.

function Murdle:flow(kind, w, h)
    local p = self.puzzle
    local key = table.concat({ kind, w, h, p and p.seed or 0, p and #p.clues or 0 }, ":")
    local cached = self._flow[key]
    if cached then return cached end
    local f = metrics(w)
    local m = f.m
    local blocks = {}
    local gap = 0
    local availH = h - f.pager - m
    if kind == "clues" then
        local box = math.floor(64 * w / 1072)
        local textW = w - 2 * m - box - 20
        for i = 1, #p.clues do
            local th = Draw.paraHeight(Text.clueLine(p, i), textW, { size = f.body })
            blocks[i] = { h = math.max(th, f.body_h) + 26, line = Text.clueLine(p, i), index = i }
        end
        cached = { box = box, textW = textW }
    elseif kind == "info" then
        local textW = w - 2 * m - 24
        local letters
        for cat = 0, p.shape.cats - 1 do
            letters = Text.axisLetters(p, cat)
            local lines, total = {}, f.label_h + 14
            for i = 0, p.shape.items - 1 do
                local detail
                if cat == 0 then
                    detail = Text.suspectAttributes(p, i)
                else
                    detail = Text.trait(p, cat, i)
                    if detail ~= "" then detail = _("with ") .. detail end
                end
                local line = letters[i] .. "   " .. Text.label(p, cat, i)
                if detail ~= "" then line = line .. "   (" .. detail .. ")" end
                local lhh = Draw.paraHeight(line, textW, { size = f.body })
                lines[#lines + 1] = { text = line, h = lhh + 8 }
                total = total + lhh + 8
            end
            blocks[#blocks + 1] = { h = total + 26, cat = cat, lines = lines }
        end
        cached = { textW = textW }
    else -- how to solve
        local textW = w - 2 * m
        for _i, b in ipairs(BEATS) do
            local th = Draw.paraHeight(b.body, textW, { size = f.body })
            blocks[#blocks + 1] = { h = f.head_h + 8 + th + 18, beat = b }
            if b.swatches then
                blocks[#blocks + 1] = { h = 2 * (math.floor(72 * w / 1072) + 10) + 10, swatches = true }
            end
        end
        cached = { textW = textW }
    end
    cached.blocks = blocks
    cached.pages = Art.paginate(blocks, availH, gap)
    cached.availH = availH
    -- Drop old measurements when the case changes.
    if self._flow_n and self._flow_n > 6 then self._flow = {} self._flow_n = 0 end
    self._flow_n = (self._flow_n or 0) + 1
    self._flow[key] = cached
    return cached
end

function Murdle:pageNumber(kind)
    if kind == "clues" then return self.page end
    if kind == "info" then return self.info_page end
    return self.howto_page
end

function Murdle:setPage(kind, n)
    if kind == "clues" then self.page = n elseif kind == "info" then self.info_page = n else self.howto_page = n end
end

-- Where the pager buttons sit (body-local), derived once for painting and tapping.
function Murdle:pagerRects(w, h)
    local f = metrics(w)
    local m = f.m
    local top = h - f.pager
    local bw = math.floor(230 * w / 1072)
    return {
        top = top,
        prev = { x = m, y = top + 12, w = bw, h = f.pager - 24 },
        next = { x = w - m - bw, y = top + 12, w = bw, h = f.pager - 24 },
        f = f,
    }
end

function Murdle:paintPager(bb, x, y, w, h, kind, pages, caption)
    local R = self:pagerRects(w, h)
    local n = math.min(math.max(self:pageNumber(kind), 1), #pages)
    Draw.rect(bb, x, y + R.top, w, Draw.S(1), Draw.GRAY)
    if #pages > 1 then
        button(bb, x + R.prev.x, y + R.prev.y, R.prev.w, R.prev.h, _("< Prev"), { size = R.f.label, dim = n <= 1 })
        button(bb, x + R.next.x, y + R.next.y, R.next.w, R.next.h, _("Next >"), { size = R.f.label, dim = n >= #pages })
        local cw = w - 2 * R.f.m - 2 * R.prev.w - 20
        Draw.text(bb, string.format("%d / %d", n, #pages), x + w / 2, y + R.top + R.f.pager * 0.3,
            { size = R.f.label, bold = true, align = "center", valign = "middle" })
        if caption then
            Draw.text(bb, caption, x + w / 2, y + R.top + R.f.pager * 0.72, { size = R.f.small, align = "center", valign = "middle", maxw = cw })
        end
    elseif caption then
        Draw.text(bb, caption, x + w / 2, y + R.top + R.f.pager / 2, { size = R.f.small, align = "center", valign = "middle" })
    end
end

-- Returns true when a pager button was tapped (and turns the page).
function Murdle:tapPager(lx, ly, w, h, kind, pages)
    if #pages <= 1 then return false end
    local R = self:pagerRects(w, h)
    local n = math.min(math.max(self:pageNumber(kind), 1), #pages)
    if inRect(R.prev, lx, ly) then
        if n > 1 then self:setPage(kind, n - 1) end
        return true
    elseif inRect(R.next, lx, ly) then
        if n < #pages then self:setPage(kind, n + 1) end
        return true
    end
    return false
end

---------------------------------------------------------------------------------------------------
-- Painting

function Murdle:paintBody(bb, x, y, w, h)
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    if self.generating then return self:paintGenerating(bb, x, y, w, h) end
    local v = self.view
    if v == "menu" then self:paintMenu(bb, x, y, w, h)
    elseif v == "case" then
        if self.face == "grid" then self:paintGrid(bb, x, y, w, h)
        elseif self.face == "info" then self:paintInfo(bb, x, y, w, h)
        else self:paintClues(bb, x, y, w, h) end
    elseif v == "accuse" then self:paintAccuse(bb, x, y, w, h)
    elseif v == "verdict" then self:paintVerdict(bb, x, y, w, h)
    elseif v == "settings" then self:paintSettings(bb, x, y, w, h)
    else self:paintHowTo(bb, x, y, w, h) end
end

function Murdle:paintGenerating(bb, x, y, w, h)
    local f = metrics(w)
    Draw.text(bb, _("A new case"), x + w / 2, y + h / 2 - f.big_h * 0.4, { size = f.big, bold = true, align = "center", valign = "middle" })
    Draw.text(bb, _("Working out the clues\u{2026}"), x + w / 2, y + h / 2 + f.big_h * 0.5, { size = f.body, align = "center", valign = "middle" })
end

-- The menu: headline, the case in one line, your own board in miniature, two facts, your record.
function Murdle:menuLayout(w, h)
    local f = metrics(w)
    local m = f.m
    local L = { f = f }
    local y = m
    L.headline_y = y
    y = y + f.big_h + 4
    L.state_y = y
    y = y + f.body_h + 20
    L.record_h = f.small_h * 2 + 30
    L.facts_h = self.puzzle and (f.body_h * 2 + 10) or 0
    L.board = { x = m, y = y, w = w - 2 * m, h = math.max(0, h - y - L.facts_h - L.record_h - m) }
    L.play = { x = 0, y = 0, w = w, h = L.board.y + L.board.h }
    return L
end

function Murdle:paintMenu(bb, x, y, w, h)
    local L = self:menuLayout(w, h)
    local f, m, p = L.f, L.f.m, self.puzzle
    local headline = not p and _("A new case") or (self.solved and _("Case closed") or _("The case"))
    Draw.text(bb, headline, x + m, y + L.headline_y, { size = f.big, bold = true })
    local state
    if not p then state = TIER_SHAPES[self.tier] .. " (" .. TIER_NAMES[self.tier] .. ")"
    elseif self.solved then state = self:caseName() .. _(", closed")
    else state = self:caseName() end
    Draw.text(bb, state, x + m, y + L.state_y, { size = f.body, maxw = w - 2 * m })

    if not p then
        local by = y + L.board.y
        local th = Draw.para(bb, _("Every suspect carried one weapon and was in one place, and one of them did it. Read the clues, fill in the grid, then name the murderer."),
            x + m, by + 10, w - 2 * m, { size = f.body })
        by = by + th + 50
        Draw.text(bb, _("Difficulty"), x + m, by, { size = f.label, bold = true })
        by = by + f.label_h + 8
        for t = 0, Core.TIER_COUNT - 1 do
            Draw.text(bb, TIER_NAMES[t] .. ": " .. TIER_SHAPES[t] .. (t == self.tier and "  \u{2713}" or ""), x + m, by,
                { size = f.small, bold = t == self.tier, maxw = w - 2 * m })
            by = by + f.small_h + 8
        end
    else
        -- A miniature of the real grid, marks and all.
        local B = L.board
        local groups, items = p.shape.cats - 1, p.shape.items
        local span = groups * items
        local cell = math.floor(math.min(B.w, B.h) / span)
        local size = cell * span
        local x0 = x + B.x + math.floor((B.w - size) / 2)
        local y0 = y + B.y + math.floor((B.h - size) / 2)
        local colCat, rowCat = self:stairs(p)
        for r = 0, groups - 1 do
            for c = 0, groups - 1 do
                if r + c < groups then
                    local bx, by = x0 + c * items * cell, y0 + r * items * cell
                    Draw.grid(bb, bx, by, items, items, cell, cell, 1, Draw.GRAY)
                    for ir = 0, items - 1 do
                        for ic = 0, items - 1 do
                            local mark = self.marks:shown(rowCat[r], ir, colCat[c], ic)
                            local cx, cy = bx + ic * cell, by + ir * cell
                            if mark == Core.NO then
                                Draw.line(bb, cx + cell * 0.3, cy + cell * 0.5, cx + cell * 0.7, cy + cell * 0.5, math.max(2, math.floor(cell / 10)), Draw.BLACK)
                            elseif mark == Core.YES then
                                Draw.disc(bb, cx + cell / 2, cy + cell / 2, cell * 0.28, Draw.BLACK)
                            end
                        end
                    end
                    Draw.frame(bb, bx, by, items * cell, items * cell, 3, Draw.BLACK)
                end
            end
        end
        local fy = y + B.y + B.h + 8
        local done, total = self:counts()
        Draw.text(bb, string.format(_("%d of %d clues ticked off"), done, total), x + w / 2, fy, { size = f.body, align = "center" })
        Draw.text(bb, string.format(_("%d of %d squares settled"), self.marks:decided(), self.marks:cells()), x + w / 2, fy + f.body_h + 4,
            { size = f.body, align = "center" })
    end

    -- Your record: counts, and a pip per recent case (filled: solved first time, ring: after a wrong accusation).
    local ry = y + h - L.record_h - 6
    Draw.rect(bb, x + m, ry, w - 2 * m, Draw.S(1), Draw.GRAY)
    Draw.text(bb, string.format(_("Solved %d   Wrong accusations %d"), self.solved_count, self.wrong_count), x + m, ry + 10, { size = f.small })
    local pips = math.min(self.solved_count, 16)
    local r = math.floor(f.small_h * 0.3)
    local px = x + m + r
    local py = ry + 10 + f.small_h + 10 + r
    for i = 0, pips - 1 do
        local outcome = math.floor(self.record / 4 ^ i) % 4
        if outcome == 1 then
            Draw.disc(bb, px, py, r, Draw.BLACK)
        else
            Draw.circle(bb, px, py, r, 3, Draw.BLACK)
        end
        px = px + r * 2 + 10
    end
    if pips == 0 then
        Draw.text(bb, _("Your solved cases will show here."), x + m, ry + 10 + f.small_h + 6, { size = f.small, color = Draw.GRAY })
    end
end

-- The staircase: suspects down the left of every row group, each other category once across and once down.
function Murdle:stairs(p)
    local groups = p.shape.cats - 1
    local colCat, rowCat = { [0] = 0 }, {}
    for i = 1, groups - 1 do colCat[i] = p.shape.cats - i end
    for i = 0, groups - 1 do rowCat[i] = i + 1 end
    return colCat, rowCat
end

-- Clues -----------------------------------------------------------------------------------------

function Murdle:paintClues(bb, x, y, w, h)
    local F = self:flow("clues", w, h)
    local f = metrics(w)
    local m = f.m
    local n = math.min(math.max(self.page, 1), #F.pages)
    local page = F.pages[n]
    for i = page.first, page.last do
        local b = F.blocks[i]
        local by = y + m + page.y[i]
        local done = self.struck[i] == true
        local boxH = f.body_h + 6
        local bx = x + m
        if done then
            Draw.box(bb, bx, by + 4, F.box, boxH, { fill = Draw.BLACK, r = Draw.S(5) })
        else
            Draw.box(bb, bx, by + 4, F.box, boxH, { fill = Draw.WHITE, border = Draw.S(2), r = Draw.S(5) })
        end
        Draw.text(bb, tostring(i), bx + F.box / 2, by + 4 + boxH / 2, { size = f.small, bold = true, align = "center", valign = "middle",
            color = done and Draw.WHITE or Draw.BLACK })
        Draw.para(bb, b.line, bx + F.box + 20, by + 4, F.textW, { size = f.body })
        if i < page.last then
            Draw.rect(bb, bx, by + b.h - 8, w - 2 * m, 1, Draw.LIGHT)
        end
    end
    local done = self:counts()
    local caption = #F.pages > 1 and string.format(_("%d of %d ticked off"), done, #self.puzzle.clues)
        or string.format(_("%d of %d ticked off. Tap a clue to tick it."), done, #self.puzzle.clues)
    self:paintPager(bb, x, y, w, h, "clues", F.pages, caption)
end

-- Cast ------------------------------------------------------------------------------------------

function Murdle:paintInfo(bb, x, y, w, h)
    local F = self:flow("info", w, h)
    local f = metrics(w)
    local m = f.m
    local n = math.min(math.max(self.info_page, 1), #F.pages)
    local page = F.pages[n]
    for i = page.first, page.last do
        local b = F.blocks[i]
        local by = y + m + page.y[i]
        Art.categoryIcon(bb, b.cat, x + m + f.icon / 2, by + f.label_h / 2, f.icon)
        Draw.text(bb, Text.categoryName(b.cat), x + m + f.icon + 16, by, { size = f.label, bold = true })
        local ly = by + f.label_h + 14
        for _j, line in ipairs(b.lines) do
            Draw.para(bb, line.text, x + m + 24, ly, F.textW, { size = f.body })
            ly = ly + line.h
        end
        if i < page.last then
            Draw.rect(bb, x + m, by + b.h - 10, w - 2 * m, Draw.S(1), Draw.GRAY)
        end
    end
    local caption
    if #F.pages == 1 then caption = _("Each letter is one name on the grid.") end
    self:paintPager(bb, x, y, w, h, "info", F.pages, caption)
end

-- Grid ------------------------------------------------------------------------------------------

function Murdle:gridLayout(w, h)
    local p = self.puzzle
    local f = metrics(w)
    local m = math.floor(f.m * 0.45)
    local groups, items = p.shape.cats - 1, p.shape.items
    local span = groups * items
    local mark = f.icon
    local letterW, letterH = Draw.textSize("W", { size = f.label, bold = true })
    local gutter = mark + 6 + letterW + 10
    local headerH = mark + letterH + 10
    local noticeH = f.small_h + 16
    local legendRow = math.max(mark + 10, f.small_h + 16)
    local legendH = legendRow * p.shape.cats
    local availH = h - m - headerH - noticeH - legendH - m
    local cell = math.floor(math.min((w - gutter - 2 * m) / span, availH / span))
    cell = math.max(24, math.min(cell, math.floor(150 * w / 1072)))
    local gridW = gutter + span * cell
    local colCat, rowCat = self:stairs(p)
    return {
        f = f, m = m, groups = groups, items = items, span = span, cell = cell, mark = mark, gutter = gutter,
        letterW = letterW, letterH = letterH, headerH = headerH, noticeH = noticeH, legendRow = legendRow,
        originX = math.floor((w - gridW) / 2) + gutter, originY = m + headerH, colCat = colCat, rowCat = rowCat,
    }
end

--- The cell under body-local (lx, ly), or nil: { catA, itemA, catB, itemB } (A is the row axis, B the column axis).
function Murdle:cellAt(L, lx, ly)
    if lx < L.originX or ly < L.originY then return nil end
    local col = math.floor((lx - L.originX) / L.cell)
    local row = math.floor((ly - L.originY) / L.cell)
    if col < 0 or col >= L.span or row < 0 or row >= L.span then return nil end
    local gc, gr = math.floor(col / L.items), math.floor(row / L.items)
    if gr + gc >= L.groups then return nil end -- the empty corner of the staircase
    return L.rowCat[gr], row % L.items, L.colCat[gc], col % L.items
end

--- Body-local centre of the cell (catA, itemA) x (catB, itemB), for tests and the cursor.
function Murdle:cellCenter(L, catA, itemA, catB, itemB)
    for gr = 0, L.groups - 1 do
        for gc = 0, L.groups - 1 do
            if gr + gc < L.groups and L.rowCat[gr] == catA and L.colCat[gc] == catB then
                return L.originX + (gc * L.items + itemB + 0.5) * L.cell, L.originY + (gr * L.items + itemA + 0.5) * L.cell
            end
        end
    end
    return nil
end

function Murdle:paintGrid(bb, x, y, w, h)
    local p = self.puzzle
    local L = self:gridLayout(w, h)
    local f, cell, items = L.f, L.cell, L.items
    local ox, oy = x + L.originX, y + L.originY

    -- Axis labels: an icon over each column group and beside each row group, then the item letters.
    for c = 0, L.groups - 1 do
        local cat = L.colCat[c]
        local letters = Text.axisLetters(p, cat)
        local gx = ox + c * items * cell
        Art.categoryIcon(bb, cat, gx + items * cell / 2, y + L.m + L.mark / 2, L.mark)
        for i = 0, items - 1 do
            Draw.text(bb, letters[i], gx + (i + 0.5) * cell, oy - 4, { size = f.label, bold = true, align = "center", valign = "bottom" })
        end
    end
    for r = 0, L.groups - 1 do
        local cat = L.rowCat[r]
        local letters = Text.axisLetters(p, cat)
        local gy = oy + r * items * cell
        Art.categoryIcon(bb, cat, ox - L.gutter + L.mark / 2 + 2, gy + items * cell / 2, L.mark)
        for i = 0, items - 1 do
            Draw.text(bb, letters[i], ox - 8, gy + (i + 0.5) * cell, { size = f.label, bold = true, align = "right", valign = "middle" })
        end
    end

    -- The squares, hairlines inside a block and a heavy rule around it.
    for r = 0, L.groups - 1 do
        for c = 0, L.groups - 1 do
            if r + c < L.groups then
                local bx, by = ox + c * items * cell, oy + r * items * cell
                Draw.grid(bb, bx, by, items, items, cell, cell, 1, Draw.GRAY)
                for ir = 0, items - 1 do
                    for ic = 0, items - 1 do
                        local ca, cb = L.rowCat[r], L.colCat[c]
                        local mark = self.marks:shown(ca, ir, cb, ic)
                        local cx, cy = bx + ic * cell, by + ir * cell
                        if mark == Core.NO then
                            Art.cross(bb, cx, cy, cell, self.marks:derived(ca, ir, cb, ic))
                        elseif mark == Core.YES then
                            Art.dot(bb, cx, cy, cell)
                        end
                    end
                end
                Draw.frame(bb, bx, by, items * cell, items * cell, 3, Draw.BLACK)
            end
        end
    end

    -- The refusal band, reserved whether it says anything or not so the grid never moves.
    local ny = oy + L.span * cell + 6
    if self.notice then
        Draw.text(bb, self.notice, x + w / 2, ny, { size = f.small, bold = true, align = "center" })
    else
        Draw.text(bb, string.format(_("%d of %d squares settled. Tap: X, dot, blank."), self.marks:decided(), self.marks:cells()),
            x + w / 2, ny, { size = f.small, align = "center", color = Draw.DARK })
    end

    -- The key: which letter is which.
    local ly = ny + L.noticeH
    local textX = x + L.m + L.mark + 14
    local widest = 0
    for cat = 0, p.shape.cats - 1 do
        local letters = Text.axisLetters(p, cat)
        for i = 0, items - 1 do
            local tw = Draw.textSize(letters[i] .. "=" .. Text.label(p, cat, i), { size = f.small })
            if tw > widest then widest = tw end
        end
    end
    local colW = math.min(widest + 22, math.floor((x + w - L.m - textX) / items))
    for cat = 0, p.shape.cats - 1 do
        local letters = Text.axisLetters(p, cat)
        Art.categoryIcon(bb, cat, x + L.m + L.mark / 2, ly + L.legendRow / 2, L.mark)
        for i = 0, items - 1 do
            Draw.text(bb, letters[i] .. "=" .. Text.label(p, cat, i), textX + i * colW, ly + L.legendRow / 2,
                { size = f.small, valign = "middle", maxw = colW })
        end
        ly = ly + L.legendRow
    end
end

-- Accusation ------------------------------------------------------------------------------------

function Murdle:accuseLayout(w, h)
    local f = metrics(w)
    local m = f.m
    local p = self.puzzle
    local items = p.shape.items
    local gap = 14
    local bw = math.floor((w - 2 * m - (items - 1) * gap) / items)
    local bh = math.floor(104 * w / 1072)
    local rows, y = {}, m
    for cat = 0, p.shape.cats - 1 do
        local row = { cat = cat, label_y = y, buttons = {} }
        y = y + f.label_h + 10
        for i = 0, items - 1 do
            row.buttons[i] = { x = m + i * (bw + gap), y = y, w = bw, h = bh }
        end
        y = y + bh + 30
        rows[#rows + 1] = row
    end
    return { f = f, rows = rows }
end

function Murdle:paintAccuse(bb, x, y, w, h)
    local p = self.puzzle
    local L = self:accuseLayout(w, h)
    for _r, row in ipairs(L.rows) do
        Art.categoryIcon(bb, row.cat, x + L.f.m + L.f.icon / 2, y + row.label_y + L.f.label_h / 2, L.f.icon)
        Draw.text(bb, Text.categoryName(row.cat), x + L.f.m + L.f.icon + 16, y + row.label_y, { size = L.f.label, bold = true })
        for i = 0, p.shape.items - 1 do
            local b = row.buttons[i]
            button(bb, x + b.x, y + b.y, b.w, b.h, Text.label(p, row.cat, i), { size = L.f.label, inverted = self.picks[row.cat] == i })
        end
    end
    -- What you are about to say, once every row has a pick.
    local last = L.rows[#L.rows]
    local top = y + last.buttons[0].y + last.buttons[0].h + 36
    if self:accuseComplete() then
        Draw.para(bb, Text.accusationLine(p, self.picks), x + L.f.m, top, w - 2 * L.f.m, { size = L.f.head, bold = true })
    else
        Draw.para(bb, _("Pick one in each row. Check your grid first: a wrong accusation lets them walk free (you can try again)."),
            x + L.f.m, top, w - 2 * L.f.m, { size = L.f.small, color = Draw.DARK })
    end
end

-- Verdict ---------------------------------------------------------------------------------------

function Murdle:paintVerdict(bb, x, y, w, h)
    local p = self.puzzle
    local f = metrics(w)
    local m = f.m
    local right = self.right
    Draw.text(bb, right and _("Case closed") or _("They walk free"), x + w / 2, y + m, { size = f.big, bold = true, align = "center" })
    local picks = {}
    for c = 0, p.shape.cats - 1 do picks[c] = right and p.assign[c][p.murderRow] or self.picks[c] end
    local ay = y + m + f.big_h + 30
    local th = Draw.para(bb, Text.accusationLine(p, picks), x + m, ay, w - 2 * m, { size = f.head, bold = true })
    local note
    if right then
        if self.wrong == 0 then note = _("Solved, first time of asking.")
        elseif self.wrong == 1 then note = _("Solved, after 1 wrong accusation.")
        else note = string.format(_("Solved, after %d wrong accusations."), self.wrong) end
    else
        note = _("The evidence does not support it.")
    end
    Draw.text(bb, note, x + m, ay + th + 30, { size = f.body })
    local extra
    if right then
        extra = string.format(_("Cases solved so far: %d"), self.solved_count)
    else
        extra = self.wrong == 1 and _("Wrong accusations on this case: 1") or string.format(_("Wrong accusations on this case: %d"), self.wrong)
    end
    Draw.text(bb, extra, x + m, ay + th + 30 + f.body_h + 10, { size = f.small, color = Draw.DARK })
end

-- Difficulty ------------------------------------------------------------------------------------

function Murdle:settingsLayout(w, h)
    local f = metrics(w)
    local m = f.m
    local rows = {}
    local rowH = math.floor(170 * w / 1072)
    for t = 0, Core.TIER_COUNT - 1 do
        rows[t] = { x = m, y = m + t * (rowH + 18), w = w - 2 * m, h = rowH }
    end
    return { f = f, rows = rows, note_y = m + Core.TIER_COUNT * (rowH + 18) + 10 }
end

function Murdle:paintSettings(bb, x, y, w, h)
    local L = self:settingsLayout(w, h)
    local f = L.f
    for t = 0, Core.TIER_COUNT - 1 do
        local r = L.rows[t]
        local current = t == self.tier
        Draw.box(bb, x + r.x, y + r.y, r.w, r.h, { fill = current and Draw.BLACK or Draw.WHITE, border = Draw.S(2), r = Draw.S(7) })
        local fg = current and Draw.WHITE or Draw.BLACK
        Draw.text(bb, TIER_NAMES[t], x + r.x + 28, y + r.y + 18, { size = f.head, bold = true, color = fg })
        Draw.text(bb, TIER_SHAPES[t] .. ". " .. TIER_CLUES[t] .. ".", x + r.x + 28, y + r.y + 18 + f.head_h + 6,
            { size = f.small, color = fg, maxw = r.w - 56 })
    end
    local note = (self.puzzle and not self.solved) and _("The case you have open keeps the size it was made at. This applies to the next one.")
        or _("Applies to the next case.")
    Draw.para(bb, note, x + f.m, y + L.note_y, w - 2 * f.m, { size = f.body })
end

-- How to solve ----------------------------------------------------------------------------------

function Murdle:paintHowTo(bb, x, y, w, h)
    local F = self:flow("howto", w, h)
    local f = metrics(w)
    local m = f.m
    local n = math.min(math.max(self.howto_page, 1), #F.pages)
    local page = F.pages[n]
    for i = page.first, page.last do
        local b = F.blocks[i]
        local by = y + m + page.y[i]
        if b.beat then
            Draw.text(bb, b.beat.title, x + m, by, { size = f.head, bold = true })
            Draw.para(bb, b.beat.body, x + m, by + f.head_h + 8, F.textW, { size = f.body })
        elseif b.swatches then
            -- The four states of a square, drawn with the marks the grid uses. Two by two.
            local demo = math.floor(72 * w / 1072)
            local names = { _("Not sure"), _("It was them"), _("You ruled it out"), _("Grid ruled it out") }
            local colW = math.floor((w - 2 * m) / 2)
            for k = 0, 3 do
                local sx = x + m + (k % 2) * colW
                local sy = by + math.floor(k / 2) * (demo + 10)
                Draw.frame(bb, sx, sy, demo, demo, 2, Draw.BLACK)
                if k == 1 then Art.dot(bb, sx, sy, demo)
                elseif k == 2 then Art.cross(bb, sx, sy, demo, false)
                elseif k == 3 then Art.cross(bb, sx, sy, demo, true) end
                Draw.text(bb, names[k + 1], sx + demo + 18, sy + demo / 2, { size = f.small, valign = "middle", maxw = colW - demo - 28 })
            end
        end
    end
    self:paintPager(bb, x, y, w, h, "howto", F.pages, nil)
end

---------------------------------------------------------------------------------------------------
-- Input

function Murdle:onBodyTap(lx, ly, w, h)
    if self.setup_error or self.generating then return false end
    local v = self.view
    if v == "menu" then
        if inRect(self:menuLayout(w, h).play, lx, ly) then self:openCase() end
        return false
    elseif v == "case" then
        if self.face == "grid" then return self:tapGrid(lx, ly, w, h) end
        local kind = self.face
        local F = self:flow(kind, w, h)
        if self:tapPager(lx, ly, w, h, kind, F.pages) then return true end
        if kind == "clues" then
            local n = math.min(math.max(self.page, 1), #F.pages)
            local page = F.pages[n]
            local m = metrics(w).m
            for i = page.first, page.last do
                local top = m + page.y[i]
                if ly >= top and ly < top + F.blocks[i].h then
                    if self.struck[i] then self.struck[i] = nil else self.struck[i] = true end
                    return true
                end
            end
        end
        return false
    elseif v == "accuse" then
        local L = self:accuseLayout(w, h)
        for _r, row in ipairs(L.rows) do
            for i = 0, self.puzzle.shape.items - 1 do
                if inRect(row.buttons[i], lx, ly) then
                    self:pick(row.cat, i)
                    return false
                end
            end
        end
        return false
    elseif v == "settings" then
        local L = self:settingsLayout(w, h)
        for t = 0, Core.TIER_COUNT - 1 do
            if inRect(L.rows[t], lx, ly) then
                if t ~= self.tier then self.tier = t end
                self.status = self:statusText()
                return true
            end
        end
        return false
    elseif v == "howto" then
        return self:tapPager(lx, ly, w, h, "howto", self:flow("howto", w, h).pages)
    end
    return false
end

function Murdle:tapGrid(lx, ly, w, h)
    if self.solved then
        self.notice = _("This case is closed.")
        return true
    end
    local L = self:gridLayout(w, h)
    local ca, ia, cb, ib = self:cellAt(L, lx, ly)
    if not ca then
        if self.notice then
            self.notice = nil
            return true
        end
        return false
    end
    local r = self.marks:tap(ca, ia, cb, ib)
    self.notice = (not r.changed and r.blocked) and Text.BLOCKED_NOTICE or nil
    return true
end

-- Page buttons: turn clue, cast and how-to pages; on the grid they move between faces.
function Murdle:stepPage(dir)
    local v = self.view
    if v == "case" then
        if self.face == "grid" then
            self:setFace(dir > 0 and "info" or "clues")
            return false
        end
        local F = self:flow(self.face, self.body_dimen.w, self.body_dimen.h)
        local n = self:pageNumber(self.face) + dir
        if n >= 1 and n <= #F.pages then
            self:setPage(self.face, n)
            return true
        end
        -- Past the last page of one face is the next face; before the first, the previous one.
        if self.face == "clues" then
            if dir > 0 then self:setFace("grid") end
        else
            if dir > 0 then self:setFace("clues") else self:setFace("grid") end
        end
        return false
    elseif v == "howto" then
        local F = self:flow("howto", self.body_dimen.w, self.body_dimen.h)
        local n = self.howto_page + dir
        if n >= 1 and n <= #F.pages then
            self.howto_page = n
            return true
        end
    end
    return false
end

function Murdle:onKeyNext() return self:stepPage(1) end
function Murdle:onKeyPrev() return self:stepPage(-1) end

-- Back is uniform: from the menu it leaves, from anywhere else it goes to the parent view.
function Murdle:onShelfClose()
    local v = self.view
    if self.generating then
        return true
    elseif v == "menu" then
        self:close()
    elseif v == "accuse" then
        self.view = "case"
        self:applyView()
    elseif v == "case" or v == "verdict" or v == "settings" or v == "howto" then
        self:goMenu()
    end
    return true
end

---------------------------------------------------------------------------------------------------
-- Footer and menu

function Murdle:getButtons()
    if self.generating then return nil end
    local v = self.view
    if v == "menu" then
        return {
            { text = self.puzzle and _("Continue") or _("Open a case"), callback = function() self:openCase() end },
            { text = _("New case"), callback = function() self:requestNewCase() end },
            { text = _("Difficulty"), callback = function() self.view = "settings"; self:applyView() end },
            { text = _("How to solve"), callback = function() self.view = "howto"; self.howto_page = 1; self:applyView() end },
        }
    elseif v == "case" then
        local function face(name, label)
            return { text = label, enabled = self.face ~= name, callback = function() self:setFace(name) end }
        end
        return {
            face("clues", _("Clues")),
            face("grid", _("Grid")),
            face("info", _("Cast")),
            { text = self.solved and _("Solved") or _("Accuse"), enabled = not self.solved, callback = function() self:openAccuse() end },
            { text = _("Menu"), callback = function() self:goMenu() end },
        }
    elseif v == "accuse" then
        return {
            { text = _("Back to the case"), callback = function() self.view = "case"; self:applyView() end },
            { text = _("That is my accusation"), enabled = self:accuseComplete(), callback = function() self:submitAccusation() end },
        }
    elseif v == "verdict" then
        return {
            { text = _("Done"), callback = function() self:goMenu() end },
            self.right and { text = _("Another case"), callback = function() self:requestNewCase() end }
                or { text = _("Keep looking"), callback = function() self.view = "case"; self:applyView() end },
        }
    end
    return { { text = _("Back"), callback = function() self:goMenu() end } }
end

function Murdle:getMenuItems()
    local items = {
        { text = _("New case"), callback = function() self:requestNewCase() end },
        { text = _("Back to the Murdle menu"), callback = function() self:goMenu() end },
    }
    for t = 0, Core.TIER_COUNT - 1 do
        table.insert(items, {
            text = _("Difficulty: ") .. TIER_NAMES[t] .. (self.tier == t and "  \u{2713}" or ""),
            callback = function()
                self.tier = t
                self.status = self:statusText()
                self:rebuild()
                self:refresh()
            end,
        })
    end
    table.insert(items, { text = _("Reset record"), callback = function()
        self.solved_count, self.wrong_count, self.record = 0, 0, 0
        self:refreshBody()
    end })
    return items
end

return Murdle
