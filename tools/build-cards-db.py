#!/usr/bin/env python3
"""Build data/cards-db.json: one plain record per Clash Royale card, from RoyaleAPI's public cr-api-data
(data/royaleapi/cards.json + cards_stats.json). Run with --fetch to download those two files first,
and --art to also fetch every card picture into data/card-art/ (for hand-card templates). Without those flags it reads
local files only. data/card-overrides.json is merged LAST (tools/card_overrides.py): the 15 cards newer than the 2023
snapshot, balance changes since, event cards ("event": true) and Mirror's variable elixir ("elixirVariable": true).
hasEvo / hasHero come from Supercell's data/api/cards.json (iconUrls evolutionMedium / heroMedium).
Stats are each rarity's FIRST-level values (Common 1, Rare 3, Epic 6, Legendary 9, Champion 11; the game adds ~10% HP and
damage per level); speed is tiles/min, range in tiles. Check the result with tools/card-check.py."""
import json, os, sys, urllib.request
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__))); import card_overrides
HERE = os.path.dirname(os.path.abspath(__file__)); DATA = os.path.join(HERE, '..', 'data'); RA = os.path.join(DATA, 'royaleapi')
BASE = 'https://raw.githubusercontent.com/RoyaleAPI/cr-api-data/master/docs/json/'
ART = 'https://raw.githubusercontent.com/RoyaleAPI/cr-api-assets/master/cards-150/'
if '--fetch' in sys.argv:
    os.makedirs(RA, exist_ok=True)
    for f in ('cards.json', 'cards_stats.json'): urllib.request.urlretrieve(BASE + f, os.path.join(RA, f))
cards = json.load(open(os.path.join(RA, 'cards.json'))); st = json.load(open(os.path.join(RA, 'cards_stats.json')))
card_overrides.apply(cards, st)                     # merged last: new cards, balance changes, event cards, Mirror
API = {c['name']: c for c in json.load(open(os.path.join(DATA, 'api', 'cards.json')))['items']}
by = lambda sec: {c.get('name_en') or c['name']: c for c in st[sec]} | {c['name']: c for c in st[sec]}
chars, troops, builds, spells, projs = by('characters'), by('troop'), by('building'), by('spell'), by('projectile')
SPEED = {45: 'slow', 60: 'medium', 90: 'fast', 120: 'very fast'}
BUFFS = {b['name']: b for b in st['character_buff']}
# Spell facts the public rows leave out or hide (Dec 20 2026, outbox/2026-12-20-card-mechanics.md):
ROLLERS = {'Log': 'LogProjectileRolling', 'BarbLog': 'BarbLogProjectileRolling'}   # the Log / Barbarian Barrel roll a projectile
SPELL_FIX = {
    'Arrows': {'waves': 3, 'radius': 4.0},                                 # 3 volleys over a 4-tile circle
    'The Log': {'hitsAir': False, 'hitsGround': True},                     # 240 at its first level (L9), 290 at L11; ground only
    'Barbarian Barrel': {'hitsAir': False, 'hitsGround': True},            # 151 at L6, 241 at L11; ground only
    'Royal Delivery': {'deathDamage': 'RoyalDelivery', 'hitsAir': False, 'hitsGround': True},   # the crate's landing hit
}
NO_DAMAGE = {'Tornado'}   # pulls; its 1 s tick (178 at L11) would make it look like a small damage spell
def unit_stats(u):
    if not u: return {}
    hp, dmg, hs = u.get('hitpoints') or 0, u.get('damage') or 0, u.get('hit_speed') or 0
    if not dmg and u.get('projectile') in projs: dmg = projs[u['projectile']].get('damage') or 0
    return {k: v for k, v in {
        'hp': hp, 'damage': dmg, 'hitSpeed': hs / 1000 if hs else None, 'dps': round(dmg * 1000 / hs) if hs and dmg else None,
        'speed': u.get('speed'), 'speedName': SPEED.get(u.get('speed')), 'range': (u.get('range') or 0) / 1000,
        'air': bool(u.get('flying_height')), 'hitsAir': bool(u.get('attacks_air')), 'hitsGround': bool(u.get('attacks_ground')),
        'buildingsOnly': bool(u.get('target_only_buildings')), 'splash': bool(u.get('area_damage_radius') or (projs.get(u.get('projectile')) or {}).get('radius')),   # Bomber, Wizard: splash is on the projectile
        'deathSpawn': u.get('death_spawn_character'), 'spawns': u.get('spawn_character'), 'lifeTime': (u.get('life_time') or 0) / 1000 or None,
    }.items() if v not in (None, '', 0) or k in ('air', 'hitsAir', 'hitsGround')}
