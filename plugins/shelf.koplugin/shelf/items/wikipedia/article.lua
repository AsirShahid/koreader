--[[--
An article: the pack's XHTML subset parsed into blocks, and a lazy page layout. Pure Lua: text is measured
by a function the caller supplies, so the core tests run with fake metrics and the screen with real fonts.

The XHTML is exactly what docs/apps/wikipedia-pack-format.md allows: html body h1 h2 h3 h4 p b i a ul li
table tr th td; `id` on h2 only (s1, s2, ...: heading k of the article's heading list), `href` on a (a display
title). Character references are the five XML ones.

    local Article = require("shelf/items/wikipedia/article")
    local blocks = Article.parse(xhtml)
    local layout = Article.layout(blocks, {
        width = 900, height = 1100, measure = function(text, style) return px end,
        line_h = { body = 44, h2 = 56, h3 = 50, h4 = 46, h1 = 64 }, gap = 14,
        fresh_anchors = { s2 = true },            -- headings that start a fresh page (long articles)
        skip_h1 = true,
    })
    layout:buildTo(3)              -- lays out until page 3 exists (or the article ends)
    layout:buildAnchor("s4")       -- ... until that heading is placed
    layout.pages[n].items          -- { {t="text", x, y, w, text, style, href}, {t="rule", x, y, w, h}, ... }
    layout.pages[n].at             -- { block = i, row = r }: the block (and a table's row) at the top of the page
    layout.anchors["s4"]           -- 1-based page of that heading (once placed)
    layout:buildBlock(i, r)        -- ... until that block (that row of a table) is placed; the page it starts on
    layout.complete                -- the whole article is laid out; #layout.pages is final
]]

local Article = {}

local ENTITIES = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'" }

local function utf8char(cp)
    local floor, char = math.floor, string.char
    if cp < 0x80 then return char(cp) end
    if cp < 0x800 then return char(0xC0 + floor(cp / 64), 0x80 + cp % 64) end
    if cp < 0x10000 then return char(0xE0 + floor(cp / 4096), 0x80 + floor(cp / 64) % 64, 0x80 + cp % 64) end
    return char(0xF0 + floor(cp / 262144), 0x80 + floor(cp / 4096) % 64, 0x80 + floor(cp / 64) % 64, 0x80 + cp % 64)
end

local function unescape(s)
    if not s:find("&", 1, true) then return s end
    return (s:gsub("&(#?%w+);", function(name)
        if ENTITIES[name] then return ENTITIES[name] end
        local hex = name:match("^#[xX](%x+)$")
        if hex then return utf8char(tonumber(hex, 16)) end
        local dec = name:match("^#(%d+)$")
        if dec then return utf8char(tonumber(dec)) end
        return nil
    end))
end
Article.unescape = unescape

-- Parsing ------------------------------------------------------------------------

--[[--
Returns the article's blocks in order:
    { kind = "h1"|"h2"|"h3"|"h4"|"p"|"li", runs = { {text, b, i, href}, ... }, anchor = "s1" (h2 only) }
    { kind = "table", rows = { { {runs = {...}, th = bool}, ... }, ... } }
]]
function Article.parse(xhtml)
    local blocks = {}
    local cur            -- the block collecting runs
    local bold, italic, href = 0, 0, nil
    local table_rows, row, cell
    local in_table = false

    local function finishBlock()
        if cur then
            -- Trim the block's edges and drop it when it holds no text.
            local runs = cur.runs
            while #runs > 0 and runs[#runs].text:match("^%s*$") do runs[#runs] = nil end
            while #runs > 0 and runs[1].text:match("^%s*$") do table.remove(runs, 1) end
            if #runs > 0 then
                runs[1].text = runs[1].text:gsub("^%s+", "")
                runs[#runs].text = runs[#runs].text:gsub("%s+$", "")
                blocks[#blocks + 1] = cur
            end
            cur = nil
        end
    end

    local function startBlock(kind, anchor)
        finishBlock()
        cur = { kind = kind, runs = {}, anchor = anchor }
    end

    local function addText(text)
        text = unescape(text:gsub("[ \t\r\n]+", " "))
        if text == "" then return end
        local target
        if in_table then
            if not cell then return end
            target = cell.runs
        else
            if not cur then startBlock("p") end
            target = cur.runs
        end
        target[#target + 1] = { text = text, b = bold > 0, i = italic > 0, href = href }
    end

    local pos = 1
    while true do
        local s, e, close, name, attrs = xhtml:find("<(/?)([%w]+)([^>]*)>", pos)
        if not s then
            addText(xhtml:sub(pos))
            break
        end
        if s > pos then addText(xhtml:sub(pos, s - 1)) end
        pos = e + 1
        name = name:lower()
        local closing = close == "/"
        if name == "h1" or name == "h2" or name == "h3" or name == "h4" then
            if closing then finishBlock() else
                startBlock(name, name == "h2" and attrs:match('id="([^"]*)"') or nil)
            end
        elseif name == "p" or name == "li" then
            if closing then finishBlock() elseif not in_table then startBlock(name) end
        elseif name == "b" then
            bold = math.max(0, bold + (closing and -1 or 1))
        elseif name == "i" then
            italic = math.max(0, italic + (closing and -1 or 1))
        elseif name == "a" then
            if closing then href = nil else href = unescape(attrs:match('href="([^"]*)"') or "") end
        elseif name == "table" then
            if closing then
                if table_rows and #table_rows > 0 then blocks[#blocks + 1] = { kind = "table", rows = table_rows } end
                table_rows, row, cell, in_table = nil, nil, nil, false
            else
                finishBlock()
                table_rows, in_table = {}, true
            end
        elseif name == "tr" and in_table then
            if closing then
                if row and #row > 0 then table_rows[#table_rows + 1] = row end
                row, cell = nil, nil
            else
                row = {}
            end
        elseif (name == "td" or name == "th") and in_table then
            if closing then
                if cell and row then
                    -- Trim the cell's edges.
                    local runs = cell.runs
                    while #runs > 0 and runs[#runs].text:match("^%s*$") do runs[#runs] = nil end
                    while #runs > 0 and runs[1].text:match("^%s*$") do table.remove(runs, 1) end
                    if #runs > 0 then
                        runs[1].text = runs[1].text:gsub("^%s+", "")
                        runs[#runs].text = runs[#runs].text:gsub("%s+$", "")
                    end
                    row[#row + 1] = cell
                end
                cell = nil
            else
                cell = { runs = {}, th = name == "th" }
            end
        end
        -- html, body, ul and anything else: no block of their own.
    end
    finishBlock()
    return blocks
end

--- Plain text of a run list.
function Article.plainText(runs)
    local t = {}
    for i, r in ipairs(runs) do t[i] = r.text end
    return table.concat(t)
end

-- Wrapping runs into lines ---------------------------------------------------------

local function utf8chars(s)
    local out = {}
    for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do out[#out + 1] = ch end
    return out
end

local function styleOf(kind, run)
    if kind == "h1" or kind == "h2" or kind == "h3" or kind == "h4" then return kind end
    if run.b and run.i then return "bi" end
    if run.b then return "b" end
    if run.i then return "i" end
    return "r"
end

--[[--
Breaks runs into lines of at most `width` px. Returns lines: { {frags = { {x, w, text, style, href}, ... }}, ... }.
`first_indent` and `indent` shift the first and the other lines. `force_style` (a style name) overrides every run's.
]]
local function wrapRuns(runs, width, measure, kind, first_indent, indent, force_style, wcache)
    -- Words with the glue (a space) that precedes them.
    local words = {}
    local glue_pending = false
    for _i, run in ipairs(runs) do
        local text = run.text
        local style = force_style or styleOf(kind, run)
        local lead = text:match("^%s") ~= nil
        local pos = 1
        for ws, word in text:gmatch("(%s*)(%S+)") do
            words[#words + 1] = { text = word, style = style, href = run.href, glue = (#words > 0) and (ws ~= "" or glue_pending or (pos == 1 and lead)) }
            glue_pending = false
            pos = pos + 1
        end
        if text:match("%s$") then glue_pending = true end
    end

    local function w(text, style)
        local key = style .. "\0" .. text
        local v = wcache[key]
        if not v then v = measure(text, style) wcache[key] = v end
        return v
    end

    local lines = {}
    local cur = { frags = {} }
    local x = first_indent
    local avail = width

    local function newLine()
        lines[#lines + 1] = cur
        cur = { frags = {} }
        x = indent
    end

    local function place(word, wordw, space)
        local frags = cur.frags
        local last = frags[#frags]
        if last and word.glue and last.style == word.style and last.href == word.href then
            last.text = last.text .. " " .. word.text
            last.w = last.w + space + wordw
            x = last.x + last.w
        else
            local fx = x + (#frags > 0 and (word.glue and space or 0) or 0)
            frags[#frags + 1] = { x = fx, w = wordw, text = word.text, style = word.style, href = word.href }
            x = fx + wordw
        end
    end

    for _i, word in ipairs(words) do
        local ww = w(word.text, word.style)
        local space = (word.glue and #cur.frags > 0) and w(" ", word.style) or 0
        if ww > avail - indent then
            -- Longer than any line: fill the rest of this one, then continue broken by characters.
            if #cur.frags > 0 and x + space >= avail * 0.7 then newLine() space = 0 end
            local piece, piecew = "", 0
            for _j, ch in ipairs(utf8chars(word.text)) do
                local cw = w(ch, word.style)
                if x + space + piecew + cw > avail and piece ~= "" then
                    place({ text = piece, style = word.style, href = word.href, glue = word.glue and #cur.frags > 0 }, piecew, space)
                    newLine()
                    space = 0
                    piece, piecew = "", 0
                end
                piece = piece .. ch
                piecew = piecew + cw
            end
            if piece ~= "" then
                place({ text = piece, style = word.style, href = word.href, glue = word.glue and #cur.frags > 0 }, piecew, space)
            end
        else
            if x + space + ww > avail and #cur.frags > 0 then
                newLine()
                space = 0
            end
            place(word, ww, space)
        end
    end
    if #cur.frags > 0 then lines[#lines + 1] = cur end
    return lines
end
Article.wrapRuns = wrapRuns

-- Layout --------------------------------------------------------------------------

local Layout = {}
Layout.__index = Layout

function Article.layout(blocks, opts)
    local self = setmetatable({
        blocks = blocks,
        opts = opts,
        pages = {},
        anchors = {},
        starts = {},      -- block index (and "block:row" for a table's rows) -> the page it starts on
        complete = false,
        wcache = {},
    }, Layout)
    self.co = coroutine.create(function() self:run() end)
    return self
end

function Layout:run()
    local o = self.opts
    local width, height = o.width, o.height
    local measure = o.measure
    local gap = o.gap or 0
    local lh = o.line_h
    local indent_li = o.li_indent or 30
    local pad = o.cell_pad or 8

    -- What is being placed: the top of a page started now. Pages change size when the screen turns or the text
    -- size changes, so a page number then means another place; the block at the top of a page does not.
    local cur_block, cur_row = 1, nil
    local page = { items = {}, at = { block = 1 } }
    local y = 0

    local function pageIsEmpty() return #page.items == 0 end

    local function newPage()
        self.pages[#self.pages + 1] = page
        page = { items = {}, at = { block = cur_block, row = cur_row } }
        y = 0
        coroutine.yield()
    end

    -- Makes room for `h` px; starts a page when it does not fit (unless the page is empty).
    local function need(h)
        if y + h > height and not pageIsEmpty() then newPage() end
    end

    for bi, block in ipairs(self.blocks) do
        local kind = block.kind
        cur_block, cur_row = bi, nil
        if pageIsEmpty() then page.at = { block = bi } end
        if kind == "h1" and o.skip_h1 then
            -- the title bar carries it
        elseif kind == "table" then
            local ncols = 0
            for _i, r in ipairs(block.rows) do ncols = math.max(ncols, #r) end
            if ncols > 0 then
                local widths = {}
                if ncols == 2 then
                    widths[1] = math.floor(width * 0.38)
                    widths[2] = width - widths[1]
                else
                    for c = 1, ncols do widths[c] = math.floor(width / ncols) end
                end
                if not pageIsEmpty() then y = y + gap end
                for ri, r in ipairs(block.rows) do
                    local cells = {}
                    local rows_h = 0
                    local x = 0
                    for c, cell in ipairs(r) do
                        local cw = widths[c] or widths[#widths]
                        local style = cell.th and "b" or nil
                        local lines = wrapRuns(cell.runs, cw - 2 * pad, measure, "p", 0, 0, style, self.wcache)
                        cells[c] = { x = x, w = cw, lines = lines }
                        rows_h = math.max(rows_h, #lines * lh.body)
                        x = x + cw
                    end
                    local row_h = rows_h + 2 * pad
                    cur_row = ri
                    if pageIsEmpty() then page.at = { block = bi, row = ri } end
                    need(row_h)
                    self.starts[bi] = self.starts[bi] or (#self.pages + 1)
                    self.starts[bi .. ":" .. ri] = #self.pages + 1
                    local top = y
                    for _c, cell in ipairs(cells) do
                        for li, line in ipairs(cell.lines) do
                            for _f, f in ipairs(line.frags) do
                                page.items[#page.items + 1] = {
                                    t = "text", x = cell.x + pad + f.x, y = top + pad + (li - 1) * lh.body,
                                    w = f.w, text = f.text, style = f.style, href = f.href,
                                }
                            end
                        end
                    end
                    page.items[#page.items + 1] = { t = "rule", x = 0, y = top + row_h - 1, w = width, h = 1 }
                    y = top + row_h
                end
                y = y + 0
            end
        else
            local is_heading = kind == "h2" or kind == "h3" or kind == "h4" or kind == "h1"
            local fresh = kind == "h2" and block.anchor and o.fresh_anchors and o.fresh_anchors[block.anchor]
            local first_indent, indent = 0, 0
            if kind == "li" then first_indent, indent = indent_li, indent_li end
            local lines = wrapRuns(block.runs, width, measure, kind, first_indent, indent, nil, self.wcache)
            local line_h = lh[kind] or lh.body
            if fresh and not pageIsEmpty() then newPage() end
            if not pageIsEmpty() then
                -- Keep a heading with the next two lines of what follows it.
                local gap_before = (is_heading and gap * 1.5 or gap)
                local want = gap_before + #lines * line_h
                if is_heading then want = want + lh.body * 2 end
                if y + want > height and (not is_heading) then
                    -- A paragraph may split between lines; only break when not even two lines fit.
                    if y + gap_before + math.min(#lines, 2) * line_h > height then newPage() else y = y + gap_before end
                elseif y + want > height and is_heading then
                    newPage()
                else
                    y = y + gap_before
                end
            end
            if block.anchor then self.anchors[block.anchor] = #self.pages + 1 end
            self.starts[bi] = #self.pages + 1
            if kind == "li" then
                page.items[#page.items + 1] = { t = "text", x = 4, y = y, w = indent_li - 8, text = "\u{2022}", style = "r" }
            end
            for _li, line in ipairs(lines) do
                if y + line_h > height and not pageIsEmpty() then newPage() end
                for _f, f in ipairs(line.frags) do
                    page.items[#page.items + 1] = { t = "text", x = f.x, y = y, w = f.w, text = f.text, style = f.style, href = f.href }
                end
                y = y + line_h
            end
        end
    end
    self.pages[#self.pages + 1] = page
    self.complete = true
end

--- Lays out until page `n` (1-based) exists or the article ends. Returns false when n is past the end.
function Layout:buildTo(n)
    while not self.complete and #self.pages < n do
        local ok, err = coroutine.resume(self.co)
        if not ok then error(err) end
        if coroutine.status(self.co) == "dead" then self.complete = true end
    end
    return #self.pages >= n
end

--- Lays out until the heading with that anchor is placed. Returns its page or nil.
function Layout:buildAnchor(anchor)
    while not self.complete and not self.anchors[anchor] do
        local ok, err = coroutine.resume(self.co)
        if not ok then error(err) end
        if coroutine.status(self.co) == "dead" then self.complete = true end
    end
    return self.anchors[anchor]
end

--- Lays out until block `block` (row `row` of it, for a table) is placed. Returns the page it starts on, or nil
-- when the article has no such block. What a page starts with is in its `at`, so
-- `new:buildBlock(old.pages[n].at.block, old.pages[n].at.row)` is the page of another layout of the same article
-- (the screen turned, another text size) that holds what was at the top of page n. A paragraph that ran on from
-- the page before is found where it begins: a little earlier, never past what was being read.
function Layout:buildBlock(block, row)
    local key = row and (block .. ":" .. row) or block
    while not self.complete and not self.starts[key] do
        local ok, err = coroutine.resume(self.co)
        if not ok then error(err) end
        if coroutine.status(self.co) == "dead" then self.complete = true end
    end
    return self.starts[key] or self.starts[block]
end

--- Lays out everything.
function Layout:buildAll()
    while not self.complete do
        local ok, err = coroutine.resume(self.co)
        if not ok then error(err) end
        if coroutine.status(self.co) == "dead" then self.complete = true end
    end
end

--- The links on a page as hit boxes: { {x, y, w, h, href}, ... } (page coordinates).
function Layout:links(page_no)
    local page = self.pages[page_no]
    local out = {}
    if not page then return out end
    for _i, it in ipairs(page.items) do
        if it.t == "text" and it.href and it.href ~= "" then
            out[#out + 1] = { x = it.x, y = it.y, w = it.w, h = self.opts.line_h[(it.style:match("^h%d$") and it.style) or "body"], href = it.href }
        end
    end
    return out
end

return Article
