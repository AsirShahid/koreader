--[[--
Reader for the converted deck files on the storage root, port of CrossPlay's StudyDeck.cpp.
Byte-compatible with what tools_local/study/anki_to_deck.py writes (and what the X4 reads):

    <root>/study/<slug>/deck.dat   immutable notes (versions 2 and 3, 7 or 8 fields)
                         cards.dat  32-byte scheduling record per note, rewritten in place
                         revlog.dat append-only review journal (see session.lua)
                         meta.dat   FSRS weights, steps, limits, name
                         images.dat optional sentence photographs (images.lua)

Nothing is loaded whole: a note is read with two small reads, a card with one 32-byte read.
Pure LuaJIT, no KOReader modules.
]]

local B = require("shelf/items/study/bytes")
local ffi = require("ffi")

local Deck = {}
Deck.__index = Deck

Deck.DECK_MAGIC = "XSTUDYD\0"
Deck.META_MAGIC = "XSTUDYM\0"
Deck.FORMAT_VERSION = 3
Deck.MIN_FORMAT_VERSION = 2
Deck.FIELD_COUNT = 8
Deck.MAX_NOTE_BYTES = 1024
Deck.CARD_RECORD_SIZE = 32
Deck.MAX_LEARNING_STEPS = 6
Deck.NUM_PARAMS = 19

-- Field order in deck.dat (all strings): index 0..7.
Deck.FIELDS = { "headword", "reading", "meaning", "part_of_speech", "sentence",
    "sentence_reading", "sentence_meaning", "cloze_question" }

local META_SENTENCE_ON_QUESTION = 1
local META_HEADER = 8 + 2 + 2 + Deck.NUM_PARAMS * 4 + 4 + 12 + 8 + 1 + 2 + Deck.MAX_LEARNING_STEPS * 8 + 1

local function versionSupported(v) return v >= Deck.MIN_FORMAT_VERSION and v <= Deck.FORMAT_VERSION end

ffi.cdef[[
typedef struct {
    int64_t id;
    float stability;
    float difficulty;
    int32_t due;
    int32_t last;
    uint16_t reps;
    uint16_t lapses;
    uint8_t state;
    uint8_t step;
    uint16_t due_minute;
} study_card_rec;
]]
assert(ffi.sizeof("study_card_rec") == 32, "card record must be 32 bytes")
Deck.CardRec = "study_card_rec"

--- Day numbering shared with Anki: whole days since the collection was created.
function Deck.dayNumber(meta, now)
    local elapsed = now - meta.collection_created
    if elapsed < 0 then return 0 end
    return math.floor(elapsed / 86400)
end

--- Decodes 32-byte card records out of a string (any number of them), calling fn(index, card)
--- through a table. Returns a list of card tables when `into` is nil.
local rec = ffi.new("study_card_rec[1]")

local function decodeCard(s, offset)
    ffi.copy(rec, ffi.cast("const char*", s) + offset, 32)   -- copy: the string may be unaligned
    local r = rec[0]
    return {
        id = tonumber(r.id), stability = r.stability, difficulty = r.difficulty,
        due = r.due, last = r.last, reps = r.reps, lapses = r.lapses,
        state = r.state, step = r.step, due_minute = r.due_minute,
    }
end
Deck.decodeCard = decodeCard

local function encodeCard(c)
    local r = rec[0]
    r.id = c.id or 0
    r.stability = c.stability or 0
    r.difficulty = c.difficulty or 0
    r.due = c.due or 0
    r.last = c.last or -1
    r.reps = c.reps or 0
    r.lapses = c.lapses or 0
    r.state = c.state or 0
    r.step = c.step or 0
    r.due_minute = c.due_minute or 0
    return ffi.string(rec, 32)
end
Deck.encodeCard = encodeCard

