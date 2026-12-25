#!/usr/bin/env bash
# Runs the opt-in A–B range loop probe against the locally generated fixtures.
# Usage: bash Scripts/probe-range-loop.sh [output-log-path]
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
NEXTFRAMEPLAYER_RANGE_PROBE=1 \
NEXTFRAMEPLAYER_TEST_VIDEO="$PRIMARY" \
NEXTFRAMEPLAYER_TEST_FLASH_VIDEO="$FLASH" \
  swift test --disable-sandbox --filter RangeLoopProbeTests 2>&1 | tee "$OUT" | grep -E "RANGE_PROBE|Executed [0-9]+ tests|error:" || true
