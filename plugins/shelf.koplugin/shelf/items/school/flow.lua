--[[--
One piece of site text laid out in pages by MuPDF (KOReader's HtmlBoxWidget), for School's screens to paint and ask
about: where its links are, what word is under a finger.

    local f = Flow.new(html, w, h, { size = px, files = pack.files })
    f.pages;  f:paint(bb, x, y, page);  f:links(page);  f:linkAt(page, x, y);  f:wordAt(page, x, y);  f:free()

Links carry what the screens draw over the text themselves: c:B a choice, img:FILE a picture, s:4 a guide section,
t:2:3 a table cell. So picking, crossing out and marking a choice need no new layout, which takes a slow reader longest.
]]

local Draw = require("shelf/lib/draw")
local Geom = require("ui/geometry")
local HtmlBoxWidget = require("ui/widget/htmlboxwidget")
local Screen = require("device").screen

local Flow = {}
Flow.__index = Flow

-- The font is named in @page: MuPDF takes only the bold and the italic of one named in body.
Flow.CSS = [[
@page { margin: 0; font-family: 'Noto Sans'; }
body { margin: 0; padding: 0; line-height: 1.3; text-align: left; color: #000; }
a[href] { color: #000; text-decoration: none; }
p { margin: 0 0 0.5em 0; }
h3 { font-size: 1.05em; font-weight: bold; margin: 0.6em 0 0.25em 0; }
h4 { font-size: 1em; font-weight: bold; margin: 0.5em 0 0.2em 0; }
ul, ol { margin: 0 0 0.5em 0; padding: 0 0 0 1.1em; }
li { margin: 0 0 0.2em 0; }
table { margin: 0.2em 0 0.6em 0; border-collapse: collapse; font-size: 0.86em; }
td, th { border: 1px solid #777; padding: 0.15em 0.4em; vertical-align: top; text-align: left; }
th { font-weight: bold; }
pre { white-space: pre-wrap; font-size: 0.85em; }
.fig { margin: 0.3em 0 0.5em 0; text-align: center; }
.cap { font-size: 0.82em; margin: 0 0 0.7em 0; }
.note { font-size: 0.88em; }
.case { border-left: 3px solid #777; padding-left: 0.5em; }
.src { font-size: 0.82em; margin-top: 0.8em; }
]]

--- Pictures: as wide as they want to be at reading size, never wider or taller than the page leaves room for. `tall`
-- is the share of the page's height one may take (a question's own picture leaves room for its choices).
function Flow.pictures(html, files, w, h, tall)
    return (html:gsub('<img data%-f="([^"]+)"/>', function(name)
        local f = files and files[name]
        if not f then return "" end
        local k = math.min(w / f.w, h * (tall or 0.8) / f.h, math.max(1, Screen:scaleBySize(1000) / 1000 * 1.1))
        return string.format('<div class="fig"><a href="img:%s"><img src="%s" style="width:%dpx;height:%dpx"/></a></div>',
            name, name, math.floor(f.w * k), math.floor(f.h * k))
    end))
end

function Flow.new(html, w, h, opts)
    local box = HtmlBoxWidget:new{ dimen = Geom:new{ x = 0, y = 0, w = math.floor(w), h = math.floor(h) } }
    html = Flow.pictures(html, opts.files, w, h, opts.tall)
    box:setContent(html, Flow.CSS .. (opts.css or ""), opts.size, false, false, opts.dir)
    return setmetatable({ box = box, pages = math.max(1, box.page_count), w = box.dimen.w, h = box.dimen.h, _links = {} }, Flow)
end

function Flow:free()
    if self.box then self.box:free() end
    self.box = nil
end

function Flow:turn(page)
    if self.box.page_number ~= page then
        self.box.page_number, self.box.page_boxes = page, nil
        self.box:freeBb()
    end
end

--- The links of a page, those with the same target taken together: { { uri, x0, y0, x1, y1, lines = { rect, ... } } }.
function Flow:links(page)
    if self._links[page] then return self._links[page] end
    local out, by = {}, {}
    local p = self.box.document:openPage(page)
    for _i, l in ipairs(p:getPageLinks()) do
        if l.uri then
            local r = { x0 = l.x0, y0 = l.y0, x1 = l.x1, y1 = l.y1 }
            local g = by[l.uri]
            if not g then
                g = { uri = l.uri, x0 = r.x0, y0 = r.y0, x1 = r.x1, y1 = r.y1, lines = {} }
                by[l.uri] = g
                out[#out + 1] = g
            end
            g.x0, g.y0 = math.min(g.x0, r.x0), math.min(g.y0, r.y0)
            g.x1, g.y1 = math.max(g.x1, r.x1), math.max(g.y1, r.y1)
            g.lines[#g.lines + 1] = r
        end
    end
    p:close()
    for _i, g in ipairs(out) do table.sort(g.lines, function(a, b) return a.y0 < b.y0 end) end
    table.sort(out, function(a, b) return a.y0 < b.y0 or (a.y0 == b.y0 and a.x0 < b.x0) end)
    self._links[page] = out
    return out
end

--- The link of one kind ("c", "img", ...) at a place on the page. `slack` widens a small target.
function Flow:linkAt(page, x, y, slack)
    slack = slack or 0
    for _i, l in ipairs(self:links(page)) do
        if x >= l.x0 - slack and x < l.x1 + slack and y >= l.y0 - slack and y < l.y1 + slack then return l end
    end
end

--- Where the text of a page ends.
function Flow:bottom(page)
    local p = self.box.document:openPage(page)
    local _x0, _y0, _x1, y1 = p:getUsedBBox()
    p:close()
    return math.min(self.h, math.ceil(y1 or self.h))
end

function Flow:paint(bb, x, y, page)
    self:turn(page)
    self.box:paintTo(bb, x, y)
    for _i, l in ipairs(self:links(page)) do
        if l.uri:sub(1, 4) == "img:" then
            local px, py = x + math.floor(l.x0), y + math.floor(l.y0)
            local pw, ph = math.ceil(l.x1 - l.x0), math.ceil(l.y1 - l.y0)
            -- Night mode turns the whole panel over: a slide or a radiograph is handed over as its own negative.
            if Screen.night_mode then bb:invertRect(px, py, pw, ph) end
            if Draw.colour() then Draw.picturePainted(l.uri, px, py, pw, ph) end
        end
    end
end

--- The word at a place on the page, for the dictionary.
function Flow:wordAt(page, x, y)
    self:turn(page)
    local box, word = self.box, nil
    local pos = { pos = Geom:new{ x = box.dimen.x + x, y = box.dimen.y + y } }
    if box:onHoldStartText(nil, pos) then box:onHoldReleaseText(function(text) word = text end, pos) end
    box:clearHighlight()
    word = word and word:gsub("^[%p%s]+", ""):gsub("[%p%s]+$", "")
    return word ~= "" and word or nil
end

return Flow
