#!/usr/bin/env python3
"""cr-api.py: read our accounts from Supercell's official Clash Royale API (https://developer.clashroyale.com).

Isidro, Dec 20 2026: "can we gather some internal information from the clash api? directly to our app.", then tapped
"Yes, I'll make the key (Recommended)". Public, official, read-only: player profile (cards + levels, King level,
current deck, trophies) and the last ~25 battles (both decks and the result). Nothing is sent but GET requests.

The key is Isidro's: he makes it himself at developer.clashroyale.com (locked to our home IP) and saves it in
~/.config/clash-api/key (chmod 600). This tool reads it from there, never prints, logs or copies it.
Player tags go in data/api/tags.json: {"account-a": "#ABC123", "account-c": "#...", "bot": "#..."} (tags aren't secret).

Writes, per account:
  data/collections/<account>.json   cards + levels (game levels), king, trophies, deck, source "api" (deck-builder.py input;
                                    an existing profile keeps its other keys)
  data/api/<account>-player.json    the profile as the API gave it
  data/api/<account>-battles.jsonl  each battle once (keyed by battleTime + opponent tag): both decks, crowns, result
  data/api/cards.json               every card the game has now, with ids, levels and icons (evolutions/heroes included)
Usage: cr-api.py [account ...]   (default: every account in tags.json)   --cards   --selftest
"""
import datetime, json, os, sys, urllib.request, urllib.parse, urllib.error

HOME = os.path.expanduser("~/Desktop/cr-eye")
DATA = os.path.join(HOME, "data")
KEYFILE = os.path.expanduser("~/.config/clash-api/key")
BASE = "https://api.clashroyale.com/v1"


def key():
    try:
        with open(KEYFILE) as f: k = f.read().strip()
    except OSError:
        sys.exit(f"No key yet: save the key from developer.clashroyale.com in {KEYFILE} (see the README line).")
    if not k: sys.exit(f"{KEYFILE} is empty.")
    return k


def get(path, k):
    req = urllib.request.Request(BASE + path, headers={"Authorization": "Bearer " + k, "Accept": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=20) as r: return json.load(r)
    except urllib.error.HTTPError as e:
        why = {400: "bad request", 403: "key refused (wrong key, or our IP changed: make a new key for the new IP)",
               404: "no such player tag", 429: "too many requests", 503: "API down for maintenance"}.get(e.code, "")
        raise SystemExit(f"API {e.code} on {path.split('?')[0]}: {why}")


def game_level(c, top):
    """The API's level is per rarity (common 1..top, legendary 1..top-8...); the game shows one scale: add the gap."""
    return c["level"] + (top - c["maxLevel"])


def collection(player):
    cards = player.get("cards") or []
    top = max((c["maxLevel"] for c in cards), default=14)
    out = {c["name"]: game_level(c, top) for c in cards}
    evo = {c["name"]: c["evolutionLevel"] for c in cards if c.get("evolutionLevel")}
    deck = [c["name"] for c in player.get("currentDeck") or []]
    return out, evo, deck


def battle_row(b, tag):
    me = next((t for t in b.get("team", []) if t.get("tag") == tag), (b.get("team") or [{}])[0])
    op = (b.get("opponent") or [{}])[0]
    mc, oc = me.get("crowns", 0), op.get("crowns", 0)
    return {"time": b.get("battleTime"), "type": b.get("type"), "mode": (b.get("gameMode") or {}).get("name"),
            "arena": (b.get("arena") or {}).get("name"), "result": "win" if mc > oc else "loss" if mc < oc else "draw",
            "crowns": mc, "crownsAgainst": oc, "trophyChange": me.get("trophyChange"),
            "myDeck": [c["name"] for c in me.get("cards", [])], "oppDeck": [c["name"] for c in op.get("cards", [])],
            "oppTag": op.get("tag"), "oppTrophies": op.get("startingTrophies"),
            "oppEvos": [c["name"] for c in op.get("cards", []) if c.get("evolutionLevel")]}


def save_account(acct, player, battles):
    os.makedirs(os.path.join(DATA, "api"), exist_ok=True)
    json.dump(player, open(os.path.join(DATA, "api", f"{acct}-player.json"), "w"), indent=1)
    cards, evo, deck = collection(player)
    p = os.path.join(DATA, "collections", f"{acct}.json")
    prof = json.load(open(p)) if os.path.exists(p) else {}
    prof.pop("cardsFrom", None)          # the API list is complete: it replaces a pointer to a screen-read file
    # account-a's API profile says expLevel 1 with 0 exp points (Dec 20 2026) while our match logs show a King L4 tower:
    # keep the profile's King then, rather than a 1 that would make every level-gap check wrong
    king = player.get("expLevel")
    if not player.get("totalExpPoints") and prof.get("king"): king = prof["king"]
    prof.update({"cards": cards, "evolutions": evo, "king": king, "towerLevel": player.get("kingTowerLevel"), "trophies": player.get("trophies"),
                 "deck": deck, "source": "api",
                 "fetched": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), "_api": "tools/cr-api.py from developer.clashroyale.com"})
    json.dump(prof, open(p, "w"), indent=1, ensure_ascii=False)
    bp = os.path.join(DATA, "api", f"{acct}-battles.jsonl")
    seen = set()
    if os.path.exists(bp):
        for line in open(bp):
            try: r = json.loads(line); seen.add((r["time"], r["oppTag"]))
            except Exception: pass
    new = 0
    with open(bp, "a") as f:
        for b in reversed(battles):
            r = battle_row(b, player.get("tag"))
            if (r["time"], r["oppTag"]) in seen: continue
            f.write(json.dumps(r, ensure_ascii=False) + "\n"); new += 1
    return len(cards), new


