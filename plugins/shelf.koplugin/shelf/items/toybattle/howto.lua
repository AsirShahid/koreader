--[[--
Toy Battle: the how-to-play deck and the plain-text rules. Port of ToyBattleHowTo (the walkthrough treatment).
Pure data, no drawing: the screen draws the scenes. Pages are one position advanced a move at a time on the same
eight slots, so each picture differs from the last by exactly what the page is about.

Scene nodes are numbered 1..8 (the C++ has 0..7): their H.Q. (1), a top row of three (2..4), a middle pair
(5, 6), the base outside your door (7), your H.Q. (8).
]]

local Core = require("shelf/items/toybattle/core")
local _ = require("gettext")

local M = {}

M.YOURS, M.THEIRS, M.NOBODY = 0, 1, 2
M.TICK, M.CROSS, M.RING = 1, 2, 4

local function N(x, y, face, owner, mark, badge)
    return { x = x, y = y, face = face, owner = owner, mark = mark or 0, badge = badge or 0 }
end
local Y, T, X = M.YOURS, M.THEIRS, M.NOBODY
local TICK, CROSS, RING = M.TICK, M.CROSS, M.RING

--        1 E
--    2       3       4
--        5       6
--            7
--            8 H
M.links = {
    { 1, 2 }, { 1, 3 }, { 1, 4 }, { 2, 3 }, { 3, 4 }, { 2, 5 }, { 3, 5 }, { 3, 6 }, { 4, 6 }, { 5, 6 }, { 5, 7 },
    { 6, 7 }, { 7, 8 },
}
-- Held steps (drawn heavy) on the page whose subject is the walk itself: links 11 and 13 above.
M.heldLinks = { [11] = true, [13] = true }

M.pages = {
    {
        title = _("The goal"),
        caption = _("Win by taking the medals this map is worth, or by landing one troop on their H.Q."),
        nodes = {
            N(500, 30, "E", T, RING), N(30, 250, " ", X), N(500, 250, " ", X), N(970, 250, " ", X),
            N(215, 560, " ", X), N(785, 560, " ", X), N(500, 790, " ", X), N(500, 965, "H", Y, RING),
        },
        medals = { { x = 500, y = 430, count = 2, mark = RING } },
    },
    {
        title = _("Your turn"),
        caption = _("Place one troop next to your H.Q., or draw two. That is the whole turn."),
        nodes = {
            N(500, 30, "E", T), N(30, 250, " ", X), N(500, 250, " ", X), N(970, 250, " ", X),
            N(215, 560, " ", X), N(785, 560, " ", X), N(500, 790, "4", Y, RING), N(500, 965, "H", Y),
        },
        medals = { { x = 500, y = 430, count = 2, mark = 0 } },
    },
    {
        title = _("Your reach"),
        caption = _("The next one goes beside a base you already hold. Never further."),
        nodes = {
            N(500, 30, "E", T), N(30, 250, " ", X, CROSS), N(500, 250, " ", X, CROSS), N(970, 250, " ", X, CROSS),
            N(215, 560, " ", X, TICK), N(785, 560, " ", X, TICK), N(500, 790, "4", Y), N(500, 965, "H", Y),
        },
        medals = { { x = 500, y = 430, count = 2, mark = 0 } },
    },
    {
        title = _("Covering"),
        caption = _("You may land on a smaller troop of theirs. The buried one stays buried."),
        nodes = {
            N(500, 30, "E", T), N(30, 250, " ", X), N(500, 250, "4", T), N(970, 250, " ", X),
            N(215, 560, "6", T, CROSS), N(785, 560, "3", T, TICK), N(500, 790, "5", Y), N(500, 965, "H", Y),
        },
        medals = { { x = 500, y = 430, count = 2, mark = 0 } },
    },
    {
        title = _("The line home"),
        caption = _("Cut the walk back to your H.Q. and the base at the far end stops counting."),
        showsCut = true,
        held = true,
        nodes = {
            N(500, 30, "E", T), N(30, 250, " ", X), N(500, 250, "7", T), N(970, 250, "2", Y, CROSS),
            N(215, 560, "5", Y), N(785, 560, "6", T), N(500, 790, "4", Y), N(500, 965, "H", Y),
        },
        medals = { { x = 500, y = 430, count = 2, mark = 0 } },
    },
    {
        title = _("Regions"),
        caption = _("Hold every base around a region and its medals are yours for good."),
        nodes = {
            N(500, 30, "E", T), N(30, 250, " ", X), N(500, 250, "6", Y), N(970, 250, " ", X),
            N(215, 560, "5", Y), N(785, 560, "3", Y), N(500, 790, "4", Y), N(500, 965, "H", Y),
        },
        medals = { { x = 500, y = 430, count = 2, mark = RING } },
    },
    {
        title = _("The troops"),
        caption = "",
        troops = true,
    },
    {
        title = _("Special bases"),
        caption = _("A badged base acts when you land on it. Tap the ? in a game to see which ones this map has."),
        nodes = {
            N(500, 30, "E", T), N(30, 250, " ", X), N(500, 250, " ", X, RING, Core.DRAW), N(970, 250, " ", X),
            N(215, 560, " ", X), N(785, 560, " ", X, RING, Core.RECALL), N(500, 790, " ", X), N(500, 965, "H", Y),
        },
        medals = { { x = 500, y = 430, count = 2, mark = 0 } },
    },
}
M.pageCount = #M.pages

