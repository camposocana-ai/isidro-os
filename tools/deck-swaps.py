#!/usr/bin/env python3
"""Interchangeable cards for every slot of a deck, from the checked counter table (data/counters.json).

For each card S in the deck: the enemies S answers (S listed as a counter with an even or better trade). A swap C
must fill the same job (win condition for a win condition, a spell for a spell, a building or a troop that kills
tanks for a building, a troop for a troop; an air hitter for an air hitter), cost within 1 elixir, and keep the
deck's coverage within 2 enemy cards of the original (4 for a building). Ranked by how many of S's enemies C also answers, then by the
deck's coverage with C in, then by the closer cost. Event cards (Super ..., Party ..., Santa ..., Terry) are left out.

  python3 tools/deck-swaps.py [DECK.json] [--write]
      DECK.json: {"deck": [...]} (default data/decks/ultimate/ultimate.json). Prints the coverage matrix and the
      swaps; --write stores them in the file as "swaps": {card: [alternates]} (old notes kept as "swap_notes").
"""
import json, os, re, sys

home = os.environ.get("CR_EYE_HOME", os.path.expanduser("~/Desktop/cr-eye"))
args = [a for a in sys.argv[1:] if not a.startswith("--")]
path = args[0] if args else f"{home}/data/decks/ultimate/ultimate.json"
norm = lambda s: re.sub(r"[^0-9a-z]", "", s.lower())
db = {norm(c["name"]): c for c in json.load(open(f"{home}/data/cards-db.json"))}
counters = json.load(open(f"{home}/data/counters.json"))
doc = json.load(open(path))
deck = doc["deck"]

def event(c): return re.match(r"(Super |Party |Santa |Terry)", c["name"]) is not None
answers = {}                     # card -> set of enemies it answers (even or better)
for enemy, e in counters.items():
    for c in e["counters"]:
        if c["elixir_trade"] in ("positive", "even"):
            answers.setdefault(norm(c["card"]), set()).add(enemy)

def job(c):
    if c["type"] == "Spell": return "spell"
    if c.get("buildingsOnly"): return "win"
    if c["type"] == "Building": return "building"
    return "troop"
def fits(s, c):
    js, jc = job(s), job(c)
    if js == "building": ok = jc == "building" or (jc == "troop" and "tank-killer" in c.get("tags", []) or jc == "troop" and (c.get("dps") or 0) >= 150)
    else: ok = js == jc
    if not ok or abs(s["elixir"] - c["elixir"]) > 1: return False
    if s.get("hitsAir") and not c.get("hitsAir") and js != "spell": return False
    # a spell that hits air (Arrows) is never swapped for one that only hits ground (the Log)
    if js == "spell" and norm(s["name"]) not in GROUND and norm(c["name"]) in GROUND: return False
    if js == "spell" and norm(c["name"]) == "goblinbarrel": return False   # a win condition, not a sweeper
    return True
GROUND = {"thelog", "barbarianbarrel", "earthquake"}

def coverage(d): return set().union(*(answers.get(norm(x), set()) for x in d))

base = coverage(deck)
print(f"{doc.get('name', path)}: answers {len(base)} of {len(counters)} enemy cards (even or better)")
print("  not answered: " + ", ".join(sorted(set(counters) - base)))
print("\ncoverage matrix (enemies each card answers alone):")
for s in deck: print(f"  {s:16} {len(answers.get(norm(s), set())):3}")

swaps = {}
for s in deck:
    S = db[norm(s)]; mine = answers.get(norm(s), set())
    cands = []
    for k, C in db.items():
        if C["name"] in deck or event(C) or not fits(S, C): continue
        cov = coverage([x for x in deck if x != s] + [C["name"]])
        if len(cov) < len(base) - (4 if job(S) == "building" else 2): continue
        share = len(mine & answers.get(k, set())) / max(len(mine), 1)
        if job(S) == "win":   # win conditions answer nothing: closest speed, then cost
            share = -abs((S.get("speed") or 60) - (C.get("speed") or 60)) / 100
        cands.append((share, len(cov), -abs(S["elixir"] - C["elixir"]), C["name"]))
    cands.sort(reverse=True)
    swaps[s] = [c[3] for c in cands[:4]]
    what = (lambda sh: "speed like it") if job(S) == "win" else (lambda sh: f"{sh:.0%} same enemies")
    print(f"\n{s} ({S['elixir']}): " + "; ".join(f"{n} ({what(sh)}, deck answers {cv})" for sh, cv, _, n in cands[:4]))

if "--write" in sys.argv:
    if isinstance(doc.get("swaps"), dict) and any(isinstance(v, str) for v in doc["swaps"].values()):
        doc["swap_notes"] = {**doc.get("swap_notes", {}), **{k: v for k, v in doc["swaps"].items() if isinstance(v, str)}}
    doc["swaps"] = swaps
    doc["coverage"] = {"answered": len(base), "of": len(counters), "unanswered": sorted(set(counters) - base)}
    json.dump(doc, open(path, "w"), indent=1, ensure_ascii=False)
    print(f"\nwrote swaps to {path}")
