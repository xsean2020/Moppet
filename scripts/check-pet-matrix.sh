#!/bin/sh
# Run the native pet matrix (all states + one-shot actions × chibi on/off),
# sample each action over time, and print the worst-frame table.
#
#   ./scripts/check-pet-matrix.sh [--quick|--full] [output-dir]
#
# --quick: one/two key moments per action (about 4 min on an M-series Mac)
# --full:  all sample points, including all four dance clips (about 4.2 min;
#          the extra samples overlap the same model-loading passes)
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BIN=${BIN:-"$ROOT/.build/debug/Moppet"}
MODE=${1:---quick}
case "$MODE" in
    --quick|--full) ;;
    *) echo "usage: $0 [--quick|--full] [output-dir]" >&2; exit 2 ;;
esac
OUT=${2:-"${TMPDIR:-/tmp}/moppet-pet-matrix"}
mkdir -p "$OUT"

STATUS=0
MOPPET_PET_NATIVE=1 "$BIN" --probe-pet-matrix "$OUT" "$MODE" \
    > "$OUT/matrix.out" 2> "$OUT/matrix.err" || STATUS=$?

# The probe writes summary.tsv and worst.md; show the human-readable worst
# table and point at the full trace.
cat "$OUT/worst.md"
echo
echo "pet-matrix: $MODE -> $OUT (full table: $OUT/summary.tsv, probe log: $OUT/matrix.err)"
exit "$STATUS"
