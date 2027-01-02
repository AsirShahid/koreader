--[[--
The question page of School. Tap a choice to pick it, hold one to cross it out, then Check; the explanation follows on
the next pages. The page buttons and a swipe go on: through the question, the explanation, then to the next question.
Every answer is kept the moment it is checked. Except in a set that is tried again (set.again): its answers are this
sitting's only, and the saved ones, here and on the site, stay as they are.
]]

local C = require("shelf/items/school/compose")
local Data = require("shelf/items/school/data")
local Draw = require("shelf/lib/draw")
local Flow = require("shelf/items/school/flow")
local _ = require("gettext")
local T = require("ffi/util").template
local S = Draw.S

local Quiz = {}
Quiz.__index = Quiz

--- opts = { pack, ids, set, name, at }
function Quiz.new(app, opts)
    local q = setmetatable({ app = app, pack = opts.pack, id = opts.pack.id, ids = opts.ids, set = opts.set, name = opts.name, i = 1, page = 1 }, Quiz)
    if opts.set.again then q.own = { answers = {}, crossed = {}, flags = Data.state(q.id).flags } end
    q:go(opts.at or Data.firstOpen(opts.pack, q:state(), opts.ids))
    return q
end

function Quiz:state() return self.own or Data.state(self.id) end
function Quiz:done() return Data.isDone(self.q, self:state()) end

function Quiz:free()
    for _i, k in ipairs({ "qf", "ef" }) do
        if self[k] then self[k]:free() end
        self[k] = nil
    end
    self.w = nil
end

function Quiz:go(i)
    self:free()
    self.i, self.page = i, 1
    self.q = self.pack.byId[self.ids[i]]
    local s = self:state()
    self.pick = nil
    if self.q.rows then
        self.pick = {}
        for _i, r in ipairs(self.q.rows) do self.pick[r.id] = s.answers[r.id] and s.answers[r.id].a or nil end
    elseif s.answers[self.q.id] then
        self.pick = s.answers[self.q.id].a
    end
    if not self.own then s.place.last = { set = self.set, id = self.q.id, name = self.name } end
end

