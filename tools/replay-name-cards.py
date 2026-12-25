#!/usr/bin/env python3
"""Give names to unknown hand cards (?u<id>) found by replay-watch.py, everywhere at once.

  tools/replay-name-cards.py u6bbd16=skeletons ubd55de=knight-hero ... [--note "checked by eye"] [--dry]
  tools/replay-name-cards.py --suggest          # best picture match for every unnamed unknown (no changes)
  tools/replay-name-cards.py --selftest

key = a card key from data/cards-db.json, or a form key like bowler-hero / giant-ev1 (pictures in
data/card-art, data/card-art-extra, data/card-art-api). For each id it:
  * writes name/key/matchDist/matchNote into data/troops/replay-unknown-cards/<id>.json (future replays
    then read that card by name, with its real type and unit count);
  * renames the rows in data/troops/replay-labels.json (card = name, unknownKey = ?u<id>), under the
    same lock the workers use; rows of a SPELL card move to replay-spells.json (they are not troops);
  * renames plays in matches/replays/*/plays.jsonl (card = name; key stays ?u<id>). Logs written in the
    last 60 s are skipped (a worker may be writing); run again later to catch them.
Nothing is deleted. Made Dec 20 2026.
"""
import importlib.util, json, os, sys, time, glob

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("rw", HERE + "/replay-watch.py")
rw = importlib.util.module_from_spec(spec); spec.loader.exec_module(rw)

def locked(path, fn):
    lock = path + ".lock"
    for _ in range(100):
        try: os.mkdir(lock); break
        except FileExistsError: time.sleep(0.2)
    else: raise SystemExit("label file stays locked: " + lock)
    try:
        rows = json.load(open(path)) if os.path.exists(path) else []
        out = fn(rows)
        if out is not None:
            tmp = path + ".tmp"; json.dump(out, open(tmp, "w"), indent=0); os.replace(tmp, path)
    finally:
        try: os.rmdir(lock)
        except Exception: pass

def suggest():
    col, _ = rw.templates(); keys = [k for k in col if not k.startswith("?")]
    for f in sorted(glob.glob(rw.UNKNOWN + "/*.json")):
        u = json.load(open(f))
        if u.get("name"): continue
        r = sorted((rw.dist(u["vec"], col[k]), k) for k in keys)
        base = rw.card_name(r[0][1]).split(" (")[0]
        nxt = next((d for d, k in r[1:] if rw.card_name(k).split(" (")[0] != base), 9)
        print(f"{u['id']}  {r[0][1]:28s} {r[0][0]:.3f}  next other card {nxt:.3f}")

def apply(pairs, note, dry=False, labels=None, spells=None, logs=None):
    labels = labels or rw.LABELS; spells = spells or rw.SPELLS
    logs = logs if logs is not None else glob.glob(rw.CR + "/matches/replays/*/plays.jsonl")
    names = {}
    for uid, key in pairs:
        p = f"{rw.UNKNOWN}/{uid}.json"
        if not os.path.exists(p): print("no such unknown", uid); continue
        if not (rw.DB.get(key) or rw.DB.get(rw.base_key(key)) or rw.X_TYPES.get(rw.base_key(key))):
            print("unknown card key", key); continue
        names[uid] = (rw.card_name(key), key, (rw.db(key).get("type") == "Spell"))
        if not dry:
            u = json.load(open(p)); u.update(name=names[uid][0], key=key, matchNote=note); json.dump(u, open(p, "w"))
    if not names: return {}
    count = {uid: 0 for uid in names}; moved = []
    def fix(rows):
        keep = []
        for r in rows:
            uid = (r.get("unknownKey") or r["card"])[1:] if (r.get("unknownKey") or r["card"]).startswith("?") else None
            if uid in names:
                r["card"] = names[uid][0]; r["unknownKey"] = "?" + uid; count[uid] += 1
                if names[uid][2]: r["movedFromTroops"] = True; moved.append(r); continue
            keep.append(r)
        return None if dry else keep
    locked(labels, fix)
    if moved and not dry:
        locked(spells, lambda rows: rows + [r for r in moved if r["file"] not in {x["file"] for x in rows}])
    plays = 0; skipped = []
    for f in logs:
        if time.time() - os.path.getmtime(f) < 60: skipped.append(f); continue
        lines = open(f).read().splitlines(); ch = False
        for i, l in enumerate(lines):
            if '"?u' not in l: continue
            p = json.loads(l); k = p.get("key") or ""
            if k[1:] in names and p.get("card") != names[k[1:]][0]:
                p["card"] = names[k[1:]][0]; lines[i] = json.dumps(p); ch = True; plays += 1
        if ch and not dry:
            tmp = f + ".tmp"; open(tmp, "w").write("\n".join(lines) + "\n"); os.replace(tmp, f)
    for uid, (n, k, sp) in names.items(): print(f"{uid} -> {n}{' (spell: rows moved to spells)' if sp else ''}: {count[uid]} crops")
    print(f"crops renamed {sum(count.values())} (moved to spells {len(moved)}), plays renamed {plays}, logs skipped (busy) {len(skipped)}")
    return count

def selftest():
    import tempfile, shutil
    d = tempfile.mkdtemp(); old = rw.UNKNOWN; rw.UNKNOWN = d
    try:
        json.dump({"id": "uaaaaaa", "vec": [0.0], "name": None}, open(d + "/uaaaaaa.json", "w"))
        json.dump({"id": "ubbbbbb", "vec": [0.0], "name": None}, open(d + "/ubbbbbb.json", "w"))
        L, S, P = d + "/l.json", d + "/s.json", d + "/plays.jsonl"
        json.dump([{"file": "a", "card": "?uaaaaaa"}, {"file": "b", "card": "?ubbbbbb"}, {"file": "c", "card": "Knight"}], open(L, "w"))
        json.dump([], open(S, "w")); open(P, "w").write(json.dumps({"card": "?uaaaaaa", "key": "?uaaaaaa"}) + "\n")
        os.utime(P, (time.time() - 120, time.time() - 120))
        c = apply([("uaaaaaa", "archers"), ("ubbbbbb", "zap")], "test", labels=L, spells=S, logs=[P])
        l, s = json.load(open(L)), json.load(open(S)); p = json.loads(open(P).read())
        assert c == {"uaaaaaa": 1, "ubbbbbb": 1}, c
        assert [r["card"] for r in l] == ["Archers", "Knight"] and l[0]["unknownKey"] == "?uaaaaaa", l
        assert s[0]["card"] == "Zap" and s[0]["movedFromTroops"], s
        assert p["card"] == "Archers" and p["key"] == "?uaaaaaa", p
        assert json.load(open(d + "/uaaaaaa.json"))["key"] == "archers"
    finally:
        rw.UNKNOWN = old; shutil.rmtree(d)
    print("replay-name-cards self-test OK")

if __name__ == "__main__":
    a = sys.argv[1:]
    if "--selftest" in a: selftest(); sys.exit()
    if "--suggest" in a: suggest(); sys.exit()
    note = a[a.index("--note") + 1] if "--note" in a else "named by replay-name-cards.py"
    pairs = [tuple(x.split("=", 1)) for x in a if "=" in x and not x.startswith("--")]
    if not pairs: print(__doc__); sys.exit(1)
    apply(pairs, note, dry="--dry" in a)
