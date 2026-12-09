--[[--
Wordle keyboard geometry, kept apart from drawing so a test can tap the centre of every key.
Pure Lua. Coordinates are body-local pixels.

Row 3 opens with ENTER and ends with DEL, each 1.5 keys wide, like the C++ layout.
]]

local Core = require("shelf/items/wordle/core")

local Layout = {}

Layout.ENTER = "ENTER"
Layout.DELETE = "DEL"

--- The keyboard for a body `w` wide whose first key row starts at `top`.
function Layout.keyboard(w, top, key_h, gap, margin)
    local k = { top = top, keyH = key_h, gap = gap, rowLeft = {} }
    local inner = w - 2 * margin
    k.keyW = math.floor((inner - 9 * gap) / 10)
    k.wide = math.floor(k.keyW * 3 / 2 + gap / 2)
    for row = 1, 3 do
        local n = #Core.KEY_ROWS[row]
        local width = n * k.keyW + (n - 1) * gap + (row == 3 and 2 * (k.wide + gap) or 0)
        k.rowLeft[row] = math.floor((w - width) / 2)
    end
    k.height = 3 * key_h + 2 * gap
    return k
end

--- { x, y, w, h } of letter `index` (1-based) in `row` (1..3).
function Layout.keyRect(k, row, index)
    local start = k.rowLeft[row] + (row == 3 and (k.wide + k.gap) or 0)
    return { x = start + (index - 1) * (k.keyW + k.gap), y = k.top + (row - 1) * (k.keyH + k.gap), w = k.keyW, h = k.keyH }
end

function Layout.enterRect(k)
    return { x = k.rowLeft[3], y = k.top + 2 * (k.keyH + k.gap), w = k.wide, h = k.keyH }
end

function Layout.deleteRect(k)
    local last = Layout.keyRect(k, 3, #Core.KEY_ROWS[3])
    return { x = last.x + last.w + k.gap, y = last.y, w = k.wide, h = k.keyH }
end

local function inside(r, x, y) return x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h end

--- What a tap at (x, y) hits: a letter "A".."Z", "ENTER", "DEL", or nil.
function Layout.keyAt(k, x, y)
    if not k or k.keyW <= 0 then return nil end
    if inside(Layout.enterRect(k), x, y) then return Layout.ENTER end
    if inside(Layout.deleteRect(k), x, y) then return Layout.DELETE end
    for row = 1, 3 do
        local letters = Core.KEY_ROWS[row]
        for i = 1, #letters do
            if inside(Layout.keyRect(k, row, i), x, y) then return letters:sub(i, i) end
        end
    end
    return nil
end

return Layout
