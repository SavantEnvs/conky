// Shared setup for conky's in-process fuzz harnesses.
//
// conky has no library API: its public input is the config file, whose `conky.text`
// template is parsed by extract_variable_text_internal() and rendered by
// generate_text_internal() (both via evaluate(), declared in src/conky.h). The setup
// below mirrors upstream's tests/test-no-update.cc: a fresh Lua state with conky's
// symbols exported, and a do-nothing "graphical" display output so that ${color},
// ${font}, bars, graphs etc. create specials exactly as on a real display.
//
// State kept across inputs on purpose: the registered display output (stateless,
// all drawing methods are no-ops). Everything an input can change is reset per
// input: the Lua state is rebuilt, the specials list is freed, the text colour is
// restored, and evaluate() frees every text object it created.
#pragma once

#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <exception>
#include <set>
#include <string>
#include <unistd.h>
#include <vector>

#include "config.h"

#include "conky.h"
#include "content/specials.h"
#include "logging.h"
#include "lua/lua-config.hh"
#include "output/display-output.hh"

namespace conky {
extern std::set<output_t> resolved_outputs;
}

// ${exec*}, ${texeci}, ${pre_exec} etc. run their argument through
// pid_popen() -> fork() + execl("/bin/sh", "-c", <fuzzed text>). Mock the
// process environment so fuzzed bytes are never run as shell commands:
// pid_popen() handles fork() == -1 as an ordinary failure.
extern "C" pid_t fork(void) {
  errno = EAGAIN;
  return -1;
}

namespace fuzz {

inline conky::display_output_base &fake_output() {
  static conky::display_output_base output{"fuzz", conky::output_t::X11};
  return output;
}

inline void clear_specials() {
  while (specials != nullptr) {
    auto *next = specials->next;
    delete specials;
    specials = next;
  }
  special_count = 0;
}

inline void init() {
  static bool done = false;
  if (done) return;
  done = true;
  spdlog::set_level(spdlog::level::off);
  auto &out = fake_output();
  out.is_graphical = true;
  conky::resolved_outputs = {conky::output_t::X11};
  conky::active_display_outputs = {&out};
  conky::current_display_outputs.clear();
}

// Reset all input-visible global state, then evaluate `text` twice (the second
// pass reaches the caches: no_update, scroll, graphs).
inline std::string run_template(const char *text) {
  init();
  static const Colour initial = get_current_text_color();
  state = std::make_unique<lua::state>();
  conky::export_symbols(*state);
  clear_specials();
  set_current_text_color(initial);

  // conky's own generate_text() renders conky.text into a buffer of
  // max_user_text bytes (MAX_USER_TEXT_DEFAULT unless configured).
  static std::vector<char> out(MAX_USER_TEXT_DEFAULT);
  char *buf = out.data();
  const int buf_size = static_cast<int>(out.size());
  buf[0] = '\0';
  std::string first;
  // conky reports invalid user text by throwing conky::error (USER_ERR in
  // logging.h); main() catches std::exception and exits with an error message.
  // Do the same: a rejected template is not a crash.
  try {
    evaluate(text, buf, buf_size);
    first = buf;
    clear_specials();
    evaluate(text, buf, buf_size);
  } catch (const std::exception &) {
  }
  clear_specials();
  set_current_text_color(initial);
  return first;
}

// Write the input to a private scratch file under $TMPDIR (Mayhem's cwd and
// /tmp are writable; the image dir is not). Returns the path.
inline std::string write_scratch(const uint8_t *data, size_t size,
                                 const char *suffix) {
  static std::string path;
  if (path.empty()) {
    const char *tmp = getenv("TMPDIR");
    std::string tmpl = std::string(tmp && *tmp ? tmp : "/tmp") + "/conky-fuzz-XXXXXX";
    std::string with = tmpl + suffix;
    int fd = mkstemps(&with[0], strlen(suffix));
    if (fd < 0) abort();
    close(fd);
    path = with;
  }
  FILE *f = fopen(path.c_str(), "wb");
  if (f == nullptr) abort();
  if (size) fwrite(data, 1, size, f);
  fclose(f);
  return path;
}

}  // namespace fuzz
