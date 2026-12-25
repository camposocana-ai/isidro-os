#!/usr/bin/env python3
"""match-patterns.py — what Clash Hands' recorded matches say about the opponents and about us.

Isidro, Dec 19 2026: "instead of having agent play matches, use clash hands to play for us and inspect logs, to build on
improving it or finding patterns to enemies/popular decks". Clash Hands plays; this reads what it recorded:
  matches/<stamp>.jsonl   every frame (state + the BRAIN's choice), written during a battle
  matches/results.jsonl   one line per battle: result, tower damage, elixir review (Results.swift, ElixirReview.swift)

It reports, over all matches (or the last N with --last N):
  - the record, and the enemy cards seen most, with our win rate against each;
  - opponent decks: the cards seen together in one match (a rough deck), grouped when they share 2+ cards;
  - where and when they attack: first push (clock, lane), and which lane takes the most enemy troops;
  - our side: tower damage taken per lane, wasted elixir, the elixir-guess grade;
  - what to try: for the enemy cards in our losses, the counters from data/counters.json that this deck can play.

Only enemy units the troop detector (TroopID) names are counted; a unit counts in a match when it was named in 3+ frames
(one-frame names are usually wrong). Goblin Hut spawns Spear Goblins, Tombstone spawns Skeletons: those count once.
Usage: tools/match-patterns.py [--last N] [--home ~/Desktop/cr-eye] [--json]
"""
import argparse, collections, glob, json, os

RIVER_Y, MID_X = 640, 482
SPAWNERS = {"Goblin Hut": "Spear Goblins", "Tombstone": "Skeletons"}


def load_jsonl(path):
    out = []
    try:
        for line in open(path):
            try:
                out.append(json.loads(line))
            except ValueError:
                pass
    except OSError:
        pass
    return out