-- One line per troop: what the card does.
M.TROOP_BLURBS = {
    [0] = _("Joker: covers any troop, and any troop covers it."),
    _("Draws two from your reserve."),
    _("Lets you place a second troop."),
    _("Removes a troop next to it."),
    _("Lands anywhere, path or not."),
    _("Shoots a troop off their rack."),
    _("Draws one from your reserve."),
    _("The strongest. No effect."),
}
-- Short form for the line under the board after you pick a card.
M.TROOP_TOASTS = {
    [0] = _("Joker: covers any troop, covered by any"),
    _("Draws two from your reserve"),
    _("Lets you place a second troop"),
    _("Removes a troop next to it"),
    _("Lands anywhere, path or not"),
    _("Shoots a troop off their rack"),
    _("Draws one from your reserve"),
    _("The strongest. No effect"),
}

M.SPECIAL_BLURBS = {
    [Core.RECALL] = _("calls another of yours home"),
    [Core.DRAW] = _("draws one from your reserve"),
    [Core.SHOVE] = _("shoves a neighbour one base"),
    [Core.EXHUME] = _("takes one of yours off the discard"),
    [Core.SUPPRESS] = _("pins one on their rack for a turn"),
    [Core.GATE] = _("only printed values may land here"),
    [Core.NULLIFY] = _("troop effects do not work here"),
}

M.REFUSALS = {
    none = "",
    notyours = _("You are not holding that."),
    pinned = _("Pinned: it sits out this turn."),
    nopath = _("No path to there from your H.Q."),
    tooweak = _("Too weak to cover that one."),
    ownhq = _("That is your own H.Q."),
    gated = _("This base takes other values."),
    nullified = _("Effects do not work on that base."),
    nottarget = _("Not one of the choices."),
    nothingasked = "",
}

--- Who stands on node `i` of a page, as the scene sees it.
function M.ownerAt(page, i)
    local n = page.nodes[i]
    if n.face == " " then return M.NOBODY end
    return n.owner
end

function M.isHq(i) return i == 1 or i == 8 end

-- The rules as plain text, for the "Rules" entry in the menu. The pictures are in the deck.
M.RULES = _([[Toy Battle (two players, about 15 minutes). Win by landing a troop on the enemy H.Q., or by taking enough medals.

THE TURN
Each turn you do exactly one thing: draw two troops from your reserve onto your rack (the rack holds 8, so you cannot draw when it is full; with one troop left, or one free space, you draw just one), or place one troop from your rack on a base and then use its effect if you like. Every effect is optional.

WHERE A TROOP MAY GO
On an empty base, on a base you hold, on a base held by an enemy troop of strictly lower strength, or on the enemy H.Q. (never your own). A troop placed on an occupied base goes on top of the stack, and only the top troop counts as holding the base.
The base must be connected: a path of bases you hold has to lead back to your H.Q. Empty bases and enemy bases break the line. The H.Q. is where the line starts, never a stepping stone.

REGIONS AND MEDALS
A region is a closed area fenced by paths and bases. The moment you hold every base around a region, you take all its medals for good, even if you lose the region afterwards. A region already taken pays nothing. Reach the medal total printed for the map to win at once.

THE EIGHT TROOPS (three of each per side)
Kwak (*): a joker. It may cover any enemy troop, and any enemy troop may cover it.
Skully (1): draw two from your reserve (one if your rack holds seven).
Cap'n (2): place one extra troop and use its effect too.
Jumbo (3): discard one visible enemy troop next to Jumbo, face up.
Hook (4): ignore the connection rule for any base. It cannot jump onto an H.Q., and it cannot use this on a Station Metal-X base.
XB-42 (5): take one troop at random from the enemy rack and discard it face up.
Star (6): draw one from your reserve.
Roxy (7): no effect, but the strongest.

SETUP
Each side shuffles its 24 troops, removes 4 unseen (nobody knows which), and keeps 20 as its reserve. The first player racks 3 troops, the second player 4.

ENDING
You win at once by placing on an enemy H.Q. or by reaching the medal total. Otherwise the game ends when a player can neither draw nor place: the most medals wins, and a tie goes to the player who did not end it.

SPECIAL BASES (optional, on by default)
Castle Field: return one of your other troops from anywhere to your rack.
City of Clouds: draw one from your reserve.
Volcanic Jungle: move one enemy troop next to the base to a base next to where it stood.
Cursed Cemetery: take one of your troops out of the discard onto your rack.
Battlefield and the La Croisette police boxes: point at a troop on the enemy rack without looking. It lies facedown and cannot be placed on their next turn.
Tropical Pool: only the printed values may be placed on the marked bases and on the marked H.Q.
Station Metal-X: troop effects do not work on the marked bases.
La Croisette also has ice cream vans (draw one), piers that take only 4 to 7 or the joker, and a pier that cancels effects.
Caribbean Sea has no special bases, but the player who moves first has two H.Q. against one.

PLAYING
Tap a troop on your rack, then tap a marked base. Questions about effects come up as buttons: Take or Skip. Draw 2 is the other kind of turn.]])

return M
