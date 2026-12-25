#!/usr/bin/env python3
"""Build the best deck for ANY account from its own cards and levels, and the deck to grow into.

Isidro, Dec 20 2026: "can we have a "build an ultimate deck" based off their cards, and card levels, and level in
general, if early level we can start forming a new deck, levling it up, thats what the game is about anyway.."

Reads (nothing new to fill by hand when it is already known):
  data/collections/<account>.json   the account profile: {"king", "trophies", "cards": {name: level}} or
                                    "cardsFrom": "data/collection.json" (what `cr-eye collection shot.png --save` writes for
                                    the guest). No profile: the 8 Training Camp cards at their first level, King 1, marked
                                    "assumed" (a brand-new account; read its Collection screen to make it real).
  matches/results.jsonl             trophies (latest of the account) and the opponent mix near those trophies
  tools/card-mechanics.py           duels and spell kills at the real levels; tools/deck-score.py scores a deck
  data/counters.json, data/cards-db.json, tools/deck-link.py (copy links)

Writes data/decks/suggested-<account>.json (machine-readable, for Clash Hands / Clash Pilot) with:
  best_now     the strongest 8 of the owned cards at today's levels vs the opponent mix (their King ~2 above ours)
  grow_into    the target deck from cards unlocked up to 2 arenas ahead, same win condition when it can be,
               with the path: which card goes in as each unlocks or levels, and what it replaces
  upgrade_first  deck cards ranked by score gained per 1000 gold for their next level
  request / donate, levels to aim for by King level, copy links, and a plain-words summary

  python3 tools/deck-builder.py --account account-a [--write] [--enemy-level N] [--quick]
  python3 tools/deck-builder.py --selftest
"""
import importlib.util, itertools, json, math, os, random, re, sys, collections, datetime

H = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
norm = lambda s: re.sub(r"[^0-9a-z]", "", s.lower())

def mod(name, file):
    spec = importlib.util.spec_from_file_location(name, os.path.join(H, "tools", file))
    m = importlib.util.module_from_spec(spec); argv = sys.argv; sys.argv = [file]; spec.loader.exec_module(m); sys.argv = argv
    return m

def opt(name, d):
    return sys.argv[sys.argv.index(name) + 1] if name in sys.argv and sys.argv.index(name) + 1 < len(sys.argv) else d

DB = {norm(c["name"]): c for c in json.load(open(os.path.join(H, "data", "cards-db.json")))}
FIRST = {"Common": 1, "Rare": 3, "Epic": 6, "Legendary": 9, "Champion": 11}
# Cards the BRAIN has no rule for (it would hold them or misuse them): utility spells, elixir pumps, event cards
BOT_SKIP = {"rage", "clone", "mirror", "tornado", "freeze", "healspirit", "elixircollector", "goblindrill", "graveyard",
            "partyrocket", "partyhut", "royaldelivery", "earthquake", "lightning", "terry"}
def event(n): return bool((DB.get(norm(n)) or {}).get("event")) or re.match(r"(Super |Party |Santa |Terry)", n) is not None   # cards-db "event" (card-overrides.json)
# Arena by trophies (approximate, for unlocks): Training Camp 0, then 1 Goblin Stadium .. 15 Miner's Mine
ARENA_AT = [(0, 1), (300, 2), (600, 3), (1000, 4), (1300, 5), (1600, 6), (2000, 7), (2300, 8), (2600, 9), (3000, 10),
            (3400, 11), (3800, 12), (4200, 13), (4600, 14), (5000, 15)]
def arena_of(trophies): return max(a for t, a in ARENA_AT if trophies >= t) if trophies is not None else 1
def trophies_for(arena): return next((t for t, a in ARENA_AT if a == arena), None)
# Gold to reach a level (today's 1-15 levels; the same for every rarity once it is at that level). Approximate, from
# the game's upgrade table; copies are needed too and are not counted.
GOLD_TO = {2: 5, 3: 20, 4: 50, 5: 150, 6: 400, 7: 1000, 8: 2000, 9: 4000, 10: 8000, 11: 15000, 12: 35000, 13: 75000, 14: 100000, 15: 100000}
STARTER = ["Knight", "Archers", "Giant", "Minions", "Musketeer", "Mini P.E.K.K.A", "Fireball", "Arrows"]