function Quiz:title() return T(_("Question %1 of %2"), self.i, #self.ids) end

function Quiz:sub()
    local t = { self.own and _("Again") or nil }
    t[#t + 1] = self.q.title
    for _i, n in ipairs(self.q.sec or {}) do
        if _i <= 3 then t[#t + 1] = "\u{00A7}" .. n end
    end
    return table.concat(t, " \u{00B7} ")
end

-- Layout ----------------------------------------------------------------------------------------------------

function Quiz:pad() return S(14) end

local function cellHeight() return S(34) end

--- The rows of a table question, by hand: a label and under it a button for each column. Returns the pages:
-- { { y0 = where they start, { row, y, h, label_h, cells = { { letter, x, y, w, h } } }, ... }, ... }.
function Quiz:gridPages(w, h, top)
    local q, size = self.q, self.app.size - 2
    local pages, page, y = {}, { y0 = top }, top
    local labels, widest = {}, 0
    for i, c in ipairs(q.choices) do
        labels[i] = q.legend and c.l or (q.labels and q.labels[i]) or C.strip(c.h)
        widest = math.max(widest, (Draw.textSize(labels[i], { size = size - 2 })))
    end
    local gap = S(6)
    local per = math.max(1, math.min(#labels, math.floor((w + gap) / (widest + S(16) + gap))))
    per = math.ceil(#labels / math.ceil(#labels / per)) -- four that do not fit in a line are two and two, not three and one
    local cw = math.floor((w - gap * (per - 1)) / per)
    for _i, r in ipairs(q.rows) do
        local lh = Draw.paraHeight(C.strip(r.h), w, { size = size })
        local lines = math.ceil(#labels / per)
        local rh = lh + S(3) + lines * cellHeight() + (lines - 1) * gap + S(12)
        if y + rh > h and #page > 0 then
            pages[#pages + 1] = page
            page, y = { y0 = 0 }, 0
        end
        local row = { row = r, y = y, label_h = lh, cells = {} }
        for j, text in ipairs(labels) do
            row.cells[j] = { letter = q.choices[j].l, text = text, x = ((j - 1) % per) * (cw + gap),
                y = y + lh + S(3) + math.floor((j - 1) / per) * (cellHeight() + gap), w = cw, h = cellHeight() }
        end
        page[#page + 1] = row
        y = y + rh
    end
    pages[#pages + 1] = page
    return pages
end

function Quiz:layout(w, h)
    if self.w == w and self.h == h and self.size == self.app.size then return end
    self:free()
    self.w, self.h, self.size = w, h, self.app.size
    local pw, ph = w - 2 * self:pad(), h - S(22) -- the strip at the bottom says which page this is
    local px = S(self.app.size)
    local opts = { size = px, files = self.pack.files, dir = Data.filesDir(), tall = 0.55,
        css = string.format(".c { margin: 0 0 %dpx 0; padding: %dpx %dpx %dpx %dpx; } .gap { margin-top: %dpx; }",
            S(7), S(5), S(24), S(5), S(36), S(4)) }
    self.pw, self.ph = pw, ph
    self.qf = Flow.new(C.question(self.q), pw, ph, opts)
    self.grid = nil
    if self.q.rows then
        local top = self.qf:bottom(self.qf.pages) + S(8)
        self.grid = self:gridPages(pw, ph, top > ph * 0.7 and ph or top)
        if #self.grid[1] == 0 then table.remove(self.grid, 1) end
        -- The first rows stand under the question when they fit there.
        self.shared = self.grid[1].y0 > 0
    end
end

function Quiz:qpages()
    if not self.grid then return self.qf.pages end
    return self.qf.pages + #self.grid - (self.shared and 1 or 0)
end

function Quiz:explanation()
    if not self.ef then
        local given = self.pick
        self.ef = Flow.new(C.explanation(self.pack, self.q, given), self.pw, self.ph, { size = S(self.app.size), files = self.pack.files,
            dir = Data.filesDir(), css = string.format(".rule { border-top: 1px solid #777; margin: %dpx 0 %dpx 0; }", S(6), S(6)) })
    end
    return self.ef
end

function Quiz:pages() return self:qpages() + (self:done() and self:explanation().pages or 0) end

-- Painting --------------------------------------------------------------------------------------------------

function Quiz:paintChoice(bb, x, y, l)
    local letter = l.uri:sub(3)
    local s, done = self:state(), self:done()
    local picked, key = self.pick == letter, done and self.q.key == letter
    local out = not done and (s.crossed[self.q.id] or ""):find(letter, 1, true) ~= nil
    local top, bottom = y + l.y0 - S(4), y + l.y1 + S(4)
    local first = l.lines[1]
    local r = S(11)
    local cx, cy = x + S(16), y + (first.y0 + first.y1) / 2
    local good, bad = Draw.ink("green", Draw.BLACK, 0x50), Draw.ink("red", Draw.BLACK, 0x50)
    if picked or key then
        Draw.frame(bb, x, top, self.pw, bottom - top, S(2), key and good or done and bad or Draw.BLACK, S(7))
    end
    local solid = key or (picked and not done)
    if solid then Draw.disc(bb, cx, cy, r, key and good or Draw.BLACK)
    else Draw.circle(bb, cx, cy, r, S(1.5), (picked and done) and bad or Draw.DARK) end
    Draw.text(bb, letter, cx, cy, { size = 13, bold = true, align = "center", valign = "middle", color = solid and Draw.WHITE or Draw.BLACK })
    if done and (picked or key) then
        Draw.text(bb, key and "\u{2713}" or "\u{2717}", x + self.pw - S(6), cy, { size = 17, bold = true, align = "right", valign = "middle", color = key and good or bad })
    end
    if out then
        Draw.dim(bb, x + S(36), top, self.pw - S(36), bottom - top, 0.45)
        for _i, ln in ipairs(l.lines) do
            local my = y + (ln.y0 + ln.y1) / 2
            Draw.line(bb, x + ln.x0, my, x + ln.x1, my, S(1.5), Draw.BLACK)
        end
        Draw.line(bb, cx - r, cy, cx + r, cy, S(1.5), Draw.BLACK)
    end
end

function Quiz:paintGrid(bb, x, y, page)
    local done = self:done()
    local good, bad = Draw.ink("green", Draw.BLACK, 0x50), Draw.ink("red", Draw.DARK, 0x50)
    for _i, row in ipairs(page) do
        Draw.para(bb, C.strip(row.row.h), x, y + row.y, self.pw, { size = self.app.size - 2, bold = false })
        for _j, c in ipairs(row.cells) do
            local on = (self.pick[row.row.id] or ""):find(c.letter, 1, true) ~= nil
            local key = done and row.row.key:find(c.letter, 1, true) ~= nil
            local fill = (key and good) or (on and not done and Draw.BLACK) or Draw.WHITE
            Draw.box(bb, x + c.x, y + c.y, c.w, c.h, { fill = fill, border = (on or key) and S(2) or S(1),
                border_color = key and good or (on and done) and bad or Draw.DARK, r = S(6) })
            local text = c.text .. (done and on and not key and "  \u{2717}" or "")
            Draw.text(bb, text, x + c.x + c.w / 2, y + c.y + c.h / 2, { size = self.app.size - 4, bold = on or key, align = "center",
                valign = "middle", maxw = c.w - S(4), color = (key or (on and not done)) and Draw.WHITE or Draw.BLACK })
        end
    end
end

function Quiz:paint(bb, x, y, w, h)
    self:layout(w, h)
    local px, py = x + self:pad(), y + S(4)
    local n, qn = self:pages(), self:qpages()
    self.page = math.max(1, math.min(self.page, n))
    if self.page <= qn then
        if self.page <= self.qf.pages then
            self.qf:paint(bb, px, py, self.page)
            for _i, l in ipairs(self.qf:links(self.page)) do
                if l.uri:sub(1, 2) == "c:" then self:paintChoice(bb, px, py, l) end
            end
        end
        local g = self:gridOn(self.page)
        if g then self:paintGrid(bb, px, py, g) end
    else
        self:explanation():paint(bb, px, py, self.page - qn)
    end
    self.app:paintStrip(bb, x, y + h - S(20), w, self.page, n, self:done() and qn or nil)
end

--- The rows on a page of the question, if it has any.
function Quiz:gridOn(page)
    if not self.grid then return nil end
    return self.grid[page - self.qf.pages + (self.shared and 1 or 0)]
end

-- Input -----------------------------------------------------------------------------------------------------

--- The choice at a height of the page: the nearest one, so there is no dead strip between two.
function Quiz:choiceAt(_px, py)
    if self.page > self.qf.pages then return nil end
    local best, far = nil, S(14)
    for _i, l in ipairs(self.qf:links(self.page)) do
        local d = math.max(l.y0 - py, py - l.y1, 0)
        if l.uri:sub(1, 2) == "c:" and d < far then best, far = l.uri:sub(3), d end
    end
    return best
end

function Quiz:tapGrid(px, py)
    local g = self:gridOn(self.page)
    for _i, row in ipairs(g or {}) do
        for _j, c in ipairs(row.cells) do
            if px >= c.x and px < c.x + c.w and py >= c.y - S(3) and py < c.y + c.h + S(3) then
                local id, was = row.row.id, self.pick[row.row.id] or ""
                if self.q.mode == "multi" then
                    local t = {}
                    for _k, ch in ipairs(self.q.choices) do
                        local on = was:find(ch.l, 1, true) ~= nil
                        if ch.l == c.letter then on = not on end
                        if on then t[#t + 1] = ch.l end
                    end
                    self.pick[id] = #t > 0 and table.concat(t) or nil
                else
                    if self.q.mode == "order" then -- a place belongs to one row
                        for k, v in pairs(self.pick) do if v == c.letter then self.pick[k] = nil end end
                    end
                    self.pick[id] = was ~= c.letter and c.letter or nil
                end
                return true
            end
        end
    end
end

function Quiz:tap(lx, ly, w, h)
    if not self.w then return end
    if ly >= h - S(26) then return self:turn(lx >= w / 2 and 1 or -1) end
    local px, py = lx - self:pad(), ly - S(4)
    local qn = self:qpages()
    if self.page <= qn then
        if self.page <= self.qf.pages then
            local img = self.qf:linkAt(self.page, px, py)
            if img and img.uri:sub(1, 4) == "img:" then return self.app:showPicture(img.uri:sub(5)) end
        end
        if self:done() then return end
        local ready = self:ready()
        local letter = not self.q.rows and self:choiceAt(px, py)
        if letter then
            self.pick = self.pick ~= letter and letter or nil
            -- Picking a crossed-out choice brings it back, as on the site.
            if self.pick and (self:state().crossed[self.q.id] or ""):find(letter, 1, true) then self:cross(letter) end
        elseif not self:tapGrid(px, py) then
            return
        end
        if ready ~= self:ready() then return self.app:relayout() end
        return true
    end
    local l = self:explanation():linkAt(self.page - qn, px, py, S(6))
    if l and l.uri:sub(1, 4) == "img:" then return self.app:showPicture(l.uri:sub(5)) end
    if l and l.uri:sub(1, 2) == "s:" then return self.app:openGuide(self.pack, tonumber(l.uri:sub(3))) end
    return self:turn(lx < w * 0.3 and -1 or 1)
end

--- Crosses a choice out, or brings it back.
function Quiz:cross(letter)
    if self.own then self.own.crossed[self.q.id] = Data.toggled(self.q, self.own.crossed[self.q.id], letter)
    else Data.cross(self.id, self.q, letter) end
end

function Quiz:hold(lx, ly)
    if not self.w then return end
    local px, py = lx - self:pad(), ly - S(4)
    local qn = self:qpages()
    if self.page <= self.qf.pages then
        local letter = not self:done() and self:choiceAt(px, py)
        if letter then
            self:cross(letter)
            if self.pick == letter then
                self.pick = nil
                return self.app:relayout()
            end
            return true
        end
        return self.app:lookUp(self.qf:wordAt(self.page, px, py))
    elseif self.page > qn then
        return self.app:lookUp(self:explanation():wordAt(self.page - qn, px, py))
    end
end

--- Is there an answer to check?
function Quiz:ready()
    if self:done() then return false end
    if not self.q.rows then return self.pick ~= nil end
    for _i, r in ipairs(self.q.rows) do if not self.pick[r.id] then return false end end
    return true
end

function Quiz:check()
    if self.own then
        for _i, r in ipairs(self.q.rows or { self.q }) do self.own.answers[r.id] = { a = self.q.rows and self.pick[r.id] or self.pick, at = 0 } end
    else
        Data.answer(self.id, self.q, self.pick)
        self.app:answered(self.id)
    end
    self.page = self:qpages() + 1
    self.app:relayout()
end

function Quiz:jump(i)
    if i < 1 then return end
    if i > #self.ids then return self.app:finished(self) end
    self:go(i)
    self.app:relayout()
end

--- A page on or back; past the ends, the next question or the one before.
function Quiz:turn(by)
    if not self.w then return end
    local to = self.page + by
    if to >= 1 and to <= self:pages() then
        local qn = self:qpages()
        local label_changes = (self.page <= qn) ~= (to <= qn) or to == self:pages() or self.page == self:pages()
        self.page = to
        if label_changes then return self.app:relayout() end
        return true
    end
    if by > 0 and self:ready() then return self:check() end
    return self:jump(self.i + by)
end

function Quiz:primary()
    if self:ready() then return _("Check answer"), function() self:check() end end
    if self:done() and self.w and self.page <= self:qpages() then
        return _("Explanation"), function() self.page = self:qpages() + 1; self.app:relayout() end
    end
    if not self:done() and self.w and self.page < self:qpages() then
        return self.q.rows and _("More rows") or _("More choices"), function() if self:turn(1) then self.app:refreshBody("partial") end end
    end
    local last = self.i == #self.ids
    return last and _("Finish") or self:done() and _("Next question") or _("Skip"), function() self:jump(self.i + 1) end
end

function Quiz:buttons()
    local label, go = self:primary()
    self.label = label
    local flagged = Data.state(self.id).flags[self.q.id]
    return { {
        { text = _("Previous"), enabled = self.i > 1, callback = function() self:jump(self.i - 1) end },
        { text = flagged and _("Flagged \u{2713}") or _("Flag"), callback = function()
            Data.flag(self.id, self.q, not flagged)
            self.app:relayout()
        end },
        { text = label, callback = go },
    } }
end

function Quiz:menu()
    local t = {}
    if not self.own and (self:done() or Data.status(self.q, self:state()) == "part") then
        t[#t + 1] = { text = _("Clear this answer"), callback = function()
            Data.clear(self.id, self.q)
            self:go(self.i)
            self.app:relayout()
        end }
    end
    t[#t + 1] = { text = _("Go to question\u{2026}"), callback = function()
        self.app:input(T(_("Question, 1 to %1"), #self.ids), tostring(self.i), function(s)
            local n = tonumber(s)
            if n and n >= 1 and n <= #self.ids then self:jump(math.floor(n)) end
        end)
    end }
    return t
end

return Quiz
