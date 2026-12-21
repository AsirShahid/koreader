--[[--
How the screen was touched while the reader was awake: one `CrossPlay TOUCH` line per awake stretch (0.5.10).

Why. On Dec 21 2026 the Verta was awake in a pocket for about 2 h 40 m and went from 98% to 43%. A lock that
fires when "the touches are not a person reading" needs to know what reading looks like, and nothing in the log
said: the lines that were there (rotation menus closed by a tap outside, gesture warnings) reached the same counts
in his own use. This counts what such a rule can be set from, and changes nothing the reader does:

  awake      seconds from the wake (or the start) to this line
  end        sleep (the stretch is over) or awake (a line every EVERY_S seconds of a stretch that goes on: a
             pocket never sleeps, and a crash loses what was only in memory)
  contacts   fingers that came down
  touching   seconds with at least one finger down
  two three  input frames with two, and with three or more, fingers down at once; most = the most at once.
             (PocketBook reports a finger other than the first as lifted only when all are, so these count
             frames until the last finger is up: what KOReader's gesture detector sees, not more.)
  frames     input frames in all
  tap swipe hold pan multi   gestures KOReader made of them (multi: any two-finger gesture)
  pagekeys otherkeys         button presses
  pages      page updates
  busiest    the most gestures and button presses in one clock minute
  rush       the most fingers that came down in one clock minute
  crowd      the most frames with two or more fingers down in one clock minute
  minutes    clock minutes with a gesture or a button press in them
  pauses     gaps of PAUSE_S seconds or more between one input and the next (a page being read)
  grid       where the gestures were: a 3 x 3 grid of the screen as it is turned, row by row

The three "in one clock minute" numbers are there because a rule will look at the last minutes, not at a whole
stretch: the highest a minute of his own use ever reaches is the line a rule has to stay above.

No timer, no setting written, no battery or sensor read. A frame costs a few integer operations; a line is
written at a sleep and at most every EVERY_S seconds. Stretches without any input write nothing.

The logic needs no KOReader module (tools/crossplay/touchlog/touchlog_core_test.lua runs it under plain LuaJIT).
]]

local TouchLog = {
    EVERY_S = 600,
    PAUSE_S = 10,
    state = nil,       -- the stretch being counted, or nil (asleep, or the log is not sent)
    installed = false, -- the frame counter is on the gesture detector
}

-- One count per gesture a person would call one: the continuous ones (pan, hold_pan, two_finger_pan, ...) and the
-- contact-down "touch" are left out, their end or their start is counted instead.
local KIND = {
    tap = "tap", double_tap = "tap",
    hold = "hold",
    swipe = "swipe", multiswipe = "swipe",
    pan_release = "pan",
    two_finger_tap = "multi", two_finger_swipe = "multi", two_finger_pan_release = "multi", two_finger_hold = "multi",
    pinch = "multi", spread = "multi", rotate = "multi", inward_pan = "multi", outward_pan = "multi",
}
TouchLog.KIND = KIND

local PAGE_KEYS = { LPgBack = true, LPgFwd = true, RPgBack = true, RPgFwd = true, PgBack = true, PgFwd = true }

--- Starts a stretch at `now` (seconds). Returns its state.
function TouchLog.begin(now)
    TouchLog.state = {
        t0 = now, last_line = now, last_input = now, lines = 0,
        contacts = 0, touching = 0, two = 0, three = 0, most = 0, frames = 0,
        down = {}, ndown = 0, touch_from = nil,
        tap = 0, swipe = 0, hold = 0, pan = 0, multi = 0,
        pagekeys = 0, otherkeys = 0, pages = 0,
        minute = nil, in_minute = 0, busiest = 0, minutes = 0, pauses = 0,
        frame_minute = nil, contacts_in_minute = 0, crowd_in_minute = 0, rush = 0, crowd = 0,
        grid = { 0, 0, 0, 0, 0, 0, 0, 0, 0 },
    }
    return TouchLog.state
end

--- Stops counting without a line (the log is not sent any more).
function TouchLog.stop() TouchLog.state = nil end

-- An input a person made, at `now`: the busiest minute and the pauses.
local function input(st, now)
    if now - st.last_input >= TouchLog.PAUSE_S then st.pauses = st.pauses + 1 end
    st.last_input = now
    local minute = math.floor(now / 60)
    if minute ~= st.minute then
        st.minute, st.in_minute = minute, 0
        st.minutes = st.minutes + 1
    end
    st.in_minute = st.in_minute + 1
    if st.in_minute > st.busiest then st.busiest = st.in_minute end
end

--- One input frame as Input feeds it to the gesture detector: the slot tables that changed in this frame
-- ({ slot =, id =, x =, y =, timev = }; id -1 is a lift, timev in microseconds).
function TouchLog.frame(tevs)
    local st = TouchLog.state
    if not st or type(tevs) ~= "table" then return end
    -- Every slot of a frame carries the frame's time (Input sets it on all of them before feeding the detector).
    local stamp = tevs[1] and tevs[1].timev
    local minute = type(stamp) == "number" and math.floor(stamp / 6e7) or nil
    if minute ~= st.frame_minute then st.frame_minute, st.contacts_in_minute, st.crowd_in_minute = minute, 0, 0 end
    for i = 1, #tevs do
        local tev = tevs[i]
        local slot = tev.slot
        if slot ~= nil then
            if tev.id == -1 then
                if st.down[slot] then
                    st.down[slot] = nil
                    st.ndown = st.ndown - 1
                end
            elseif (tev.id ~= nil or tev.x ~= nil) and not st.down[slot] then
                st.down[slot] = true
                st.ndown = st.ndown + 1
                st.contacts = st.contacts + 1
                st.contacts_in_minute = st.contacts_in_minute + 1
                if st.contacts_in_minute > st.rush then st.rush = st.contacts_in_minute end
            end
        end
    end
    st.frames = st.frames + 1
    local n = st.ndown
    if n >= 3 then st.three = st.three + 1 elseif n == 2 then st.two = st.two + 1 end
    if n >= 2 then
        st.crowd_in_minute = st.crowd_in_minute + 1
        if st.crowd_in_minute > st.crowd then st.crowd = st.crowd_in_minute end
    end
    if n > st.most then st.most = n end
    if n > 0 then
        if not st.touch_from then st.touch_from = stamp end
    elseif st.touch_from then
        if type(stamp) == "number" and type(st.touch_from) == "number" and stamp >= st.touch_from then
            st.touching = st.touching + (stamp - st.touch_from)
        end
        st.touch_from = nil
    end
end

--- A gesture KOReader made ({ ges =, pos = { x =, y = } }) on a screen of w x h, at `now`.
function TouchLog.gesture(ges, now, w, h)
    local st = TouchLog.state
    if not st or type(ges) ~= "table" or ges.from_focus_navigation then return end
    local kind = KIND[ges.ges]
    if not kind then return end
    st[kind] = st[kind] + 1
    input(st, now)
    local pos = ges.pos
    if type(pos) == "table" and type(pos.x) == "number" and type(pos.y) == "number"
            and type(w) == "number" and type(h) == "number" and w > 0 and h > 0 then
        local col = math.max(0, math.min(2, math.floor(pos.x * 3 / w)))
        local row = math.max(0, math.min(2, math.floor(pos.y * 3 / h)))
        local cell = row * 3 + col + 1
        st.grid[cell] = st.grid[cell] + 1
    end
end

--- A button came down.
function TouchLog.key(name, now)
    local st = TouchLog.state
    if not st then return end
    if PAGE_KEYS[name] then st.pagekeys = st.pagekeys + 1 else st.otherkeys = st.otherkeys + 1 end
    input(st, now)
end

--- A page update.
function TouchLog.page()
    local st = TouchLog.state
    if st then st.pages = st.pages + 1 end
end

local function hadInput(st)
    return st.contacts > 0 or st.frames > 0 or st.pagekeys > 0 or st.otherkeys > 0
        or st.tap + st.swipe + st.hold + st.pan + st.multi > 0
end

--- The line for the stretch so far, ended by `why` ("sleep", "awake").
function TouchLog.line(st, now, why)
    return string.format("CrossPlay TOUCH awake=%d end=%s contacts=%d touching=%.1f two=%d three=%d most=%d frames=%d "
        .. "tap=%d swipe=%d hold=%d pan=%d multi=%d pagekeys=%d otherkeys=%d pages=%d "
        .. "busiest=%d rush=%d crowd=%d minutes=%d pauses=%d grid=%s",
        math.max(0, now - st.t0), why, st.contacts, st.touching / 1e6, st.two, st.three, st.most, st.frames,
        st.tap, st.swipe, st.hold, st.pan, st.multi, st.pagekeys, st.otherkeys, st.pages,
        st.busiest, st.rush, st.crowd, st.minutes, st.pauses, table.concat(st.grid, ","))
end

--- A stretch that goes on: its line so far, once every EVERY_S seconds, or nil. Called with each input.
function TouchLog.due(now)
    local st = TouchLog.state
    if not st or now - st.last_line < TouchLog.EVERY_S then return nil end
    st.last_line = now
    if not hadInput(st) then return nil end
    st.lines = st.lines + 1
    return TouchLog.line(st, now, "awake")
end

--- The stretch is over (a sleep): its line, or nil when there was no input in it. Counting stops.
function TouchLog.finish(now, why)
    local st = TouchLog.state
    TouchLog.state = nil
    if not st or not hadInput(st) then return nil end
    return TouchLog.line(st, now, why or "sleep")
end

--- An event on its way through CrossPlay's input router (crossplay_input.lua, an observer: it never consumes).
-- Returns a line when one is due.
function TouchLog.event(event, handler, now, w, h)
    if not TouchLog.state then return nil end
    if handler == "onGesture" then
        TouchLog.gesture(event and event.args and event.args[1], now, w, h)
    elseif handler == "onKeyPress" then
        local key = event and event.args and event.args[1]
        if type(key) == "table" and key.key then TouchLog.key(key.key, now) end
    else
        return nil
    end
    return TouchLog.due(now)
end

--- Counts the frames: the gesture detector's feedEvent is called with every input frame. Ours runs first, in a
-- pcall, so it sees the frame as the driver delivered it and can neither fail nor change what follows. Returns
-- true when installed (once).
function TouchLog.install(Device)
    if TouchLog.installed then return false end
    local gd = Device and Device.input and Device.input.gesture_detector
    if type(gd) ~= "table" or type(gd.feedEvent) ~= "function" then return false end
    local feed = gd.feedEvent
    gd.feedEvent = function(self, tevs, ...)
        if TouchLog.state then pcall(TouchLog.frame, tevs) end
        return feed(self, tevs, ...)
    end
    TouchLog.installed = true
    return true
end

return TouchLog
