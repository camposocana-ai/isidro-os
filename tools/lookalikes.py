#!/usr/bin/env python3
"""Look-alike table for the BRAIN's counter picks (troop-lab 1.8, Dec 21 2026, report 21-counter-table-lookalikes-r5).

Reads a namer's troopbench eval files (per card "called N", and the "Nx True -> Named" confusion lines) and writes
data/troops/lookalikes.json: {named card: {true card: P}}, P = confusions / calls of the named card, summed over the
eval files given. Kept: P >= 2% and >= 2 confusions, real cards only. Regenerate with every namer that is installed.

usage: tools/lookalikes.py [--out data/troops/lookalikes.json] EVAL.txt ...
       tools/lookalikes.py --selftest
"""
import json, re, sys, os

def parse(paths):
    called, conf = {}, {}
    for p in paths:
        for line in open(p):
            m = re.match(r"\s+(.+?) n\s+\d+\s+recall.*\| called\s+(\d+) precision", line)
            if m: called[m.group(1)] = called.get(m.group(1), 0) + int(m.group(2)); continue
            m = re.match(r"\s+(\d+)x (.+?) -> (.+?)\s*$", line)
            if m:
                k = (m.group(3), m.group(2)); conf[k] = conf.get(k, 0) + int(m.group(1))
    return called, conf

def table(called, conf, pmin=0.02, nmin=2):
    out = {}
    for (named, true), n in conf.items():
        if named.startswith("_") or true.startswith("_") or n < nmin or not called.get(named): continue
        p = n / called[named]
        if p >= pmin: out.setdefault(named, {})[true] = round(p, 3)
    return dict(sorted(out.items()))

def selftest():
    import tempfile
    t = tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False)
    t.write("   Goblins n 292  recall  77%  named 238 right 226 | called 100 precision  96%  (train 966)\n"
            "   Valkyrie n 113  recall  65%  named  76 right  74 | called 50 precision  85%  (train 582)\n"
            "   confusions:\n     5x Archers -> Goblins\n     1x Minions -> Goblins\n     2x Mini P.E.K.K.A -> Valkyrie\n"
            "     3x _u1 -> Goblins\n"); t.close()
    tab = table(*parse([t.name])); os.unlink(t.name)
    want = {"Goblins": {"Archers": 0.05}, "Valkyrie": {"Mini P.E.K.K.A": 0.04}}
    print("PASS lookalikes selftest" if tab == want else f"FAIL lookalikes selftest: {tab}"); return tab == want

if __name__ == "__main__":
    a = sys.argv[1:]
    if a[:1] == ["--selftest"]: sys.exit(0 if selftest() else 1)
    out = "data/troops/lookalikes.json"
    if a[:1] == ["--out"]: out, a = a[1], a[2:]
    if not a: print(__doc__); sys.exit(2)
    tab = table(*parse(a))
    json.dump({"_note": "named card -> {true card: P}; tools/lookalikes.py from " + ", ".join(os.path.relpath(p) for p in a), **tab},
              open(out, "w"), indent=1, ensure_ascii=False)
    print(f"{out}: {len(tab)} named cards"); [print(" ", k, v) for k, v in tab.items()]
