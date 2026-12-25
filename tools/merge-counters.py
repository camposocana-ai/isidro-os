#!/usr/bin/env python3
"""Merge the checked counter tables (data/counters/checked-*.json) into one file the BRAIN reads: data/counters.json.

Each enemy card -> {"air", "counters": [{"card", "spot", "why", "elixir_trade"}], "avoid": [{"card", "why"}], "notes"}.
Counters stay in the order the researchers ranked them (best first). Every card name is checked against the card
table (data/cards-db.json, same name folding as CardDB.norm): unknown names and unknown spots are dropped and listed.
Event-only cards (cards-db "event": true, data/card-overrides.json) are dropped too: they are not in the live game.

  python3 tools/merge-counters.py [CR_EYE_HOME]      # exits 1 if nothing was merged
"""
import glob, json, os, re, sys

home = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("CR_EYE_HOME", os.path.expanduser("~/Desktop/cr-eye"))
norm = lambda s: re.sub(r"[^0-9a-z]", "", s.lower())
db_all = {norm(c["name"]): c for c in json.load(open(f"{home}/data/cards-db.json"))}
db = {k: c for k, c in db_all.items() if not c.get("event")}
SPOTS = {"path", "middle", "behind_tower", "on_top", "king"}
TRADES = {"positive", "even", "negative"}

out, dropped, dupes = {}, [], 0
for f in sorted(glob.glob(f"{home}/data/counters/checked-*.json")):
    for enemy, e in json.load(open(f)).items():
        if norm(enemy) not in db:
            dropped.append(f"enemy {enemy!r} ({os.path.basename(f)}){' (event card)' if norm(enemy) in db_all else ''}"); continue
        name = db[norm(enemy)]["name"]
        if name in out: dupes += 1
        cs = []
        for c in e.get("counters", []):
            if norm(c.get("card", "")) not in db: dropped.append(f"{name}: counter {c.get('card')!r}"); continue
            if c.get("spot") not in SPOTS: dropped.append(f"{name}: {c['card']} spot {c.get('spot')!r}"); continue
            cs.append({"card": db[norm(c["card"])]["name"], "spot": c["spot"], "why": c.get("why", ""),
                       "elixir_trade": c.get("elixir_trade") if c.get("elixir_trade") in TRADES else "even"})
        av = []
        for a in e.get("avoid", []):
            if norm(a.get("card", "")) not in db: dropped.append(f"{name}: avoid {a.get('card')!r}"); continue
            av.append({"card": db[norm(a["card"])]["name"], "why": a.get("why", "")})
        # a card can't be both a counter and one to avoid: the checked counter list wins
        av = [a for a in av if norm(a["card"]) not in {norm(c["card"]) for c in cs}]
        out[name] = {"air": bool(db[norm(name)].get("air")), "counters": cs, "avoid": av, "notes": e.get("notes", "")}

if not out:
    print("nothing merged"); sys.exit(1)
json.dump(dict(sorted(out.items())), open(f"{home}/data/counters.json", "w"), indent=1, ensure_ascii=False)
missing = sorted(c["name"] for k, c in db.items() if c["name"] not in out)
print(f"{len(out)} enemy cards, {sum(len(v['counters']) for v in out.values())} counters, "
      f"{sum(len(v['avoid']) for v in out.values())} avoid, {dupes} duplicate enemies (last kept)")
print(f"dropped {len(dropped)}:", *dropped[:40], sep="\n  ")
print(f"cards with no entry ({len(missing)}):", ", ".join(missing))
