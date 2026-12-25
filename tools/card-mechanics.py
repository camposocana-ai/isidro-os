#!/usr/bin/env python3
"""Card mechanics for the cr-eye BRAIN: one record per Clash Royale card plus the combat physics derived from it.

Reads only public data: RoyaleAPI's cr-api-data (data/royaleapi/cards.json + cards_stats.json; refresh with
`tools/build-cards-db.py --fetch`) and the arena grid in data/arena-tactics.json. Nothing is read from the game app.
data/card-overrides.json is merged LAST (tools/card_overrides.py, same merge as build-cards-db.py): the 15 cards newer
than the 2023 snapshot, balance changes since, event cards, Mirror's variable elixir, and level 16 (towers 4858 / 7728
read in our replays). Records touched by it carry "overrides" (date, source, est) and "est": true for estimates.

  python3 tools/card-mechanics.py            # writes data/card-mechanics.json, prints a summary
  python3 tools/card-mechanics.py --audit    # also checks data/counters.json against the numbers, prints flags
  python3 tools/card-mechanics.py --selftest # checks known values (Knight L11 1766 HP, tower table, Arrows kills...)

Units: tiles (the arena is 18 x 32), seconds, levels in today's 1-16 system (Common starts at 1, Rare 3, Epic 6,
Legendary 9, Champion 11). The data's per-level arrays start at the card's first level. Speed in the data is tiles per
minute (60 = 1 tile/s): checked against our own match logs (Giant 0.77, Knight 0.98, Archers 0.95 tiles/s measured).
Ref px use the measured grid: x = 166 + 35.06*X, y = 1088 - 28.38*Y (X from the left wall, Y from MY back wall).
"""
import json, math, os, re, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__))); import card_overrides

HERE = os.path.dirname(os.path.abspath(__file__)); HOME = os.path.join(HERE, '..'); DATA = os.path.join(HOME, 'data')
RA = os.path.join(DATA, 'royaleapi')
START = {'Common': 1, 'Rare': 3, 'Epic': 6, 'Legendary': 9, 'Champion': 11}
L = 11                                   # tournament standard
PX_X, PX_Y = 35.06, 28.38
norm = lambda s: re.sub(r'[^0-9a-z]', '', (s or '').lower())
SRC_RA = 'RoyaleAPI cr-api-data cards_stats.json (public, github.com/RoyaleAPI/cr-api-data)'
SRC_LOG = 'cr-eye match logs (matches/*.jsonl): tower HP read off the screen / walking speeds measured'
SRC_CARD = 'Clash Royale in-game card text (as noted in data/arena-tactics.md)'

# Crown towers. RoyaleAPI's per-level arrays for towers use the card curve and are too high from level 2 on
# (L11 3584 vs 3052 in the game). This table is the game's; our logs read exactly 1750 (L4), 1890 (L5), 2030 (L6),
# 2184 (L7) and 4424 (L15) as full tower HP, which matches it. Damage: same community table (L14 144 matches RoyaleAPI's
# King-14 blog); not read off the screen, so treat damage as +-5%.
PRINCESS_HP = [1400, 1512, 1624, 1750, 1890, 2030, 2184, 2352, 2534, 2786, 3052, 3346, 3668, 4032, 4424]
PRINCESS_DMG = [50, 54, 58, 62, 67, 72, 78, 84, 90, 99, 109, 119, 131, 144, 158]
KING_HP = [2400, 2568, 2736, 2904, 3096, 3312, 3528, 3768, 4008, 4392, 4824, 5304, 5832, 6408, 7032]
# Level 16 (card-overrides.json "levels"): Princess 4858 and King 7728 are full towers read in our Ultimate Champion
# replays; Princess damage 174 is one ~10% step (est).
OV = card_overrides.load(); MAXL = card_overrides.max_level(OV)
_lv = OV.get('levels') or {}
for _arr, _k in ((PRINCESS_HP, 'princess_hp_l16'), (PRINCESS_DMG, 'princess_damage_l16'), (KING_HP, 'king_hp_l16')):
    if _k in _lv and len(_arr) == 15: _arr.append(_lv[_k]['value'])
TOWERS = {'princess': {'tile': [[3.5, 6.5], [14.5, 6.5]], 'range': 7.5, 'hit_speed': 0.8, 'radius': 1.0},
          'king': {'tile': [9.0, 3.0], 'range': 7.0, 'hit_speed': 1.0, 'radius': 1.4}}
LEFT_T, RIGHT_T, KING_T = (3.5, 6.5), (14.5, 6.5), (9.0, 3.0)

# Facts the public data leaves out, each with its source.
MANUAL = {
    'Arrows': {'waves': 3, 'radius': 4.0, 'note': 'RoyaleAPI stores one volley (48 at L1, radius 1.4 per arrow); the '
               'card drops 3 volleys over a 4-tile circle', 'source': SRC_CARD},
}

def px(X, Y): return [round(166 + PX_X * X), round(1088 - PX_Y * Y)]
def dist(a, b): return math.hypot(a[0] - b[0], a[1] - b[1])

# ---------------------------------------------------------------- data
def load():
    st = json.load(open(os.path.join(RA, 'cards_stats.json'))); cards = json.load(open(os.path.join(RA, 'cards.json')))
    touched = card_overrides.apply(cards, st, OV)          # merged last
    idx = {sec: {c['name']: c for c in st[sec] if c.get('name')} for sec in st}
    return cards, idx, touched

CARDS, IDX, TOUCHED = load()
CH, BL, SP, PR, TR, BUFF = (IDX[k] for k in ('characters', 'building', 'spell', 'projectile', 'troop', 'character_buff'))
CURVE = CH['Knight']['hitpoints_per_level']           # common curve, used when an array is missing

def at(arr, rarity, lvl, base=None):
    """Value at card level lvl from an array that starts at the rarity's first level."""
    s = START.get(rarity, 1); i = lvl - s
    if arr and 0 <= i < len(arr): return arr[i]
    if base:                                          # no array: scale the base by the common curve
        return round(base * CURVE[min(lvl - 1, len(CURVE) - 1)] / CURVE[s - 1])
    return None

def proj_damage(pname, lvl):
    p = PR.get(pname or '')
    if not p: return None, None
    return at(p.get('damage_per_level'), p.get('rarity'), lvl, p.get('damage')), p

