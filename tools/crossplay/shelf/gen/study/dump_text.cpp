// Reference dump for the Lua text port: runs CrossPlay's real wrapText / drawWrappedMarked over
// text_probes.txt with a fake metric (10 px per Latin codepoint, 30 per CJK, ruby font half width).
//   c++ -std=c++17 -O2 -I$CP/src/apps_local/study dump_text.cpp -o dump_text && ./dump_text text_probes.txt > text_ref.txt
#include <cstdio>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>
#include "StudyText.h"

static std::string unescape(const std::string& s) {
  std::string o;
  for (size_t i = 0; i < s.size(); ++i) {
    if (s[i] == '\\' && i + 1 < s.size()) {
      if (s[i + 1] == 'n') { o += '\n'; ++i; continue; }
      if (s[i + 1] == 'x' && i + 3 < s.size()) { o += (char)std::stoi(s.substr(i + 2, 2), nullptr, 16); i += 3; continue; }
    }
    o += s[i];
  }
  return o;
}
static std::string esc(const std::string& s) {
  std::string o;
  for (unsigned char c : s) {
    if (c == '\n') o += "\\n";
    else if (c < 0x20 || c == '\\' || c == '|') { char b[8]; std::snprintf(b, sizeof b, "\\x%02x", c); o += b; }
    else o += (char)c;
  }
  return o;
}
static int fakeWidth(const char* text) {
  int w = 0;
  for (const char* p = text; *p;) { const char* at = p; if (study::nextCodepoint(p) == 0) break; w += (p - at) >= 3 ? 30 : 10; }
  return w;
}
struct Rec {
  struct T { int x, y; std::string t; int font; };
  mutable std::vector<T> texts; mutable std::vector<std::vector<int>> rules;
  int getScreenWidth() const { return 800; }
  int getTextHeight(int f) const { return f == 2 ? 10 : 20; }
  int getTextWidth(int f, const char* t) const { return f == 2 ? fakeWidth(t) / 2 : fakeWidth(t); }
  void drawText(int f, int x, int y, const char* t, bool) const { texts.push_back({x, y, t, f}); }
  void fillRect(int x, int y, int w, int, bool) const { rules.push_back({x, y, w}); }
};
int main(int argc, char** argv) {
  std::ifstream in(argv[1]);
  std::string line;
  int idx = 0;
  while (std::getline(in, line)) {
    if (line.empty() || line[0] == '#') continue;
    std::vector<std::string> f; std::stringstream ss(line); std::string part;
    for (int i = 0; i < 7; ++i) { std::getline(ss, part, '|'); f.push_back(part); }
    std::getline(ss, part); f.push_back(part);
    const int maxw = std::stoi(f[0]); const bool brk = f[1] == "1"; const int ss_ = std::stoi(f[2]), sl = std::stoi(f[3]);
    const int ph = std::stoi(f[4]); const bool marking = f[5] == "1"; const int rubyFont = std::stoi(f[6]);
    const std::string text = unescape(f[7]);
    std::printf("P %d\n", idx++);
    char buf[256], scratch[256];
    study::wrapText(text.c_str(), maxw, buf, sizeof buf, fakeWidth, [&](const study::WrappedLine& l) {
      std::printf("W %d,%d,%s\n", l.startCodepoint, l.codepoints, esc(l.text).c_str());
    }, brk);
    {
      Rec r; study::drawWrappedMarked(r, 1, 100, maxw, text.c_str(), ss_, sl, false, buf, sizeof buf, scratch, rubyFont);
      for (auto& t : r.texts) std::printf("D %d@%d,%d:%s\n", t.font, t.x, t.y, esc(t.t).c_str());
      for (auto& u : r.rules) std::printf("R %d,%d,%d\n", u[0], u[1], u[2]);
    }
    if (ph > 0) {
      for (int sel = 0; sel < 3; ++sel) {
        Rec r; study::TextFlow flow; flow.pages.top = 100; flow.pages.height = ph; flow.pages.selected = sel;
        flow.breakLong = brk; flow.marking = marking;
        bool clipped = false;
        int y = study::drawWrappedMarked(r, 1, 100, maxw, text.c_str(), ss_, sl, false, buf, sizeof buf, scratch, rubyFont,
                                         100 + ph, &clipped, &flow);
        std::printf("F sel=%d y=%d pages=%d markPage=%d lineEnd=%d clipped=%d overlong=%d\n", sel, y, flow.pages.count(), flow.markPage, flow.lineEnd, clipped ? 1 : 0, flow.overlong ? 1 : 0);
        for (auto& t : r.texts) std::printf("FD %d@%d,%d:%s\n", t.font, t.x, t.y, esc(t.t).c_str());
        for (auto& u : r.rules) std::printf("FR %d,%d,%d\n", u[0], u[1], u[2]);
      }
    }
  }
}
