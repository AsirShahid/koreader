--[[--
Jaipur art: the six goods, the camel and the bonus mark, as SVG rendered by KOReader at whatever size is asked.
The files in art/ are copies of the marks the C++ app uses (see tools/crossplay/shelf/gen/jaipur/make_art.py).

    Art.paint(bb, "diamond", cx, cy, size)   -- centred on (cx, cy), fitted into size x size; false if it failed
]]

local ImageWidget = require("ui/widget/imagewidget")
local logger = require("logger")

local Art = {}

local dir = (debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or ".") .. "/art/"
local cache = {}

local function widgetFor(name, size)
    local key = name .. "|" .. size
    local w = cache[key]
    if w == nil then
        local ok, res = pcall(function()
            local iw = ImageWidget:new{ file = dir .. name .. ".svg", width = size, height = size, alpha = true, original_in_nightmode = false }
            iw:getSize() -- renders now so a bad file fails here
            return iw
        end)
        if ok and res then
            w = res
        else
            logger.err("jaipur: could not render", name, res)
            w = false
        end
        cache[key] = w
    end
    return w
end

function Art.paint(bb, name, cx, cy, size)
    size = math.max(8, math.floor(size))
    local w = widgetFor(name, size)
    if not w then return false end
    local ok, err = pcall(w.paintTo, w, bb, math.floor(cx - size / 2), math.floor(cy - size / 2))
    if not ok then
        logger.err("jaipur: paint failed", name, err)
        cache[name .. "|" .. size] = false
        return false
    end
    return true
end

--- Drops cached renderings (after a screen size change).
function Art.clear()
    for _k, w in pairs(cache) do
        if w and w.free then pcall(w.free, w) end
    end
    cache = {}
end

return Art