def unit(name, lvl=L, sec=None):
    """Mechanics of one unit (character or building) at a card level."""
    c = (sec or CH).get(name) or CH.get(name) or BL.get(name)
    if not c: return None
    r = c.get('rarity') or 'Common'
    hp = at(c.get('hitpoints_per_level'), r, lvl, c.get('hitpoints'))
    dmg = at(c.get('damage_per_level'), r, lvl, c.get('damage')) if c.get('damage') else None
    p = None
    if not dmg and c.get('projectile'):
        dmg, p = proj_damage(c['projectile'], lvl)
        if not dmg and c['projectile'].endswith('Deco'):          # Princess: the real arrow is PrincessProjectile
            dmg, p = proj_damage(c['projectile'][:-4], lvl)
    hs = (c.get('hit_speed') or 0) / 1000
    rec = {'unit': name, 'rarity': r, 'hp': hp}
    if c.get('shield_hitpoints'):
        rec['shield'] = at(None, r, lvl, c['shield_hitpoints'])
    if dmg:
        rec |= {'damage': dmg, 'hit_speed_s': hs, 'first_hit_s': (c.get('load_time') or 0) / 1000,
                'dps': round(dmg / hs) if hs else None}
    tgt = 'buildings' if c.get('target_only_buildings') else ('troops+buildings')
    hits = [k for k, f in (('ground', 'attacks_ground'), ('air', 'attacks_air')) if c.get(f)]
    if dmg or c.get('projectile'): rec['targets'] = tgt + ' (' + ('+'.join(hits) or 'ground') + ')'
    if c.get('range'): rec['range'] = c['range'] / 1000
    if c.get('minimum_range'): rec['min_range'] = c['minimum_range'] / 1000
    if c.get('sight_range'): rec['sight'] = c['sight_range'] / 1000
    if c.get('speed'):
        v = c['speed'] / 60
        rec |= {'speed_raw': c['speed'], 'tiles_per_s': round(v, 3), 'px_per_s_down': round(v * PX_Y, 1),
                'px_per_s_across': round(v * PX_X, 1)}
    rec['deploy_s'] = (c.get('deploy_time') or 1000) / 1000
    if c.get('collision_radius'): rec['radius'] = c['collision_radius'] / 1000
    if c.get('mass'): rec['mass'] = c['mass']
    rec['flying'] = bool(c.get('flying_height'))
    splash = (c.get('area_damage_radius') or 0) / 1000
    if p and p.get('radius'): splash = splash or p['radius'] / 1000
    if splash > 0.1: rec['splash_radius'] = splash
    if p:
        if p.get('pushback'): rec['knockback'] = p['pushback'] / 1000
        if p.get('target_buff'): rec['on_hit'] = buff_info(p['target_buff'], p.get('buff_time'))
    if c.get('buff_on_damage'): rec['on_hit'] = buff_info(c['buff_on_damage'], c.get('buff_on_damage_time'))
    if c.get('attack_push_back'): rec['knockback'] = c['attack_push_back'] / 1000
    if c.get('multiple_targets'): rec['targets_at_once'] = c['multiple_targets']
    if c.get('charge_range'):
        rec['charge'] = {'damage': at(None, r, lvl, c.get('damage_special')), 'speed_mult': (c.get('charge_speed_multiplier') or 0) / 100,
                         'charge_range_raw': c['charge_range'],
                         'resets_on': 'stun (Zap, Electro Spirit/Wizard), freeze, knockback (Log, Fireball, Snowball), '
                                      'or a troop in its face before it runs up'}
    if c.get('dash_damage'):
        rec['dash'] = {'damage': at(None, r, lvl, c['dash_damage']), 'min_range': c.get('dash_min_range', 0) / 1000,
                       'max_range': c.get('dash_max_range', 0) / 1000, 'immune_s': (c.get('dash_immune_to_damage_time') or 0) / 1000}
    if c.get('variable_damage2'):
        rec['ramp'] = {'stage_damage': [dmg, at(None, r, lvl, c['variable_damage2']), at(None, r, lvl, c['variable_damage3'])],
                       'stage_s': [(c.get('variable_damage_time1') or 0) / 1000, (c.get('variable_damage_time2') or 0) / 1000],
                       'resets_on': 'retarget, stun (Zap, Electro Spirit/Wizard), freeze'}
    if c.get('death_damage'):
        rec['death_damage'] = {'damage': at(None, r, lvl, c['death_damage']), 'radius': (c.get('death_damage_radius') or 0) / 1000}
    ds = c.get('death_spawn_character')
    if ds:
        b = BL.get(ds)
        if b and b.get('death_damage'):         # Balloon / Giant Skeleton / Bomb Tower bombs
            rec['death_damage'] = {'damage': at(None, b.get('rarity'), lvl, b['death_damage']),
                                   'radius': (b.get('death_damage_radius') or 0) / 1000,
                                   'via': ds}
        else:
            rec['death_spawn'] = {'unit': ds, 'count': c.get('death_spawn_count') or 1}
    if c.get('spawn_character'):
        rec['spawns'] = {'unit': c['spawn_character'], 'number': c.get('spawn_number') or 1,
                         'every_s': ((c.get('spawn_pause_time') or 0) + (c.get('spawn_interval') or 0) * max(0, (c.get('spawn_number') or 1) - 1)) / 1000,
                         'first_after_s': (c.get('spawn_start_time') or 0) / 1000}
    if c.get('kamikaze'): rec['kamikaze'] = True
    if c.get('jump_enabled'): rec['jumps_river'] = True
    if c.get('life_time'):
        rec['lifetime_s'] = c['life_time'] / 1000
        if hp: rec['decay_hp_per_s'] = round(hp / (c['life_time'] / 1000), 1)
    if c.get('reflected_attack_damage'):
        rec['reflect'] = {'damage': at(None, r, lvl, c['reflected_attack_damage']), 'radius': c['reflected_attack_radius'] / 1000}
    if c.get('mana_on_death_for_opponent'): rec['gives_opponent_elixir'] = c['mana_on_death_for_opponent'] / 1000
    if c.get('spawn_area_object'):
        a = SP.get(c['spawn_area_object'])
        if a and a.get('damage'):
            rec['deploy_damage'] = {'damage': at(a.get('damage_per_level'), a.get('rarity'), lvl, a['damage']), 'radius': a['radius'] / 1000,
                                    'stun_s': (a.get('buff_time') or 0) / 1000 if a.get('buff') else 0}
    if c.get('dash_min_range') and name == 'MegaKnight':
        rec['deploy_damage'] = {'note': 'lands with splash and jumps 3.5-5 tiles onto targets'}
    return rec

def buff_info(b, t):
    x = BUFF.get(b) or {}
    out = {'buff': b, 'seconds': (t or 0) / 1000}
    if x.get('speed_multiplier'): out['move_speed_pct'] = x['speed_multiplier']
    if x.get('hit_speed_multiplier'): out['hit_speed_pct'] = x['hit_speed_multiplier']
    if b in ('ZapFreeze', 'Freeze'): out['effect'] = 'stun: stops it and resets charges, Inferno ramps, Sparky charge'
    return out

def levels(name, field='hitpoints'):
    c = CH.get(name) or BL.get(name)
    if not c: return None
    r = c.get('rarity'); s = START.get(r, 1)
    arr = c.get(field + '_per_level')
    if not arr and field == 'damage' and c.get('projectile'):
        p = PR.get(c['projectile']) or {}; arr = p.get('damage_per_level')
    if not arr: return None
    return {'from_level': s, 'values': arr[:MAXL + 1 - s]}