out = []
for c in cards:
    if c.get('is_evolved'): continue
    sc = c['sc_key']; r = {'name': c['name'], 'key': c['key'], 'elixir': c['elixir'], 'type': c['type'], 'rarity': c['rarity'], 'arena': c['arena']}
    t = troops.get(sc) or troops.get(c['name'])
    if c['type'] == 'Troop' and t:
        u = chars.get(t.get('summon_character')); r['unit'] = t.get('summon_character'); r['count'] = t.get('summon_number') or 1
        r |= unit_stats(u)
        if t.get('summon_character_second'):
            r['second'] = t['summon_character_second']; r['secondCount'] = t.get('summon_character_second_count') or 1
    elif c['type'] == 'Building':
        r |= unit_stats(builds.get(sc) or builds.get(c['name'])); r['count'] = 1
    elif c['type'] == 'Spell':
        s = spells.get(sc) or spells.get(c['name']) or {}
        p = projs.get((t or {}).get('projectile')) or projs.get(s.get('projectile')) or projs.get(sc + 'Spell') \
            or projs.get(ROLLERS.get(sc, '')) or {}
        m = SPELL_FIX.get(c['name'], {})
        # Arrows: RoyaleAPI's ArrowsSpell row is ONE volley (48 at L1, radius 1.4 per arrow) and no row carries the
        # wave count (the old lookup under `troops` never found one); the card drops 3 volleys over a 4-tile circle
        # (card text; tools/card-mechanics.py MANUAL): 144 at L1, 366 at L11.
        waves = m.get('waves') or (t or {}).get('projectile_waves') or s.get('projectile_waves') or 1
        r['radius'] = m.get('radius') or ((s.get('radius') or p.get('radius') or p.get('projectile_radius') or 0) / 1000) or None
        dmg = s.get('damage') or p.get('damage')
        b = BUFFS.get(s.get('buff') or '') or {}
        if not dmg and b.get('damage_per_second') and s.get('life_duration', 0) > 1:
            # damage over time (Poison 8 s, Earthquake 3 s): the whole cast, as if it landed at once
            dmg = round(b['damage_per_second'] * s['life_duration'] / 1000); r['damageOverS'] = s['life_duration'] / 1000
        if not dmg and m.get('deathDamage'):
            bd = builds.get(m['deathDamage']) or {}; dmg = bd.get('death_damage'); r['radius'] = (bd.get('death_damage_radius') or 0) / 1000 or r['radius']
        if c['name'] in NO_DAMAGE: dmg = None        # utility spells: their tick is not what they are for
        r['damage'] = dmg * waves if dmg else None
        if waves > 1: r['waves'] = waves
        r['hitsAir'] = bool(s.get('hits_air') or p.get('aoe_to_air')); r['hitsGround'] = bool(s.get('hits_ground') or p.get('aoe_to_ground'))
        if 'hitsAir' in m: r['hitsAir'] = m['hitsAir']
        if 'hitsGround' in m: r['hitsGround'] = m['hitsGround']
        if p.get('projectile_range'): r['rollLength'] = p['projectile_range'] / 1000
        r['spawns'] = s.get('spawn_character') or p.get('spawn_character') or (t or {}).get('summon_character')
        r = {k: v for k, v in r.items() if v is not None}
    # plain tags the BRAIN uses
    tags = []
    hp, n = r.get('hp', 0), r.get('count', 1)
    if c['type'] == 'Spell': tags.append('spell')
    if c['type'] == 'Building': tags.append('building')
    if r.get('air'): tags.append('air')
    elif c['type'] == 'Troop': tags.append('ground')
    if c['type'] == 'Troop' and n == 1 and hp >= 1200: tags.append('tank')
    if c['type'] == 'Troop' and n >= 3 and hp and hp < 350: tags.append('swarm')
    if r.get('buildingsOnly'): tags.append('win-condition')
    if r.get('hitsAir'): tags.append('anti-air')
    if r.get('splash'): tags.append('splash')
    if r.get('spawns'): tags.append('spawner')
    if c['type'] == 'Troop' and hp and hp < 300 and n <= 2: tags.append('fragile')
    if c.get('event'): tags.append('event')
    r['tags'] = tags
    r |= card_overrides.flags(c)
    icons = (API.get(c['name']) or {}).get('iconUrls') or {}
    if 'evolutionMedium' in icons: r['hasEvo'] = True
    if 'heroMedium' in icons: r['hasHero'] = True
    out.append(r)
json.dump(out, open(os.path.join(DATA, 'cards-db.json'), 'w'), indent=1)
print(f'{len(out)} cards -> data/cards-db.json')
if '--art' in sys.argv:
    d = os.path.join(DATA, 'card-art'); os.makedirs(d, exist_ok=True); n = 0
    for r in out:
        f = os.path.join(d, r['key'] + '.png')
        if os.path.exists(f): continue
        try: urllib.request.urlretrieve(ART + r['key'] + '.png', f); n += 1
        except Exception as e: print('no art for', r['key'], e)
    print(f'{n} pictures -> data/card-art/')