def match_facts(path):
    """Per battle: enemy cards (3+ frames), first push across the river, troops per lane on my side."""
    lines = [l for l in load_jsonl(path) if l.get("state", {}).get("battle")]
    frames = [l["state"] for l in lines]
    # enemy elixir reads (logs from Dec 19 2026 on): the guess per line and their counted plays
    guesses = [l["enemy"]["elixir"] for l in lines if l.get("enemy")]
    drops = [d for l in lines if l.get("enemy") for d in l["enemy"].get("drops", [])]
    if len(frames) < 30:
        return None
    named = collections.Counter()
    first_push = None
    lane = collections.Counter()
    for s in frames:
        kinds = s.get("enemyKinds") or []
        for k in kinds:
            if k:
                named[k] += 1
        for i, b in enumerate(s.get("enemies") or []):
            if b["y"] > RIVER_Y:                      # on my side of the river
                side = "left" if b["x"] < MID_X else "right"
                lane[side] += 1
                if first_push is None:
                    k = kinds[i] if i < len(kinds) else None
                    first_push = {"clock": s.get("timer"), "lane": side, "unit": k}
    cards = {k for k, n in named.items() if n >= 3}
    for hut, spawn in SPAWNERS.items():               # the spawn is not a card of its own
        if hut in cards:
            cards.discard(spawn)
    return {"guesses": guesses, "drops": drops, "cards": sorted(cards), "firstPush": first_push, "lane": dict(lane), "frames": len(frames),
            "opp": next((s.get("oppTrophies") for s in frames if s.get("oppTrophies")), None)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--home", default=os.environ.get("CR_EYE_HOME", os.path.expanduser("~/Desktop/cr-eye")))
    ap.add_argument("--last", type=int, default=0)
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--write-guard", action="store_true",
                    help="write data/guard-lane.json: the lane with 60%%+ of enemy troops over 5+ battles (else no lane)")
    a = ap.parse_args()
    mdir = os.path.join(a.home, "matches")
    results = {r["log"]: r for r in load_jsonl(os.path.join(mdir, "results.jsonl"))}
    logs = sorted(p for p in glob.glob(os.path.join(mdir, "20*.jsonl")))
    rows = []
    for p in logs:
        stamp = os.path.basename(p)[:-6]
        f = match_facts(p)
        if not f:
            continue
        r = results.get(stamp, {})
        f.update(log=stamp, result=r.get("result", "unrecorded"), r=r)
        rows.append(f)
    if a.last:
        rows = rows[-a.last:]
    if a.json:
        print(json.dumps([{k: v for k, v in x.items() if k != "r"} for x in rows], indent=1))
        return
    counters = {}
    try:
        counters = json.load(open(os.path.join(a.home, "data/counters.json")))
    except (OSError, ValueError):
        pass
    deck = []
    try:
        deck = json.load(open(os.path.join(a.home, "data/deck.json")))
    except (OSError, ValueError):
        pass
    norm = lambda c: c.replace(".", "").replace(" ", "").lower()
    in_deck = {norm(c) for c in deck}

    known = [x for x in rows if x["result"] in ("win", "loss")]
    w = sum(x["result"] == "win" for x in known)
    print(f"{len(rows)} battles read ({len(known)} with a known result: {w} W / {len(known) - w} L).")
    print()

    # enemy cards: how often, and how we do when they show up
    seen = collections.Counter(); wins = collections.Counter(); losses = collections.Counter()
    for x in rows:
        for c in x["cards"]:
            seen[c] += 1
            if x["result"] == "win": wins[c] += 1
            if x["result"] == "loss": losses[c] += 1
    print("Enemy cards seen (matches · our W-L when they showed up):")
    for c, n in seen.most_common(15):
        print(f"  {c:<16} {n:>2}   {wins[c]}-{losses[c]}")
    print()

    # rough decks: cards seen together; group matches sharing 2+ cards
    groups = []
    for x in rows:
        s = set(x["cards"])
        if len(s) < 2:
            continue
        for g in groups:
            if len(g["core"] & s) >= 2:
                g["core"] &= s; g["all"] |= s; g["n"] += 1; g["res"].append(x["result"]); break
        else:
            groups.append({"core": set(s), "all": set(s), "n": 1, "res": [x["result"]]})
    if groups:
        print("Opponent decks (cards seen together; core = in every match of the group):")
        for g in sorted(groups, key=lambda g: -g["n"]):
            res = collections.Counter(g["res"])
            print(f"  {g['n']}× core {' + '.join(sorted(g['core']))}  (also {', '.join(sorted(g['all'] - g['core'])) or '-'})"
                  f"  → {res['win']} W / {res['loss']} L")
        print()

    # where they attack
    lanes = collections.Counter(); pushes = collections.Counter(); clocks = []
    for x in rows:
        lanes.update(x["lane"])
        if x["firstPush"]:
            pushes[x["firstPush"]["lane"]] += 1
            c = x["firstPush"]["clock"]
            if c and ":" in c:
                m, s = c.split(":"); clocks.append(int(m) * 60 + int(s))
    tot = sum(lanes.values()) or 1
    if a.write_guard:
        big = max(("left", "right"), key=lambda k: lanes[k])
        share = lanes[big] * 100 // tot
        g = {"lane": big if share >= 60 and len(rows) >= 5 else None, "share": share, "battles": len(rows),
             "why": f"{share}% of enemy troops on my side were in the {big} lane; first pushes left {pushes['left']}x, right {pushes['right']}x"}
        json.dump(g, open(os.path.join(a.home, "data/guard-lane.json"), "w"), indent=1)
        print(f"Wrote data/guard-lane.json: guard {g['lane'] or 'no lane'} ({share}% over {len(rows)} battles).")
    print(f"Enemy troops on my side: left {lanes['left'] * 100 // tot}% / right {lanes['right'] * 100 // tot}%."
          f" First push: left {pushes['left']}×, right {pushes['right']}×" +
          (f", on average at {sum(clocks) // len(clocks) // 60}:{sum(clocks) // len(clocks) % 60:02d} on the clock." if clocks else "."))
    # our side
    rr = [x["r"] for x in rows if x["r"]]
    if rr:
        dl = sum(r.get("myLeftLost", 0) for r in rr); dr = sum(r.get("myRightLost", 0) for r in rr)
        first = collections.Counter((r.get("firstTowerLost") or "").split(" ")[0] for r in rr if r.get("firstTowerLost"))
        grades = collections.Counter((r.get("elixir") or {}).get("grade", "not reviewed").split(" (")[0] for r in rr)
        seenpct = [r["elixir"]["seenPct"] for r in rr if r.get("elixir")]
        print(f"My tower damage: left {dl}, right {dr}. First tower lost: " +
              (", ".join(f"{k} {v}×" for k, v in first.items()) or "none") + ".")
        print("Elixir guess: " + ", ".join(f"{k} {v}×" for k, v in grades.items()) +
              (f"; on average {sum(seenpct) // len(seenpct)}% of their spending seen." if seenpct else "."))
    # enemy elixir: what the BRAIN guessed, and the plays it counted
    gs = [g for x in rows for g in x["guesses"]]; ds = [d for x in rows for d in x["drops"]]
    if gs:
        short = [d for d in ds if d["before"] + 0.5 < d["cost"]]
        named = collections.Counter(d["card"] for d in ds if d.get("card"))
        big = collections.Counter(d["cost"] for d in ds)
        print(f"Enemy elixir (logged in {sum(1 for x in rows if x['guesses'])} battles): guess averaged {sum(gs) / len(gs):.1f},"
              f" at 10 in {sum(g >= 9.9 for g in gs) * 100 // len(gs)}% of frames. {len(ds)} enemy plays counted,"
              f" {len(short)} of them when the guess said they could not afford it (guess too low).")
        if named:
            print("  Plays named: " + ", ".join(f"{c} {n}×" for c, n in named.most_common(8)))
        print("  Play costs: " + ", ".join(f"{c} elixir {n}×" for c, n in sorted(big.items())))
    print()

    # what to try: counters for the cards in our losses
    lost_to = collections.Counter()
    for x in rows:
        if x["result"] == "loss":
            lost_to.update(x["cards"])
    if lost_to:
        print("What to try (counters for the enemy cards in our losses):")
        for c, n in lost_to.most_common(6):
            cs = (counters.get(c) or {}).get("counters") or []
            have = [k for k in cs if norm(k["card"]) in in_deck]
            pick = have[:2] or cs[:2]
            if not pick:
                print(f"  {c}: no counter on file"); continue
            line = "; ".join(f"{k['card']} at {k.get('spot', '?')} ({k.get('why', '')})" for k in pick)
            print(f"  {c} (in {n} loss{'es' if n > 1 else ''}): {line}" + ("" if have else "  [not in this deck]"))
    print()
    print("Last matches:")
    for x in rows[-8:]:
        fp = x["firstPush"] or {}
        print(f"  {x['log']}  {x['result']:<10} vs {x['opp'] or '?':>4}  cards: {', '.join(x['cards']) or '-'}"
              f"  · first push {fp.get('lane', '-')} at {fp.get('clock', '-')}")


if __name__ == "__main__":
    main()
