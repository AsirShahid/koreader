-- UI test for Sign in headless KOReader.
--   KO_HOME_DIR=$(mktemp -d ...) tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/sign_ui_test.lua <shots dir> 240
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/sign/core")
local Device = require("device")
local SleepStatus = require("shelf/lib/sleepstatus")
local Store = require("shelf/lib/store")
local UIManager = require("ui/uimanager")
local Screen = Device.screen

Store.clear("sign")
SleepStatus.reset()

local S
-- 14 Dec 2026, 14:07 local time: BACK AT starts at 14:30.
local NOW = os.time{ year = 2026, month = 12, day = 14, hour = 14, min = 7, sec = 0 }
local clock = NOW

local function setClock(epoch) clock = epoch end
local function install(screen) screen.clock = function() return clock end end

local function twelve(on)
    G_reader_settings:saveSetting("twelve_hour_clock", on)
end

--- The menu button for `act` (and `index`), as body-local geometry.
local function button(act, index)
    local w, h = S:bodySize()
    for _i, b in ipairs(S:layout(w, h).buttons) do
        if b.act == act and (index == nil or b.index == index) then return b end
    end
end

local function tapButton(act, index)
    local b = button(act, index)
    if not b then H.check("button " .. act .. " exists", false) return false end
    H.tapBody(b.x + b.w / 2, b.y + b.h / 2)
    return true
end

-- Brightest and darkest of a region of what is on the screen now (0 black .. 255 white).
local function ink(x, y, w, h)
    local dark, light = 0, 0
    for yy = y, y + h - 1, 3 do
        for xx = x, x + w - 1, 3 do
            local v = Screen.bb:getPixel(xx, yy):getColor8().a
            if v < 100 then dark = dark + 1 else light = light + 1 end
        end
    end
    return dark, light
end

local function onSign()
    local up = S.sign_page ~= nil and H.top() == S.sign_page
    if up then S.sign_page:ensureRendered() end
    return up
end

local function pageLayout()
    S.sign_page:ensureRendered()
    return S.sign_page.layout
end

local function dialogInput(text)
    local dlg = H.top()
    H.check("an input dialog is open", dlg and dlg.setInputText ~= nil)
    dlg:setInputText(text)
    H.press("OK")
