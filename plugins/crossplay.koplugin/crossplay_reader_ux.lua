--[[--
Reading UX defaults for PocketBook Verta (CrossPlay).

Applied once per revision (`crossplay_reader_ux_rev`) when the user has not set
the key themselves:
  * `cre_partial_rerendering = false` — avoids CREngine's <5 MB partial-rerender
    reload loop and page-turn stutter on PocketBook.
  * `highlight_dialog_position = "gesture"` — opens the highlight popup near the
    finger instead of jumping to the middle of the screen.

Rev 2 takes back a rev 1 default, `highlight_long_hold_threshold_s = 1.3`. In KOReader a hold on one word
opens the dictionary, and a hold kept past that threshold shows the highlight menu instead. On the Verta a
hold is only seen after 0.9 s (touch_hold_ms) and the word greys a refresh later, so 1.3 s left well under a
second to lift the finger: an ordinary hold on a term got the menu, and the dictionary was one more tap
(Asir, Dec 17: "This should've automatically opened the dictionary"). Without the key KOReader's own 3 s
applies. A value other than 1.3 is the reader's own choice (Taps and gestures > Long-press on text > Highlight very-long-press interval)
and is left alone.

Rev 3 adds `swipe_to_go_back = true` (KOReader: Taps and gestures > Links > Swipe to go back). After a link in
a book ("Show labels" under an AMBOSS figure, a cross-reference, the table of contents) a swipe to the right
returns to the page the reader came from; with nothing to go back to it is a page turn as before. Until then
the only ways back were a two-direction swipe and a menu entry, neither of which he found (Asir, Dec 17: "there's
no quick way to bring me back to the page I was reading on? Like a gesture or something").
]]
local logger = require("logger")
local Caps = require("crossplay_device")

local ReaderUX = {
    REV = 3,
}

local DEFAULTS = {
    { key = "cre_partial_rerendering", value = false },
    { key = "highlight_dialog_position", value = "gesture" },
    { key = "swipe_to_go_back", value = true },
}

-- Defaults an earlier revision wrote and this one takes back, when the value is still the one it wrote.
local TAKEN_BACK = {
    { key = "highlight_long_hold_threshold_s", value = 1.3, written_by_rev = 1, taken_back_in_rev = 2 },
}

function ReaderUX.install(Device)
    Device = Device or require("device")
    if not Caps.has("pocketbook", Device) then return false end
    local had = tonumber(G_reader_settings:readSetting("crossplay_reader_ux_rev")) or 0
    if had >= ReaderUX.REV then
        return false
    end
    local seeded, taken = 0, 0
    for _i, entry in ipairs(DEFAULTS) do
        if G_reader_settings:readSetting(entry.key) == nil then
            G_reader_settings:saveSetting(entry.key, entry.value)
            seeded = seeded + 1
        end
    end
    for _i, entry in ipairs(TAKEN_BACK) do
        -- (only on the way past that revision: the same value set later is the reader's own)
        if had >= entry.written_by_rev and had < entry.taken_back_in_rev
            and G_reader_settings:readSetting(entry.key) == entry.value then
            G_reader_settings:delSetting(entry.key)
            taken = taken + 1
        end
    end
    G_reader_settings:saveSetting("crossplay_reader_ux_rev", ReaderUX.REV)
    logger.info(string.format("CrossPlay READER UX: seeded %d Verta reading defaults, took back %d (rev %d)",
        seeded, taken, ReaderUX.REV))
    return true
end

return ReaderUX
