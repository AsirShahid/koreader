--[[--
School's pages as HTML for flow.lua: a question, its explanation, a guide section, one guide card. No drawing here.
Text comes from the pack, already cleaned to the few tags MuPDF draws well (school_pack.py).
]]

local _ = require("gettext")
local T = require("ffi/util").template

local C = {}

local function choice(q, letter)
    for _i, c in ipairs(q.choices) do
        if c.l == letter then return c end
    end
end
C.choice = choice

function C.strip(s)
    return (tostring(s or ""):gsub("<[^>]+>", ""):gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&amp;", "&"))
end

--- The stem and, for one answer out of some, the choices. Each choice is a link, c:<letter>, in a block that leaves
-- room on its left for the letter and on its right for the mark.
function C.question(q)
    local t = { q.stem or "" }
    if q.rows then
        if q.legend then
            for _i, c in ipairs(q.choices) do t[#t + 1] = string.format("<p><b>%s.</b> %s</p>", c.l, c.h) end
        end
    else
        t[#t + 1] = '<div class="gap"></div>'
        for _i, c in ipairs(q.choices) do t[#t + 1] = string.format('<div class="c"><a href="c:%s">%s</a></div>', c.l, c.h) end
    end
    return table.concat(t)
end

--- What `letters` of a table question's row stand for.
function C.cellText(q, letters)
    local t = {}
    for i, c in ipairs(q.choices) do
        if letters:find(c.l, 1, true) then t[#t + 1] = q.labels and q.labels[i] or c.h end
    end
    return table.concat(t, ", ")
end

local function sections(p, q)
    local t = {}
    for _i, n in ipairs(q.sec or {}) do
        if p.secs[n] then t[#t + 1] = string.format('<a href="s:%d">&#167;%d %s</a>', n, n, (p.secs[n].title:gsub("&", "&amp;"):gsub("<", "&lt;"))) end
    end
    if #t == 0 then return "" end
    return '<p class="src"><b>' .. _("In the guide:") .. "</b></p>" .. '<p class="src">' .. table.concat(t, '</p><p class="src">') .. "</p>"
end

--- Why the answer is what it is: the short reason, why the choice taken is not it, the source's own explanation, then
-- the other choices. `given` is a letter, or { [row id] = letters }.
function C.explanation(p, q, given)
    local t = {}
    if q.rows then
        local rows = q.rows
        if q.mode == "order" then
            rows = { unpack(q.rows) }
            table.sort(rows, function(a, b) return a.key < b.key end)
        end
        local right = 0
        for _i, r in ipairs(rows) do if given[r.id] == r.key then right = right + 1 end end
        t[#t + 1] = "<h3>" .. T(_("%1 of %2 right"), right, #rows) .. "</h3>"
        for _i, r in ipairs(rows) do
            local g = given[r.id] or ""
            local said = g == r.key and _("you had this") or g == "" and _("left blank") or T(_("you said %1"), C.cellText(q, g))
            t[#t + 1] = string.format("<h4>%s</h4><p><b>%s</b> (%s)</p>", r.h, C.cellText(q, r.key), said)
            if r.why then t[#t + 1] = "<p>" .. r.why .. "</p>" end
            if r.note then t[#t + 1] = '<p class="note">' .. r.note .. "</p>" end
        end
    else
        local key, mine = choice(q, q.key), given ~= q.key and choice(q, given) or nil
        t[#t + 1] = "<h3>" .. (mine and T(_("Not %1. The answer is %2."), given, q.key) or T(_("Right: %1."), q.key)) .. "</h3>"
        t[#t + 1] = "<p><b>" .. key.h .. "</b></p>"
        if q.brief then t[#t + 1] = "<p>" .. q.brief .. "</p>" end
        if mine and mine.why then t[#t + 1] = string.format("<p><b>%s</b> %s</p>", T(_("Why not %1:"), given), mine.why) end
        if q.expl then t[#t + 1] = '<div class="rule"></div>' .. q.expl end
        local others = {}
        for _i, c in ipairs(q.choices) do
            if c ~= mine and c.why then
                others[#others + 1] = string.format("<p><b>%s%s. %s</b><br/>%s</p>", c == key and "&#10003; " or "", c.l, c.h, c.why)
            end
        end
        if #others > 0 then t[#t + 1] = "<h4>" .. (mine and _("The other choices") or _("Each choice")) .. "</h4>" .. table.concat(others) end
    end
    t[#t + 1] = sections(p, q)
    return table.concat(t)
end

-- The guide -------------------------------------------------------------------------------------------------

local STAR = "&#9733; "

--- One card of the guide. `hide`: only what it asks.
function C.card(c, hide)
    local t = { string.format("<h3>%s%s</h3>", c.star and STAR or "", c.title) }
    if hide then
        t[#t + 1] = '<p class="clue">' .. c.clue .. "</p>"
        return table.concat(t)
    end
    t[#t + 1] = string.format('<p class="clue">%s &#8594; %s<b>%s</b></p>', c.clue, c.mech and (c.mech .. " &#8594; ") or "", c.ans)
    if c.points then
        t[#t + 1] = "<ul>"
        for _i, p in ipairs(c.points) do t[#t + 1] = "<li>" .. p .. "</li>" end
        t[#t + 1] = "</ul>"
    end
    if c.trap then t[#t + 1] = '<p class="case"><b>' .. _("Trap:") .. "</b> " .. c.trap .. "</p>" end
    for _i, f in ipairs(c.figs or {}) do
        t[#t + 1] = string.format('<img data-f="%s"/>', f.f)
        if f.cap then t[#t + 1] = '<p class="cap">' .. f.cap .. "</p>" end
    end
    return table.concat(t)
end

--- A comparison table. Up to three columns as a table; wider ones would leave a word a line on a six-inch page, so they
-- are written a row at a time, each cell with its column's name. `cover`: the cells are links t:row:column to cover.
function C.table(x, cover)
    local t = { "<h3>" .. x.title .. "</h3>" }
    local function cell(r, c, s) return cover and string.format('<a href="t:%d:%d">%s</a>', r, c, s) or s end
    if #x.cols <= 3 then
        t[#t + 1] = "<table><tr>"
        for _i, c in ipairs(x.cols) do t[#t + 1] = "<th>" .. c .. "</th>" end
        t[#t + 1] = "</tr>"
        for r, row in ipairs(x.rows) do
            t[#t + 1] = "<tr>"
            for c, s in ipairs(row) do t[#t + 1] = c == 1 and "<th>" .. s .. "</th>" or "<td>" .. cell(r, c, s) .. "</td>" end
            t[#t + 1] = "</tr>"
        end
        t[#t + 1] = "</table>"
    else
        for r, row in ipairs(x.rows) do
            t[#t + 1] = "<h4>" .. row[1] .. '</h4><div class="case">'
            for c = 2, #row do t[#t + 1] = string.format('<p class="tc">%s: %s</p>', x.cols[c], cell(r, c, row[c])) end
            t[#t + 1] = "</div>"
        end
    end
    return table.concat(t)
end

--- A whole section to read. `star`: only the starred cards, and not the lists after them.
function C.guide(s, star)
    if s.html then return s.html end
    local t = {}
    if s.core and not star then t[#t + 1] = '<p class="case">' .. s.core .. "</p>" end
    for _i, c in ipairs(s.cards or {}) do
        if c.star or not star then t[#t + 1] = C.card(c) end
    end
    if star then return table.concat(t) end
    for _i, x in ipairs(s.paths or {}) do
        t[#t + 1] = "<h3>" .. x.title .. "</h3><ol>"
        for _j, st in ipairs(x.steps) do
            t[#t + 1] = "<li>" .. st.t .. (st.note and (' <span class="note">(' .. st.note .. ")</span>") or "") .. "</li>"
        end
        t[#t + 1] = "</ol>"
    end
    for _i, x in ipairs(s.tables or {}) do t[#t + 1] = C.table(x) end
    for _i, l in ipairs({ { s.differ, _("Where the sources disagree") }, { s.goals, _("Lecture objectives") } }) do
        if l[1] then
            t[#t + 1] = "<h3>" .. l[2] .. "</h3><ul>"
            for _j, x in ipairs(l[1]) do t[#t + 1] = "<li>" .. x .. "</li>" end
            t[#t + 1] = "</ul>"
        end
    end
    return table.concat(t)
end

function C.starred(s)
    local n = 0
    for _i, c in ipairs(s.cards or {}) do if c.star then n = n + 1 end end
    return n
end

return C
