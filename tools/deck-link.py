#!/usr/bin/env python3
"""Clash Royale copy-deck links from card names (Isidro, Dec 19 2026: "give us a deck copy/ so we can paste it in game").
Usage: tools/deck-link.py "Giant,Mini PEKKA,..."        -> prints the link
       tools/deck-link.py --write                       -> rebuilds data/decks/suggested.json from data/decks/suggested-src.json
The link opens Clash's own "copy deck" screen on a phone that has Clash. Card ids: data/royaleapi/cards.json."""
import json, sys, os
H = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
cards = json.load(open(f"{H}/data/royaleapi/cards.json"))
norm = lambda n: "".join(ch for ch in n.lower() if ch.isalnum())
ids = {norm(c["name"]): c["id"] for c in cards}
def link(names):
    miss = [n for n in names if norm(n) not in ids]
    if miss: raise SystemExit(f"unknown card(s): {miss}")
    if len(names) != 8: raise SystemExit(f"a deck has 8 cards, got {len(names)}")
    q = ";".join(str(ids[norm(n)]) for n in names)
    return f"https://link.clashroyale.com/deck/en?deck={q}", f"clashroyale://copyDeck?deck={q}"
if __name__ != "__main__":
    pass        # imported (tools/deck-builder.py): link() only
elif sys.argv[1:] == ["--write"]:
    src = json.load(open(f"{H}/data/decks/suggested-src.json"))
    for d in src["decks"]:
        d["link"], d["app"] = link(d["cards"])
        d["elixir"] = round(sum(c["elixir"] for c in cards if norm(c["name"]) in {norm(n) for n in d["cards"]}) / 8, 1)
    json.dump(src, open(f"{H}/data/decks/suggested.json", "w"), indent=1)
    for d in src["decks"]: print(d["account"], d["elixir"], d["link"])
else:
    print(link([n.strip() for n in " ".join(sys.argv[1:]).split(",")])[0])