def card(n): return DB.get(norm(n))
def is_wc(n): c = card(n); return bool(c and c["type"] == "Troop" and c.get("buildingsOnly"))
def is_spell(n): c = card(n); return bool(c and c["type"] == "Spell")
def is_big_spell(n): c = card(n); return bool(is_spell(n) and c["elixir"] >= 4 and c.get("damage") and norm(n) != "goblinbarrel")
def is_small_spell(n): c = card(n); return bool(is_spell(n) and c["elixir"] <= 3 and c.get("damage"))
def is_air(n): c = card(n); return bool(c and c["type"] == "Troop" and c.get("hitsAir") and not c.get("buildingsOnly"))
def is_building(n): c = card(n); return bool(c and c["type"] == "Building")
def is_tank_killer(n):
    c = card(n); return bool(c and c["type"] == "Troop" and not c.get("buildingsOnly") and (c.get("count") or 1) == 1
                             and (c.get("dps") or 0) >= 150 and not c.get("air"))
def avg(deck): return sum(card(c)["elixir"] for c in deck) / len(deck)

def checks(deck):
    """the Dec 20 deck requirements, each true/false"""
    return {"win_condition": any(map(is_wc, deck)), "building_or_pull": any(map(is_building, deck)),
            "small_spell": any(map(is_small_spell, deck)), "big_spell": any(map(is_big_spell, deck)),
            "air_x2": sum(map(is_air, deck)) >= 2, "tank_killer": any(map(is_tank_killer, deck)),
            "avg_3.3_3.8": 3.3 <= avg(deck) <= 3.8}

def legal(deck, pool_has):
    """hard limits: a win condition and a spell when owned, 2+ air hitters, 1-2 spells, 1 building at most, avg 3.0-4.1"""
    if pool_has["wc"] and not any(map(is_wc, deck)): return False
    if sum(map(is_wc, deck)) > 2: return False
    sp = sum(map(is_spell, deck))
    if pool_has["spell"] and sp == 0 or sp > 2: return False
    if sum(map(is_building, deck)) > 1: return False
    if sum(map(is_air, deck)) < min(2, pool_has["air"]): return False
    return 3.0 <= avg(deck) <= 4.1

# ---------------------------------------------------------------- the account
def profile(account, path=None):
    p = path or os.path.join(H, "data", "collections", f"{account}.json")
    prof = json.load(open(p)) if os.path.exists(p) else {}
    cards, source, assumed = prof.get("cards"), p, False
    api = prof.get("source") == "api" and isinstance(cards, dict) and len(cards) >= 8
    if api:   # Supercell's official API (tools/cr-api.py): the whole collection at game levels, evolutions, trophies
        source = "Supercell API" + (f" (fetched {prof['fetched']})" if prof.get("fetched") else "")
    if not cards and prof.get("cardsFrom"):
        cards = json.load(open(os.path.join(H, prof["cardsFrom"]))); source = prof["cardsFrom"]
    if not cards:
        cards = {n: FIRST[card(n)["rarity"]] for n in STARTER}; source = "assumed: the 8 Training Camp cards at level 1"; assumed = True
    cards = {card(n)["name"]: lv for n, lv in cards.items() if card(n)}
    trophies = prof.get("trophies")
    if not (api and trophies is not None):   # the API's trophies are live; else the latest logged match wins
        for l in open(os.path.join(H, "matches", "results.jsonl")):
            if not l.strip(): continue
            r = json.loads(l)
            if r.get("account") == account and r.get("trophiesAfter"): trophies = r["trophiesAfter"]
    evos = {card(n)["name"]: v for n, v in (prof.get("evolutions") or {}).items() if card(n) and v} if api else {}
    # the API's King level is the experience level (account-c 58, account-b 22, Dec 20 2026): the King Tower stops at 15 and
    # sits about at the account's best card level (account-b: King 22, best card L11)
    # "towerLevel" (the API's kingTowerLevel, written by tools/cr-api.py) when there is one
    king = int(prof.get("towerLevel") or prof.get("king") or 1)
    if api and not prof.get("towerLevel"): king = min(king, max(cards.values()))
    return {"account": account, "king": max(1, min(15, king)), "trophies": trophies if trophies is not None else 0,
            "cards": cards, "source": source, "assumed": assumed, "api": api, "evolutions": evos}

