#!/usr/bin/env python3
"""Check data/cards-db.json against Supercell's own card list, data/api/cards.json (review Dec 20 2026, A3). Local files only.

Fails loudly (exit 1, one FAIL line per problem) when:
  - an API card is missing from cards-db;
  - a cards-db elixir differs from the API's elixirCost (Mirror excepted: the API gives none, it costs the last card +1;
    cards-db must then mark it "elixirVariable");
  - a cards-db rarity differs from the API's;
  - a cards-db card is not in the API and not tagged "event" (an event-only card must say so, so decks and counters skip it).

  python3 tools/card-check.py [cards-db.json] [api/cards.json]
  python3 tools/card-check.py --selftest     # feeds it known-bad tables and checks it catches each one
"""
import json, os, re, sys

H = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
norm = lambda s: re.sub(r'[^0-9a-z]', '', (s or '').lower())
VARIABLE = {'mirror'}

def check(db, api):
    """db: cards-db records; api: the API's items. Returns a list of problems (empty = pass)."""
    bad = []
    d = {norm(c['name']): c for c in db}
    a = {norm(c['name']): c for c in api}
    for k, c in a.items():
        r = d.get(k)
        if r is None: bad.append(f"missing from cards-db: {c['name']} ({c.get('elixirCost')} elixir, {c.get('rarity')})"); continue
        if k in VARIABLE:
            if not r.get('elixirVariable'): bad.append(f"{c['name']}: elixir varies (last card +1) but cards-db has no elixirVariable")
        elif r.get('elixir') != c.get('elixirCost'):
            bad.append(f"elixir: {c['name']} cards-db {r.get('elixir')} vs API {c.get('elixirCost')}")
        if (r.get('rarity') or '').lower() != (c.get('rarity') or '').lower():
            bad.append(f"rarity: {c['name']} cards-db {r.get('rarity')} vs API {c.get('rarity')}")
    for k, r in d.items():
        if k not in a and not r.get('event'):
            bad.append(f"not in the API and not tagged event: {r['name']}")
    return bad

def selftest():
    api = [{'name': 'Knight', 'elixirCost': 3, 'rarity': 'common'}, {'name': 'Mirror', 'rarity': 'epic'},
           {'name': 'Void', 'elixirCost': 5, 'rarity': 'epic'}]
    good = [{'name': 'Knight', 'elixir': 3, 'rarity': 'Common'}, {'name': 'Mirror', 'elixir': 4, 'rarity': 'Epic', 'elixirVariable': True},
            {'name': 'Void', 'elixir': 5, 'rarity': 'Epic'}, {'name': 'Terry', 'elixir': 5, 'rarity': 'Rare', 'event': True}]
    cases = [('clean tables pass', good, 0),
             ('missing card', [c for c in good if c['name'] != 'Void'], 1),
             ('elixir mismatch', [dict(c, elixir=3) if c['name'] == 'Void' else c for c in good], 1),
             ('Mirror without elixirVariable', [{k: v for k, v in c.items() if k != 'elixirVariable'} for c in good], 1),
             ('rarity mismatch', [dict(c, rarity='Rare') if c['name'] == 'Knight' else c for c in good], 1),
             ('untagged extra card', [{k: v for k, v in c.items() if k != 'event'} for c in good], 1)]
    ok = True
    for name, db, want in cases:
        n = len(check(db, api)); good_ = n == want; ok &= good_
        print('ok  ' if good_ else 'FAIL', name, f'{n} problem(s), want {want}')
    print('PASS' if ok else 'FAIL'); return ok

if __name__ == '__main__':
    if '--selftest' in sys.argv: sys.exit(0 if selftest() else 1)
    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    dbp = args[0] if args else os.path.join(H, 'data', 'cards-db.json')
    apip = args[1] if len(args) > 1 else os.path.join(H, 'data', 'api', 'cards.json')
    db = json.load(open(dbp)); api = json.load(open(apip))['items']
    bad = check(db, api)
    for b in bad: print('FAIL', b)
    print(f"card-check: {len(api)} API cards, {len(db)} in cards-db ({sum(1 for c in db if c.get('event'))} event), "
          + ('PASS' if not bad else f'{len(bad)} PROBLEMS'))
    sys.exit(1 if bad else 0)