# ---------------------------------------------------------------- spells
def spell(card, sc, lvl=L):
    m = MANUAL.get(card['name'], {})
    s = SP.get(sc) or {}
    p = PR.get(sc + 'Spell') or PR.get({'Log': 'LogProjectileRolling', 'BarbLog': 'BarbLogProjectileRolling',
                                       'Snowball': 'SnowballSpell'}.get(sc, '')) or {}
    rar = card['rarity']; rec = {}
    dmg = None
    if p.get('damage'): dmg = at(p.get('damage_per_level'), p.get('rarity') or rar, lvl, p['damage'])
    elif s.get('damage'): dmg = at(s.get('damage_per_level'), s.get('rarity') or rar, lvl, s['damage'])
    waves = m.get('waves', 1)
    if dmg: rec['damage'] = dmg * waves; rec['damage_per_wave'] = dmg if waves > 1 else None; rec['waves'] = waves if waves > 1 else None
    rad = m.get('radius') or ((s.get('radius') or p.get('radius') or 0) / 1000) or None
    if rad: rec['radius'] = rad
    if p.get('projectile_range'): rec['roll_length'] = p['projectile_range'] / 1000; rec['width'] = 'about 3.9 tiles (card text)' if sc == 'Log' else None
    ct = p.get('crown_tower_damage_percent') or s.get('crown_tower_damage_percent')
    if ct and rec.get('damage'): rec['tower_damage'] = round(rec['damage'] * (100 + ct) / 100); rec['tower_pct'] = 100 + ct
    pb = p.get('pushback') or s.get('pushback')
    if pb: rec['knockback'] = pb / 1000
    b = s.get('buff') or p.get('target_buff')
    if b:
        bi = buff_info(b, s.get('buff_time') or p.get('buff_time'))
        bb = BUFF.get(b) or {}
        if bb.get('damage_per_second'):
            dur = (s.get('life_duration') or 0) / 1000
            dps = at(None, rar, lvl, bb['damage_per_second']); bi['dps'] = dps
            if dur: rec['damage'] = round(dps * dur); rec['damage_over_s'] = dur
            if bb.get('building_damage_percent'): bi['building_pct'] = 100 + bb['building_damage_percent']
            if bb.get('crown_tower_damage_percent'): rec['tower_pct'] = 100 + bb['crown_tower_damage_percent']
        rec['effect'] = bi
    if s.get('life_duration') and s['life_duration'] > 1: rec['duration_s'] = s['life_duration'] / 1000
    air = s.get('hits_air') if s else p.get('aoe_to_air'); gnd = s.get('hits_ground') if s else p.get('aoe_to_ground')
    rec['hits'] = '+'.join(k for k, f in (('ground', gnd), ('air', air)) if f) or None
    if sc in ('Log', 'BarbLog'): rec['hits'] = 'ground'
    spawn = s.get('spawn_character') or p.get('spawn_character')
    if spawn: rec['spawns'] = {'unit': spawn, 'count': p.get('spawn_character_count') or s.get('spawn_max_count') or None}
    if m: rec['fixed_from_card'] = m['note']
    if not rec.get('damage') and card['name'] not in ('Rage', 'Clone', 'Mirror', 'Heal Spirit', 'Tornado', 'Goblin Barrel', 'Graveyard'):
        rec['missing'] = 'damage not in the public data'
    return {k: v for k, v in rec.items() if v is not None}

# ---------------------------------------------------------------- per card
def card_record(c):
    sc = c['sc_key']; rec = {'name': c['name'], 'key': c['key'], 'elixir': c['elixir'], 'type': c['type'],
                             'rarity': c['rarity'], 'arena': c['arena'], 'first_level': START.get(c['rarity'], 1)}
    src = [SRC_RA]
    if c['type'] == 'Troop':
        t = TR.get(sc) or {}
        main = t.get('summon_character') or sc
        n = t.get('summon_number') or 1
        u = unit(main)
        rec['units'] = [dict(u or {'unit': main}, count=n)]
        if t.get('summon_character_second'):
            u2 = unit(t['summon_character_second'])
            rec['units'].append(dict(u2 or {'unit': t['summon_character_second']}, count=t.get('summon_character_second_count') or 1))
        rec['hp_by_level'] = levels(main); rec['damage_by_level'] = levels(main, 'damage')
        if sc == 'Heal':
            rec['units'] = [dict(unit('HealSpirit') or {}, count=1)]
    elif c['type'] == 'Building':
        b = BL.get(sc) or BL.get(sc.replace(' ', ''))
        u = unit(b['name'], sec=BL) if b else None
        rec['units'] = [dict(u or {'unit': sc}, count=1)]
        if b: rec['hp_by_level'] = levels(b['name'])
        if u and u.get('spawns'):
            su = unit(u['spawns']['unit'])
            if su: rec['spawned_unit'] = su
        if sc == 'GoblinCage': rec['death_spawn_unit'] = unit('GoblinBrawler')
    else:
        rec['spell'] = spell(c, sc)
        if sc == 'GoblinBarrel': rec['spell']['spawns'] = {'unit': 'Goblin', 'count': 3}; rec['spawned_unit'] = unit('Goblin')
        if sc == 'Graveyard': rec['spawned_unit'] = unit('Skeleton')
        if sc == 'BarbLog': rec['spawned_unit'] = unit('Barbarian')
        if c['name'] in MANUAL: src.append(MANUAL[c['name']]['source'])
    if c['type'] != 'Spell':
        u0 = (rec.get('units') or [{}])[0]
        rec['total_hp'] = sum((x.get('hp') or 0) * x.get('count', 1) for x in rec['units'])
        rec['tags'] = tags(rec, u0)
    rec['level_note'] = (f"stats at level {L}; every level adds ~10% HP and damage (exact arrays in hp_by_level). Equal "
                         f"levels keep the same kill/no-kill results; one level up flips results within ~10%.")
    if c['name'] in TOUCHED:
        rec['overrides'] = TOUCHED[c['name']]
        src += ['data/card-overrides.json: ' + o['source'] for o in TOUCHED[c['name']] if o.get('source')]
        if c.get('override') == 'new': src.remove(SRC_RA)
    rec |= card_overrides.flags(c)
    if c.get('elixir_variable'): rec['elixir_rule'] = c['elixir_variable']
    rec['sources'] = src
    return rec

def tags(rec, u):
    t = []
    if u.get('flying'): t.append('air')
    elif rec['type'] == 'Troop': t.append('ground')
    if (u.get('targets') or '').startswith('buildings'): t.append('buildings-only')
    if u.get('splash_radius'): t.append('splash')
    if u.get('charge'): t.append('charge')
    if u.get('dash'): t.append('dash')
    if u.get('ramp'): t.append('ramp')
    if (u.get('on_hit') or {}).get('buff') in ('ZapFreeze', 'Freeze'): t.append('stun')
    if u.get('death_damage'): t.append('death-damage')
    if u.get('death_spawn'): t.append('death-spawn')
    if u.get('spawns'): t.append('spawner')
    if u.get('jumps_river'): t.append('jumps-river')
    n = sum(x.get('count', 1) for x in rec['units'])
    if n >= 3 and (u.get('hp') or 0) < 400: t.append('swarm')
    if rec['type'] == 'Troop' and n == 1 and (u.get('hp') or 0) >= 3000: t.append('tank')
    if (u.get('range') or 0) >= 4 and u.get('damage'): t.append('ranged')
    return t

