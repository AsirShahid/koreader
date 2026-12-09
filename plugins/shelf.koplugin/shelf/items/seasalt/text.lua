--[[--
Words for Sea Salt & Paper: how-to text, card hints, tutorial pages. Plain English, no em dashes.
Kinds are numbered as in core.lua (0 crab ... 13 captain).
]]

local _ = require("gettext")

local Text = {}

Text.RULES = _([[Sea Salt & Paper, for two players. Designed by Bruno Cathala and Theo Riviere; this is an unofficial version.

THE GOAL
Score points over several rounds. The first player to reach 40 wins. Hold all four mermaids and you win at once.

YOUR TURN
1. Take one card: draw two from the deck and keep one (the other goes face up on either discard pile), or take the top card of a discard pile. You may never look through a pile.
2. Optionally play pairs face up in front of you. Each pair fires its power.
3. Optionally end the round, if your cards are worth 7 or more.

PAIRS
Two crabs: look through a discard pile and take any card.
Two boats: take another turn.
Two fish: draw the top card of the deck.
Swimmer and shark: steal a random card from the other player's hand.
Every pair is worth 1 point, played or not. Only the power needs the pair played.

POINTS (hand and table both count)
Shells: 0, 2, 4, 6, 8, 10 for 1 to 6.
Turtles (octopus in the box game): 0, 3, 6, 9, 12 for 1 to 5.
Gulls (penguins): 1, 3, 5 for 1 to 3.
Sailors: 5 for two.
Lighthouse: 1 per boat. Shoal: 1 per fish. Nest (penguin colony): 2 per gull. Captain: 3 per sailor. These cards are not boats, fish, gulls or sailors themselves.
Mermaids: each scores your biggest colour group, and each must use a different colour.

ENDING A ROUND (7 points or more, on your turn)
STOP: everybody scores the points on their cards. Nothing else.
LAST CHANCE: a bet that you hold the most. The other player takes one more turn. If your points are at least as high as theirs, you score your cards plus your colour bonus and they score only their colour bonus. If they are ahead, you score only your colour bonus and they score their cards. The colour bonus is 1 point per card of your biggest colour group, and exists only in a LAST CHANCE round.
If the deck runs out at the end of a turn, the round ends and nobody scores.

A new round starts with the player after the one who ended the last. A tie for the game goes to whoever played last in the final round.

CARDS ON THIS DEVICE
Each card shows a colour mark and name (top left), what its group is worth right now (circled, top right), its face and name, and a count such as x9: how many of that card are in the deck. Colours are told apart by their shape and name, so nothing depends on grey shades.]])

-- One rule per face, shown when a single card is selected.
Text.KIND_HINT = {
    [0] = _("Pairs with another crab. The pair digs any card out of a pile."),
    _("Pairs with another boat. The pair buys another turn."),
    _("Pairs with another fish. The pair draws a card."),
    _("Pairs with a shark. The pair steals from their hand."),
    _("Pairs with a swimmer. The pair steals from their hand."),
    _("Worth 0, 2, 4, 6, 8, 10 as you collect 1 to 6."),
    _("Worth 0, 3, 6, 9, 12 as you collect 1 to 5."),
    _("Worth 1, 3, 5 as you collect 1 to 3."),
    _("Two sailors are worth 5. The captain pays 3 each."),
    _("Scores your biggest colour group. Hold all four and you win."),
    _("1 point per boat you hold."),
    _("1 point per fish you hold."),
    _("2 points per gull you hold."),
    _("3 points per sailor you hold."),
}

Text.PAIR_HINT = {
    [0] = _("Two crabs. Play them to dig through a pile."),
    _("Two boats. Playing them buys another turn."),
    _("Two fish. Play them to draw a card."),
    _("Swimmer and shark. Play them to steal a card."),
    _("Swimmer and shark. Play them to steal a card."),
}

-- Tutorial pages. Each: title, tiles (kinds shown as sample cards, with points), lines of text.
Text.TUTORIAL = {
    {
        title = _("Take one card a turn"),
        kinds = { 1, 2 },
        lines = {
            _("Draw two cards from the deck and keep one. The other goes face up on either discard pile."),
            _("Or take the top card of a discard pile instead. You never get to look through a pile."),
            _("First to 40 points wins the game."),
        },
    },
    {
        title = _("Pairs have powers"),
        kinds = { 1, 2, 0 },
        pts = { 1, 1, 1 },
        lines = {
            _("Two boats: take another turn."),
            _("Two fish: draw a card from the deck."),
            _("Two crabs: dig through a discard pile and take any card."),
            _("Play a pair face up to use its power. Its point counts whether you play it or not."),
        },
    },
    {
        title = _("Swimmer and shark"),
        kinds = { 3, 4 },
        lines = {
            _("Play both together to steal a random card from the other player's hand."),
            _("Like every pair, the two are worth 1 point, played or not."),
        },
    },
    {
        title = _("Collectors grow"),
        kinds = { 5, 6, 7, 8 },
        pts = { 2, 3, 3, 5 },
        lines = {
            _("Shells pay 0, 2, 4, 6, 8, 10 as they add up."),
            _("Turtles pay 0, 3, 6, 9, 12. Gulls pay 1, 3, 5. Two sailors pay 5."),
            _("(The box game's turtle is an octopus and its gull is a penguin.)"),
        },
    },
    {
        title = _("One-off multipliers"),
        kinds = { 10, 11, 12, 13 },
        pts = { 1, 1, 2, 3 },
        lines = {
            _("Lighthouse: 1 point per boat."),
            _("Shoal: 1 point per fish."),
            _("Nest: 2 points per gull."),
            _("Captain: 3 points per sailor. They are never counted as the cards they multiply."),
        },
    },
    {
        title = _("Mermaids count colours"),
        kinds = { 9 },
        lines = {
            _("Each mermaid scores your biggest colour group, each one a different colour."),
            _("Hold all four mermaids and you win on the spot."),
        },
    },
    {
        title = _("Colours"),
        colours = true,
        lines = {
            _("Every card has a colour, shown as a shape and a name. Mermaids and the colour bonus count them. The number is how many cards carry it."),
        },
    },
    {
        title = _("Ending a round"),
        lines = {
            _("From 7 points, on your turn, you may call it."),
            _("STOP: everybody banks the points on their cards."),
            _("LAST CHANCE: a bet that you hold the most. They get one more turn. If you still lead (a tie is yours), you bank your cards plus your colour bonus and they bank only their bonus. If they pass you, it is reversed."),
            _("If the deck runs out, nobody scores."),
        },
    },
}

return Text