def selftest():
    player = {"tag": "#AAA", "expLevel": 4, "trophies": 1163,
              "cards": [{"name": "Giant", "level": 3, "maxLevel": 12}, {"name": "Knight", "level": 5, "maxLevel": 14},
                        {"name": "Musketeer", "level": 5, "maxLevel": 12, "evolutionLevel": 1}],
              "currentDeck": [{"name": "Giant"}, {"name": "Knight"}]}
    cards, evo, deck = collection(player)
    b = {"battleTime": "20261220T190000.000Z", "type": "PvP", "team": [{"tag": "#AAA", "crowns": 1, "cards": [{"name": "Giant"}]}],
         "opponent": [{"tag": "#BBB", "crowns": 0, "startingTrophies": 1150, "cards": [{"name": "Hog Rider", "evolutionLevel": 1}]}]}
    r = battle_row(b, "#AAA")
    ok = [cards == {"Giant": 5, "Knight": 5, "Musketeer": 7}, evo == {"Musketeer": 1}, deck == ["Giant", "Knight"],
          r["result"] == "win" and r["oppDeck"] == ["Hog Rider"] and r["oppEvos"] == ["Hog Rider"],
          urllib.parse.quote("#ABC") == "%23ABC"]
    print("selftest", "PASS" if all(ok) else f"FAIL {ok}"); return all(ok)


def main(args):
    if "--selftest" in args: sys.exit(0 if selftest() else 1)
    k = key()
    if "--cards" in args:
        os.makedirs(os.path.join(DATA, "api"), exist_ok=True)
        c = get("/cards", k); json.dump(c, open(os.path.join(DATA, "api", "cards.json"), "w"), indent=1)
        print(f"{len(c.get('items', []))} cards -> data/api/cards.json"); args = [a for a in args if a != "--cards"]
        if not args: return
    tp = os.path.join(DATA, "api", "tags.json")
    tags = json.load(open(tp)) if os.path.exists(tp) else {}
    for acct in (args or list(tags)):
        if acct not in tags: print(f"{acct}: no tag in data/api/tags.json"); continue
        t = urllib.parse.quote(tags[acct].upper() if tags[acct].startswith("#") else "#" + tags[acct].upper())
        player = get(f"/players/{t}", k); battles = get(f"/players/{t}/battlelog", k)
        n, new = save_account(acct, player, battles if isinstance(battles, list) else [])
        print(f"{acct}: {n} cards, King {player.get('expLevel')}, {player.get('trophies')} trophies, {new} new battles")


if __name__ == "__main__":
    main(sys.argv[1:])
