-- Colour in the games and apps (Asir, Dec 30: "We can also adjust the apps to have color as needed?"): a gray screen
-- gets the very grays it had, a colour one gets hues as bright as those grays, night mode keeps the hue, a move sends
-- the panel's colour refresh to the place that changed and nowhere else, and the help says what the screen shows.
--   KO_SCREEN_W=1264 KO_SCREEN_H=1680 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/app_colour_ui_test.lua <shots dir> 200
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Draw = require("shelf/lib/draw")
local Store = require("shelf/lib/store")
local UIManager = require("ui/uimanager")
local Screen = Device.screen

local function colour(on) G_reader_settings:saveSetting("color_rendering", on) end
local function level(c) return 0.299 * c.r + 0.587 * c.g + 0.114 * c.b end

-- What the panel is asked for: every refresh by its mode, with its place and whether it says there is colour.
local asked = {}
for _i, mode in ipairs({ "Full", "Partial", "FlashPartial", "UI", "FlashUI", "Fast", "A2" }) do
    local name = "refresh" .. mode .. "Imp"
    local real = Screen[name]
    if real then
        Screen[name] = function(self, x, y, w, h, d)
            asked[#asked + 1] = { mode = mode, x = x, y = y, w = w, h = h, colour = d and true or false }
            return real(self, x, y, w, h, d)
        end
    end
end
local function colourPasses()
    local n, last = 0, nil
    for _i, a in ipairs(asked) do if a.mode == "Partial" and a.colour then n, last = n + 1, a end end
    return n, last
end
local function list()
    local t = {}
    for _i, a in ipairs(asked) do t[#t + 1] = string.format("%s%s %sx%s", a.mode, a.colour and "+" or "", tostring(a.w), tostring(a.h)) end
    return table.concat(t, ", ")
end

--- Any pixel in the body with a hue.
local function hasHue()
    local bb = Screen.bb
    for y = 0, bb:getHeight() - 1, 6 do
        for x = 0, bb:getWidth() - 1, 6 do
            local c = bb:getPixel(x, y):getColorRGB32()
            if math.max(c.r, c.g, c.b) - math.min(c.r, c.g, c.b) > 24 then return true, x .. "," .. y end
        end
    end
    return false
end

local C4
local function dropIn(col)
    local L = C4:layout(C4:bodySize())
    H.tapBody(L.bx + (col - 0.5) * L.cell, L.by + L.cell * 3)
    return L
end

Store.clear("connectfour")
H.run({
    { 0.5, function()
        colour(false)
        H.check("gray screen: the gray itself comes back", Draw.ink("green", Draw.DARK) == Draw.DARK and rawequal(Draw.ink("red", Draw.BLACK, 0x60), Draw.BLACK))
        colour(true)
        local worst, at = 0, ""
        for name in pairs(Draw.HUES) do
            for _i, l in ipairs({ 0x40, 0x60, 0x88, 0xB0, 0xD8 }) do
                local off = math.abs(level(Draw.ink(name, Draw.BLACK, l)) - l)
                if off > worst then worst, at = off, name .. " " .. l end
            end
        end
        H.check("a hue is as bright as the gray it stands in for", worst <= 6, string.format("%.1f at %s", worst, at))
        -- One line of text (KOReader's own widget paints it gray whatever the colour).
        local function redText()
            local tmp = Blitbuffer.new(200, 100, Blitbuffer.TYPE_BBRGB32)
            tmp:fill(Draw.WHITE)
            Draw.text(tmp, "8", 40, 10, { size = 30, bold = true, color = Draw.ink("red", Draw.BLACK, 0x50) })
            local red, dark = 0, 0
            for y = 0, 99 do
                for x = 0, 199 do
                    local c = tmp:getPixel(x, y):getColorRGB32()
                    if c.r > c.g + 60 then red = red + 1 end
                    if c.r < 60 then dark = dark + 1 end
                end
            end
            tmp:free()
            return red, dark
        end
        local red, dark = redText()
        H.check("text takes the colour", red > 100 and dark == 0, red .. " red, " .. dark .. " dark")
        colour(false)
        red, dark = redText()
        H.check("... and stays black on a gray screen", red == 0 and dark > 100, red .. " red, " .. dark .. " dark")
        colour(true)
        -- Pictures (xkcd's originals): colour is seen, gray is not, and another part of one counts as a change.
        local pic = Blitbuffer.new(640, 480, Blitbuffer.TYPE_BBRGB32)
        pic:fill(Draw.WHITE)
        pic:paintRect(0, 0, 640, 40, Draw.GRAY)
        H.check("a gray picture has no colour", Draw.pictureHasColour(pic) == false)
        pic:paintRectRGB32(300, 200, 40, 40, Blitbuffer.ColorRGB32(200, 30, 30, 255))
        H.check("a red patch in it is seen", Draw.pictureHasColour(pic) == true)
        colour(false)
        H.check("... but not asked about on a gray screen", Draw.pictureHasColour(pic) == false)
        colour(true)
        pic:free()
        local one, two = {}, {}
        Draw.track = one
        Draw.picturePainted("7:0:0", 10, 20, 300, 400)
        Draw.track = two
        Draw.picturePainted("7:0:400", 10, 20, 300, 400)
        Draw.track = nil
        local box = Draw.changed(one, two)
        H.check("the next part of a picture is refreshed whole", box and box.x == 10 and box.y == 20 and box.w == 300 and box.h == 400)
        H.check("the same part is not refreshed again", Draw.changed(two, two) == nil)
        local day = Draw.ink("red", Draw.BLACK, 0x50)
        Screen.night_mode = true
        local night = Draw.ink("red", Draw.BLACK, 0x50)
        Screen.night_mode = false
        local seen = { 255 - night.r, 255 - night.g, 255 - night.b }
        H.check("night mode: red is seen as red", seen[1] > seen[2] + 60 and seen[1] > seen[3] + 60, table.concat(seen, ","))
        H.check("... and by day too", day.r > day.g + 60)
        for _i, d in ipairs(H.shelf():discover()) do
            local ok, S = pcall(require, "shelf/items/" .. d.id .. "/screen")
            if ok and type(S) == "table" and S.rules_colour then
                local missing
                for _j, pair in ipairs(S.rules_colour) do if not S.rules:find(pair[1], 1, true) then missing = pair[1] end end
                local text = S.rulesText(S)
                for _j, pair in ipairs(S.rules_colour) do if not text:find(pair[2], 1, true) then missing = pair[2] end end
                H.check(d.id .. ": the help speaks of the colours", missing == nil, missing)
                colour(false)
                H.check(d.id .. ": and of the grays on a gray screen", S.rulesText(S) == S.rules)
                colour(true)
            end
        end
    end },
    { 0.3, function()
        G_reader_settings:saveSetting("avoid_flashing_ui", true)
        asked = {}
        C4 = H.open("connectfour")
        C4.mode = "two"
    end },
    { 0.8, function()
        local n = colourPasses()
        H.check("opening shows the colour, with flashes avoided", n >= 1, list())
        H.check("the board has colour", hasHue())
        asked = {}
        C4.cursor = 3
        dropIn(3)
    end },
    { 0.8, function()
        local L = C4:layout(C4:bodySize())
        local n, last = colourPasses()
        H.check("a disc gets one colour refresh", n == 1, list())
        H.check("... of its own place, not the board", last and last.w <= 1.2 * L.cell and last.h <= 1.2 * L.cell, last and (last.w .. "x" .. last.h .. " cell " .. L.cell))
        H.check("the tap itself was quick", asked[1] and asked[1].mode == "UI", list())
        G_reader_settings:saveSetting("avoid_flashing_ui", false)
        asked = {}
        dropIn(4)
    end },
    { 0.8, function()
        local n = colourPasses()
        H.check("the same without that setting", n == 1, list())
        H.shot("colour-connectfour")
        asked = {}
        C4:refreshBody()
    end },
    { 0.6, function()
        H.check("a repaint that changes no colour asks for none", colourPasses() == 0, list())
        H.check("yellow and red are named", C4.status:find("Yellow", 1, true) ~= nil or C4.status:find("Red", 1, true) ~= nil, C4.status)
        colour(false)
        asked = {}
        C4:refreshBody()
    end },
    { 0.6, function()
        asked = {}
        dropIn(5)
    end },
    { 0.8, function()
        H.check("gray screen: no colour refresh at all", colourPasses() == 0, list())
        H.check("gray screen: nothing has a hue", not hasHue())
        H.check("gray screen: the paint keeps no list", Draw.track == nil and not C4.dithered)
        H.shot("gray-connectfour")
        colour(true)
        C4:close()
    end },
})
