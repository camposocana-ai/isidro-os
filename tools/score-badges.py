#!/usr/bin/env python3
"""score-badges.py — score a troop-badge detector against hand labels (made Dec 19 2026 for account-c's level 14-15
badges on the iPad).

  score-badges.py RULE.py [--sets A,B,C] [--work DIR] [--new-only] [--regress] [--quiet]

RULE.py defines detect(img) -> {"enemies": [(x, y, size), ...], "mine": [...]} for a PIL RGB image of a composed
964 x 1448 frame. It is the NEW part only: by default its points are added to the current Swift rule's points
(oldrule.py, a copy of Eye.blobs), dropping a new point within 20 px of an old one on the same side, because the
Swift change keeps the old rule for low-level badges. --new-only scores RULE.py alone.

Labels: WORK/labels/labels-<SET>.json (and WORK/heldout/labels-D.json for --sets D), one entry per frame:
  {"f078.5": {"badges": [{"x": 655, "y": 521, "side": "mine", "style": "gold15", "bar": "blue", "sure": true}], ...}}
A point matches a label on the same side within 35 px (greedy, nearest first). Labels with "sure": false are left
out (neither found nor missed; a point on one is not a false alarm). "Wrong side" = within 35 px of a label of the
other side.

--regress also runs RULE.py on tests/frames/*.png (iPhone, level 3-5 badges, no gold shields): every point it
finds there is a likely false alarm, since the old rule already covers those badges.
"""
import sys, os, json, glob, math, importlib.util, time
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
a = sys.argv[1:]
if not a or a[0] in ("-h", "--help"): print(__doc__); sys.exit(0)
opt = lambda n, d: a[a.index(n) + 1] if n in a else d
WORK = os.path.expanduser(opt("--work", os.path.join(ROOT, "work/badges")))
SETS = opt("--sets", "A,B,C").split(",")
quiet = "--quiet" in a


def load(path, name):
    spec = importlib.util.spec_from_file_location(name, path); m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m); return m


rule = load(os.path.abspath(a[0]), "rule")
old = load(os.path.join(WORK, "oldrule.py"), "oldrule")


def predict(img):
    n = rule.detect(img)
    if "--new-only" in a: return {k: [tuple(p) for p in n.get(k, [])] for k in ("enemies", "mine")}
    o = old.detect(img); out = {}
    for k in ("enemies", "mine"):
        pts = [tuple(p) for p in o[k]]
        for p in n.get(k, []):
            if all(math.hypot(p[0] - q[0], p[1] - q[1]) > 20 for q in pts): pts.append(tuple(p))
        out[k] = pts
    return out


labels = {}
for s in SETS:
    p = os.path.join(WORK, "heldout" if s == "D" else "labels", f"labels-{s}.json")
    labels.update(json.load(open(p)))

side_of = {"enemies": "enemy", "mine": "mine"}
tot = {k: {"tp": 0, "fp": 0, "fn": 0, "wrong": 0} for k in side_of}
fps, fns, t0 = [], [], time.time()
for fr, lab in sorted(labels.items(), key=lambda kv: float(kv[0][1:])):
    img = Image.open(os.path.join(WORK, "frames", fr + ".png")).convert("RGB")
    pred = predict(img)
    bl = lab.get("badges", [])
    for k, side in side_of.items():
        sure = [b for b in bl if b["side"] == side and b.get("sure", True)]
        unsure = [b for b in bl if b["side"] == side and not b.get("sure", True)]
        other = [b for b in bl if b["side"] != side]
        pairs = sorted(((math.hypot(p[0] - b["x"], p[1] - b["y"]), i, j) for i, p in enumerate(pred[k])
                        for j, b in enumerate(sure)), key=lambda t: t[0])
        up, ub = set(), set()
        for d, i, j in pairs:
            if d > 35 or i in up or j in ub: continue
            up.add(i); ub.add(j); tot[k]["tp"] += 1
        for i, p in enumerate(pred[k]):
            if i in up: continue
            if any(math.hypot(p[0] - b["x"], p[1] - b["y"]) <= 35 for b in unsure): continue
            if any(math.hypot(p[0] - b["x"], p[1] - b["y"]) <= 35 for b in other):
                tot[k]["wrong"] += 1; fps.append((fr, k, p, "wrong side"))
            else:
                tot[k]["fp"] += 1; fps.append((fr, k, p, "nothing there"))
        for j, b in enumerate(sure):
            if j not in ub: tot[k]["fn"] += 1; fns.append((fr, k, (b["x"], b["y"]), b.get("style", "?")))

print(f"sets {','.join(SETS)}: {len(labels)} frames, {time.time() - t0:.1f} s")
for k, t in tot.items():
    found = t["tp"] + t["fn"]; said = t["tp"] + t["fp"] + t["wrong"]
    rec = t["tp"] / found if found else 1; prec = t["tp"] / said if said else 1
    f1 = 2 * prec * rec / (prec + rec) if prec + rec else 0
    print(f"  {k:8} recall {rec:5.1%} ({t['tp']}/{found})  precision {prec:5.1%}  false {t['fp']}  wrong side {t['wrong']}  F1 {f1:.3f}")
if not quiet:
    for f in fps: print("  FALSE", *f)
    for f in fns: print("  MISSED", *f)
if "--regress" in a:
    n = 0
    for p in sorted(glob.glob(os.path.join(ROOT, "tests/frames/*.png"))):
        r = rule.detect(Image.open(p).convert("RGB"))
        k = len(r.get("enemies", [])) + len(r.get("mine", []))
        if k: n += k; print("  REGRESS", os.path.basename(p), r)
    print(f"  regress: {n} points from the new rule on the iPhone level 3-5 frames (should be 0)")
