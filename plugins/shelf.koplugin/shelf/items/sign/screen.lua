--[[--
Sign: a full-screen sign for a desk or a door. Port of CrossPlay's SignActivity (v1.16.3).

The menu: BUSY, MEETING, ON CALL, OPEN TO TALK, AWAY, BACK AT (a time stepper) and CUSTOM SIGN (your own
words, typed in KOReader's keyboard), the last three custom texts, and a chip that turns the sign page. The
tile for what is on the sign now is filled. Choosing one opens the sign page (shelf/items/sign/page.lua): the
text as large as it fits, white on black for the "do not disturb" signs, with a small "SET 9:42 AM" stamp. The
panel holds the picture while the reader sleeps (see the note under the tiles, which depends on who draws the
sleep screen on this reader).
]]

local Core = require("shelf/items/sign/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local SignPage = require("shelf/items/sign/page")
local SleepStatus = require("shelf/lib/sleepstatus")
local Store = require("shelf/lib/store")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local T = require("ffi/util").template

local S = Draw.S

local Sign = GameScreen:extend{
    item_id = "sign",
    title = _("Sign"),
    rules = _([[Sign fills the whole screen with a few words, for your desk or your door.

Tap BUSY, MEETING, ON CALL, OPEN TO TALK or AWAY. BUSY, MEETING and ON CALL are white on black. BACK AT lets you pick a time with the + and - buttons (the stepper starts at the next quarter hour). CUSTOM SIGN opens the keyboard: signs are capitals, and anything that is not a letter, number or punctuation mark is left out. A sign holds up to 32 characters. Your last three custom signs are kept under RECENT.

The small SET time in the corner says when you put the sign up.

TURN changes how the sign page is turned: portrait, landscape, upside down or landscape the other way. The menu always stays upright.

Tap anywhere on the sign, or press Back, to return to this menu.

The e-ink screen holds the picture with the reader asleep. The note under the tiles says what to do on this reader.]]),
}

-- What the reader does when it sleeps, by who draws the sleep screen (SleepStatus.lockOwner()).
local SLEEP_NOTES = {
    crossplay = _("Press the power button to lock. The sign stays on the screen."),
    firmware = _("PocketBook's lock picture covers the sign. To keep it, turn on CrossPlay > Start straight into KOReader."),
    koreader = _("The sign stays on the screen while the reader sleeps."),
}

function Sign:setup()
    local saved = Store.load(self.item_id)
    self.state = Core.fromSaved(saved) or Core.newState() -- a damaged save starts with an empty sign
    self.page = "menu"                                      -- "menu" | "backat"
    self.back_at = 12 * 60
    self.status = self:menuStatus()
end

function Sign:save()
    Store.save(self.item_id, Core.toSaved(self.state))
end

--- The time source. Tests replace it.
function Sign.clock() return os.time() end

function Sign:twelveHour()
    return G_reader_settings ~= nil and G_reader_settings:isTrue("twelve_hour_clock") or false
end

--- epoch, hour, minute when the clock can be trusted, else nil.
function Sign:localNow()
    local epoch = self.clock()
    if not Core.clockTrusted(epoch) then return nil end
    local t = os.date("*t", epoch)
    return epoch, t.hour, t.min
end

function Sign:menuStatus()
    local text = self.state.current.text
    if text == "" then return _("Pick a sign") end
    return _("On the sign now: ") .. text
end

function Sign:sleepNote()
    return SLEEP_NOTES[SleepStatus.lockOwner()] or SLEEP_NOTES.koreader
end

-- Behaviour ---------------------------------------------------------------------

--- Puts `text` on the sign (normalised), saves, and opens the sign page.
function Sign:showSign(text, dark)
    local clean = Core.normalise(text)
    if clean == "" then return false end
    local cur = self.state.current
    cur.text, cur.dark = clean, dark and true or false
    local epoch = self:localNow()
    cur.set_at = epoch or 0
    self:save()
    self.page = "menu"
    self.layout_cache = nil
    -- No repaint now: the sign page is about to cover the menu, which is painted afresh when it returns.
    self.status = self:menuStatus()
    self.title_bar:setSubTitle(self.status, true)
    self.sign_page = SignPage:new{
        sign = { text = cur.text, dark = cur.dark, set_at = cur.set_at, turn = self.state.turn },
        twelve_hour = self:twelveHour(),
        on_close = function() self.sign_page = nil end,
    }
    UIManager:show(self.sign_page, "full")
    return true
end

function Sign:openCustom()
    self:input(_("Custom sign"), "", function(text)
        local clean, cut = Core.fitText(text)
        if clean == "" then
            self:message(_("Nothing to show. Use letters, numbers or punctuation."))
            return
        end
        Core.rememberCustom(self.state, clean)
        self:showSign(clean, false)
        if cut then
            self:message(T(_("A sign holds up to %1 characters, so it reads:\n%2"), Core.MAX_TEXT, clean), 4)
        end
    end, _("Up to 32 characters"))
end

function Sign:openBackAt()
    local _epoch, hour, minute = self:localNow()
    self.back_at = Core.defaultBackAt(hour ~= nil, hour or 0, minute or 0)
    self.page = "backat"
    self.layout_cache = nil
    self:setStatus(_("Pick the time you will be back"))
end

function Sign:closeBackAt()
    self.page = "menu"
    self.layout_cache = nil
    self:setStatus(self:menuStatus())
end

function Sign:stepBackAt(minutes)
    self.back_at = Core.wrapMinutes(self.back_at + minutes)
end

--- A tap on button `b`. Returns true when the body needs repainting.
function Sign:press(b)
    local act = b.act
    if act == "preset" then
        local p = Core.PRESETS[b.index]
        self:showSign(p.text, p.dark)
    elseif act == "recent" then
        -- Shown from a copy: rememberCustom reorders the list it came from.
        local text = self.state.recent[b.index]
        Core.rememberCustom(self.state, text)
        self:showSign(text, false)
    elseif act == "backat" then
        self:openBackAt()
    elseif act == "custom" then
        self:openCustom()
    elseif act == "turn" then
        self.state.turn = Core.nextTurn(self.state.turn)
        self:save()
        return true
    elseif act == "m60" then self:stepBackAt(-Core.BACK_AT_STEP_LARGE) return true
    elseif act == "m15" then self:stepBackAt(-Core.BACK_AT_STEP_SMALL) return true
    elseif act == "p15" then self:stepBackAt(Core.BACK_AT_STEP_SMALL) return true
    elseif act == "p60" then self:stepBackAt(Core.BACK_AT_STEP_LARGE) return true
    elseif act == "show" then
        self:showSign(Core.backAtText(self.back_at, self:twelveHour()), false)
    elseif act == "cancel" then
        self:closeBackAt()
    end
    return false
end

-- Layout (body-local; paintBody and the tap test both read it, so they cannot disagree) ----

--- Largest bold size at which `label` fits w x h; never taller than 60% of a button of height `full_h`.
local function fits(label, w, h, full_h)
    return Draw.fitSize(label, w, h, { bold = true, max = Draw.px2size((full_h or h) * 0.6) })
end

--- One cut for a group of equal buttons: the largest that fits the widest label.
local function groupSize(buttons, pad)
    local size
    for _i, b in ipairs(buttons) do
        local s = fits(b.label, b.w - 2 * pad, b.h - 2 * pad, b.h)
        size = size and math.min(size, s) or s
    end
    for _i, b in ipairs(buttons) do b.size = size end
end

function Sign:layout(w, h)
    local key = table.concat({ w, h, self.page, self.state.turn, table.concat(self.state.recent, "|"),
        self.state.current.text, tostring(self:twelveHour()), self:sleepNote() }, ":")
    if self.layout_cache and self.layout_cache.key == key then return self.layout_cache end
    local L = { key = key, buttons = {} }
    local margin, gap = S(14), S(9)
    local full = w - 2 * margin
    local function add(x, y, bw, bh, label, act, filled, index)
        local b = { x = x, y = y, w = bw, h = bh, label = label, act = act, filled = filled, index = index }
        L.buttons[#L.buttons + 1] = b
        return b
    end
    if self.page == "backat" then
        local bar_h, step_h = S(66), S(60)
        local bar_y = h - margin - bar_h
        local step_y = bar_y - gap - step_h
        local quarter = math.floor((full - 3 * gap) / 4)
        local steps = {}
        for i, def in ipairs({ { "- 1 H", "m60" }, { "- 15", "m15" }, { "+ 15", "p15" }, { "+ 1 H", "p60" } }) do
            steps[#steps + 1] = add(margin + (i - 1) * (quarter + gap), step_y, quarter, step_h, def[1], def[2], false)
        end
        groupSize(steps, gap)
        local cancel_w = math.floor(full * 0.3)
        local c = add(margin, bar_y, cancel_w, bar_h, _("CANCEL"), "cancel", false)
        local s = add(margin + cancel_w + gap, bar_y, full - cancel_w - gap, bar_h, _("SHOW SIGN"), "show", true)
        c.size, s.size = fits(c.label, c.w - 2 * gap, bar_h - 2 * gap, bar_h), fits(s.label, s.w - 2 * gap, bar_h - 2 * gap, bar_h)
        L.time_area = { y = margin, h = step_y - gap - margin }
    else
        local cur = self.state.current.text
        -- Heights in design units; scaled down together if the body is short.
        local turn_h, tile_h, custom_h, recent_h = S(50), S(76), S(62), S(54)
        local label_h = S(20)
        local note_text = self:sleepNote()
        local note_size = Draw.px2size(S(17))
        local note_h = Draw.paraHeight(note_text, full, { size = note_size })
        local need = turn_h + gap + 3 * (tile_h + gap) + custom_h + gap + label_h + gap
            + 3 * (recent_h + gap / 2) + gap + note_h
        local k = math.min(1, (h - 2 * margin) / need)
        turn_h, tile_h, custom_h, recent_h = turn_h * k, tile_h * k, custom_h * k, recent_h * k
        local y = margin
        add(margin, y, full, turn_h, _("TURN: ") .. Core.turnLabel(self.state.turn), "turn", false)
        y = y + turn_h + gap
        local half = math.floor((full - gap) / 2)
        local tiles = {}
        for i = 1, Core.PRESET_COUNT + 1 do
            local is_back = i == Core.PRESET_COUNT + 1
            local label = is_back and "BACK AT" or Core.PRESETS[i].text
            local on = is_back and cur:sub(1, 7) == "BACK AT" or (not is_back and cur == label)
            local col, row = (i - 1) % 2, math.floor((i - 1) / 2)
            tiles[#tiles + 1] = add(margin + col * (half + gap), y + row * (tile_h + gap), half, tile_h, label,
                is_back and "backat" or "preset", on, i)
        end
        groupSize(tiles, gap)
        y = y + 3 * (tile_h + gap)
        local custom_on = cur ~= "" and not Core.presetIndex(cur) and cur:sub(1, 7) ~= "BACK AT"
        local cb = add(margin, y, full, custom_h, _("CUSTOM SIGN"), "custom", custom_on)
        cb.size = fits(cb.label, cb.w - 2 * gap, custom_h - 2 * gap, custom_h)
        y = y + custom_h + gap
        L.recent_label_y = y
        y = y + label_h + gap
        local recents = {}
        for i = 1, Core.RECENTS do
            local text = self.state.recent[i]
            if text ~= "" then
                recents[#recents + 1] = add(margin, y + (i - 1) * (recent_h + gap / 2), full, recent_h, text,
                    "recent", text == cur, i)
            end
        end
        groupSize(recents, gap)
        L.empty_y = y
        L.note = { text = note_text, size = note_size, h = note_h, x = margin, w = full, y = h - margin - note_h }
    end
    L.margin = margin
    self.layout_cache = L
    return L
end

local function drawButton(bb, x, y, b)
    local r = S(6)
    if b.filled then
        Draw.box(bb, x + b.x, y + b.y, b.w, b.h, { fill = Draw.BLACK, r = r })
    else
        Draw.box(bb, x + b.x, y + b.y, b.w, b.h, { fill = Draw.WHITE, border = S(2), r = r })
    end
    Draw.text(bb, b.label, x + b.x + b.w / 2, y + b.y + b.h / 2, {
        size = b.size, bold = true, align = "center", valign = "middle", color = b.filled and Draw.WHITE or Draw.BLACK,
    })
end

function Sign:paintBody(bb, x, y, w, h)
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    local L = self:layout(w, h)
    if self.page == "backat" then
        local t = Core.formatTime(math.floor(self.back_at / 60), self.back_at % 60, self:twelveHour())
        local area = L.time_area
        local size = Draw.fitSize(t, w - 2 * L.margin, area.h, { bold = true, max = 300 })
        Draw.text(bb, t, x + w / 2, y + area.y + area.h / 2, { size = size, bold = true, align = "center", valign = "middle" })
    else
        Draw.text(bb, _("RECENT"), x + L.margin, y + L.recent_label_y, { size = Draw.px2size(S(18)), bold = true })
        local any = false
        for i = 1, Core.RECENTS do any = any or self.state.recent[i] ~= "" end
        if not any then
            Draw.text(bb, _("Your last custom signs are kept here."), x + L.margin, y + L.empty_y + S(6),
                { size = Draw.px2size(S(16)) })
        end
        local n = L.note
        Draw.para(bb, n.text, x + n.x, y + n.y, n.w, { size = n.size, align = "center" })
    end
    for _i, b in ipairs(L.buttons) do drawButton(bb, x, y, b) end
end

function Sign:buttonAt(lx, ly, w, h)
    for _i, b in ipairs(self:layout(w, h).buttons) do
        if lx >= b.x and lx < b.x + b.w and ly >= b.y and ly < b.y + b.h then return b end
    end
end

-- Input -------------------------------------------------------------------------

function Sign:onBodyTap(lx, ly, w, h)
    local b = self:buttonAt(lx, ly, w, h)
    if not b then return false end
    self.layout_cache = nil
    return self:press(b)
end

-- The page buttons step the BACK AT time a quarter hour.
function Sign:onKeyNext()
    if self.page ~= "backat" then return false end
    self:stepBackAt(Core.BACK_AT_STEP_SMALL)
    return true
end

function Sign:onKeyPrev()
    if self.page ~= "backat" then return false end
    self:stepBackAt(-Core.BACK_AT_STEP_SMALL)
    return true
end

-- Back steps out one level: the stepper returns to the menu; the menu closes the app.
function Sign:onShelfClose()
    if self.page == "backat" then
        self:closeBackAt()
    else
        self:close()
    end
    return true
end

function Sign:onCloseWidget()
    if self.sign_page then
        local page = self.sign_page
        self.sign_page = nil
        UIManager:close(page)
    end
    SleepStatus.clear("sign")
    GameScreen.onCloseWidget(self)
end

return Sign
