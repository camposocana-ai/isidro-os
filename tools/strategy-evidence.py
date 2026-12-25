#!/usr/bin/env python3
"""strategy-evidence.py: checks the top web-strategy ideas (data/strategy/*.json,
outbox/2026-12-20-strategy-research.md) against our saved matches.

Reads only: matches/*.jsonl frame logs + matches/results.jsonl. Writes nothing unless --out FILE.
Each idea gets: how often the situation came up, what the bot did, and the win rate split where it helps.

Grid (data/arena-tactics.md): X = (x-166)/35.06, Y = (1088-y)/28.38 (Y from MY back wall; river Y 15-17,
enemy side y < 634). Lane: x < 482 = left. "Played" = a suggestion whose reason has "[hands: played]".

  python3 tools/strategy-evidence.py [--account account-a] [--out FILE] [--selftest]
"""
import json, glob, os, sys, collections, math

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
M = os.path.join(ROOT, 'matches')
SUPPORT = {'Musketeer', 'Archers', 'Minions', 'Spear Goblins'}
CHEAP = {'Archers', 'Spear Goblins', 'Knight', 'Minions', 'Skeletons', 'Goblins', 'Bats', 'Ice Spirit',
         'Electro Spirit', 'Fire Spirit'}
HEAVY_ENEMY = {'Giant': 5, 'Golem': 8, 'P.E.K.K.A': 7, 'Mega Knight': 7, 'Royal Giant': 6, 'Balloon': 5,
               'Elixir Golem': 3, 'Goblin Hut': 5, 'Tombstone': 3, 'Witch': 5, 'Wizard': 5, 'Dark Prince': 4}
ATTACK_RULES = {"pocket-push", "pocket-support", "counter-push", "air-behind-giant", "hut-kill", "no-cap-giant",
                "giant-push", "no-cap-heavy", "punish-low", "comeback-push", "push-open-lane", "x2-counter-push",
                "tank-support", "punish", "race-push"}


def Y(y): return (1088 - y) / 28.38
def X(x): return (x - 166) / 35.06
def lane(x): return 'left' if x < 482 else 'right'
def tiles(a, b): return math.hypot((a[0] - b[0]) / 35.06, (a[1] - b[1]) / 28.38)


def load_results(account=None):
    res = {}
    for l in open(os.path.join(M, 'results.jsonl')):
        try: r = json.loads(l)
        except Exception: continue
        if account and r.get('account') != account: continue
        if r.get('log'): res[r['log']] = r
    return res


def load_match(path):
    frames, plays = [], []
    for line in open(path):
        try: d = json.loads(line)
        except Exception: continue
        st = d.get('state') or {}
        if not st.get('battle'): continue
        frames.append(d)
        s = d.get('suggestion') or {}
        if s.get('action') == 'play' and '[hands: played]' in (s.get('reason') or '') and s.get('x') is not None:
            plays.append({'t': st.get('t'), 'card': s.get('card'), 'x': s['x'], 'y': s['y'], 'rule': s.get('rule'),
                          'elixir': st.get('elixir'), 'timer': st.get('timerSec')})
    return frames, plays


def enemy_tank_events(frames, kind='Giant', gap=6.0):
    """first sighting of each enemy <kind> (a new one = none seen for `gap` s)"""
    ev, last = [], -99
    for d in frames:
        st = d['state']; t = st.get('t', 0)
        en = st.get('enemies') or []; ks = st.get('enemyKinds') or []
        hits = [en[i] for i, k in enumerate(ks) if k == kind and i < len(en)]
        if hits:
            if t - last > gap:
                e = min(hits, key=lambda u: u['y'])
                ev.append({'t': t, 'x': e['x'], 'y': e['y'], 'elixir': st.get('elixir'), 'timer': st.get('timerSec')})
            last = t
    return ev


