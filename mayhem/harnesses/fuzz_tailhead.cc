// Text file read by ${tail}, ${head}, ${lines}, ${words}, ${cat} and ${catp}
// (src/data/tailhead.cc: tailstring, line/word counting, buffer limits; catp re-parses
// the file content as template text). The input is the file; the template is fixed.
#include "fuzz_common.h"

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
  std::string path = fuzz::write_scratch(data, size, ".txt");
  std::string text = "${tail " + path + " 5}|${head " + path + " 3}|${lines " +
                     path + "}|${words " + path + "}|${cat " + path +
                     "}|${catp " + path + "}";
  fuzz::run_template(text.c_str());
  return 0;
}