--- Parses meta.dat from a source. Returns the meta table or nil.
function Deck.parseMeta(src)
    local h = src:read(0, META_HEADER)
    if not h then return nil end
    if h:sub(1, 8) ~= Deck.META_MAGIC then return nil end
    if not versionSupported(B.u16(h, 8)) then return nil end
    local meta = { learn_steps = {}, relearn_steps = {}, params = {} }
    meta.sentence_on_question = (B.u16(h, 10) % 2) == META_SENTENCE_ON_QUESTION
    local p = 12
    local any = false
    for i = 1, Deck.NUM_PARAMS do
        meta.params[i] = B.f32(h, p + (i - 1) * 4)
        if meta.params[i] ~= 0 then any = true end
    end
    meta.has_params = any
    p = p + Deck.NUM_PARAMS * 4
    meta.desired_retention = B.f32(h, p)
    meta.maximum_interval = B.i32(h, p + 4)
    meta.new_per_day = B.i32(h, p + 8)
    meta.reviews_per_day = B.i32(h, p + 12)
    p = p + 16
    meta.collection_created = B.i64(h, p)
    meta.rollover_hour = B.u8(h, p + 8)
    p = p + 9
    local nl, nr = B.u8(h, p), B.u8(h, p + 1)
    nl = nl > Deck.MAX_LEARNING_STEPS and Deck.MAX_LEARNING_STEPS or nl
    nr = nr > Deck.MAX_LEARNING_STEPS and Deck.MAX_LEARNING_STEPS or nr
    p = p + 2
    for i = 1, nl do meta.learn_steps[i] = B.f32(h, p + (i - 1) * 4) end
    for i = 1, nr do meta.relearn_steps[i] = B.f32(h, p + (Deck.MAX_LEARNING_STEPS + i - 1) * 4) end
    p = p + Deck.MAX_LEARNING_STEPS * 8
    local name_len = B.u8(h, p)
    local copy = name_len < 63 and name_len or 63
    meta.name = ""
    if copy > 0 then
        local name = src:read(META_HEADER, copy)
        if not name then return nil end
        meta.name = name
    end
    -- A retention target outside this band is a corrupt file, not a preference.
    if not (meta.desired_retention > 0.5 and meta.desired_retention < 0.999) then meta.desired_retention = 0.9 end
    if meta.maximum_interval < 1 then meta.maximum_interval = 36500 end
    if meta.rollover_hour > 23 then meta.rollover_hour = 4 end
    return meta
end

--- Opens a deck from three sources: meta (read), deck (read), cards (read/write).
--- Returns a Deck or nil, reason.
function Deck.new(meta_src, deck_src, cards_src)
    local self = setmetatable({}, Deck)
    self.meta = Deck.parseMeta(meta_src)
    if not self.meta then return nil, "meta.dat is not a study deck file (or a newer format)" end
    local h = deck_src:read(0, 16)
    if not h or h:sub(1, 8) ~= Deck.DECK_MAGIC then return nil, "deck.dat is not a study deck file" end
    if not versionSupported(B.u16(h, 8)) then return nil, "deck.dat has an unsupported format version" end
    local fields = B.u8(h, 10)
    if fields ~= Deck.FIELD_COUNT and fields ~= Deck.FIELD_COUNT - 1 then return nil, "deck.dat has an unknown record shape" end
    local count = B.u32(h, 12)
    -- The index is count+1 uint32s and has to fit: this catches a truncated copy.
    if count == 0 or count > 4000000 then return nil, "deck.dat is empty or damaged" end
    if 16 + (count + 1) * 4 > deck_src:size() then return nil, "deck.dat is cut short" end
    self.note_count = count
    self.field_count = fields
    self.deck_src, self.cards_src = deck_src, cards_src
    return self
end

--- Opens <dir>/{meta,deck,cards}.dat from the disk. Returns a Deck or nil, reason.
function Deck.openDir(dir)
    local meta = B.openFile(dir .. "/meta.dat", "rb")
    local deck = B.openFile(dir .. "/deck.dat", "rb")
    -- r+b without truncation: opening cards.dat for update must never erase scheduling state.
    local cards = B.openFile(dir .. "/cards.dat", "r+b")
    if not (meta and deck and cards) then
        for _i, s in ipairs({ meta or false, deck or false, cards or false }) do if s then s:close() end end
        return nil, "missing deck files"
    end
    local d, why = Deck.new(meta, deck, cards)
    if not d then
        meta:close(); deck:close(); cards:close()
        return nil, why
    end
    d.dir = dir
    d.meta_src = meta
    return d
end

