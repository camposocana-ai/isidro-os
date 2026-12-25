#!/usr/bin/env python3
"""Placement check: did each card land where the bot aimed it?

Isidro, Dec 19 2026: "can u have it watch for accurate placement? so it self calibrates?"

For every real play in the match logs (reason has "[hands: played]"), look at our own troop spots
(state.mine) in the frames just after the drag: a NEW spot near the aim is the unit that was placed.
The spot is the unit's blue level badge, which sits above and left of where the unit stands, by an amount
that depends on the card. So the board's own error is measured against each card's usual offset from
matches played with exact touches (WebDriverAgent, before the board): error = (spot - aim) - usual[card].

  tools/placement.py                 report: usual offsets per card, board error per arena area
  tools/placement.py --update        also write data/aim-correction.json (what Hands adds to its aim)
  tools/placement.py --self-test     checks the matcher on a made-up log

Spells leave no unit, so they are skipped. A correction is only written for an area with 5+ board plays,
is damped (half the measured error), and is capped at 40 px, so one odd read can't throw the aim off.
"""
import glob, json, os, sys, statistics as st

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MATCHES = os.path.join(ROOT, "matches")
OUT = os.path.join(ROOT, "data", "aim-correction.json")
BOARD_FROM = "2026-12-19_18-08"          # first match played through the Clash Finger board
SPELLS = {"the log", "log", "arrows", "fireball", "zap", "poison", "rocket", "tornado", "earthquake",
          "giant snowball", "snowball", "barbarian barrel", "lightning", "freeze", "rage", "clone",
          "graveyard", "mirror", "goblin curse", "void", "royal delivery", "vines"}
NEAR = 170                               # a new spot this close to the aim counts as the placed unit
COLS, ROWS = 2, 3                        # arena areas: left/right x back/middle/bridge of our half


def area(x, y):
    c = 0 if x < 482 else 1
    r = 0 if y >= 960 else (1 if y >= 800 else 2)
    return f"{'LR'[c]}{r}"


def plays(rows):
    """(row index, card, aim x, aim y, t) for each real play of a unit."""
    out = []
    for i, r in enumerate(rows):
        s = r.get("suggestion") or {}
        if "[hands: played]" not in (s.get("reason") or ""):
            continue
        card = (s.get("card") or "").strip()
        if not card or card.lower() in SPELLS or s.get("x") is None:
            continue
        out.append((i, card, float(s["x"]), float(s["y"]), (r.get("state") or {}).get("t")))
    return out


def landed(rows, i, ax, ay, t0):
    """Where the placed unit showed up: the nearest spot to the aim that was not there before the play."""
    before = [(m["x"], m["y"]) for m in (rows[i].get("state") or {}).get("mine") or []]
    for r in rows[i + 1:]:
        st_ = r.get("state") or {}
        t = st_.get("t")
        if t is None or t0 is None or t - t0 < 0.25:
            continue
        if t - t0 > 2.0:
            break
        best = None
        for m in st_.get("mine") or []:
            x, y = m["x"], m["y"]
            if any(abs(x - bx) < 40 and abs(y - by) < 40 for bx, by in before):
                continue
            d = ((x - ax) ** 2 + (y - ay) ** 2) ** 0.5
            if d < NEAR and (best is None or d < best[0]):
                best = (d, x, y)
        if best:
            return best[1], best[2]
    return None


def collect(files):
    usual, board = {}, []
    for f in files:
        name = os.path.basename(f)
        try:
            rows = [json.loads(l) for l in open(f) if l.strip()]
        except Exception:
            continue
        is_board = name >= BOARD_FROM
        for i, card, ax, ay, t in plays(rows):
            got = landed(rows, i, ax, ay, t)
            if not got:
                continue
            dx, dy = got[0] - ax, got[1] - ay
            if is_board:
                board.append((card, ax, ay, dx, dy))
            else:
                usual.setdefault(card, []).append((dx, dy))
    return usual, board


def report(update):
    files = sorted(f for f in glob.glob(os.path.join(MATCHES, "*.jsonl")) if not f.endswith("results.jsonl"))
    usual, board = collect(files)
    base = {c: (st.median(d[0] for d in v), st.median(d[1] for d in v), len(v)) for c, v in usual.items() if len(v) >= 3}
    print("Usual badge offset per card (exact touches, before the board):")
    for c, (dx, dy, n) in sorted(base.items(), key=lambda kv: -kv[1][2]):
        print(f"  {c:16s} dx {dx:+5.0f}  dy {dy:+5.0f}  ({n} plays)")
    errs = {}
    for card, ax, ay, dx, dy in board:
        if card not in base:
            continue
        errs.setdefault(area(ax, ay), []).append((dx - base[card][0], dy - base[card][1]))
    print(f"Board plays matched to a unit: {sum(len(v) for v in errs.values())} of {len(board)} found")
    corr = {}
    for a, v in sorted(errs.items()):
        ex, ey = st.median(e[0] for e in v), st.median(e[1] for e in v)
        print(f"  area {a}: error dx {ex:+5.0f} dy {ey:+5.0f}  ({len(v)} plays)")
        if len(v) >= 5:
            cap = lambda e: max(-40.0, min(40.0, -e / 2))
            corr[a] = {"dx": round(cap(ex)), "dy": round(cap(ey)), "n": len(v)}
    if update:
        tmp = OUT + ".tmp"
        json.dump({"areas": corr, "note": "added to the aim of board drags; tools/placement.py --update"}, open(tmp, "w"), indent=1)
        os.replace(tmp, OUT)
        print("wrote", OUT, corr)


def self_test():
    rows = [{"state": {"t": 10.0, "mine": [{"x": 100, "y": 1000}]},
             "suggestion": {"card": "Knight", "x": 300, "y": 900, "reason": "x [hands: played]"}},
            {"state": {"t": 10.5, "mine": [{"x": 100, "y": 1000}, {"x": 290, "y": 860}]}, "suggestion": {}},
            {"state": {"t": 11.0, "mine": [{"x": 100, "y": 1000}]},
             "suggestion": {"card": "The Log", "x": 300, "y": 600, "reason": "[hands: played]"}}]
    p = plays(rows)
    assert len(p) == 1 and p[0][1] == "Knight", p
    assert landed(rows, 0, 300, 900, 10.0) == (290, 860), landed(rows, 0, 300, 900, 10.0)
    assert area(300, 1000) == "L0" and area(700, 700) == "R2"
    print("placement self-test: PASS")


if __name__ == "__main__":
    if "--self-test" in sys.argv:
        self_test()
    else:
        report("--update" in sys.argv)
