--[[--
The study guide of School: a section to read through, or its cards one by one with the answer hidden ("Test me").
]]

local C = require("shelf/items/school/compose")
local Data = require("shelf/items/school/data")
local Draw = require("shelf/lib/draw")
local Flow = require("shelf/items/school/flow")
local Stats = require("shelf/items/school/stats")
local _ = require("gettext")
local T = require("ffi/util").template
local S = Draw.S

local CSS = ".clue { margin-bottom: 0.45em; } .tc { margin-bottom: 0.15em; }"

local ROWS_HEAD, ROW = 32, 44 -- the questions at the end of a section: their heading, and a row for a finger

-- Reading ---------------------------------------------------------------------------------------------------

local Read = {}
Read.__index = Read

function Read.new(app, pack, n, star)
    return setmetatable({ app = app, pack = pack, n = n, s = pack.secs[n], star = star and C.starred(pack.secs[n]) > 0, page = nil }, Read)
end

function Read:title() return "\u{00A7}" .. self.n .. " " .. self.s.title end
function Read:sub() return self.star and _("Starred cards only") or self.s.who or self.pack.title end

function Read:free()
    if self.f then
        self.at = (self.page - 1) / self:pages() -- back from the questions, or in another text size: the same place
        self.f:free()
        Stats.leave()
    end
    self.f, self.w = nil, nil
end

--- The page on the screen counts as read from now on; the page with nothing but the question banks does not.
function Read:clock()
    if not self.f then return end
    if self.page <= self.f.pages then Stats.at(self.pack, self.n, self.page, self.f.pages, self.star) else Stats.leave() end
end

