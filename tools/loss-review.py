#!/usr/bin/env python3
"""loss-review.py — learn from every lost match: when did my towers lose big chunks, what hit them, what did my bot do.

Isidro, Dec 19 2026: "learn from losses". The bot should get better after every lost match without anyone watching.

For every LOST match in both log sets:
  matches/<stamp>.jsonl + matches/results.jsonl      (iPhone 12 / Mac bot; result from results.jsonl)
  matches/iphone/<start>/reads.jsonl + summary.json  (phone bot; drops.jsonl for enemy cards seen landing)
it finds each TOWER MOMENT: one of my towers lost >= 20% of its HP within ~10 s, or fell. Tower HP numbers are noisy
(one-frame misreads like 1750 -> 750 -> 1750), so a lower number only counts once the next reads agree with it.
For each moment it looks at the enemy cards near that tower (named badges on my half of that lane + their spells landing)
and the 10 s before the damage, and tags what my bot did with its elixir:
  sat-at-10         elixir full (10) for 1+ s: wasted elixir while the push came
  spent-on-attack   played on their half / a push rule in those 10 s
  played-avoid      played a card data/counters.json says to keep away from that enemy
  defender-waited   a counter from the table was in hand, affordable, and the bot waited 2+ s
  slow-defense      enemies were across the river in that lane, 4+ elixir, and the bot waited 3+ s
  wrong-lane        it defended, but only in the other lane
  defended-anyway   it played defenders there and still lost the chunk (which card, against what)
  no-elixir         2 elixir or less for most of the 10 s
  no-defender       none of the table's counters for that enemy was in hand
It ranks the patterns (count of tower moments, then HP lost) into outbox/loss-review-<date>.md and writes counter
suggestions for patterns seen in 3+ lost tower moments to data/counters/learned-losses.json, in the checked-*.json
format. That file is a SUGGESTION: Counters (Sources/CREye/Counters.swift) reads only data/counters.json, and
tools/merge-counters.py merges only data/counters/checked-*.json, so nothing changes in play until someone copies the
entries into a checked file and re-runs the merge.

Read-only on the match logs (keep every match log). Run:
  python3 tools/loss-review.py [--home ~/Desktop/cr-eye] [--top 10] [--min 3] [--date YYYY-MM-DD] [--print]
  cr-eye loss-review [same flags]
"""
import argparse, collections, datetime, glob, json, os, re

RIVER_Y, MID_X = 640, 482                 # 964 x 1448 reference frame (Layout.swift), shared by both bots
WINDOW = 10.0                             # seconds before the damage that are looked at
CHUNK = 0.20                              # a "big chunk": 20% of the tower's full HP within one moment
DEFEND_PREFIX = ("defend", "kite", "distraction", "guard")
norm = lambda s: re.sub(r"[^0-9a-z]", "", (s or "").lower())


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


# ---------- loading the lost matches ----------

def mac_losses(home):
    res = {}
    for r in load_jsonl(f"{home}/matches/results.jsonl"):
        if r.get("log"):
            res[r["log"]] = r                    # the last line for a log wins
    out = []
    for log, r in sorted(res.items()):
        if r.get("result") != "loss":
            continue
        rows = load_jsonl(f"{home}/matches/{log}.jsonl")
        frames = []
        for x in rows:
            s = x.get("state")
            if not s or not s.get("battle"):
                continue
            drops = (x.get("enemy") or {}).get("drops") or []
            frames.append({"t": s.get("t", 0.0), "s": s, "g": x.get("suggestion") or {},
                           "drops": [(d.get("card"), d.get("t", s.get("t", 0.0))) for d in drops]})
        # Hands writes "[hands: played]" / "[hands: skipped: why]" into the reason (main.swift): only those were real plays
        marked = any("[hands:" in (f["g"].get("reason") or "") for f in frames)
        for f in frames:
            why = f["g"].get("reason") or ""
            f["played"] = marked and "[hands: played]" in why
            k = why.find("[hands: skipped: ")
            f["skipped"] = re.sub(r"\s*\(.*", "", why[k + 17:].split("]")[0]) if k >= 0 else None
        out.append({"id": log, "bot": "mac", "frames": frames, "result": r, "handsOff": not marked})
    return out


