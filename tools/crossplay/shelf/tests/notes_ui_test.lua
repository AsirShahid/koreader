-- UI test for Notes in headless KOReader.
--   KO_DISPLAY=:119 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/notes_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/notes/core")
local Library = require("shelf/items/notes/library")
local Store = require("shelf/lib/store")
local lfs = require("libs/libkoreader-lfs")

-- Never touch the real home folder: use a private storage root.
local ROOT = (os.getenv("KO_HOME") or "/tmp") .. "/notes_root"
os.execute("rm -rf '" .. ROOT .. "'")
lfs.mkdir(ROOT)
Library.root_override = ROOT
local DIR = ROOT .. "/notes"
lfs.mkdir(DIR)
Store.clear("notes")

local function put(name, data)
    local f = assert(io.open(DIR .. "/" .. name .. ".md", "wb"))
    f:write(data)
    f:close()
end
local function get(name)
    local f = io.open(DIR .. "/" .. name .. ".md", "rb")
    if not f then return nil end
    local d = f:read("*a")
    f:close()
    return d
end

-- Seed notes the way a person would drop them over USB.
put("Packing", "- [x] Passport\n- [ ] Charger\n- [ ] Toothbrush\n- [ ] Sunscreen\n")
put("Recipe", "Pancakes\n\nFlour 200g\nMilk 300ml\nTwo eggs, a pinch of salt, and a little butter for the pan.\nWhisk until smooth and rest for ten minutes.\n")
local long = {}
for i = 1, 30 do
    long[#long + 1] = (i % 7 == 0 and "- [x] " or "- [ ] ") .. "Item " .. i ..
        ((i % 5 == 0) and " with a much longer description that has to wrap onto a second and maybe even a third line of the list" or "")
end
long[#long + 1] = "- [ ] https://example.com/a/really/long/address/that/has/no/spaces/and/must/be/split/at/a/character/boundary/to/fit"
put("Long", table.concat(long, "\n") .. "\n")

local S
-- KOReader shows a "Saved" notification over a dialog; close those so the dialog is on top again.
local function clearNotifications()
    local Notification = require("ui/widget/notification")
    local UIManager = require("ui/uimanager")
    for _i = 1, 5 do
        local found
        for _j, w in ipairs(UIManager._window_stack) do
            if getmetatable(w.widget) == Notification then found = w.widget break end
        end
        if not found then break end
        UIManager:close(found)
    end
end
local function typeInto(text)
    local d = H.top()
    d:setInputText(text, true)
end
local function cardY(name)
    local w, h = S:bodySize()
    local L = S:deckLayout(w, h)
    local i = S.lib:find(name)
    if not i then
        local names = {}
        for _k, e in ipairs(S.lib.entries) do names[#names + 1] = e.name end
        H.say("cardY: no " .. name .. "; view=" .. tostring(S.view) .. " entries=" .. table.concat(names, "|") ..
            " dir=" .. io.popen("ls '" .. DIR .. "'"):read("*a"):gsub("\n", "|") .. " dirpath=" .. S.lib.dir)
    end
    local slot = (i - 1) % L.cap
    return (slot + 0.5) * L.card_h, math.floor((i - 1) / L.cap) + 1
end
local function rowY(i)
    local w, h = S:bodySize()
    local lay = S:layout(w, h)
    local cy = lay.strip_h
    local first = lay.starts[S.note_page]
    for k = first, i - 1 do cy = cy + lay.items[k].h + lay.spare end
    return cy + (lay.items[i].h + lay.spare) / 2
end
local function openNote(name)
    local y, page = cardY(name)
    S.deck_page = page
    H.tapBody(300, y)
end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local apps = shelf:items("apps")
        local found = false
        for _i, d in ipairs(apps) do if d.id == "notes" then found = true end end
        H.check("Notes is listed under Apps", found)
        shelf:showFolder("apps")
    end },
    { 1, function()
        H.shot("notes-00-apps-shelf")
        H.closeDialogs()
        S = H.open("notes")
        H.check("screen opened", S and S.item_id == "notes")
        H.check("default storage root resolves to a folder", type(Library.rootDir()) == "string")
        H.check("notes folder is <root>/notes", S.lib.dir == DIR, S.lib.dir)
        H.check("deck shows the three seeded notes, alphabetical", S.lib:count() == 3 and S.lib.entries[1].name == "Long"
            and S.lib.entries[2].name == "Packing" and S.lib.entries[3].name == "Recipe")
        H.check("list card has a tally", S.lib.entries[2].has_tasks and S.lib.entries[2].done == 1 and S.lib.entries[2].total == 4)
        H.check("note card has a preview", S.lib.entries[3].preview == "Pancakes")
        H.shot("notes-01-deck")
    end },
    { 0.5, function()
        openNote("Packing")
        H.check("tap on a card opens the note", S.view == "note" and S.name == "Packing")
        H.check("list has four rows and is a list", #S.rows == 4 and S.kind == "list")
        H.shot("notes-02-list-open")
    end },
    { 0.5, function()
        H.tapBody(300, rowY(2))
        H.check("tapping a row ticks it", S.rows[2].checked)
        H.check("the tick is written to the file at once", get("Packing"):find("%- %[x%] Charger") ~= nil, get("Packing"))
        H.tapBody(300, rowY(1))
        H.check("tapping a ticked row unticks it", not S.rows[1].checked and get("Packing"):find("%- %[ %] Passport") ~= nil)
        H.tapBody(300, rowY(1))
        H.check("ticked again", S.rows[1].checked)
        H.shot("notes-03-list-ticked")
    end },
    { 0.5, function()
        H.press("Add")
    end },
    { 0.8, function()
        H.check("Add opens an input dialog", H.top().getInputText ~= nil)
        typeInto("Batteries")
        H.shot("notes-04-add-dialog")
        H.press("Add")
    end },
    { 0.8, function()
        H.check("item added to the file", get("Packing"):find("%- %[ %] Batteries\n") ~= nil, get("Packing"))
        H.check("the dialog stays up for the next item", H.top().getInputText ~= nil)
        typeInto("Socks")
        H.press("Add")
    end },
    { 0.8, function()
        H.check("second item added", get("Packing"):find("%- %[ %] Socks\n") ~= nil)
        typeInto("A very long last item that needs two lines on the screen because it keeps going and going")
        H.press("Done")
    end },
    { 0.8, function()
        H.check("Done adds the typed item and closes the dialog", H.top() == S and #S.rows == 7, #S.rows)
        H.check("kind of file unchanged: still a list", Core.kindOf(Core.parse(get("Packing"))) == "list")
        H.shot("notes-05-list-added")
        H.press("Edit")
    end },
    { 0.8, function()
        local d = H.top()
        H.check("Edit opens a fullscreen editor", d.fullscreen == true and d.allow_newline == true)
        H.check("editor shows the items without tick boxes", d:getInputText():find("%[") == nil and d:getInputText():find("Passport") ~= nil, d:getInputText())
        H.shot("notes-06-editor")
        d:setInputText("Sunscreen\nPassport\nHat\nCharger\nBatteries", true)
        H.press("Save")
    end },
    { 0.5, function() clearNotifications() end },
    { 0.8, function()
        local doc = get("Packing")
        H.check("Save wrote the edit with ticks kept on their words",
            doc == "- [ ] Sunscreen\n- [x] Passport\n- [ ] Hat\n- [x] Charger\n- [ ] Batteries\n", doc)
        H.check("screen model follows the save", #S.rows == 5 and S.rows[2].checked)
        H.press("Close")
    end },
    { 0.8, function()
        H.check("closing the editor returns to the note", H.top() == S)
        H.shot("notes-07-after-edit")
        H.press("Clear done")
    end },
    { 0.5, function()
        H.check("Clear done removed the ticked items", get("Packing") == "- [ ] Sunscreen\n- [ ] Hat\n- [ ] Batteries\n", get("Packing"))
        H.press("All notes")
    end },
    { 0.5, function()
        H.check("All notes returns to the deck", S.view == "deck")
        H.press("+ List")
    end },
    { 0.8, function()
        typeInto("Groceries")
        H.shot("notes-08-name-dialog")
        H.press("OK")
    end },
    { 0.8, function()
        H.check("new list created and opened", S.view == "note" and S.name == "Groceries" and get("Groceries") == "")
        H.check("an empty list shows as a list", S.kind == "list")
        S:addLine("Milk"); S:addLine("Eggs"); S:addLine("Bread")
        H.check("lines added", get("Groceries") == "- [ ] Milk\n- [ ] Eggs\n- [ ] Bread\n", get("Groceries"))
        S:refresh()
        H.key("Back")
    end },
    { 0.5, function()
        H.check("Back from a note returns to the deck", S.view == "deck" and H.top() == S)
        H.press("+ Note")
    end },
    { 0.8, function()
        typeInto("A note with a name that is rather long indeed and so tests the title bar")
        H.press("OK")
    end },
    { 0.8, function()
        H.check("new note created", S.view == "note" and S.kind == "page" and #S.name > 40)
        S:addLine("First line of the diary.")
        S:addLine("A second, much longer paragraph that will certainly need to wrap across several lines of text on the screen so that the flowing layout is exercised properly.")
        S:addLine("Third.")
        H.check("a note stores plain lines with no tick boxes", get(S.name):find("%[") == nil, get(S.name))
        H.check("note stays a page", S.kind == "page")
        S:refresh("full")
    end },
    { 0.8, function()
        H.shot("notes-09-page-note")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("notes-10-menu")
        H.press("Rename")
    end },
    { 0.8, function()
        typeInto("Journal")
        H.press("OK")
    end },
    { 0.8, function()
        H.check("rename moved the file", get("Journal") ~= nil and S.name == "Journal" and S.title == "Journal")
        S:showMenu()
    end },
    { 0.8, function()
        H.press("Make it a list")
    end },
    { 0.8, function()
        local doc = get("Journal")
        H.check("make it a list wrote tick boxes", doc:find("^%- %[ %] First line of the diary%.\n") ~= nil and S.kind == "list", doc)
        S:showMenu()
    end },
    { 0.8, function()
        H.press("Make it a note")
    end },
    { 0.8, function()
        H.check("no ticks, so no confirmation, and the words came back",
            get("Journal"):find("%[") == nil and S.kind == "page")
        S:showMenu()
    end },
    { 0.8, function()
        H.press("Delete note")
    end },
    { 0.8, function()
        H.shot("notes-11-delete-confirm")
        H.press("Keep it")
    end },
    { 0.8, function()
        H.check("Keep it keeps the note", get("Journal") ~= nil and S.view == "note")
        S:showMenu()
    end },
    { 0.8, function()
        H.press("Delete note")
    end },
    { 0.8, function()
        H.press("Delete it")
    end },
    { 0.8, function()
        H.check("Delete it removes the file and returns to the deck", get("Journal") == nil and S.view == "deck" and not S.lib:find("Journal"))
        openNote("Recipe")
        H.check("a page note flows its paragraphs", S.kind == "page" and #S.rows == 5)
        H.shot("notes-12-recipe")
        S:enterDeck(); S:applyChrome()
        openNote("Long")
    end },
    { 0.8, function()
        H.check("long list opened", S.name == "Long" and #S.rows == 31)
        local w, h = S:bodySize()
        local lay = S:layout(w, h)
        H.check("long list spans several pages", #lay.starts >= 3, #lay.starts)
        local ok = true
        for i, it in ipairs(lay.items) do
            if it.h <= 0 then ok = false end
        end
        H.check("every item sits on exactly one page", ok and lay.item_page[#lay.items] == #lay.starts)
        H.shot("notes-13-long-page1")
        H.key("LPgFwd")
        H.check("page button turns to page 2", S.note_page == 2, S.note_page)
        H.shot("notes-14-long-page2")
        H.tapBody(300, rowY(lay.starts[2]))
        H.check("ticking works on page 2", S.rows[lay.starts[2]].checked)
        H.shot("notes-14b-wrapped-struck")
        S.note_page = #lay.starts
        S:refresh()
        H.shot("notes-14c-last-page")
        S.note_page = 2
        S:onBodySwipe("east")
        H.check("swipe goes back a page", S.note_page == 1)
        H.tapBody(w - 100, h - 20)
        H.check("tapping the page strip goes forward", S.note_page == 2)
        H.key("LPgBack")
        H.check("page back button", S.note_page == 1)
    end },
    { 0.8, function()
        -- Create an empty page note, close, reopen: its kind is remembered.
        S:openDeck()
        S:askNewName("page")
    end },
    { 0.8, function()
        typeInto("Blank")
        H.press("OK")
    end },
    { 0.8, function()
        H.check("empty page note created", S.name == "Blank" and S.kind == "page" and get("Blank") == "", tostring(S.name) .. " " .. tostring(S.view) .. " top=" .. tostring(H.top() and H.top().name))
        H.shot("notes-15-empty-note")
        S:openDeck()
        S:close()
    end },
    { 0.8, function()
        local saved = Store.load("notes")
        H.check("kind of the empty note saved", saved and saved.empty_kinds and saved.empty_kinds.Blank == "page")
        S = H.open("notes")
        H.check("reopened deck reads the folder", S.lib:count() == 5, S.lib:count())
        H.shot("notes-16-deck-reopened")
        openNote("Blank")
        H.check("empty note keeps its kind after reopening", S.kind == "page", S.kind)
    end },
    { 0.5, function()
        H.key("Back")
        H.key("Back")
    end },
    { 0.8, function()
        H.check("Back on the deck leaves the app", H.top() ~= S)
        os.execute("rm -rf '" .. ROOT .. "'")
    end },
})
