#!/usr/bin/env python3
"""troop-cluster-label.py MINEDIR CLUSTERS.json LABELS.json [--core 0.6] [--other-core 0.75] [--other-cap 2500] [--tag NAME]

Turns clusters of mined enemy pictures (troopbench `mine` + `cluster`) into training labels (Dec 20 2026).
LABELS.json maps a cluster id to the card seen on its sheet (or "_other" for things that are not troops: the river,
crowns, the ENEMY banner, tower HP bars, emotes, "Not enough Elixir" text...). Clusters not in the map (mixed fights)
are left out. Only the core of a cluster is kept (the pictures nearest its centre: --core of a card's cluster,
--other-core of an "_other" one), and "_other" is capped. Copies the pictures to data/troops/enemy/crops and adds to
data/troops/enemy/labels.json ([{file, card, battle, t, x, y, size, group, track, cluster}]); never deletes.
"""
import json, os, sys, shutil, random, argparse

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ap = argparse.ArgumentParser()
ap.add_argument("mine"); ap.add_argument("clusters"); ap.add_argument("labels")
ap.add_argument("--core", type=float, default=0.6); ap.add_argument("--other-core", type=float, default=0.75)
ap.add_argument("--other-cap", type=int, default=2500); ap.add_argument("--tag", default="")
a = ap.parse_args()
out = os.path.join(ROOT, "data", "troops", "enemy")
os.makedirs(f"{out}/crops", exist_ok=True)
lp = f"{out}/labels.json"
have = json.load(open(lp)) if os.path.exists(lp) else []
known = {l["file"] for l in have}
meta = {}
for line in open(f"{a.mine}/meta.jsonl"):
    m = json.loads(line); meta[m["file"]] = m
lab = json.load(open(a.labels))
new, other = [], []
for c in json.load(open(a.clusters)):
    card = lab.get(str(c["id"]))
    if not card: continue
    mem = c["members"]; keep = mem[:int(len(mem) * (a.other_core if card == "_other" else a.core))]
    for f in keep:
        if f in known: continue
        m = meta.get(f, {})
        row = dict(file=f, card=card, battle=m.get("battle"), t=m.get("t"), x=m.get("x"), y=m.get("y"), size=m.get("size"),
                   group=m.get("group"), track=m.get("track"), cluster=f"{a.tag}c{c['id']}")
        (other if card == "_other" else new).append(row)
random.seed(7); random.shuffle(other)
new += other[:a.other_cap]
for r in new:
    shutil.copyfile(f"{a.mine}/crops/{r['file']}", f"{out}/crops/{r['file']}")
have += new
json.dump(have, open(lp, "w"), indent=0)
from collections import Counter
print(f"added {len(new)}: {dict(Counter(r['card'] for r in new))}; {len(have)} enemy labels in all")
