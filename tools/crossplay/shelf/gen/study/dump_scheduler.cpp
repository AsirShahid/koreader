// Reference dump: runs CrossPlay's real Scheduler/Fsrs over generated card states and prints
// inputs and outputs, one scenario per line, for the Lua port's core test to replay.
//   c++ -std=c++17 -O2 -I$CP/src/apps_local/study dump_scheduler.cpp \
//       $CP/src/apps_local/study/StudyScheduler.cpp $CP/src/apps_local/study/StudyDeck.cpp \
//       $CP/src/apps_local/study/StudyFsrs.cpp -o dump_scheduler && ./dump_scheduler > scheduler_ref.txt
#include <cstdio>
#include <cstdint>
#include "StudyScheduler.h"

static uint32_t rng = 12345;
static uint32_t next() { rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5; return rng; }
static float frand(float lo, float hi) { return lo + (hi - lo) * (next() % 100000) / 100000.0f; }

int main() {
  const float current[study::kNumParams] = {0.3219f, 1.2066f, 3.0221f, 6.6069f, 7.4556f, 0.5159f, 1.7549f,
                                            0.001f,  1.2577f, 0.3674f, 0.7788f, 1.9467f, 0.1041f, 0.2738f,
                                            2.1961f, 0.3586f, 3.0137f, 0.3027f, 0.9353f};
  struct Cfg { const char* name; const float* params; float retention; int maxIv; int nl; float l[2]; int nr; float r[2]; };
  const Cfg cfgs[] = {
      {"current", current, 0.9f, 36500, 2, {1, 10}, 1, {10, 0}},
      {"default", nullptr, 0.9f, 36500, 2, {1, 10}, 1, {10, 0}},
      {"strict", current, 0.97f, 365, 2, {1, 10}, 2, {10, 30}},
      {"nosteps", current, 0.85f, 36500, 0, {0, 0}, 0, {0, 0}},
  };
  for (const Cfg& cfg : cfgs) {
    study::Fsrs fsrs(cfg.params, cfg.retention);
    fsrs.setMaximumInterval(cfg.maxIv);
    study::Steps steps;
    steps.learnCount = cfg.nl; steps.relearnCount = cfg.nr;
    for (int i = 0; i < 2; ++i) { steps.learn[i] = cfg.l[i]; steps.relearn[i] = cfg.r[i]; }
    study::Scheduler sched(fsrs, steps);
    for (int n = 0; n < 400; ++n) {
      study::CardState c;
      c.ankiCardId = n + 1;
      const int kind = next() % 5;  // new, learning, review, relearning, review
      c.state = kind == 0 ? 0 : kind == 1 ? 1 : kind == 3 ? 3 : 2;
      if (c.state != 0) {
        c.stability = frand(0.05f, 400.0f);
        if (n % 7 == 0) c.stability = frand(0.01f, 2.0f);
        c.difficulty = frand(1.0f, 10.0f);
        c.reps = next() % 40; c.lapses = next() % 6;
        c.stepIndex = next() % 2;
        c.lastReviewDay = (next() % 9 == 0) ? -1 : 500 - (int)(next() % 200);
        c.dueDay = 500 + (int)(next() % 5) - 2;
        c.dueMinute = next() % 1440;
      }
      const int today = 500;
      const int minute = next() % 1440;
      for (int r = 1; r <= 4; ++r) {
        const study::Outcome o = sched.answer(c, static_cast<study::Rating>(r), today, minute);
        char a[16], b[16];
        std::snprintf(a, sizeof a, "x"); std::snprintf(b, sizeof b, "x");
        study::formatDelay(o.delayMinutes, o.intervalDays, a, sizeof a);
        std::printf("%s %.9g %d %d | %d %d %.9g %.9g %u %u %d %d %u | %d %d | OUT %d %d %.9g %.9g %d %d %u %u %d | %d %d %d %s\n",
                    cfg.name, cfg.retention, today, minute, (int)c.state, (int)c.stepIndex, c.stability, c.difficulty,
                    c.reps, c.lapses, c.dueDay, c.lastReviewDay, (unsigned)c.dueMinute, r, 0,
                    (int)o.card.state, (int)o.card.stepIndex, o.card.stability, o.card.difficulty, o.card.dueDay,
                    o.card.lastReviewDay, (unsigned)o.card.reps, (unsigned)o.card.lapses, (int)o.card.dueMinute,
                    o.delayMinutes, o.intervalDays, o.graduated ? 1 : 0, a);
      }
    }
  }
  return 0;
}
