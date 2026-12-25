#!/usr/bin/env python3
"""Score candidate decks for an account against the opponents it really meets, at the real card levels.

Isidro, Dec 20 2026 ("make a perfect deck."): which 8 of the cards an account owns beat today's opponents best?
Uses only our own data: the account's levels (data/collection.json), the opponent mix of its matches
(matches/results.jsonl, a card counts in a match when it was seen in 5+ frames), the duel and spell numbers of
tools/card-mechanics.py (my Princess tower helping) and the checked counter table (data/counters.json).

Per enemy card (weighted by how often it was met): the best answer's mechanics score plus half the second best (a
second answer covers the cycle), whether the counter table lists an even-or-better answer, and the chance a 4-card
hand holds an answer. Plus: Giant answers in hand (the Giant was in 92% of the guest's Dec 20 matches), cards their
common spells kill (Fireball L6 432, Arrows L6 228, Zap L6 120), air hitters, average elixir.

  python3 tools/deck-score.py "Giant,Mini P.E.K.K.A,..." ["..."]   [--account account-a] [--date 2026-12-20]
      [--enemy-level 6] [--tower 4] [--detail]
  python3 tools/deck-score.py --selftest
"""
import importlib.util, json, math, os, re, sys, collections

H = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
norm = lambda s: re.sub(r"[^0-9a-z]", "", s.lower())

def opt(name, d):
    return sys.argv[sys.argv.index(name) + 1] if name in sys.argv and sys.argv.index(name) + 1 < len(sys.argv) else d

def load_cm():
    spec = importlib.util.spec_from_file_location("cm", os.path.join(H, "tools", "card-mechanics.py"))
    cm = importlib.util.module_from_spec(spec); argv = sys.argv; sys.argv = ["cm"]; spec.loader.exec_module(cm); sys.argv = argv
    return cm

def mix(account, date, min_frames=5):
    rs = [json.loads(l) for l in open(os.path.join(H, "matches", "results.jsonl")) if l.strip()]
    rs = [r for r in rs if r.get("account") == account and r.get("log", "").startswith(date) and r.get("result")]
    c = collections.Counter()
    for r in rs:
        for k, v in (r.get("enemyCards") or {}).items():
            if v >= min_frames: c[k] += 1
    return {k: v / max(1, len(rs)) for k, v in c.items()}, len(rs)

def p_in_hand(n_answers, deck_size=8, hand=4):
    """chance a 4-card hand out of 8 holds at least one of n answers"""
    if n_answers <= 0: return 0.0
    return 1 - math.comb(deck_size - n_answers, hand) / math.comb(deck_size, hand)

# what their usual spells do to my cards (L6, the King level met most): Fireball 432, Arrows 228, Zap 120
THEIR_SPELLS = {"Fireball": 432, "Arrows": 228, "Zap": 120}
# A Giant answer and how much of one it is against the Giant + Goblins pushes we meet (Goblins came with 97% of them):
# a tank killer or a building whose pull holds (Goblin Cage: its Brawler, 485 HP at L3, outlives the escort) is a whole
# answer; Tombstone's pull is real but its 38-HP skeletons die to one Goblin hit each (half); Minions are listed
# "positive" on the Giant in the counter table and the Giant can't hit them back, but alone they let it reach the tower (half).
GIANT_ANSWERS = {"minipekka": 1, "goblincage": 1, "cannon": 1, "infernotower": 1, "tesla": 1, "bombtower": 1, "pekka": 1,
                 "tombstone": 0.5, "minions": 0.5, "megaminion": 0.5, "minionhorde": 0.5}

def p_answer(weights, deck_size=8, hand=4):
    """chance a 4-card hand holds a Giant answer, each card counting as its weight (whole answers first, a half answer
    adds half of what one more whole answer would)"""
    whole = sum(1 for w in weights if w >= 1); half = sum(w for w in weights if w < 1)
    lo = p_in_hand(whole, deck_size, hand); hi = p_in_hand(whole + math.ceil(half), deck_size, hand)
    return lo + (hi - lo) * (half / math.ceil(half) if half else 0)

_UC = {}
def _units(cm, c, lv):
    if (c, lv) not in _UC: _UC[(c, lv)] = cm.units_of(c, lv)
    return [dict(u) for u in _UC[(c, lv)]]