def api_battles(account=None, path=None):
    """the opponents' decks from Supercell's battle log (data/api/<account>-battles.jsonl, tools/cr-api.py), as match
    rows like matches/results.jsonl: {"account", "trophiesBefore" (theirs), "enemyCards": {name: 9}} (the whole deck
    is known, so every card counts as seen); account None = every account in data/api"""
    d = os.path.join(H, "data", "api")
    files = [path] if path else [os.path.join(d, f) for f in sorted(os.listdir(d)) if f.endswith("-battles.jsonl")
                                 and (account is None or f == f"{account}-battles.jsonl")] if os.path.isdir(d) else []
    out = []
    for f in files:
        if not os.path.exists(f): continue
        acct = os.path.basename(f)[:-len("-battles.jsonl")]
        for l in open(f):
            if not l.strip(): continue
            b = json.loads(l)
            if b.get("result") in ("win", "loss", "draw") and b.get("oppDeck") and b.get("oppTrophies") is not None:
                out.append({"account": acct, "result": b["result"], "trophiesBefore": b["oppTrophies"],
                            "enemyCards": {c: 9 for c in b["oppDeck"]}, "api": True})
    return out

# Evolutions owned (Supercell API) as a deck bonus, by data/strategy/evolutions.json's tier: an evolved card in the deck is
# worth more than its plain card. Slots: 1 from Arena 3, 2 from Arena 10 (the Wild slot); the best evolved deck cards fill them.
EVO_TIER = {"S": 0.8, "A": 0.6, "B": 0.4, "C": 0.2, "D": 0.1}
def evo_tiers():
    p = os.path.join(H, "data", "strategy", "evolutions.json")
    if not os.path.exists(p): return {}
    return {norm(e["card"]): EVO_TIER.get(e.get("tier"), 0.2) for e in json.load(open(p)).get("evolutions", [])}
def evo_bonus(deck, evos, arena, tiers=None):
    slots = 0 if arena < 3 else 1 if arena < 10 else 2
    tiers = evo_tiers() if tiers is None else tiers
    vals = sorted((tiers.get(norm(c), 0.2) for c in deck if c in evos), reverse=True)
    return round(sum(vals[:slots]), 2)

def opponent_mix(account, trophies, band=400, min_matches=10):
    rs = [json.loads(l) for l in open(os.path.join(H, "matches", "results.jsonl")) if l.strip()]
    rs = [r for r in rs if r.get("result") in ("win", "loss", "draw") and r.get("enemyCards")] + api_battles()
    near = lambda r: r.get("trophiesBefore") is not None and abs(r["trophiesBefore"] - trophies) <= band
    pick, note = [r for r in rs if r.get("account") == account and near(r)], f"{account}'s matches within {band} trophies of {trophies}"
    if len(pick) < min_matches: pick, note = [r for r in rs if near(r)], f"all accounts' matches within {band} trophies of {trophies}"
    if len(pick) < min_matches:
        lo = min((r["trophiesBefore"] for r in rs if r.get("trophiesBefore") is not None), default=0)
        pick = [r for r in rs if r.get("trophiesBefore") is not None and r["trophiesBefore"] <= lo + 2 * band]
        note = f"no logged matches near {trophies} trophies: the lowest band we have ({lo}-{lo + 2 * band})"
    c = collections.Counter()
    for r in pick:
        for k, v in r["enemyCards"].items():
            if v >= 5 and card(k): c[card(k)["name"]] += 1
    napi = sum(1 for r in pick if r.get("api"))
    if napi: note += f" ({napi} of them from Supercell's battle log)"
    return {k: v / max(1, len(pick)) for k, v in c.items()}, len(pick), note

# ---------------------------------------------------------------- search
TIE = 0.5    # decks this close to the top score are a tie for the model: the same deck's total moved 32.5-33.1 between
             # the Dec 20 runs as the mix shifted with the trophies
LOW_GAP = 4  # a troop this many levels under the enemy level dies to anything (Bomber L1 vs L6: 15 closed-loop replays, 22
             # tower hits unanswered vs 14 with L4 Archers in its place): -0.5 each

