// Reference dump of the C++ Murdle generator, used to cross-check the Lua port.
//   tools/crossplay/shelf/gen/murdle/dump.sh  > golden.txt
// One line per case: tier seed fingerprint clueCount rounds murderRow, then a '|' separated list of clue sentences.
#include <cstdio>
#include <cstdlib>
#include <cstring>

#include "MurdleCast.h"
#include "MurdleCore.h"
#include "MurdleText.h"

using namespace murdle;

int main(int argc, char** argv) {
  const int perTier = argc > 1 ? std::atoi(argv[1]) : 10;
  static Scratch scratch;
  for (int t = 0; t < kTierCount; ++t) {
    const Tier tier = static_cast<Tier>(t);
    const Shape shape = shapeOf(tier);
    for (int s = 1; s <= perTier; ++s) {
      const uint32_t seed = static_cast<uint32_t>(s) * 2654435761u + 101u;
      uint8_t cast[kMaxCats][kMaxItems];
      Puzzle p;
      if (!drawCast(seed, shape, cast) || !generate(tier, seed, cast, attrMasksFor(cast, shape), scratch, p)) {
        std::printf("%d %u FAILED\n", t, seed);
        continue;
      }
      std::printf("%d %u %u %d %d %d", t, seed, fingerprint(p), p.clueCount, p.rounds, p.murderRow);
      for (int c = 0; c < shape.cats; ++c) {
        std::printf(" c%d=", c);
        for (int i = 0; i < shape.items; ++i) std::printf("%s%d", i ? "," : "", p.cast[c][i]);
      }
      for (int i = 0; i < p.clueCount; ++i) {
        char line[murdletext::kLineMax];
        murdletext::clueLine(p, i, line, sizeof(line));
        std::printf(" | %s", line);
      }
      std::printf("\n");
    }
  }
  return 0;
}
