#!/usr/bin/env python3
"""Fine-tune Clash Hands after every match (Isidro, Dec 19 2026: "install fine tuning too, fine tune with every match").

Run by `cr-eye play` as soon as a match's row is written to matches/results.jsonl (in the background), or by hand:
  python3 tools/auto-tune.py [--dry] [--log <stamp>] [--account <name>]
--log: the match just written (matches/<stamp>.jsonl); only rows up to and including it count. Default: the last row.
--account: the account that match was played on. Default: that row's account ("unknown" when it has none).
Reads matches/results.jsonl and the per-frame logs of the account's last 8 battles, and writes data/tuning.json:
  reserveDelta  -1..+1 added to the Rules panel's reserve (elixir kept back for defence), only while it loses 40%+:
                +1 when most losses were too poor to defend (a "not enough elixir for a defender" wait in 6%+ of
                battle frames); -1 when it sat on full elixir 8+ s a battle on average; else back toward 0.
                One step per match at most, never past -1..+1. A winning bot keeps its settings.
  slowDrag      true once fast drags were missed ("did not register (fast drag") in 2+ of the last 3 battles
  knobs         reserved for env-style knobs (Brain.knob reads them after the environment)
Every run (changes and the numbers behind them) is appended to data/tuning-history.jsonl (nothing is ever deleted;
an old "history" list inside tuning.json is moved there once). tuning.json is written through a temp file, so a
crash mid-write never leaves half a file; a corrupt tuning.json is kept aside (tuning.json.corrupt-<time>) and
rebuilt from defaults.
Also refreshes data/guard-lane.json (tools/match-patterns.py --write-guard).
Small steps on purpose: one noisy match can't swing the bot, and every step is logged and reversible.
"""
import json, os, subprocess, sys, tempfile, time

HOME = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RES, OUT = f"{HOME}/matches/results.jsonl", f"{HOME}/data/tuning.json"
HIST = f"{HOME}/data/tuning-history.jsonl"
dry = "--dry" in sys.argv

def arg(name):
    if name in sys.argv:
        i = sys.argv.index(name)
        if i + 1 < len(sys.argv) and not sys.argv[i + 1].startswith("--"): return sys.argv[i + 1]
    return None

def load_results():
    rows = []
    if os.path.exists(RES):
        for l in open(RES):
            try: rows.append(json.loads(l))
            except Exception: pass
    return [r for r in rows if r.get("log")]

def battle_stats(log):
    p = f"{HOME}/matches/{log}.jsonl"
    frames = starved = fastmiss = 0
    if not os.path.exists(p): return None
    for l in open(p):
        try: j = json.loads(l)
        except Exception: continue
        s, g = j.get("state", {}), j.get("suggestion", {})
        if not s.get("battle"): continue
        frames += 1
        r = g.get("reason", "")
        if g.get("rule") == "defend-wait" and "not enough" in r: starved += 1
        if "did not register (fast drag" in r: fastmiss += 1
    return {"frames": frames, "starved": starved / frames if frames else 0, "fastmiss": fastmiss}

def load_tuning():
    """tuning.json, or a fresh one when it is missing or unreadable (the bad file is kept aside, never deleted)."""
    if not os.path.exists(OUT): return {}
    try:
        t = json.load(open(OUT))
        if not isinstance(t, dict): raise ValueError("not an object")
        return t
    except Exception as e:
        bad = f"{OUT}.corrupt-{time.strftime('%Y%m%d-%H%M%S')}"
        print(f"auto-tune: data/tuning.json unreadable ({e}): kept as {os.path.basename(bad)}, starting from defaults")
        if not dry:
            try: os.replace(OUT, bad)
            except OSError: pass
        return {}

def write_json_atomic(path, obj):
    d = os.path.dirname(path)
    fd, tmp = tempfile.mkstemp(prefix=".tuning-", suffix=".tmp", dir=d)
    try:
        with os.fdopen(fd, "w") as f:
            json.dump(obj, f, indent=1); f.write("\n"); f.flush(); os.fsync(f.fileno())
        os.replace(tmp, path)
    except Exception:
        try: os.unlink(tmp)
        except OSError: pass
        raise

def append_history(entries):
    with open(HIST, "a") as f:
        for e in entries: f.write(json.dumps(e, sort_keys=True) + "\n")