def tiebreak(ranked, levels, enemy_level):
    """among the decks within TIE of the best: fewest cards 3+ levels under their level (the research's weak links, e.g.
    our L3 Knight vs L6), then the lowest average elixir (the win condition comes back sooner)"""
    top = ranked[0][0]
    near = [r for r in ranked if r[0] >= top - TIE]
    under = lambda d: sum(1 for c in d if enemy_level - levels.get(c, 1) >= 3 and card(c)["type"] == "Troop")
    near.sort(key=lambda r: (under(r[1]), avg(r[1]), -r[0]))
    return near + [r for r in ranked if r not in near]

PRUNE = 20   # a whole API collection (account-c: 121 cards) took over 4 minutes: search the 20 best-levelled cards + each role's best 2
def prune(pool, lv, n=PRUNE):
    if len(pool) <= n: return sorted(pool)
    key = lambda c: (-lv.get(c, 0), card(c)["elixir"], c)
    keep = sorted(pool, key=key)[:n]
    for f in (is_wc, is_small_spell, is_big_spell, is_air, is_building, is_tank_killer):
        keep += [c for c in sorted(pool, key=key) if f(c) and c not in keep][:2]
    return sorted(keep)

def search(pool, levels, mix, cm, ds, counters, enemy_level, tower, must=None, seed=7, quick=False, evos=None, arena=1):
    """best legal 8 of pool (every combo when there are few, else hill-climbing swaps from several starts)"""
    mu = cm.matchups(pool, levels, enemy_level, tower)
    has = {"wc": any(map(is_wc, pool)), "spell": any(map(is_spell, pool)), "air": sum(map(is_air, pool))}
    memo, tiers = {}, evo_tiers() if evos else {}
    def sc(d):
        k = tuple(sorted(d))
        if k not in memo:
            low = sum(1 for c in k if card(c)["type"] == "Troop" and enemy_level - levels.get(c, 1) >= LOW_GAP)
            memo[k] = ds.score(list(k), cm, levels, mix, enemy_level, tower, counters, DB, mu=mu)["total"] - 0.5 * low \
                + (evo_bonus(k, evos, arena, tiers) if evos else 0) if legal(d, has) else -1e9
        return memo[k]
    if len(pool) <= 8: return sorted(pool), mu, [(sc(pool), sorted(pool))]
    combos = math.comb(len(pool), 8)
    if combos <= (800 if quick else 6000):
        ranked = sorted(((sc(d), sorted(d)) for d in itertools.combinations(pool, 8) if not must or must <= set(d)), reverse=True)
    else:
        rnd = random.Random(seed); best = []
        for start in range(6 if quick else 16):
            d = set(must or []); rest = [c for c in pool if c not in d]; rnd.shuffle(rest)
            for c in rest:
                if len(d) == 8: break
                d.add(c)
            improved = True
            while improved:
                improved = False
                for out in sorted(d - set(must or [])):
                    for inn in pool:
                        if inn in d: continue
                        e = (d - {out}) | {inn}
                        if sc(e) > sc(d) + 1e-9: d = e; improved = True; break
                    if improved: break
            best.append((sc(d), sorted(d)))
        ranked = sorted(set((s, tuple(d)) for s, d in best), reverse=True)
        ranked = [(s, list(d)) for s, d in ranked]
    ranked = tiebreak(ranked, levels, enemy_level)
    return ranked[0][1], mu, ranked[:5]

def why(deck, levels, ds, cm, mix, enemy_level, tower, counters, mu):
    r = ds.score(deck, cm, levels, mix, enemy_level, tower, counters, DB, detail=True, mu=mu)
    lines = []
    for e, w, ans, s, n, listed in r["per_enemy"][:6]:
        lines.append(f"{e} (in {round(100 * w)}% of matches): best answer {ans}" + (f", the counter table also lists {', '.join(listed)}" if listed else ""))
    return r, lines

def gain_per_gold(deck, levels, mix, cm, ds, counters, enemy_level, tower, base):
    out = []
    for c in deck:
        lv = levels[c]
        if lv >= 15: continue
        up = dict(levels, **{c: lv + 1})
        s = ds.score(deck, cm, up, mix, enemy_level, tower, counters, DB)["total"]
        g = GOLD_TO.get(lv + 1, 100000)
        out.append({"card": c, "from": lv, "to": lv + 1, "gold": g, "gain": round(s - base, 3), "gain_per_1000_gold": round(1000 * (s - base) / g, 3)})
    return sorted(out, key=lambda x: (-x["gain_per_1000_gold"], -x["gain"]))

