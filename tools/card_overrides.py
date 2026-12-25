"""Merge data/card-overrides.json into RoyaleAPI's raw cards.json + cards_stats.json, in memory and LAST, so
tools/build-cards-db.py and tools/card-mechanics.py see the same facts (review Dec 20 2026, A2-A5). Local files only.

  apply(cards, st) -> {card name: [notes]}   mutates the two raw lists: new cards become synthetic RoyaleAPI rows,
                                             balance changes patch rows, event cards and Mirror get flags
  flags(card)      -> extra fields a builder copies onto its record (event, elixirVariable, est, new)
  python3 tools/card_overrides.py --selftest
"""
import json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__)); DATA = os.path.join(HERE, '..', 'data')
PATH = os.path.join(DATA, 'card-overrides.json')
START = {'Common': 1, 'Rare': 3, 'Epic': 6, 'Legendary': 9, 'Champion': 11}
SCALED = ('hitpoints', 'damage', 'shield_hitpoints', 'damage_special', 'death_damage')   # fields that grow ~10% a level

def load(path=PATH):
    return json.load(open(path)) if os.path.exists(path) else {}

def max_level(ov=None):
    return ((ov if ov is not None else load()).get('levels') or {}).get('max_level', 15)

def camel(name): return 'Ovr' + re.sub(r'[^0-9A-Za-z]', '', name.title())

def curve(st):
    """the game's level curve (Knight HP, L1..L19): Epic P.E.K.K.A and Legendary Ram follow it to 0.2%"""
    return next(c for c in st['characters'] if c.get('name') == 'Knight')['hitpoints_per_level']

def from_l11(v11, rarity, cv, top=19):
    """a level-11 number -> (value at the rarity's first level, per-level array first..top)"""
    s = START.get(rarity, 1)
    arr = [round(v11 * cv[l - 1] / cv[10]) for l in range(s, top + 1)]
    return arr[0], arr

def _unit_row(spec, rarity, cv, label):
    row = {'name': spec['name'], 'name_en': label, 'rarity': rarity, 'deploy_time': 1000, 'override': True}
    for k, v in (spec.get('l11') or {}).items():
        if k in SCALED: row[k], row[k + '_per_level'] = from_l11(v, rarity, cv)
        else: row[k] = v
    for k, v in spec.items():
        if k not in ('name', 'l11', 'count'): row[k] = v
    return row

def apply(cards, st, ov=None):
    ov = load() if ov is None else ov
    if not ov: return {}
    cv = curve(st); touched = {}
    byname = {c['name']: c for c in cards}
    sec = {k: {r.get('name'): r for r in v if isinstance(r, dict)} for k, v in st.items() if isinstance(v, list)}
    note = lambda card, e: touched.setdefault(card, []).append(
        {k: e[k] for k in ('date', 'source', 'est', 'est_fields', 'note') if k in e})
    # 1. new cards: a card row plus synthetic troop / character / spell rows in RoyaleAPI's own shape
    for e in ov.get('new_cards', []):
        if e['name'] in byname: continue                     # RoyaleAPI caught up: its rows win, the override is moot
        sc = camel(e['name'])
        c = {'key': e['key'], 'name': e['name'], 'sc_key': sc, 'elixir': e['elixir'], 'type': e['type'], 'rarity': e['rarity'],
             'arena': e.get('arena', 16), 'id': None, 'is_evolved': False, 'override': 'new', 'est': bool(e.get('est')),
             'description': e.get('note', '')}
        cards.append(c); byname[c['name']] = c
        if e['type'] == 'Troop' and e.get('unit'):
            t = {'name': sc, 'name_en': e['name'], 'key': e['key'], 'rarity': e['rarity'], 'mana_cost': e['elixir'],
                 'summon_character': e['unit']['name'], 'summon_number': e['unit'].get('count', 1), 'override': True}
            st['characters'].append(_unit_row(e['unit'], e['rarity'], cv, e['name']))
            if e.get('second'):
                t['summon_character_second'] = e['second']['name']; t['summon_character_second_count'] = e['second'].get('count', 1)
                st['characters'].append(_unit_row(e['second'], e['rarity'], cv, e['name']))
            st['troop'].append(t)
        elif e['type'] == 'Spell' and e.get('spell'):
            sp = e['spell']; row = {'name': sc, 'name_en': e['name'], 'rarity': e['rarity'], 'override': True}
            for k, v in (sp.get('l11') or {}).items():
                if k in SCALED: row[k], row[k + '_per_level'] = from_l11(v, e['rarity'], cv)
                else: row[k] = v
            for k in ('radius', 'hits_air', 'hits_ground', 'crown_tower_damage_percent'):
                if k in sp: row[k] = sp[k]
            st['spell'].append(row)
        note(e['name'], e)
    # 2. balance changes: card fields, then row fields (set as is) and level-11 numbers (scale the whole level array)
    for e in ov.get('changes', []):
        c = byname.get(e['card'])
        if not c: raise SystemExit(f"card-overrides: change for unknown card {e['card']!r}")
        c.update(e.get('card_set') or {})
        for r in e.get('rows', []):
            row = sec.get(r['section'], {}).get(r['name'])
            if row is None: raise SystemExit(f"card-overrides: no {r['section']} row {r['name']!r} for {e['card']}")
            row.update(r.get('set') or {})
            for k, v in (r.get('l11') or {}).items():
                arr = row.get(k + '_per_level'); s = START.get(row.get('rarity'), 1)
                cur = arr[11 - s] if arr and 0 <= 11 - s < len(arr) else row.get(k)
                f = v / cur
                if arr: row[k + '_per_level'] = [round(x * f) for x in arr]
                if row.get(k): row[k] = round(row[k] * f)
        c['override'] = c.get('override') or 'changed'; c['est'] = c.get('est') or bool(e.get('est'))
        note(e['card'], e)
    # 3. event cards and variable elixir
    ev = ov.get('event_cards') or {}
    for n in ev.get('names', []):
        if n in byname: byname[n]['event'] = True; note(n, ev)
    for n, e in (ov.get('variable_elixir') or {}).items():
        if n in byname: byname[n]['elixir'] = e['elixir']; byname[n]['elixir_variable'] = e.get('rule', True); note(n, e)
    return touched

