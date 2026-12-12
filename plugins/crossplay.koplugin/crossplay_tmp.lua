--[[--
Where CrossPlay keeps its temporary files: <data>/cache/crossplay/.

Not <data>/cache itself. KOReader's document cache (frontend/cache.lua `_getDiskCache`) snapshots every file
in that folder, at start and after each book closes, and when a book closes it sorts the snapshot by access time
(document/doccache.lua `serialize`). A CrossPlay file deleted between the snapshot and the next close (a
background job's status file, the X4 export, a news part file) has no access time any more, the sort compares
nil, and closing the book fails ("doccache.lua:72: attempt to compare number with nil", found Dec 12 by
tools/crossplay/x4stats/run_close_e2e.sh). The snapshot lists plain files only, so a subfolder is out of it.
]]
local lfs = require("libs/libkoreader-lfs")

local Tmp = {}

function Tmp.dir()
    local d = require("datastorage"):getDataDir() .. "/cache/crossplay"
    if lfs.attributes(d, "mode") ~= "directory" then lfs.mkdir(d) end
    return d
end

function Tmp.path(name)
    return Tmp.dir() .. "/" .. name
end

return Tmp
