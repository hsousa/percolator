// Find in page: the `find` op's arguments and its one pending answer. Pure; tab.mm drives CefBrowserHost::Find.
#pragma once

#include <optional>
#include <string>

#include "args.h"

namespace pbh {

constexpr size_t kMaxFindText = 1024;           // bytes, = Swift BrowserFindParams.maxTextBytes
constexpr double kFindAnswerSeconds = 2;        // Chromium says nothing when it has nothing new to report

struct FindArgs {
  std::string text;  // "" = end the search
  bool forward = true;
};

// find{text[,back:"true"]}: exactly these keys, valid UTF-8.
std::optional<FindArgs> ParseFind(const ArgMap& args);

struct FindCount {
  int count = 0, active = 0;  // matches; the selected one from 1, 0 = none
};

// The numbers of one search, over Chromium's partial reports (-1 = unchanged).
class FindState {
 public:
  // A search for `text`. true: the same text as the running one (step to its next match).
  bool Start(const std::string& text);
  void Stop();
  enum class Then { Wait, Step, Answer };
  // A report. Step: Chromium only counted a new text (measured, CEF 158): ask for the next match to select the first.
  Then Report(int count, int active, bool final);
  FindCount shown() const { return shown_; }

 private:
  std::string text_;
  FindCount shown_;
  bool stepped_ = false;
};

}  // namespace pbh
