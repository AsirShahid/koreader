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

--- Books read before the default existed keep partial rendering on (item 179).
--- KOReader saves `partial_rerendering` in every book's own settings when the book closes, and a book's own
--- value wins over the reader's default (readerrolling.lua onReadSettings). So rev 1's default (off, Dec 15)
--- reached only books first opened after it. A book first opened before (The MVP Machine on Dec 11, A Court of
--- Thorns and Roses on Dec 13, The Hot Hand on Dec 14) still read "on": a turn of the screen showed a rough
--- first layout, then KOReader rendered the whole book in the background and, once he had been idle for 5 s,
--- reloaded it "seamlessly", and the text moved under him (Asir, Dec 28: "the text shifted all of a sudden a few
--- seconds after I stopped ... and started reading"; his log has the book opening again 10 to 28 s after every
--- turn made inside those books, none inside Immune, first opened Dec 17).
--- Once per book, when its settings are read: if the reader's default is off and the book says on, turn it off in
--- the book (KOReader then saves that) and mark the book, so that the menu's "Enable partial renderings" later
--- is his own choice and stays. The default itself is left alone when it is on (his own choice) or unset.
function ReaderUX.bookPartial(ui, config, Device)
    Device = Device or require("device")
    if not Caps.has("pocketbook", Device) then return false end
    local rolling = ui and ui.rolling
    if not (rolling and type(config) == "table" and type(config.readSetting) == "function") then return false end
    if G_reader_settings:readSetting("cre_partial_rerendering") ~= false then return false end
    if config:readSetting("crossplay_partial_rev") ~= nil then return false end
    config:saveSetting("crossplay_partial_rev", 1)
    if not rolling.partial_rerendering then return false end
    -- Only the flag: KOReader turns partial rendering on in the document at ReaderReady, from this flag. Asking the
    -- document to switch it off now, while the book is still being read in, crashed crengine (headless: segfault).
    rolling.partial_rerendering = false
    local doc = ui.document
    logger.info(string.format("CrossPlay READER UX: partial rendering was on in this book's own settings (saved before the default was off): now off, %s",
        tostring(doc and doc.file or "?")))
    return true
end

return ReaderUX
