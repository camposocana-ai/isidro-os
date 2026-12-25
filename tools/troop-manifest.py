#!/usr/bin/env python3
"""troop-manifest.py OUT.json [--sources auto,labels,enemy,replay,youtube]

Gathers every labelled troop picture for training the troop namer (Dec 20 2026) into one list
[{path, card, battle, side, src}] for `troopbench feats` (tools/troopbench):
  auto    data/troops/auto/labels.json      our own units, auto-labelled from our plays (tools/troop-autolabel.py), side "mine"
  labels  data/troops/labels.json           the Dec 19 enemy crops two labelers agreed on ("_none" -> "_other"; "_air"/"_ground" left out)
  enemy   data/troops/enemy/labels.json     enemy crops labelled by cluster (tools/troop-clusters.py + a look at each sheet)
  replay  data/troops/replay-labels.json    replay units with exact card names (the replay watcher's files; read only)
  youtube data/troops/youtube-labels.json   YouTube gameplay units named by the deploy label (tools/youtube-watch.py; blue = "mine")
Replay "?u<id>" cards: named from replay-unknown-cards/<id>.json, then data/troops/replay-names.json, else "_u<id>".
Card names follow data/card-mechanics.json ("Mini PEKKA" -> "Mini P.E.K.K.A"). The battle is kept so tests hold out whole matches.
"""
import json, os, sys, re, glob

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
T = os.path.join(ROOT, "data", "troops")
MECH = json.load(open(os.path.join(ROOT, "data", "card-mechanics.json")))["cards"]
ALIAS = {"Mini PEKKA": "Mini P.E.K.K.A", "PEKKA": "P.E.K.K.A", "Pekka": "P.E.K.K.A", "Log": "The Log", "Super Mini PEKKA": "Super Mini P.E.K.K.A"}
_low = {re.sub(r"[^a-z]", "", k.lower()): k for k in MECH}


_RN = {}
try: _RN = {k: v for k, v in json.load(open(os.path.join(T, "replay-names.json"))).items() if k.startswith("?")}
except Exception: pass
for _p in glob.glob(os.path.join(T, "replay-unknown-cards", "*.json")):
    try:
        _u = json.load(open(_p))
        if _u.get("name"): _RN["?" + _u["id"]] = _u["name"]
    except Exception: pass


def norm(c):
    if not c or c.startswith("_"): return "_other" if c in ("_none", "_other", "_unknown") else c
    if c.startswith("?"): c = _RN.get(c, "_" + c[1:])      # unnamed new card: '_u<id>', a card the namer knows it does not know
    c = re.sub(r" \((hero|evo|hero evo)\)$", "", c)       # heroes / evolutions are named as their card
    c = ALIAS.get(c, c)
    return c if c in MECH else _low.get(re.sub(r"[^a-z]", "", c.lower()), c)


def battle_of(f):
    m = re.match(r"(\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d)", os.path.basename(f))
    return m.group(1) if m else "?"


def main():
    out = sys.argv[1]
    srcs = (sys.argv[sys.argv.index("--sources") + 1] if "--sources" in sys.argv else "auto,labels,enemy,replay,youtube").split(",")
    rows = []
    if "auto" in srcs and os.path.exists(f"{T}/auto/labels.json"):
        for l in json.load(open(f"{T}/auto/labels.json")):
            rows.append(dict(path=f"{T}/auto/crops/{l['file']}", card=norm(l["card"]), battle=l["battle"], side="mine", src="auto"))
    if "labels" in srcs and os.path.exists(f"{T}/labels.json"):
        for l in json.load(open(f"{T}/labels.json")):
            c = norm(l["card"])
            if c in ("_air", "_ground"): continue
            rows.append(dict(path=f"{T}/crops/{l['file']}", card=c, battle=battle_of(l["file"]), side="enemy", src="labels"))
    if "enemy" in srcs and os.path.exists(f"{T}/enemy/labels.json"):
        for l in json.load(open(f"{T}/enemy/labels.json")):
            rows.append(dict(path=f"{T}/enemy/crops/{l['file']}", card=norm(l["card"]), battle=l.get("battle") or battle_of(l["file"]), side="enemy", src="enemy"))
    rp = f"{T}/replay-labels.json"
    if "replay" in srcs and os.path.exists(rp):
        try: rl = json.load(open(rp))
        except Exception: rl = []
        if isinstance(rl, dict): rl = rl.get("labels") or rl.get("items") or []
        for l in rl:
            f = l.get("file") or l.get("crop") or l.get("path")
            if not f or not l.get("card"): continue
            p = f if os.path.isabs(f) else (f"{T}/{f}" if os.path.exists(f"{T}/{f}") else glob.glob(f"{T}/replay*/**/{os.path.basename(f)}", recursive=True)[:1] or [f"{T}/{f}"])
            p = p[0] if isinstance(p, list) else p
            side = l.get("side") or l.get("team") or "enemy"
            side = "mine" if str(side).lower() in ("mine", "blue", "me", "bottom") else "enemy"
            rows.append(dict(path=p, card=norm(l["card"]), battle="replay-" + str(l.get("replay") or l.get("battle") or l.get("match") or "?"), side=side, src="replay"))
    yp = f"{T}/youtube-labels.json"
    if "youtube" in srcs and os.path.exists(yp):
        try: yl = json.load(open(yp))
        except Exception: yl = []
        for l in yl:
            if not l.get("file") or not l.get("card"): continue
            side = "mine" if str(l.get("team") or l.get("side")).lower() in ("blue", "bottom", "mine") else "enemy"
            rows.append(dict(path=f"{T}/youtube-crops/{l['file']}", card=norm(l["card"]), battle="youtube-" + str(l.get("replay") or "?"), side=side, src="youtube"))
    rows = [r for r in rows if os.path.exists(r["path"])]
    # an unnamed new card needs 10+ pictures to be a class of its own; fewer are left out
    from collections import Counter as _C
    _n = _C(r["card"] for r in rows if r["card"].startswith("_u"))
    rows = [r for r in rows if not r["card"].startswith("_u") or _n[r["card"]] >= 10]
    json.dump(rows, open(out, "w"))
    from collections import Counter
    c = Counter((r["src"], r["card"]) for r in rows)
    print(f"{len(rows)} pictures; by source: {dict(Counter(r['src'] for r in rows))}")
    print("unknown card names:", sorted({r['card'] for r in rows if not r['card'].startswith('_') and r['card'] not in MECH}))


if __name__ == "__main__":
    main()
