#!/bin/bash
# ./make-iosayudante.sh  - build the iosayudante gift firmware and write ONE image for the flasher:
#   dist/iosayudante.bin   bootloader + partition table + boot_app0 + app, merged, flashed at offset 0x0
#   dist/iosayudante.json  {version, chip, sha256, builtAt, size, offset, update{file, sha256, size}}
#   dist/iosayudante-update-<version>.bin  the app alone + its signature, for the board's Wi-Fi update page (/update)
# Gift build: never reads ~/.config/clash-finger (no Wi-Fi update password, open setup network). Flashes nothing.
# Signed updates (Dec 20 2026, review A3): the update file = app image + 72-byte trailer (raw ECDSA P-256 r||s over the
# image's SHA-256, then "IOSAYSG1"; src/update_sig.h). The private key lives ONLY in ~/.config/iosayudante-sign/
# (made here the first time, mode 600, never printed, never in a build); the firmware gets the public key through
# src/pet/update_pubkey.h, which this script rewrites when the key changes. Boards built with one key take updates
# signed with that key only: keep ~/.config/iosayudante-sign/ (Time Machine has it), or old gift boards need the flasher.
set -euo pipefail
cd "$(dirname "$0")"
PIO=~/Library/Python/3.9/bin/pio
ESPTOOL=~/.platformio/packages/tool-esptool/esptool
BOOTAPP0=~/.platformio/packages/framework-arduinoespressif32/tools/partitions/boot_app0.bin
B=${PLATFORMIO_BUILD_DIR:-.pio/build}/iosayudante
SIGN_DIR=~/.config/iosayudante-sign; SIGN_KEY=$SIGN_DIR/update-key.pem
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

# the signing key: make it once, keep it private
if [ ! -s "$SIGN_KEY" ]; then
  (umask 077; mkdir -p "$SIGN_DIR"; openssl ecparam -name prime256v1 -genkey -noout -out "$SIGN_KEY" 2>/dev/null)
  echo "made the update signing key in $SIGN_DIR (back it up: boards built with it take only updates it signs)"
