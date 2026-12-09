// Reference driver: reads "depth budget fen..." lines on stdin, prints "bestmove score nodes exhausted" per line
// using CrossPlay's own ChessCore/ChessEngine. Used to check the Lua port plays the same moves.
// Build: see compare.sh
#include <cstdio>
#include <cstring>
#include <iostream>
#include <string>
#include <sstream>
#include "ChessCore.h"
#include "ChessEngine.h"
static chess::SearchBuffers buffers;
int main() {
  std::string line;
  while (std::getline(std::cin, line)) {
    std::istringstream in(line);
    int depth; unsigned budget;
    in >> depth >> budget;
    std::string fen; std::getline(in, fen);
    chess::Position p;
    if (!chess::parseFen(fen.c_str() + 1, p)) { std::printf("badfen\n"); continue; }
    auto r = chess::search(p, depth, buffers, budget);
    if (!r.hasMove) { std::printf("none\n"); continue; }
    char mv[8]; chess::moveToString(r.best, mv);
    std::printf("%s %d %u %d\n", mv, r.score, (unsigned)r.nodes, r.budgetExhausted ? 1 : 0);
  }
}