# ---------------------------------------------------------------- derived: kill table
def small_targets():
    out = []
    for c in CARDS:
        if c.get('is_evolved') or c['type'] == 'Spell': continue
        t = TR.get(c['sc_key']) or {}
        for nm in filter(None, [t.get('summon_character'), t.get('summon_character_second')]):
            u = CH.get(nm)
            if u and u.get('hitpoints') and (at(u.get('hitpoints_per_level'), u['rarity'], L, u.get('hitpoints')) or 0) <= 1000:
                out.append((c['name'], nm))
    for nm, card in (('GoblinBrawler', 'Goblin Cage (brawler)'), ('LavaPups', 'Lava Hound (pups)'), ('Golemite', 'Golem (golemites)')):
        out.append((card, nm))
    seen, res = set(), []
    for card, nm in out:
        if nm not in seen: seen.add(nm); res.append((card, nm))
    return res

def hp_at(nm, lvl):
    u = CH.get(nm); return at(u.get('hitpoints_per_level'), u['rarity'], lvl, u.get('hitpoints')) + (at(None, u['rarity'], lvl, u.get('shield_hitpoints')) if u.get('shield_hitpoints') else 0)

DAMAGERS = {  # name -> function(level) -> (damage per hit to small units, hits air, note)
    'Arrows': lambda l: (3 * at(PR['ArrowsSpell']['damage_per_level'], 'Common', l), True, '3 volleys; a unit must stay inside all 3'),
    'Zap': lambda l: (at(SP['Zap']['damage_per_level'], 'Common', l), True, 'also stuns 0.5 s'),
    'The Log': lambda l: (at(PR['LogProjectileRolling']['damage_per_level'], 'Legendary', l), False, 'ground only, knockback'),
    'Giant Snowball': lambda l: (at(PR['SnowballSpell']['damage_per_level'], 'Common', l), True, 'slow 2.5 s, knockback'),
    'Barbarian Barrel': lambda l: (at(PR['BarbLogProjectileRolling']['damage_per_level'], 'Epic', l), False, 'ground only, leaves a Barbarian'),
    'Fireball': lambda l: (at(PR['FireballSpell']['damage_per_level'], 'Rare', l), True, 'knockback'),
    'Rocket': lambda l: (at(PR['RocketSpell']['damage_per_level'], 'Rare', l), True, ''),
    'Fire Spirit': lambda l: (at(PR['FireSpiritsProjectile']['damage_per_level'], 'Common', l), True, 'splash 2.3'),
    'Ice Spirit': lambda l: (at(PR['IceSpiritsProjectile']['damage_per_level'], 'Common', l), True, 'freeze 1.2 s'),
    'Electro Spirit': lambda l: (at(PR['ElectroSpiritProjectile']['damage_per_level'], 'Common', l), True, 'chains, stun'),
    'Bomber (1 bomb)': lambda l: (at(PR['BombSkeletonProjectile']['damage_per_level'], 'Common', l), False, 'splash 1.5'),
    'Wizard (1 shot)': lambda l: (at(PR['chr_wizardProjectile']['damage_per_level'], 'Rare', l), True, 'splash 1.5'),
    'Baby Dragon (1 shot)': lambda l: (at(PR['BabyDragonProjectile']['damage_per_level'], 'Epic', l), True, 'splash 1.2'),
    'Valkyrie (1 swing)': lambda l: (at(CH['Valkyrie']['damage_per_level'], 'Rare', l), False, 'splash 2.0 all round'),
    'Musketeer (1 shot)': lambda l: (at(PR['MusketeerProjectile']['damage_per_level'], 'Rare', l), True, 'single target'),
    'Knight (1 swing)': lambda l: (at(CH['Knight']['damage_per_level'], 'Common', l), False, 'single target'),
    'Mini P.E.K.K.A (1 hit)': lambda l: (at(CH['MiniPekka']['damage_per_level'], 'Rare', l), False, 'single target'),
    'Archer (1 arrow)': lambda l: (at(PR['ArcherArrow']['damage_per_level'], 'Common', l), True, 'single target, 2 archers'),
    'Spear Goblin (1 spear)': lambda l: (at(PR['SpearGoblinProjectile']['damage_per_level'], 'Common', l), True, 'single target, 3 goblins'),
    'Minion (1 spit)': lambda l: (at(PR['MinionSpit']['damage_per_level'], 'Common', l), True, 'single target, 3 minions'),
    'Princess Tower (1 shot)': lambda l: (PRINCESS_DMG[l - 1], True, 'every 0.8 s'),
}

def kill_table(our_levels=None, enemy_level=6):
    rows = []
    for card, nm in small_targets():
        u = CH[nm]; air = bool(u.get('flying_height'))
        row = {'target': card, 'unit': nm, 'air': air, 'hp_L11': hp_at(nm, L), 'kills_L11': {}, 'margin_levels': {}}
        for dn, f in DAMAGERS.items():
            d, ha, _ = f(L)
            if air and not ha: continue
            row['kills_L11'][dn] = d >= row['hp_L11']
            # how many levels ABOVE the damager the target may be and still die (negative: needs the damager higher)
            m = None
            for k in range(-4, 5):
                tl = L + k
                if START.get(u['rarity'], 1) <= tl <= MAXL and f(L)[0] >= hp_at(nm, tl): m = k
            row['margin_levels'][dn] = m
            if our_levels and dn.split(' (')[0] in our_levels:
                ol = our_levels[dn.split(' (')[0]]
                if START.get(u['rarity'], 1) <= enemy_level <= MAXL:
                    dd = f(ol)[0]; row.setdefault(f'ours_vs_L{enemy_level}', {})[dn] = {'our_level': ol, 'damage': dd,
                                                                                      'target_hp': hp_at(nm, enemy_level), 'kills': dd >= hp_at(nm, enemy_level)}
        rows.append(row)
    return rows

# ---------------------------------------------------------------- derived: pulls (buildings-only attackers)
ATTACKERS = ['Giant', 'HogRider', 'RoyalGiant', 'Balloon', 'Golem', 'BattleRam', 'RamRider', 'ElixirGolem1', 'LavaHound',
             'GoblinGiant', 'ElectroGiant', 'RoyalHog', 'Wallbreaker', 'IceGolemite']
BUILDINGS = {'Cannon': 'Cannon', 'Tesla': 'Tesla', 'Inferno Tower': 'InfernoTower', 'Bomb Tower': 'BombTower',
             'Goblin Cage': 'GoblinCage', 'Tombstone': 'Tombstone', 'Goblin Hut': 'GoblinHut'}
NAMED = {'centre 4 below river (9,11)': (9.0, 11.0), 'centre 5 below (9,10)': (9.0, 10.0), 'centre 6 below (9,9)': (9.0, 9.0),
         'lane-side 1 off centre (8,10)': (8.0, 10.0), 'between tower and centre (7,9)': (7.0, 9.0), 'beside my tower (6,8)': (6.0, 8.0)}
FOOT = [((2, 5), (5, 8)), ((13, 16), (5, 8)), ((7, 11), (1, 5))]

def on_foot(X, Y, pad=0.0):
    return any(a - pad < X < b + pad and c - pad < Y < d + pad for (a, b), (c, d) in FOOT)

