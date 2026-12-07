#!/usr/bin/env bash
#
# mayhem/build.sh with the project's normal flags) and report per-test-case results.
# mayhem/test.sh — RUN this repo's OWN functional test suite (already built by mayhem/build.sh).
# exit 0 = pass. EDIT per repo. PATCH-grade oracle: after an agent patches the source, the grader
# rebuilds (build.sh) then runs this. DELETE this file if the repo has no meaningful tests.
#
# IMPORTANT:
#  * Must assert BEHAVIOR/OUTPUT, not just exit status. The oracle has to check asserted values /
#    golden-output diffs / known-answer results — so a PATCH that "fixes" a bug by making the program
#    exit(0) (or any no-op) FAILS here. Running inputs and checking only "exit 0 / didn't crash" is
#    NOT a functional test (it's trivially reward-hackable) — use the project's real assertion suite.
#  * Do NOT build here — mayhem/build.sh already compiled the test suite (with the project's normal
#    flags). This script only RUNS the pre-built tests and reports counts. If the test runner is
#    missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
#  * REQUIRED OUTPUT — a CTRF (https://ctrf.io) summary so Mayhem/the PATCH grader reads the counts:
#      - writes a CTRF JSON report to ${CTRF_REPORT:-$SRC/ctrf-report.json}, and
#      - prints a one-line `CTRF {...}` marker to stdout (same JSON, compact).
#    Only `results.summary` (with tests/passed/failed/pending/skipped/other) is required.
#    Use the emit_ctrf helper below; it computes tests = passed+failed+skipped and sets the exit
#    code (0 iff failed==0). Map your framework's output to passed/failed/skipped.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"   # build parallelism; env-overridable, falls back to nproc (use -j"$MAYHEM_JOBS")
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
# Writes a CTRF report (file + stdout `CTRF {...}` marker) and returns non-zero iff failed>0.
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

RUNNER="$SRC/build-test/tests/test-conky"
[ -x "$RUNNER" ] || { echo "missing $RUNNER: mayhem/build.sh did not build the suite" >&2; emit_ctrf catch2 0 1; exit 1; }

# Excluded: "cmdline_to_pid finds the current process" scans /proc for a process with the
# runner's command line and fails whenever another process shares it (parallel runs,
# container PID namespaces): a property of the host, not of conky.
EXCLUDE='~cmdline_to_pid finds the current process'
XML=$(mktemp)
(cd "$SRC/build-test/tests" && "$RUNNER" -r junit "$EXCLUDE") > "$XML" 2>/dev/null
rc=$?
cases=$(grep -c '<testcase ' "$XML" || true)
failed=$(grep -cE '<(failure|error) ' "$XML" || true)
skipped=$(grep -c '<skipped' "$XML" || true)
rm -f "$XML"
echo "test-conky exit=$rc testcases=$cases failed=$failed skipped=$skipped"
# A runner that reported nothing (or exited non-zero with no failure recorded) failed.
if [ "$cases" -eq 0 ] || { [ "$rc" -ne 0 ] && [ "$failed" -eq 0 ]; }; then failed=$((failed + 1)); fi
passed=$(( cases - failed - skipped )); [ "$passed" -ge 0 ] || passed=0

# Upstream's Python ctest tests (tests/CMakeLists.txt registers them whenever Python3 is found),
# run against the conky binary build.sh built in build-test, with the arguments and environment
# ctest gives them for this headless build (BUILD_GUI, OWN_WINDOW and BUILD_WAYLAND are off;
# OS_LINUX on, BUILD_NVIDIA_NVML off). Not run: the x11/wayland scripts and bundled_output
# (registered only under BUILD_X11/BUILD_WAYLAND) and extras_install (BUILD_EXTRAS, packaging).
CONKY="$SRC/build-test/src/conky"
TESTS="$SRC/tests"
if [ ! -x "$CONKY" ] || ! command -v python3 >/dev/null; then
  echo "missing $CONKY or python3: cannot run upstream's CLI tests" >&2
  failed=$((failed + 1))
else
  # config_check: a unittest module; count its per-case verdicts (verbosity=2 output).
  LOG=$(mktemp)
  CONKY_TEST_GUI=0 CONKY_TEST_WINDOW_HINTS=0 timeout 300 \
    python3 "$TESTS/test-config-check.py" "$CONKY" > "$LOG" 2>&1
  rc=$?
  ok=$(grep -cE ' \.\.\. ok$' "$LOG" || true)
  bad=$(grep -cE ' \.\.\. (FAIL|ERROR)$' "$LOG" || true)
  skip=$(grep -cE ' \.\.\. skipped' "$LOG" || true)
  echo "config_check exit=$rc ok=$ok failed=$bad skipped=$skip"
  [ "$rc" -eq 0 ] || tail -40 "$LOG" >&2
  if [ $((ok + bad + skip)) -eq 0 ] || { [ "$rc" -ne 0 ] && [ "$bad" -eq 0 ]; }; then bad=$((bad + 1)); fi
  passed=$((passed + ok)); failed=$((failed + bad)); skipped=$((skipped + skip))
  rm -f "$LOG"

  # display_doctor and device_discovery: one assertion script each, pass iff exit 0.
  for t in "display_doctor:test-display-doctor.py" "device_discovery:test-device-discovery.py 1 0"; do
    name=${t%%:*}; read -r script args <<<"${t#*:}"
    # shellcheck disable=SC2086
    if out=$(timeout 120 python3 "$TESTS/$script" "$CONKY" $args 2>&1); then
      echo "$name passed"; passed=$((passed + 1))
    else
      echo "$name FAILED:"; echo "$out" | tail -40; failed=$((failed + 1))
    fi
  done
fi
emit_ctrf catch2+ctest-python "$passed" "$failed" "$skipped"
