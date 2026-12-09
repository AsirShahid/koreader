--[[--
Finding the decks on the storage root: <root>/study/<slug>/ with a meta.dat inside. Port of the deck
scan in CrossPlay's StudyActivity (findDeckDirs, .last). Decks are sorted by name so "the next
deck" means the same thing on every start; a directory named "fonts" is skipped; at most 16 decks are
held (the alphabetically first 16), and the rest are counted so the screen can say so.
]]

local lfs = require("libs/libkoreader-lfs")

local Library = {}

Library.MAX_DECKS = 16
Library.DIR_NAME = "study"

--- <root>/study
function Library.studyDir(root) return root .. "/" .. Library.DIR_NAME end

local function isDir(p) return lfs.attributes(p, "mode") == "directory" end
local function isFile(p) return lfs.attributes(p, "mode") == "file" end

--- Returns { names = {sorted slugs}, over_cap = n, last_index = i (1-based, 1 when none remembered) }.
function Library.scan(root)
    local base = Library.studyDir(root)
    local out = { names = {}, over_cap = 0, last_index = 1, dir = base }
    if not isDir(base) then return out end
    local all = {}
    for name in lfs.dir(base) do
        if name ~= "." and name ~= ".." and name ~= "fonts" and isDir(base .. "/" .. name)
            and isFile(base .. "/" .. name .. "/meta.dat") then
            all[#all + 1] = name
        end
    end
    table.sort(all)
    for i, name in ipairs(all) do
        if i <= Library.MAX_DECKS then out.names[i] = name else out.over_cap = out.over_cap + 1 end
    end
    local last = Library.readLast(root)
    for i, name in ipairs(out.names) do
        if name == last then out.last_index = i end
    end
    return out
end

--- The slug of the deck open last time (or nil).
function Library.readLast(root)
    local fh = io.open(Library.studyDir(root) .. "/.last", "rb")
    if not fh then return nil end
    local s = fh:read(47)
    fh:close()
    return s
end

function Library.writeLast(root, name)
    local fh = io.open(Library.studyDir(root) .. "/.last", "wb")
    if fh then fh:write(name); fh:close() end
end

return Library