def tower_cover(p, r_att, awake_king=False, edge=False):
    """Princess towers that reach a unit standing at p. Conservative: tower centre to the unit's edge <= 7.5.
    edge=True: the game's usual rule of range between collision edges (adds the tower's own radius, 1.0)."""
    extra = 1.0 if edge else 0.0
    n = [t for t, c in (('left', LEFT_T), ('right', RIGHT_T)) if dist(p, c) <= 7.5 + r_att + extra]
    if awake_king and dist(p, KING_T) <= 7.0 + r_att + (1.4 if edge else 0): n.append('king')
    return n

def pull(att, bld, spot, ya, lag=0.0, targetable_at_once=True):
    """Attacker walking down the left lane (X 3.5) is at Y=ya when the building is placed. Returns what happens.
    targetable_at_once: a deploying building can already be targeted (as deploying troops take damage); False waits
    out the 1 s deploy too. lag: our extra delay (seeing it, deciding, the tap reaching the game)."""
    a = CH[att]; b = BL[bld]
    v = a['speed'] / 60; ra = a['collision_radius'] / 1000; rb = b['collision_radius'] / 1000
    rng = a['range'] / 1000; sight = a['sight_range'] / 1000
    t_up = (0.0 if targetable_at_once else (b.get('deploy_time') or 1000) / 1000) + lag
    reach_tower = rng + ra + TOWERS['princess']['radius']
    # where the attacker is when the building becomes a target
    Y1 = ya - v * t_up
    stop_tower = LEFT_T[1] + reach_tower
    # it keeps walking down the lane until the building is in sight and nearer than my tower, or it reaches my tower
    Y = Y1; why = None
    while True:
        if Y <= stop_tower:
            return {'pulled': False, 'why': why or 'already hitting my tower'}
        P = (3.5, Y)
        de_b = dist(P, spot) - rb; de_t = dist(P, LEFT_T) - TOWERS['princess']['radius']
        if de_b <= sight and de_b < de_t: break
        why = f'out of sight ({de_b:.1f} > {sight})' if de_b > sight else f'my tower is nearer ({de_t:.1f} vs {de_b:.1f})'
        if de_b > sight and de_b < de_t: Y -= 0.05; continue          # not seen yet: walk on and look again
        return {'pulled': False, 'why': why}
    d = dist(P, spot); need = rng + ra + rb
    f = max(0.0, (d - need) / d) if d else 0
    S = (P[0] + (spot[0] - P[0]) * f, P[1] + (spot[1] - P[1]) * f)
    walk = max(0.0, d - need) / v
    cov = tower_cover(S, ra); cov_edge = tower_cover(S, ra, edge=True)
    # tower-seconds while walking from P to S (sampled)
    ts = 0.0; steps = 20
    for i in range(steps):
        q = (P[0] + (S[0] - P[0]) * (i + .5) / steps, P[1] + (S[1] - P[1]) * (i + .5) / steps)
        ts += len(tower_cover(q, ra)) * walk / steps
    return {'pulled': True, 'locks_at_Y': round(Y, 2), 'stands_at': [round(S[0], 2), round(S[1], 2)], 'stands_px': px(*S), 'towers_on_it': cov, 'towers_on_it_edge_rule': cov_edge,
            'tile_dist_to_towers': [round(dist(S, LEFT_T), 2), round(dist(S, RIGHT_T), 2)],
            'walk_s': round(walk, 2), 'tower_s_while_walking': round(ts, 2)}

def best_pulls():
    out = {}
    for att in ATTACKERS:
        a = CH.get(att)
        if not a: continue
        ra = a['collision_radius'] / 1000; v = a['speed'] / 60
        ya = 14.0 if a.get('jump_enabled') or v >= 1.5 else 14.5          # jumpers land ~1 tile in; walkers at the bridge-head
        res = {'speed_tiles_s': round(v, 2), 'sight': a['sight_range'] / 1000, 'range': a['range'] / 1000,
               'placed_when_attacker_at_Y': ya, 'by_building': {}}
        for bn, bk in BUILDINGS.items():
            b = BL[bk]; rb = b['collision_radius'] / 1000
            cands = []
            for Xi in range(1, 36):
                for Yi in range(1, 29):
                    X, Y = Xi / 2, Yi / 2
                    if on_foot(X, Y, rb * 0.5) or Y > 14.5: continue
                    r = pull(att, bk, (X, Y), ya)
                    if not r['pulled']: continue
                    r2 = pull(att, bk, (X, Y), ya, lag=1.0)          # still works with 1 s of bot lag?
                    score = (len(r['towers_on_it']), len(r['towers_on_it_edge_rule']), r2['pulled'],
                             r['tower_s_while_walking'] + 2 * r['walk_s'], -abs(X - 9))
                    cands.append((score, X, Y, r, r2['pulled']))
            if not cands: res['by_building'][bn] = {'note': 'no spot pulls it'}; continue
            cands.sort(reverse=True)
            sc, X, Y, r, lag_ok = cands[0]
            two = [(X2, Y2) for s2, X2, Y2, _, ok in cands if len(_['towers_on_it_edge_rule']) == 2 and ok]
            res['by_building'][bn] = {'best_tile_left_lane': [X, Y], 'best_px_left': px(X, Y), 'best_px_right': px(18 - X, Y),
                                      'stands_at': r['stands_at'], 'towers_on_it': r['towers_on_it'], 'towers_on_it_edge_rule': r['towers_on_it_edge_rule'],
                                      'walk_s': r['walk_s'], 'tower_s_while_walking': r['tower_s_while_walking'],
                                      'works_with_1s_lag': lag_ok,
                                      'two_tower_spots': len(two),
                                      'two_tower_box': ([min(p[0] for p in two), max(p[0] for p in two), min(p[1] for p in two), max(p[1] for p in two)] if two else None)}
        # the classic plant: middle, 4 tiles below the river
        res['named_spots'] = {nm: {'tile': list(sp), 'px_left': px(*sp), 'lag0': pull(att, 'Cannon', sp, ya),
                                   'lag1': pull(att, 'Cannon', sp, ya, lag=1.0), 'lag2': pull(att, 'Cannon', sp, ya, lag=2.0)}
                              for nm, sp in NAMED.items()}
        res['classic_9_11'] = res['named_spots']['centre 4 below river (9,11)']['lag0']
        out[att] = res
    return out

def latest_drop(att, bld='Cannon', spot=(9.0, 10.0), lag=0.0):
    """Lowest attacker Y (closest to my tower) at which the building can still be placed and pull."""
    best = None
    for i in range(400, 60, -1):
        ya = i / 20
        if pull(att, bld, spot, ya, lag)['pulled']: best = ya
        elif best is not None: break
    return best

