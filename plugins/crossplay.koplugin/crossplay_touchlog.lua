--[[--
How the screen was touched while the reader was awake: one `CrossPlay TOUCH` line per awake stretch (0.5.10).

Why. On Dec 21 2026 the Verta woke in a pocket 36 s after it was locked. The log has the next 19 minutes (touches,
menus, three crashes, 98% to 94%); his photo of 12:02 shows 42%, and what happened between is not in the log. A lock that fires when "the touches are not a person
reading" needs to know what reading looks like, and nothing in the log said: the lines that were there (rotation
menus closed by a tap outside, gesture warnings) reached the same counts in his own use. This counts what such a
rule can be set from, and changes nothing the reader does:

  awake      seconds from the wake (or the start) to this line
  end        sleep (the stretch is over) or awake (a line every EVERY_S seconds of a stretch that goes on: a
             pocket never sleeps, and a crash loses what was only in memory)
  contacts   fingers that came down
  noid       ... of them, slots that arrived with a position and no tracking id (PocketBook after input was
             reset while InkView still tracked a contact: the slot behind the gesture detector crash of Dec 21)
  touching   seconds with at least one finger down, as far as the frames show it: the time between two frames
             with a finger down, when it is under GAP_S
  cut        longer gaps than that with a finger down (not added to touching: a lift may have been missed)
  resets     times the fingers down were forgotten because Input reset its slots (KOReader inhibits input while
             a book opens, at a lock and a wake; a lift in between never reaches the gesture detector)
  two three  input frames with two, and with three or more, fingers down at once; most = the most at once.
             (PocketBook reports a finger other than the first as lifted only when all are, so these count
             slots KOReader holds down until the last finger is up: what its gesture detector sees, not more.)
  frames     input frames in all
  tap swipe hold pan multi   gestures KOReader made of them (multi: any two-finger gesture), each motion once
  pagekeys otherkeys         button presses
  pages      page updates
  busiest    the most gestures and button presses in one minute
  rush       the most fingers that came down in one minute (of the frames' own clock)
  crowd      the most frames with two or more fingers down in one minute
  minutes    minutes with a gesture or a button press in them
  pauses     gaps of PAUSE_S seconds or more before an input: the wait before the first one and those between
             one and the next (a page being read); the quiet after the last one is not one
  first      seconds from the wake to the first gesture or button press (-1: none)
  key        seconds from the wake to the first page button or Home press (-1: none)
  before     fingers that came down before that press was handled (all of them when there was none; a finger
             in the same batch of input as the press counts as before it)
  early      the first EARLY_S seconds, as contacts,frames with two or more fingers,gestures,page buttons (taken
             before the first frame, gesture or button press after them is counted, or at the line): what a
             rule that decides soon after a wake has to go by
  grid       where the gestures were: a 3 x 3 grid of the screen as it is turned, row by row
  kind       start (KOReader started), wake, or on (the log was switched on); then what the caller adds
             (direct or app start, book or library)

A rule looks at the last minutes or at the first ones after a wake, not at a whole stretch: the per-minute highs
and `early` are the lines it gets set against, above the highest of his own use.

No timer, no setting written, no battery or sensor read. A frame costs a few integer operations; a line is
written at a sleep and at most every EVERY_S seconds. Stretches without any input write nothing.

The logic needs no KOReader module (tools/crossplay/touchlog/touchlog_core_test.lua runs it under plain LuaJIT).
]]

local TouchLog = {
    EVERY_S = 600,
    PAUSE_S = 10,
    EARLY_S = 120,
    GAP_S = 10,
    state = nil,       -- the stretch being counted, or nil (asleep, or the log is not sent)
    installed = false, -- the frame counter is on the gesture detector
}

-- One count per gesture a person would call one: the continuous ones (pan, hold_pan, two_finger_pan, inward_pan,
-- outward_pan) and the contact-down "touch" are left out, their end or their start is counted instead.
local KIND = {
    tap = "tap", double_tap = "tap",
    hold = "hold",
    swipe = "swipe", multiswipe = "swipe",
    pan_release = "pan",
    two_finger_tap = "multi", two_finger_swipe = "multi", two_finger_pan_release = "multi", two_finger_hold = "multi",
    pinch = "multi", spread = "multi", rotate = "multi",
}
TouchLog.KIND = KIND

