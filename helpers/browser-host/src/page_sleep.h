// `sleep.check` (#1666, ADR 0070): what a page would lose if the daemon put its tab to sleep (closed it and loaded its
// address again later). Pure C++20 (script assembly, cleaning the answer), unit tested by tests/page_sleep_tests.cc;
// tab.mm runs the script in the isolated world of the page notes. The daemon keeps the tab awake on "1" anywhere and on
// any failure.
#pragma once

#include <optional>
#include <string>

#include "args.h"

namespace pbh {

// Reads the page and changes nothing; never answers a value. `typed`: text was typed into this document (tab.mm), which
// the page itself cannot say for rich text editors and other sites' frames. `heard`: this document made a sound.
std::string SleepScript(bool typed, bool heard);

// input "1" = something typed and not sent, media "1" = sound or picture in picture playing. nullopt: not such an answer.
std::optional<ArgMap> CleanSleep(const std::string& json);

}  // namespace pbh