# ---------------------------------------------------------------- derived: kiting troop-targeters
def kite(sight, v_att, r_att=0.5, rng_att=1.2, decoy='ranged', v_dec=1.0, ya=13.5, lag=0.0):
    """Attacker walks down X 3.5; decoy (stationary-ish ranged, or melee walking at it) dropped; deploy 1 s + lag."""
    Y1 = ya - v_att * (1.0 + lag)
    if Y1 <= LEFT_T[1] + rng_att + r_att + 1.0: return []
    P = (3.5, Y1); best = []
    for Xi in range(8, 36):
        for Yi in range(2, 29):
            X, Y = Xi / 2, Yi / 2
            if on_foot(X, Y, 0.3) or Y > 14.5: continue
            dd = dist(P, (X, Y)) - 0.5; dt = dist(P, LEFT_T) - 1.0
            if dd > sight or dd >= dt: continue
            if decoy == 'ranged':
                d = dist(P, (X, Y)); need = rng_att + r_att + 0.5
                f = max(0.0, (d - need) / d); M = (P[0] + (X - P[0]) * f, P[1] + (Y - P[1]) * f)
            else:
                f = v_att / (v_att + v_dec); M = (P[0] + (X - P[0]) * f, P[1] + (Y - P[1]) * f)
            cov = tower_cover(M, r_att); cov_e = tower_cover(M, r_att, edge=True)
            best.append({'drop': [X, Y], 'drop_px_left': px(X, Y), 'fight_at': [round(M[0], 2), round(M[1], 2)],
                         'fight_px': px(*M), 'towers': cov, 'towers_edge_rule': cov_e, 'sideways_drag': round(M[0] - 3.5, 2),
                         'king_zone': dist(M, KING_T) - 1.4 < min(dist(M, LEFT_T), dist(M, RIGHT_T)) - 1.0})
    best.sort(key=lambda r: (len(r['towers']), len(r['towers_edge_rule']), -abs(r['drop'][1] - 10.5), r['sideways_drag']), reverse=True)
    return best

def king_zone():
    """Tiles on my side where, after the bait dies, the King (radius 1.4) is the nearest building for the attacker."""
    z = []
    for Xi in range(8, 28):
        for Yi in range(2, 22):
            X, Y = Xi / 2, Yi / 2
            if on_foot(X, Y): continue
            dk = dist((X, Y), KING_T) - 1.4; dl = dist((X, Y), LEFT_T) - 1.0; dr = dist((X, Y), RIGHT_T) - 1.0
            if dk < dl and dk < dr: z.append([X, Y])
    return z

# ---------------------------------------------------------------- derived: timing
def timing():
    rows = []
    for name, raw in (('slow (Giant, Golem, P.E.K.K.A, Royal Giant)', 45), ('medium (Knight, Archers, Musketeer, Valkyrie, Prince walk)', 60),
                      ('fast (Mini P.E.K.K.A, Minions, Bandit, Baby Dragon)', 90), ('very fast (Hog Rider, Goblins, Spear Goblins, Bats, Ram, Elite Barbs)', 120)):
        v = raw / 60
        row = {'speed': name, 'tiles_per_s': round(v, 2), 'px_per_s_down': round(v * PX_Y, 1),
               'bridge_to_tower_s': round((14.5 - (6.5 + 1.0 + 1.2 + 0.6)) / v, 1),
               'their_back_to_river_s': round((31 - 17) / v, 1)}
        for lag in (0, 1, 2):
            # a defender needs 1 s to deploy plus our lag: the attacker covers this many tiles meanwhile
            row[f'lead_tiles_lag{lag}'] = round(v * (1 + lag), 2)
            row[f'lead_px_down_lag{lag}'] = round(v * (1 + lag) * PX_Y)
            # melee defender in its path: drop it this far in front of the attacker's feet
            row[f'melee_in_front_tiles_lag{lag}'] = round(v * (1 + lag) + 1.5, 1)
            # ranged defender behind my tower (range 5-6, stands at Y ~4): drop when the attacker is this far from the tower centre
            row[f'ranged_drop_when_attacker_from_tower_tiles_lag{lag}'] = round(2.5 + 5.0 - 2.5 + v * (1 + lag), 1)
        rows.append(row)
    return rows

# ---------------------------------------------------------------- derived: duels
def units_of(card, lvl):
    c = next((x for x in CARDS if norm(x['name']) == norm(card) and not x.get('is_evolved')), None)
    if not c: return []
    out = []
    if c['type'] == 'Troop':
        t = TR.get(c['sc_key']) or {}
        for nm, n in ((t.get('summon_character'), t.get('summon_number') or 1), (t.get('summon_character_second'), t.get('summon_character_second_count') or 0)):
            if nm and n:
                u = unit(nm, lvl)
                if u: out += [dict(u) for _ in range(n)]
    elif c['type'] == 'Building':
        b = BL.get(c['sc_key'])
        if b: out.append(dict(unit(b['name'], lvl, BL), building=True))
    for u in out: u['hp_left'] = (u.get('hp') or 0) + (u.get('shield') or 0)
    return out

def can_hit(a, b):
    tg = a.get('targets') or ''
    if 'buildings' in tg and 'troops' not in tg: return bool(b.get('building'))
    return ('air' in tg) if b.get('flying') else ('ground' in tg or 'buildings' in tg)

def duel(A, B, la=L, lb=L, tower_for_a=None, horizon=30.0):
    """A defends (tower_for_a = tower level shooting at B), B attacks. Everyone in contact; the shorter-range side walks in.
    Returns who is left and how long it took. Approximate: no pathing, no knockback, splash hits everyone in reach."""
    ua, ub = units_of(A, la), units_of(B, lb)
    if not ua or not ub: return None
    def setup(us, them):
        for u in us:
            rng_them = max((x.get('range') or 0) for x in them)
            u['next'] = (u.get('first_hit_s') or 0) + max(0.0, rng_them - (u.get('range') or 0)) / max(u.get('tiles_per_s') or 1, .5) * (0 if u.get('tiles_per_s') is None else 1)
    setup(ua, ub); setup(ub, ua)
    tnext = 0.8; t = 0.0; dt = 0.05; tower_dmg = 0.0
    while t < horizon:
        t += dt
        for us, them, side in ((ua, ub, 'a'), (ub, ua, 'b')):
            for u in us:
                if u['hp_left'] <= 0 or not u.get('damage') or t < u['next']: continue
                tg = [x for x in them if x['hp_left'] > 0 and can_hit(u, x)]
                if not tg:
                    if side == 'b' and tower_for_a:          # nothing of mine it can or wants to hit: it hits my tower
                        tower_dmg += u['damage']; u['next'] = t + u['hit_speed_s']
                    continue
                dmg = u['damage']
                if u.get('ramp'):                            # Inferno: damage grows while it stays on one target
                    if u.get('lock') is not tg[0]: u['lock'] = tg[0]; u['lock_t'] = t
                    held = t - u['lock_t']; st = u['ramp']['stage_s']; sd = u['ramp']['stage_damage']
                    dmg = sd[0] if held < st[0] else (sd[1] if held < st[0] + st[1] else sd[2])
                if u.get('splash_radius'):
                    for x in tg: x['hp_left'] -= dmg
                else: tg[0]['hp_left'] -= dmg
                if u.get('kamikaze'): u['hp_left'] = 0
                u['next'] = t + u['hit_speed_s']
        if tower_for_a and t >= tnext:
            tg = [x for x in ub if x['hp_left'] > 0]
            if tg: tg[0]['hp_left'] -= PRINCESS_DMG[tower_for_a - 1]
            tnext += 0.8
        la_ = sum(max(0, x['hp_left']) for x in ua); lb_ = sum(max(0, x['hp_left']) for x in ub)
        if lb_ <= 0 or (la_ <= 0 and not tower_for_a):
            break
    hpa = sum((x.get('hp') or 0) + (x.get('shield') or 0) for x in ua); hpb = sum((x.get('hp') or 0) + (x.get('shield') or 0) for x in ub)
    la_ = sum(max(0, x['hp_left']) for x in ua); lb_ = sum(max(0, x['hp_left']) for x in ub)
    return {'defender_left_pct': round(100 * la_ / hpa) if hpa else 0, 'attacker_left_pct': round(100 * lb_ / hpb) if hpb else 0,
            'seconds': round(t, 1), 'defender_wins': lb_ <= 0 and la_ > 0, 'attacker_dead': lb_ <= 0,
            'tower_damage': round(tower_dmg), 'tower_hp': PRINCESS_HP[(tower_for_a or 11) - 1]}


