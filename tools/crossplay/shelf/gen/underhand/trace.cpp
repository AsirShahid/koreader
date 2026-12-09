// Golden traces from CrossPlay's own Underhand engine, for the Lua port to match line by line.
//
//   tools/crossplay/shelf/gen/underhand/make_golden.sh      (builds this against the C++ sources and writes golden.txt)
//
// Prints two kinds of line:
//   DATA ...   every card and option as UnderhandCards.cpp read them (the Lua data.lua must agree)
//   S/C/R/...  a deterministic bot playing several runs with the C++ rules and Rng (the Lua engine must agree)
// Option and god numbers are printed from 1, as in the Lua port.
#include <cstdio>
#include <cstring>
#include <memory>

#include "UnderhandCards.h"
#include "UnderhandEngine.h"
#include "UnderhandOriginalData.h"
#include "UnderhandView.h"

using namespace underhand;

static void counts(const char* tag, const Counts& c) {
  std::printf(" %s", tag);
  for (int r = 0; r < kResources; ++r) std::printf(",%d", c[r]);
}

static void pile(const char* tag, const Pile& p) {
  std::printf("%s", tag);
  for (int i = 0; i < p.size; ++i) std::printf(" %d", p.card[i]);
  std::printf("\n");
}

static void dumpData(const Cards& cards) {
  for (int g = 0; g < cards.godCount(); ++g) {
    std::printf("DATA god %d %s %d %d\n", g + 1, cards.text(cards.god(g).name), cards.god(g).unlock[0],
                cards.god(g).unlock[1]);
  }
  for (int i = 0; i < cards.count(); ++i) {
    const Card& c = cards.at(i);
    std::printf("DATA card %d w=%d init=%d rec=%d opts=%d |%s|%s|\n", c.id, c.weight, c.initial, c.recurring,
                c.optionCount, cards.text(c.title), cards.text(c.flavor));
    for (int k = 0; k < c.optionCount; ++k) {
      const Option& o = c.option[k];
      std::printf("DATA opt %d.%d |%s|%s|", c.id, k + 1, cards.text(o.text), cards.text(o.outcome));
      counts("cost", o.cost);
      counts("gain", o.gain);
      std::printf(" rc=%d swap=%d fs=%d fsd=%d lose=%d win=%d", o.randomCost, o.swap, o.foresight, o.foresightDiscard,
                  o.lose, o.win + 1);
      for (int a = 0; a < o.addCount; ++a) std::printf(" add=%d x%d", o.add[a].card, o.add[a].copies);
      if (o.rollCount) std::printf(" roll=%d:%d-%d:%d", o.rollCount, o.rollLow, o.rollHigh, o.rollRepeats);
      std::printf("\n");
    }
  }
}