fi
chmod 700 "$SIGN_DIR"; chmod 600 "$SIGN_KEY"
openssl ec -in "$SIGN_KEY" -pubout -out "$T/pub.pem" 2>/dev/null
PUBHEX=$(openssl ec -in "$SIGN_KEY" -pubout -outform DER 2>/dev/null | tail -c 65 | xxd -p | tr -d '\n')
{ [ ${#PUBHEX} = 130 ] && [ "${PUBHEX:0:2}" = 04 ]; } || { echo "can't read the public key from $SIGN_KEY" >&2; exit 1; }
PUBH=src/pet/update_pubkey.h
{ echo "// Made by make-iosayudante.sh: the PUBLIC key that iosayudante updates must be signed with (ECDSA P-256,"
  echo "// uncompressed point). The private key is in ~/.config/iosayudante-sign/ on Isidro's Mac, never in a build."
  echo "#pragma once"
  echo "static const uint8_t UPDATE_PUBKEY[65] = {"
  echo "$PUBHEX" | sed -E 's/(..)/0x\1,/g; s/,$//' | fold -w 80 | sed 's/^/  /'
  echo "};"; } > "$T/pub.h"
cmp -s "$T/pub.h" "$PUBH" || { cp "$T/pub.h" "$PUBH"; echo "wrote $PUBH (update key changed)"; }

env -u FINGER_OTA -u FINGER_AP "$PIO" run -e iosayudante
for f in "$B/bootloader.bin" "$B/partitions.bin" "$B/firmware.bin" "$BOOTAPP0"; do [ -s "$f" ] || { echo "missing $f" >&2; exit 1; }; done

# offsets for the ESP32-S3 with default_16MB.csv: bootloader 0x0, partition table 0x8000, otadata 0xe000, app0 0x10000
grep -q "^otadata,.*0xe000" ~/.platformio/packages/framework-arduinoespressif32/tools/partitions/default_16MB.csv \
  && grep -q "^app0,.*0x10000" ~/.platformio/packages/framework-arduinoespressif32/tools/partitions/default_16MB.csv \
  || { echo "partition table changed: check the offsets in make-iosayudante.sh" >&2; exit 1; }

mkdir -p dist
"$ESPTOOL" --chip esp32s3 merge-bin -o dist/iosayudante.bin --flash-mode keep --flash-freq keep --flash-size 16MB \
  0x0 "$B/bootloader.bin" 0x8000 "$B/partitions.bin" 0xe000 "$BOOTAPP0" 0x10000 "$B/firmware.bin"

VERSION=$(sed -n 's/^#define IOSAYUDANTE_VERSION "\(.*\)"/\1/p' src/pet/pet_api.h)
SHA=$(shasum -a 256 dist/iosayudante.bin | cut -d' ' -f1)
SIZE=$(stat -f %z dist/iosayudante.bin)
BUILT=$(date -u +%Y-%m-%dT%H:%M:%SZ)
UPD="iosayudante-update-$VERSION.bin"
# sign: DER signature from openssl -> raw r||s (64 bytes) + magic, appended to the app image
openssl dgst -sha256 -sign "$SIGN_KEY" -out "$T/sig.der" "$B/firmware.bin"
python3 -I - "$T/sig.der" "$T/sig.raw" <<'PY'
import sys
d = open(sys.argv[1], 'rb').read()
assert d[0] == 0x30
i = 2 if d[1] < 0x80 else 2 + (d[1] & 0x7f)
out = b''
for _ in range(2):
    assert d[i] == 0x02; n = d[i + 1]; v = d[i + 2:i + 2 + n].lstrip(b'\0'); i += 2 + n
    assert len(v) <= 32; out += v.rjust(32, b'\0')
open(sys.argv[2], 'wb').write(out)
PY
{ cat "$B/firmware.bin" "$T/sig.raw"; printf 'IOSAYSG1'; } > "dist/$UPD"
USHA=$(shasum -a 256 "dist/$UPD" | cut -d' ' -f1); USIZE=$(stat -f %z "dist/$UPD")
cat > dist/iosayudante.json <<EOF
{
  "name": "iosayudante",
  "version": "$VERSION",
  "chip": "esp32s3",
  "sha256": "$SHA",
  "builtAt": "$BUILT",
  "size": $SIZE,
  "offset": 0,
  "flashSize": "16MB",
  "usb": {"product": "iosayudante", "pid": "0x81F4"},
  "setupNetwork": "iosayudante-XXXX (last 4 hex digits of the Wi-Fi MAC)",
  "update": {"file": "$UPD", "sha256": "$USHA", "size": $USIZE, "page": "http://iosayudante-xxxx.local/update or http://192.168.4.1/update"}
}
EOF
# self-check: the image starts with the ESP image magic and the json hash matches the file
[ "$(xxd -p -l 1 dist/iosayudante.bin)" = "e9" ] || { echo "dist/iosayudante.bin does not start with an ESP image header" >&2; exit 1; }
[ "$(shasum -a 256 dist/iosayudante.bin | cut -d' ' -f1)" = "$(sed -n 's/^  "sha256": "\([0-9a-f]*\)",$/\1/p' dist/iosayudante.json)" ] || { echo "sha mismatch" >&2; exit 1; }
# the Wi-Fi update file must be an app image with an app description (what /update checks before writing)
[ "$(xxd -p -l 1 "dist/$UPD")" = "e9" ] && [ "$(xxd -p -s 32 -l 4 "dist/$UPD")" = "3254cdab" ] || { echo "dist/$UPD is not an ESP32 app image" >&2; exit 1; }
[ "$(xxd -p -s 32 -l 4 dist/iosayudante.bin)" != "3254cdab" ] || { echo "merged image would pass the update check" >&2; exit 1; }
# the signature check the board does, done here with openssl from the file as written: the trailer, the image part,
# a good signature, and a one-byte change that must fail
python3 -I - "dist/$UPD" "$B/firmware.bin" "$T" <<'PY'
import sys
f, fw, t = sys.argv[1], sys.argv[2], sys.argv[3]
d = open(f, 'rb').read(); img, tr = d[:-72], d[-72:]
assert tr[64:] == b'IOSAYSG1', 'no signature trailer'
assert img == open(fw, 'rb').read(), 'image part differs from firmware.bin'
def der(x):
    x = x.lstrip(b'\0') or b'\0'
    if x[0] & 0x80: x = b'\0' + x
    return b'\x02' + bytes([len(x)]) + x
body = der(tr[:32]) + der(tr[32:64])
open(t + '/check.der', 'wb').write(b'\x30' + bytes([len(body)]) + body)
open(t + '/img.bin', 'wb').write(img)
bad = bytearray(img); bad[len(bad) // 2] ^= 1; open(t + '/bad.bin', 'wb').write(bad)
PY
openssl dgst -sha256 -verify "$T/pub.pem" -signature "$T/check.der" "$T/img.bin" >/dev/null \
  || { echo "dist/$UPD: the signature does not verify" >&2; exit 1; }
! openssl dgst -sha256 -verify "$T/pub.pem" -signature "$T/check.der" "$T/bad.bin" >/dev/null 2>&1 \
  || { echo "a changed image still verifies: the check is broken" >&2; exit 1; }
# the private key must never be in what we hand out
openssl ec -in "$SIGN_KEY" -outform DER 2>/dev/null | python3 -I -c '
import sys
d = sys.stdin.buffer.read(); assert d[:2] == b"\x30\x77" and d[5:7] == b"\x04\x20", "unexpected key format"
k = d[7:39]
for f in sys.argv[1:]:
    if k in open(f, "rb").read(): sys.exit("the signing key is inside " + f)
' "dist/$UPD" dist/iosayudante.bin
echo "dist/$UPD  $USIZE bytes  sha256 $USHA  (Wi-Fi update page, signed, signature checked)"
echo "dist/iosayudante.bin  $SIZE bytes  sha256 $SHA  v$VERSION"
