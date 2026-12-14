-- CrossPlay core fixes. Put here and kept current by the CrossPlay plugin (plugins/crossplay.koplugin/core).
--
-- Applies the CrossPlay fork's fixes to a few KOReader core files as they load (core/diffs: each block must be in
-- KOReader's own file exactly once, or that file is used as it is); KOReader's folders are not written.
-- To switch it off: Patch management in KOReader, or delete this file. What it did is in the log
-- ("CrossPlay CORE ...").
local lfs = require("libs/libkoreader-lfs")
local dir
for _, base in ipairs({ require("datastorage"):getDataDir(), "." }) do
    local candidate = base .. "/plugins/crossplay.koplugin/core"
    if lfs.attributes(candidate .. "/loader.lua", "mode") == "file" then
        dir = candidate
        break
    end
end
if not dir then return end

local Loader = assert(loadfile(dir .. "/loader.lua"))()
local state = Loader.apply(dir)
package.loaded["crossplay/core_state"] = state
local logger = require("logger")
for _, line in ipairs(Loader.lines(state)) do
    logger.info(line)
end
