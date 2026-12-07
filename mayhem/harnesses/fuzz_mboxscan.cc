// mbox file read by ${mboxscan}: src/data/network/mboxscan.cc mbox_scan (From:/Subject:
// header parsing, ring list, fixed-width copies). The input is the mbox file; the
// template naming it is fixed. A fresh text object forces a rescan (output[0] == 1).
#include "fuzz_common.h"

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
  std::string path = fuzz::write_scratch(data, size, ".mbox");
  std::string text = "${mboxscan -n 10 -fw 20 -sw 30 " + path + "}";
  fuzz::run_template(text.c_str());
  return 0;
}