function Read:layout(w, h)
    if self.w == w and self.h == h and self.size == self.app.size then return end
    self:free()
    local at = self.at or not self.star and (Data.state(self.pack.id).place.guide or {})[self.n] or 0
    self.w, self.h, self.size = w, h, self.app.size
    self.f = Flow.new(C.guide(self.s, self.star), w - 2 * S(14), h - S(26), { size = S(self.app.size), files = self.pack.files, dir = Data.filesDir(), css = CSS })
    -- After the text: the section's questions, a row for each source, together on one page (Asir, Jan 1: "the question
    -- bank links should also show up at the end of the section").
    local list = Data.bySource(self.pack, Data.state(self.pack.id), self.n)
    self.rows = {}
    if #list > 1 then self.rows[1] = { text = _("All questions") } end
    for _i, k in ipairs(list) do self.rows[#self.rows + 1] = { text = k.name, bank = k.id } end
    local top = self.f:bottom(self.f.pages) + S(20)
    self.extra = #self.rows > 0 and top + S(ROWS_HEAD + ROW * #self.rows) > self.f.h and 1 or 0
    self.rows_y = self.extra == 1 and S(4) or top
    self.page = math.max(1, math.min(self:pages(), math.floor(at * self:pages() + 0.5) + 1))
end

function Read:pages() return self.f.pages + self.extra end

function Read:paintRows(bb, x, y, w)
    local st = Data.state(self.pack.id)
    Draw.text(bb, _("Practice questions"), x, y + self.rows_y, { size = self.app.size + 1, bold = true })
    for i, r in ipairs(self.rows) do
        local c = Data.count(self.pack, st, Data.ids(self.pack, st, { sec = self.n, bank = r.bank }))
        local ry = y + self.rows_y + S(ROWS_HEAD + ROW * (i - 1))
        local my = ry + S(ROW - 6) / 2
        Draw.frame(bb, x, ry, w, S(ROW - 6), S(1.5), Draw.DARK, S(7))
        Draw.text(bb, r.text, x + S(12), my, { size = 16, bold = true, valign = "middle", maxw = w - S(100) })
        Draw.text(bb, c.done .. " / " .. c.n, x + w - S(12), my, { size = 15, align = "right", valign = "middle" })
    end
end

function Read:paint(bb, x, y, w, h)
    self:layout(w, h)
    self:clock()
    if self.page <= self.f.pages then self.f:paint(bb, x + S(14), y + S(4), self.page) end
    if self.page == self:pages() and #self.rows > 0 then self:paintRows(bb, x + S(14), y + S(4), w - 2 * S(14)) end
    self.app:paintStrip(bb, x, y + h - S(20), w, self.page, self:pages())
end

function Read:turn(by)
    if not self.f then return end
    local to = self.page + by
    if to < 1 or to > self:pages() then return end
    self.page = to
    if not self.star then
        local place = Data.state(self.pack.id).place
        place.guide = place.guide or {}
        place.guide[self.n] = to > 1 and to < self:pages() and (to - 1) / self:pages() or nil
    end
    return true
end

function Read:tap(lx, ly, w)
    if not self.f then return end
    if self.page == self:pages() then
        local i = math.floor((ly - S(4) - self.rows_y - S(ROWS_HEAD)) / S(ROW)) + 1
        local r = self.rows[i]
        if r then return self.app:openSet(self.pack, { sec = self.n, bank = r.bank }) end
    end
    local l = self.page <= self.f.pages and self.f:linkAt(self.page, lx - S(14), ly - S(4))
    if l and l.uri:sub(1, 4) == "img:" then return self.app:showPicture(l.uri:sub(5)) end
    return self:turn(lx < w * 0.3 and -1 or 1)
end

function Read:hold(lx, ly)
    return self.f and self.page <= self.f.pages and self.app:lookUp(self.f:wordAt(self.page, lx - S(14), ly - S(4)))
end

function Read:buttons()
    local row = {}
    if self.s.cards then
        row[1] = { text = _("Test me"), callback = function() self.app:openCards(self.pack, self.n, self.star) end }
        row[2] = { text = self.star and _("All cards") or "\u{2605} " .. _("Only"), enabled = C.starred(self.s) > 0, callback = function()
            self:free()
            self.star, self.at = not self.star, nil
            self.app:relayout()
        end }
    end
    local left = self.app:left(self.pack, self.n)
    row[#row + 1] = { text = left > 0 and T(_("Questions (%1 left)"), left) or _("Questions"),
        enabled = #(self.pack.inSec[self.n] or {}) > 0, callback = function() self.app:openSet(self.pack, { sec = self.n }) end }
    return { row }
end

-- One card at a time ----------------------------------------------------------------------------------------

local Cards = {}
Cards.__index = Cards

function Cards.new(app, pack, n, star)
    local s = pack.secs[n]
    local o = setmetatable({ app = app, pack = pack, n = n, s = s, star = star, i = 1, page = 1, list = {} }, Cards)
    for _i, c in ipairs(s.cards or {}) do
        if c.star or not star then o.list[#o.list + 1] = { card = c } end
    end
    if not star then
        for _i, x in ipairs(s.tables or {}) do o.list[#o.list + 1] = { table = x } end
    end
    return o
end

function Cards:title() return T(_("Card %1 of %2"), self.i, #self.list) end
function Cards:sub() return "\u{00A7}" .. self.n .. " " .. self.s.title end

function Cards:free()
    if self.f then self.f:free() end
    self.f, self.w = nil, nil
end

function Cards:item() return self.list[self.i] end

function Cards:layout(w, h)
    if self.w == w and self.h == h and self.size == self.app.size then return end
    self:free()
    self.w, self.h, self.size = w, h, self.app.size
    local it = self:item()
    local html = it.card and C.card(it.card, not self.shown) or C.table(it.table, true)
    self.f = Flow.new(html, w - 2 * S(14), h - S(26), { size = S(self.app.size + (it.card and not self.shown and 2 or 0)),
        files = self.pack.files, dir = Data.filesDir(), css = CSS })
    self.page = math.min(self.page, self.f.pages)
end

function Cards:paint(bb, x, y, w, h)
    self:layout(w, h)
    local px, py = x + S(14), y + S(4)
    self.f:paint(bb, px, py, self.page)
    if self:item().table and not self.shown then
        for _i, l in ipairs(self.f:links(self.page)) do
            if l.uri:sub(1, 2) == "t:" and not (self.open and self.open[l.uri]) then
                for _j, ln in ipairs(l.lines) do
                    Draw.rect(bb, px + ln.x0 - S(1), py + ln.y0, ln.x1 - ln.x0 + S(2), ln.y1 - ln.y0 + S(2), Draw.GRAY)
                end
            end
        end
    end
    self.app:paintStrip(bb, x, y + h - S(20), w, self.page, self.f.pages)
end

function Cards:show()
    self.shown = true
    if self:item().card then self:free() end
    self.app:relayout()
end

function Cards:jump(i)
    if i < 1 then return end
    if i > #self.list then return self.app:cardsDone(self) end
    self:free()
    self.i, self.page, self.shown, self.open = i, 1, nil, nil
    self.app:relayout()
end

function Cards:turn(by)
    if not self.f then return end
    local to = self.page + by
    if to >= 1 and to <= self.f.pages then
        self.page = to
        return true
    end
    if by > 0 and not self.shown then return self:show() end
    return self:jump(self.i + by)
end

function Cards:tap(lx, ly, w)
    if not self.f then return end
    local l = self.f:linkAt(self.page, lx - S(14), ly - S(4), S(3))
    if l and l.uri:sub(1, 4) == "img:" then return self.app:showPicture(l.uri:sub(5)) end
    if l and l.uri:sub(1, 2) == "t:" and not self.shown then
        self.open = self.open or {}
        self.open[l.uri] = not self.open[l.uri] or nil
        return true
    end
    if self:item().table then return end -- a tap beside a cell must not show them all
    return self:turn(lx < w * 0.3 and -1 or 1)
end

Cards.hold = Read.hold

function Cards:buttons()
    return { {
        { text = _("Previous"), enabled = self.i > 1, callback = function() self:jump(self.i - 1) end },
        self.shown and { text = self.i == #self.list and _("Finish") or _("Next card"), callback = function() self:jump(self.i + 1) end }
            or { text = self:item().table and _("Show all") or _("Show answer"), callback = function() self:show() end },
    } }
end

return { Read = Read, Cards = Cards }
