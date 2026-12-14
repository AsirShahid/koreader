-- Core fixes (tier 3), the block logic for the shell tools: the plugin's own core/loader.lua, so the tools and the
-- reader can never disagree about whether a fix applies.
--
--   luajit tools/crossplay/core/blocks.lua apply FILE DIFF OUT
--   luajit tools/crossplay/core/blocks.lua base FORKFILE DIFF OUT
--
-- Applies DIFF (a fix's diffs/<path>.diff) to FILE (a KOReader core file) the way the reader does, and writes the
-- result to OUT. Exit 0: applied. Exit 3: does not apply, and why on stdout ("changed", "twice", "already").
-- Exit 2: the diff is broken or a file is missing.
-- `base` applies the diff backwards to the fork's file: upstream's file the fix was made from, which the tests
-- need on a machine whose KOReader is newer and whose git has no upstream history (CI checks out at depth 1).
local here = (arg[0]:match("^(.*)/[^/]*$") or ".")
local Loader = assert(loadfile(here .. "/../../../plugins/crossplay.koplugin/core/loader.lua"))()
local cmd, file, diff, out = arg[1], arg[2], arg[3], arg[4]
if (cmd ~= "apply" and cmd ~= "base") or not (file and diff and out) then
    io.stderr:write("usage: blocks.lua apply|base FILE DIFF OUT\n")
    os.exit(2)
end
local text, dtext = Loader.readAll(file), Loader.readAll(diff)
if not text then print("missing " .. file) os.exit(2) end
if not dtext then print("missing " .. diff) os.exit(2) end
local blocks, perr = Loader.parseDiff(dtext)
if not blocks then print("broken diff: " .. tostring(perr)) os.exit(2) end
if cmd == "base" then
    for i, b in ipairs(blocks) do blocks[i] = { old = b.new, new = b.old } end
end
local fixed, why = Loader.applyBlocks(text, blocks)
if not fixed then print(why) os.exit(3) end
local fh = assert(io.open(out, "wb"))
fh:write(fixed)
fh:close()
print(#blocks .. " block(s)")
os.exit(0)