def phone_losses(home):
    out, skipped = [], []
    for d in sorted(glob.glob(f"{home}/matches/iphone/*/")):
        name = os.path.basename(d.rstrip("/"))
        try:
            summ = json.load(open(d + "summary.json"))
        except (OSError, ValueError):
            continue
        if summ.get("result") != "loss":
            continue
        rows = load_jsonl(d + "reads.jsonl")
        if not rows:
            skipped.append(f"iphone/{name} (no reads.jsonl saved, only plays.txt)")
            continue
        drops = [(x.get("card"), x.get("at")) for x in load_jsonl(d + "drops.jsonl")]
        frames = []
        for x in rows:
            s = x.get("state")
            if not s or not s.get("battle"):
                continue
            frames.append({"t": x.get("at", s.get("t", 0.0)), "s": s, "g": x.get("suggestion") or {}, "drops": [],
                           "played": bool(x.get("played")), "skipped": None})
        if frames:
            frames[0]["drops"] = [(c, t) for c, t in drops if t is not None]
        out.append({"id": f"iphone/{name}", "bot": "phone", "frames": frames, "result": summ,
                    "handsOff": not any(f["played"] for f in frames)})
    return out, skipped


# ---------- tower HP → moments ----------

def tower_events(frames, key, results=None):
    """Confirmed HP drops [(t, lost, hp_after, timer)] and whether/when the tower fell."""
    reads = [(f["t"], f["s"][key], f["s"].get("timer")) for f in frames if isinstance(f["s"].get(key), (int, float))]
    if len(reads) < 3:
        return [], None, None
    if key == "myKing":
        full = reads[0][1]
    else:
        first = collections.Counter(v for _, v, _ in reads[:12])
        full = first.most_common(1)[0][0]
    level, events = full, []
    for i, (t, v, timer) in enumerate(reads):
        if v >= level or v > full * 1.05:
            continue
        nxt = [w for tt, w, _ in reads[i + 1:i + 4] if tt - t <= 8]
        if len(nxt) >= 2:
            ok = sum(1 for w in nxt if w <= v * 1.08) >= 2
        else:                                     # the last reads of a tower that then fell: accept what is there
            ok = all(w <= v * 1.08 for w in nxt)
        if ok:
            events.append((t, level - v, v, timer))
            level = v
    end_t = frames[-1]["t"] if frames else 0
    last_t = reads[-1][0]
    fell = None
    lost_res = (results or {}).get(key + "Lost") if key != "myKing" else None
    if end_t - last_t >= 6 and (level <= 0.4 * full or (lost_res and lost_res >= 0.9 * full)):
        fell = (last_t, reads[-1][2], level)   # level: the HP it still had at its last confirmed read
    return events, full, fell


def moments(match):
    frames = match["frames"]
    out = []
    for key, lane in (("myLeft", "left"), ("myRight", "right"), ("myKing", "king")):
        events, full, fell = tower_events(frames, key, match.get("result"))
        if not full:
            continue
        clusters = []
        for e in events:
            if clusters and e[0] - clusters[-1][-1][0] <= WINDOW:
                clusters[-1].append(e)
            else:
                clusters.append([e])
        for c in clusters:
            fell_here = fell is not None and c[0][0] - 1 <= fell[0] <= c[-1][0] + WINDOW
            lost = sum(e[1] for e in c) + (fell[2] if fell_here else 0)   # a fall loses what was left too
            if lost >= CHUNK * full or fell_here:
                out.append({"lane": lane, "tower": key, "start": c[0][0], "end": max(c[-1][0], fell[0] if fell_here else 0),
                            "timer": c[0][3], "lost": lost, "full": full, "fell": fell_here, "after": c[-1][2]})
        if fell and not any(m["tower"] == key and m["fell"] for m in out):
            out.append({"lane": lane, "tower": key, "start": fell[0], "end": fell[0], "timer": fell[1], "lost": fell[2],
                        "full": full, "fell": True, "after": 0})
    return sorted(out, key=lambda m: m["start"])


# ---------- what was near, and what my bot did ----------

def in_lane(x, lane):
    return lane == "king" or (x < MID_X) == (lane == "left")


