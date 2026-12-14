--[[--
Bookshelf micro-module card for AMBOSS upcoming lecture progress ("3 of 5 read").
Tapping switches directly to the AMBOSS shelf tab.
]]

local _ = require("gettext")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")

return {
    key = "amboss_due",
    title = _("AMBOSS due"),
    summary = _("Articles read for your next mapped lecture. Works offline."),
    category = "reading",
    min_w = 2,
    min_h = 1,
    tap_feedback = true,

    render = function(ctx)
        local okh, Hooks = pcall(require, "crossplay_hooks") -- reports what Bookshelf's module kit still offers
        local Kit
        if okh and type(Hooks) == "table" then
            Kit = Hooks.probe("amboss.module_kit", { load = true })
        else
            local ok_k, K = pcall(require, "lib/bookshelf_module_kit")
            Kit = ok_k and K or nil
        end
        local ok_b, BS = pcall(require, "amboss_bookshelf")
        if not (Kit and Kit.valueCard and ok_b and BS) then
            return nil
        end
        local due = BS.nextDueSummary()
        local frac = (due.total and due.total > 0) and (due.read / due.total) or 1
        local bar = Kit.progressBar and Kit.progressBar{
            width = math.max(40, (ctx.width or 200) - 24),
            height = 8,
            fraction = frac,
        } or nil
        return Kit.valueCard{
            width = ctx.width,
            scale_pct = ctx.scale_pct,
            heading = _("AMBOSS BEFORE LECTURE"),
            value = string.format("%d/%d", due.read or 0, due.total or 0),
            suffix = _(" read"),
            bar = bar,
            sub = tostring(due.lecture or ""),
        }
    end,

    on_tap = function(ctx)
        -- Switch Bookshelf to the AMBOSS chip if present, otherwise open the AMBOSS app dialog
        local bw = ctx and ctx.bookshelf_widget
        if bw and type(bw._selectTabById) == "function" then
            pcall(bw._selectTabById, bw, "amboss")
            return
        end
        UIManager:broadcastEvent(Event:new("AmbossOpenApp"))
    end,
}
