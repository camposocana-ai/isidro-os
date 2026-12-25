#!/bin/bash
# tools/sign-update.sh IN.bin OUT.bin : sign an ESP32 app image for a board's Wi-Fi/app update (Dec 21 2026).
# OUT = IN + ECDSA P-256 signature of SHA-256(IN) as raw r||s (64 bytes) + "IOSAYSG1" (src/update_sig.h).
# The private key is ~/.config/iosayudante-sign/update-key.pem (made by make-iosayudante.sh); it is read here only,
# never printed or copied. Boards hold the public key (src/pet/update_pubkey.h).
set -e
IN=$1; OUT=$2; KEY=~/.config/iosayudante-sign/update-key.pem
[ -s "$IN" ] && [ -n "$OUT" ] || { echo "usage: sign-update.sh IN.bin OUT.bin" >&2; exit 1; }
[ -s "$KEY" ] || { echo "no signing key (run make-iosayudante.sh once)" >&2; exit 1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
openssl dgst -sha256 -sign "$KEY" -out "$T/sig.der" "$IN"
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
{ cat "$IN" "$T/sig.raw"; printf 'IOSAYSG1'; } > "$OUT"
# self-check: the signature verifies against the public key
openssl ec -in "$KEY" -pubout -out "$T/pub.pem" 2>/dev/null
openssl dgst -sha256 -verify "$T/pub.pem" -signature "$T/sig.der" "$IN" >/dev/null && echo "signed $(basename "$OUT") ($(stat -f %z "$OUT") bytes)"
