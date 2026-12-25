#!/usr/bin/env python3
"""cr-api-crawl.py: gather many public battles (both decks + result) from Supercell's official Clash Royale API.

Isidro, Dec 20 2026: "just find ways to find more data". Read-only GET requests with his own key
(~/.config/clash-api/key, never printed). Every battle the API shows carries both players' 8 cards (evolutions marked),
trophies, crowns and the mode. That tells us which decks people really play at each trophy range, what wins against
what, and which cards come together (so a seen card predicts the rest of their deck).

Seeds: the top Path of Legends players (global), the opponents in our own accounts' battles (data/api/*-battles.jsonl),
then the opponents of everyone fetched (snowball). Players near our accounts' trophy ranges are fetched first.
Writes data/api/crawl/battles.jsonl (each battle once) and data/api/crawl/state.json (who was fetched when).
Usage: cr-api-crawl.py [--max N (default 1500 requests)] [--rate R (default 4/s)]   --selftest
"""
import json, os, sys, time, glob, urllib.request, urllib.parse, urllib.error

HOME = os.path.expanduser("~/Desktop/cr-eye")
OUT = os.path.join(HOME, "data", "api", "crawl")
KEYFILE = os.path.expanduser("~/.config/clash-api/key")
BASE = "https://api.clashroyale.com/v1"
TARGETS = [800, 1200, 3800, 10200]          # our accounts' trophy ranges (account-a/bot, account-b, account-c)


def side(p):
    cards = p.get("cards", [])
    # review Dec 20 2026 (data A5): keep card levels (game scale: the API counts per rarity, max 16), evolution levels,
    # leaked elixir and tower HP, so a deck model can tell a strong deck from an over-levelled one
    return {"tag": p.get("tag"), "trophies": p.get("startingTrophies"), "crowns": p.get("crowns", 0),
            "deck": [c["name"] for c in cards],
            "evos": [c["name"] for c in cards if c.get("evolutionLevel")],
            "lv": [c.get("level", 0) + 16 - c.get("maxLevel", 16) for c in cards],
            "evoLv": {c["name"]: c["evolutionLevel"] for c in cards if c.get("evolutionLevel")},
            "leaked": p.get("elixirLeaked"), "kingHP": p.get("kingTowerHitPoints"),
            "princessHP": p.get("princessTowersHitPoints"),
            "tower": (p.get("supportCards") or [{}])[0].get("name")}


def row(b):
    t, o = (b.get("team") or [{}])[0], (b.get("opponent") or [{}])[0]
    a, z = side(t), side(o)
    if len(a["deck"]) != 8 or len(z["deck"]) != 8: return None          # 2v2 / special modes with odd decks
    # side a used to be the fetched (often top) player: 2563 a-wins vs 1178 b-wins. Order the sides by tag so a model
    # can't learn "a wins" (stable: the same battle always comes out the same way, so de-duplication still works)
    if (a["tag"] or "") > (z["tag"] or ""): a, z = z, a
    win = "a" if a["crowns"] > z["crowns"] else "b" if a["crowns"] < z["crowns"] else "draw"
    return {"time": b.get("battleTime"), "type": b.get("type"), "mode": (b.get("gameMode") or {}).get("name"),
            "arena": (b.get("arena") or {}).get("name"), "a": a, "b": z, "winner": win}


def key_of(r):
    return r["time"] + "|" + "|".join(sorted([r["a"]["tag"] or "", r["b"]["tag"] or ""]))


def priority(trophies):
    if trophies is None: return 9e9
    return min(abs(trophies - t) for t in TARGETS)


