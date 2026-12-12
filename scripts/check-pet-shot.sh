#!/bin/sh
# Render the native pet offscreen for idle × chibi(on/off) and check the pixels.
#
# Not part of --smoke: the probe needs a GUI session/RealityKit, while --smoke
# stays headless. Run this on macOS 15+ (arm64; x86_64 needs MOPPET_PET_NATIVE=1
# and the Metal compiler workaround described in docs/MATE-PET-NATIVE.md).
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BIN=${1:-"$ROOT/.build/debug/Moppet"}
OUT=${2:-"${TMPDIR:-/tmp}/moppet-pet-shot-check"}
mkdir -p "$OUT"

MOPPET_PET_NATIVE=1 "$BIN" --probe-pet-shot "$OUT/idle.png" 460 540 idle check
"$BIN" --pet-shot-check "$OUT/idle.png" edge=4

MOPPET_PET_NATIVE=1 "$BIN" --probe-pet-shot "$OUT/idle-chibi.png" 460 540 idle chibi check
"$BIN" --pet-shot-check "$OUT/idle-chibi.png" edge=4

echo "pet-shot: idle × chibi on/off PASS -> $OUT"
