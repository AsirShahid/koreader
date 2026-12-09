--[[--
Small drawing kit shared by the party games in this folder: tap targets that are registered while
painting (so drawing and hit-testing use the same rectangles), buttons, fitted text and brackets.
Copied into each item so every item stays self-contained.
]]

local Draw = require("shelf/lib/draw")

local Kit = {}

--- Start of a paint: forget old targets and remember where the body is.
function Kit.begin(screen, x, y, w, h)
    screen.hits = {}
    screen.ox, screen.oy, screen.bw, screen.bh = x, y, w, h
end

--- Registers a tap target (absolute rect) that calls fn(); later registrations win.
function Kit.hit(screen, x, y, w, h, fn, tag)
    table.insert(screen.hits, { x = x - screen.ox, y = y - screen.oy, w = w, h = h, fn = fn, tag = tag })
end

--- Calls the topmost target under a body-local point (fn receives the point). Returns true when one handled it.
function Kit.tap(screen, lx, ly)
    local hits = screen.hits or {}
    for i = #hits, 1, -1 do
        local t = hits[i]
        if lx >= t.x and lx < t.x + t.w and ly >= t.y and ly < t.y + t.h then
            t.fn(lx, ly)
            return true
        end
    end
    return false
end

--- Centre of the target registered with `tag`, in body-local coordinates (for tests).
function Kit.find(screen, tag)
    for _i, t in ipairs(screen.hits or {}) do
        if t.tag == tag then return t.x + t.w / 2, t.y + t.h / 2, t end
    end
end

--- One line of text, shrunk to fit w (and at most `px` tall). Returns the drawn size.
function Kit.fit(bb, str, x, y, w, px, opts)
    opts = opts or {}
    local size = Draw.fitSize(str, w, px, { bold = opts.bold, max = Draw.px2size(px), face = opts.face })
    local align = opts.align or "center"
    local ax = x
    if align == "center" then ax = x + w / 2 elseif align == "right" then ax = x + w end
    Draw.text(bb, str, ax, y, {
        size = size, bold = opts.bold, face = opts.face, align = align,
        valign = opts.valign, color = opts.color,
    })
    return size
end

--- Line of text of about `px` pixels tall, centred (or aligned) at x within the width w.
function Kit.line(bb, str, x, y, w, px, opts)
    opts = opts or {}
    local ax = x
    if opts.align == "center" or opts.align == nil then ax = x + w / 2 elseif opts.align == "right" then ax = x + w end
    Draw.text(bb, str, ax, y, {
        size = Draw.px2size(px), bold = opts.bold, align = opts.align or "center", color = opts.color,
        valign = opts.valign, maxw = w,
    })
end

--- Wrapped paragraph; returns its height.
function Kit.para(bb, str, x, y, w, px, opts)
    opts = opts or {}
    return Draw.para(bb, str, x, y, w, { size = Draw.px2size(px), bold = opts.bold, align = opts.align or "center", color = opts.color })
end

--- A button. opts: style = "solid" | "outline" | "disabled", px (label height), fn, tag, r.
function Kit.button(screen, bb, x, y, w, h, label, opts)
    opts = opts or {}
    local style = opts.style or "outline"
    local r = opts.r or Draw.S(10)
    local border = math.max(3, Draw.S(2))
    local fg
    if style == "solid" then
        Draw.box(bb, x, y, w, h, { fill = Draw.BLACK, r = r })
        fg = Draw.WHITE
    elseif style == "disabled" then
        Draw.box(bb, x, y, w, h, { fill = Draw.LIGHT, border = 2, border_color = Draw.GRAY, r = r })
        fg = Draw.DARK
    else
        Draw.box(bb, x, y, w, h, { fill = Draw.WHITE, border = border, r = r })
        fg = Draw.BLACK
    end
    local px = opts.px or math.floor(h * 0.5)
    local size = Draw.fitSize(label, w - Draw.S(24), px, { bold = true, max = Draw.px2size(px) })
    Draw.text(bb, label, x + w / 2, y + h / 2, { size = size, bold = true, align = "center", valign = "middle", color = fg })
    if opts.fn and style ~= "disabled" then Kit.hit(screen, x, y, w, h, opts.fn, opts.tag) end
end

--- Corner brackets around a box (the fork's ornament grammar).
function Kit.brackets(bb, x, y, w, h, arm, t)
    t = t or Draw.S(3)
    Draw.rect(bb, x, y, arm, t); Draw.rect(bb, x, y, t, arm)
    Draw.rect(bb, x + w - arm, y, arm, t); Draw.rect(bb, x + w - t, y, t, arm)
    Draw.rect(bb, x, y + h - t, arm, t); Draw.rect(bb, x, y + h - arm, t, arm)
    Draw.rect(bb, x + w - arm, y + h - t, arm, t); Draw.rect(bb, x + w - t, y + h - arm, t, arm)
end

--- Horizontal rule.
function Kit.rule(bb, x, y, w, t)
    Draw.rect(bb, x, y, w, t or Draw.S(3))
end

--- A filled triangle pointing right/left/up/down inside the box.
function Kit.triangle(bb, x, y, w, h, dir)
    if dir == "right" or dir == "left" then
        for i = 0, w - 1 do
            local frac = dir == "right" and (1 - i / w) or (i / w)
            local half = h * frac / 2
            Draw.rect(bb, x + i, y + h / 2 - half, 1, half * 2, Draw.BLACK)
        end
    else
        for j = 0, h - 1 do
            local frac = dir == "down" and (1 - j / h) or (j / h)
            local half = w * frac / 2
            Draw.rect(bb, x + w / 2 - half, y + j, half * 2, 1, Draw.BLACK)
        end
    end
end

return Kit
