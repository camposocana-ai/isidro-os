#!/usr/bin/env python3
"""Fill data/opponent-decks.jsonl: one line per match with the opponent's deck as the BRAIN saw it.

Isidro, Dec 19 2026: "their potential play, based off previous plays, or other game encounters with the same deck,
we already know how to defeat them". The BRAIN (Sources/CREye/Brain.swift, OpponentDecks) matches the cards seen in a
new match against these decks (3+ in common) and expects the rest (their tank) before it shows up.

Sources:
  matches/results.jsonl        the "Their deck (N/8 seen): A, B, C." line in each result's plan/note
  --replay                     also run `cr-eye replay` on match logs with no deck in results (iPhone 12 *.jsonl and
                               the phone's matches/iphone/*/reads.jsonl) and keep the last ">> THEIR DECK" line

usage: python3 tools/opponent-decks.py [--replay] [--bin PATH_TO_cr-eye]
"""
import json, os, re, subprocess, sys, glob

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "data", "opponent-decks.jsonl")
DECK = re.compile(r"Their deck \((\d)/8 seen\): ([^.]*)\.")
LIVE = re.compile(r">> THEIR DECK \(\d/8\): ([^;\n]*)")


def from_results():
    out = {}
    path = os.path.join(ROOT, "matches", "results.jsonl")
    for line in open(path, encoding="utf-8"):
        try:
            r = json.loads(line)
        except ValueError:
            continue
        m = DECK.search((r.get("plan") or "") + " " + (r.get("note") or ""))
        if not m or not r.get("log"):
            continue
        deck = [c.strip() for c in m.group(2).split(",") if c.strip()]
        if len(deck) < 3:   # too few cards to match another deck on
            continue
        out[r["log"]] = {"log": r["log"], "source": "results", "account": r.get("account"), "deck": deck,
                         "result": r.get("result"), "crowns": r.get("crowns"), "crownsAgainst": r.get("crownsAgainst")}
    return out


def from_replays(have, binary):
    out = {}
    logs = [(os.path.basename(p)[:-6], p) for p in glob.glob(os.path.join(ROOT, "matches", "*.jsonl"))
            if re.match(r"\d{4}-\d\d-\d\d_", os.path.basename(p))]
    logs += [(os.path.basename(os.path.dirname(p)), p) for p in glob.glob(os.path.join(ROOT, "matches", "iphone", "*", "reads.jsonl"))]
    for log, path in sorted(logs):
        if log in have:
            continue
        try:
            txt = subprocess.run([binary, "replay", path], capture_output=True, text=True, timeout=300, cwd=ROOT).stdout
        except (OSError, subprocess.TimeoutExpired):
            continue
        found = LIVE.findall(txt)
        if not found:
            continue
        deck = [c.strip() for c in found[-1].split(",") if c.strip()]
        if len(deck) >= 3:
            out[log] = {"log": log, "source": "replay", "deck": deck}
    return out


def main():
    decks = from_results()
    if "--replay" in sys.argv:
        b = sys.argv[sys.argv.index("--bin") + 1] if "--bin" in sys.argv else os.path.join(ROOT, ".build", "release", "cr-eye")
        decks.update(from_replays(decks, b))
    rows = [decks[k] for k in sorted(decks)]
    with open(OUT, "w", encoding="utf-8") as f:
        for r in rows:
            f.write(json.dumps(r, sort_keys=True) + "\n")
    print(f"{len(rows)} opponent decks -> {os.path.relpath(OUT, ROOT)}")
    # self-test: every line has a deck of 3+ cards (a silent parse failure would leave the BRAIN with nothing)
    bad = [r["log"] for r in rows if len(r["deck"]) < 3]
    if bad or not rows:
        print("SELF-TEST FAIL: no decks or short decks:", bad)
        sys.exit(1)


if __name__ == "__main__":
    main()