def role(c):
    return "win condition" if is_wc(c) else "big spell" if is_big_spell(c) else "small spell" if is_spell(c) else \
        "building" if is_building(c) else "tank killer" if is_tank_killer(c) else "air" if is_air(c) else "ground"

def build(account, quick=False):
    cm, ds, dl = mod("cm", "card-mechanics.py"), mod("ds", "deck-score.py"), mod("dl", "deck-link.py")
    counters = json.load(open(os.path.join(H, "data", "counters.json")))
    p = profile(account)
    # levels above the mechanics tables' top (Elite L16, account-c's Mega Knight and Guards) count as 15
    king, levels = p["king"], {c: min(15, lv) for c, lv in p["cards"].items()}
    enemy_level = int(opt("--enemy-level", min(15, king + 2)))     # their King ~2 above ours (295 logged matches, Dec 20)
    mix, n, mix_note = opponent_mix(account, p["trophies"])
    arena = arena_of(p["trophies"])
    owned = sorted(c for c in levels if not event(c) and norm(c) not in BOT_SKIP)
    evos = p["evolutions"]
    now, mu_now, top = search(prune(owned, levels), levels, mix, cm, ds, counters, enemy_level, king, quick=quick, evos=evos, arena=arena)
    r_now, why_now = why(now, levels, ds, cm, mix, enemy_level, king, counters, mu_now)
    # grow into: cards unlocked up to 2 arenas past the higher of today's arena and the newest owned card, at the levels
    # to aim for (King level + 1, or the rarity's first level); keep today's win condition when it is still strong
    reach = max(arena, max((card(c)["arena"] for c in owned), default=0)) + 2
    aim = {c["name"]: min(15, max(FIRST[c["rarity"]], king + 1)) for c in DB.values()}
    pool = sorted(set(owned) | {c["name"] for c in DB.values() if c["arena"] <= reach and not event(c["name"])
                                and norm(c["name"]) not in BOT_SKIP and c["rarity"] in ("Common", "Rare", "Epic")})
    aim_lv = {c: max(levels.get(c, 0), aim[c]) for c in pool}
    wc_now = [c for c in now if is_wc(c)]
    tower_t = min(15, king + 1)    # the King Tower's top level
    target, mu_t, top_t = search(sorted(set(prune(pool, {c: 100 * levels.get(c, 0) + aim_lv[c] for c in pool})) | set(wc_now[:1])), aim_lv, mix, cm, ds, counters, enemy_level, tower_t, must=set(wc_now[:1]), quick=True,
                                 evos=evos, arena=arena_of(trophies_for(min(15, arena + 2))))
    r_t = ds.score(target, cm, aim_lv, mix, enemy_level, tower_t, counters, DB, mu=mu_t)
    # the path: each card of the target that is not in today's deck replaces the card of today's deck with its role
    steps, freed = [], [c for c in now if c not in target]
    for c in sorted((c for c in target if c not in now), key=lambda c: card(c)["arena"]):
        rep = next((f for f in freed if role(f) == role(c)), freed[0] if freed else None)
        if rep: freed.remove(rep)
        if c in levels:
            when = f"owned (L{levels[c]}): swap in once it is L{aim[c]}" if levels[c] < aim[c] else "owned: swap in now"
        else:
            a = card(c)["arena"]; t = trophies_for(a)
            when = f"unlocks in arena {a}" + (f" (~{t} trophies)" if t is not None else "") + f"; play it once it reaches L{aim[c]}"
        steps.append({"add": c, "replaces": rep, "role": role(c), "when": when})
    ups = gain_per_gold(now, levels, mix, cm, ds, counters, enemy_level, king, r_now["total"])
    keep = set(now) | set(target)
    lowest = sorted((c for c in keep if c in levels and card(c)["rarity"] in ("Common", "Rare")), key=lambda c: levels[c] - aim[c])
    request = [{"card": c, "level": levels[c], "aim": aim[c]} for c in lowest if levels[c] < aim[c]][:4] or \
              [{"card": c, "level": levels[c], "aim": aim[c]} for c in lowest[:2]]
    donate = [c for c in owned if c not in keep and card(c)["rarity"] in ("Common", "Rare")]
    link_now, app_now = dl.link(now)
    link_t, app_t = dl.link(target)
    out = {
        "account": account, "made": datetime.date.today().isoformat(), "king": king, "trophies": p["trophies"], "arena": arena,
        "cards_source": p["source"], "assumed_collection": p["assumed"], "from_api": p["api"], "owned": levels,
        "evolutions": evos,
        "opponents": {"matches": n, "from": mix_note, "enemy_level": enemy_level,
                      "mix": {k: round(v, 2) for k, v in sorted(mix.items(), key=lambda x: -x[1])[:16]}},
        "best_now": {"deck": now, "levels": {c: levels[c] for c in now}, "avg_elixir": round(avg(now), 2), "score": r_now["total"],
                     "evo_bonus": evo_bonus(now, evos, arena), "evolved": [c for c in now if c in evos],
                     "checks": checks(now), "giant_answer_in_hand_pct": r_now["giant_answer_in_hand_pct"],
                     "killed_by_their_spells": r_now["killed_by_their_spells"], "why": why_now, "link": link_now, "app": app_now,
                     "runners_up": [{"deck": d, "score": s} for s, d in top[1:4]]},
        "grow_into": {"deck": target, "aim_levels": {c: aim_lv[c] for c in target}, "avg_elixir": round(avg(target), 2),
                      "score_at_aim_levels": r_t["total"], "checks": checks(target), "steps": steps, "link": link_t, "app": app_t,
                      "pool": f"owned + Common/Rare/Epic cards unlocked by arena {reach}"},
        "upgrade_first": ups[:8],
        "levels_to_aim_for": {f"King {k}": {c: max(FIRST[card(c)["rarity"]], k) for c in now} for k in (king, king + 1, king + 2) if k <= 15},
        "request": request, "donate": donate,
        "notes": ["Scores: tools/deck-score.py (mechanics duels and spell kills at the real levels vs the opponent mix, a Giant answer "
                  "in a 4-card hand, average elixir, cards their common spells kill). Spawner buildings (Goblin Cage's Brawler, "
                  "Tombstone's skeletons) are not in the duel sim: their worth comes through the Giant-answer term.",
                  "Gold per level is approximate (today's 1-15 table); copies are needed too."],
    }
    # >>> auto-deck (Dec 20 2026): the deck in use, scored the same way, so the bot only switches on a clear gain
    out["current"] = current_score(account, levels, mix, cm, ds, counters, enemy_level, king, opt("--current", None))
    if out["current"].get("score") is not None: out["current"]["evo_bonus"] = evo_bonus(out["current"]["deck"], evos, arena)
    # <<< auto-deck
    up1 = ups[0]["card"] if ups else "-"
    steps_txt = "; ".join(f"{s['add']} for {s['replaces']} ({s['when']})" for s in steps[:4]) or "none: today's deck is already the target"
    out["summary"] = (f"{account}: King {king}, {p['trophies']} trophies{' (cards from Supercell API)' if p['api'] else ''}{' (collection assumed: read its Collection screen)' if p['assumed'] else ''}. "
                      f"Play now: {', '.join(now)} (avg {avg(now):.1f}). Grow into: {', '.join(target)}. Next: {steps_txt}. "
                      f"Gold first on {up1}" + (f"; request {', '.join(x['card'] for x in request[:2])}" if request else "") + ".")
    return out

