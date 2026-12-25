#!/usr/bin/env bash
# Runs the opt-in A–B range loop probe against the locally generated fixtures.
# Usage: bash Scripts/probe-range-loop.sh [output-log-path]
# Exit code: the status of the filtered test run (0 only when the probe passed).
set -euo pipefail
cd "$(dirname "$0")/.."

PRIMARY="$PWD/.build/qa-fixtures/h264-640x360-30fps-12s.mp4"
FLASH="$PWD/.build/seek-fixtures/h264-flash-320x180-120s.mp4"
if [[ ! -f "$PRIMARY" || ! -f "$FLASH" ]]; then
  echo "Missing fixtures. Run:" >&2
  echo "  bash Scripts/make-fixtures.sh" >&2
  echo "  bash Scripts/make-fixtures.sh --out .build/seek-fixtures flash" >&2
  exit 1
fi

OUT="${1:-$PWD/.build/range-loop-probe.log}"
set +e
NEXTFRAMEPLAYER_RANGE_PROBE=1 \
NEXTFRAMEPLAYER_TEST_VIDEO="$PRIMARY" \
NEXTFRAMEPLAYER_TEST_FLASH_VIDEO="$FLASH" \
  swift test --disable-sandbox --filter RangeLoopProbeTests > "$OUT" 2>&1
status=$?
set -e

# Show the probe rows, the probe suite summary and any compiler/test failures.
grep -E "RANGE_PROBE|Test Suite '(RangeLoopProbeTests|Selected tests)'|Executed [0-9]+ tests?, with|error:|failed" "$OUT" \
  | grep -v "Executed 0 tests" | grep -v " started at " || true
if [[ $status -eq 0 ]] && ! grep -q "Executed 1 test, with 0 failures" "$OUT"; then
  echo "Range loop probe did not run its test case (see $OUT)" >&2
  status=1
fi
if [[ $status -eq 0 ]]; then
  echo "Range loop probe passed (log: $OUT)"
else
  echo "Range loop probe failed (log: $OUT)" >&2
fi
exit $status
