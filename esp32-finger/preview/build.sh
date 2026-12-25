#!/bin/bash
# Build and run the Mac preview of Zumbi (same drawing code as the firmware). Writes preview/frames/*.png and
# preview/zumbi-sheet.png. Needs only the Mac's clang and zlib.
set -e
cd "$(dirname "$0")/.."
mkdir -p preview/bin
clang++ -std=c++17 -O2 -Wall -Wno-unused-function -o preview/bin/zumbi-preview preview/preview.cpp src/pet/gfx.cpp src/pet/zumbi.cpp -lz
./preview/bin/zumbi-preview --self-test
./preview/bin/zumbi-preview
