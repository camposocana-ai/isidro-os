#!/usr/bin/env python3
"""contact-sheet.py — put a match's saved 1-per-second frames side by side, labelled with time and clock, to mark
enemy plays by hand (data/elixir-truth/<log>.json; Dec 19 2026, "make sure the bot catches 24/24 plays").
Frames are cropped to the arena (89,60,489,620 in the 578x868 jpgs), 12 per sheet (4 x 3).
Usage: tools/contact-sheet.py <match-folder> <from_t> <to_t> [out-prefix]   -> out-prefix-N.png (default /tmp/sheet)
"""
import glob, json, os, re, sys
from PIL import Image, ImageDraw
folder, a, b = sys.argv[1].rstrip("/"), float(sys.argv[2]), float(sys.argv[3])
out = sys.argv[4] if len(sys.argv) > 4 else "/tmp/sheet"
clock = {}
if os.path.exists(folder + ".jsonl"):
    for l in open(folder + ".jsonl"):
        s = json.loads(l)["state"]; clock[round(s["t"], 1)] = s.get("timer")
def clk(t):
    k = min(clock, key=lambda x: abs(x - t)) if clock else None
    return clock.get(k) or "" if k is not None else ""
fs = [f for f in sorted(glob.glob(folder + "/t*.jpg")) if a <= float(re.search(r"t(\d+\.\d)", f).group(1)) <= b]
W, H, S = 400, 560, 0.55
for n in range(0, len(fs), 12):
    sheet = Image.new("RGB", (int(W * S) * 4, int(H * S) * 3), "black"); d = ImageDraw.Draw(sheet)
    for i, f in enumerate(fs[n:n + 12]):
        t = float(re.search(r"t(\d+\.\d)", f).group(1))
        im = Image.open(f).crop((89, 60, 489, 620)).resize((int(W * S), int(H * S)))
        x, y = (i % 4) * int(W * S), (i // 4) * int(H * S); sheet.paste(im, (x, y))
        d.rectangle((x, y, x + 92, y + 14), fill="black"); d.text((x + 2, y + 1), f"{t:.1f} {clk(t)}", fill="yellow")
    p = f"{out}-{n // 12}.png"; sheet.save(p); print(p)