# >>> auto-deck (Dec 20 2026)
def current_score(account, levels, mix, cm, ds, counters, enemy_level, tower, given=None):
    """the deck in use (--current "A;B;..." or data/decks/<account>.json) at today's levels, scored like best_now;
    score None when it isn't 8 owned cards (a card not on file can't be scored)"""
    deck = [c.strip() for c in given.split(";") if c.strip()] if given else None
    if deck is None:
        p = os.path.join(H, "data", "decks", f"{account}.json")
        deck = json.load(open(p)) if os.path.exists(p) else []
    names = [card(c)["name"] if card(c) else c for c in deck]
    if len(names) != 8 or len(set(map(norm, names))) != 8 or any(n not in levels for n in names):
        return {"deck": deck, "score": None, "note": "not 8 owned cards: not scored"}
    mu = cm.matchups(names, levels, enemy_level, tower)
    return {"deck": deck, "score": ds.score(names, cm, levels, mix, enemy_level, tower, counters, DB, mu=mu)["total"]}
# <<< auto-deck

def selftest():
    ok = True
    def chk(name, got, want):
        nonlocal ok; good = got == want; ok &= good; print(("ok  " if good else "FAIL"), name, got)
    chk("arena at 1131 trophies", arena_of(1131), 4)
    chk("arena at 0", arena_of(0), 1)
    chk("gold rises", all(GOLD_TO[i] <= GOLD_TO[i + 1] for i in range(2, 15)), True)
    d = ["Giant", "Mini P.E.K.K.A", "Musketeer", "Goblin Cage", "Fireball", "Arrows", "Minions", "Spear Goblins"]
    chk("Dec 20 deck passes every check", all(checks(d).values()), True)
    chk("legal", legal(d, {"wc": True, "spell": True, "air": 3}), True)
    chk("3 spells illegal", legal(["Giant", "Arrows", "Fireball", "Zap", "Musketeer", "Minions", "Knight", "Archers"], {"wc": True, "spell": True, "air": 3}), False)
    chk("starter fallback", profile("no-such-account-xyz")["assumed"], True)
    chk("starter is 8 cards", len(profile("no-such-account-xyz")["cards"]), 8)
    # the API path (tools/cr-api.py's profile + battle log): cards trusted, evolutions kept, opponent decks become match rows
    import tempfile
    tmp = tempfile.mkdtemp()
    cp = os.path.join(tmp, "x.json")
    json.dump({"source": "api", "king": 5, "trophies": 1500, "fetched": "2026-12-20T23:00:00Z", "evolutions": {"Knight": 1, "Nope": 1},
               "cards": dict({n: 5 for n in STARTER}, **{"Valkyrie": 4})}, open(cp, "w"))
    pr = profile("no-such-account-xyz", path=cp)
    chk("API profile trusted", (pr["api"], pr["assumed"], pr["trophies"], len(pr["cards"]), pr["source"].startswith("Supercell API")), (True, False, 1500, 9, True))
    chk("API evolutions (unknown cards dropped)", pr["evolutions"], {"Knight": 1})
    json.dump({"source": "api", "king": 58, "trophies": 10241, "cards": {n: 14 for n in STARTER}}, open(cp, "w"))
    chk("API King 58 (experience), no towerLevel -> 14 (best card)", profile("no-such-account-xyz", path=cp)["king"], 14)
    json.dump({"source": "api", "king": 22, "towerLevel": 10, "cards": {n: 11 for n in STARTER}}, open(cp, "w"))
    chk("API towerLevel wins over the King's XP level", profile("no-such-account-xyz", path=cp)["king"], 10)
    big = sorted(c["name"] for c in DB.values() if not event(c["name"]))[:60]
    pr2 = prune(big, {c: i % 16 for i, c in enumerate(big)})
    chk("a big collection is cut to the best-levelled cards + each role's best", (len(pr2) <= PRUNE + 12, any(map(is_wc, pr2)), any(map(is_spell, pr2))), (True, True, True))
    bp = os.path.join(tmp, "x-battles.jsonl")
    open(bp, "w").write(json.dumps({"result": "loss", "oppDeck": ["Hog Rider", "Valkyrie"], "oppTrophies": 1490}) + "\n"
                        + json.dumps({"result": "win", "oppDeck": [], "oppTrophies": 1490}) + "\n")
    rows = api_battles(path=bp)
    chk("API battles -> match rows", [(r["account"], r["trophiesBefore"], sorted(r["enemyCards"])) for r in rows], [("x", 1490, ["Hog Rider", "Valkyrie"])])
    chk("evo bonus: none before Arena 3, best tier in 1 slot, 2 slots from Arena 10",
        [evo_bonus(["Knight", "Giant"], {"Knight": 1, "Giant": 1}, a, {"knight": 0.8, "giant": 0.2}) for a in (2, 5, 10)], [0, 0.8, 1.0])
    print("PASS" if ok else "FAIL"); return ok

if __name__ == "__main__":
    if "--selftest" in sys.argv: sys.exit(0 if selftest() else 1)
    acct = opt("--account", "account-a")
    res = build(acct, quick="--quick" in sys.argv)
    if "--write" in sys.argv:
        path = os.path.join(H, "data", "decks", f"suggested-{acct}.json")
        json.dump(res, open(path, "w"), indent=1, ensure_ascii=False); print("wrote", path)
    print(json.dumps({k: res[k] for k in ("best_now", "grow_into", "upgrade_first", "request", "donate", "opponents")}, indent=1)[:6000])
    print("\n" + res["summary"])