function Deck:close()
    if self.cards_src and self.cards_src.flush then self.cards_src:flush() end
    for _i, s in ipairs({ self.meta_src or false, self.deck_src or false, self.cards_src or false }) do
        if s and s.close then s:close() end
    end
end

--- Reads one note (index 0..count-1). Returns a table or nil.
--- Fields are strings: headword, reading, meaning, part_of_speech, sentence, sentence_reading,
--- sentence_meaning, cloze_question. emphasis_offset/emphasis_length are in codepoints.
function Deck:loadNote(index)
    if index < 0 or index >= self.note_count then return nil end
    local bounds = self.deck_src:read(16 + index * 4, 8)
    if not bounds then return nil end
    local start, stop = B.u32(bounds, 0), B.u32(bounds, 4)
    if stop <= start or stop > self.deck_src:size() then return nil end
    local len = stop - start
    -- Reject rather than truncate: a clipped UTF-8 sequence draws as garbage.
    if len > Deck.MAX_NOTE_BYTES then return nil end
    local s = self.deck_src:read(start, len)
    if not s then return nil end
    local note = { emphasis_offset = 0, emphasis_length = 0 }
    local pos = 0
    for f = 0, self.field_count - 1 do
        if pos + 2 > len then return nil end
        local flen = B.u16(s, pos)
        pos = pos + 2
        if pos + flen > len then return nil end
        local text
        if f == 4 then
            -- The sentence always ends in two bytes that are the emphasis span, not text.
            if flen < 2 then return nil end
            note.emphasis_offset = B.u8(s, pos + flen - 2)
            note.emphasis_length = B.u8(s, pos + flen - 1)
            text = s:sub(pos + 1, pos + flen - 2)
        else
            text = s:sub(pos + 1, pos + flen)
        end
        note[Deck.FIELDS[f + 1]] = text
        pos = pos + flen
    end
    for f = self.field_count, Deck.FIELD_COUNT - 1 do note[Deck.FIELDS[f + 1]] = "" end   -- a v2 deck has 7
    -- A note with a non-empty clozeQuestion is a cloze card: that is the whole marker.
    note.is_cloze = #note.cloze_question > 0
    return note
end

function Deck:loadCard(index)
    if index < 0 or index >= self.note_count then return nil end
    local s = self.cards_src:read(index * 32, 32)
    if not s then return nil end
    return decodeCard(s, 0)
end

function Deck:storeCard(index, card)
    if index < 0 or index >= self.note_count then return false end
    if (index + 1) * 32 > self.cards_src:size() then return false end   -- cards.dat never grows
    return self.cards_src:write(index * 32, encodeCard(card)) and true or false
end

--- Anki card id at a position (0 when unreadable).
function Deck:cardIdAt(index)
    if index < 0 or index >= self.note_count then return 0 end
    local s = self.cards_src:read(index * 32, 8)
    return s and B.i64(s, 0) or 0
end

-- The card left open across a leave or a sleep ----------------------------------------

Deck.RESUME_VERSION = 3
Deck.RESUME_BYTES = 14

--- Returns { id, index, face } (face 0 question, 1 answer) or nil when malformed.
function Deck.parseResume(s, note_count)
    if type(s) ~= "string" or #s ~= Deck.RESUME_BYTES then return nil end
    if B.u8(s, 0) ~= Deck.RESUME_VERSION then return nil end
    local id, index, face = B.i64(s, 1), B.i32(s, 9), B.u8(s, 13)
    if face > 1 then return nil end
    if index < 0 or index >= note_count then return nil end
    return { id = id, index = index, face = face }
end

function Deck.writeResume(id, index, face)
    return B.pu8(Deck.RESUME_VERSION) .. B.pi64(id) .. B.pi32(index) .. B.pu8(face)
end

--- The index the record really names, or -1. A record with an id is a hint at a position: it is checked
--- first, then the deck is searched, and a card that is nowhere any more is nobody's to resume.
function Deck.resolveResumeIndex(record, note_count, id_at)
    if record.index < 0 or record.index >= note_count then return -1 end
    if record.id == 0 then return record.index end
    if id_at(record.index) == record.id then return record.index end
    for i = 0, note_count - 1 do
        if i ~= record.index and id_at(i) == record.id then return i end
    end
    return -1
end

return Deck