local PAGE_KEYS = { LPgBack = true, LPgFwd = true, RPgBack = true, RPgFwd = true, PgBack = true, PgFwd = true }

--- Starts a stretch at `now` (seconds of a clock that runs on while asleep). `kind`: "start", "wake", "on".
-- Returns its state.
function TouchLog.begin(now, kind)
    TouchLog.state = {
        t0 = now, last_line = now, last_input = now, lines = 0, kind = kind or "wake",
        contacts = 0, noid = 0, touching = 0, cut = 0, resets = 0, two = 0, three = 0, most = 0, frames = 0,
        down = {}, ndown = 0, last_stamp = nil, gen = nil, frame_origin = nil,
        tap = 0, swipe = 0, hold = 0, pan = 0, multi = 0,
        pagekeys = 0, otherkeys = 0, pages = 0,
        minute = nil, in_minute = 0, busiest = 0, minutes = 0, pauses = 0,
        frame_minute = nil, contacts_in_minute = 0, crowd_in_minute = 0, rush = 0, crowd = 0,
        first = nil, key = nil, before = nil, early = nil,
        grid = { 0, 0, 0, 0, 0, 0, 0, 0, 0 },
    }
    return TouchLog.state
end

--- Stops counting without a line (the log is not sent any more).
function TouchLog.stop() TouchLog.state = nil end

local function gestures(st) return st.tap + st.swipe + st.hold + st.pan + st.multi end

-- What has been counted so far, in the shape of `early`.
local function early(st)
    return string.format("%d,%d,%d,%d", st.contacts, st.two + st.three, gestures(st), st.pagekeys)
end

