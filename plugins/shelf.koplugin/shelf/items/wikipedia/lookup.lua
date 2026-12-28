--[[--
Wikipedia from a book: the highlight menu's Wikipedia, the dictionary's Wikipedia button, a link to a Wikipedia page.

KOReader's own lookup asks wikipedia.org. CrossPlay keeps Wi-Fi manual (crossplay_nativewifi.lua declines every
connection nobody asked for by hand), so with Wi-Fi off that lookup returned without a word (Asir, Dec 28: "There are
some words that I'll try and highlight in a book to open a wiki article for and it doesn't show up").

With a Wikipedia pack on the device the text is looked up there, Wi-Fi or not: the article of that title (or of its
singular) opens; otherwise the app opens on its search, the text in the field and the matches under it. Only when the
pack has nothing and Wi-Fi is on does KOReader's online search run. With no pack: online as before, and with Wi-Fi off
a sentence says why nothing can be looked up.
]]
local logger = require("logger")
local _ = require("gettext")

local Lookup = {}

local MAX = 120 -- the search field's own limit (screen.lua editQuery)
local QUOTES = { "\226\128\156", "\226\128\157", "\226\128\152", "\226\128\153", "\194\171", "\194\187" }

-- Spaces, quotes and punctuation round a selection go; a closing bracket stays when its opening one is inside
-- ("Mercury (planet)"), and brackets round the whole selection go with it.
local function trim(s)
    while true do
        local t = s:gsub("^%s+", ""):gsub("%s+$", "")
        for _i, q in ipairs(QUOTES) do
            if t:sub(1, #q) == q then t = t:sub(#q + 1) end
            if #t >= #q and t:sub(-#q) == q then t = t:sub(1, -#q - 1) end
        end
        if t:sub(1, 1):match("%p") then t = t:sub(2) end
        local last = t:sub(-1)
        if last:match("%p") and not (last == ")" and t:find("(", 1, true)) then t = t:sub(1, -2) end
        if t == s then return s end
        s = t
    end
end

--- The selection as a title: one line, nothing round it, at most 120 bytes and never half a character.
function Lookup.clean(text)
    local s = tostring(text or ""):gsub("\194\160", " "):gsub("%s+", " ")
    s = trim(s)
    if #s > MAX then
        s = s:sub(1, MAX):gsub("[\192-\255][\128-\191]*$", function(c)
            local lead = c:byte(1)
            local need = lead >= 240 and 4 or lead >= 224 and 3 or 2
            return #c == need and c or ""
        end)
        s = trim(s)
    end
    return s
end

--- Titles to try, the text itself first, then the singular of its last word: fractures, arteries, vertebrae, bronchi.
function Lookup.variants(text)
    local out, seen = {}, {}
    local function add(s)
        if s ~= "" and not seen[s] then
            seen[s] = true
            out[#out + 1] = s
        end
    end
    add(text)
    local head, last = text:match("^(.-)(%a+)$")
    if last and #last > 3 then
        local low = last:lower()
        if low:sub(-3) == "ies" then add(head .. last:sub(1, -4) .. "y") end
        if low:sub(-2) == "ae" then add(head .. last:sub(1, -2)) end
        if low:sub(-1) == "i" then add(head .. last:sub(1, -2) .. "us") end
        if low:match("[sxz]es$") or low:match("[cs]hes$") then add(head .. last:sub(1, -3)) end
        local two = low:sub(-2)
        if low:sub(-1) == "s" and two ~= "ss" and two ~= "us" and two ~= "is" then add(head .. last:sub(1, -2)) end
    end
    return out
end

--- Shows the text from the pack on the device. False, with nothing shown, when there is no pack, the text is empty,
-- or the pack has neither the title nor a match while `net` says the reader is online (the online search may know it).
function Lookup.open(text, net)
    local Cls = require("shelf/items/wikipedia/screen")
    local Pack = require("shelf/items/wikipedia/pack")
    local root = Cls.root_dir or Cls.defaultRoot()
    local ok, packs = pcall(Pack.discover, root)
    if not ok or type(packs) ~= "table" or #packs == 0 then return false end
    local clean = Lookup.clean(text)
    if clean == "" then return false end
    local screen = Cls:new{ item_id = "wikipedia", title = _("Wikipedia") }
    local entry, matches = screen:lookupPrepare(clean, Lookup.variants(clean))
    if not entry and (matches or 0) == 0 and net and net:isOnline() then
        pcall(screen.closePack, screen)
        return false
    end
    screen:show()
    local opened = screen:lookupFinish(entry)
    logger.info(string.format("Wikipedia: a lookup from a book %s",
        opened and "opened its article" or string.format("shows the search, %d match(es)", matches or 0)))
    return true
end

--- Hooks KOReader's lookup (ReaderWikipedia.lookupWikipedia, which the highlight menu, the dictionary's button and
-- Wikipedia links all reach). Once; true when it hooked.
function Lookup.install(ReaderWikipedia, NetworkMgr)
    ReaderWikipedia = ReaderWikipedia or require("apps/reader/modules/readerwikipedia")
    if type(ReaderWikipedia) ~= "table" or type(ReaderWikipedia.lookupWikipedia) ~= "function" then return false end
    if ReaderWikipedia._shelf_offline_lookup then return false end
    local online = ReaderWikipedia.lookupWikipedia
    ReaderWikipedia.lookupWikipedia = function(self, word, ...)
        local net = NetworkMgr or require("ui/network/manager")
        local ok, shown = pcall(Lookup.open, word, net)
        if not ok then logger.warn("Wikipedia: the lookup in the pack failed:", shown) end
        if ok and shown then return end
        if not net:isOnline() then
            local UIManager = require("ui/uimanager")
            local InfoMessage = require("ui/widget/infomessage")
            UIManager:show(InfoMessage:new{
                text = _("Wikipedia is not on this reader, and Wi-Fi is off.\n\nGet it from Apps > Wikipedia, or turn Wi-Fi on to look this up online."),
                timeout = 5,
            })
            return
        end
        return online(self, word, ...)
    end
    ReaderWikipedia._shelf_offline_lookup = true
    return true
end

return Lookup
