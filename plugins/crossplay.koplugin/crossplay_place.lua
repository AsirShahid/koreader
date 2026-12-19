--[[--
A look elsewhere in the book that keeps the reader's place: what the search (crossplay_search.lua) and the
bookmarks (crossplay_bookmarks.lua) have in common.

Both show a list first and turn no page until a row is tapped, and the reader's own place is a row in that list.
The page of a row comes with a bar that is kept clear of what the row points at:
        ‹ Previous | 3 of 38 · List | Next ›
        Back to page N | Stay here
The page buttons step. Every way out is named: "Back to page N" returns and leaves no trace; "Stay here" (and a
tap outside the bar, Back or Home) keeps the new page, says how to return ("Swipe right to go back to page N.")
and keeps the old place in KOReader's location history, which is what that swipe uses.

A visit is a table its owner keeps for one open book. The owner sets:
    ui          the ReaderUI
    tag         its name in the log ("SEARCH", "BOOKMARKS")
    bar_name    the bar's widget name
    words       { first = "That was the first result.", last = "That was the last result." }
    count()     how many items there are to step through
    show(k)     turns the book to item k (calling Place.leaving first) and sets `index`
    boxes(k)    the rectangles of item k on the screen, or nil when it has none
    on_top(h)   optional: the owner's own answer to "does a bar h high go at the top?"
    relist()    shows the list again (the bar's middle button)
    close()     closes the owner's windows
    clear()     optional: takes the owner's marks off the page
    done()      forgets the visit (after "Back to page N" or "Stay here")
and Place keeps:
    active      between the first window and the last way out (set by the owner when it begins)
    origin      where the reader was: { page, xp (a reflowable book), label }
    moved       an item has been shown, so the book may no longer be on the origin's page
    pushed      the entry this visit put in KOReader's location history (taken out again by "Back to page N")
    index       the item on screen
    bar         the bar while it is up; bar_on_top: where it sits
]]
local Blitbuffer = require("ffi/blitbuffer")
local ButtonDialog = require("ui/widget/buttondialog")
local ButtonTable = require("ui/widget/buttontable")
local Device = require("device")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local Menu = require("ui/widget/menu")
local Notification = require("ui/widget/notification")
local Size = require("ui/size")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local Screen = Device.screen

local Place = {
    MARKER = "\u{25CF}  ", -- before "Your place" in a list
    BACK = "\u{21A9} ", -- before "Back to page N"
}

--- Where the book is now: page number, the label KOReader shows for that page, and the xpointer of its top.
function Place.here(ui)
    local page = ui:getCurrentPage()
    local xp = ui.rolling and ui.document:getXPointer() or nil
    local label = page
    if ui.annotation and ui.annotation.getPageRef then
        local ok, ref = pcall(ui.annotation.getPageRef, ui.annotation, xp or page, page)
        if ok and ref then label = ref end
    end
    return { page = page, xp = xp, label = tostring(label) }
end

function Place.shown(widget)
    if not widget then return false end
    for _i, entry in ipairs(UIManager._window_stack) do
        if entry.widget == widget then return true end
    end
    return false
end

--- The first `max` characters of `text`, with "…" when there were more.
function Place.shorten(text, max)
    max = max or 28
    local out, n = {}, 0
    for ch in tostring(text):gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        n = n + 1
        if n > max then
            out[#out + 1] = "…"
            break
        end
        out[#out + 1] = ch
    end
    return table.concat(out)
end

----------------------------------------------------------------------------------------------------
-- Leaving the reader's place, and the ways out
----------------------------------------------------------------------------------------------------

--- Before the first turn of a visit: the starting page goes into KOReader's location history, once.
function Place.leaving(v)
    if v.moved then return end
    v.pushed = v.ui.link:getCurrentLocation()
    v.ui.link:addCurrentLocationToStack(v.pushed)
    v.moved = true
end

--- Is the book away from the page the visit started on? A reflowable book is asked by position: after a turn of
-- the reader KOReader numbers its pages anew as they are visited, so two different pages can carry one number
-- for a while, and the same page two.
function Place.away(v)
    if not (v.moved and v.origin) then return false end
    local ui = v.ui
    if ui.rolling and v.origin.xp then
        return ui.document:getXPointer() ~= v.origin.xp
    end
    return ui:getCurrentPage() ~= v.origin.page
end

--- Back to the page the visit started on. Nothing of it is left behind.
function Place.back(v)
    local ui = v.ui
    v.close()
    if v.clear then v.clear() end
    if v.active and v.moved and v.origin then
        if ui.rolling then
            ui.rolling:onGotoXPointer(v.origin.xp)
        else
            ui.paging:onGotoPage(v.origin.page)
        end
        local stack = ui.link and ui.link.location_stack
        if v.pushed and stack and stack[#stack] == v.pushed then
            ui.link:popFromLocationStack()
        end
        logger.info("CrossPlay " .. v.tag .. ": back to the page it started on")
    end
    v.done()
    return true
end

--- Leave the visit on the page it is showing. The old place stays one swipe away, and the reader is told.
function Place.stay(v)
    local ui = v.ui
    v.close()
    if v.clear then v.clear() end
    if v.active and v.moved and v.origin then
        local stack = ui.link and ui.link.location_stack
        if not Place.away(v) then
            -- What was shown is on the page the reader was already on: nothing to go back to.
            if v.pushed and stack and stack[#stack] == v.pushed then ui.link:popFromLocationStack() end
        else
            local text
            if G_reader_settings:isTrue("swipe_to_go_back") then
                text = T(_("Swipe right to go back to page %1."), v.origin.label)
            else
                text = T(_("Page %1 is kept: Go back to previous location, in the menu."), v.origin.label)
            end
            UIManager:show(Notification:new{ text = text, timeout = 4 })
            logger.info("CrossPlay " .. v.tag .. ": stayed on the page shown; the starting page is in the location history")
        end
    end
    v.done()
    return true
end

--- The button that names the way back, for a bar or the row under a list.
function Place.backButton(v)
    return {
        id = "back",
        text = Place.BACK .. T(_("Back to page %1"), v.origin.label),
        callback = function() Place.back(v) end,
    }
end

----------------------------------------------------------------------------------------------------
-- The bar on the page of an item
----------------------------------------------------------------------------------------------------

--- Room left under the bar when it sits at the bottom: the status bar stays readable, and the Verta's bezel
-- hides the screen's last few pixels.
function Place.bottomGap(ui)
    local gap = Size.padding.large
    local footer = ui.view and ui.view.footer
    if footer and ui.view.footer_visible and footer.getHeight then
        local ok, h = pcall(footer.getHeight, footer)
        if ok and type(h) == "number" then gap = gap + h end
    end
    return gap
end

--- True when a bar `bar_h` high at the bottom would cover the item on screen (or come within a line of it).
function Place.barOnTop(v, bar_h)
    local boxes = v.index and v.boxes and v.boxes(v.index)
    if not boxes then return false end
    local limit = Screen:getHeight() - Place.bottomGap(v.ui) - bar_h - Screen:scaleBySize(24)
    for _i, box in ipairs(boxes) do
        if box.y + box.h > limit then return true end
    end
    return false
end

function Place.showBar(v)
    local n = v.count()
    local dialog
    local function onTop(bar_h)
        if v.on_top then return v.on_top(bar_h) end
        return Place.barOnTop(v, bar_h)
    end
    local function counter() return T(_("%1 of %2 · List"), v.index, n) end
    local function dock()
        -- (after the first paint: the dialog's own position minus what it was moved by is where it is drawn from)
        local movable = dialog.movable
        if not (movable and movable.dimen) then return end
        local on_top = onTop(movable.dimen.h)
        if on_top == v.bar_on_top then return end
        v.bar_on_top = on_top
        local off = movable:getMovedOffset()
        local base_y = movable.dimen.y - off.y
        local top = on_top and Size.padding.large or (Screen:getHeight() - Place.bottomGap(v.ui) - movable.dimen.h)
        movable:setMovedOffset(Geom:new{ x = off.x, y = top - base_y })
    end
    local function step(d)
        local k = v.index + d
        if k < 1 or k > n then
            UIManager:show(Notification:new{ text = d > 0 and v.words.last or v.words.first })
            return true
        end
        v.show(k)
        local prev, nxt, mid = dialog:getButtonById("prev"), dialog:getButtonById("next"), dialog:getButtonById("counter")
        if prev and prev.enabled ~= (k > 1) then prev:enableDisable(k > 1) end
        if nxt and nxt.enabled ~= (k < n) then nxt:enableDisable(k < n) end
        if mid then mid:setText(counter(), mid.width) end
        dock()
        UIManager:setDirty("all", "ui")
        return true
    end
    dialog = ButtonDialog:new{
        name = v.bar_name,
        buttons = {
            {
                { id = "prev", text = "‹ " .. _("Previous"), enabled = v.index > 1, callback = function() step(-1) end },
                {
                    id = "counter",
                    text = counter(),
                    callback = function()
                        v.bar = nil
                        UIManager:close(dialog)
                        v.relist()
                    end,
                },
                { id = "next", text = _("Next") .. " ›", enabled = v.index < n, callback = function() step(1) end },
            },
            {
                Place.backButton(v),
                { id = "stay", text = _("Stay here"), callback = function() Place.stay(v) end },
            },
        },
        -- Where it is first drawn: at the bottom, above the status bar; at the top when the item is down there.
        anchor = function()
            local movable = dialog and dialog.movable
            local h = movable and movable.dimen and movable.dimen.h or 0
            v.bar_on_top = onTop(h)
            if v.bar_on_top then
                return { y = Size.padding.large }, true
            end
            return { y = Screen:getHeight() - Place.bottomGap(v.ui) }
        end,
        -- A tap outside the bar, Back, Menu or Home: the visit ends on this page, and says how to return.
        tap_close_callback = function()
            v.bar = nil
            Place.stay(v)
        end,
    }
    if Device:hasKeys() then
        dialog.key_events.CrossPlayPlaceNext = { { Device.input.group.PgFwd } }
        dialog.key_events.CrossPlayPlacePrev = { { Device.input.group.PgBack } }
        dialog.onCrossPlayPlaceNext = function() return step(1) end
        dialog.onCrossPlayPlacePrev = function() return step(-1) end
    end
    dialog.crossplay_step = step
    v.bar = dialog
    UIManager:show(dialog)
    return dialog
end

----------------------------------------------------------------------------------------------------
-- The list: KOReader's Menu over the whole screen, with one row of buttons kept under it
----------------------------------------------------------------------------------------------------

Place.List = InputContainer:extend{
    name = "crossplay_place_list",
    covers_fullscreen = true,
    buttons = nil, -- the row of buttons under the list
    menu_args = nil, -- what KOReader's Menu is made with (title, subtitle, item_table, ...)
    focus = nil, -- the row the list opens on
    on_gone = nil, -- the list is about to close
    on_choice = nil, -- a row was tapped: on_choice(row)
    on_close = nil, -- closed without a choice (the X, Back, Home)
}

function Place.List:init()
    local W, H = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = W, h = H }
    self.bar = ButtonTable:new{ width = W, buttons = { self.buttons }, zero_sep = true, show_parent = self }
    local rule = LineWidget:new{ background = Blitbuffer.COLOR_BLACK, dimen = Geom:new{ w = W, h = Size.line.thick } }
    -- The Verta's bezel hides the last pixels of the screen: the buttons end a little above it.
    local foot = LineWidget:new{ background = Blitbuffer.COLOR_WHITE, dimen = Geom:new{ w = W, h = Size.padding.default } }
    local bar_h = self.bar:getSize().h + rule:getSize().h + foot:getSize().h
    local args = {
        width = W,
        height = H - bar_h,
        multilines_forced = true, -- so a row's bold words are always in bold
        is_borderless = true,
        is_popout = false,
        is_enable_shortcut = false,
        title_bar_fm_style = true,
        show_parent = self,
        onMenuChoice = function(_menu, item)
            self.chosen = item
        end,
        -- After a tap on a row, and for the X, Back and Home.
        close_callback = function()
            local chosen = self.chosen
            self.chosen = nil
            if self.on_gone then self.on_gone() end
            UIManager:close(self)
            if chosen then return self.on_choice(chosen) end
            return self.on_close()
        end,
    }
    for key, value in pairs(self.menu_args) do args[key] = value end
    self.menu = Menu:new(args)
    self.menu:switchItemTable(nil, args.item_table, self.focus)
    self[1] = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = 0,
        padding = 0,
        margin = 0,
        VerticalGroup:new{ align = "left", self.menu, rule, self.bar, foot },
    }
end

function Place.List:onShow()
    UIManager:setDirty(self, "ui")
    return true
end

function Place.List:onCloseWidget()
    UIManager:setDirty(nil, "ui")
end

return Place