def main():
    rows = load_results()
    want_log, want_acct = arg("--log"), arg("--account")
    if want_log:
        idx = next((i for i in range(len(rows) - 1, -1, -1) if rows[i]["log"] == want_log), None)
        if idx is None: print(f"auto-tune: {want_log} is not in results.jsonl yet: nothing to tune"); return
        rows = rows[: idx + 1]
    else:
        rows = [r for r in rows if r.get("cardsPlayed", 0) > 0]      # the last battle HANDS played in
    if not rows: print("auto-tune: no battles yet"); return
    acct = want_acct or rows[-1].get("account") or "unknown"
    mine = [r for r in rows if (r.get("account") or "unknown") == acct and r.get("cardsPlayed", 0) > 0][-8:]
    stats = [(r, battle_stats(r["log"])) for r in mine]
    stats = [(r, s) for r, s in stats if s and s["frames"] > 100]
    t = load_tuning()
    if not isinstance(t.get("accounts"), dict): t["accounts"] = {}
    old_hist = t.pop("history", None)          # the old in-file history moves to data/tuning-history.jsonl
    a = t["accounts"].setdefault(acct, {"reserveDelta": 0, "slowDrag": False, "knobs": {}})
    a.setdefault("reserveDelta", 0); a.setdefault("slowDrag", False); a.setdefault("knobs", {})
    before = dict(a)
    if len(stats) >= 3:
        starvedShare = sum(1 for _, s in stats if s["starved"] >= 0.06) / len(stats)
        fullAvg = sum(r.get("leakSeconds", 0) or 0 for r, _ in stats) / len(stats)
        losses = [s for r, s in stats if r.get("result") == "loss"]
        lossRate = len(losses) / len(stats)
        starvedLosses = sum(1 for s in losses if s["starved"] >= 0.06)
        # only a losing bot changes how much it keeps back: winning settings stay as they are
        want = 1 if lossRate >= 0.4 and starvedLosses * 2 > len(losses) else (-1 if fullAvg >= 8 and lossRate >= 0.4 else 0)
        # PINNED at +1 (review Dec 20 2026 B7, Isidro's tap "Yes, start in that order (Recommended)"): reserveDelta 1 won
        # 60% (101-68) vs 41% at 0 (z ~ 3); this step flipped it 52 times on 8-match noise. data/tuning.json
        # "pins": {"reserveDelta": 1} holds it; a trial of +2 is the next step, by hand, not by this loop.
        pin = (t.get("pins") or {}).get("reserveDelta")
        if pin is not None:
            a["reserveDelta"] = pin; why_pin = f" (reserveDelta pinned at {pin})"
        else:
            step = (want > a["reserveDelta"]) - (want < a["reserveDelta"])
            a["reserveDelta"] = max(-1, min(1, a["reserveDelta"] + step)); why_pin = ""
        why = f"{len(stats)} battles, lost {lossRate:.0%}: starved in {starvedShare:.0%} ({starvedLosses} of {len(losses)} losses), full elixir {fullAvg:.1f} s avg{why_pin}"
    else:
        why = f"only {len(stats)} usable battles for {acct}: no reserve change"
    last3 = stats[-3:]
    if sum(1 for _, s in last3 if s["fastmiss"] > 0) >= 2: a["slowDrag"] = True
    changed = {k: (before.get(k), a[k]) for k in a if before.get(k) != a[k]}
    entry = {"t": time.strftime("%Y-%m-%d %H:%M:%S"), "account": acct, "after": rows[-1]["log"], "why": why, "changed": changed}
    print("auto-tune:", acct, why, "->", changed or "no change")
    if not dry:
        append_history((old_hist if isinstance(old_hist, list) else []) + [entry])
        write_json_atomic(OUT, t)
        subprocess.run([sys.executable, f"{HOME}/tools/match-patterns.py", "--write-guard"], cwd=HOME,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        # board aim self-calibration (Isidro, Dec 19 2026: "watch for accurate placement? so it self calibrates?")
        subprocess.run([sys.executable, f"{HOME}/tools/placement.py", "--update"], cwd=HOME,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        # learn from every loss (Isidro, Dec 19 2026: "All 1-6"): refresh outbox/loss-review-<date>.md and the suggested
        # counters (data/counters/learned-losses.json, not live until reviewed and merged)
        subprocess.run([sys.executable, f"{HOME}/tools/loss-review.py"], cwd=HOME,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

if __name__ == "__main__":
    main()