end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local found
        for _i, d in ipairs(shelf:items("apps")) do if d.id == "sign" then found = d end end
        H.check("Sign is listed under Apps", found ~= nil and found.title == "Sign")
        shelf:showFolder("apps")
    end },
    { 1, function()
        H.shot("sign-00-apps-shelf")
        H.closeDialogs()
        twelve(false)
        S = H.open("sign")
        install(S)
        H.check("screen opened", S and S.item_id == "sign")
        H.check("nothing on the sign yet", S.state.current.text == "")
        H.check("no sleep status before a sign is shown", SleepStatus.state().keep == nil)
        H.shot("sign-01-menu-empty")
    end },

    -- A dark preset -------------------------------------------------------------
    { 0.5, function()
        tapButton("preset", 1) -- BUSY
        H.check("BUSY: the sign page is on top", onSign())
        H.check("BUSY: it is dark", S.state.current.dark == true and S.state.current.text == "BUSY")
        H.check("BUSY: stamped with the time it was set", S.state.current.set_at == NOW)
        H.check("sleep status keeps the screen for 'sign'", SleepStatus.state().keep == "sign")
        H.check("sign page has no title bar (covers the screen)", S.sign_page.covers_fullscreen == true and S.sign_page.title_bar == nil)
        H.check("stamp text is SET 14:07 (24 h)", pageLayout().stamp == "SET 14:07", pageLayout().stamp)
        H.check("BUSY is one line", #pageLayout().lines == 1)
        H.shot("sign-02-dark-busy")
        local dk, lt = ink(5, 5, 60, 60)
        H.check("dark sign fills the corner with black", lt == 0 and dk > 0)
        dk, lt = ink(150, 500, 760, 400)
        H.check("the words are white on that black", lt > 200, lt)
    end },
    { 0.5, function()
        H.tap(500, 700) -- anywhere
        H.check("tap anywhere returns to the menu", H.top() == S and S.sign_page == nil)
        H.check("returning clears the sleep status", SleepStatus.state().keep == nil)
        H.check("menu shows what is on the sign", tostring(S.status):find("BUSY") ~= nil, S.status)
        H.shot("sign-03-menu-busy")
        local b = button("preset", 1)
        H.check("the BUSY tile is filled now", b and b.filled == true and not button("preset", 2).filled)
    end },

    -- A light preset ------------------------------------------------------------
    { 0.5, function()
        tapButton("preset", 4) -- OPEN TO TALK
        H.check("OPEN TO TALK: shown, light", onSign() and S.state.current.dark == false and S.state.current.text == "OPEN TO TALK")
        H.check("OPEN TO TALK: status kept", SleepStatus.state().keep == "sign")
        H.check("OPEN TO TALK wraps to two or three lines", #pageLayout().lines >= 2, #pageLayout().lines)
        H.shot("sign-04-light-open-to-talk")
        local dk, lt = ink(0, 0, 20, 20)
        H.check("light sign: bare white corner outside the frame", dk == 0 and lt > 0, dk)
        dk = ink(100, 700, 40, 40)
        H.check("light sign: a frame is drawn inside the edge", select(1, ink(20, 700, 40, 40)) > 0)
    end },
    { 0.5, function()
        H.key("Back")
        H.check("Back returns to the menu", H.top() == S and S.sign_page == nil)
        H.check("Back clears the sleep status", SleepStatus.state().keep == nil)
    end },

    -- BACK AT ---------------------------------------------------------------------
    { 0.5, function()
        tapButton("backat")
        H.check("BACK AT page open", S.page == "backat")
        H.check("stepper starts at the next quarter hour, 14:30", S.back_at == 14 * 60 + 30, S.back_at)
        H.shot("sign-05-backat-stepper")
        tapButton("p15"); H.check("+15 steps to 14:45", S.back_at == 14 * 60 + 45, S.back_at)
        tapButton("p60"); H.check("+1 H steps to 15:45", S.back_at == 15 * 60 + 45, S.back_at)
        tapButton("m15"); H.check("-15 steps to 15:30", S.back_at == 15 * 60 + 30, S.back_at)
        H.key("LPgFwd"); H.check("page button steps +15", S.back_at == 15 * 60 + 45, S.back_at)
        H.key("LPgBack"); H.check("page button steps -15", S.back_at == 15 * 60 + 30, S.back_at)
        S.back_at = 23 * 60 + 45
        tapButton("p15"); H.check("+15 wraps past midnight", S.back_at == 0, S.back_at)
        tapButton("m60"); H.check("-1 H wraps below midnight", S.back_at == 23 * 60, S.back_at)
        S.back_at = 15 * 60 + 30
        S:refreshBody()
    end },
    { 0.5, function()
        H.key("Back")
        H.check("Back leaves the stepper for the menu", S.page == "menu" and H.top() == S)
        tapButton("backat")
        H.check("stepper opens again at 14:30", S.back_at == 14 * 60 + 30)
        S.back_at = 15 * 60 + 30
        tapButton("cancel")
        H.check("CANCEL returns to the menu without a sign", S.page == "menu" and S.state.current.text == "OPEN TO TALK")
        tapButton("backat")
        S.back_at = 15 * 60 + 30
        tapButton("show")
        H.check("SHOW SIGN: BACK AT 15:30 (24 h)", onSign() and S.state.current.text == "BACK AT 15:30", S.state.current.text)
        H.check("BACK AT sign is light", S.state.current.dark == false)
        H.shot("sign-06-backat-sign")
        H.tap(300, 300)
        H.check("tap returns", H.top() == S)
        H.check("the BACK AT tile is filled", button("backat").filled == true)
    end },
    { 0.5, function()
        -- 12-hour clock, and no trusted clock.
        twelve(true)
        S.layout_cache = nil
        tapButton("backat")
        H.check("12 h: stepper starts at 14:30", S.back_at == 14 * 60 + 30)
        H.shot("sign-07-backat-12h")
        tapButton("show")
        H.check("12 h: BACK AT 2:30 PM", S.state.current.text == "BACK AT 2:30 PM", S.state.current.text)
        H.check("12 h: stamp SET 2:07 PM", pageLayout().stamp == "SET 2:07 PM", pageLayout().stamp)
        H.tap(300, 300)
        setClock(0)
        tapButton("backat")
        H.check("no trusted clock: the stepper starts at noon", S.back_at == 12 * 60, S.back_at)
        tapButton("show")
        H.check("no trusted clock: BACK AT 12:00 PM", S.state.current.text == "BACK AT 12:00 PM", S.state.current.text)
        H.check("no trusted clock: nothing stamped", S.state.current.set_at == 0 and pageLayout().stamp == nil)
        H.shot("sign-08-no-stamp")
        H.tap(300, 300)
        setClock(NOW)
        twelve(false)
    end },

    -- Custom text -----------------------------------------------------------------
    { 0.5, function()
        tapButton("custom")
    end },
    { 0.8, function()
        H.check("CUSTOM SIGN opens KOReader's input dialog", H.top() ~= S and H.top().setInputText ~= nil)
        H.shot("sign-09-custom-dialog")
        dialogInput("lunch   caf\u{e9}   time \u{20ac}")
    end },
    { 0.5, function()
        H.check("custom text normalised: capitals, non-ASCII dropped, spaces collapsed", S.state.current.text == "LUNCH CAF TIME",
            S.state.current.text)
        H.check("custom sign shown, light", onSign() and S.state.current.dark == false)
        H.check("custom sign is a recent", S.state.recent[1] == "LUNCH CAF TIME")
        H.shot("sign-10-custom-sign")
        H.tap(300, 300)
        H.check("back at the menu", H.top() == S)
        H.check("the CUSTOM SIGN tile is filled", button("custom").filled == true)
        tapButton("custom")
    end },
    { 0.8, function()
        dialogInput("on holiday until the first of june")
    end },
    { 0.5, function()
        H.check("long custom text cut after the last whole word", S.state.current.text == "ON HOLIDAY UNTIL THE FIRST OF", S.state.current.text)
        local UIM = require("ui/uimanager")
        local told
        for _i, e in ipairs(UIM._window_stack) do
            local t = e.widget and e.widget.text
            if type(t) == "string" and t:find("32 characters", 1, true) and t:find("FIRST OF", 1, true) then told = e.widget end
        end
        H.check("... and a message says what it reads now", told ~= nil)
        if told then UIM:close(told) end
        H.check("... over the sign, which stays up", onSign())
        local L = pageLayout()
        H.check("long text wraps to several lines", #L.lines >= 3, #L.lines)
        local widest = 0
        for _i, line in ipairs(L.lines) do widest = math.max(widest, S.sign_page:widthAt(L.size, line)) end
        H.check("every line fits the page", widest <= 1072 - 2 * L.pad, widest)
        H.check("the lines rebuild the text", table.concat(L.lines, " ") == S.state.current.text)
        H.shot("sign-11-long-custom")
        H.tap(300, 300)
        tapButton("custom")
    end },
    { 0.8, function()
        dialogInput("   \u{e9}\u{e9}   ")
    end },
    { 0.5, function()
        H.check("nothing printable: a message, no sign", not onSign() and S.state.current.text == "ON HOLIDAY UNTIL THE FIRST OF")
        H.closeDialogs()
        -- a repeated text moves to the front, no duplicate
        tapButton("recent", 2)
        H.check("a recent shows its text", onSign() and S.state.current.text == "LUNCH CAF TIME", S.state.current.text)
        H.check("recent moved to the front, no duplicates",
            S.state.recent[1] == "LUNCH CAF TIME" and S.state.recent[2] == "ON HOLIDAY UNTIL THE FIRST OF" and S.state.recent[3] == "")
        H.tap(300, 300)
        H.shot("sign-12-menu-recents")
    end },

    -- Sleep notes -----------------------------------------------------------------
    { 0.5, function()
        local owner = SleepStatus.lockOwner()
        local want = {
            crossplay = "Press the power button to lock. The sign stays on the screen.",
            firmware = "PocketBook's lock picture covers the sign. To keep it, turn on CrossPlay > Start straight into KOReader.",
            koreader = "The sign stays on the screen while the reader sleeps.",
        }
        H.check("note matches lockOwner() (" .. owner .. ")", S:sleepNote() == want[owner])
        -- Each owner in turn.
        local saved_lock = package.loaded["verta_lock"]
        local saved_pb = Device.isPocketBook
        package.loaded["verta_lock"] = { device = {} }
        H.check("owner crossplay", SleepStatus.lockOwner() == "crossplay" and S:sleepNote() == want.crossplay)
        S.layout_cache = nil
        S:refreshBody(); H.shot("sign-13-note-crossplay")
        package.loaded["verta_lock"] = nil
        Device.isPocketBook = function() return true end
        H.check("owner firmware", SleepStatus.lockOwner() == "firmware" and S:sleepNote() == want.firmware)
        S.layout_cache = nil
        S:refreshBody(); H.shot("sign-14-note-firmware")
        Device.isPocketBook = function() return false end
        H.check("owner koreader", SleepStatus.lockOwner() == "koreader" and S:sleepNote() == want.koreader)
        S.layout_cache = nil
        package.loaded["verta_lock"] = saved_lock
        Device.isPocketBook = saved_pb
        S.layout_cache = nil
    end },

    -- Turned signs ------------------------------------------------------------------
    { 0.5, function()
        tapButton("turn")
        H.check("TURN steps to landscape", S.state.turn == Core.TURN_LANDSCAPE and button("turn").label == "TURN: LANDSCAPE", button("turn").label)
        H.check("the menu stays upright", S.dimen.w == 1072 and S.dimen.h == 1448 and Screen:getWidth() == 1072)
        H.shot("sign-15-menu-turn-landscape")
        tapButton("preset", 1) -- BUSY, dark
        H.check("landscape sign page is shown", onSign() and S.sign_page.sign.turn == Core.TURN_LANDSCAPE)
        H.check("KOReader's own screen rotation is untouched", Screen:getWidth() == 1072 and Screen:getHeight() == 1448 and Screen:getRotationMode() == 0,
            Screen:getRotationMode())
        local L = pageLayout()
        H.check("landscape layout is 1448 wide: fits wider text", S.sign_page.picture:getWidth() == 1072 and S.sign_page.picture:getHeight() == 1448)
        H.shot("sign-16-landscape-busy")
        -- Upright, the stamp is bottom-left in this turn; turned a quarter clockwise that is the top-left of the
        -- screen, in a narrow band (the sign's bottom edge) that the words never reach.
        local _d, lt = ink(60, 60, 40, 360)
        H.check("landscape: the stamp lands at the screen's top-left", lt > 20, lt)
        _d, lt = ink(60, 600, 40, 800)
        H.check("landscape: the rest of that band is bare", lt == 0, lt)
        H.tap(300, 300)
        H.check("tap returns to the upright menu", H.top() == S and Screen:getWidth() == 1072)
    end },
    { 0.5, function()
        tapButton("turn")
        H.check("TURN steps to upside down", S.state.turn == Core.TURN_PORTRAIT_FLIPPED)
        tapButton("preset", 5) -- AWAY, light
        H.check("upside down sign page is shown", onSign() and S.sign_page.sign.turn == Core.TURN_PORTRAIT_FLIPPED)
        H.shot("sign-17-upside-down-away")
        -- Upright the stamp is bottom-right; turned half a turn it is top-left.
        local dk = ink(70, 70, 300, 120)
        H.check("upside down: the stamp is at the screen's top-left", dk > 20, dk)
        dk = ink(702, 1258, 300, 120)
        H.check("upside down: nothing at the bottom-right", dk == 0, dk)
        H.tap(300, 300)
        tapButton("turn")
        H.check("TURN steps to landscape 180", S.state.turn == Core.TURN_LANDSCAPE_FLIPPED)
        tapButton("preset", 2) -- MEETING, dark
        H.shot("sign-18-landscape-180-meeting")
        H.check("landscape 180 shown", onSign())
        -- Upright the stamp is bottom-right; a quarter turn counter-clockwise puts it at the screen's top-right.
        local _d, lt = ink(970, 60, 50, 360)
        H.check("landscape 180: the stamp is at the screen's top-right", lt > 20, lt)
        _d, lt = ink(970, 600, 50, 800)
        H.check("landscape 180: the rest of that band is bare", lt == 0, lt)
        H.tap(300, 300)
        tapButton("turn")
        H.check("TURN wraps back to portrait", S.state.turn == Core.TURN_PORTRAIT)
        tapButton("turn"); -- leave it landscape for the reopen check
        H.check("landscape again", S.state.turn == Core.TURN_LANDSCAPE)
    end },

    -- Close, reopen ---------------------------------------------------------------------
    { 0.5, function()
        tapButton("preset", 3) -- ON CALL, so the saved sign is a dark preset
        H.check("ON CALL shown", onSign())
        -- Closing the app with the sign page open ends the keep too.
        S:close()
    end },
    { 0.8, function()
        H.check("closing the app closes the sign page", S.sign_page == nil)
        H.check("closing the app clears the sleep status", SleepStatus.state().keep == nil)
        local saved = Store.load("sign")
        H.check("state saved", saved and saved.text == "ON CALL" and saved.dark == true and saved.turn == Core.TURN_LANDSCAPE
            and saved.recent[1] == "LUNCH CAF TIME" and saved.recent[2] == "ON HOLIDAY UNTIL THE FIRST OF", saved and saved.text)
        S = H.open("sign")
        install(S)
        H.check("reopened: the sign is restored", S.state.current.text == "ON CALL" and S.state.current.dark == true)
        H.check("reopened: the turn is restored", S.state.turn == Core.TURN_LANDSCAPE)
        H.check("reopened: recents are restored", S.state.recent[1] == "LUNCH CAF TIME" and S.state.recent[2] == "ON HOLIDAY UNTIL THE FIRST OF")
        H.check("reopened: on the menu, status clear", S.page == "menu" and SleepStatus.state().keep == nil)
        H.check("reopened: ON CALL tile is filled", button("preset", 3).filled == true)
        H.shot("sign-19-reopened")
        S:close()
    end },
    { 0.8, function()
        H.check("closing the menu leaves no sleep status", SleepStatus.state().keep == nil)
        -- A damaged save starts with an empty sign instead of failing.
        Store.save("sign", { turn = 9, dark = "yes", text = 5 })
        S = H.open("sign")
        install(S)
        H.check("damaged save: opens with an empty sign", S.state.current.text == "" and S.state.turn == 0 and S.page == "menu")
        H.shot("sign-20-damaged-save")
        S:close()
    end },
    { 0.5, function()
        -- Hand-edited text is put through normalise on load.
        Store.save("sign", { turn = 0, dark = false, set_at = 0, text = "busy \u{e9}  now", recent = { "lunch", "", "" } })
        S = H.open("sign")
        install(S)
        H.check("loaded text goes back through normalise", S.state.current.text == "BUSY NOW" and S.state.recent[1] == "LUNCH")
        S:close()
    end },
    { 0.5, function()
        H.check("end: no sleep status left", SleepStatus.state().keep == nil)
        Store.clear("sign")
    end },
})
