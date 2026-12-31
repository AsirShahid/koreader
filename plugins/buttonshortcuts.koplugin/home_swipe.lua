--[[--
Home with a finger: a stroke up from the bottom edge of the screen (Asir, Dec 30, about the Libra: "Could there be a screen
gesture or something for the Home Screen too? Pressing the back/forward button together isn't as comfortable as just the
home button."). The same stroke goes home on his phone and his iPad.

It is a press of the Home button (Core.pressHome): it closes the menu or dialog on top, leaves a book or an app for the
shelf, and on the shelf goes to its top; twice opens the last book.

Its stage is "home" in CrossPlay's input router, after the lock and the touch switch and before the light's slides. A stroke
is Home when the finger

  * came down in the bottom EDGE_DP of the screen (10 mm), however the reader is held, but not in the left or right eighth:
    those are the light's slides;
  * went more up than sideways, from its first move on, and
  * lifted at least a tenth of the screen higher. Any speed. Going back down before lifting calls it off.

From the first move on nobody else gets the stroke. KOReader reports it on the way too ("pan"), and Kinda opens its page
browser on the first of those: it still does for a stroke that begins above the edge, in the bottom fifth of a book.

Left alone: the on-screen keyboard (a stroke up on a key types its second letter), a picture (a stroke moves it), the sleep
screen, and everything with two fingers.

On where the reader has no Home button (capability pair_is_home); the menu's row switches it on or off on any reader.
]]

local HomeSwipe = {
    EDGE_DP = 63, -- 10 mm
    SHARE = 0.1,  -- of the screen's height, from where it began to where it lifted
    stroke = nil, -- the stroke going on: { from = pos, ours = boolean }
}

local function screen() return require("device").screen end

--- On or off: his choice, or by default where there is no Home button.
function HomeSwipe.enabled(conf, has_cap)
    if conf.home_swipe ~= nil then return conf.home_swipe == true end
    return has_cap == true
end

--- Whether a stroke that began at `pos` and is now at dx, dy from there is on its way home.
local function begins(pos, dx, dy)
    if not pos or not pos.x then return false end
    local s = screen()
    local w, h = s:getWidth(), s:getHeight()
    return pos.y >= h - s:scaleByDPI(HomeSwipe.EDGE_DP) and pos.x >= w / 8 and pos.x < w * 7 / 8
        and dy < 0 and math.abs(dx) <= -dy
end

--- Whether it got there.
local function arrived(from, to)
    if not (from and to) then return false end
    local dx, dy = to.x - from.x, to.y - from.y
    return -dy >= HomeSwipe.SHARE * screen():getHeight() and math.abs(dx) <= -dy
end

--- Looks at one gesture. Returns whether it is this stroke's (and nobody else's), and whether it ended as Home.
-- `free` says whether what is on the screen lets the stroke be Home; it is asked once a stroke.
function HomeSwipe.take(ges, free)
    local kind, st = ges.ges, HomeSwipe.stroke
    if kind == "pan" then
        if not st then
            local rel = ges.relative or { x = 0, y = 0 }
            st = { from = ges.start_pos, ours = begins(ges.start_pos, rel.x, rel.y) and free() }
            HomeSwipe.stroke = st
        end
        return st.ours, false
    elseif kind == "swipe" or kind == "multiswipe" or kind == "pan_release" then
        HomeSwipe.stroke = nil
        if st then return st.ours, st.ours and arrived(st.from, kind == "pan_release" and ges.pos or ges.end_pos) end
        -- So quick that there was nothing on the way.
        local to = ges.end_pos
        if kind ~= "swipe" or not (ges.pos and to) then return false, false end
        local ours = begins(ges.pos, to.x - ges.pos.x, to.y - ges.pos.y) and free()
        return ours, ours and arrived(ges.pos, to)
    end
    -- A new touch, a tap, a hold, a second finger: whatever went on is over.
    HomeSwipe.stroke = nil
    return false, false
end

--- May the stroke be Home over these windows (UIManager's stack)?
function HomeSwipe.free(stack)
    local ImageViewer = package.loaded["ui/widget/imageviewer"]
    local on_top = true
    for i = #stack, 1, -1 do
        local w = stack[i].widget
        local name = type(w.name) == "string" and w.name or ""
        if name == "VirtualKeyboard" or name:find("^ScreenSaver") then return false end
        if on_top and not w.toast then
            if ImageViewer and getmetatable(w) == ImageViewer then return false end
            on_top = false
        end
    end
    return true
end

return HomeSwipe