def review(match, m, counters, db):
    frames = match["frames"]
    t0, t1 = m["start"] - WINDOW, m["end"]
    win = [f for f in frames if t0 <= f["t"] <= t1]
    before = [f for f in frames if t0 <= f["t"] <= m["start"]]
    # enemy cards near that tower: named badges on my half (or at the bridge) of that lane, seen in 2+ frames
    named, unnamed_frames, crossing = collections.Counter(), 0, []
    for f in win:
        s = f["s"]
        kinds = s.get("enemyKinds") or []
        near = False
        for i, b in enumerate(s.get("enemies") or []):
            if b.get("y", 0) >= RIVER_Y - 40 and in_lane(b.get("x", 0), m["lane"]):
                near = True
                k = kinds[i] if i < len(kinds) else None
                if k:
                    named[k] += 1
                else:
                    unnamed_frames += 1
        crossing.append((f["t"], near))
    enemies = [k for k, n in named.most_common() if n >= 2]
    # their spells landing in the window (drops: Mac logs per frame, phone drops.jsonl)
    spells, seen = [], set()
    for f in frames:
        for c, t in f["drops"]:
            if c and t is not None and t0 <= t <= t1 + 1 and (c, round(t, 1)) not in seen:
                seen.add((c, round(t, 1)))
                if (db.get(norm(c)) or {}).get("type") == "Spell":
                    spells.append(c)
    enemy_cards = enemies + [s for s in dict.fromkeys(spells) if s not in enemies]

    # my plays in the 10 s before (and during): only cards Hands really played (a suggestion alone is not a play)
    plays, skips = [], collections.Counter()
    for f in win:
        g = f["g"]
        if f.get("skipped") and f["t"] <= m["start"]:
            skips[f["skipped"]] += 1
        if g.get("action") != "play" or not f.get("played") or not g.get("card"):
            continue
        rule = g.get("rule") or ""
        y = g.get("y", 9999)
        side = "defend" if rule.startswith(DEFEND_PREFIX) or (y >= RIVER_Y and not rule.startswith(("no-cap", "counter-push", "pocket", "punish", "comeback", "air-behind", "barrel", "hut-kill"))) else "attack"
        plays.append({"card": g["card"], "t": f["t"], "rule": rule, "side": side, "x": g.get("x", MID_X),
                      "cost": (db.get(norm(g["card"])) or {}).get("elixir", 0)})
    pre_plays = [p for p in plays if p["t"] <= m["start"]]

    tags = []
    # elixir while the push came
    def elix(f):
        s = f["s"]
        return s.get("elixirFrac", s.get("elixir"))
    dts = [(b["t"] - a["t"], elix(a)) for a, b in zip(before, before[1:]) if b["t"] - a["t"] < 3]
    at10 = sum(dt for dt, e in dts if e is not None and e >= 9.95)
    low = sum(dt for dt, e in dts if e is not None and e <= 2.5)
    total = sum(dt for dt, _ in dts) or 1
    if at10 >= 1.0:
        tags.append(("sat-at-10", f"{at10:.0f} s at full elixir", None))
    if low / total >= 0.6:
        tags.append(("no-elixir", "2 elixir or less most of the 10 s", None))
    atk = [p for p in pre_plays if p["side"] == "attack"]
    if atk:
        tags.append(("spent-on-attack", "+".join(p["card"] for p in atk) + f" ({sum(p['cost'] for p in atk)} elixir)", None))
    avoid = {}
    for e in enemy_cards:
        for a in (counters.get(norm(e)) or {}).get("avoid", []):
            avoid.setdefault(norm(a["card"]), (e, a.get("why", "")))
    for p in plays:
        if norm(p["card"]) in avoid:
            e, why = avoid[norm(p["card"])]
            tags.append(("played-avoid", f"{p['card']} vs {e}", (e, p["card"])))
    # a counter in hand, affordable, and the bot waited
    for e in enemies:
        cs = {norm(c["card"]): c["card"] for c in (counters.get(norm(e)) or {}).get("counters", [])}
        if not cs:
            continue
        waited, ever = collections.Counter(), set()
        for a, b in zip(before, before[1:]):
            dt = b["t"] - a["t"]
            hand = a["s"].get("hand") or []
            el = elix(a) or 0
            for h in hand:
                if norm(h) in cs:
                    ever.add(cs[norm(h)])
                    if not a.get("played") and (db.get(norm(h)) or {}).get("elixir", 99) <= el and dt < 3:
                        waited[cs[norm(h)]] += dt
        for card, w in waited.items():
            if w >= 2.0:
                tags.append(("defender-waited", f"{card} vs {e} ({w:.0f} s)", (e, card)))
        if not ever and any(f["s"].get("hand") for f in before):
            tags.append(("no-defender", f"no counter for {e} in hand", (e, None)))
    # enemies across the river in that lane, elixir to spare, no play
    slow = 0.0
    for a, b in zip(before, before[1:]):
        dt = b["t"] - a["t"]
        near = any(t == a["t"] and n for t, n in crossing)
        if near and dt < 3 and (elix(a) or 0) >= 4 and not a.get("played"):
            slow += dt
    if slow >= 3.0:
        tags.append(("slow-defense", f"waited {slow:.0f} s with 4+ elixir while they crossed", None))
    dfn = [p for p in pre_plays if p["side"] == "defend"]
    if m["lane"] != "king" and dfn and not any(in_lane(p["x"], m["lane"]) for p in dfn):
        tags.append(("wrong-lane", "defended only in the other lane: " + "+".join(p["card"] for p in dfn), None))
    here = [p for p in plays if p["side"] == "defend" and in_lane(p["x"], m["lane"])]
    if here and here[0]["t"] > m["start"]:
        tags.append(("defended-late", f"first defender {here[0]['card']} {here[0]['t'] - m['start']:.1f} s after the damage started",
                     (enemies[0] if enemies else "(unnamed)", here[0]["card"])))
    for p in [p for p in here if p["t"] <= m["start"]]:
        if norm(p["card"]) not in avoid:
            e = enemies[0] if enemies else "(unnamed)"     # the attacker named most near that tower
            tags.append(("defended-anyway", f"{p['card']} vs {e}", (e, p["card"])))
    if match.get("handsOff"):
        tags.append(("hands-off", "Hands played no card all match (suggestions only)", None))
    elif not plays:
        tags.append(("no-play", "no card played in the 10 s before", None))
    # the BRAIN said play but Hands refused (mostly "too soon": the gap Hands keeps between two plays)
    if sum(skips.values()) >= 3:
        why, n = skips.most_common(1)[0]
        tags.append(("hands-skipped", f"Hands skipped {sum(skips.values())} play reads ({why} x{n})", None))
    if not enemies:
        tags.append(("unnamed-attacker", "no enemy near that tower was named", None))
    return {"enemies": enemy_cards, "plays": plays, "tags": tags}


