-- School: questions and guide on made-up exams, answers kept and merged, packs and pictures fetched (a stub server).
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local F = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/school/fixture.lua")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local rapidjson = require("rapidjson")
local Data, Sync, packs
local Draw = require("shelf/lib/draw")
local root = require("datastorage"):getDataDir() .. "/school-test"
local function v() return H.screen():top() end
local function paint() UIManager:forceRePaint() end
local function button(text)
    for _i, row in ipairs(H.screen():getButtons() or {}) do for _j, b in ipairs(row) do if b.text == text then return b end end end
end
local function choice(letter)
    paint()
    local q = v()
    for _i, l in ipairs(q.qf:links(q.page)) do if l.uri == "c:" .. letter then return q:pad() + 150, (l.y0 + l.y1) / 2 + 4, l end end
end
local function cell(row, letter)
    paint()
    local q = v()
    for _i, r in ipairs(q:gridOn(q.page) or {}) do
        if r.row.id == row then for _j, c in ipairs(r.cells) do if c.letter == letter then return q:pad() + c.x + 5, c.y + 15 end end end
    end
end
local function state(id) return Data.state(id or "phd1") end

-- A server as reader-inbox is: its answers by exam, packs, pictures in one blob.
local S = { answers = { phd1 = {}, bmd1 = {} }, puts = {}, packs = {}, blobs = 0 }
local net = {}
function net.putJSON(url, body)
    local id = url:match("progress/(%w+)$")
    if S.down then return nil, "no answer" end
    local b = rapidjson.decode(body)
    S.puts[#S.puts + 1] = { id = id, body = b }
    local n = 0
    for k, x in pairs(b.cleared) do if S.answers[id][k] == x.was then S.answers[id][k] = nil end end
    for k, x in pairs(b.answers) do if not S.answers[id][k] then S.answers[id][k] = x.a; n = n + 1 end end
    local out = {}
    for k, a in pairs(S.answers[id]) do out[k] = a end
    return { ok = true, answers = out, flags = S.flags or {}, crossed = {}, counts = { answers = n } }
end
function net.getJSON() return rapidjson.decode(rapidjson.encode({ schema = 1, packs = S.packs })) end
function net.download(url, dest, _h, bytes)
    local s
    local id = url:match("pack/(%w+)$")
    if id then s = S.raw[id] else
        S.blobs = S.blobs + 1
        s = ""
        for name in url:match("files/(.+)$"):gmatch("[^,]+") do s = s .. name .. " " .. #F.picture .. "\n" .. F.picture end
        if S.cut then s = s:sub(1, -50) else H.check("the size asked for is the size sent", #s == bytes, #s .. " " .. tostring(bytes)) end
    end
    local f = io.open(dest, "wb")
    f:write(s)
    f:close()
    return true
end
local creds = { server = "http://stub", headers = {} }
local function sync(get, opts)
    local o = { net = net }
    for k, x in pairs(opts or {}) do o[k] = x end
    local res = Sync.run(creds, Sync.request(nil, get), o)
    Data.forget()
    return Sync.apply(res), res
end

H.run({
    { 1, function()
        H.dismissInfo()
        H.shelf():discover()
        Data, Sync = require("shelf/items/school/data"), require("shelf/items/school/sync")
        Data.root = root
        H.open("school")
        paint()
        H.check("no exam yet: the page says how they come", v().empty:find("Sync") ~= nil and #v().pages[1] == 0)
        H.screen():leave()
        packs = F.write(root)
        Data.forget()
        H.open("school")
        H.shot("home")
        H.check("the exams are listed", #v().pages[1] == 2 and v().pages[1][1].r.text == "PHD Exam 1")
        H.check("an exam four days off says so", v().pages[1][1].r.sub:find("in 4 days") ~= nil, v().pages[1][1].r.sub)
        H.tapBody(200, 30)
    end },
    { 0.3, function()
        H.shot("exam")
        H.check("a tap opens the exam", H.screen().title == "PHD Exam 1", H.screen().title)
        H.screen():openSection(Data.pack("phd1"), 1)
        H.shot("section")
        H.check("a section: 3 questions, one source of its own each", v().pages[1][6].r.right == "0 / 2" or v().pages[1][5].r.right == "0 / 3", v().pages[1][5].r.right)
        H.screen():openSet(Data.pack("phd1"), { sec = 1 })
        H.shot("question")
        H.check("the first question of three", H.screen().title == "Question 1 of 3", H.screen().title)
        H.check("nothing picked: Skip, not Check", button("Skip") ~= nil and button("Check answer") == nil)
        local _x, _y, l = choice("B")
        H.check("a long choice takes two lines, and the letter stands at its first", #l.lines == 2 and l.lines[1].y0 < l.lines[2].y0, #l.lines)
        H.tapBody(choice("C"))
    end },
    { 0.3, function()
        H.check("a tap picks, and can be checked", v().pick == "C" and button("Check answer") ~= nil, v().pick)
        H.tapBody(choice("C"))
        H.check("a second tap takes it back", v().pick == nil and button("Skip") ~= nil)
        H.holdBody(choice("D"))
        H.check("a hold crosses out", state().crossed["phd1-1"] == "D", state().crossed["phd1-1"])
        H.holdBody(choice("A"))
        H.shot("crossed")
        H.check("two crossed out", state().crossed["phd1-1"] == "AD", state().crossed["phd1-1"])
        H.holdBody(choice("A"))
        H.check("and one back", state().crossed["phd1-1"] == "D")
        H.holdBody(choice("A"))
        H.tapBody(choice("A"))
        H.check("picking a crossed-out choice brings it back", v().pick == "A" and state().crossed["phd1-1"] == "D", state().crossed["phd1-1"])
        -- every height between the first and the last choice belongs to one
        local _x, y1 = choice("A"); local _x2, y2 = choice("D")
        local gaps = 0
        for y = y1, y2 do if not v():choiceAt(10, y) then gaps = gaps + 1 end end
        H.check("no dead strip between the choices", gaps == 0, gaps)
        H.tapBody(choice("C"))
        H.press("Check answer")
        H.shot("explanation")
        H.check("wrong is kept at once", Data.status(v().q, state()) == "wrong" and state().answers["phd1-1"].a == "C")
        H.check("the explanation is on screen", v().page == v():qpages() + 1)
        local n = v():pages()
        H.key("LPgBack"); H.shot("answered")
        H.check("a page back is the question, marked", v().page == v():qpages())
        H.tapBody(choice("B"))
        H.check("an answered question cannot be picked again", v().pick == "C")
        for _i = 1, n - v().page do H.key("LPgFwd") end
        H.check("the page button goes through the explanation", v().page == n and v().i == 1, v().page .. "/" .. n)
        H.key("LPgFwd")
        H.check("then to the next question", v().i == 2 and v().page == 1, v().i)
    end },
    { 0.3, function()
        H.tapBody(choice("C"))
        H.key("LPgFwd")
        H.check("the page button checks a picked answer", Data.status(v().q, state()) == "right")
        Data.flag("phd1", v().q, true)
        H.screen():close()
        H.check("closing goes one level up", H.screen().title:find("Stones") ~= nil, H.screen().title)
        H.screen():openSet(Data.pack("phd1"), { sec = 2 })
        H.check("a set starts at the first unanswered one", v().i == 2, v().i)
        H.shot("picture")
        local img
        paint()
        for _i, l in ipairs(v().qf:links(1)) do if l.uri:sub(1, 4) == "img:" then img = l end end
        H.check("its picture is on the page", img ~= nil and img.x1 - img.x0 > 50)
        H.tapBody(v():pad() + (img.x0 + img.x1) / 2, (img.y0 + img.y1) / 2)
    end },
    { 0.3, function()
        H.check("a tap on it shows it full screen", H.top() ~= H.screen() and H.top().file ~= nil)
        H.closeDialogs()
        v():jump(3)
        H.shot("table")
        H.tapBody(cell("phd1-5-a", "C")); H.tapBody(cell("phd1-5-a", "A")); H.tapBody(cell("phd1-5-b", "A"))
        H.check("more than one a row, in the order of the letters", v().pick["phd1-5-a"] == "AC" and v().pick["phd1-5-b"] == "A", v().pick["phd1-5-a"])
        H.shot("table-picked")
        H.press("Check answer")
        H.shot("table-explained")
        local st, right, n = Data.status(v().q, state())
        H.check("one row of two right is wrong", st == "wrong" and right == 1 and n == 2, st)
        v():jump(4)
        H.tapBody(cell("phd1-6-a", "A")); H.tapBody(cell("phd1-6-b", "A"))
        H.check("in an order a place belongs to one row", v().pick["phd1-6-a"] == nil and v().pick["phd1-6-b"] == "A")
        H.tapBody(cell("phd1-6-a", "B"))
        H.press("Check answer")
        H.check("the order is right", Data.status(v().q, state()) == "right")
        v():jump(5)
        H.shot("finished")
        H.check("after the last one: how it went", H.screen().title == "Set finished" and v().pages[1][1].r.text == "2 of 4 right", v().pages and v().pages[1][1].r.text)
    end },
    { 0.3, function()
        local p = Data.pack("phd1")
        H.check("missed: the two", #Data.ids(p, state(), { kind = "missed" }) == 2)
        H.check("flagged: the one", Data.ids(p, state(), { kind = "flagged" })[1] == "phd1-2")
        H.check("mixed: the two left", #Data.ids(p, state(), { kind = "mixed", n = 20 }) == 2)
        H.check("the counts for the lists", state().summary.done == 4 and state().summary.right == 2 and state().summary.sec[1] == 2, state().summary.done)
        -- Missed ones again: the saved answers stay
        H.screen():openMissed(p)
        H.shot("missed")
        H.tapBody(200, 30)
    end },
    { 0.3, function()
        local p = Data.pack("phd1")
        H.check("tried again, a missed question is open", v().i == 1 and not v():done() and v().q.id == "phd1-1" and v().pick == nil, H.screen().title)
        H.holdBody(choice("A"))
        H.check("crossing out there is its own", v().own.crossed["phd1-1"] == "A" and state().crossed["phd1-1"] == "D")
        H.tapBody(choice("B"))
        H.press("Check answer")
        H.check("right this time, and the saved answer is still the first one", Data.status(v().q, v():state()) == "right" and state().answers["phd1-1"].a == "C")
        v():jump(2)
        for row, l in pairs({ ["phd1-5-a"] = "A", ["phd1-5-b"] = "B" }) do H.tapBody(cell(row, l)) end
        H.press("Check answer")
        H.check("a table too", Data.status(v().q, v():state()) == "wrong" and state().answers["phd1-5-b"].a == "A")
        v():jump(3)
        H.shot("again-finished")
        H.check("how it went counts this sitting", v().pages[1][1].r.text == "1 of 2 right", v().pages[1][1].r.text)
        H.check("and the record does not change", #Data.ids(p, state(), { kind = "missed" }) == 2 and state().place.last == nil)
        -- Guide
        H.screen():openGuide(p, 1)
        H.shot("guide")
        paint()
        H.check("the guide has pages", v().f.pages >= 1)
        v().page = v():pages()
        H.screen():refreshBody()
        H.shot("guide-end")
        local rows = v().rows
        H.check("a guide ends with its questions: all, then each source", #rows == 3 and rows[1].bank == nil and rows[2].bank == "quiz" and rows[3].bank == "extra", #rows)
        H.check("... together, inside the page", v().rows_y + Draw.S(32 + 44 * 3) <= v().f.h, v().rows_y)
        H.tapBody(60, Draw.S(4) + v().rows_y + Draw.S(32 + 44 * 2 + 19))
        H.check("a tap opens that source's questions of the section", H.screen().title == "Question 1 of 1" and v().q.id == "phd1-3", H.screen().title)
        H.screen():close()
        paint()
        H.check("and closing it is the guide's end again", v().rows ~= nil and v().page == v():pages(), v().page)
        H.press("Test me")
        H.shot("card")
        local hidden = v().f:bottom(1)
        H.press("Show answer")
        paint()
        H.shot("card-shown")
        H.check("the answer comes with a tap", v().shown and v().f:bottom(1) > hidden)
        v():jump(3)
        H.shot("card-table")
        local l
        paint()
        for _i, x in ipairs(v().f:links(1)) do if x.uri == "t:1:2" then l = x end end
        H.tapBody(14 * 2 + l.x0 + 5, (l.y0 + l.y1) / 2 + 8)
        H.check("a tap uncovers one cell", v().open and v().open["t:1:2"] == true and not v().shown)
        v():jump(5)
        H.shot("cards-finished")
        H.check("after the last card: the questions", H.screen().title == "Cards finished" and v().pages[1][6].r.text == "Course quizzes", H.screen().title)
        -- text sizes
        H.screen():openSet(p, { sec = 1 })
        for _i = 1, 9 do H.screen():setSize(1) end
        H.shot("large")
        H.check("the largest text", H.screen().size == 24)
        -- a question of more than one page does not offer to go on before its last choices were seen
        local long = {}
        for k, x in pairs(p.byId["phd1-3"]) do long[k] = x end
        long.id, long.stem = "phd1-9", "<p>" .. ("A long story about a stone. "):rep(50) .. "</p>"
        p.byId["phd1-9"] = long
        H.screen():openSet(p, { ids = { "phd1-9" } })
        H.check("unseen choices: the button goes to them", v():pages() >= 2 and button("More choices") ~= nil and button("Finish") == nil, v():pages())
        for _i = 2, v():pages() do H.press("More choices") end
        H.check("... then it goes on", v().page == v():pages() and button("Finish") ~= nil, v().page)
        H.screen():close()
        for _i = 1, 9 do H.screen():setSize(-1) end
        H.shot("small")
        H.check("and the smallest", H.screen().size == 13)
        H.screen():setSize(4)
    end },
    { 0.3, function()
        -- Sync. What is on the server comes, what was answered here goes, nothing is lost either way.
        S.raw, S.packs = {}, {}
        for _i, id in ipairs({ "phd1", "bmd1" }) do S.raw[id] = rapidjson.encode(packs[id]); S.packs[_i] = F.entry(packs[id], S.raw[id]) end
        Data.writeFile(root .. "/manifest.json", rapidjson.encode({ packs = S.packs }))
        Data.forget()
        S.answers.phd1 = { ["phd1-3"] = "A", ["phd1-1"] = "C" }
        H.check("there is something to send", Data.unsent("phd1"))
        local sum = sync()
        H.check("five rows sent, one came", sum.sent == 5 and sum.came == 1 and sum.packs == 0, sum.sent .. "/" .. sum.came)
        H.check("the site has them", S.answers.phd1["phd1-5-a"] == "AC" and S.answers.phd1["phd1-2"] == "C")
        H.check("its answer is here", state().answers["phd1-3"].a == "A" and state().summary.done == 5, state().summary.done)
        H.check("the crossed-out one went up once", S.puts[1].body.crossed["phd1-1"].x == "D" and next(state().pending.crossed) == nil)
        sum = sync()
        H.check("again: nothing to do", sum.sent == 0 and sum.came == 0)
        -- Cleared here
        Data.clear("phd1", Data.pack("phd1").byId["phd1-1"])
        sync()
        H.check("an answer cleared here goes on the site", S.answers.phd1["phd1-1"] == nil and state().answers["phd1-1"] == nil)
        -- Cleared on the site
        S.answers.phd1["phd1-2"] = nil
        state().answers["phd1-2"].at = os.time() - 100
        local put = net.putJSON
        net.putJSON = function(u, b) local r = put(u, b); if u:find("phd1") then S.answers.phd1["phd1-2"] = nil; r.answers["phd1-2"] = nil end return r end
        sync()
        net.putJSON = put
        H.check("one dropped on the site goes here", state().answers["phd1-2"] == nil)
        -- No answer from the server: nothing is forgotten
        Data.answer("phd1", Data.pack("phd1").byId["phd1-2"], "A")
        S.down = true
        local _s, res = sync()
        S.down = nil
        H.check("the server is away: said, and the answer stays to be sent", res.err ~= nil and state().answers["phd1-2"].a == "A" and Data.unsent("phd1"))
        -- An answer given while the request was under way
        local req = Sync.request({ "phd1" })
        req.at.phd1 = os.time() - 5
        local r = Sync.run(creds, req, { net = net, answers_only = true })
        Data.answer("phd1", Data.pack("phd1").byId["phd1-4"], "D")
        Sync.apply(r)
        H.check("an answer given during a sync stays", state().answers["phd1-4"] and state().answers["phd1-4"].a == "D")
    end },
    { 0.3, function()
        -- A new edition, a picture cut short, then whole.
        os.remove(root .. "/files/" .. F.PIC)
        packs.phd1.title = "PHD Exam 1, second edition"
        S.raw.phd1 = rapidjson.encode(packs.phd1)
        S.packs[1] = F.entry(packs.phd1, S.raw.phd1)
        S.cut = true
        local sum, res = sync()
        H.check("pictures cut short: said, none half written", res.err ~= nil and sum.packs == 1 and lfs.attributes(root .. "/files/" .. F.PIC) == nil, res.err)
        S.cut = nil
        sum, res = sync()
        H.check("the next sync brings the rest", res.err == nil and sum.pictures == 1 and lfs.attributes(root .. "/files/" .. F.PIC, "size") == #F.picture, res.err)
        H.check("the new edition is here with the answers", Data.pack("phd1").title:find("second") ~= nil and state().answers["phd1-3"] ~= nil)
        local f = io.open(root .. "/files/" .. ("0"):rep(20) .. ".png", "wb"); f:write("x"); f:close()
        sum, res = sync()
        H.check("a picture no exam uses goes", res.swept == 1, res.swept)
        os.remove(root .. "/bmd1.json")
        Data.forget()
        sum = sync()
        H.check("an exam three months off is not fetched by itself", not Data.have("bmd1") and sum.packs == 0)
        sum = sync("bmd1")
        H.check("... but when it is asked for", Data.have("bmd1") and sum.packs == 1)
        Data.dropStates()
        H.check("the answers are on the disk", Data.state("phd1").answers["phd1-3"].a == "A")
        H.screen():leave()
    end },
})
