#!/bin/bash
# Build and run the Mac preview of Zumbi (same drawing code as the firmware). Needs only the Mac's clang and zlib.
#   ./preview/build.sh           the 1.46" round board  -> preview/frames/*.png + preview/zumbi-sheet.png
#   ./preview/build.sh amoled18  the 1.8" AMOLED board  -> preview/frames-amoled18/*.png + preview/zumbi-sheet-amoled18.png
# Each run first self-tests the board's frame pipeline for that screen (must say "0 wrong").
set -e
cd "$(dirname "$0")/.."
mkdir -p preview/bin
case "${1:-}" in
  "")        FLAGS=(); OUT=zumbi-preview ;;
  amoled18)  FLAGS=(-DPET_W=368 -DPET_H=448 -DPET_CORNER=48 '-DPET_TAG="amoled18"' '-DPET_TITLE="1.8\" AMOLED, 368 \xC3\x97 448"'); OUT=zumbi-preview-amoled18 ;;
  *) echo "unknown board: $1 (use nothing or amoled18)" >&2; exit 2 ;;
esac
clang++ -std=c++17 -O2 -Wall -Wno-unused-function "${FLAGS[@]}" -o preview/bin/$OUT preview/preview.cpp src/pet/gfx.cpp src/pet/zumbi.cpp -lz
./preview/bin/$OUT --self-test
./preview/bin/$OUT
