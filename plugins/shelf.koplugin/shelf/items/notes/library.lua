--[[--
Notes library: the notes folder on the device. Port of CrossPlay's NotesLibrary (device half).

The name of a note is its file name: <storage root>/notes/Shopping.md is the note called Shopping, so a person
can read and edit them over USB, and files dropped in the folder just appear. Every write goes to
"<name>.md.part" and is renamed, so a power cut costs the edit, never the note; a stray .part is swept on the
next scan.

Needs only lfs and io (no UI), so the core tests exercise it on a temporary folder.
]]

local Core = require("shelf/items/notes/core")
local lfs = require("libs/libkoreader-lfs")

local Library = {}
Library.__index = Library

Library.EXT = ".md"
Library.PART = ".part"
--- Tests (and nothing else) set this to use another storage root.
Library.root_override = nil

--- The storage root: the device's home folder (/mnt/ext1 on the Verta), else KOReader's home_dir setting.
function Library.rootDir()
    if Library.root_override then return Library.root_override end
    local ok, Device = pcall(require, "device")
    local root = ok and Device and Device.home_dir or nil
    if (not root or root == "") and rawget(_G, "G_reader_settings") then
        root = G_reader_settings:readSetting("home_dir")
    end
    if not root or root == "" then root = "." end
    return (root:gsub("/+$", ""))
end

function Library.notesDir()
    return Library.rootDir() .. "/notes"
end

function Library.new(dir)
    return setmetatable({ dir = dir or Library.notesDir(), entries = {} }, Library)
end

local function endsWith(s, suffix)
    return #s >= #suffix and s:sub(-#suffix) == suffix
end

function Library:path(name) return self.dir .. "/" .. name .. Library.EXT end
function Library:partPath(name) return self.dir .. "/" .. name .. Library.EXT .. Library.PART end

--- Creates the folder (and the storage root's missing parents one level) on first use.
function Library:begin()
    if lfs.attributes(self.dir, "mode") ~= "directory" then
        local parent = self.dir:match("^(.*)/[^/]+$")
        if parent and parent ~= "" and lfs.attributes(parent, "mode") ~= "directory" then lfs.mkdir(parent) end
        lfs.mkdir(self.dir)
    end
    if lfs.attributes(self.dir, "mode") ~= "directory" then
        return false, "The notes folder could not be opened:\n" .. self.dir
    end
    self:scan()
    return true
end

local function readFile(path, max)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read(max + 1)
    f:close()
    data = data or ""
    if #data > max then return data:sub(1, max), true end
    return data, false
end

--- Reads a note. Returns doc, truncated (true when the file is bigger than we read; do not save it then).
function Library:load(name)
    return readFile(self:path(name), Core.NOTE_MAX)
end

--- Re-reads the folder (called on every visit to the deck: files can change over USB).
function Library:scan()
    self.entries = {}
    local ok, iter, state = pcall(lfs.dir, self.dir)
    if not ok then return end
    local names = {}
    for f in iter, state do names[#names + 1] = f end
    for _i, f in ipairs(names) do
        if endsWith(f, Library.EXT .. Library.PART) then os.remove(self.dir .. "/" .. f) end
    end
    for _i, f in ipairs(names) do
        if f:sub(1, 1) ~= "." and endsWith(f, Library.EXT) and lfs.attributes(self.dir .. "/" .. f, "mode") == "file" then
            local name = f:sub(1, #f - #Library.EXT)
            if name ~= "" then
                local doc = readFile(self.dir .. "/" .. f, Core.NOTE_MAX)
                local s = Core.summary(doc or "")
                s.name = name
                self.entries[#self.entries + 1] = s
                if #self.entries >= Core.MAX_NOTES then break end
            end
        end
    end
    Core.sortEntries(self.entries)
end

function Library:count() return #self.entries end

function Library:find(name)
    for i, e in ipairs(self.entries) do
        if e.name == name then return i, e end
    end
end

local REFUSED = "The note could not be saved. The storage may be full or read-only."

--- Writes beside the file and renames. Returns true, or false and a message.
function Library:save(name, doc)
    local part = self:partPath(name)
    local f = io.open(part, "wb")
    if not f then return false, REFUSED end
    local ok = f:write(doc)
    f:close()
    if not ok then
        os.remove(part)
        return false, REFUSED
    end
    -- The rename is the commit: until it lands the real file is untouched.
    local real = self:path(name)
    os.remove(real)
    if not os.rename(part, real) then
        os.remove(part)
        return false, REFUSED
    end
    local _i, e = self:find(name)
    if e then
        local s = Core.summary(doc)
        e.done, e.total, e.has_tasks, e.preview = s.done, s.total, s.has_tasks, s.preview
    end
    return true
end

--- A new, empty note. Returns the clean name, or nil and a message.
function Library:create(name)
    local clean = Core.sanitise(name)
    if clean == "" then return nil, "That name cannot be used." end
    if Core.exists(self.entries, clean) then return nil, "There is already a note called that." end
    if #self.entries >= Core.MAX_NOTES then return nil, "There are too many notes (the limit is 120)." end
    local ok, msg = self:save(clean, "")
    if not ok then return nil, msg end
    self.entries[#self.entries + 1] = { name = clean, done = 0, total = 0, has_tasks = false, preview = "" }
    Core.sortEntries(self.entries)
    return clean
end

--- Renames a note. Returns the clean new name, or nil and a message.
function Library:rename(from, to)
    local clean = Core.sanitise(to)
    if clean == "" then return nil, "That name cannot be used." end
    if clean == from then return clean end
    if Core.exists(self.entries, clean, from) then return nil, "There is already a note called that." end
    if not os.rename(self:path(from), self:path(clean)) then return nil, REFUSED end
    local _i, e = self:find(from)
    if e then e.name = clean end
    Core.sortEntries(self.entries)
    return clean
end

function Library:remove(name)
    local gone = os.remove(self:path(name))
    local i = self:find(name)
    if i then table.remove(self.entries, i) end
    return gone and true or false
end

return Library