def selftest():
    b = {"battleTime": "20261220T190000.000Z", "type": "PvP", "gameMode": {"name": "Ladder"},
         "team": [{"tag": "#A", "startingTrophies": 1200, "crowns": 1, "cards": [{"name": f"c{i}"} for i in range(8)]}],
         "opponent": [{"tag": "#B", "startingTrophies": 1180, "crowns": 0, "cards": [{"name": f"d{i}", "evolutionLevel": 1 if i == 0 else None} for i in range(8)]}]}
    r = row(b); r2 = row({**b, "team": b["opponent"], "opponent": b["team"]})
    ok = [r["winner"] == "a", r["b"]["evos"] == ["d0"], key_of(r) == key_of(r2), row({**b, "team": [{"cards": []}]}) is None,
          priority(1150) == 50 and priority(None) > 1e6]
    print("selftest", "PASS" if all(ok) else f"FAIL {ok}"); return all(ok)


def main(a):
    if "--selftest" in a: sys.exit(0 if selftest() else 1)
    mx = int(a[a.index("--max") + 1]) if "--max" in a else 1500
    rate = float(a[a.index("--rate") + 1]) if "--rate" in a else 4.0
    k = open(KEYFILE).read().strip()
    os.makedirs(OUT, exist_ok=True)
    sp = os.path.join(OUT, "state.json"); bp = os.path.join(OUT, "battles.jsonl")
    st = json.load(open(sp)) if os.path.exists(sp) else {"fetched": {}, "queue": {}}
    seen = set()
    if os.path.exists(bp):
        for line in open(bp):
            try: seen.add(key_of(json.loads(line)))
            except Exception: pass
    used = 0; last = 0.0

    def get(path):
        nonlocal used, last
        wait = 1 / rate - (time.time() - last)
        if wait > 0: time.sleep(wait)
        last = time.time(); used += 1
        req = urllib.request.Request(BASE + path, headers={"Authorization": "Bearer " + k})
        try:
            with urllib.request.urlopen(req, timeout=20) as r: return json.load(r)
        except urllib.error.HTTPError as e:
            if e.code == 429: time.sleep(10)
            if e.code == 403: sys.exit("key refused (IP changed?): run tools/cr-api-key.sh with a new key")
            return None
        except Exception:
            return None

    q = st["queue"]
    def enqueue(tag, trophies):
        if tag and tag not in st["fetched"] and (tag not in q or priority(trophies) < q[tag]): q[tag] = priority(trophies)
    # seeds: our accounts' opponents, then the top of Path of Legends
    for f in glob.glob(os.path.join(HOME, "data", "api", "*-battles.jsonl")):
        for line in open(f):
            try: r = json.loads(line); enqueue(r.get("oppTag"), r.get("oppTrophies"))
            except Exception: pass
    if not st.get("topAt") or time.time() - st["topAt"] > 86400:
        top = get("/locations/global/pathoflegend/players?limit=200") or {}
        for p in top.get("items", []): enqueue(p.get("tag"), 10200)
        st["topAt"] = time.time()
    new = 0
    with open(bp, "a") as out:
        while used < mx and q:
            tag = min(q, key=q.get); q.pop(tag)
            log = get("/players/" + urllib.parse.quote(tag) + "/battlelog")
            st["fetched"][tag] = int(time.time())
            if not isinstance(log, list): continue
            for b in log:
                r = row(b)
                if not r: continue
                kk = key_of(r)
                if kk in seen: continue
                seen.add(kk); out.write(json.dumps(r, ensure_ascii=False) + "\n"); new += 1
                for s in (r["a"], r["b"]): enqueue(s["tag"], s["trophies"])
    # forget fetch times older than 3 days, so active players are visited again for their newer battles
    cut = time.time() - 3 * 86400
    st["fetched"] = {t: v for t, v in st["fetched"].items() if v > cut}
    if len(q) > 50000: st["queue"] = dict(sorted(q.items(), key=lambda x: x[1])[:50000])
    json.dump(st, open(sp, "w"))
    print(f"{time.strftime('%F %T')} {used} requests, {new} new battles, {len(seen)} total, {len(q)} players queued")


if __name__ == "__main__":
    main(sys.argv[1:])
