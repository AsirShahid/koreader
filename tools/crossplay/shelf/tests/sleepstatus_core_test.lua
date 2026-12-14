-- shelf/lib/sleepstatus.lua: what apps leave for the sleep screen (pure part).
-- Run: tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/sleepstatus_core_test.lua
local T = require("testlib")
local S = require("shelf/lib/sleepstatus")

S.reset()
local st = S.state(1000)
T.ok(st.keep == nil and #st.lines == 0 and st.next_change == nil and st.awake == nil, "empty: nothing kept, no lines")

local g0 = S.generation
S.set("pomodoro", { text = "Focus ends 3:25 PM", until_time = 2000, after_text = "Focus done at 3:25 PM", awake = true })
T.ok(S.generation == g0 + 1, "set bumps the generation")
st = S.state(1500)
T.eq(st.lines[1], "Focus ends 3:25 PM", "before until_time: the text")
T.eq(st.next_change, 2000, "next change is until_time")
T.eq(st.awake, "pomodoro", "awake holds off the idle lock")
st = S.state(2000)
T.eq(st.lines[1], "Focus done at 3:25 PM", "at until_time: after_text")
T.ok(st.next_change == nil, "no change left after it")

S.set("sign", { keep = true })
st = S.state(1500)
T.eq(st.keep, "sign", "a kept screen")
T.eq(#st.lines, 1, "keep adds no line")
T.ok(S.keep(), "keep()")

S.set("pomodoro", { text = "Paused, 12:00 left" })
st = S.state(1500)
T.eq(st.lines[1], "Paused, 12:00 left", "set again replaces, keeps its place")
T.ok(st.awake == nil and st.next_change == nil, "a paused timer holds nothing and changes nothing")

local g1 = S.generation
S.clear("sign")
T.ok(S.generation == g1 + 1 and not S.keep(), "clear bumps the generation and drops keep")
S.clear("nothing-there")
T.ok(S.generation == g1 + 1, "clearing what is not there changes nothing")
S.set("", { keep = true })
S.set(nil, { keep = true })
T.ok(not S.keep(), "a nameless writer is ignored")

local spec = { text = "a" }
S.set("copy", spec)
spec.text = "changed later"
T.eq(S.state(1).lines[2], "a", "the status is a copy: the app's later edits do not leak in")
S.reset()
T.ok(#S.state(1).lines == 0, "reset")
T.ok(S.isAsleep() == false, "not asleep without a lock or sleep screen")

T.done()
