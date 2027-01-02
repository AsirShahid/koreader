--[[--
School: the course exams of phd.asir.dev and bmd.asir.dev on the reader. The study guide and the practice questions
are one thing here: a section has both, and an explanation leads back to its section (Asir, Jan 1: "make it actually
usable instead of just trying to shoehorn in these new questions/study guides").

An exam > a section > its guide, its cards, its questions. Each level is a view on self.stack with title(), sub(),
paint(), tap(), hold(), turn(), buttons(), menu(), free(); quiz.lua and guide.lua have the big ones, the lists are here.
The close button goes one level up; Home leaves.

Opened from Bookshelf's School shelf with `start` = { exam = "phd1", sec = 4 }.
]]

local C = require("shelf/items/school/compose")
local Data = require("shelf/items/school/data")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Guide = require("shelf/items/school/guide")
local Quiz = require("shelf/items/school/quiz")
local Stats = require("shelf/items/school/stats")
local Store = require("shelf/lib/store")
local Sync = require("shelf/items/school/sync")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local T = require("ffi/util").template
local S = Draw.S

local SIZES = { 13, 14, 15, 16, 17, 18, 20, 22, 24 }

local School = GameScreen:extend{
    title = _("School"),
    item_id = "school",
    rules = _([[
Questions
Tap an answer to pick it, then Check answer. The explanation follows on the next pages.
Hold an answer to cross it out; hold it again to bring it back.
The page buttons, or a swipe, go on: to the next page, the explanation, the next question.
Missed questions can be tried again; what you answered first stays saved.
Tap a picture to see it full screen. Hold a word to look it up.

Guide
Read a section through, or tap Test me: each card asks first, and shows its answer when you tap.
★ marks what was stressed in class or asked in a course question.

Answers are shared with the practice sites. They go both ways at every Sync & update, and by themselves while Wi-Fi is on.]]),
}

local day = Data.day

local countdown = Data.countdown

local function plural(n, one, many) return n == 1 and one or T(many, n) end

-- Lists -----------------------------------------------------------------------------------------------------
-- rows = { { text, sub, right, share (0 to 1: a line under the row), go = function, head = true } }

local List = {}
List.__index = List

function List.new(app, o)
    o.app, o.page = app, o.page or 1
    return setmetatable(o, List)
end

function List:title() return self.name end
function List:sub() return self.line or "" end
function List:free() self.pages = nil end
function List:hold() end
function List:buttons() return self.make_buttons and self.make_buttons() or nil end

function List:layout(w, h)
    if self.pages and self.w == w and self.h == h then return end
    self.w, self.h = w, h
    local rows = self.rows or self.make()
    local pages, page, y = {}, {}, 0
    local room = h - S(22)
    for _i, r in ipairs(rows) do
        local right = r.right and Draw.textSize(r.right, { size = 15 }) + S(10) or 0
        local tw = w - 2 * S(14) - right
        local th = math.min(Draw.paraHeight(r.text, tw, { size = r.head and 14 or 17, bold = not r.head }), S(46))
        local rh = r.head and th + S(10) or math.max(S(44), th + (r.sub and S(17) or 0) + S(13))
        if y + rh > room and #page > 0 then
            pages[#pages + 1] = page
            page, y = {}, 0
        end
        page[#page + 1] = { r = r, y = y, h = rh, th = th, tw = tw }
        y = y + rh
    end
    pages[#pages + 1] = page
    self.pages = pages
    self.page = math.max(1, math.min(self.page, #pages))
end

function List:paint(bb, x, y, w, h)
    self:layout(w, h)
    local pad = S(14)
    for _i, e in ipairs(self.pages[self.page]) do
        local r, ry = e.r, y + e.y
        if r.head then
            Draw.text(bb, r.text, x + pad, ry + e.h - S(3), { size = 14, color = Draw.DARK, valign = "bottom", maxw = w - 2 * pad })
        else
            local color = r.off and Draw.DARK or Draw.BLACK
            local ty = ry + math.floor((e.h - e.th - (r.sub and S(17) or 0)) / 2)
            Draw.para(bb, r.text, x + pad, ty, e.tw, { size = 17, bold = true, color = color, maxh = e.th })
            if r.sub then Draw.text(bb, r.sub, x + pad, ty + e.th, { size = 13, color = Draw.DARK, maxw = e.tw }) end
            if r.right then Draw.text(bb, r.right, x + w - pad, ry + e.h / 2, { size = 15, align = "right", valign = "middle", color = color }) end
        end
        Draw.rect(bb, x + pad, ry + e.h - 1, w - 2 * pad, 1, Draw.GRAY)
        if r.share and r.share > 0 then
            Draw.rect(bb, x + pad, ry + e.h - S(3), (w - 2 * pad) * math.min(1, r.share), S(3), Draw.ink("green", Draw.BLACK, 0x60))
        end
    end
    if #self.pages[1] == 0 then Draw.para(bb, self.empty or "", x + pad, y + S(30), w - 2 * pad, { size = 17 }) end
    self.app:paintStrip(bb, x, y + h - S(20), w, self.page, #self.pages)
end

function List:tap(lx, ly, w, h)
    if not self.pages then return end
    if ly >= h - S(24) and #self.pages > 1 then return self:turn(lx >= w / 2 and 1 or -1) end
    for _i, e in ipairs(self.pages[self.page]) do
        if ly >= e.y and ly < e.y + e.h and e.r.go then return e.r.go() end
    end
end

function List:turn(by)
    if not self.pages or not self.pages[self.page + by] then return end
    self.page = self.page + by
    return "page"
end

-- The app ---------------------------------------------------------------------------------------------------

function School:setup()
    self.stack = {}
    local kept = Store.load("school") or {}
    self.size = tonumber(kept.size) or 17
    local s = self.start
    if s and s.exam and Data.have(s.exam) then
        self:openExam(s.exam, true)
        if s.sec then
            local p = Data.pack(s.exam)
            if p and p.secs[s.sec] then
                self.stack = {}
                if s.open == "guide" then self:openGuide(p, s.sec)
                elseif s.open == "questions" then self:openSet(p, { sec = s.sec })
                else self:openSection(p, s.sec) end
            end
        end
    end
    if #self.stack == 0 then self:push(self:homeList()) end
end

function School:top() return self.stack[#self.stack] end

function School:push(view)
    local was = self:top()
    if was then was:free() end
    self.stack[#self.stack + 1] = view
    if self.canvas then self:relayout("full") end
end

function School:rebuild()
    local v = self:top()
    if v then self.title, self.status = v:title(), v:sub() end
    GameScreen.rebuild(self)
    if v and v.primary and not self.setup_error then
        -- What the button says hangs on the pages, and those on the room the buttons leave.
        v:layout(self.body_dimen.w, self.body_dimen.h)
        if v:primary() ~= v.label then GameScreen.rebuild(self) end
    end
end

--- Title, buttons and page again.
function School:relayout(mode)
    self:rebuild()
    self:refresh(mode or "ui")
end

function School:getButtons()
    local v = self:top()
    return v and v.buttons and v:buttons() or nil
end

function School:paintBody(bb, x, y, w, h)
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    self:top():paint(bb, x, y, w, h)
end

--- The foot of a page: where it is in its pages. `split`: after this one comes the explanation.
function School:paintStrip(bb, x, y, w, page, pages, split)
    if pages < 2 then return end
    if pages <= 16 then
        local d, r = S(11), S(2.5)
        local sx = x + w / 2 - (pages - 1) * d / 2
        for i = 1, pages do
            local cx = sx + (i - 1) * d
            if i == page then Draw.disc(bb, cx, y + S(9), r + S(1), Draw.BLACK)
            else Draw.circle(bb, cx, y + S(9), r, 1, Draw.DARK) end
            if split and i == split then Draw.rect(bb, cx + d / 2, y + S(4), 1, S(10), Draw.DARK) end
        end
    else
        Draw.text(bb, page .. " / " .. pages, x + w / 2, y + S(9), { size = 12, align = "center", valign = "middle", color = Draw.DARK })
    end
end

-- A view answers true (paint the page again), "page" (the same, as a page turn) or nothing.
function School:took(r)
    if r == "page" then self:refreshBody("partial") return nil end
    return r
end

local function paged(v, by)
    local before = v.page
    local r = v:turn(by)
    return r == true and v.page ~= before and "page" or r
end

function School:onBodyTap(lx, ly, w, h)
    local v = self:top()
    local before = v.page
    local r = v:tap(lx, ly, w, h)
    return self:took(r == true and v.page ~= before and "page" or r)
end
function School:onBodyHold(lx, ly) return self:took(self:top():hold(lx, ly)) end
function School:onBodySwipe(direction)
    local by = direction == "west" and 1 or direction == "east" and -1
    return by and self:took(paged(self:top(), by))
end
function School:onKeyNext() return self:took(paged(self:top(), 1)) end
function School:onKeyPrev() return self:took(paged(self:top(), -1)) end

--- One level up; from the last one, out.
function School:close()
    if #self.stack > 1 then
        table.remove(self.stack):free()
        self:top():free() -- its counts may have changed
        return self:relayout("full")
    end
    self:leave()
end

function School:leave()
    GameScreen.close(self)
end

function School:onShelfHome()
    self:leave()
    if self.shelf and self.shelf.closeFolders then self.shelf:closeFolders() end
    return true
end

function School:onCloseWidget()
    GameScreen.onCloseWidget(self)
    for _i, v in ipairs(self.stack or {}) do v:free() end
    if self.exam and Data.unsent(self.exam) then Sync.quiet(self:ui(), self.exam) end
end

function School:onSuspend()
    GameScreen.onSuspend(self)
    Stats.leave()
end

function School:onResume()
    local v = self:top()
    if v and v.clock then v:clock() end
end

function School:save()
    if self.exam then Data.save(self.exam) end
    Store.save("school", { size = self.size })
end

function School:ui()
    return self.shelf and self.shelf.ui or require("apps/filemanager/filemanager").instance
end

function School:setSize(by)
    local at = 1
    for i, v in ipairs(SIZES) do if v <= self.size then at = i end end
    self.size = SIZES[math.max(1, math.min(#SIZES, at + by))]
    self:relayout("full")
end

function School:getMenuItems()
    local v = self:top()
    local t = v and v.menu and v:menu() or {}
    t[#t + 1] = { text = _("Larger text"), enabled = self.size < SIZES[#SIZES], callback = function() self:setSize(1) end }
    t[#t + 1] = { text = _("Smaller text"), enabled = self.size > SIZES[1], callback = function() self:setSize(-1) end }
    t[#t + 1] = { text = _("Sync answers and exams"), callback = function() self:syncNow() end }
    return t
end

-- Small things the views ask for ----------------------------------------------------------------------------

function School:showPicture(name)
    local file = Data.filesDir() .. "/" .. name
    local ImageViewer = require("ui/widget/imageviewer")
    UIManager:show(ImageViewer:new{ file = file, fullscreen = true, with_title_bar = false })
end

function School:lookUp(word)
    if not word then return end
    UIManager:broadcastEvent(require("ui/event"):new("LookupWord", word))
end

--- Unanswered questions of a section.
function School:left(pack, n)
    local c = Data.count(pack, Data.state(pack.id), pack.inSec[n] or {})
    return c.n - c.done
end

function School:answered(id)
    self:cancel(self.send_later)
    self.send_later = self:later(25, function()
        self.send_later = nil
        Sync.quiet(self:ui(), id)
    end)
end

-- Exams -----------------------------------------------------------------------------------------------------

function School:homeList()
    return List.new(self, {
        name = _("School"), line = _("Guides and practice questions"),
        empty = _("No exams here yet.\n\nSync & update brings them, or tap the menu and Sync answers and exams."),
        make = function()
            local rows = {}
            for _i, p in ipairs(Data.manifest().packs) do
                local have = Data.have(p.id)
                local s = have and Data.state(p.id).summary or nil
                local bits = { countdown(p.date), T(_("%1 questions"), p.questions) }
                if not bits[1] then table.remove(bits, 1) end
                if not have then bits[#bits + 1] = _("tap to download") end
                rows[#rows + 1] = { text = p.title, sub = table.concat(bits, " \u{00B7} "), off = not have,
                    right = have and ((s and s.done or 0) .. " / " .. p.questions) or nil, share = s and s.n > 0 and s.done / s.n or nil,
                    go = function()
                        if have then return self:openExam(p.id) end
                        self:syncNow(p.id)
                    end }
            end
            return rows
        end,
    })
end

function School:openExam(id, quietly)
    local pack = Data.pack(id)
    if not pack then
        if not quietly then self:message(_("This exam could not be read. Sync & update brings it again.")) end
        return
    end
    self.exam = id
    local st = Data.state(id)
    local name = pack.title
    local when = countdown(pack.date)
    self:push(List.new(self, {
        name = name, line = when or "",
        make = function()
            local all = Data.count(pack, st, pack.questions)
            local rows = {}
            local last = st.place.last
            if last and last.id and pack.byId[last.id] and last.set then
                rows[#rows + 1] = { text = _("Continue"), sub = last.name or _("Questions"), go = function() self:openSet(pack, last.set, last.id) end }
            end
            rows[#rows + 1] = { text = _("Mixed practice"), sub = all.n > all.done and _("20 unanswered questions from the whole exam") or _("Every question is answered"),
                off = all.n == all.done, go = all.n > all.done and function() self:openSet(pack, { kind = "mixed", n = 20 }) end or nil }
            rows[#rows + 1] = { text = _("Missed questions"), right = tostring(all.wrong), off = all.wrong == 0,
                go = all.wrong > 0 and function() self:openMissed(pack) end or nil }
            if all.flagged > 0 then
                rows[#rows + 1] = { text = _("Flagged questions"), right = tostring(all.flagged), go = function() self:openSet(pack, { kind = "flagged" }) end }
            end
            rows[#rows + 1] = { text = _("By source"), sub = T(_("%1 of %2 answered, %3% right"), all.done, all.n, all.done > 0 and math.floor(100 * all.right / all.done + 0.5) or 0),
                right = all.done .. " / " .. all.n, share = all.done / math.max(1, all.n), go = function() self:openSources(pack) end }
            rows[#rows + 1] = { text = _("Sections"), head = true }
            for _i, s in ipairs(pack.sections) do
                local c = Data.count(pack, st, pack.inSec[s.n])
                local bits = {}
                if s.date then bits[1] = day(s.date) end
                if s.cards then bits[#bits + 1] = plural(#s.cards, _("1 card"), _("%1 cards")) end
                if c.done > 0 then bits[#bits + 1] = T(_("%1% right"), math.floor(100 * c.right / c.done + 0.5)) end
                rows[#rows + 1] = { text = "\u{00A7}" .. s.n .. " " .. s.title, sub = table.concat(bits, " \u{00B7} "),
                    right = c.done .. " / " .. c.n, share = c.n > 0 and c.done / c.n or nil, go = function() self:openSection(pack, s.n) end }
            end
            return rows
        end,
    }))
    -- What was answered on the site since: in the background, and only when Wi-Fi is on.
    self:later(0.5, function()
        Sync.quiet(self:ui(), id, function(sum)
            local v = self.stack and self:top()
            if sum.came > 0 and v and getmetatable(v) == List and UIManager:isWidgetShown(self) then
                v:free()
                self:relayout()
            end
        end)
    end)
end

--- The missed questions of an exam or of a section: to try again, or to look through.
function School:openMissed(pack, n)
    local ids = Data.ids(pack, Data.state(pack.id), { kind = "missed", sec = n })
    self:push(List.new(self, { name = _("Missed questions"), line = n and ("\u{00A7}" .. n .. " " .. pack.secs[n].title) or pack.title, rows = {
        { text = _("Try them again"), sub = _("As new ones; your saved answers stay as they are"), right = tostring(#ids),
            go = function() self:openSet(pack, { kind = "missed", sec = n, ids = ids, again = true }) end },
        { text = _("Look through them"), sub = _("With your answer and the explanation"), go = function() self:openSet(pack, { kind = "missed", sec = n, ids = ids }) end },
    } }))
end

function School:openSources(pack)
    self:push(List.new(self, { name = _("By source"), line = pack.title, make = function()
        local rows, st = {}, Data.state(pack.id)
        for _i, b in ipairs(pack.banks) do
            local c = Data.count(pack, st, Data.ids(pack, st, { bank = b.id }))
            rows[#rows + 1] = { text = b.name, sub = c.done > 0 and T(_("%1% right"), math.floor(100 * c.right / c.done + 0.5)) or nil,
                right = c.done .. " / " .. c.n, share = c.done / math.max(1, c.n), go = function() self:openSet(pack, { bank = b.id }) end }
        end
        return rows
    end }))
end

function School:openSection(pack, n)
    self.exam = pack.id
    local s = pack.secs[n]
    self:push(List.new(self, { name = "\u{00A7}" .. n .. " " .. s.title, line = table.concat({ day(s.date) or pack.title, s.who }, " \u{00B7} "), make = function()
        local st = Data.state(pack.id)
        local stars = C.starred(s)
        local at = (st.place.guide or {})[n]
        local rows = { { text = _("Read the guide"), sub = at and T(_("%1% read"), math.floor(at * 100 + 0.5))
            or s.cards and (plural(#s.cards, _("1 card"), _("%1 cards")) .. (stars > 0 and T(_(", %1 starred"), stars) or "")) or nil,
            go = function() self:openGuide(pack, n) end } }
        if s.cards then
            rows[#rows + 1] = { text = _("Test me"), sub = _("The cards one by one, the answer hidden"), go = function() self:openCards(pack, n) end }
            if stars > 0 then rows[#rows + 1] = { text = "\u{2605} " .. _("Test me: starred only"), right = tostring(stars), go = function() self:openCards(pack, n, true) end } end
        end
        local c = Data.count(pack, st, pack.inSec[n])
        rows[#rows + 1] = { text = _("Questions"), head = true }
        rows[#rows + 1] = { text = _("All questions"), sub = c.done > 0 and T(_("%1 right, %2 wrong"), c.right, c.wrong) or nil, off = c.n == 0,
            right = c.done .. " / " .. c.n, share = c.done / math.max(1, c.n), go = c.n > 0 and function() self:openSet(pack, { sec = n }) end or nil }
        if c.wrong > 0 then rows[#rows + 1] = { text = _("Missed"), right = tostring(c.wrong), go = function() self:openMissed(pack, n) end } end
        self:sourceRows(rows, pack, n)
        return rows
    end }))
end

--- A row for each source a section has questions from, when there is more than one.
function School:sourceRows(rows, pack, n)
    local list = Data.bySource(pack, Data.state(pack.id), n)
    for _i, k in ipairs(#list > 1 and list or {}) do
        rows[#rows + 1] = { text = k.name, right = k.done .. " / " .. k.n, share = k.done / k.n, go = function() self:openSet(pack, { sec = n, bank = k.id }) end }
    end
end

function School:openGuide(pack, n, star) self:push(Guide.Read.new(self, pack, n, star)) end
function School:openCards(pack, n, star) self:push(Guide.Cards.new(self, pack, n, star)) end

function School:setName(pack, set)
    local t = {}
    if set.sec and pack.secs[set.sec] then t[1] = "\u{00A7}" .. set.sec .. " " .. pack.secs[set.sec].title end
    if set.bank then t[#t + 1] = pack.bankName[set.bank] end
    if set.kind == "missed" then t[#t + 1] = _("missed") elseif set.kind == "flagged" then t[#t + 1] = _("flagged")
    elseif set.kind == "mixed" then t[#t + 1] = _("Mixed practice") end
    return #t > 0 and table.concat(t, ", ") or _("All questions")
end

--- Opens a set of questions, at one of them or at the first that is not answered. set.ids: these, in this order.
function School:openSet(pack, set, qid)
    local st = Data.state(pack.id)
    local ids = {}
    for _i, id in ipairs(set.ids or Data.ids(pack, st, set)) do if pack.byId[id] then ids[#ids + 1] = id end end
    local name = self:setName(pack, set)
    if set.kind and not set.ids then
        -- Kept as it is now, so Continue finds the same questions after some were answered.
        set = { kind = set.kind, sec = set.sec, bank = set.bank, n = set.n, ids = ids }
    end
    if #ids == 0 then return self:message(_("No questions here.")) end
    local at
    for i, id in ipairs(ids) do if id == qid then at = i end end
    self:push(Quiz.new(self, { pack = pack, ids = ids, set = set, name = name, at = at or (set.kind == "missed" or set.kind == "flagged") and 1 or nil }))
end

local function swap(app, view)
    table.remove(app.stack):free()
    app:push(view)
end

--- After the last question of a set.
function School:finished(quiz)
    local pack, set, ids = quiz.pack, quiz.set, quiz.ids
    if not quiz.own then Data.state(pack.id).place.last = nil end
    swap(self, List.new(self, { name = _("Set finished"), line = quiz.name, make = function()
        local st = quiz:state()
        local c = Data.count(pack, st, ids)
        local rows = { { text = T(_("%1 of %2 right"), c.right, c.n), sub = T(_("%1 wrong, %2 not answered"), c.wrong, c.n - c.done), share = c.right / c.n } }
        local wrong, open = {}, {}
        for _i, id in ipairs(ids) do
            local s = Data.status(pack.byId[id], st)
            if s == "wrong" then wrong[#wrong + 1] = id elseif s ~= "right" then open[#open + 1] = id end
        end
        if #open > 0 and not quiz.own then rows[#rows + 1] = { text = _("Answer the ones left"), right = tostring(#open), go = function() self:openSet(pack, { sec = set.sec, bank = set.bank, ids = open }, open[1]) end } end
        if #wrong > 0 then rows[#rows + 1] = { text = _("Try the missed ones again"), right = tostring(#wrong),
            go = function() self:openSet(pack, { kind = "missed", sec = set.sec, bank = set.bank, ids = wrong, again = true }) end } end
        if #wrong > 0 and not quiz.own then rows[#rows + 1] = { text = _("Look at the missed ones"), right = tostring(#wrong), go = function() self:openSet(pack, { kind = "missed", sec = set.sec, bank = set.bank, ids = wrong }, wrong[1]) end } end
        if set.kind == "mixed" then rows[#rows + 1] = { text = _("Another 20"), go = function() self:openSet(pack, { kind = "mixed", n = 20 }) end } end
        if set.sec then
            rows[#rows + 1] = { text = _("Read the guide"), sub = pack.secs[set.sec].title, go = function() self:openGuide(pack, set.sec) end }
            for i, s in ipairs(pack.sections) do
                local nx = s.n == set.sec and pack.sections[i + 1]
                if nx then rows[#rows + 1] = { text = _("Next section"), sub = "\u{00A7}" .. nx.n .. " " .. nx.title, go = function() self:openSection(pack, nx.n) end } end
            end
        end
        for _i, id in ipairs(wrong) do
            local q = pack.byId[id]
            if quiz.own then break end -- its answers are not the saved ones
            if _i == 1 then rows[#rows + 1] = { text = _("Missed"), head = true } end
            local stem = C.strip(q.stem)
            if #stem > 90 then stem = stem:sub(1, 90):gsub("[\128-\191]*$", ""):gsub("[\192-\255]$", "") .. "\u{2026}" end
            rows[#rows + 1] = { text = stem, sub = q.title,
                go = function() self:openSet(pack, { kind = "missed", sec = set.sec, bank = set.bank, ids = wrong }, id) end }
        end
        return rows
    end }))
end

function School:cardsDone(cards)
    local pack, n = cards.pack, cards.n
    swap(self, List.new(self, { name = _("Cards finished"), line = "\u{00A7}" .. n .. " " .. cards.s.title, make = function()
        local rows = { { text = T(_("%1 cards seen"), #cards.list) },
            { text = _("Once more"), go = function() self:openCards(pack, n, cards.star) end },
            { text = _("Read the guide"), go = function() self:openGuide(pack, n) end } }
        local c = Data.count(pack, Data.state(pack.id), pack.inSec[n])
        if c.n > 0 then
            rows[#rows + 1] = { text = _("Questions"), head = true }
            rows[#rows + 1] = { text = _("All questions"), right = c.done .. " / " .. c.n, share = c.done / c.n, go = function() self:openSet(pack, { sec = n }) end }
            self:sourceRows(rows, pack, n)
        end
        return rows
    end }))
end

-- Sync from here --------------------------------------------------------------------------------------------

--- Asks for Wi-Fi when it is off. `get`: an exam to bring whatever its day is.
function School:syncNow(get)
    local creds, why = Sync.creds(self:ui())
    if not creds then return self:message(tostring(why)) end
    local NetMeter = require("shelf/lib/netmeter")
    NetMeter.runOnline(function()
        require("ui/trapper"):wrap(function()
            local request = Sync.request(nil, get)
            local okm, MeterUI = pcall(require, "crossplay_meterui")
            local done, res = true, nil
            if okm and MeterUI.run then
                local completed, _c, r = MeterUI.run(function() return Sync.run(creds, request) end, { title = _("School"), detail = _("Answers, exams and their pictures") })
                done, res = completed, r
            else
                res = Sync.run(creds, request)
            end
            Data.forget()
            if res then Sync.apply(res) end
            for _i, v in ipairs(self.stack) do v:free() end
            self:relayout("full")
            if not done then return end
            if not res or res.err then self:message(T(_("Not everything came:\n%1"), res and res.err or _("no answer"))) end
            if get and Data.have(get) then self:openExam(get) end
        end)
    end, "School")
end

return School
