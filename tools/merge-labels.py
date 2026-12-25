#!/usr/bin/env python3
"""merge-labels.py [DIR]: merge two labelers' troop labels (DIR/labels/labels-AAA-BBB-{A,B}.json, made by the
label-clash-troops workflow, Dec 19 2026) into DIR/labels.json for `cr-eye troops build`.
A picture keeps a name only when both labelers gave the same unit name; when the names differ (or one is unsure)
but both said the same flying/ground, it is kept as "_air" / "_ground". Deploy timers, "none" and "unknown" are dropped.
Prints agreement numbers so a bad labelling run shows up."""
import sys, json, glob, csv, os, collections
D = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/Desktop/cr-eye/data/troops")
files = {int(r["id"]): r["file"] for r in csv.DictReader(open(f"{D}/index.csv"))}
A, B = {}, {}
for p in glob.glob(f"{D}/labels/labels-*-A.json"):
    for e in json.load(open(p)): A[int(e["id"])] = e
for p in glob.glob(f"{D}/labels/labels-*-B.json"):
    for e in json.load(open(p)): B[int(e["id"])] = e
skip = {"deploying", "none", "unknown", "building", ""}
out, stats = [], collections.Counter()
for i, f in sorted(files.items()):
    a, b = A.get(i), B.get(i)
    if not a or not b: stats["missing"] += 1; continue
    ca, cb = (a.get("card") or "").strip(), (b.get("card") or "").strip()
    if ca in skip and cb in skip: stats["both skip"] += 1; continue
    if ca == cb and ca not in skip and "low" not in (a.get("conf"), b.get("conf")):
        out.append({"file": f, "card": ca, "air": a.get("air") if a.get("air") == b.get("air") else None}); stats["same name"] += 1
    elif a.get("air") is not None and a.get("air") == b.get("air"):
        out.append({"file": f, "card": "_air" if a["air"] else "_ground", "air": a["air"]}); stats["same air only"] += 1
    else:
        stats["disagree"] += 1
json.dump(out, open(f"{D}/labels.json", "w"), indent=1)
names = collections.Counter(e["card"] for e in out)
print(f"{len(files)} pictures: " + ", ".join(f"{k} {v}" for k, v in stats.items()))
print("names: " + ", ".join(f"{k} {v}" for k, v in names.most_common()))