# ---------- learned counters (suggestions) ----------

def learned(moms, counters, db, minimum):
    by = collections.defaultdict(lambda: {"avoid": collections.Counter(), "waited": collections.Counter(),
                                          "failed": collections.Counter(), "nodef": 0, "n": 0})
    for mm in moms:
        for e in set(mm["r"]["enemies"]):
            by[e]["n"] += 1
        for tag, _, pair in mm["r"]["tags"]:
            if not pair:
                continue
            e, card = pair
            if tag == "played-avoid": by[e]["avoid"][card] += 1
            elif tag == "defender-waited": by[e]["waited"][card] += 1
            elif tag == "defended-anyway" and e != "(unnamed)": by[e]["failed"][card] += 1
            elif tag == "no-defender": by[e]["nodef"] += 1
    out = {}
    for e, d in sorted(by.items()):
        if e not in db and norm(e) not in db:
            continue
        table = counters.get(norm(e)) or {}
        tc = {norm(c["card"]): c for c in table.get("counters", [])}
        cs, av, notes = [], [], []
        for card, n in d["waited"].most_common():
            if n >= minimum and norm(card) in tc:
                c = dict(tc[norm(card)])
                c["why"] = f"Learned from losses: in hand and affordable in {n} lost tower moments vs {e}, and the bot waited. Play it sooner. ({c.get('why', '')})"
                cs.append(c)
        for card, n in (d["avoid"] + d["failed"]).most_common():
            if n < minimum:
                continue
            if norm(card) in tc:
                notes.append(f"{card} is a table counter but was played in {n} lost tower moments vs {e}: check its spot and timing.")
            else:
                av.append({"card": (db.get(norm(card)) or {}).get("name", card),
                           "why": f"Learned from losses: played against {e} in {n} lost tower moments and the tower still lost a big chunk."})
        if d["nodef"] >= minimum:
            notes.append(f"No table counter for {e} was in hand in {d['nodef']} lost tower moments: deck gap.")
        if cs or av or notes:
            out[(db.get(norm(e)) or {}).get("name", e)] = {
                "air": bool((db.get(norm(e)) or {}).get("air")), "counters": cs, "avoid": av,
                "notes": f"Learned from losses (tools/loss-review.py, {d['n']} lost tower moments with {e} near). " + " ".join(notes)}
    return out


