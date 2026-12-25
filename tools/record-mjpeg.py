#!/usr/bin/env python3
"""record-mjpeg.py URL OUTDIR [SECONDS] [EVERY]: save one JPEG from an MJPEG stream (WDA's, port 9100) every EVERY
seconds (default 0.5) for SECONDS (default 240). Used to map a new device's Clash layout (Dec 19 2026, iPad)."""
import sys, os, time, urllib.request
url, out = sys.argv[1], sys.argv[2]
secs = float(sys.argv[3]) if len(sys.argv) > 3 else 240
every = float(sys.argv[4]) if len(sys.argv) > 4 else 0.5
os.makedirs(out, exist_ok=True)
s = urllib.request.urlopen(url, timeout=10)
buf, t0, last, n = b"", time.time(), 0.0, 0
while time.time() - t0 < secs:
    chunk = s.read(65536)
    if not chunk: break
    buf += chunk
    while True:
        a = buf.find(b"\xff\xd8"); b = buf.find(b"\xff\xd9", a + 2)
        if a < 0 or b < 0: break
        jpg, buf = buf[a:b + 2], buf[b + 2:]
        now = time.time()
        if now - last >= every:
            last = now; n += 1
            open(os.path.join(out, "f%05.1f.jpg" % (now - t0)), "wb").write(jpg)
    if len(buf) > 4_000_000: buf = buf[-1_000_000:]
print(f"saved {n} frames to {out}")