-- An input a person made, at `now`, before it is counted: the first EARLY_S seconds are kept once they are
-- over, then the first input, the busiest minute and the pauses.
local function input(st, now)
    if not st.early and now - st.t0 >= TouchLog.EARLY_S then st.early = early(st) end
    if not st.first then st.first = now - st.t0 end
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
-- ({ slot =, id =, x =, y =, timev = }; id -1 is a lift, timev in microseconds). `gen` is Input's table of
-- slots: Input:resetState makes a new one, and whatever was down then is not known to be down any more.
-- `clock` (a function, the caller's seconds) is asked once a stretch, at its first frame: from there the frames'
-- own times say how far into the stretch a frame is, so `early` is kept before a later frame is counted.
function TouchLog.frame(tevs, gen, clock)
    local st = TouchLog.state
    if not st or type(tevs) ~= "table" then return end
    if gen ~= st.gen then
        if st.gen ~= nil and st.ndown > 0 then st.resets = st.resets + 1 end
        st.gen, st.down, st.ndown, st.last_stamp = gen, {}, 0, nil
    end
    -- Every slot of a frame carries the frame's time (Input sets it on all of them before feeding the detector).
    local stamp = tevs[1] and tevs[1].timev
    if type(stamp) ~= "number" then stamp = nil end
    if stamp and not st.early then
        if not st.frame_origin and type(clock) == "function" then
            local now = clock()
            if type(now) == "number" then st.frame_origin = stamp - (now - st.t0) * 1e6 end
        end
        if st.frame_origin and stamp - st.frame_origin >= TouchLog.EARLY_S * 1e6 then st.early = early(st) end
    end
    local minute = stamp and math.floor(stamp / 6e7) or nil
    if minute ~= st.frame_minute then st.frame_minute, st.contacts_in_minute, st.crowd_in_minute = minute, 0, 0 end
    -- The time since the frame before, when a finger was down through it.
    if st.ndown > 0 and stamp and st.last_stamp and stamp >= st.last_stamp then
        local gap = stamp - st.last_stamp
        if gap < TouchLog.GAP_S * 1e6 then st.touching = st.touching + gap else st.cut = st.cut + 1 end
    end
    st.last_stamp = stamp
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
                if tev.id == nil then st.noid = st.noid + 1 end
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
end

--- A gesture KOReader made ({ ges =, pos = { x =, y = } }) on a screen of w x h, at `now`.
function TouchLog.gesture(ges, now, w, h)
    local st = TouchLog.state
    if not st or type(ges) ~= "table" or ges.from_focus_navigation then return end
    local kind = KIND[ges.ges]
    if not kind then return end
    input(st, now)
    st[kind] = st[kind] + 1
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
    input(st, now)
    if PAGE_KEYS[name] then st.pagekeys = st.pagekeys + 1 else st.otherkeys = st.otherkeys + 1 end
    if not st.key and (PAGE_KEYS[name] or name == "Home") then st.key, st.before = now - st.t0, st.contacts end
end

--- A page update.
function TouchLog.page()
    local st = TouchLog.state
    if st then st.pages = st.pages + 1 end
end

local function hadInput(st)
    return st.contacts > 0 or st.frames > 0 or st.pagekeys > 0 or st.otherkeys > 0 or gestures(st) > 0
end

--- The line for the stretch so far, ended by `why` ("sleep", "awake"). `context`: words the caller adds.
function TouchLog.line(st, now, why, context)
    return string.format("CrossPlay TOUCH awake=%d end=%s contacts=%d noid=%d touching=%.1f cut=%d resets=%d two=%d three=%d most=%d frames=%d "
        .. "tap=%d swipe=%d hold=%d pan=%d multi=%d pagekeys=%d otherkeys=%d pages=%d "
        .. "busiest=%d rush=%d crowd=%d minutes=%d pauses=%d first=%d key=%d before=%d early=%s grid=%s kind=%s%s",
        math.max(0, now - st.t0), why, st.contacts, st.noid, st.touching / 1e6, st.cut, st.resets, st.two, st.three, st.most, st.frames,
        st.tap, st.swipe, st.hold, st.pan, st.multi, st.pagekeys, st.otherkeys, st.pages,
        st.busiest, st.rush, st.crowd, st.minutes, st.pauses, st.first or -1, st.key or -1, st.before or st.contacts,
        st.early or early(st), table.concat(st.grid, ","), st.kind,
        (type(context) == "string" and context ~= "") and (" " .. context) or "")
end

--- A stretch that goes on: its line so far, once every EVERY_S seconds, or nil. Called with each input.
function TouchLog.due(now, context)
    local st = TouchLog.state
    if not st or now - st.last_line < TouchLog.EVERY_S then return nil end
    st.last_line = now
    if not hadInput(st) then return nil end
    st.lines = st.lines + 1
    return TouchLog.line(st, now, "awake", context)
end

--- The stretch is over (a sleep): its line, or nil when there was no input in it. Counting stops.
function TouchLog.finish(now, why, context)
    local st = TouchLog.state
    TouchLog.state = nil
    if not st or not hadInput(st) then return nil end
    return TouchLog.line(st, now, why or "sleep", context)
end

--- An event on its way through CrossPlay's input router (crossplay_input.lua, an observer: it never consumes).
-- `size` (returns w, h) and `context` (returns words for the line) are functions, called only when their answer
-- is needed. Returns a line when one is due.
function TouchLog.event(event, handler, now, size, context)
    local st = TouchLog.state
    if not st then return nil end
    if handler == "onGesture" then
        local ges = event and event.args and event.args[1]
        if type(ges) ~= "table" then return nil end
        -- A motion that goes on (a pan, the contact-down touch) is not counted, but a line can come due with it.
        if KIND[ges.ges] and not ges.from_focus_navigation then
            local w, h
            if type(size) == "function" then w, h = size() end
            TouchLog.gesture(ges, now, w, h)
        end
    elseif handler == "onKeyPress" then
        local key = event and event.args and event.args[1]
        if type(key) ~= "table" or not key.key then return nil end
        TouchLog.key(key.key, now)
    else
        return nil
    end
    if now - st.last_line < TouchLog.EVERY_S then return nil end
    return TouchLog.due(now, type(context) == "function" and context() or nil)
end

--- Counts the frames: the gesture detector's feedEvent is called with every input frame. Ours runs first, in a
-- pcall, so it sees the frame as the driver delivered it and can neither fail nor change what follows. `clock`:
-- see TouchLog.frame. Returns true when installed (once).
function TouchLog.install(Device, clock)
    if TouchLog.installed then return false end
    local input = Device and Device.input
    local gd = input and input.gesture_detector
    if type(gd) ~= "table" or type(gd.feedEvent) ~= "function" then return false end
    local feed = gd.feedEvent
    gd.feedEvent = function(self, tevs, ...)
        if TouchLog.state then pcall(TouchLog.frame, tevs, input.ev_slots, clock) end
        return feed(self, tevs, ...)
    end
    TouchLog.installed = true
    return true
end

return TouchLog
