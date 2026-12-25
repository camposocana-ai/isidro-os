#!/bin/bash
# Mac test of the finger board's v4 check + the signed-update splitter, same headers as the firmware. Prints N/N PASS.
#   esp32-finger/test/host/run.sh            (also checks dist/iosayudante-update-<version>.bin when it exists)
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT=${TMPDIR:-/tmp}/finger-auth-test; mkdir -p "$OUT"
python3 tools/finger_auth_ref.py check test/auth_vectors.txt | tail -1
clang++ -std=c++17 -O2 -Wall -o "$OUT/auth_test" test/host/auth_test.cpp
V=$(sed -n 's/^#define IOSAYUDANTE_VERSION "\(.*\)"/\1/p' src/pet/pet_api.h)
UPD=dist/iosayudante-update-$V.bin
if [ -s "$UPD" ]; then "$OUT/auth_test" test/auth_vectors.txt "$UPD"; else "$OUT/auth_test" test/auth_vectors.txt; fi
