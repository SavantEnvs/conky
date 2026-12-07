// Whole conky config file, as `conky --check-config -c FILE` reads it: check_config()
// -> prepare_config(): load_config_file (Lua config, or the pre-1.10 syntax through the
// embedded convert.lua), apply_config_options, validate_config_settings,
// validate_output_settings, validate_config_text (the conky.text template) and
// parse_output_settings. The input is the config file.
//
// The config is a Lua script. To keep fuzzed scripts from running shell commands,
// deleting files or exiting, every Lua state conky opens gets the standard libraries
// minus process/file-mutating functions: luaL_openlibs (from the system liblua) is
// interposed here, calls the real one, then removes os.execute/exit/remove/rename/
// tmpname/setlocale, io.popen/output, package.loadlib and C module loading, and makes
// io.open read-only. conky's own code is untouched.
#include <dlfcn.h>

#include "fuzz_common.h"

extern "C" {
#include <lauxlib.h>
#include <lua.h>
#include <lualib.h>
}

static const char kSandbox[] =
    "local open = io.open\n"
    "io.open = function(p, m)\n"
    "  m = m or 'r'\n"
    "  if string.find(m, '[wa+]') then return nil, 'read-only sandbox' end\n"
    "  return open(p, m)\n"
    "end\n"
    "os.execute = nil; os.exit = nil; os.remove = nil; os.rename = nil\n"
    "os.tmpname = nil; os.setlocale = nil; io.popen = nil; io.output = nil\n"
    "package.loadlib = nil; package.cpath = ''\n"
    "package.searchers[3] = nil; package.searchers[4] = nil\n";

extern "C" void luaL_openlibs(lua_State *L) {
  using fn_t = void (*)(lua_State *);
  static fn_t real = reinterpret_cast<fn_t>(dlsym(RTLD_NEXT, "luaL_openlibs"));
  if (real == nullptr) abort();
  real(L);
  if (luaL_dostring(L, kSandbox) != 0) abort();
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
  fuzz::init();
  current_config = fuzz::write_scratch(data, size, ".conf");
  char arg0[] = "conky";
  char *argv[] = {arg0, nullptr};
  try {
    check_config(1, argv, false);
  } catch (const std::exception &) {
    // An invalid config: conky --check-config prints the error and exits 1.
  }
  fuzz::clear_specials();
  return 0;
}