int main() {
  auto cards = std::make_unique<Cards>();
  const char* why = nullptr;
  if (!CardsReader::read(*cards, CardsReader::File::Gods, kGodsJson, sizeof(kGodsJson) - 1, &why) ||
      !CardsReader::read(*cards, CardsReader::File::Cards, kCardsJson, sizeof(kCardsJson) - 1, &why)) {
    std::printf("load failed: %s\n", why);
    return 1;
  }
  dumpData(*cards);

  // Raw random stream, to pin Rng itself.
  {
    Rng r(12345);
    std::printf("RNG");
    for (int n : {2, 6, 100, 7, 1000, 3, 60, 255, 2, 2}) std::printf(" %d", r.below(n));
    std::printf("\n");
  }

  Rng rng(20260909);
  Rng pick(777);
  Profile profile;
  for (int run = 1; run <= 16; ++run) {
    Game g;
    start(g, *cards, profile, rng);
    std::printf("RUN %d tutorial=%d gods=%d\n", run, g.tutorial, profile.summonedCount());
    pile("DRAW", g.draw);
    int t = 0;
    for (; t < 120 && (g.phase == Phase::Choosing || g.phase == Phase::Foresight); ++t) {
      if (g.phase == Phase::Foresight) {
        for (int i = 0; i < g.seenCount; ++i) {
          if (pick.below(2)) toggleDiscard(g, i);
        }
        std::printf("F seen=%d,%d,%d mask=%d may=%d\n", g.seen[0], g.seen[1], g.seen[2], g.discardMask, g.mayDiscard);
        endForesight(g, *cards, rng);
      } else {
        const Card& card = *cards->card(g.card);
        const Odds o = punishmentOdds(g);
        const Odds ch = view::chances(g);
        std::printf("S %d %d card=%d", run, g.turn, g.card);
        counts("held", g.held);
        std::printf(" draw=%d disc=%d odds=%d,%d,%d chance=%d,%d,%d locked=%d", g.draw.size, g.discard.size, o.greed,
                    o.police, o.desperate, ch.greed, ch.police, ch.desperate, g.lockedMask);
        for (int k = 0; k < card.optionCount; ++k) {
          counts("cost", g.cost[k]);
          counts("gain", g.gain[k]);
          std::printf(" rolled=%d,%d,%d,%d", g.rolled[k][0], g.rolled[k][1], g.rolled[k][2], g.rolled[k][3]);
        }
        std::printf("\n");
        // What the screen would offer for each option.
        int open[kMaxOptions];
        int n = 0;
        for (int k = 0; k < card.optionCount; ++k) {
          Counts all[view::kMostPayments];
          Counts scratch[view::kMostPayments];
          const int ways = view::choices(g, *cards, k, all, view::kMostPayments);
          const int pays = view::payments(g, *cards, k, scratch, view::kMostPayments);
          view::Tokens chip[4];
          const int chipCount = view::chips(g, *cards, k, chip, 4);
          const Counts common = view::common(g, *cards, k);
          char effect[160];
          view::effectLine(g, *cards, k, effect, sizeof(effect));
          const view::Why wn = view::whyNot(g, *cards, k);
          std::printf("O %d state=%d ways=%d pays=%d chips=%d buys=%d saves=%d why=|%s| effect=|%s|", k + 1,
                      static_cast<int>(view::optionState(g, *cards, k)), ways, pays, chipCount,
                      view::buysNothing(g, *cards, k), view::savesLastFood(g, *cards, k), wn.words, effect);
          counts("common", common);
          for (int w = 0; w < ways && w < view::kMostPayments; ++w) {
            counts("way", all[w]);
          }
          std::printf("\n");
          if (affordable(g, *cards, k)) open[n++] = k;
        }
        pile("DRAW", g.draw);
        pile("DISC", g.discard);
        if (n == 0) break;
        // Odd runs play carefully (win if possible, else add cards, never lose by choice unless forced);
        // even runs pick any open option at random.
        int k;
        if (run % 2 == 1) {
          int best[kMaxOptions];
          int nb = 0;
          int bestScore = -1;
          for (int j = 0; j < n; ++j) {
            const Option& op = card.option[open[j]];
            const int score = op.win >= 0 ? 3 : op.lose ? 0 : (op.addCount || op.rollCount) ? 2 : 1;
            if (score > bestScore) nb = 0;
            if (score >= bestScore) {
              bestScore = score;
              best[nb++] = open[j];
            }
          }
          k = best[pick.below(nb)];
        } else {
          k = open[pick.below(n)];
        }
        Counts ways[view::kMostPayments];
        const int count = view::choices(g, *cards, k, ways, view::kMostPayments);
        const int way = pick.below(count);
        Counts offer = ways[way];
        std::printf("C %d way=%d", k + 1, way + 1);
        counts("pay", offer);
        std::printf("\n");
        if (!choose(g, *cards, k, offer, rng)) {
          std::printf("REFUSED\n");
          return 2;
        }
        std::printf("R phase=%d loss=%d god=%d played=%d opt=%d", static_cast<int>(g.phase), static_cast<int>(g.loss),
                    g.god + 1, g.played, g.playedOption + 1);
        counts("paid", g.paid);
        counts("lost", g.lost);
        counts("gained", g.gained);
        std::printf(" reshuffled=%d adds=", g.reshuffled);
        for (int a = 0; a < g.addedCount; ++a) std::printf("%d:%d,", g.added[a].card, g.added[a].copies);
        char sentence[200];
        view::deckSentence(g, *cards, sentence, sizeof(sentence));
        std::printf(" sentence=|%s|\n", sentence);
      }
    }
    std::printf("END %d phase=%d loss=%d god=%d turn=%d\n", run, static_cast<int>(g.phase), static_cast<int>(g.loss),
                g.god + 1, g.turn);
    finish(profile, g);
    std::printf("PROFILE summoned=%d previous=%d tutorialDone=%d\n", profile.summoned, profile.previous + 1,
                profile.tutorialDone);
  }
  return 0;
}
