--[[--
The adventurer's guide: eight pages teaching on the tutorial dungeon (puzzles[1]), one board revealed a step
at a time. Port of the C++ guide. rows use  #  wall,  o  floor note,  .  untouched.
spotlight: { row, col, width, height } in 0-based cells (width 0 = nowhere), or lanes = true to ring the clue
numbers instead.
]]
return {
    { title = "The map",
      body = "Somewhere in this grid is a dungeon. You find it by placing walls, using nothing but logic.",
      rows = { "......", "......", "......", "......", "......", "......" },
      spotlight = nil },
    { title = "The numbers",
      body = "Each number counts the walls in its row or column. Tap a square to place one.",
      rows = { "###...", "#.....", "......", "#.....", "#.....", "......" },
      spotlight = { lanes = true } },
    { title = "Your notes",
      body = "Tap again to mark floor, once more to clear. Those marks are your notes, not the answer.",
      rows = { "###ooo", "#ooooo", ".o....", "#.....", "#.....", "......" },
      spotlight = nil },
    { title = "Treasure",
      body = "A chest sits in a 3x3 room of floor. One way in, one chest, and nothing living in it.",
      rows = { "###ooo", "#ooooo", ".oooo.", "#.....", "#.....", "......" },
      spotlight = { row = 0, col = 3, width = 3, height = 3 } },
    { title = "Monsters",
      body = "Every monster sits in a dead end, and every dead end has a monster in it.",
      rows = { "###ooo", "#ooooo", ".oooo.", "#.####", "#....#", "..#..." },
      spotlight = { row = 2, col = 0, width = 1, height = 1 } },
    { title = "One dungeon",
      body = "All the floor joins up. Squares that only touch at a corner are not joined.",
      rows = { "###ooo", "#ooooo", ".oooo.", "#.####", "#o..##", "..#..." },
      spotlight = nil },
    { title = "Corridors",
      body = "Corridors are one square wide. No 2x2 of open floor outside a treasure room.",
      rows = { "###ooo", "#ooooo", ".oooo.", "#.####", "#ooo#.", "..#..." },
      spotlight = { row = 3, col = 1, width = 2, height = 2 } },
    { title = "Your turn",
      body = "That is every rule. Sixty-four dungeons are waiting for you.",
      rows = { "###...", "#.....", "..#...", "#.####", "#...#.", "..#..." },
      spotlight = nil },
}
