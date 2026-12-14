-- CrossPlay: stops CrossPlay's background jobs before KOReader exits. Put here and kept current by the CrossPlay plugin
-- (plugins/crossplay.koplugin/core).
--
-- KOReader's "before exit" stage (8): after the UI loop has ended, before the device closes (Device:exit) and
-- settings are saved; stage 9 would come after Device:exit, too late. A job still running (books, news, the X4's
-- reading time, the device log) gets a second to end by itself, then its process group is stopped and collected,
-- so no worker outlives KOReader or runs beside the next start. What it did is in the log ("CrossPlay BG ... at exit").
-- To switch it off: Patch management in KOReader, or delete this file.
local Bg = package.loaded["crossplay_bg"]
if type(Bg) == "table" and type(Bg.stopAll) == "function" then
    Bg.stopAll("KOReader is exiting")
end