# ---------------------------------------------------------------- derived: matchups for our decks
ENEMIES = ['Goblins', 'Giant', 'Archers', 'Knight', 'Minions', 'Musketeer', 'Spear Goblins', 'Skeletons', 'Bats', 'Wizard',
           'Balloon', 'Dark Prince', 'Elixir Golem', 'Mini P.E.K.K.A', 'Bomber', 'Valkyrie', 'Barbarians', 'Battle Ram',
           'Mega Minion', 'Hog Rider', 'Skeleton Dragons', 'Fire Spirit', 'Electro Spirit', 'Flying Machine', 'Prince',
           'Baby Dragon', 'Skeleton Army', 'Witch', 'P.E.K.K.A', 'Golem', 'Goblin Hut', 'Tombstone', 'Goblin Cage',
           'Cannon', 'Bomb Tower', 'Inferno Tower', 'Mortar', 'Fireball', 'Arrows', 'Zap', 'Rocket']

def crec(name):
    return next((x for x in CARDS if norm(x['name']) == norm(name) and not x.get('is_evolved')), None)

def lvl_for(card, lvl):
    return max(lvl, START.get(crec(card)['rarity'], 1))

def spell_hit(sp, splvl, enemy, elvl):
    """Damage of our spell vs every unit of an enemy card: (units killed, units total, share of total HP removed)."""
    f = {'Arrows': DAMAGERS['Arrows'], 'Zap': DAMAGERS['Zap'], 'The Log': DAMAGERS['The Log'], 'Fireball': DAMAGERS['Fireball'],
         'Giant Snowball': DAMAGERS['Giant Snowball'], 'Barbarian Barrel': DAMAGERS['Barbarian Barrel'], 'Rocket': DAMAGERS['Rocket']}.get(sp)
    if not f: return None
    d, air, _ = f(splvl)
    us = units_of(enemy, elvl)
    if not us: return None
    hit = [u for u in us if air or not u.get('flying')]
    killed = sum(1 for u in hit if d >= u['hp_left'])
    tot = sum(u['hp_left'] for u in us); rem = sum(min(d, u['hp_left']) for u in hit)
    return killed, len(us), round(rem / tot, 2) if tot else 0, d

def matchups(deck, our_lv, enemy_level=None, tower_level=None):
    """For each enemy card: every card of the deck scored by a duel (troops/buildings, my tower helping) or a spell hit.
    enemy_level None = all level 11; else enemy cards at max(enemy_level, rarity first level) and ours at our_lv."""
    out = {}
    for e in ENEMIES:
        ce = crec(e)
        if not ce: continue
        el = L if enemy_level is None else lvl_for(e, enemy_level)
        tl = L if tower_level is None else tower_level
        rows = []
        for c in deck:
            cc = crec(c); ol = L if enemy_level is None else {norm(k): v for k, v in our_lv.items()}.get(norm(c), L)
            r = {'card': c, 'elixir': cc['elixir'], 'trade_if_clean': ce['elixir'] - cc['elixir']}
            if ce['type'] == 'Spell':
                continue
            if cc['type'] == 'Spell':
                h = spell_hit(c, ol, e, el)
                if not h: continue
                k, n, share, d = h
                r |= {'kind': 'spell', 'kills': f'{k}/{n}', 'hp_share': share, 'damage': d,
                      'clean': k == n, 'score': (k == n) * 10 + share * 5 + r['trade_if_clean']}
            else:
                du = duel(c, e, ol, el, tower_for_a=tl)
                if not du: continue
                hits = any(can_hit(u, x) for u in units_of(c, ol) for x in units_of(e, el))
                r |= {'kind': 'duel', 'can_hit_it': hits, **du,
                      'score': (du['attacker_dead'] and hits) * 10 + du['defender_left_pct'] / 20 - du['seconds'] / 5
                               - 10 * du['tower_damage'] / du['tower_hp'] + r['trade_if_clean']}
                if not hits: r['score'] = -50
            rows.append(r)
        rows.sort(key=lambda r: -r['score'])
        out[e] = {'enemy_elixir': ce['elixir'], 'enemy_level': el, 'answers': rows}
    return out

# ---------------------------------------------------------------- build
def build():
    recs = {}
    for c in CARDS:
        if c.get('is_evolved'): continue
        recs[c['name']] = card_record(c)
    ours = {'Arrows': 5, 'Archer': 4, 'Spear Goblin': 4, 'Minion': 4, 'Musketeer': 5, 'Knight': 3, 'Mini P.E.K.K.A': 5}
    derived = {
        'towers': {'princess_hp_by_level': PRINCESS_HP, 'princess_damage_by_level': PRINCESS_DMG, 'king_hp_by_level': KING_HP,
                   'geometry': TOWERS, 'source': 'game table; HP confirmed by our logs at L4-L7 and L15 (see sources); L16 HP '
                   '4858 / 7728 read in our Ultimate Champion replays, L16 damage 174 est (data/card-overrides.json levels)'},
        'kill_table': kill_table(ours, 6),
        'kill_table_vs_L7': kill_table(ours, 7),
        'pulls': best_pulls(),
        'pull_latest_drop_Y': {a: {'lag0': latest_drop(a), 'lag1': latest_drop(a, lag=1.0), 'lag2': latest_drop(a, lag=2.0)}
                               for a in ('Giant', 'HogRider', 'Balloon', 'Golem', 'RoyalGiant', 'BattleRam', 'ElixirGolem1', 'RamRider')},
        'kites': {f'sight{s}_speed{v}_{d}': kite(s, v, decoy=d)[:5] for s in (5.0, 5.5, 6.0) for v in (0.75, 1.0, 1.5) for d in ('ranged', 'melee')},
        'king_activation_zone_tiles': king_zone(),
        'timing': timing(),
    }
    es = json.load(open(os.path.join(DATA, 'decks', 'account-a.json')))
    ul = json.load(open(os.path.join(DATA, 'decks', 'ultimate', 'ultimate.json')))['deck']
    lv = {k: v for k, v in json.load(open(os.path.join(DATA, 'collection.json'))).items()}
    derived['matchups'] = {
        'about': ('duel = our card defends next to my Princess Tower (tower shoots too), enemy attacks; everyone in contact, '
                  'the shorter range walks in; no pathing, no knockback. spell = one cast on the whole card. score: clean kill '
                  'first, then HP left, speed, elixir. trade_if_clean = enemy elixir - ours.'),
        'account-a_L11': matchups(es, lv), 'account-a_now_vs_L6': matchups(es, lv, 6, 4),
        'ultimate_L11': matchups(ul, {}),
    }
    return {'about': ('Clash Royale card mechanics for the cr-eye BRAIN, built by tools/card-mechanics.py from public data only '
                      '(RoyaleAPI cr-api-data) plus our own match logs. Level 11 unless noted. Tiles: arena 18 x 32, X from the '
                      'left wall, Y from MY back wall; ref px x = 166 + 35.06 X, y = 1088 - 28.38 Y (964 x 1448 frame). '
                      'Right lane: X -> 18 - X (px x -> 963 - x).'),
            'built': '2026-12-20', 'level': L, 'rarity_first_level': START, 'cards': recs, 'derived': derived,
            'sources': [SRC_RA, SRC_LOG, SRC_CARD, 'data/arena-tactics.json (measured grid)']}