# ---------- report ----------

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--home", default=os.environ.get("CR_EYE_HOME", os.path.expanduser("~/Desktop/cr-eye")))
    ap.add_argument("--top", type=int, default=10)
    ap.add_argument("--min", type=int, default=3, help="tower moments a pattern needs before it becomes a counter suggestion")
    ap.add_argument("--date", default=datetime.date.today().isoformat())
    ap.add_argument("--print", action="store_true", help="also print the report")
    a = ap.parse_args()
    home = os.path.expanduser(a.home)
    db = {norm(c["name"]): c for c in json.load(open(f"{home}/data/cards-db.json"))}
    try:
        counters = {norm(k): v for k, v in json.load(open(f"{home}/data/counters.json")).items()}
    except (OSError, ValueError):
        counters = {}
    phone, skipped = phone_losses(home)
    matches = mac_losses(home) + phone
    moms = []
    for mt in matches:
        for m in moments(mt):
            moms.append({"match": mt["id"], "bot": mt["bot"], "m": m, "r": review(mt, m, counters, db)})

    # patterns: a behaviour (tag), a behaviour with its card and enemy, and the enemy cards near → moments
    beh, spec, near = (collections.defaultdict(list) for _ in range(3))
    for mm in moms:
        for tag in {t for t, _, _ in mm["r"]["tags"]}:
            beh[(tag, "")].append(mm)
        for key in {(t, f"{p[1] or 'none'} vs {p[0]}") for t, _, p in mm["r"]["tags"] if p}:
            spec[key].append(mm)
        for e in set(mm["r"]["enemies"]):
            near[("enemy-near", e)].append(mm)
    hp = lambda ms: sum(x["m"]["lost"] for x in ms)
    rank = lambda d: sorted(d.items(), key=lambda kv: (-len(kv[1]), -sum(x["m"]["fell"] for x in kv[1]), -hp(kv[1])))
    ranked, specs, nears = rank(beh), rank(spec), rank(near)

    def ref(x):
        m = x["m"]
        return f"{x['match']} {m['timer'] or '%.0fs' % m['start']} {m['lane']}{' FELL' if m['fell'] else ''}"

    def label(tag, d):
        return {"enemy-near": f"Tower moments with **{d}** near",
                "sat-at-10": "Elixir sat at 10 in the 10 s before",
                "no-elixir": "Out of elixir (2 or less) while it came",
                "spent-on-attack": "Spent elixir on attack in the 10 s before",
                "played-avoid": f"Played a card the table says to avoid: {d}",
                "defender-waited": f"Had the counter in hand and waited: {d}",
                "no-defender": f"No counter in hand: {d.replace('none vs ', '')}",
                "slow-defense": "Waited 3+ s with 4+ elixir while they crossed",
                "wrong-lane": "Defended only in the other lane",
                "defended-anyway": f"Defended in time and still lost the chunk: {d}",
                "defended-late": f"First defender in that lane came only after the damage started: {d}",
                "no-play": "Played nothing in the 10 s before",
                "hands-off": "Hands played no card all match (the BRAIN only suggested)",
                "hands-skipped": "The BRAIN said play, Hands refused 3+ reads in the 10 s before (mostly 'too soon')",
                "unnamed-attacker": "Attacker never named (troop detector blind)"}.get(tag, f"{tag} {d}").rstrip(": ")

    nm = len(matches)
    L = [f"# Loss review {a.date}", "",
         f"Lost matches read: {nm} ({sum(1 for x in matches if x['bot'] == 'mac')} Mac/iPhone 12, {sum(1 for x in matches if x['bot'] == 'phone')} phone bot). "
         f"Tower moments (a tower lost 20%+ of its HP within ~10 s, or fell): **{len(moms)}**, "
         f"{sum(1 for x in moms if x['m']['fell'])} of them falls.", ""]
    if skipped:
        L += ["Lost matches with no reads to review: " + "; ".join(skipped), ""]
    L += ["Made by `tools/loss-review.py` (also `cr-eye loss-review`). Read-only on the match logs.", "",
          "## Top patterns that lose towers (what my bot did)", ""]

    def table(rows, title=None):
        out = ([title, ""] if title else []) + [
            "| # | Pattern | Moments | Falls | HP lost | Where (match, clock, tower) |", "|---|---|---|---|---|---|"]
        for i, ((tag, d), ms) in enumerate(rows[:a.top], 1):
            refs = "; ".join(ref(x) for x in ms[:6]) + (f"; +{len(ms) - 6} more" if len(ms) > 6 else "")
            out.append(f"| {i} | {label(tag, d)} | {len(ms)} | {sum(x['m']['fell'] for x in ms)} | {hp(ms):.0f} | {refs} |")
        return out
    L += table(ranked)
    L += [""] + table(specs, "## Specific patterns (my card vs their card)")
    L += [""] + table(nears, "## Enemy cards near my towers when they lost a chunk")
    L += ["", "## Every tower moment", ""]
    for x in moms:
        m, r = x["m"], x["r"]
        L.append(f"- **{ref(x)}**: lost {m['lost']:.0f} of {m['full']:.0f}{' and fell' if m['fell'] else ''}. "
                 f"Near: {', '.join(r['enemies']) or 'unnamed'}. "
                 f"My plays: {', '.join(p['card'] + ' (' + p['side'] + ', ' + p['rule'] + ')' for p in r['plays']) or 'none'}. "
                 f"Tags: {'; '.join(d for _, d, _ in r['tags']) or '-'}")
    lc = learned(moms, counters, db, a.min)
    L += ["", f"## Counter suggestions (patterns in {a.min}+ lost tower moments)", ""]
    if lc:
        for e, v in lc.items():
            acts = "; ".join([f"play sooner {c['card']} ({c['spot']})" for c in v["counters"]] + [f"avoid {x['card']}" for x in v["avoid"]])
            L.append(f"- **{e}**: " + (acts + ". " if acts else "") + v["notes"])
    else:
        L.append(f"- None yet: no enemy-specific pattern reached {a.min} lost tower moments.")
    L += ["", "Written to `data/counters/learned-losses.json` as a **suggestion**: the BRAIN reads only `data/counters.json`, "
          "and `tools/merge-counters.py` merges only `data/counters/checked-*.json`, so these are not live until copied into a checked file and merged."]

    os.makedirs(f"{home}/outbox", exist_ok=True)
    rp = f"{home}/outbox/loss-review-{a.date}.md"
    open(rp, "w").write("\n".join(L) + "\n")
    os.makedirs(f"{home}/data/counters", exist_ok=True)
    json.dump(lc, open(f"{home}/data/counters/learned-losses.json", "w"), indent=1, ensure_ascii=False)
    print(f"{nm} lost matches, {len(moms)} tower moments. Report: {rp}")
    print(f"Counter suggestions: {len(lc)} enemy cards -> {home}/data/counters/learned-losses.json (suggestion only, not merged)")
    for title, rows in (("what my bot did", ranked), ("my card vs their card", specs), ("enemy cards near", nears)):
        print(f"Top 5, {title}:")
        for i, ((tag, d), ms) in enumerate(rows[:5], 1):
            print(f"  {i}. {label(tag, d).replace('**', '')}: {len(ms)} of {len(moms)} moments, {sum(x['m']['fell'] for x in ms)} falls, {hp(ms):.0f} HP")
    if a.print:
        print("\n".join(L))


if __name__ == "__main__":
    main()
