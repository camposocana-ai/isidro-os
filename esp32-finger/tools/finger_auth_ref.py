#!/usr/bin/env python3
"""Reference for the finger board's protocol v4 tag (src/finger_auth.h). Stdlib only.
   tag = first 8 bytes of HMAC-SHA256(key, BE64(counter) || commands), as 16 lowercase hex; packet "#<counter> <tag> <commands>".
   python3 tools/finger_auth_ref.py vectors > test/auth_vectors.txt   (the test vectors the board code and the Swift
   sender are checked against; test/host/run.sh and `cr-eye selftest` read/hold the same lines)
   python3 tools/finger_auth_ref.py check test/auth_vectors.txt      (recompute every line)"""
import hashlib, hmac, struct, sys

def tag(key: bytes, counter: int, cmds: bytes) -> str:
    return hmac.new(key, struct.pack(">Q", counter) + cmds, hashlib.sha256).digest()[:8].hex()

def packet(key: bytes, counter: int, cmds: str) -> str:
    t = tag(key, counter, cmds.encode())
    return f"#{counter} {t} {cmds}" if cmds else f"#{counter} {t}"

CASES = [  # key hex, counter, commands
    ("000102030405060708090a0b0c0d0e0f", 1, "P"),
    ("000102030405060708090a0b0c0d0e0f", 1766200000000000, "AT 16384 25000"),
    ("000102030405060708090a0b0c0d0e0f", 1766200000000001, "TP 8 50;AT 16384 25000;W 100;AT 20000 12000"),
    ("ffeeddccbbaa99887766554433221100", 1766200000123456, "AD 1000 30000 16000 9000 150"),
    ("ffeeddccbbaa99887766554433221100", 9223372036854775807, ""),
    ("5a" * 16, 1766212345678901, "MODE abs"),
]

if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "vectors":
        print("# key counter tag packet   (tools/finger_auth_ref.py vectors; fields split by one tab)")
        for k, c, cmds in CASES:
            print(f"{k}\t{c}\t{tag(bytes.fromhex(k), c, cmds.encode())}\t{packet(bytes.fromhex(k), c, cmds)}")
    elif len(sys.argv) > 2 and sys.argv[1] == "check":
        n = bad = 0
        for line in open(sys.argv[2]):
            if line.startswith("#") or not line.strip(): continue
            k, c, t, pkt = line.rstrip("\n").split("\t")
            cmds = pkt.split(" ", 2)[2] if pkt.count(" ") >= 2 else ""
            n += 1; ok = tag(bytes.fromhex(k), int(c), cmds.encode()) == t and packet(bytes.fromhex(k), int(c), cmds) == pkt
            bad += not ok
            print(("PASS " if ok else "FAIL ") + pkt[:60])
        print(f"{n - bad}/{n} vectors" + (" PASS" if bad == 0 and n else " FAIL")); sys.exit(1 if bad or not n else 0)
    else:
        print(__doc__)