# ---------------------------------------------------------------- audit counters.json
CLAIM = re.compile(r'\b(kill|kills|one[- ]shot|wipes?|clears?|one cast)\b', re.I)
def audit(mech):
    cards = mech['cards']; cnt = json.load(open(os.path.join(DATA, 'counters.json'))); flags = []
    for enemy, e in cnt.items():
        er = cards.get(enemy)
        if not er: continue
        e_air = 'air' in er.get('tags', [])
        for c in e['counters']:
            cr = cards.get(c['card'])
            if not cr: flags.append((enemy, c['card'], 'unknown card')); continue
            if cr['type'] == 'Spell':
                sp = cr['spell']
                if e_air and 'air' not in (sp.get('hits') or ''): flags.append((enemy, c['card'], 'spell cannot hit air'))
                if CLAIM.search(c['why']) and sp.get('damage') and er['type'] != 'Spell':
                    weakest = max((u.get('hp') or 0) + (u.get('shield') or 0) for u in er['units'])
                    if sp['damage'] < weakest:
                        flags.append((enemy, c['card'], f"claims a kill but {c['card']} L11 {sp['damage']} < {weakest} HP"))
            else:
                u = cr['units'][0]
                if e_air and 'air' not in (u.get('targets') or '') and c['spot'] != 'middle':
                    flags.append((enemy, c['card'], 'cannot hit air'))
            diff = er['elixir'] - cr['elixir']
            if c['elixir_trade'] == 'positive' and diff < 0: flags.append((enemy, c['card'], f"marked positive but costs {cr['elixir']} vs {er['elixir']}"))
            if c['elixir_trade'] == 'negative' and diff > 0: flags.append((enemy, c['card'], f"marked negative but costs {cr['elixir']} vs {er['elixir']}"))
        for a in e['avoid']:
            cr = cards.get(a['card'])
            if cr and cr['type'] == 'Spell' and 'not kill' in a['why'].lower() and cr['spell'].get('damage'):
                weakest = min((u.get('hp') or 0) for u in er['units']) if er.get('units') else 0
                if weakest and cr['spell']['damage'] >= weakest and er['type'] != 'Spell':
                    flags.append((enemy, a['card'], f"avoid says it doesn't kill, but L11 {cr['spell']['damage']} >= {weakest} HP"))
    return flags

def selftest(m):
    c = m['cards']; ok = True
    def chk(name, got, want):
        nonlocal ok
        good = got == want; ok &= good; print(('ok  ' if good else 'FAIL'), name, got, '(want', want, ')')
    chk('Knight L11 HP', c['Knight']['units'][0]['hp'], 1766)
    chk('Giant L11 HP', c['Giant']['units'][0]['hp'], 4091)
    chk('Musketeer L11 damage', c['Musketeer']['units'][0]['damage'], 218)
    chk('Arrows L11 total', c['Arrows']['spell']['damage'], 366)
    chk('Arrows radius', c['Arrows']['spell']['radius'], 4.0)
    chk('Princess tower L4', PRINCESS_HP[3], 1750)
    chk('Giant speed tiles/s', c['Giant']['units'][0]['tiles_per_s'], 0.75)
    kt = {r['unit']: r for r in m['derived']['kill_table']}
    chk('Arrows kill Goblin L11', kt['Goblin']['kills_L11']['Arrows'], True)
    chk('Zap vs Goblin L11', kt['Goblin']['kills_L11']['Zap'], False)
    chk('Log vs Archer L11', kt['Archer']['kills_L11']['The Log'], False)
    chk('Giant pulled by Cannon at (9,11)', m['derived']['pulls']['Giant']['classic_9_11']['pulled'], True)
    chk('Royal Giant not covered by 2 towers', len(m['derived']['pulls']['RoyalGiant']['classic_9_11'].get('towers_on_it_edge_rule', [])) < 2, True)
    # card-overrides.json (review A2-A5)
    chk('Princess tower L16', PRINCESS_HP[15], 4858)
    chk('King tower L16', KING_HP[15], 7728)
    chk('Knight HP array ends at L16', c['Knight']['hp_by_level']['values'][-1], 2822)
    chk('Goblin Hut elixir', c['Goblin Hut']['elixir'], 4)
    chk('P.E.K.K.A L11 HP / damage', (c['P.E.K.K.A']['units'][0]['hp'], c['P.E.K.K.A']['units'][0]['damage']), (3891, 867))
    chk('Ram Rider: Ram 1861 HP, 1.8 s; Rider 1.0 s', (c['Ram Rider']['units'][0]['hp'], c['Ram Rider']['units'][0]['hit_speed_s'],
        unit('RamRider')['hit_speed_s']), (1861, 1.8, 1.0))
    chk('Bowler medium speed', c['Bowler']['units'][0]['speed_raw'], 60)
    chk('Furnace every 6 s', c['Furnace']['units'][0]['spawns']['every_s'], 6.0)
    chk('Rune Giant L11 HP', c['Rune Giant']['units'][0]['hp'], 2803)
    chk('Void is a 5-elixir spell', (c['Void']['type'], c['Void']['elixir']), ('Spell', 5))
    chk('15 new cards', sum(1 for x in c.values() if x.get('new')), 15)
    chk('Raging Prince is an event card', c['Raging Prince'].get('event'), True)
    chk('Mirror elixir variable', (c['Mirror']['elixir'], c['Mirror'].get('elixirVariable')), (4, True))
    chk('new card works in duels (units_of Rune Giant)', units_of('Rune Giant', 11)[0]['hp'], 2803)
    return ok

if __name__ == '__main__':
    m = build()
    if '--selftest' in sys.argv:
        sys.exit(0 if selftest(m) else 1)
    json.dump(m, open(os.path.join(DATA, 'card-mechanics.json'), 'w'), indent=1)
    print(f"{len(m['cards'])} cards -> data/card-mechanics.json")
    if '--audit' in sys.argv:
        for f in audit(m): print('  ', *f, sep=' | ')
