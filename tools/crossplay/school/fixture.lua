-- Made-up exams for the School tests, as reader-inbox's school_pack.py writes them. Nothing of a course is in here.
local F = {}
local rapidjson = require("rapidjson")
local lfs = require("libs/libkoreader-lfs")
local PIC = ("a1b2c3d4e5"):rep(2) .. ".png"
F.PIC = PIC

local function q(id, bank, sec, key, extra)
    local t = { id = id, bank = bank, title = "Quiz " .. id, sec = sec, key = key,
        stem = "<p>A made-up patient holds stone " .. id .. ". Which colour is it?</p>", brief = "The stone is the colour of the key.",
        expl = "<h3>More</h3><p>" .. ("Stones have colours, and this text is long enough to need a page of its own. "):rep(14) .. "</p>",
        choices = { { l = "A", h = "Red", why = "Red is the colour of bricks." }, { l = "B", h = "Green, and a name that is long enough to take a second line on the page of a small reader, as some do", why = "Green is grass." },
            { l = "C", h = "Blue", why = "Blue is the sky." }, { l = "D", h = "Black &amp; white", why = "That is two." } } }
    for k, v in pairs(extra or {}) do t[k] = v end
    return t
end

function F.lecture(id) return id == "phd1" and "L1" or "LB" end

function F.pack(id, course, exam, date)
    local qs = { q(id .. "-1", "quiz", { 1 }, "B"), q(id .. "-2", "quiz", { 1, 2 }, "C"), q(id .. "-3", "extra", { 1 }, "A"),
        q(id .. "-4", "extra", { 2 }, "D", { stem = '<p>What is in the picture?</p><img data-f="' .. PIC .. '"/>' }),
        { id = id .. "-5", bank = "quiz", title = "Quiz table", sec = { 2 }, mode = "multi", stem = "<p>Mark each one.</p>",
          choices = { { l = "A", h = "First" }, { l = "B", h = "Second" }, { l = "C", h = "Third" } },
          rows = { { id = id .. "-5-a", h = "Row one", key = "AC", why = "Both." }, { id = id .. "-5-b", h = "Row two", key = "B", why = "One." } } },
        { id = id .. "-6", bank = "quiz", title = "Quiz order", sec = { 2 }, mode = "order", stem = "<p>Put them in order.</p>",
          choices = { { l = "A", h = "1" }, { l = "B", h = "2" } },
          rows = { { id = id .. "-6-a", h = "Later", key = "B" }, { id = id .. "-6-b", h = "Earlier", key = "A" } } } }
    return { schema = 1, id = id, course = course, exam = exam, title = course .. " Exam " .. exam, date = date, content = "t1",
        banks = { { id = "quiz", name = "Course quizzes", n = 4 }, { id = "extra", name = "Extra", n = 2 } },
        sections = {
            { n = 1, title = "Stones", date = "2026-12-14", who = "A. Teacher", lecture = F.lecture(id), core = "Stones have colours.",
              cards = { { id = "c1", title = "Which stone", clue = "Red and heavy", mech = "iron", ans = "a brick", points = { "Bricks are red.", "Bricks are heavy." }, trap = "Not every red thing is a brick.", star = "class" },
                  { id = "c2", title = "Which sky", clue = "Blue and far", ans = "the sky", figs = { { f = PIC, cap = "A picture." } } } },
              tables = { { title = "Colours", cols = { "Thing", "Colour", "Weight", "Place" }, rows = { { "Brick", "red", "heavy", "wall" }, { "Grass", "green", "light", "ground" } } },
                  { title = "Short", cols = { "Thing", "Colour" }, rows = { { "Sky", "blue" } } } },
              paths = { { title = "How a wall is made", steps = { { t = "Clay" }, { t = "Fire", note = "hot" }, { t = "Brick" } } } },
              differ = { "One says red, one says brown." }, goals = { "Name a stone." } },
            { n = 2, title = "Grass", date = "2026-12-15", html = "<h3>Grass</h3><p>" .. ("Grass is green. "):rep(120) .. "</p>" } },
        questions = qs, files = { [PIC] = F.size } }
end

local function write(path, s)
    local f = assert(io.open(path, "wb"))
    f:write(s)
    f:close()
end

--- The exams in `dir`, and their list. Returns the packs by id.
function F.write(dir)
    local root = os.getenv("CROSSPLAY_ROOT")
    local f = assert(io.open(root .. "/resources/koreader.png", "rb"))
    F.picture = f:read("*a")
    f:close()
    local w, h = F.picture:byte(17) * 2 ^ 24 + F.picture:byte(18) * 2 ^ 16 + F.picture:byte(19) * 256 + F.picture:byte(20),
        F.picture:byte(21) * 2 ^ 24 + F.picture:byte(22) * 2 ^ 16 + F.picture:byte(23) * 256 + F.picture:byte(24)
    F.size = { w = w, h = h, b = #F.picture }
    lfs.mkdir(dir)
    lfs.mkdir(dir .. "/files")
    write(dir .. "/files/" .. PIC, F.picture)
    local soon, later = os.date("%Y-%m-%d", os.time() + 4 * 86400), os.date("%Y-%m-%d", os.time() + 90 * 86400)
    local packs = { phd1 = F.pack("phd1", "PHD", 1, soon), bmd1 = F.pack("bmd1", "BMD", 1, later) }
    local list = {}
    for _i, id in ipairs({ "phd1", "bmd1" }) do
        local p, s = packs[id], rapidjson.encode(packs[id])
        write(dir .. "/" .. id .. ".json", s)
        list[#list + 1] = F.entry(p, s)
    end
    write(dir .. "/manifest.json", rapidjson.encode({ schema = 1, packs = list }))
    return packs
end

function F.entry(p, s)
    return { id = p.id, course = p.course, exam = p.exam, title = p.title, date = p.date, content = p.content, questions = #p.questions,
        sections = #p.sections, bytes = #s, sha256 = require("ffi/sha2").sha256(s), files = 1, file_bytes = F.size.b,
        index = { { n = 1, t = "Stones", q = 3, l = F.lecture(p.id) }, { n = 2, t = "Grass", q = 4 } } }
end

return F
