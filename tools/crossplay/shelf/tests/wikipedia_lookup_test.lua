-- Wikipedia from a book (the highlight menu, the dictionary's button, a Wikipedia link): the pack on the device answers.
-- Asir, Dec 28: "There are some words that I'll try and highlight in a book to open a wiki article for and it doesn't
-- show up." KOReader's own lookup asks wikipedia.org, and CrossPlay keeps Wi-Fi manual, so with Wi-Fi off it was
-- declined without a word. Uses the committed fixture pack (gen/wikipedia/fixture-host/en) as the card's pack.
--   KO_DISPLAY=:119 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/wikipedia_lookup_test.lua <shots dir> 200
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local ROOT = os.getenv("CROSSPLAY_ROOT")
local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local TMP = (os.getenv("TMPDIR") or "/tmp") .. "/wikipedia-lookup-test"
local CARD, EMPTY = TMP .. "/card/wikipedia", TMP .. "/empty/wikipedia"
os.execute("rm -rf '" .. TMP .. "' && mkdir -p '" .. CARD .. "' '" .. EMPTY .. "'")
local copied = os.execute("cp -r '" .. ROOT .. "/tools/crossplay/shelf/gen/wikipedia/fixture-host/en/.' '" .. CARD .. "/'")

local Lookup = require("shelf/items/wikipedia/lookup")
local Cls = require("shelf/items/wikipedia/screen")
local RealRW = require("apps/reader/modules/readerwikipedia")

-- A stand-in for KOReader's lookup and the network: what reached wikipedia.org, and whether Wi-Fi is up.
local online_asked = {}
local net = { up = false }
local Net = { isOnline = function() return net.up end }
local RW = { lookupWikipedia = function(_self, word) online_asked[#online_asked + 1] = word end }

local function screen()
    local st = UIManager._window_stack
    for i = #st, 1, -1 do
        local w = st[i].widget
        if type(w) == "table" and w.item_id == "wikipedia" and w.lookupPrepare then return w end
    end
end
local function notice()
    local st = UIManager._window_stack
    for i = #st, 1, -1 do
        if getmetatable(st[i].widget) == InfoMessage then return st[i].widget end
    end
end
local function done(s) s:closePack() UIManager:close(s) end
local function title(s) return s and s.article and s.article.title end
local function has(list, v)
    for _i, x in ipairs(list) do if x == v then return true end end
    return false
end

H.run({
    { 1, function()
        H.check("the fixture pack is on the card", copied == 0 or copied == true)
        H.check("Shelf hooked KOReader's Wikipedia lookup at start", RealRW._shelf_offline_lookup == true)
        local q = Lookup.clean("  \u{201C}Test hub,\u{201D} ")
        H.check("clean: quotes, a comma and spaces round a selection go", q == "Test hub", q)
        H.check("clean: a bracket that belongs to the title stays", Lookup.clean("Mercury (planet).") == "Mercury (planet)")
        H.check("clean: brackets round the whole selection go", Lookup.clean("(fracture)") == "fracture")
        H.check("clean: a line break is a space", Lookup.clean("bone\nfracture") == "bone fracture")
        H.check("clean: never half a character at 120 bytes", #Lookup.clean(string.rep("\u{00E9}", 80)) == 120)
        H.check("variants: the text itself first", Lookup.variants("Test hubs")[1] == "Test hubs")
        H.check("variants: fractures, fracture", has(Lookup.variants("fractures"), "fracture"))
        H.check("variants: arteries, artery", has(Lookup.variants("arteries"), "artery"))
        H.check("variants: vertebrae, vertebra", has(Lookup.variants("vertebrae"), "vertebra"))
        H.check("variants: bronchi, bronchus", has(Lookup.variants("bronchi"), "bronchus"))
        H.check("variants: diagnosis and virus are not cut", #Lookup.variants("diagnosis") == 1 and #Lookup.variants("virus") == 1)
        H.check("installs on a lookup", Lookup.install(RW, Net) == true)
        H.check("... once", Lookup.install(RW, Net) == false)
        Cls.root_dir = CARD
        RW:lookupWikipedia("test hubs")
    end },
    { 1, function()
        local s = screen()
        if not s then return "wait" end
        H.check("Wi-Fi off: a plural selection opens the article of its singular", s.view == "article" and title(s) == "Test hub",
            tostring(s.view) .. " " .. tostring(title(s)))
        H.check("... and nothing was asked of wikipedia.org", #online_asked == 0)
        H.shot("wl-01-article")
        done(s)
        RW:lookupWikipedia("Essay")
    end },
    { 1, function()
        local s = screen()
        if not s then return "wait" end
        H.check("a redirect opens its article", s.view == "article" and title(s) == "Long essay", tostring(title(s)))
        done(s)
        RW:lookupWikipedia("long")
    end },
    { 1, function()
        local s = screen()
        if not s then return "wait" end
        local names = {}
        for _i, e in ipairs(s.results or {}) do names[#names + 1] = e.title end
        H.check("no title of that name: the search, the text in its field and its matches under it",
            s.view == "search" and s.query == "long" and has(names, "Long essay"), s.view .. " [" .. table.concat(names, "|") .. "]")
        H.shot("wl-02-search")
        done(s)
        RW:lookupWikipedia("qqqq nothing like it")
    end },
    { 1, function()
        local s = screen()
        if not s then return "wait" end
        H.check("nothing matches, Wi-Fi off: the search shows it, not silence",
            s.view == "search" and #(s.results or {}) == 0 and s.query == "qqqq nothing like it")
        H.check("... and nothing was asked online", #online_asked == 0)
        done(s)
        net.up = true
        RW:lookupWikipedia("qqqq nothing like it")
    end },
    { 1, function()
        H.check("nothing matches, Wi-Fi on: the online search runs", #online_asked == 1 and screen() == nil, tostring(#online_asked))
        RW:lookupWikipedia("Test hub")
    end },
    { 1, function()
        local s = screen()
        if not s then return "wait" end
        H.check("Wi-Fi on and the pack has it: the pack, not wikipedia.org", title(s) == "Test hub" and #online_asked == 1)
        done(s)
        -- Only a legacy German pack: it must not intercept a book lookup or ask for a choice.
        local copied_de = os.execute("cp -r '" .. ROOT .. "/tools/crossplay/shelf/gen/wikipedia/fixture-host/de' '" .. EMPTY .. "/'")
        Cls.root_dir = EMPTY
        H.check("German alone is not an offline lookup source", (copied_de == 0 or copied_de == true) and not Lookup.open("Test hub", { isOnline = function() return false end }))
        if screen() then done(screen()) end
        net.up = false
        RW:lookupWikipedia("Test hub")
    end },
    { 1, function()
        local n = notice()
        H.check("no pack, Wi-Fi off: a sentence says why", n ~= nil and tostring(n.text):find("Wi-Fi is off", 1, true) ~= nil,
            n and n.text or "nothing shown")
        H.check("... and nothing was asked online", #online_asked == 1)
        H.shot("wl-03-no-pack")
        if n then UIManager:close(n) end
        net.up = true
        RW:lookupWikipedia("Test hub")
    end },
    { 1, function()
        H.check("no pack, Wi-Fi on: KOReader's online lookup, as before", #online_asked == 2 and online_asked[2] == "Test hub")
        Cls.root_dir = nil
        os.execute("rm -rf '" .. TMP .. "'")
    end },
})
