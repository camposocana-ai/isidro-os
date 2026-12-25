#!/usr/bin/env python3
"""elixir-truth.py — score the BRAIN's guess of the enemy's elixir against hand-marked ground truth.

Isidro, Dec 19 2026: "are you comparing the guesses to actual data?" / "now that the game is over you can compare it
to actual data". The game never shows their elixir, but the saved frames show every card they played. A truth file
(data/elixir-truth/<log>.json: start_t, double_from_t, plays [[t, what, cost], ...]) rebuilds their real elixir
(5 at the start, +1 per 2.8 s, per 1.4 s in double elixir, minus each play, kept in 0..10). The current engine replays
the log (cr-eye elixir-review with CR_EYE_ELIX_TRACE) and its guess is scored frame by frame:
mean error, how often it is 2+ too high (would punish when they can defend) or 2+ too low (would wait when they are empty).
It also checks the plays one by one (Isidro, Dec 19: "make sure the bot catches 24/24 plays"): a marked play is
"caught" when the engine counted a drop within 3 s of it (each drop matches one play at most, nearest first);
a counted drop that matches no marked play is "false". Missed plays and false drops are listed.
Usage: tools/elixir-truth.py [-q] [truth.json ...]   (default: every file in data/elixir-truth; -q: score lines only)
"""
import glob, json, os, subprocess, sys
HOME = os.environ.get("CR_EYE_HOME", os.path.expanduser("~/Desktop/cr-eye"))

def truth_curve(tf):
    plays = sorted(tf["plays"]); e, t, i, out = 5.0, tf["start_t"], 0, {}
    def at(tt):
        nonlocal e, t, i
        while t < tt:
            dt = min(0.1, tt - t); rate = 1.4 if t >= tf["double_from_t"] else 2.8
            e = min(10.0, e + dt / rate); t += dt
            while i < len(plays) and plays[i][0] <= t: e = max(0.0, e - plays[i][2]); i += 1
        return e
    return at

def catches(plays, drops, win=3.0):
    """Match marked plays to counted drops one to one, closest pairs first. Returns (caught, missed plays, false drops)."""
    pairs = sorted((abs(p[0] - d[0]), i, j) for i, p in enumerate(plays) for j, d in enumerate(drops) if abs(p[0] - d[0]) <= win)
    up, ud = set(), set()
    for _, i, j in pairs:
        if i not in up and j not in ud: up.add(i); ud.add(j)
    return len(up), [p for i, p in enumerate(plays) if i not in up], [d for j, d in enumerate(drops) if j not in ud]

def main():
    args = [a for a in sys.argv[1:] if a != "-q"]; quiet = len(args) != len(sys.argv) - 1
    files = args or sorted(glob.glob(os.path.join(HOME, "data/elixir-truth/*.json")))
    for f in files:
        tf = json.load(open(f)); log = os.path.join(HOME, "matches", tf["log"] + ".jsonl")
        # Costs marked "~" are guesses. They can't add up to more than the opponent could earn (5 at the start, then 1 per
        # 2.8 s, 1 per 1.4 s in double elixir): if they do, the guessed ones are scaled down to fit, and it is said.
        ps = tf["plays"]; end = max(p[0] for p in ps); dd = tf["double_from_t"]
        earned = 5 + (min(end, dd) - tf["start_t"]) / 2.8 + max(0, end - dd) / 1.4
        sure = sum(p[2] for p in ps if not str(p[1]).startswith("~")); guessed = sum(p[2] for p in ps) - sure
        if guessed and sure + guessed > earned + 1:
            k = max(0.3, (earned - sure) / guessed)
            tf["plays"] = [[p[0], p[1], p[2] * k if str(p[1]).startswith("~") else p[2]] for p in ps]
            print(f"{tf['log']}: marked costs add to {sure + guessed}, they could earn ~{earned:.0f}: '~' costs scaled x{k:.2f}")
        env = dict(os.environ, CR_EYE_ELIX_TRACE="1", CR_EYE_ELIX="1", CR_EYE_HOME=HOME)
        out = subprocess.run([os.path.join(HOME, ".build/release/cr-eye"), "elixir-review", log], capture_output=True, text=True, env=env).stdout
        g = [tuple(map(float, l.split()[1:3])) for l in out.splitlines() if l.startswith("@guess")]
        at = truth_curve(tf); rows = [(t, x, at(t)) for t, x in g if t >= tf["start_t"]]
        if not rows: print(f"{tf['log']}: no guesses"); continue
        err = [x - y for _, x, y in rows]
        mae = sum(abs(d) for d in err) / len(err)
        hi = sum(d >= 2 for d in err) * 100 // len(err); lo = sum(d <= -2 for d in err) * 100 // len(err)
        tr = sum(y for *_, y in rows) / len(rows); gu = sum(x for _, x, _ in rows) / len(rows)
        print(f"{tf['log']}: {len(tf['plays'])} plays marked. Real elixir averaged {tr:.1f}, guess {gu:.1f}."
              f" Off by {mae:.1f} on average; 2+ too high {hi}% of frames, 2+ too low {lo}%.")
        drops = [(float(l.split("]")[1].split("s")[0]), l.split("]", 1)[1].strip()) for l in out.splitlines() if "[their elixir]" in l and "named the" not in l]
        drops = [d for d in drops if d[0] >= tf["start_t"] - 3]
        n, missed, false = catches(sorted(tf["plays"]), drops)
        print(f"{tf['log']}: caught {n}/{len(tf['plays'])}, false {len(false)}")
        if not quiet:
            for p in missed: print(f"   missed {p[0]:.0f} {p[1]} ({p[2]})")
            for d in false: print(f"   false  {d[1]}")
main()
