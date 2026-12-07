// conky.text template language: every ${object args} scanner in core.cc
// (construct_text_object), rendering in conky.cc generate_text_internal, specials,
// templates, if_match algebra, scroll, combine, colours/gradients and no_update.
// Input: the text of the TEXT section (as `conky -t TEXT` or conky.text = [[...]]).
#include "fuzz_common.h"

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
  std::string text(reinterpret_cast<const char *>(data), size);
  fuzz::run_template(text.c_str());
  return 0;
}