def flags(c):
    """fields a builder copies onto its record"""
    out = {}
    if c.get('event'): out['event'] = True
    if c.get('elixir_variable'): out['elixirVariable'] = True
    if c.get('override') == 'new': out['new'] = True
    if c.get('est'): out['est'] = True
    return out

def selftest():
    ok = True
    def chk(name, got, want):
        nonlocal ok; good = got == want; ok &= good; print('ok  ' if good else 'FAIL', name, got, '(want', want, ')')
    RA = os.path.join(DATA, 'royaleapi')
    cards = json.load(open(os.path.join(RA, 'cards.json'))); st = json.load(open(os.path.join(RA, 'cards_stats.json')))
    t = apply(cards, st)
    by = {c['name']: c for c in cards}; ch = {c['name']: c for c in st['characters']}; bl = {c['name']: c for c in st['building']}
    chk('15 new cards', sum(1 for c in cards if c.get('override') == 'new'), 15)
    chk('Goblin Hut elixir', by['Goblin Hut']['elixir'], 4)
    chk('P.E.K.K.A L11 HP', ch['Pekka']['hitpoints_per_level'][5], 3891)
    chk('P.E.K.K.A L11 damage', ch['Pekka']['damage_per_level'][5], 867)
    chk('Ram L11 HP', ch['Ram']['hitpoints_per_level'][2], 1861)
    chk('Ram keeps 1.8 s', ch['Ram']['hit_speed'], 1800)
    chk('Rider bola 1.0 s', ch['RamRider']['hit_speed'], 1000)
    chk('Bowler speed', ch['Bowler']['speed'], 60)
    chk('Furnace spawn', bl['FirespiritHut']['spawn_pause_time'], 6000)
    rg = ch['RuneGiant']
    chk('Rune Giant L11 HP from its L6 row', rg['hitpoints_per_level'][11 - 6], 2803)
    chk('Rune Giant L6 HP', rg['hitpoints'], round(2803 * 1104 / 1766))
    chk('Mirror elixir variable', (by['Mirror']['elixir'], bool(by['Mirror'].get('elixir_variable'))), (4, True))
    chk('Raging Prince is an event card', by['Raging Prince'].get('event'), True)
    chk('11 event cards', sum(1 for c in cards if c.get('event')), 11)
    chk('Goblin Hut noted', 'Goblin Hut' in t, True)
    return ok

if __name__ == '__main__' and '--selftest' in sys.argv:
    sys.exit(0 if selftest() else 1)
