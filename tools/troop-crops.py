#!/usr/bin/env python3
"""troop-crops.py PICTURES_DIR LOGS_DIR OUT [--every 2] [--max 640]

Cuts a picture of every enemy troop the EYE logged, for labelling and for the troop detector (Dec 19 2026).
PICTURES_DIR holds one folder per battle (t*.jpg at 0.6 scale every second, full_t*.png every 5 s);
LOGS_DIR holds the battles' .jsonl logs (state.enemies = red badges, reference px of the 964 x 1448 frame).
The troop is drawn under its badge, so each crop is the box x-60..x+60, y-30..y+110 around the badge (reference px),
saved at 120 x 140. Badges within 70 px of one already cut in the last 3 s of the same battle are skipped
(the same troop walking). Writes OUT/crops/*.png, OUT/index.csv and OUT/sheets/sheet-NNN.png (4 x 4 crops, numbered).
"""
import sys, os, json, glob, re, csv, argparse
from PIL import Image, ImageDraw

ap = argparse.ArgumentParser()
ap.add_argument("pics"); ap.add_argument("logs"); ap.add_argument("out")
ap.add_argument("--every", type=float, default=2.0); ap.add_argument("--max", type=int, default=640)
a = ap.parse_args()
os.makedirs(f"{a.out}/crops", exist_ok=True); os.makedirs(f"{a.out}/sheets", exist_ok=True)

rows = []
for bdir in sorted(glob.glob(f"{a.pics}/2026-*")):
    battle = os.path.basename(bdir.rstrip("/"))
    logp = f"{a.logs}/{battle}.jsonl"
    if not os.path.exists(logp): continue
    states = []
    for line in open(logp):
        try: states.append(json.loads(line)["state"])
        except Exception: pass
    frames = []
    for f in glob.glob(f"{bdir}/*"):
        m = re.search(r"(full_)?t(\d+\.\d)\.(png|jpg)$", f)
        if m: frames.append((float(m.group(2)), f, 1.0 if m.group(1) else 0.6))
    # prefer the full-size picture when both exist for (nearly) the same moment
    frames.sort(key=lambda x: (x[0], -x[2]))
    recent, last_t = [], -99.0
    for t, f, sc in frames:
        if t - last_t < a.every: continue
        st = min(states, key=lambda s: abs(s.get("t", -99) - t), default=None)
        if not st or abs(st.get("t", -99) - t) > 0.35 or not st.get("battle"): continue
        enemies = st.get("enemies", [])
        if not enemies: continue
        last_t = t
        recent = [r for r in recent if t - r[2] <= 3]
        try: im = Image.open(f).convert("RGB")
        except Exception: continue
        for b in enemies:
            x, y, size = b["x"], b["y"], b.get("size", 0)
            if any(abs(x - rx) < 70 and abs(y - ry) < 70 for rx, ry, _ in recent): continue
            recent.append((x, y, t))
            box = [int(v * sc) for v in (x - 60, y - 30, x + 60, y + 110)]
            crop = im.crop(box).resize((120, 140))
            name = f"{battle}_t{t:06.1f}_x{x}_y{y}.png"
            crop.save(f"{a.out}/crops/{name}")
            rows.append({"file": name, "battle": battle, "t": round(t, 1), "x": x, "y": y, "size": size,
                         "ours_y_side": "their" if y < 640 else "mine"})

# spread the cap over the battles evenly
if len(rows) > a.max:
    step = len(rows) / a.max
    keep = {int(i * step) for i in range(a.max)}
    for i, r in enumerate(rows):
        if i not in keep: os.remove(f"{a.out}/crops/{r['file']}")
    rows = [r for i, r in enumerate(rows) if i in keep]

for i, r in enumerate(rows): r["id"] = i + 1
with open(f"{a.out}/index.csv", "w", newline="") as fh:
    w = csv.DictWriter(fh, fieldnames=["id", "file", "battle", "t", "x", "y", "size", "ours_y_side"]); w.writeheader(); w.writerows(rows)

# contact sheets: 4 x 4, each crop 240 x 280 (2x) with its id
for s in range(0, len(rows), 16):
    sheet = Image.new("RGB", (4 * 244, 4 * 300), (20, 20, 20)); d = ImageDraw.Draw(sheet)
    for k, r in enumerate(rows[s:s + 16]):
        c = Image.open(f"{a.out}/crops/{r['file']}").resize((240, 280))
        X, Y = (k % 4) * 244 + 2, (k // 4) * 300 + 18
        sheet.paste(c, (X, Y)); d.rectangle([X, Y - 16, X + 60, Y - 1], fill=(255, 255, 0)); d.text((X + 4, Y - 15), f"#{r['id']}", fill=(0, 0, 0))
        # mark where the badge is (top centre of the crop: badge at 30 px down in 140, i.e. 60 px in 280)
        d.line([(X + 110, Y + 60), (X + 130, Y + 60)], fill=(0, 255, 255), width=1)
    sheet.save(f"{a.out}/sheets/sheet-{s // 16 + 1:03d}.png")
print(f"{len(rows)} enemy troop crops, {(len(rows) + 15) // 16} sheets in {a.out}")