def run(account=None):
    res = load_results(account)
    out = collections.OrderedDict()
    A = collections.defaultdict(collections.Counter)   # counters per idea
    L = collections.defaultdict(list)                  # lists per idea
    n = 0
    for log, r in sorted(res.items()):
        p = os.path.join(M, log + '.jsonl')
        if not os.path.exists(p): continue
        frames, plays = load_match(p)
        if len(frames) < 50: continue
        n += 1
        win = r.get('result')
        # ---- I-giant: how often and how we play our own Giant
        g = [q for q in plays if q['card'] == 'Giant']
        A['giant_plays_per_match'][min(len(g), 3)] += 1
        A['giant_count_result'][(min(len(g), 3), win)] += 1
        for q in g:
            A['giant_where'][('back Y<8' if Y(q['y']) < 8 else 'mid' if Y(q['y']) < 13 else 'bridge Y>=13')] += 1
            A['giant_phase'][('x2 (<=60s)' if (q['timer'] or 999) <= 60 else 'single')] += 1
            L['giant_elixir_at_play'].append(q['elixir'])
            # support follow-up timing (next support card, same lane, within 20 s)
            nxt = [s for s in plays if s['t'] > q['t'] and s['t'] - q['t'] < 20 and s['card'] in SUPPORT
                   and lane(s['x']) == lane(q['x'])]
            if nxt:
                dt = nxt[0]['t'] - q['t']
                A['support_delay'][('<2s (walks ahead of a back Giant)' if dt < 2 else '2-8s' if dt < 8 else '8-20s')] += 1
            else:
                A['support_delay']['none within 20s'] += 1
        # ---- I-leak
        if r.get('elixir'):
            L['leak_' + str(win)].append(r['elixir'].get('secondsAt10') or 0)
        # frames at 10 with a wait
        at10 = sum(1 for d in frames if (d['state'].get('elixir') == 10 and (d.get('suggestion') or {}).get('action') == 'wait'))
        A['frames_at10_wait'][win] += at10
        # ---- I-first: who plays first
        first_mine = plays[0]['t'] if plays else None
        drops = []
        seen = set()
        for d in frames:
            for dr in (d.get('enemy') or {}).get('drops') or []:
                k = round(dr.get('t', 0), 2)
                if k not in seen: seen.add(k); drops.append(dr)
        first_theirs = drops[0]['t'] if drops else None
        if first_mine and first_theirs:
            who = 'me first' if first_mine < first_theirs else 'they first'
            A['first_play'][(who, win)] += 1
            if who == 'me first':
                A['my_opener'][(plays[0]['card'], 'back' if Y(plays[0]['y']) < 8 else 'forward')] += 1
        # ---- I-punish: enemy Giant placed at their back (Y>=26), what did I do in the next 8 s
        for e in enemy_tank_events(frames, 'Giant'):
            if Y(e['y']) < 25.5: A['enemy_giant_first_seen'][ 'forward (bridge)'] += 1; continue
            A['enemy_giant_first_seen']['back (Y>=25.5)'] += 1
            nx = [q for q in plays if 0 <= q['t'] - e['t'] <= 8]
            opp = [q for q in nx if lane(q['x']) != lane(e['x'])]
            att = [q for q in nx if q['rule'] in ATTACK_RULES]
            what = ('pushed other lane' if any(q in att for q in opp) else
                    'attacked same lane' if att else 'played defence/cycle' if nx else 'nothing')
            A['after_enemy_back_giant'][what] += 1
            L['my_elixir_at_enemy_back_giant'].append(e['elixir'])
            A['after_enemy_back_giant_result'][(what, win)] += 1
        # ---- I-arrows: enemies within 4 tiles of the Arrows centre at cast
        for q in plays:
            if q['card'] != 'Arrows': continue
            fr = min(frames, key=lambda d: abs(d['state'].get('t', 0) - q['t']))
            en = fr['state'].get('enemies') or []
            ks = fr['state'].get('enemyKinds') or []
            inside = [(ks[i] if i < len(ks) else None) for i, u in enumerate(en) if tiles((u['x'], u['y']), (q['x'], q['y'])) <= 4]
            A['arrows_targets_in_radius'][min(len(inside), 4)] += 1
            A['arrows_on_tower_side'][('their side' if q['y'] < 634 else 'my side')] += 1
        # ---- I-x2: plays and Giant in double elixir
        x2 = [q for q in plays if (q['timer'] or 999) <= 60]
        A['x2_has_giant'][(any(q['card'] == 'Giant' for q in x2), win)] += 1
        # ---- I-spawners
        ek = r.get('enemyCards') or {}
        sp = [k for k in ('Goblin Hut', 'Tombstone', 'Goblin Cage') if ek.get(k, 0) >= 5]
        A['vs_spawner_building'][(bool(sp), win)] += 1
        # ---- I-mirror: enemy Giant deck, who dropped Giant first
        eg = enemy_tank_events(frames, 'Giant')
        if ek.get('Giant', 0) >= 5:
            my_g = g[0]['t'] if g else None
            th_g = eg[0]['t'] if eg else None
            if my_g and th_g:
                A['giant_mirror_first_tank'][('mine first' if my_g < th_g else 'theirs first', win)] += 1
            elif th_g:
                A['giant_mirror_first_tank'][('I never played Giant', win)] += 1
        # ---- I-tiebreak: crowns level at the end
        if r.get('crowns') is not None and r.get('crowns') == r.get('crownsAgainst'):
            A['level_crowns_result'][win] += 1
        A['overtime_result'][(bool(r.get('overtime')), win)] += 1
        # ---- I-counterpush: enemy spent heavy on defence => my attack within 6 s?
        # proxy: a drop of cost>=4 or two drops within 2 s totalling >=6 while my troop is on their side
        for i, dr in enumerate(drops):
            tot = sum(x.get('cost', 0) for x in drops if 0 <= x['t'] - dr['t'] <= 2)
            if tot < 6: continue
            nx = [q for q in plays if 0 < q['t'] - dr['t'] <= 6]
            A['after_enemy_spent_6plus'][('attack within 6s' if any(q['rule'] in ATTACK_RULES for q in nx)
                                         else 'other play' if nx else 'nothing')] += 1
        # ---- I-defend placement: defence plays in the centre band (X 7-11) vs lane
        for q in plays:
            if q['y'] > 634 and q['card'] in CHEAP | {'Musketeer', 'Mini PEKKA'}:
                A['defence_x'][('centre X 6.5-11.5' if 6.5 <= X(q['x']) <= 11.5 else 'lane')] += 1
                if q['card'] == 'Musketeer':
                    A['musketeer_depth'][('behind tower Y<6.5' if Y(q['y']) < 6.5 else 'Y 6.5-10' if Y(q['y']) < 10 else 'forward Y>=10')] += 1
        # rules fired (all suggestions incl. waits)
        for k, v in (r.get('rules') or {}).items(): A['rules'][k] += v
    out['matches'] = n
    for k, c in A.items():
        out[k] = {(' | '.join(map(str, kk)) if isinstance(kk, tuple) else str(kk)): v for kk, v in c.most_common()}
    for k, v in L.items():
        v = [x for x in v if x is not None]
        out[k] = {'n': len(v), 'mean': round(sum(v) / len(v), 2) if v else None,
                  'median': sorted(v)[len(v) // 2] if v else None}
    return out


def selftest():
    assert abs(Y(1088) - 0) < 1e-9 and abs(Y(634) - 16.0) < 0.01
    assert lane(300) == 'left' and lane(700) == 'right'
    assert abs(tiles((166, 1088), (166 + 35.06 * 3, 1088 - 28.38 * 4)) - 5) < 1e-6
    fr = [{'state': {'t': 0, 'enemies': [{'x': 300, 'y': 300}], 'enemyKinds': ['Giant']}},
          {'state': {'t': 3, 'enemies': [{'x': 300, 'y': 400}], 'enemyKinds': ['Giant']}},
          {'state': {'t': 20, 'enemies': [{'x': 700, 'y': 280}], 'enemyKinds': ['Giant']}}]
    ev = enemy_tank_events(fr)
    assert len(ev) == 2 and ev[1]['x'] == 700, ev
    print('selftest ok')


def check_names():
    """every card name in data/strategy/*.json must be in card-mechanics.json or new-cards.json"""
    D = os.path.join(ROOT, 'data', 'strategy')
    known = set(json.load(open(os.path.join(ROOT, 'data', 'card-mechanics.json')))['cards'])
    known |= {c['card'] for c in json.load(open(os.path.join(D, 'new-cards.json')))['cards']}
    known |= {'*'}
    bad = collections.Counter()
    def chk(n):
        n = n.split(' (')[0].split(' + ')[0]
        if n not in known: bad[n] += 1
    for f in sorted(glob.glob(os.path.join(D, '*.json'))):
        d = json.load(open(f)); name = os.path.basename(f)
        if name == 'placement-rules.json':
            for r in d['rules']:
                for n in r['action']['card']: chk(n)
                for n in (r['trigger'].get('enemy') or []) + (r['trigger'].get('their_deck_has') or []): chk(n)
        elif name == 'counters-web.json':
            for k, v in d['cards'].items():
                chk(k)
                for key in ('counters', 'weak_counters_need_partner', 'not_answers_alone', 'synergies_seen_in_meta_decks'):
                    for n in v[key]: chk(n)
        elif name == 'archetypes.json':
            for a in d['archetypes']:
                for n in a['win_conditions']: chk(n)
                for p in a.get('signal_pairs', []):
                    for n in p['cards']: chk(n)
        elif name == 'evolutions.json':
            for e in d['evolutions'] + d['heroes']: chk(e['card'])
        elif name == 'meta.json':
            for b in d['bands'].values():
                for n in b.get('common_enemy_cards', {}): chk(n)
                for deck in b.get('top_decks', []) + list(b.get('lists', {}).values()) + [x['cards'] for x in b.get('decks', [])]:
                    for n in deck: chk(n)
    return bad


if __name__ == '__main__':
    if '--selftest' in sys.argv: selftest(); sys.exit()
    if '--check-names' in sys.argv:
        b = check_names(); print('unknown card names:', dict(b) if b else 'none'); sys.exit(1 if b else 0)
    acc = sys.argv[sys.argv.index('--account') + 1] if '--account' in sys.argv else None
    o = run(acc)
    s = json.dumps(o, indent=1)
    if '--out' in sys.argv: open(sys.argv[sys.argv.index('--out') + 1], 'w').write(s)
    print(s)