def score(deck, cm, levels, m, enemy_level, tower, counters, db, detail=False, mu=None):
    """mu: cm.matchups() of a bigger card pool, computed once (tools/deck-builder.py); rows of cards outside the deck are dropped"""
    if mu is None: mu = cm.matchups(deck, levels, enemy_level, tower)
    else:
        inn = {norm(c) for c in deck}
        mu = {e: dict(v, answers=[a for a in v["answers"] if norm(a["card"]) in inn]) for e, v in mu.items()}
    rows, total, wsum = [], 0.0, 0.0
    for e, w in sorted(m.items(), key=lambda x: -x[1]):
        key = next((k for k in mu if norm(k) == norm(e)), None)
        if not key: continue
        ans = [a for a in mu[key]["answers"] if a.get("score", -50) > -50]
        best = ans[0]["score"] if ans else -10
        second = ans[1]["score"] if len(ans) > 1 else -10
        good = [a for a in ans if (a.get("attacker_dead") and a.get("can_hit_it")) or a.get("clean")]
        listed = [c["card"] for c in counters.get(key, {}).get("counters", []) if c.get("elixir_trade") in ("positive", "even")
                  and any(norm(c["card"]) == norm(d) for d in deck)]
        s = max(-10, best) + 0.5 * max(-10, second) + 3 * p_in_hand(len(good)) + (2 if listed else 0)
        total += w * s; wsum += w
        rows.append((key, round(w, 2), ans[0]["card"] if ans else "-", round(best, 1), len(good), listed[:3]))
    cards = [db[norm(c)] for c in deck]
    avg = sum(c["elixir"] for c in cards) / 8
    gw = [GIANT_ANSWERS[norm(c)] for c in deck if norm(c) in GIANT_ANSWERS]
    giant = round(sum(gw), 1)
    air = sum(1 for c in cards if c["type"] == "Troop" and c.get("hitsAir") and not c.get("buildingsOnly"))
    # my troops their spells kill outright, at my levels (units of a card at its level vs the spell)
    weak = {}
    for c in deck:
        if db[norm(c)]["type"] != "Troop": continue
        us = _units(cm, c, levels.get(c, cm.START.get(cm.crec(c)["rarity"], 1)))
        weak[c] = [sp for sp, d in THEIR_SPELLS.items() if us and all(u["hp_left"] <= d for u in us)]
    spells = [c for c in cards if c["type"] == "Spell"]
    # a spell that kills nothing in the mix (5%+) that a cheaper spell of the deck doesn't already kill is a dead slot:
    # the BRAIN only casts a big spell for its cost in kills (Brain fireball-use), so it sits in the 4-card hand
    # (Dec 20 sims, 15 logs: L3 Fireball next to L5 Arrows was cast 0 times)
    kills = {}
    for sp in spells:
        lv = levels.get(sp["name"], cm.START.get(sp["rarity"], 1))
        d = (sp.get("damage") or 0) * 1.1 ** (lv - cm.START.get(sp["rarity"], 1))
        kills[sp["name"]] = {e for e, w in m.items() if w >= 0.05 and db.get(norm(e), {}).get("type") == "Troop"
                             and (us := _units(cm, e, enemy_level)) and all(u["hp_left"] <= d for u in us)}
    dead = [a["name"] for a in spells if kills[a["name"]] and any(b["elixir"] < a["elixir"] and kills[a["name"]] <= kills[b["name"]] for b in spells)]
    out = {"deck": deck, "avg_elixir": round(avg, 3), "matchup_score": round(total / max(1e-9, wsum), 2),
           "giant_answers": giant, "giant_answer_in_hand_pct": round(100 * p_answer(gw)), "air_hitters": air,
           "spells": [c["name"] for c in spells], "spell_kills": {k: sorted(v) for k, v in kills.items()}, "redundant_spells": dead,
           "killed_by_their_spells": {k: v for k, v in weak.items() if v},
           "win_conditions": [c["name"] for c in cards if c.get("buildingsOnly")]}
    # the total: matchups, then the Giant answer in hand (x10 of its share), a penalty off 3.3-3.8 elixir, -0.3 for each
    # card a common enemy spell kills outright, +1 for a second air hitter, -1 for a redundant spell (dead slot)
    out["total"] = round(out["matchup_score"] + 10 * p_answer(gw) * m.get("Giant", 0)
                         - 4 * max(0, 3.3 - avg, avg - 3.8) - 0.3 * len(out["killed_by_their_spells"]) + (1 if air >= 2 else 0) - 1.0 * len(dead), 2)
    if detail: out["per_enemy"] = rows
    return out

def main():
    cm = load_cm()
    db = {norm(c["name"]): c for c in json.load(open(os.path.join(H, "data", "cards-db.json")))}
    counters = json.load(open(os.path.join(H, "data", "counters.json")))
    levels = json.load(open(os.path.join(H, "data", "collection.json")))
    if "--selftest" in sys.argv:
        ok = abs(p_in_hand(1) - 0.5) < 1e-9 and abs(p_in_hand(2) - 55 / 70) < 1e-9 and p_in_hand(0) == 0
        r = score(["Giant", "Mini P.E.K.K.A", "Musketeer", "Arrows", "Archers", "Minions", "Spear Goblins", "Knight"], cm, levels,
                  {"Giant": 1.0, "Goblins": 1.0}, 6, 4, counters, db)
        ok = ok and r["avg_elixir"] == 3.375 and r["giant_answers"] == 1.5 and "Minions" in r["killed_by_their_spells"]
        print("PASS" if ok else "FAIL", r["total"]); sys.exit(0 if ok else 1)
    m, n = mix(opt("--account", "account-a"), opt("--date", "2026-12-20"))
    decks = [[c.strip() for c in a.split(",")] for a in sys.argv[1:] if "," in a]
    print(f"opponent mix: {n} matches; " + ", ".join(f"{k} {100 * v:.0f}%" for k, v in sorted(m.items(), key=lambda x: -x[1])[:14]))
    for d in decks:
        bad = [c for c in d if norm(c) not in db]
        if bad or len(d) != 8: print("skip", d, bad); continue
        r = score(d, cm, levels, m, int(opt("--enemy-level", 6)), int(opt("--tower", 4)), counters, db, "--detail" in sys.argv)
        print(json.dumps({k: v for k, v in r.items() if k != "per_enemy"}))
        for row in r.get("per_enemy", []): print("   ", *row)

if __name__ == "__main__":
    main()
