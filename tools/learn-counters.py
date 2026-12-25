#!/usr/bin/env python3
"""tools/learn-counters.py : the nightly "learn from losses" step (Isidro, Dec 20 2026, tap "Both, #1 and #4
(Recommended)": #1 = the nightly loss review updates the counter table on its own).

1. runs tools/loss-review.py (every lost match, Mac + phone) -> data/counters/learned-losses.json (suggestions)
2. keeps only the suggestions with enough evidence and writes data/counters/learned-live.json, which the Brain
   (Counters.swift) lays over data/counters.json at start:
     - a counter it should play sooner: >= PICK_MIN lost-tower moments where it sat in hand, affordable, and the bot waited
     - a card to keep away: >= AVOID_MIN moments, never one the checked table lists as a counter for that enemy,
       at most MAX_AVOID per enemy (a loss is correlation, not proof: the checked counters always win that argument)
3. appends what changed since last night to outbox/LOSS-LEARN.md

The base table (data/counters.json) is never touched: delete learned-live.json to undo everything.
The Mac bot picks the file up at its next start; the phone at its next install.

usage: learn-counters.py [--home DIR] [--no-review] [--selftest]
"""
import json, os, re, subprocess, sys, time

PICK_MIN, AVOID_MIN, MAX_PICK, MAX_AVOID = 5, 10, 2, 2


def norm(s):
    return re.sub(r"[^a-z0-9]", "", s.lower())


def moments(why):
    m = re.search(r"in (\d+) lost tower moments", why or "")
    return int(m.group(1)) if m else 0


def build(learned, base):
    """learned (loss-review output) + base (data/counters.json) -> live overlay {enemy: {counters, avoid}}"""
    base_n = {norm(k): v for k, v in base.items()}
    live = {}
    for enemy, e in learned.items():
        b = base_n.get(norm(enemy), {})
        base_counters = {norm(c["card"]) for c in b.get("counters", [])}
        picks = [c for c in e.get("counters", []) if moments(c.get("why")) >= PICK_MIN]
        picks.sort(key=lambda c: -moments(c.get("why")))
        avoid = [a for a in e.get("avoid", []) if moments(a.get("why")) >= AVOID_MIN and norm(a["card"]) not in base_counters
                 and norm(a["card"]) not in {norm(p["card"]) for p in picks}]
        avoid.sort(key=lambda a: -moments(a.get("why")))
        picks, avoid = picks[:MAX_PICK], avoid[:MAX_AVOID]
        if picks or avoid:
            live[enemy] = {"air": bool(e.get("air", b.get("air", False))), "counters": picks, "avoid": avoid,
                           "notes": "learned from losses (tools/learn-counters.py)"}
    return live


def lines(live):
    out = set()
    for enemy, e in live.items():
        out |= {f"vs {enemy}: play {c['card']} sooner ({moments(c['why'])} moments)" for c in e["counters"]}
        out |= {f"vs {enemy}: keep {a['card']} away ({moments(a['why'])} moments)" for a in e["avoid"]}
    return out


def selftest():
    base = {"Giant": {"air": False, "counters": [{"card": "Mini P.E.K.K.A", "spot": "path", "why": "", "elixir_trade": "positive"},
                                                 {"card": "Knight", "spot": "path", "why": "", "elixir_trade": "even"}], "avoid": [], "notes": ""}}
    w = lambda n, k: f"Learned from losses: {k} in {n} lost tower moments"
    learned = {"Giant": {"air": False,
                         "counters": [{"card": "Mini P.E.K.K.A", "spot": "path", "why": w(32, "x"), "elixir_trade": "positive"},
                                      {"card": "Tombstone", "spot": "middle", "why": w(3, "x"), "elixir_trade": "positive"}],
                         "avoid": [{"card": "Knight", "why": w(14, "y")}, {"card": "Archers", "why": w(15, "y")},
                                   {"card": "Minions", "why": w(12, "y")}, {"card": "Spear Goblins", "why": w(11, "y")},
                                   {"card": "Arrows", "why": w(4, "y")}]}}
    live = build(learned, base)
    g = live["Giant"]
    checks = [
        ([c["card"] for c in g["counters"]] == ["Mini P.E.K.K.A"], "weak pick (3 moments) dropped"),
        ("Knight" not in [a["card"] for a in g["avoid"]], "never avoid a checked counter"),
        ([a["card"] for a in g["avoid"]] == ["Archers", "Minions"], "avoid: strongest 2, >= 10 moments"),
        (build({}, base) == {}, "no losses -> empty overlay"),
    ]
    bad = [n for ok, n in checks if not ok]
    print("learn-counters selftest:", "PASS" if not bad else "FAIL " + "; ".join(bad))
    return 0 if not bad else 1


def main():
    a = sys.argv[1:]
    if "--selftest" in a:
        sys.exit(selftest())
    home = a[a.index("--home") + 1] if "--home" in a else os.path.expanduser("~/Desktop/cr-eye")
    if "--no-review" not in a:
        r = subprocess.run([sys.executable, os.path.join(home, "tools/loss-review.py"), "--home", home], capture_output=True, text=True)
        if r.returncode != 0:
            print(r.stdout[-2000:], r.stderr[-2000:]); sys.exit(r.returncode)
    learned = json.load(open(os.path.join(home, "data/counters/learned-losses.json")))
    base = json.load(open(os.path.join(home, "data/counters.json")))
    out = os.path.join(home, "data/counters/learned-live.json")
    old = json.load(open(out)) if os.path.exists(out) else {}
    live = build(learned, base)
    tmp = out + ".tmp"
    json.dump(live, open(tmp, "w"), indent=1); os.replace(tmp, out)
    was, now = lines(old), lines(live)
    added, gone = sorted(now - was), sorted(was - now)
    os.makedirs(os.path.join(home, "outbox"), exist_ok=True)
    with open(os.path.join(home, "outbox/LOSS-LEARN.md"), "a") as f:
        f.write(f"\n## {time.strftime('%Y-%m-%d %H:%M')}: {len(now)} learned lines live ({len(added)} new, {len(gone)} dropped)\n")
        f.writelines(f"- new: {x}\n" for x in added)
        f.writelines(f"- dropped: {x}\n" for x in gone)
    print(f"learned-live.json: {len(now)} lines, {len(added)} new, {len(gone)} dropped")


if __name__ == "__main__":
    main()
