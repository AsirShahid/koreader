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
    if not Caps.has("reading_defaults", Device) then return false end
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
    if not Caps.has("reading_defaults", Device) then return false end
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

--- A book opens the way the reader is held (the Libra Colour). KOReader opens a book in the orientation saved with it,
--- and one with none upright; upright on the Libra is with the buttons on the right, and Asir holds it with them on
--- the left, so opening a book turned the page upside down (Dec 30: "I was holding the libra in one orientation, opened
--- a book, and then it went to a different orientation"). The screen already shows how it is held: the library turns
--- with him, and leaving a book keeps its orientation (shelf_follows_rotation). So the book takes the screen's.
--- The first screen of a start is the exception: nothing has been turned yet, and a book opened there keeps its own.
--- Wraps ReaderView.onReadSettings once, outside Kinda's wrapper and installBookRotationKeep.
function ReaderUX.installOpensAsHeld(Device)
    if not (Device and Caps.has("opens_as_held", Device)) then return false end
    local ok, ReaderView = pcall(require, "apps/reader/modules/readerview")
    if not ok or type(ReaderView) ~= "table" or ReaderView.crossplay_as_held then return false end
    ReaderView.crossplay_as_held = true
    local inner = ReaderView.onReadSettings
    ReaderView.onReadSettings = function(self, config, ...)
        if ReaderUX.screen_seen and type(config) == "table" and config.saveSetting then
            local key = (self.ui and self.ui.paging) and "kopt_rotation_mode" or "copt_rotation_mode"
            local held = Device.screen:getRotationMode()
            if config:readSetting(key) ~= held then
                logger.info(string.format("CrossPlay READER UX: the book opens as the reader is held, rotation %s (its own was %s)",
                    tostring(held), tostring(config:readSetting(key) or "unset")))
                config:saveSetting(key, held)
            end
        end
        return inner(self, config, ...)
    end
    return true
end

--- Books whose place came from the history sync of 0.6.2 to 0.6.4 were opened in "legacy" rendering, and KOReader saved
--- that: chapters ran on in the middle of a page. A book really opened years ago has an old DOM version, those have a
--- current one. Put right when the book opens, once per book, so that legacy chosen by hand afterwards is kept.
function ReaderUX.installRenderModeRepair()
    local ok, ReaderTypeset = pcall(require, "apps/reader/modules/readertypeset")
    if not ok or type(ReaderTypeset) ~= "table" or ReaderTypeset.crossplay_mode_repair then return false end
    ReaderTypeset.crossplay_mode_repair = true
    local inner = ReaderTypeset.onReadSettings
    ReaderTypeset.onReadSettings = function(self, config, ...)
        local okr, err = pcall(function()
            if not (self.ui and self.ui.rolling) or config:readSetting("crossplay_render_mode_checked") then return end
            local dom = tonumber(config:readSetting("cre_dom_version"))
            local mode = config:readSetting("copt_block_rendering_mode")
            local want = G_reader_settings:readSetting("copt_block_rendering_mode") or 3
            if dom and dom >= self.ui.document:getDomVersionWithNormalizedXPointers()
                    and config:readSetting("last_xpointer") and (mode == nil or mode == 0) and want ~= 0 then
                config:saveSetting("copt_block_rendering_mode", want)
                if self.configurable then self.configurable.block_rendering_mode = want end
                logger.info("CrossPlay READER UX: the book was in legacy rendering from a synced place, now mode " .. want)
            end
            config:saveSetting("crossplay_render_mode_checked", true)
        end)
        if not okr then logger.warn("CrossPlay READER UX: rendering mode not checked:", err) end
        return inner(self, config, ...)
    end
    return true
end

--- The reading text settings in one log line, so that one reader's can be given to the other.
function ReaderUX.layoutLine()
    local parts = {}
    local function add(name, v)
        if type(v) == "table" then
            local t = {}
            for k, x in pairs(v) do t[#t + 1] = (type(k) == "number" and "" or tostring(k) .. ":") .. tostring(x) end
            table.sort(t)
            v = "{" .. table.concat(t, " ") .. "}"
        end
        if v ~= nil then parts[#parts + 1] = name .. "=" .. tostring(v) end
    end
    for _i, k in ipairs({ "cre_font", "copt_font_size", "copt_line_spacing", "copt_h_page_margins", "copt_t_page_margin",
            "copt_b_page_margin", "copt_font_base_weight", "copt_word_spacing", "copt_word_expansion", "copt_font_gamma",
            "copt_render_dpi" }) do add(k, G_reader_settings:readSetting(k)) end
    local a = G_reader_settings:readSetting("amboss_article_layout_v1")
    for k, v in pairs(type(a) == "table" and a or {}) do add("article." .. k, v) end
    table.sort(parts)
    return "CrossPlay LAYOUT " .. (#parts > 0 and table.concat(parts, ", ") or "KOReader's defaults")
end

return ReaderUX
