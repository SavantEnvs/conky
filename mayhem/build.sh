#!/usr/bin/env bash
# mayhem/build.sh — conky: headless sanitized build of conky_core + libFuzzer harnesses,
# and a separate normal-flags build of the upstream Catch2 suite (test-conky).
# Re-runnable and offline: all third-party code is vendored in 3rdparty/; system
# libraries (Lua, ncurses) come from apt in the image.
set -euo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
: "${COVERAGE_FLAGS=}"
export SANITIZER_FLAGS DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"

# Headless feature set: no display server, no audio/journal/i18n; everything else default.
COMMON_OPTS=(
  -G "Unix Makefiles"
  -DBUILD_TESTING=ON -DBUILD_X11=OFF -DBUILD_WAYLAND=OFF -DBUILD_I18N=OFF
  -DBUILD_PULSEAUDIO=OFF -DBUILD_JOURNAL=OFF -DUSE_CCACHE=OFF
  -DCHECK_CODE_QUALITY=OFF -DMAINTAINER_MODE=OFF
)

# 1) Sanitized build of conky_core (the OBJECT library BUILD_TESTING creates: every
#    source except main.cc) and the conky binary. -O1 instead of NDEBUG-ing
#    RelWithDebInfo so asserts stay live.
# UBSan "alignment" is relaxed (only that check): lua::state::createuserdata
# (src/lua/luamm.hh) placement-news a 16-byte-aligned std::function into Lua userdata,
# which Lua aligns to 8, inside every lua::state constructor, so it fires before any
# input is read. ASan and every other UBSan check stay on and halting.
UBSAN_RELAX=""
case "$SANITIZER_FLAGS" in *undefined*) UBSAN_RELAX="-fno-sanitize=alignment" ;; esac
FUZZ_CFLAGS="$SANITIZER_FLAGS $UBSAN_RELAX $DEBUG_FLAGS -fsanitize=fuzzer-no-link"
cmake -S . -B build-fuzz "${COMMON_OPTS[@]}" \
  -DCMAKE_BUILD_TYPE=Fuzz \
  -DCMAKE_C_FLAGS_FUZZ="-O1" -DCMAKE_CXX_FLAGS_FUZZ="-O1" \
  -DCMAKE_C_FLAGS="$FUZZ_CFLAGS" -DCMAKE_CXX_FLAGS="$FUZZ_CFLAGS"
cmake --build build-fuzz -j"$MAYHEM_JOBS" --target conky

# 2) Link each harness against the same objects and libraries as the conky binary:
#    take CMake's own compile flags for conky_core and the conky link line, and
#    swap main.cc's object for the harness.
B=build-fuzz/src/CMakeFiles
flag() { sed -n "s/^$1 = //p" "$B/conky_core.dir/flags.make"; }
CXX_DEFS=$(flag CXX_DEFINES); CXX_INCS="-I$SRC/src $(flag CXX_INCLUDES)"; CXX_FL=$(flag CXX_FLAGS)
LINK=$(cat "$B/conky.dir/link.txt")
# conky_core objects (every object on conky's link line but main.cc's), then the libraries
# after "-o conky". Paths are relative to build-fuzz/src.
OBJS=$(printf '%s\n' "$LINK" | tr ' ' '\n' | tr -d '"' | grep '\.o$' | grep -v 'conky\.dir/main\.cc\.o$' | tr '\n' ' ')
LIBS=$(printf '%s\n' "$LINK" | sed -E 's/^.* -o [^ ]+ //')
LINK_TAIL="$OBJS $LIBS"
# Debian's libFuzzer runtime is built against libstdc++, conky against libc++ (its CMake
# forces -stdlib=libc++ under clang): the fuzzer link needs both. (clang rewrites a bare
# -lstdc++ to the selected -stdlib, hence -l:libstdc++.so.6.)
OUT=$SRC/build-fuzz/mayhem; mkdir -p "$OUT"

$CXX $CXX_DEFS $CXX_INCS $CXX_FL -c mayhem/lsan_off.cc -o "$OUT/lsan_off.o"
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o "$OUT/standalone_main.o"
for h in fuzz_template fuzz_config fuzz_mboxscan fuzz_tailhead; do
  $CXX $CXX_DEFS $CXX_INCS $CXX_FL -c "mayhem/harnesses/$h.cc" -o "$OUT/$h.o"
  (cd build-fuzz/src && $CXX $CXX_FL $LIB_FUZZING_ENGINE "$OUT/$h.o" "$OUT/lsan_off.o" \
     $LINK_TAIL -ldl -l:libstdc++.so.6 -o "/mayhem/$h")
  (cd build-fuzz/src && $CXX $CXX_FL "$OUT/standalone_main.o" "$OUT/$h.o" "$OUT/lsan_off.o" \
     $LINK_TAIL -ldl -o "/mayhem/$h-standalone")
done

# 3) Upstream test suite with the project's normal flags (separate tree).
cmake -S . -B build-test "${COMMON_OPTS[@]}" \
  -DCMAKE_BUILD_TYPE=RelWithDebInfo \
  -DCMAKE_C_FLAGS="$COVERAGE_FLAGS" -DCMAKE_CXX_FLAGS="$COVERAGE_FLAGS"
cmake --build build-test -j"$MAYHEM_JOBS" --target test-conky conky
