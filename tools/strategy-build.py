#!/usr/bin/env python3
"""strategy-build.py: writes data/strategy/*.json (placement-rules, archetypes, timing, meta, counters-web,
evolutions, new-cards, towers, interactions, progression, modes) from public web guides read on 2026-12-20
(facts reworded, each entry carries its source URLs and a confidence). Edit the entries here and re-run;
meta.json's "ours" block is recomputed from matches/results.jsonl, counters-web.json is re-compared with
data/counters.json (read-only). Check names after: python3 tools/strategy-evidence.py --check-names
"""
import json, os
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, 'data', 'strategy')
TC = 'https://trophycoach.com/guides/'
S = {
 'hog': TC+'how-to-counter-hog-cycle-deck', 'read': TC+'how-to-read-opponent-deck-clash-royale',
 'elix': TC+'elixir-management-mastery-guide', 'spell': TC+'spell-cycling-strategy-guide',
 'beat': TC+'how-to-counter-beatdown-decks', 'bridge': TC+'how-to-counter-bridge-spam-deck',
 'xbow': TC+'how-to-counter-xbow-deck', 'bait': TC+'how-to-counter-logbait-deck',
 'mk': TC+'how-to-counter-mega-knight-deck', 'giant': TC+'giant-guide', 'playbeat': TC+'how-to-play-beatdown-decks',
 'rh': TC+'how-to-counter-royal-hogs-deck', 'balloon': TC+'how-to-counter-balloon-deck',
 'prince': TC+'how-to-counter-prince-dark-prince-double-prince-decks',
 'a4': TC+'arena-4-best-deck-guide', 'a5': TC+'arena-5-best-deck-guide', 'a6': TC+'arena-6-best-deck-guide',
 'a7': TC+'arena-7-best-deck-guide', 'a8': TC+'arena-8-best-deck-guide',
 'evo': TC+'evolution-tier-list-december-2026', 's90': TC+'clash-royale-fight-the-holiday-spirit-season-90-guide',
 'f2p': TC+'f2p-progression-guide', 'heroes': 'https://trophycoach.com/heroes',
 'towers': 'https://trophycoach.com/tools/tower-troop-compare', 'ranked': 'https://trophycoach.com/modes/ranked',
 'decks_u5k': 'https://trophycoach.com/clash-royale/decks?band=under_5000',
 'decks_9k': 'https://trophycoach.com/clash-royale/decks?band=9000%2B',
 'gstein': 'https://trophycoach.com/tools/meta-tracker/goblinstein',
 'gg': 'https://games.gg/clash-royale/guides/best-clash-royale-decks-top-meta-decks-full-card-lists/',
 'gggob': 'https://games.gg/clash-royale/guides/clash-royale-goblins-hero-goblins-every-goblin-card/',
 'pt': 'https://www.pockettactics.com/clash-royale/cards', 'mmse': 'https://mobilematters.gg/guides/clash-royale/spirit-empress-abilities-overview',
 'mmall': 'https://mobilematters.gg/clash-royale/all-clash-royale-cards-costs-rarity-card-type-abilities',
 'fcp': 'https://supercell.com/en/fan-content-policy/', 'ds': 'https://www.deckshop.pro/card/detail/hog-rider',
 'sk_rune': 'https://sportskeeda.com/mobile-games/clash-royale-rune-giant-ability-stats',
 'mech': 'data/card-mechanics.json (ours, from RoyaleAPI cr-api-data)', 'tactics': 'data/arena-tactics.json (ours)',
 'ours': 'matches/ (our own logs; tools/strategy-evidence.py)',
}
def src(*k): return [S[x] for x in k]
META = {'built': '2026-12-20', 'by': 'strategy research agent (web, public pages only; facts reworded)',
        'grid': 'X 0-18 from the left wall, Y 0-32 from MY back wall (data/arena-tactics.md). Left-lane numbers; right lane X -> 18 - X.',
        'confidence': 'high = 2+ sources or numbers that match data/card-mechanics.json; medium = one good source; low = sources disagree or unverified',
        'levels': 'numbers quoted from guides are Level 11 unless noted; our bot plays ~L3-5 cards vs ~L6 enemies (outbox/2026-12-20-card-mechanics.md)'}

P = []
def rule(id, trigger, card, spot, reason, sources, conf, tiles=None, grid=None, timing=None, tactic=None, cat='defence', note=None):
    d = {'id': id, 'category': cat, 'trigger': trigger, 'action': {'card': card, 'spot': spot}, 'reason': reason,
         'sources': sources, 'confidence': conf}
    if tiles: d['action']['tiles'] = tiles
    if grid: d['action']['grid_left_lane'] = grid
    if timing: d['action']['timing'] = timing
    if tactic: d['arena_tactic'] = tactic
    if note: d['note'] = note
    P.append(d)

BLD = ['Cannon', 'Tesla', 'Goblin Cage', 'Tombstone', 'Bomb Tower', 'Inferno Tower', 'Goblin Hut', 'Barbarian Hut']
# ---------- defensive spots
rule('centre-building-vs-building-targeter', {'enemy': ['Hog Rider', 'Giant', 'Battle Ram', 'Ram Rider', 'Royal Hogs', 'Golem', 'Electro Giant', 'Goblin Giant', 'Elixir Golem', 'Wall Breakers']},
     BLD, 'middle of my half, between the towers, close enough that the attacker reaches it before my tower ("4-3": about 4 tiles below the river, 3 tiles in from the tower)',
     'A buildings-only attacker goes for the nearest building; in the middle both Princess Towers shoot it while it hits the building.',
     src('hog', 'beat', 'a4', 'tactics'), 'high', tiles='~4 from river, ~3 inside the tower column', grid=[9, 10], tactic='centre-pull-building (4-3 plant)',
     timing='fast ones (Hog, Ram Rider, Royal Hogs): the moment they land past the river; slow tanks: as they cross the bridge. Never after it locks on my tower, never ~5 s early (Earthquake/Fireball time, lifetime lost).')
rule('building-too-early-vs-earthquake', {'enemy': ['Hog Rider', 'Royal Hogs'], 'their_deck_has': ['Earthquake']}, BLD,
     'same centre spot, but only after the attacker has crossed the river; keep a troop answer too',
     'Earthquake (3 elixir) knocks a fresh building down in the same push; a building alone is not enough vs Hog/Royal Hogs + Earthquake.',
     src('hog', 'rh', 'read'), 'medium')
rule('building-misplaced-corner', {'enemy': ['Giant', 'Battle Ram', 'Hog Rider', 'Royal Hogs']}, BLD,
     'NOT in the corner or deep near the King: buildings there are ignored (the attacker reaches the Princess Tower first); not far to one side vs Royal Hogs (only that pair turns)',
     'Common low-trophy mistake from the arena guides.', src('a4', 'rh'), 'high')
rule('hog-one-card-answer', {'enemy': ['Hog Rider']}, ['Cannon', 'Tesla', 'Goblin Cage', 'Mini P.E.K.K.A', 'Skeleton Army', 'Goblin Gang', 'Inferno Tower', 'Tornado'],
     'building in the centre spot, or the troop in its path just after it lands; Tornado drags it to the King',
     'Hog never hits troops, so one cheap card should stop it; spend <= 4 elixir per Hog. Valkyrie, The Log, Fireball, Zap, Arrows, Musketeer, Princess and Firecracker do NOT stop it alone; Knight, Archers, Dart Goblin need a partner.',
     src('hog', 'a7'), 'high', note='Our deck answer: Mini P.E.K.K.A in its path (two hits + tower kill it). Skeletons in its path also work if in the deck.')
rule('mini-pekka-skeletons', {'enemy': ['Mini P.E.K.K.A']}, ['Skeletons', 'Goblins', 'Spear Goblins', 'Skeleton Army'],
     'a cheap swarm right on/around it as it reaches my side', 'Single-target slow hitter: 1-3 elixir of swarm wins the trade (+3 with Skeletons). Do not answer it with a big card.',
     src('a5', 'elix'), 'high', note='Our deck: Spear Goblins / Archers placed around it + tower; Minions also safe (it cannot hit air).')
rule('mega-knight-inside-or-bait-jump', {'enemy': ['Mega Knight']}, ['Knight', 'Valkyrie', 'Mini P.E.K.K.A', 'P.E.K.K.A', 'Inferno Tower', 'Inferno Dragon', 'Minion Horde', 'Skeletons'],
     'defender within 3.5 tiles of it (it swings instead of jumping), or 1-elixir Skeletons ~4 tiles in front to soak the jump, then the real defender where it lands',
     'Its jump hits 3.5-5 tiles away for ~2x damage (537 at L11); a Musketeer or Wizard placed ~4 tiles away eats it. Do not drop swarms before it lands (deploy splash).',
     src('mk'), 'high', tiles='inside 3.5, or bait at ~4')
rule('bandit-close', {'enemy': ['Bandit']}, ['Mini P.E.K.K.A', 'Knight', 'Skeleton Army'], 'directly in front of it, within 3.5 tiles',
     'Her dash triggers on targets 3.5-6 tiles away, deals 389 and she cannot be hit mid-dash.', src('bridge'), 'medium', tiles='< 3.5')
rule('prince-before-charge', {'enemy': ['Prince']}, ['Skeleton Army', 'Goblin Gang', 'Mini P.E.K.K.A', 'Knight', 'Skeletons'],
     'in front of it as it crosses the bridge, before it has walked 2.5 tiles unstopped', 'After 2.5 tiles its next hit doubles (783 at L11); a late swarm takes the charged hit. Stuns (Zap, Ice/Electro Spirit) reset the charge but do not kill.',
     src('prince'), 'high', tiles='< 2.5 tiles of its run')
rule('dark-prince-knight', {'enemy': ['Dark Prince']}, ['Knight', 'Dark Prince', 'Mini P.E.K.K.A'], 'Knight in its path early; swarms AROUND it, never in its path',
     'Dark Prince charges after 3 tiles for a 532 splash hit and has a 240 shield; splash clears skeletons in a line. Knight outlasts it.',
     src('prince'), 'high', note='Our logs: vs Dark Prince our win rate is 32% (25 matches) and the bot answered with Knight only 4 of 46 times.')
rule('ram-before-bridge', {'enemy': ['Battle Ram']}, ['Cannon', 'Tesla', 'Tombstone', 'Bomb Tower', 'Inferno Tower', 'Mini P.E.K.K.A', 'Skeleton Army', 'Barbarians'],
     'building in the centre as the Ram reaches the bridge (sight 6.5 tiles); a Valkyrie/Wizard beside it for the 2 Barbarians that pop out',
     'Once the Ram locks on the tower it will not turn; Knight, Valkyrie and Skeletons alone do not stop it.', src('bridge', 'a4'), 'high')
rule('ram-stun-timing', {'enemy': ['Battle Ram', 'Ram Rider']}, ['Zap', 'Electro Wizard', 'Electro Spirit', 'Ice Spirit'],
     'stun as the charge STARTS, with the building/defender already down', 'An early stun lets it charge again.', src('bridge'), 'medium')
rule('balloon-building-before-river', {'enemy': ['Balloon']}, ['Tesla', 'Inferno Tower', 'Goblin Hut', 'Bomb Tower', 'Cannon', 'Goblin Cage', 'Tombstone'],
     'building placed BEFORE the Balloon crosses the river, slightly toward the threatened lane; air shooters (Musketeer, Archers, Minions, Electro Wizard, Dart Goblin) behind/beside the targeted tower',
     'Balloon hits buildings for 640 per hit at L11 plus a 240 death bomb. A building after it locks on the tower does nothing. Cannon/Bomb Tower/Goblin Cage only draw it; add an air shooter. Keep two air answers > 6 tiles apart vs Freeze.',
     src('balloon', 'a8'), 'high', note='Our logs: vs Balloon 3 wins / 8 losses. Tombstone and Goblin Cage are in our collection (L3).')
rule('royal-hogs-centre-splash', {'enemy': ['Royal Hogs']}, ['Valkyrie', 'Skeleton Army', 'Goblin Gang', 'Dark Prince', 'Bomb Tower', 'Wizard', 'Barbarians', 'Executioner', 'Bowler', 'Witch', 'Mega Knight'],
     'troops in the pair\'s path right after the river jump (Barbarians centred on the pack); a building in the centre right after they appear',
     '4 hogs x 837 HP (L11): Arrows/Zap cannot kill a hog, Inferno Tower locks one hog. Keep the defence <= 5 elixir; let one pair through if stopping it costs more, unless that pair would kill the tower.',
     src('rh', 'a7'), 'high')
rule('xbow-tank-at-river', {'enemy': ['X-Bow']}, ['Knight', 'Valkyrie', 'Giant', 'Mega Knight', 'P.E.K.K.A', 'Ice Golem', 'Skeletons', 'Ice Spirit'],
     'a tank in its lane at the river during its 3.5 s deploy (anything closer than my tower takes the lock), or a building in the middle a few tiles back',
     'X-Bow range 11.5 tiles hits my tower from the river; it keeps its target until that target dies. Then kill it: Mini P.E.K.K.A 3 hits, Knight 8 swings. Fireball/Log/Arrows/Zap do not kill it.',
     src('xbow'), 'high')
rule('elixir-golem-ignore-blobs', {'enemy': ['Elixir Golem']}, ['Mini P.E.K.K.A', 'Inferno Tower', 'Goblin Cage'],
     'kill the Golem, let the towers finish the small pieces', 'Killing an Elixir Golem hands the defender 4 elixir in total; do not spend a card on each blob.', src('elix', 'beat'), 'medium')
rule('golem-building-centre-late', {'enemy': ['Golem', 'Giant']}, ['Inferno Tower', 'Cannon', 'Tombstone', 'Goblin Cage'],
     'centre building as the tank crosses the bridge; never two defenders inside one Lightning/Fireball radius',
     'Earlier = less lifetime + invites Lightning; hit the support (Night Witch, Baby Dragon) before the tank; tank killer only after the support is split off.',
     src('beat', 'giant'), 'high')
rule('giant-not-answered-by', {'enemy': ['Giant']}, ['Mini P.E.K.K.A', 'P.E.K.K.A', 'Cannon', 'Goblin Cage', 'Inferno Tower', 'Skeleton Army', 'Minion Horde'],
     'Mini P.E.K.K.A in its path at the bridge; ranged support goes for the Giant\'s support', 'Valkyrie, Mega Knight, Archers and all spells do not stop a Giant alone. Tombstone/Tesla/Knight/Minions/Musketeer are weak alone.',
     src('giant'), 'high', note='Our bot "Held Mini PEKKA for their Giant" already; learned-live says play it sooner.')
rule('witch-not-fireball', {'enemy': ['Witch', 'Wizard', 'Musketeer']}, ['Mini P.E.K.K.A', 'Knight', 'Valkyrie', 'Minions', 'Fireball'],
     'a troop on it; Fireball only if it also hits a second unit or the tower', 'Fireball does NOT kill Witch, Wizard or Musketeer at equal level (Musketeer left on 33 HP, Wizard 67 at L11).',
     src('spell', 'a5', 'a6', 'a7'), 'high', cat='spell')
rule('graveyard-splash-hold', {'enemy': ['Graveyard']}, ['Valkyrie', 'Arrows', 'The Log', 'Poison', 'Wizard', 'Bowler'],
     'splash/small spell on the skeletons near the tower', 'Save splash/small spell for Graveyard; do not commit tank killers on their side at 5 elixir.', src('read'), 'medium')
rule('goblin-barrel-log-landing', {'enemy': ['Goblin Barrel']}, ['The Log', 'Arrows', 'Barbarian Barrel', 'Valkyrie', 'Skeleton Army', 'Zap'],
     'Log started just behind the landing spot once the barrel is in the air; Arrows centred on the landing spot when Princess/Goblin Gang share the radius',
     'Goblins swing 0.3 s after landing. Zap leaves them on 10 HP at equal level. Cannon/Inferno Tower do not stop the Barrel.',
     src('bait', 'a7'), 'high', cat='spell')
rule('skeleton-barrel-after-burst', {'enemy': ['Skeleton Barrel']}, ['The Log', 'Zap', 'Arrows', 'Archers', 'Dart Goblin', 'Bats', 'Electro Spirit', 'Ice Spirit'],
     'shoot the barrel in the air with air hitters, or spell the drop after it bursts; never Log it in the air', 'The Log is ground only.', src('bait'), 'high', cat='spell')
rule('ranged-behind-mini-tank', {'situation': 'defending with a mini-tank + ranged unit'}, ['Musketeer', 'Archers', 'Wizard', 'Electro Wizard', 'Magic Archer'],
     'about 3 tiles behind my mini-tank; vs P.E.K.K.A/Mini P.E.K.K.A keep Musketeer behind the tower', 'Keeps the shooter out of melee and splash while the tank holds; one P.E.K.K.A swing kills a Musketeer.',
     src('bridge', 'a6'), 'medium', tiles='3 behind the tank')
rule('spread-vs-big-spells', {'situation': 'enemy has Fireball/Poison/Rocket/Lightning in cycle'}, ['Musketeer', 'Wizard', 'Archers', 'Electro Wizard'],
     'keep two support units > 2.5 tiles apart (Fireball/Rocket radius ~2.5/2); Lightning hits 3 targets', 'One spell on two cards is the classic positive trade for the spell user.', src('bridge', 'bait', 'beat'), 'medium', cat='spell')
rule('air-vs-ground-only', {'enemy': ['Mega Knight', 'P.E.K.K.A', 'Giant Skeleton', 'Golem', 'Valkyrie', 'X-Bow', 'Mortar']}, ['Minions', 'Minion Horde', 'Mega Minion', 'Inferno Dragon', 'Baby Dragon', 'Bats'],
     'air units on it once it is engaged', 'They cannot hit air; air pressure also punishes the other lane.', src('mk', 'xbow'), 'high')
# ---------- king activation
rule('king-activation-pull', {'enemy': ['Knight', 'Mini P.E.K.K.A', 'P.E.K.K.A', 'Valkyrie', 'Mega Knight', 'Prince', 'Dark Prince', 'Bandit', 'Wizard', 'Witch', 'Bomber', 'Baby Dragon']},
     ['Knight', 'Archers', 'Spear Goblins', 'Skeletons', 'Ice Golem'], 'a cheap troop touching my King\'s corner on the attacked side, while the attacker is still ~5 tiles away',
     'The attacker follows the bait into the King\'s reach and wakes the King; an awake King shoots for the rest of the match.',
     src('tactics'), 'medium', tactic='king-activation-bait', cat='king', note='The trophycoach pages read here do not cover King activation; the geometry is ours (arena-tactics, card-mechanics king zone).')
rule('tornado-king', {'enemy': ['Hog Rider', 'Balloon', 'Miner', 'Ram Rider', 'Electro Wizard']}, ['Tornado'], 'Tornado on the attacker so it is dragged over the King\'s range',
     'Tornado (5.5-tile radius, ~2 s pull) moves troops onto the King and wakes it.', src('hog', 'balloon', 'tactics'), 'high', tactic='tornado-king-activation (if a deck has Tornado)', cat='king')
rule('never-wake-their-king', {'situation': 'both enemy Princess Towers standing'}, ['Fireball', 'Arrows', 'Rocket', 'Lightning', 'The Log', 'Zap', 'Earthquake'],
     'no spell that touches their King; never roll the Log up the middle', 'Damage on their King wakes it and gives them a third shooting tower.', src('tactics'), 'high', tactic='no-waking-their-king', cat='king')
# ---------- support behind tank / attack
rule('tank-from-back-single', {'situation': 'single elixir, no lead, own slow tank in hand'}, ['Giant', 'Golem', 'Electro Giant', 'Goblin Giant', 'Lava Hound'],
     'behind my King / back corner of the lane, not at the bridge', 'At the bridge in single elixir it arrives alone and is defended cheaply.',
     src('giant', 'playbeat', 'a4', 'a5'), 'medium', grid=[3.5, 1.5], tactic='slow-tank-from-the-back', cat='attack',
     timing='at 10 elixir right after they spend, or with an elixir lead',
     note='Our logs disagree partly: our bridge Giants in single elixir won 48 of 68, back Giants 51 of 91. Most bridge Giants were counter-pushes after a defence, which the guides also allow (next rule).')
rule('tank-at-bridge-counterpush', {'situation': 'they just spent 7+ on defence, or 5+ in the other lane'}, ['Giant'], 'at the bridge with ONE support behind it',
     'They cannot answer a bridge tank with 0-3 elixir.', src('playbeat', 'giant'), 'high', grid=[3.5, 14.5], tactic='bridge-spam', cat='attack')
rule('support-when-tank-at-river', {'situation': 'my tank walking from the back'}, ['Musketeer', 'Archers', 'Minions', 'Wizard', 'Baby Dragon', 'Night Witch', 'Mega Minion'],
     'behind the tank at the bridge as the tank reaches the river (2-3 tiles behind its feet), 1-2 cards then stop; keep a cheap defender and the small spell back',
     'Support placed while the tank is still at the back walks ahead and dies first; 9+ elixir in one lane invites a counter in the other.',
     src('playbeat', 'giant', 'tactics'), 'high', tiles='2-3 behind the tank', tactic='support-behind-tank', cat='attack')
rule('tank-killer-for-their-answer', {'situation': 'my Giant push, they answer with Mini P.E.K.K.A / Inferno / swarm'}, ['Mini P.E.K.K.A', 'Arrows', 'Zap', 'Fireball'],
     'hold the small spell for the swarm, the tank killer/stun for their tank killer (reset Inferno Tower at its top step)', 'Protecting the tank is the push; Lightning/Fireball on cheap troops wastes it.',
     src('playbeat'), 'medium', cat='attack')
rule('bridge-spam-split', {'situation': 'they spent 7+ behind their King or 5+ in one lane'}, ['Hog Rider', 'Battle Ram', 'Royal Hogs', 'Bandit', 'Ram Rider', 'Dark Prince', 'Prince'],
     'at the bridge of the OTHER lane, immediately', 'With <= 3 elixir they must take damage or answer badly.', src('bridge', 'beat', 'xbow', 'a6'), 'high', tactic='opposite-lane-punish', cat='attack')
rule('royal-hogs-split', {'situation': 'own Royal Hogs, both their towers up'}, ['Royal Hogs'], 'middle of my side at the last row before the river (2 per lane)',
     'One Log/Arrows/building cannot stop all four.', src('rh', 'tactics'), 'medium', grid=[9, 14.5], tactic='split-royal-hogs', cat='attack')
rule('barrel-after-small-spell', {'situation': 'their small spell (Log/Zap/Arrows) just used'}, ['Goblin Barrel', 'Graveyard', 'Skeleton Barrel'],
     'on the tower', 'The spell cannot come back for 4 more of their plays.', src('a6', 'a7', 'bridge'), 'high', cat='attack')
rule('hog-after-building', {'situation': 'their building / Hog answer just used'}, ['Hog Rider', 'Battle Ram', 'Ram Rider'], 'at the bridge',
     'Sequence the win condition after the card that answers it leaves their hand.', src('a6', 'a7', 'elix'), 'high', cat='attack')
# ---------- spell value
rule('spell-value-test', {'situation': 'any spell'}, ['Fireball', 'Arrows', 'Zap', 'The Log', 'Rocket', 'Lightning', 'Poison'],
     'cast only when the elixir of troops it kills (+ tower damage) beats its cost; Fireball should take 4+ elixir',
     'Spells do reduced damage to Crown Towers (Fireball 159, Log 35, Rocket 342 at L11).', src('spell'), 'high', cat='spell')
rule('log-on-princess-goblin-gang', {'enemy': ['Princess', 'Goblin Gang', 'Dart Goblin', 'Goblins', 'Spear Goblins']}, ['The Log'],
     'roll from behind the pack', 'Log (268 L11) kills Princess (261), Dart Goblin, Goblin Gang; NOT Archers or Firecracker (304). Vs bait decks, save it for the Barrel and answer Gang/Princess with troops/Fireball.',
     src('spell', 'bait'), 'high', cat='spell', note='Sources disagree on Log vs Princess: spell guide says Log kills her; bait guide says do not Log her in a bait deck (save it). Both true: depends on Goblin Barrel in their deck.')
rule('arrows-on-swarm-pairs', {'enemy': ['Minions', 'Minion Horde', 'Goblins', 'Spear Goblins', 'Archers', 'Bats', 'Skeleton Army', 'Princess', 'Goblin Gang', 'Electro Spirit']}, ['Arrows'],
     'centre the 4-tile circle on two or more of them', 'Arrows (366 L11) is the only small spell that kills Minion Horde; kills Archers (304), Goblins (202), Electro Spirit (215). Vs Goblin Barrel decks keep it for the Barrel.',
     src('spell', 'bait', 'xbow', 'mech'), 'high', cat='spell', note='At our levels (Arrows L5 = 210) it still kills Goblins/Minions/Spear Goblins/Bats at L6-7, Archers up to L7 (outbox/2026-12-20-card-mechanics.md).')
rule('zap-limits', {'enemy': ['Goblins', 'Minions', 'Archers', 'Inferno Tower', 'Inferno Dragon', 'Sparky']}, ['Zap'],
     'reset Inferno/charges at the top of the ramp; do not count on it to kill Goblins/Minions at equal level', 'Zap 192 vs Goblin 202, Minion 230.', src('spell', 'bait'), 'high', cat='spell')
rule('no-spell-on-lone-cheap', {'situation': 'lone Skeletons, lone Musketeer in the open, lone Goblin Gang'}, ['Fireball', 'Arrows', 'The Log'],
     'do not cast; answer with a troop', 'Negative trade; keeps the spell for the Barrel/swarm that matters.', src('spell', 'bait', 'a7'), 'high', cat='spell')
rule('rocket-finish', {'situation': 'enemy tower HP <= spell tower damage'}, ['Rocket', 'Lightning', 'Fireball', 'The Log', 'Arrows', 'Zap'],
     'on the tower now', 'Finishing thresholds at L11: Rocket 342, Lightning 265, Fireball 159, Log 35.', src('spell', 'xbow'), 'high', cat='spell')
rule('freeze-earlier-building', {'situation': 'their Freeze seen'}, BLD, 'place the defensive building a bit earlier than usual', 'A frozen defence lets the attacker land extra hits.', src('a8'), 'medium')
# ---------- trades
TR = [('Cannon', 'Hog Rider', 1), ('Knight', 'Mega Knight', 4), ('Valkyrie', 'Mega Knight', 3), ('Skeletons', 'Mini P.E.K.K.A', 3), ('P.E.K.K.A', 'Hog Rider', -3),
      ('Skeleton Army', 'Prince', 2), ('Tesla', 'Balloon', 1), ('Knight', 'Dark Prince', 1)]
for mine, theirs, gain in TR:
    rule('trade-%s-vs-%s' % (mine.lower().replace(' ', '-').replace('.', ''), theirs.lower().replace(' ', '-').replace('.', '')), {'enemy': [theirs]}, [mine], 'standard defence spot for the pair',
         'elixir trade %+d for the defender' % gain, src('elix', 'prince', 'balloon'), 'high', cat='trade')
rule('counter-cost-cap', {'situation': 'any defence'}, ['*'], 'use the cheapest rated counter', 'A counter costing ~3x the threat is a weak counter; e.g. Knight+Musketeer+Ice Spirit (8) on a 4-elixir Hog.', src('elix', 'hog'), 'high', cat='trade')

# ---------- write placement
json.dump({'about': 'Placement, spell and trade rules from public guides, as trigger -> action -> reason. Complements data/arena-tactics.json (geometry) and data/counters.json (per-card counters).', **META, 'rules': P},
          open(os.path.join(OUT, 'placement-rules.json'), 'w'), indent=1)
print('placement', len(P))

# ================= archetypes
ARCH = [
 {'id': 'beatdown', 'win_conditions': ['Giant', 'Golem', 'Electro Giant', 'Goblin Giant', 'Lava Hound', 'Elixir Golem', 'Royal Giant'],
  'recognise': ['a slow tank dropped in the back (Giant/Golem/Lava Hound behind the King)', 'Electro Spirit + Spear Goblins at 5-6k = Giant 8/10', 'a player sitting on full elixir before double elixir may be holding Golem/Elixir Golem (pattern, not counted)', 'Giant + 2 bridge cards (Prince, Dark Prince) = Giant Double Prince'],
  'signal_pairs': [{'cards': ['Electro Spirit', 'Spear Goblins'], 'means': 'Giant', 'p': 0.8, 'band': '5000-6000'}],
  'how_to_beat': ['punish the tank drop in the OTHER lane at once (Golem at 10 leaves them 2)', 'centre building as the tank crosses the bridge', 'kill the support with splash before the tank; tank killer after the support is split off', 'take some chip when the trade favours you: stopping a 15-elixir push with 8 leaves you +7 for the counter-push', 'do not stack defenders in one Lightning radius'],
  'how_to_play': ['tank from the back in single elixir; at the bridge only after they spent 7+', 'support at the bridge when the tank reaches the river; 1-2 cards then stop', 'main push from double elixir; tanks in both lanes in triple', 'never place your tank first in a beatdown mirror'],
  'sources': src('beat', 'playbeat', 'giant', 'read'), 'confidence': 'high'},
 {'id': 'cycle', 'win_conditions': ['Hog Rider', 'Miner', 'Wall Breakers', 'Royal Giant', 'Goblin Drill'],
  'recognise': ['average elixir 2.6-3.0, cheap cards early (Ice Spirit, Skeletons, Ice Golem, Cannon, The Log)', 'Ice Golem + Cannon or Ice Golem + Skeletons = Hog 8/10 at 7-8k', 'Ice Spirit + Musketeer = Hog 8/10 at 5-6k', 'Fireball + Musketeer: Hog 7/10', 'Firecracker + Skeletons = Hog Earthquake 8/10', 'Bomber + Skeletons = Goblin Drill 8/10', 'Fisherman + Hunter = Royal Giant 9/10'],
  'signal_pairs': [{'cards': ['Ice Golem', 'Cannon'], 'means': 'Hog Rider', 'p': 0.8}, {'cards': ['Ice Golem', 'Skeletons'], 'means': 'Hog Rider', 'p': 0.6}, {'cards': ['Ice Spirit', 'Musketeer'], 'means': 'Hog Rider', 'p': 0.8}, {'cards': ['Firecracker', 'Skeletons'], 'means': 'Hog Rider + Earthquake', 'p': 0.8}, {'cards': ['Bomber', 'Skeletons'], 'means': 'Goblin Drill', 'p': 0.8}, {'cards': ['Fisherman', 'Hunter'], 'means': 'Royal Giant', 'p': 0.9}, {'cards': ['Fireball', 'Musketeer'], 'means': 'Hog Rider', 'p': 0.7}],
  'how_to_beat': ['one cheap card per Hog (<= 4 elixir); building in the centre the moment it lands', 'a Hog 2.6 cycle returns the Hog every ~28 s single / 14 s double: always keep the Hog answer in hand', 'attack when they commit Hog + support (the Hog cannot defend); bring a tank (Hog 2.6 has no Inferno)', 'push the other lane in double elixir'],
  'sources': src('hog', 'read', 'decks_u5k', 'decks_9k'), 'confidence': 'high'},
 {'id': 'bait', 'win_conditions': ['Goblin Barrel', 'Skeleton Barrel', 'Wall Breakers', 'Rocket'],
  'recognise': ['Princess + Ice Spirit/Dart Goblin/Knight/Goblin Gang = Goblin Barrel 9/10', 'Princess + The Log = Log Bait 8/10', 'bait cards: Goblin Barrel, Princess, Goblin Gang, Dart Goblin, Skeleton Army, Bats, Wall Breakers, Rascals, Goblin Hut; Hyperbait = 5+ bait cards incl. 2 barrels'],
  'signal_pairs': [{'cards': ['Princess', 'Ice Spirit'], 'means': 'Goblin Barrel', 'p': 0.9}, {'cards': ['Princess', 'The Log'], 'means': 'Log Bait', 'p': 0.8}],
  'how_to_beat': ['save the small spell (Log/Arrows) for the Barrel; answer Princess with Fireball/Arrows/troop, Goblin Gang with Knight/Firecracker/Baby Dragon', 'against a lone Barrel on a healthy tower, Skeletons on the landing spot and keep the Log', 'spread troops vs Rocket (2-tile radius)', 'reset Inferno Tower at its 3rd tier', 'push the lane opposite their Princess; counter-push after every positive trade'],
  'sources': src('bait', 'read'), 'confidence': 'high'},
 {'id': 'control', 'win_conditions': ['Miner', 'Graveyard', 'P.E.K.K.A', 'Royal Hogs'],
  'recognise': ['Ice Wizard + Poison = Graveyard 8/10', 'Tombstone + Tornado = Graveyard 8/10 (5-6k)', 'Bomb Tower + Magic Archer = Miner ~85% (7-8k)', 'P.E.K.K.A with few bridge cards = PEKKA control'],
  'signal_pairs': [{'cards': ['Ice Wizard', 'Poison'], 'means': 'Graveyard', 'p': 0.8}, {'cards': ['Tombstone', 'Tornado'], 'means': 'Graveyard', 'p': 0.8}, {'cards': ['Bomb Tower', 'Magic Archer'], 'means': 'Miner', 'p': 0.85}],
  'how_to_beat': ['save splash / small spell for Graveyard skeletons', 'do not commit a tank killer on their side at 5 elixir', 'punish a 7-elixir P.E.K.K.A at the back in the other lane', 'chip patience: control wins on positive trades, so do not overcommit'],
  'sources': src('read', 'bridge', 'decks_9k'), 'confidence': 'medium'},
 {'id': 'siege', 'win_conditions': ['X-Bow', 'Mortar'],
  'recognise': ['a building dropped at/near the river or their bridge', 'X-Bow 3.0: X-Bow, Tesla, Knight, Archers, Skeletons, Electro/Ice Spirit, Fireball, The Log'],
  'how_to_beat': ['tank in its lane at the river during the 3.5 s deploy, or a centre building', 'kill it with Mini P.E.K.K.A (3 hits), Bowler, Flying Machine, Rocket (after it starts shooting)', 'push the other lane the moment an X-Bow lands (they have <= 4 elixir)', 'air pushes ignore X-Bow (ground only)', 'one full X-Bow cycle is 13+ elixir'],
  'sources': src('xbow'), 'confidence': 'high'},
 {'id': 'bridge-spam', 'win_conditions': ['Battle Ram', 'Bandit', 'Royal Ghost', 'Dark Prince', 'Ram Rider', 'Magic Archer', 'Golden Knight', 'Electro Wizard', 'Prince'],
  'recognise': ['Giant Skeleton + Lumberjack 9/10', 'Bandit + Furnace / Electro Wizard / Giant Skeleton / Lumberjack / Mother Witch 8-9/10', 'P.E.K.K.A + 2 bridge cards = PEKKA Bridge Spam; 3+ bridge cards = generic bridge spam'],
  'signal_pairs': [{'cards': ['Giant Skeleton', 'Lumberjack'], 'means': 'Battle Ram bridge spam', 'p': 0.9}, {'cards': ['Bandit', 'Furnace'], 'means': 'Battle Ram bridge spam', 'p': 0.85}],
  'how_to_beat': ['always hold a 3-4 elixir answer to the Ram; never spend 5+ in your back corner while they can bridge-spam', 'answer the Ram first, meet the slow P.E.K.K.A at the tower after', 'defender within 3.5 tiles of Bandit', 'stun at the start of a charge, not before', 'spend heavy cards only in double elixir or right after a defence'],
  'sources': src('bridge', 'read'), 'confidence': 'high'},
 {'id': 'low-trophy-homemade', 'win_conditions': ['Giant', 'Hog Rider', 'Battle Ram', 'Goblin Barrel', 'P.E.K.K.A', 'Witch', 'Wizard'],
  'recognise': ['under ~2,600 most decks are homemade: reads are weaker (6/10 after 3 cards on Trophy Road vs 8/10 in Ranked)', 'Arena 4-8 common cards: Mini P.E.K.K.A (48-83%), Wizard (46-63%), Valkyrie, Battle Ram, Giant, Hog Rider, Witch, Goblin Barrel', 'our own opponents (400-1,200): Goblins, Giant, Knight, Archers, Bats, Minions, Goblin Hut, Goblin Cage, Skeletons, Tombstone, Spear Goblins'],
  'how_to_beat': ['until a read is 7/10, keep three jobs covered: an air answer, a tank/building killer, a small spell', 'punish overcommitment (e.g. 13 elixir of Witch + Wizard + Barrel in one lane) in the other lane', 'kill the Witch first; save small spells for Goblin Barrel', 'Fireball does not kill a lone Wizard/Witch/Musketeer at these levels'],
  'sources': src('read', 'a4', 'a5', 'a6', 'a7', 'a8', 'ours'), 'confidence': 'medium'},
]
READ_RULES = ['after 3 cards the win condition is right ~8/10 in Ranked, ~6/10 on Trophy Road; after 2 cards 5-7/10, after 5 cards 8-9.5/10',
              'name a deck only at 7/10 or better; below that keep all three jobs covered (air answer, tank/building killer, small spell)',
              'let them play first; first 30 s = information', 'open with a card you do not need on defence, cheap, in the back',
              'after their 3rd card ask: does it point at one win condition? If yes keep its answer; if not keep the three jobs']
json.dump({'about': 'Archetypes: how to recognise each from the first 2-3 enemy cards (signal_pairs give the chance from trophycoach data), and how to play against each.', **META,
           'reading_rules': READ_RULES, 'reading_source': S['read'], 'archetypes': ARCH}, open(os.path.join(OUT, 'archetypes.json'), 'w'), indent=1)
print('archetypes', len(ARCH))

# ================= timing
T = []
def t(id, topic, rule_, numbers=None, sources=(), conf='high', note=None):
    d = {'id': id, 'topic': topic, 'rule': rule_, 'sources': list(sources), 'confidence': conf}
    if numbers: d['numbers'] = numbers
    if note: d['note'] = note
    T.append(d)
t('elixir-rates', 'phases', 'Start with 7. Single elixir 1 per 2.8 s (3:00-1:00 on the clock); double 1 per 1.4 s (last minute + first minute of overtime); triple ~1 per 0.93 s (last minute of overtime). Max 10.',
  {'start': 7, 'single_s_per_elixir': 2.8, 'double_s': 1.4, 'triple_s': 0.93, 'regen_starts_s': 2.8, 'last_minute_income': 43, 'first_two_minutes_income': 49}, src('elix', 'playbeat'),
  note='Overtime length: the beatdown guide implies 2 minutes (double then triple). Our Brain counts overtime as timer reset after <= 10 s; our results flag overtime on 119/328 matches, but several of those logs run only ~3:00. Check the results writer.')
t('card-cycle', 'cycle', 'A played card comes back after 4 more of your plays (8-card deck, 4 in hand).', {'plays_until_back': 4}, src('elix', 'hog'))
t('play-second', 'opening', 'Let the opponent play first when you can; the first ~30 s are for information. With a heavy deck always let them play first.', None, src('read', 'elix'))
t('opener', 'opening', 'If you must play first: a cheap card you do not need on defence, in the back. A 5+ opener shows your deck and invites a cheap counter. At most one card before they show one.', None, src('elix', 'read'))
t('count-enemy-elixir', 'elixir', 'Start their count at 7, add ~1 per 2.8 s (1.4 in double), subtract every card and Hero ability. If idle for several seconds assume 10. Push after they spend 6+.', {'push_after_spend': 6}, src('elix'))
t('leak', 'elixir', 'Sitting at 10 wastes ~0.36 elixir/s in single. Ranked losers leaked 5.13 elixir a game on average, winners 3.36. A short leak while holding the answer to a known threat is fine.', {'loser_leak': 5.13, 'winner_leak': 3.36}, src('elix'))
t('lead-decay', 'punish', 'An elixir lead fades as both bars fill: +4 in single elixir lasts ~11 s. Use it now.', {'plus4_lasts_s': 11}, src('elix'), 'medium')
t('punish-tank-back', 'punish', 'When they spend 5+ on a tank at the back (single elixir), push the opposite lane at once. A Golem at 10 leaves them 2; a 7-elixir P.E.K.K.A leaves <= 3.', None, src('elix', 'beat', 'bridge', 'a6'))
t('punish-xbow', 'punish', 'After an X-Bow lands they have <= 4: hit the other bridge with a fast win condition.', None, src('xbow'))
t('counter-push-timing', 'counter-push', 'Push on their 1st or 2nd play after they spend the card that answers your win condition, not the 3rd/4th. After a defence, put the win condition or support in front of survivors right away; best right after they spent 7-9 on one defence.', None, src('elix', 'playbeat'))
t('dont-split-mid-push', 'double elixir', 'Mid-push, answer the other lane with ONE cheap defender only, unless they would take a tower.', None, src('playbeat'), 'medium')
t('double-elixir', 'double elixir', 'Double elixir (clock 1:00): commit to the plan; beatdown starts its biggest push (a Giant then reaches the bridge with 7-10 elixir for support); cycle decks cycle the win condition more; push both lanes when you can afford a defender and an attack. Overspending on defence now is costly.', None, src('elix', 'playbeat', 'a7', 'hog'))
t('triple-elixir', 'triple elixir', 'Once triple elixir starts, put tanks in both lanes; do not wait for a perfect push.', None, src('playbeat'), 'medium')
t('tiebreak', 'overtime', 'If crowns are level when overtime ends, all towers drain evenly until the lowest one falls: the side with the lowest tower loses. Behind on lowest tower: any chip wins. Ahead: defend cheaply and only attack right after they spend.', None, src('elix'), 'medium')
t('spell-chip', 'end game', 'Casts to kill a full 3,052 HP Princess Tower: Rocket 9, Lightning 12, Fireball 20, Log 88. Finish thresholds Rocket 342, Lightning 265, Fireball 159, Log 35 (L11).', {'rocket': 342, 'lightning': 265, 'fireball': 159, 'log': 35}, src('spell'))
t('heavy-in-single', 'opening', 'Do not spend 7+ behind the King in single elixir (leaves <= 3 to defend the other lane); hold heavy cards until double elixir or right after a defence.', None, src('bridge'))
t('take-chip', 'defence', 'Take a little tower damage rather than commit to a play you cannot back up; do not spend elixir only to save tower HP.', None, src('read', 'playbeat', 'beat'))
t('king-activation', 'king', 'Waking your own King early (a troop pulled onto the King, or Tornado on an attacker) gives you a third shooter for the rest of the match; never let your spells touch THEIR King while both their towers stand.', None, src('tactics', 'hog'), 'medium',
  note='No trophycoach page read here covers King activation; rules come from our arena-tactics geometry and the Tornado line in the Hog guide.')
t('hero-ability-single-use', 'abilities', 'Since Aug 4 2026 Hero and Champion abilities are single-use per deployment (except Boss Bandit). Count their ability cost (1-5 elixir) in the enemy elixir.', None, src('gstein', 'gggob', 'elix'), 'medium')
json.dump({'about': 'Elixir, timing, phase and King rules.', **META, 'rules': T}, open(os.path.join(OUT, 'timing.json'), 'w'), indent=1)
print('timing', len(T))

# ================= counters-web
C = {}
def c(enemy, good, weak=(), notans=(), tips=(), sources=(), synergy=(), conf='high'):
    C[enemy] = {'counters': list(good), 'weak_counters_need_partner': list(weak), 'not_answers_alone': list(notans), 'tips': list(tips),
                'synergies_seen_in_meta_decks': list(synergy), 'sources': list(sources), 'confidence': conf}
c('Hog Rider', ['Cannon', 'Tesla', 'Goblin Cage', 'Bomb Tower', 'Inferno Tower', 'Mini P.E.K.K.A', 'Electro Wizard', 'Wizard', 'Skeleton Army', 'Goblin Gang', 'Tornado'],
  ['Knight', 'Archers', 'Dart Goblin'], ['Valkyrie', 'The Log', 'Fireball', 'Zap', 'Arrows', 'Musketeer', 'Princess', 'Firecracker', 'Skeletons'],
  ['building as it lands; <= 4 elixir per Hog', 'Skeleton Army into an unplayed Log = -3 for you'], src('hog', 'a7'), ['Musketeer', 'Cannon', 'Ice Golem', 'Ice Spirit', 'Skeletons', 'Fireball', 'The Log', 'Earthquake', 'Firecracker'])
c('Giant', ['Cannon', 'Bomb Tower', 'Goblin Cage', 'Goblin Hut', 'Barbarian Hut', 'Inferno Tower', 'Mini P.E.K.K.A', 'P.E.K.K.A', 'Lumberjack', 'Prince', 'Inferno Dragon', 'Hunter', 'Night Witch', 'Witch', 'Skeleton Army', 'Minion Horde', 'Elite Barbarians', 'Royal Recruits'],
  ['Tesla', 'Tombstone', 'Mortar', 'X-Bow', 'Knight', 'Minions', 'Musketeer'], ['Valkyrie', 'Mega Knight', 'Archers', 'Fireball', 'Lightning', 'Rocket', 'Zap', 'Arrows', 'The Log', 'Tornado', 'Freeze'],
  ['Cannon (3) is the cheapest full answer', 'kill its support first'], src('giant', 'beat'), ['Musketeer', 'Mini P.E.K.K.A', 'Wizard', 'Prince', 'Dark Prince', 'Minions', 'Archers', 'Fireball', 'Arrows', 'Electro Spirit', 'Spear Goblins'])
c('Golem', ['Inferno Tower', 'P.E.K.K.A', 'Inferno Dragon'], ['Bomb Tower', 'Tombstone', 'Goblin Cage', 'Skeleton Army'], [], ['punish the other lane when it is placed; its death damage wipes swarms'], src('beat'), ['Night Witch', 'Baby Dragon', 'Lumberjack', 'Phoenix', 'Elite Barbarians', 'Bomber', 'Arrows', 'Zap'])
c('Mega Knight', ['Knight', 'Mini P.E.K.K.A', 'Valkyrie', 'Inferno Dragon', 'Minion Horde', 'Inferno Tower', 'P.E.K.K.A', 'Giant Skeleton', 'Mighty Miner', 'Bowler', 'Prince', 'Elite Barbarians', 'Mega Knight'],
  ['Skeleton Army', 'Cannon', 'Tesla', 'Goblin Hut', 'X-Bow', 'Electro Wizard', 'Musketeer', 'Guards', 'Golden Knight', 'Goblin Cage', 'Ice Golem', 'Fisherman'], ['Zap', 'The Log', 'Arrows'],
  ['inside 3.5 tiles or Skeletons as jump bait', 'push the other lane after 7 elixir'], src('mk'), ['Prince', 'Bandit', 'Goblin Gang', 'Goblin Barrel', 'Dart Goblin', 'Skeleton Barrel', 'Bats', 'Zap', 'Arrows', 'Wall Breakers', 'Archer Queen'])
c('Prince', ['Skeleton Army', 'Goblin Gang', 'Mini P.E.K.K.A', 'Zappies', 'Prince', 'Elite Barbarians', 'Giant Skeleton', 'Mega Knight', 'P.E.K.K.A'],
  ['Knight', 'Valkyrie', 'Bomb Tower', 'Royal Ghost', 'Bandit', 'Tombstone', 'Lumberjack', 'Wizard', 'Witch', 'Goblins'], ['Cannon', 'Tesla', 'Ice Golem', 'Baby Dragon', 'Inferno Dragon', 'Bats'],
  ['stop it before 2.5 tiles of run'], src('prince', 'gggob'))
c('Dark Prince', ['Knight', 'Dark Prince'], ['Skeleton Army', 'Royal Ghost', 'Cannon', 'Tesla', 'Baby Dragon', 'Inferno Dragon', 'Bomb Tower', 'Inferno Tower', 'Bowler'], ['Ice Golem'],
  ['swarms around it, not in its path'], src('prince'))
c('Battle Ram', ['Skeleton Army', 'Mini P.E.K.K.A', 'Cannon', 'Mega Knight', 'Tesla', 'Tombstone', 'Bomb Tower', 'Inferno Tower', 'Barbarians', 'Goblin Cage'], [], ['Valkyrie', 'Knight', 'Skeletons'],
  ['building before it reaches the bridge; something for the 2 Barbarians'], src('bridge', 'a4'), ['P.E.K.K.A', 'Bandit', 'Royal Ghost', 'Magic Archer', 'Electro Wizard', 'Giant Skeleton', 'Lumberjack', 'Furnace'])
c('Ram Rider', ['Tesla', 'Bomb Tower', 'Barbarian Hut'], ['Cannon', 'Zap', 'Electro Wizard'], [], ['building as it crosses the bridge'], src('bridge'), ['Royal Ghost', 'Bandit', 'Wizard', 'Barbarian Barrel', 'Zap', 'Void'])
c('Bandit', ['Mini P.E.K.K.A', 'Knight'], [], [], ['defender within 3.5 tiles, in front'], src('bridge'), conf='medium')
c('Royal Ghost', ['Mini P.E.K.K.A'], [], [], ['spells and splash hit it while invisible; a ground troop in its path reveals it'], src('bridge'), conf='medium')
c('Royal Hogs', ['Skeleton Army', 'Goblin Gang', 'Valkyrie', 'Dark Prince', 'Bomb Tower', 'Wizard', 'Executioner', 'Bowler', 'Barbarians', 'Witch', 'Mega Knight'],
  ['Fireball', 'The Log', 'Fire Spirit', 'Furnace', 'Elite Barbarians', 'Firecracker', 'Mini P.E.K.K.A', 'Tesla', 'Cannon', 'Goblin Cage', 'Tombstone', 'Goblin Hut', 'Royal Delivery', 'Inferno Tower'],
  ['Knight', 'Electro Wizard', 'Arrows', 'Zap', 'Princess', 'Dart Goblin', 'Archers', 'Musketeer'], ['splash troop in the path after the jump; defence <= 5 elixir'], src('rh', 'a7'),
  ['Royal Recruits', 'Zappies', 'Flying Machine', 'Goblin Cage', 'Earthquake', 'Royal Delivery', 'Archer Queen', 'Cannon', 'Barbarian Barrel'])
c('Balloon', ['Tesla', 'Inferno Tower', 'Goblin Hut', 'Electro Wizard', 'Dart Goblin', 'Archers', 'Tornado', 'Musketeer', 'Minions'],
  ['Bomb Tower', 'Cannon', 'Goblin Cage', 'Rocket', 'Lightning'], ['Knight', 'Valkyrie', 'Mini P.E.K.K.A', 'Skeleton Army', 'Arrows', 'Zap', 'The Log', 'Fireball', 'Barbarian Barrel'],
  ['building before it crosses the river; air shooters behind the tower'], src('balloon', 'a8'), ['Lava Hound', 'Miner', 'Lumberjack', 'Freeze', 'Giant Snowball', 'Bomb Tower', 'Musketeer'])
c('X-Bow', ['Rocket', 'Bowler', 'Flying Machine', 'Mini P.E.K.K.A', 'Mega Knight', 'Valkyrie', 'Knight', 'Giant', 'P.E.K.K.A'], ['Lightning', 'Earthquake', 'Skeletons', 'Ice Spirit'], ['Fireball', 'The Log', 'Arrows', 'Zap'],
  ['tank at the river during deploy'], src('xbow'), ['Tesla', 'Knight', 'Archers', 'Skeletons', 'Electro Spirit', 'Ice Spirit', 'Fireball', 'The Log', 'Ice Wizard', 'Tornado'])
c('Goblin Barrel', ['The Log', 'Arrows', 'Barbarian Barrel', 'Valkyrie', 'Skeleton Army', 'Fireball'], ['Zap'], ['Cannon', 'Inferno Tower'], ['Log rolled from just behind the landing spot'], src('bait', 'a7'),
  ['Princess', 'Goblin Gang', 'Knight', 'Ice Spirit', 'Inferno Tower', 'Rocket', 'The Log', 'Dart Goblin'])
c('Skeleton Barrel', ['Archers', 'Dart Goblin', 'Bats', 'The Log', 'Zap', 'Electro Spirit', 'Ice Spirit', 'Arrows'], [], [], ['never Log it in the air'], src('bait'))
c('P.E.K.K.A', ['Skeleton Army', 'Goblin Gang', 'Inferno Tower', 'Guards'], [], [], ['bait Zap/big spell first; meet it at the tower after the Ram'], src('bridge'), ['Battle Ram', 'Bandit', 'Royal Ghost', 'Magic Archer', 'Electro Wizard', 'Fireball', 'Zap', 'Mini P.E.K.K.A', 'Spear Goblins', 'Minions'], conf='medium')
c('Mini P.E.K.K.A', ['Skeletons', 'Skeleton Army', 'Goblins', 'Spear Goblins', 'Minions', 'Bats'], [], [], ['1-3 elixir of swarm wins the trade'], src('a5', 'elix'))
c('Elite Barbarians', ['Mini P.E.K.K.A', 'Cannon', 'Skeleton Army'], [], [], ['keep the answer when they hold E-Barbs for the other lane'], src('beat'), conf='medium')
c('Witch', ['Valkyrie', 'Wizard', 'Witch', 'Lightning', 'Mini P.E.K.K.A', 'Knight'], [], ['Fireball'], ['kill the Witch first'], src('a6', 'a8', 'spell'), conf='medium')
c('Wizard', ['Rocket', 'Lightning', 'Mini P.E.K.K.A', 'Knight', 'Valkyrie'], [], ['Fireball'], ['Fireball leaves it on 67 (L11) / 519 (L7) HP'], src('spell', 'a5'), conf='medium')
c('Musketeer', ['Fireball (with tower or a 2nd unit)', 'Mini P.E.K.K.A', 'Knight', 'Valkyrie', 'Rocket'], [], ['Fireball'], ['Fireball leaves it on 33 HP at L11'], src('spell', 'a7'), conf='medium')
c('Magic Archer', ['Fireball', 'Tornado'], [], [], [], src('bridge'), conf='medium')
c('Electro Wizard', ['Fireball + Zap', 'Tornado'], [], ['Fireball'], [], src('bridge'), conf='medium')
c('Graveyard', ['Valkyrie', 'Arrows', 'The Log', 'Poison', 'Wizard', 'Bowler'], [], [], ['save splash for it'], src('read'), ['Poison', 'Ice Wizard', 'Tombstone', 'Tornado', 'Knight', 'Goblin Hut', 'Barbarian Barrel', 'Skeletons', 'Furnace'], conf='medium')
c('Elixir Golem', ['Mini P.E.K.K.A', 'Inferno Tower'], [], [], ['do not spend on blobs; killing it gives you 4 elixir'], src('elix', 'beat'), ['Battle Healer', 'Night Witch', 'Witch', 'Skeleton King'], conf='medium')
c('Inferno Tower', ['Zap', 'Electro Wizard', 'Electro Spirit', 'Earthquake', 'Lightning'], [], ['The Log'], ['reset at the top step (3rd tier), not the first'], src('bait', 'playbeat'))
c('Princess', ['Fireball', 'Arrows', 'The Log'], [], [], ['vs bait decks do not spend the Log on her'], src('bait', 'spell'))
c('Goblin Gang', ['Knight', 'Firecracker', 'Baby Dragon', 'The Log', 'Arrows', 'Valkyrie'], [], ['Fireball (alone)'], ['do not Log it in a bait deck'], src('bait'))
c('Minion Horde', ['Arrows', 'Fireball', 'Wizard', 'Baby Dragon'], [], ['Zap', 'The Log'], ['Arrows is the only small spell that kills it'], src('spell'))
c('Skeleton Dragons', ['Fireball', 'Musketeer', 'Wizard'], [], ['Arrows'], ['Arrows does not kill Skeleton Dragons'], src('a4'), conf='medium')
c('Mortar', ['Rocket', 'Knight', 'Battle Ram'], [], [], ['Rocket L7 (1,020) kills it'], src('a5'), conf='medium')

# annotate against counters.json (read-only)
cj = json.load(open(os.path.join(ROOT, 'data', 'counters.json')))
def base(n): return n.split(' (')[0].split(' + ')[0]
disagree = 0
for enemy, d in C.items():
    have = {x['card'] for x in (cj.get(enemy) or {}).get('counters', [])}
    avoid = {x['card'] for x in (cj.get(enemy) or {}).get('avoid', [])}
    d['in_counters_json'] = enemy in cj
    d['new_vs_counters_json'] = [x for x in d['counters'] if base(x) not in have]
    dis = []
    for x in d['not_answers_alone']:
        if base(x) in have: dis.append('counters.json lists %s as a counter; web says it does not stop %s alone' % (base(x), enemy))
    for x in d['counters']:
        if base(x) in avoid: dis.append('counters.json says avoid %s; web lists it as a counter of %s' % (base(x), enemy))
    if dis: d['disagreements'] = dis; disagree += len(dis)
json.dump({'about': 'Counters and synergies from public guides, per enemy card. new_vs_counters_json = web counters our table does not list; disagreements = where the web and data/counters.json differ. counters.json was NOT changed.', **META, 'cards': C},
          open(os.path.join(OUT, 'counters-web.json'), 'w'), indent=1)
print('counters-web', len(C), 'disagreements', disagree)

# ================= meta
import collections
R = [json.loads(l) for l in open(os.path.join(ROOT, 'matches', 'results.jsonl')) if l.strip().startswith('{')]
bands = collections.defaultdict(collections.Counter); nb = collections.Counter(); wb = collections.Counter()
for r in R:
    tb = r.get('trophiesBefore')
    if not tb: continue
    b = '<800' if tb < 800 else '800-1199' if tb < 1200 else '1200+'
    nb[b] += 1; wb[b] += r.get('result') == 'win'
    for k, v in (r.get('enemyCards') or {}).items():
        if v >= 5: bands[b][k] += 1
ours = {b: {'matches': nb[b], 'our_win_rate': round(wb[b] / nb[b], 2), 'enemy_card_share': {k: round(v / nb[b], 2) for k, v in bands[b].most_common(15)}} for b in nb}
META_ = {
 'about': 'Current meta (Season 90, Dec 2026) from public stats/guides, plus what OUR bots actually meet (matches/results.jsonl).', **META,
 'season': {'name': 'Season 90 "Fight the Holiday Spirit"', 'dates': '2026-12-07 to 2027-01-04', 'source': S['s90'],
            'new': ['Barbarian King (Champion, 7 elixir; Gauntlet Grab 3 elixir)', 'Archer Queen Evolution (first Champion Evo, 1 cycle, takes the Wild slot)'],
            'balance_dec8': {'nerfs': ['Hero Ice Wizard', 'Hero Valkyrie', 'Furnace (spawn 5->6 s)', 'Goblin Hut (2.2->2.4 s)', 'Royal Chef (cook speed halved)', 'Evo Elite Barbarians', 'Evo Battle Ram (repeat charge 573->286)', 'Evo Cannon (0.75 s barrage delay)'],
                             'buffs': ['Ram Rider (HP 1766->1861, hit 1.1->1.0 s)', 'P.E.K.K.A (dmg 842->867, HP 3760->3891, sight 5.5)', 'Void', 'Fisherman (1.3->1.1 s)', 'Golden Knight', 'Skeleton King', 'Little Prince', 'Executioner'],
                             'reworks': ['Giant Skeleton (sight 5.5)', 'Bowler (speed 45->60, Medium)', 'Hero Bowler']},
            'note': 'card-mechanics.json is from the 2023 RoyaleAPI snapshot; these 2026 changes are NOT in it (e.g. P.E.K.K.A, Ram Rider, Bowler speed).'},
 'bands': {
  'arena4_1000-1300': {'source': S['a4'], 'common_enemy_cards': {'Mini P.E.K.K.A': 0.83, 'Valkyrie': 0.60, 'Battle Ram': 0.52, 'Giant': 0.51}, 'levels': 'median 6-7', 'evo_share': '25/703 sides',
       'top_decks': [['Battle Ram', 'Cannon', 'Musketeer', 'Knight', 'Bomber', 'Skeletons', 'Fireball', 'Arrows'], ['Giant', 'Valkyrie', 'Musketeer', 'Mini P.E.K.K.A', 'Mega Minion', 'Knight', 'Goblin Hut', 'Goblin Cage'], ['Battle Ram', 'Barbarians', 'Cannon', 'Knight', 'Mega Minion', 'Mini P.E.K.K.A', 'Tombstone', 'Fireball'], ['Giant', 'Wizard', 'Mini P.E.K.K.A', 'Archers', 'Minions', 'Skeletons', 'Cannon', 'Fireball']]},
  'arena5_1300-1600': {'source': S['a5'], 'common_enemy_cards': {'Mini P.E.K.K.A': 0.68, 'Wizard': 0.63, 'Giant': 0.42, 'Battle Ram': 0.34, 'Hog Rider': 0.27}, 'levels': '7 (Giant 8, Fireball 6)',
       'top_decks': [['Hog Rider', 'Musketeer', 'Cannon', 'Knight', 'Skeletons', 'Electro Spirit', 'Fireball', 'Arrows'], ['Battle Ram', 'Wizard', 'Barbarians', 'Valkyrie', 'Mini P.E.K.K.A', 'Skeleton Dragons', 'Inferno Tower', 'Rocket'], ['Giant', 'Musketeer', 'Mini P.E.K.K.A', 'Knight', 'Archers', 'Minions', 'Fireball', 'Arrows'], ['Giant', 'Battle Ram', 'Wizard', 'Valkyrie', 'Barbarians', 'Mini P.E.K.K.A', 'Mega Minion', 'Goblin Cage']]},
  'arena6_1600-2000': {'source': S['a6'], 'common_enemy_cards': {'Mini P.E.K.K.A': 0.56, 'Wizard': 0.50, 'Hog Rider': 0.45, 'Witch': 0.35, 'Goblin Barrel': 0.27, 'Skeleton Army': 0.25, 'P.E.K.K.A': 0.23, 'Baby Dragon': 0.20}, 'levels': '7-8',
       'top_decks': [['Hog Rider', 'Musketeer', 'Cannon', 'Knight', 'Skeletons', 'Electro Spirit', 'Fireball', 'Zap'], ['Giant', 'Musketeer', 'Mini P.E.K.K.A', 'Knight', 'Archers', 'Minions', 'Fireball', 'Arrows'], ['Hog Rider', 'Goblin Barrel', 'Witch', 'Wizard', 'Valkyrie', 'Mini P.E.K.K.A', 'Skeleton Army', 'Baby Dragon'], ['P.E.K.K.A', 'Battle Ram', 'Hog Rider', 'Wizard', 'Valkyrie', 'Barbarians', 'Mini P.E.K.K.A', 'Skeleton Dragons']]},
  'arena7_2000-2300': {'source': S['a7'], 'common_enemy_cards': {'Mini P.E.K.K.A': 0.481, 'Wizard': 0.459, 'Witch': 0.391, 'Hog Rider': 0.369, 'Royal Hogs': 0.113, 'Royal Giant': 0.083, 'Royal Recruits': 0.064, 'Prince': 0.06, 'Three Musketeers': 0.053, 'Balloon': 0.05, 'Dark Prince': 0.049}, 'evo_share': 0.359, 'hero_share': 0.114},
  'arena8_2300-2600': {'source': S['a8'], 'common_enemy_cards': {'Wizard': 0.51, 'Witch': 0.49, 'Hog Rider': 0.35, 'Goblin Barrel': 0.33}, 'most_faced_deck': ['Goblin Barrel', 'Hog Rider', 'Witch', 'Wizard', 'Valkyrie', 'Mini P.E.K.K.A', 'Skeleton Army', 'Arrows']},
  'under_5000': {'source': S['decks_u5k'], 'date': '2026-12-20 (7-day window, 83,131 decks)', 'deck_types_usage': {'Hog Rider': 0.188, 'Royal Hogs': 0.103, 'Log Bait': 0.086, 'Giant Beatdown': 0.074, 'Mega Knight': 0.062, 'X-Bow': 0.045, 'PEKKA Control': 0.032, 'Miner Control': 0.029, 'Balloon': 0.027, 'Witch': 0.024, 'Royal Giant': 0.024, 'Prince': 0.023, 'Ram Rider': 0.021},
       'lists': {'Hog Rider': ['Skeletons', 'Musketeer', 'Hog Rider', 'Fireball', 'Ice Golem', 'Cannon', 'The Log', 'Ice Spirit'], 'Royal Hogs': ['Royal Recruits', 'Zappies', 'Flying Machine', 'Royal Hogs', 'Arrows', 'Fireball', 'Barbarian Barrel', 'Goblin Cage'], 'Log Bait': ['Knight', 'Princess', 'Ice Spirit', 'Inferno Tower', 'Goblin Barrel', 'The Log', 'Rocket', 'Goblin Gang'], 'Giant Beatdown': ['Wizard', 'Goblins', 'Giant', 'Skeletons', 'Fire Spirit', 'Prince', 'Electro Spirit', 'Spear Goblins'], 'Mega Knight': ['Dart Goblin', 'Goblin Gang', 'Bats', 'Goblin Barrel', 'Goblin Cage', 'Zap', 'Skeleton Barrel', 'Mega Knight'], 'X-Bow': ['Archers', 'Knight', 'Skeletons', 'Electro Spirit', 'X-Bow', 'Tesla', 'Fireball', 'The Log'], 'PEKKA Control': ['P.E.K.K.A', 'Mini P.E.K.K.A', 'Spear Goblins', 'Minions', 'Skeleton Dragons', 'Rocket', 'Barbarians', 'Battle Ram'], 'Miner Control': ['Balloon', 'Skeletons', 'Musketeer', 'Miner', 'Bomb Tower', 'Giant Snowball', 'Barbarian Barrel', 'Ice Golem']},
       'note': 'no win rates published under 9,000; the band is very wide (0-5,000).'},
  'top_9000plus_ranked': {'source': S['decks_9k'], 'date': '2026-12-20 (82,631 decks; win rates over 11 days of Ranked)',
       'decks': [{'type': 'Hog Rider', 'usage': 0.134, 'win': 0.481, 'cards': ['Cannon', 'Musketeer', 'Skeletons', 'Ice Golem', 'Hog Rider', 'The Log', 'Ice Spirit', 'Fireball']},
                 {'type': 'Mega Knight', 'usage': 0.098, 'win': 0.514, 'cards': ['Prince', 'Mega Knight', 'Archer Queen', 'Bandit', 'Goblin Gang', 'Arrows', 'Zap', 'Wall Breakers']},
                 {'type': 'Royal Hogs', 'usage': 0.086, 'win': 0.516, 'cards': ['Cannon', 'Royal Hogs', 'Archer Queen', 'Ice Spirit', 'Royal Delivery', 'Earthquake', 'The Log', 'Skeletons']},
                 {'type': 'Log Bait', 'usage': 0.063, 'win': 0.50, 'cards': ['Goblin Barrel', 'Knight', 'Princess', 'Ice Spirit', 'Goblin Gang', 'The Log', 'Inferno Tower', 'Rocket']},
                 {'type': 'Golem Beatdown', 'usage': 0.052, 'win': 0.502, 'cards': ['Elite Barbarians', 'Mini P.E.K.K.A', 'Zap', 'Golem', 'Phoenix', 'Night Witch', 'Bomber', 'Arrows']},
                 {'type': 'Ram Rider', 'usage': 0.038, 'win': 0.536, 'cards': ['Royal Ghost', 'Barbarian King', 'Zap', 'Void', 'Wizard', 'Ram Rider', 'Bandit', 'Barbarian Barrel']},
                 {'type': 'PEKKA Bridge Spam', 'usage': 0.036, 'win': 0.531, 'cards': ['Battle Ram', 'Electro Wizard', 'Royal Ghost', 'P.E.K.K.A', 'Bandit', 'Magic Archer', 'Fireball', 'Zap']},
                 {'type': 'Skeleton King', 'usage': 0.025, 'win': 0.546, 'cards': ['Skeleton Army', 'Skeleton King', 'Witch', 'Night Witch', 'Elixir Golem', 'Goblin Curse', 'Rage', 'Void']},
                 {'type': 'E-Giant Tornado', 'usage': 0.024, 'win': 0.512, 'cards': ['Electro Giant', 'Bowler', 'Baby Dragon', 'Mother Witch', 'Lightning', 'Goblin Hut', 'Tornado', 'Barbarian Barrel']},
                 {'type': 'Miner Control', 'usage': 0.023, 'win': 0.521, 'cards': ['Giant Snowball', 'Balloon', 'Musketeer', 'Barbarian Barrel', 'Skeletons', 'Miner', 'Ice Golem', 'Bomb Tower']}]},
  'pro_lists_with_forms': {'source': S['gg'], 'date': '2026-12-12', 'note': 'top-4 of the last King vs King week (Dec 1-7): Giant Skeleton Bridge Spam (Evo Battle Ram, Evo Lumberjack, Hero Electro Wizard, Giant Skeleton, Bandit, Furnace, Arrows, Heal Spirit), Mortar Bait, Graveyard, Log Bait; plus Hog 2.6, Royal Hogs Recruits, Minion Giant, X-Bow, Golem Night Witch, Lava Hound, Hyperbait.'}},
 'ours': {'note': 'enemy cards seen in 5+ frames, share of our matches by trophies-before (account-a mostly; 0-1,200 trophies). Our bots play BELOW the public bands.', 'bands': ours},
 'takeaways': ['At our 400-1,200 trophies opponents are mostly Training-Camp-style Giant/Knight/Goblins/Archers decks with Goblin Hut/Goblin Cage/Tombstone; from 1,300 Hog Rider, Wizard, Witch, Goblin Barrel and Battle Ram take over, so Hog and Barrel answers matter next.',
               'Mini P.E.K.K.A is in 48-83% of decks at 1,000-2,300: keep a 1-3 elixir swarm answer.', 'Hog Rider is the most played deck type at every band.',
               'Top players use 2 Evolutions + 1 Hero (66.9% of Ranked sides); low-trophy players mostly none (25 of 703 sides at Arena 4).']}
json.dump(META_, open(os.path.join(OUT, 'meta.json'), 'w'), indent=1)
print('meta bands', len(META_['bands']), 'ours', {b: v['matches'] for b, v in ours.items()})

# ================= evolutions + heroes
EVO = {'slots': {'rule': 'Three form slots: Evolution (Arena 3), Hero (Arena 5), Wild (Arena 10 / ~3,000 trophies). Max 2 Evolutions (2nd goes in Wild). A Champion takes the Hero slot (or Wild). Archer Queen Evo takes Wild and merges the other two (2 forms). Default top layout: 2 Evos + 1 Hero (66.9% of Ranked sides).', 'sources': src('evo', 'f2p', 'a7')},
       'evo_cycle_rule': 'An Evolution card is played as its evolved form after it has been cycled N times (N = "cycles" below, 1-2); the evolved copy is visible in hand. Count it like a normal card for elixir.',
       'evolutions': [
  {'card': 'Knight', 'tier': 'S', 'cycles': 2, 'does': 'takes much less damage while it is not attacking', 'play_against': 'do not waste damage on it while it walks; hit it when it is swinging'},
  {'card': 'Skeletons', 'tier': 'S', 'does': 'unchanged in S90 (details not on page)'},
  {'card': 'Royal Giant', 'tier': 'S', 'does': 'best win-condition Evo (details not on page)'},
  {'card': 'Valkyrie', 'tier': 'A'}, {'card': 'Archers', 'tier': 'A'},
  {'card': 'Executioner', 'tier': 'A', 'does': 'axe hits through a line of troops; base dmg 179->186 (S90)'},
  {'card': 'Bats', 'tier': 'A'}, {'card': 'Goblin Barrel', 'tier': 'A', 'does': 'adds a decoy barrel (Log the real one); base first hit 0.4->0.3 s'},
  {'card': 'Cannon', 'tier': 'B', 'does': 'fires an area barrage with knockback; 0.75 s barrage delay since Dec 8, so place it slightly earlier'},
  {'card': 'Electro Giant', 'tier': 'B'}, {'card': 'Royal Ghost', 'tier': 'B'},
  {'card': 'Witch', 'tier': 'B', 'cycles': 1, 'does': 'heals when a first-wave skeleton dies, can go above its starting HP', 'play_against': 'kill the skeletons with splash all at once or kill the Witch first'},
  {'card': 'Barbarians', 'tier': 'B'}, {'card': 'Skeleton Barrel', 'tier': 'B'},
  {'card': 'Elite Barbarians', 'tier': 'C', 'cycles': 1, 'does': 'throws spears (192 since Dec 8, no longer one-shots Spirits) and rages nearby troops'},
  {'card': 'Battle Ram', 'tier': 'C', 'does': 'knocks troops back 2 tiles while charging; charges again (repeat charge 286 since Dec 8); leaves 2 Evo Barbarians', 'play_against': 'a building that survives the first charge takes half damage from later charges'},
  {'card': 'Mega Knight', 'tier': 'C', 'cycles': 1}, {'card': 'Tesla', 'tier': 'C'}, {'card': 'Wall Breakers', 'tier': 'C'},
  {'card': 'Royal Hogs', 'tier': 'C', 'does': '43 landing damage per hog to troops under it', 'play_against': 'hold swarms until the hogs land'},
  {'card': 'Furnace', 'tier': 'C', 'does': 'Fire Spirit spawn 6 s (was 5)'}, {'card': 'Giant Snowball', 'tier': 'C'}, {'card': 'Wizard', 'tier': 'C'},
  {'card': 'Giant', 'tier': 'C', 'cycles': 1, 'does': 'below half HP it leaves a Rage trail that boosts troops behind it', 'play_against': 'kill it before half HP or splash the troops behind it'},
  {'card': 'Mirror', 'tier': 'C', 'cycles': 2, 'does': 'copies the last card (its Evo if it has one) for +1 elixir'},
  {'card': 'Goblin Drill', 'tier': 'D'},
  {'card': 'Archer Queen', 'tier': 'unranked', 'cycles': 1, 'does': 'adds 2 Sneaky Archers; ability makes the squad invisible and faster-hitting (DPS boost removed Dec 16)'}],
       'all_evos_with_pictures_in_card_art_extra': 'archers, baby-dragon, barbarians, bats, battle-ram, bomber, cannon, dart-goblin, electro-dragon, executioner, firecracker, furnace, giant-snowball, goblin-barrel, goblin-cage, goblin-drill, goblin-giant, hunter, ice-spirit, inferno-dragon, knight, lumberjack, mega-knight, mortar, musketeer, pekka, royal-ghost, royal-giant, royal-hogs, royal-recruits, skeleton-army, skeleton-barrel, skeletons, tesla, valkyrie, wall-breakers, witch, wizard, zap (+ hero-ev1 forms)',
       'heroes': [
  {'card': 'Electro Wizard', 'ability': 'Surging Strikes', 'cost': 2, 'ranked_use': 0.077}, {'card': 'Ice Wizard', 'ability': 'Frosty Fella', 'cost': 2, 'ranked_use': 0.047, 'does': 'companion (81 HP since Dec 8), 4.5 s, no slow after'},
  {'card': 'Berserker', 'ability': 'Savage Survival', 'cost': 3}, {'card': 'Valkyrie', 'ability': 'Wild Whirlwind', 'cost': 3, 'ranked_use': 0.11, 'does': 'dash 5.0 tiles, 10% damage reduction (Dec 8)'},
  {'card': 'Tombstone', 'ability': 'Regal Revival', 'cost': 5}, {'card': 'Dark Prince', 'ability': 'Destructive Dismount', 'cost': 3},
  {'card': 'Bowler', 'ability': 'Stone Swish', 'cost': 2, 'does': 'ability damage 366'}, {'card': 'Balloon', 'ability': 'Coffin Cadets', 'cost': 2, 'does': 'Skeletrooper targets the nearest ground troop within 6 tiles: keep ground air-defenders 1-2 tiles further back'},
  {'card': 'Magic Archer', 'ability': 'Triple Threat', 'cost': 2}, {'card': 'Barbarian Barrel', 'ability': 'Rowdy Reroll', 'cost': 1},
  {'card': 'Mega Minion', 'ability': 'Wounding Warp', 'cost': 2}, {'card': 'Goblins', 'ability': 'Banner Brigade', 'cost': 1, 'does': 'when the last Goblin falls a banner stays briefly; 1 elixir calls 2 Goblins to it'},
  {'card': 'Wizard', 'ability': 'Fiery Flight', 'cost': 1}, {'card': 'Ice Golem', 'ability': 'Snowstorm', 'cost': 2},
  {'card': 'Knight', 'ability': 'Triumphant Taunt', 'cost': 2, 'does': 'pulls enemy fire onto the Knight (protects a Hog or a Musketeer)'}, {'card': 'Mini P.E.K.K.A', 'ability': 'Breakfast Boost', 'cost': 1, 'does': 'save for a full meter'},
  {'card': 'Musketeer', 'ability': 'Trusty Turret', 'cost': 3}, {'card': 'Giant', 'ability': 'Heroic Hurl', 'cost': 2, 'does': 'grabs a troop within 2 tiles and throws it; buildings cannot be thrown', 'play_against': 'answer Hero Giant with buildings, or melee after the Hurl is spent'}],
       'hero_rules': ['abilities are single-use per deployment since Aug 4 2026 (Boss Bandit excepted)', 'first Hero costs 200 Hero Coins (from Arena 5); free pass gives 75 a season', 'use a Hero only on a card that is on the field when you need it, in a deck that already works'],
       'gaps': 'Most Evo/Hero ability numbers are not on the public pages read (Fandom refused automated reads, HTTP 402). Hero ability effects listed only where a page described them.',
       'sources': src('evo', 'heroes', 's90', 'giant', 'balloon', 'a7', 'gggob', 'f2p')}
json.dump({'about': 'Evolutions and Heroes (Season 90, Dec 2026).', **META, **EVO}, open(os.path.join(OUT, 'evolutions.json'), 'w'), indent=1)
print('evolutions', len(EVO['evolutions']), 'heroes', len(EVO['heroes']))

# ================= new cards (not in card-mechanics.json)
NEW = [
 {'card': 'Goblinstein', 'elixir': 5, 'rarity': 'Champion', 'type': 'Troop', 'arena': 18, 'what': 'two units, a Doctor and a Monster, each with a job; ability lasts 3.5 s (was 4), single-use', 'stats': {'doctor_damage': 135, 'monster_hp': 2240, 'ability_dps': 188, 'level': 'L11 (patch notes)'}, 'counters_seen': ['Cannon', 'Fisherman', 'Tesla'], 'sources': src('gstein', 'gggob', 'ds'), 'confidence': 'medium', 'note': 'PocketTactics lists it as 2 elixir (+5 ability): conflicting; 5 is the card cost on 3 other pages.'},
 {'card': 'Rune Giant', 'elixir': 4, 'rarity': 'Epic', 'type': 'Troop', 'released': '2025-01-06', 'what': 'medium-speed melee giant; enchants the 2 nearest friendly troops so every 3rd attack deals bonus damage', 'stats': {'hp_L11': 2803, 'damage_L11': 120, 'hit_speed_s': 1.5}, 'sources': src('sk_rune', 'pt'), 'confidence': 'medium', 'note': 'nerfed Oct 19 2026 (trophycoach rune-giant-nerf page, not read).'},
 {'card': 'Boss Bandit', 'elixir': 6, 'rarity': 'Champion', 'type': 'Troop', 'what': 'melee champion; ability turns her invisible and teleports her back; the only champion whose ability can be used repeatedly', 'stats': {'hp': 2624, 'damage': 223}, 'sources': src('pt', 'gstein'), 'confidence': 'low', 'note': 'Elixir unclear: PocketTactics shows "1 (6 for ability)"; likely 6 card + ability. Check in-game.'},
 {'card': 'Little Prince', 'elixir': 3, 'rarity': 'Champion', 'type': 'Troop', 'what': 'single-target ranged troop that hits air and ground; ability (cost given as 1 or 3 by different pages) summons the melee tank Guardienne; damage 104->110 (Dec 8)', 'sources': src('pt', 'mmall', 's90'), 'confidence': 'medium'},
 {'card': 'Goblin Machine', 'elixir': 5, 'rarity': 'Legendary', 'type': 'Troop', 'what': 'melee + ranged goblin vehicle; 56 tower damage noted', 'sources': src('pt', 'gggob'), 'confidence': 'low'},
 {'card': 'Berserker', 'elixir': 2, 'rarity': 'Common', 'type': 'Troop', 'what': 'cheap short-range melee; Hero form (Savage Survival, 3 elixir) released Aug 2026; seen in Hyperbait lists', 'sources': src('pt', 'heroes', 'gg'), 'confidence': 'medium'},
 {'card': 'Spirit Empress', 'elixir': '3 (ground) / 6 (flying)', 'rarity': 'Legendary', 'type': 'Troop', 'released': '2025-07 (Season 73)', 'what': 'dual-form: played on foot (3) when you have < 6 elixir, riding a flying spirit dragon (6) when you have more; form is fixed once deployed', 'stats': {'hp_L11': 1254, 'damage_L11': 307, 'range_tiles': 4.5, 'hit_speed_s': 1.5, 'speed': 'Medium', 'note': 'page did not split stats by form'}, 'sources': src('mmse', 'pt'), 'confidence': 'medium'},
 {'card': 'Goblin Demolisher', 'elixir': 4, 'rarity': 'Rare', 'type': 'Troop (ranged)', 'what': 'no ability text found', 'sources': src('pt', 'gggob'), 'confidence': 'low'},
 {'card': 'Goblin Curse', 'elixir': 2, 'rarity': 'Epic', 'type': 'Spell', 'what': 'curses units in a 3-tile radius; an enemy that dies while cursed turns into a Goblin for you; seen in the Skeleton King top deck', 'sources': src('pt', 'decks_9k', 'gggob'), 'confidence': 'medium'},
 {'card': 'Suspicious Bush', 'elixir': 2, 'rarity': 'Rare', 'type': 'Troop', 'what': 'a bush that walks to buildings; Bush Goblins come out when it breaks or dies', 'sources': src('pt'), 'confidence': 'low'},
 {'card': 'Vines', 'elixir': 3, 'rarity': 'Epic', 'type': 'Spell', 'what': '2.5-tile radius; 192 damage (48 to Crown Towers)', 'sources': src('pt'), 'confidence': 'low'},
 {'card': 'Void', 'elixir': 3, 'rarity': 'Epic', 'type': 'Spell', 'what': '2.5-tile radius; damage depends on how many units it hits (960 / 480 / 228 at the level shown; 144/72/48 to towers); buffed Dec 8 (first hit 1.0->0.8 s); in the Ram Rider and Skeleton King top decks', 'sources': src('pt', 's90', 'decks_9k'), 'confidence': 'medium'},
 {'card': 'Barbarian King', 'elixir': 7, 'rarity': 'Champion', 'type': 'Troop', 'released': '2026-12 (Season 90)', 'what': 'Rage builds from enemy cards played (4 to activate); Gauntlet Grab (3 elixir) deals 563 in a 5.5-tile radius to air and ground (419 to Crown Towers since Dec 16); damage 419, hit speed 1.4 s (Dec 16)', 'sources': src('s90'), 'confidence': 'medium'},
 {'card': 'Minion Giant', 'what': 'win condition of a Dec 2026 pro list (Minion Giant, Evo Bats, Evo Cannon, Hero Ice Wizard, Knight, Skeletons, Barbarian Barrel, Lightning); no stats found; trophycoach has a counter guide (not read)', 'sources': src('gg'), 'confidence': 'low'},
 {'card': 'Heal', 'what': 'picture in card-art-extra (heal.png); no current card page found', 'confidence': 'low'},
 {'card': 'Rocket Silo / Barbarian Launcher / Wizard Trio / Warmth / Baby Goblins / Fire Spirits / Super Hog Rider / Super Knight', 'what': 'pictures in data/card-art-extra; likely event or mode-only cards; no public stat page found', 'confidence': 'low'},
]
json.dump({'about': 'Cards newer than our 120 (not in data/card-mechanics.json). Stats are partial: the wiki and stat sites with full tables refused automated reads (Fandom 402, RoyaleAPI/StatsRoyale/noff.gg 403) and RoyaleAPI cr-api-data stopped updating in Oct 2023.', **META, 'cards': NEW,
           'how_to_fill': 'Best route: our own replay-watch labels (tools/replay-watch.py) + the in-game card info screen read by OCR, or Isidro opening the Fandom pages in his browser.'},
          open(os.path.join(OUT, 'new-cards.json'), 'w'), indent=1)
print('new-cards', len(NEW))

# ================= towers
mech = json.load(open(os.path.join(ROOT, 'data', 'card-mechanics.json')))['derived']['towers']
TOW = {'about': 'Tower troops, Princess and King Tower numbers, and King activation.', **META,
 'princess_tower_by_level': {'from_level': 1, 'hp': mech['princess_hp_by_level'], 'damage': mech['princess_damage_by_level'], 'source': S['mech'], 'note': 'our logs read full tower HP exactly on these values (outbox/2026-12-20-card-mechanics.md)'},
 'king_tower_by_level': {'from_level': 1, 'hp': mech['king_hp_by_level'], 'source': S['mech']},
 'geometry': mech.get('geometry'),
 'tower_troops': [
  {'name': 'Tower Princess', 'hp': 3052, 'damage': 109, 'hit_speed_s': 0.8, 'range': 7.5, 'targets': 'air+ground', 'ability': 'none, the baseline'},
  {'name': 'Cannoneer', 'hp': 2680, 'damage': 252, 'hit_speed_s': 2.5, 'range': 7.0, 'targets': 'ground only', 'ability': 'big single shots; cannot hit Balloon/Lava Hound/Minions; weak vs swarms', 'play_against': 'air win conditions and swarms'},
  {'name': 'Dagger Duchess', 'hp': 2730, 'damage': 64, 'hit_speed_s': 0.6, 'range': 7.0, 'targets': 'air+ground', 'ability': 'stores daggers (up to 8, ~1 per 0.9 s) while idle and bursts them on the next target', 'play_against': 'send a cheap troop first to empty the stack, then the real push'},
  {'name': 'Royal Chef', 'hp': 2870, 'damage': 76, 'hit_speed_s': 1.1, 'range': 7.0, 'targets': 'air+ground', 'ability': 'cooks pancakes that raise a nearby friendly troop one level; halved cook speed since Dec 8 (first level-up 13 s, was 7)'}],
 'tower_troop_note': 'trophycoach says "about Level 14" but its Tower Princess HP (3,052) is our L11 value, and other sites give Cannoneer 2,616 HP / Duchess 3,204 HP at L11: treat these as rough (confidence low). Unlock levels not checked.',
 'tower_troop_sources': src('towers') + ['https://mobilematters.gg/guides/clash-royale/tower-troops-listed'],
 'king_activation': {
  'rules': ['The King Tower sleeps until it takes damage or one of its own Princess Towers falls.', 'Wake YOUR King: pull an attacker so it hits the King (a cheap troop touching the King corner), or Tornado an attacker over it; an awake King shoots for the rest of the match (third tower).',
            'Never wake THEIR King while both their Princess Towers stand: no spells that overlap it, no Log up the middle.', 'Losing a Princess Tower wakes the King on that side automatically.'],
  'our_geometry': 'data/card-mechanics.json derived.king_activation_zone_tiles; data/arena-tactics.json king-activation-bait, tornado-king-activation, no-waking-their-king',
  'sources': src('tactics', 'hog', 'balloon'), 'confidence': 'medium'}}
json.dump(TOW, open(os.path.join(OUT, 'towers.json'), 'w'), indent=1)

# ================= interactions
I = []
def i(id, rule_, numbers=None, sources=(), conf='high'):
    d = {'id': id, 'rule': rule_, 'sources': list(sources), 'confidence': conf}
    if numbers: d['numbers'] = numbers
    I.append(d)
i('building-targeters', 'Hog Rider, Giant, Golem, Balloon, Royal Hogs, Battle Ram, Ram Rider (rider hits troops), Royal Giant, Electro Giant, Goblin Giant, Elixir Golem, Wall Breakers, Lava Hound go for the nearest building and ignore troops (except where noted).', None, src('hog', 'giant', 'rh', 'balloon', 'mech'))
i('lock-on', 'Once an attacker has locked on your tower, a building dropped later does NOT pull it (Hog, Battle Ram, Balloon). X-Bow keeps its target until it dies or is interrupted.', None, src('hog', 'bridge', 'balloon', 'xbow'))
i('pull-range', 'A building only pulls if the attacker sees it before your tower: place it inside the attacker\'s sight (Giant sight 7.5, Battle Ram 6.5) and closer than the tower. Our computed best tiles per attacker: card-mechanics.json derived.pulls and pull_latest_drop_Y.', {'giant_sight': 7.5, 'battle_ram_sight': 6.5}, src('giant', 'bridge', 'mech'))
i('river-jumpers', 'Hog Rider, Royal Hogs and Ram Rider jump the river anywhere; Battle Ram, Prince, Dark Prince, Giant walk over a bridge.', None, src('rh', 'tactics'))
i('charges', 'Prince doubles its next hit after 2.5 tiles unstopped (783 L11); Dark Prince after 3 tiles (532 splash) and has a 240 shield; Battle Ram/Ram Rider charge; a stun or a troop in the path resets the charge.', {'prince_charge_tiles': 2.5, 'dark_prince_charge_tiles': 3.0}, src('prince', 'bridge'))
i('stun-reset', 'Zap and Electro Wizard stun 0.5 s; Zap, Electro Wizard, Electro Spirit, Ice Spirit reset Inferno Tower/Inferno Dragon ramps and charges. Reset an Inferno at its top step; stun a Ram as its charge starts. The Log does not reset Inferno.', {'stun_s': 0.5}, src('bridge', 'bait', 'playbeat', 'prince'))
i('inferno-ramp', 'Inferno Tower steps up every ~1.5 s to 847 per tick at L11; Lightning resets but does not kill it (1,057 vs 1,748 HP).', {'top_tick_L11': 847, 'step_s': 1.5}, src('playbeat', 'hog'))
i('mega-knight-jump', 'Mega Knight jumps at ground targets 3.5-5 tiles away (~2x damage), walks inside 3.5; deploy splash hits what is under it; splash radius 1.3.', {'jump_min': 3.5, 'jump_max': 5.0, 'splash_r': 1.3, 'deploy_s': 1.0}, src('mk'))
i('bandit-dash', 'Bandit dashes at targets 3.5-6 tiles away for 389 (L11) and cannot be hit while dashing.', {'dash_min': 3.5, 'dash_max': 6}, src('bridge'))
i('death-damage', 'Balloon drops a 240 bomb on death (L11); Golem\'s death damage wipes swarms; Giant Skeleton\'s bomb clears pushes; Elixir Golem splits and gives the defender elixir.', {'balloon_death_L11': 240}, src('balloon', 'beat', 'gg', 'elix'))
i('knockback', 'Evo Battle Ram knocks troops back 2 tiles while charging; Evo Cannon barrage knocks back (0.75 s delay); The Log and Fireball push small troops back.', {'evo_ram_knockback_tiles': 2}, src('evo', 's90'), 'medium')
i('deploy-times', 'Most troops take ~1 s to deploy (Mega Knight 1 s); X-Bow 3.5 s (act during it); Goblin Barrel goblins hit 0.3 s after landing. Exact per-card deploy_s is in card-mechanics.json units[].deploy_s.', {'xbow_deploy_s': 3.5, 'barrel_first_hit_s': 0.3}, src('mk', 'xbow', 'bait', 'mech'))
i('tornado', 'Tornado radius 5.5 tiles, ~2 s pull; cannot move buildings; drags troops onto the King to wake it.', {'radius': 5.5}, src('hog', 'xbow', 'balloon'))
i('spell-radii', 'Rocket radius 2; Freeze radius 3, 3.5 s; Arrows a 4-tile circle (3 volleys); Fireball ~2.5; Vines/Void 2.5; Goblin Curse 3.', {'rocket': 2, 'freeze': 3, 'freeze_s': 3.5, 'arrows': 4, 'fireball': 2.5}, src('bait', 'balloon', 'mech', 'pt'), 'medium')
i('crown-tower-reduction', 'Spells do reduced damage to Crown Towers (Fireball 159, Rocket 342, Lightning 265, Log 35 at L11; Fireball cut 172->159 on Sep 8 2026).', None, src('spell'))
i('air-ground', 'Mega Knight, P.E.K.K.A, Valkyrie, Giant Skeleton, Golem, X-Bow, Mortar, Cannoneer tower troop cannot hit air.', None, src('mk', 'xbow', 'towers'))
i('cycle', 'A played card returns after 4 more plays; Hero/Champion abilities are once per deployment (Boss Bandit excepted).', None, src('elix', 'gstein'))
i('retarget-general', 'Ground troops attack the nearest target they can see; when that target dies they pick the next nearest. Pulling = giving them a nearer target before they lock on. (General mechanic; the exact retarget rules were not on the pages read.)', None, src('hog', 'bridge', 'tactics'), 'medium')
json.dump({'about': 'How troops interact: targeting, lock-on, charges, stuns, ranges, deploy, death damage. Per-card numbers live in data/card-mechanics.json (2023 data; S90 changes in meta.json).', **META, 'rules': I},
          open(os.path.join(OUT, 'interactions.json'), 'w'), indent=1)

# ================= progression
PR = {'about': 'Progression for a new account: what to level, how to spend gold, forms. Feeds tools/deck-builder.py and the auto-upgrade agent (gold only; gems and real money stay off).', **META,
 'rules': [
  {'rule': 'Pick ONE main deck and put gold into its 8 cards; switching decks resets both your gold and your timing.', 'sources': src('f2p', 'a7'), 'confidence': 'high'},
  {'rule': 'Gold order: win condition first, then the card that answers the most common enemy win condition (a building: Cannon/Goblin Cage/Inferno Tower vs Giant/Hog/Battle Ram; Arrows vs Goblin Barrel), then the key spell, then the tank killer, then support, then cycle cards.', 'sources': src('f2p', 'a4', 'a5', 'a6', 'a8'), 'confidence': 'high'},
  {'rule': 'Exception: spare gold can take any card from level 1 to 9 cheaply (a Common costs 7,625 gold for those 8 levels).', 'numbers': {'common_L1_to_L9_gold': 7625}, 'sources': src('f2p'), 'confidence': 'medium'},
  {'rule': 'Level 11->15 costs 215,000 gold per card whatever the rarity (1,720,000 for a deck); 15->16 120,000 per card. Bring the whole deck to 15 before any 16.', 'numbers': {'L11_to_L15_gold_per_card': 215000, 'L15_to_L16': 120000}, 'sources': src('f2p'), 'confidence': 'medium'},
  {'rule': 'Cards needed L11->15 per card: Common 13,000, Rare 2,700, Epic 350, Legendary 41, Champion 26.', 'sources': src('f2p'), 'confidence': 'medium'},
  {'rule': 'Forms: Evolution slot at Arena 3, Hero at Arena 5 (first Hero 200 Hero Coins; free pass gives 75/season; extra coins become gems 1:1), Wild at Arena 10. Use Wild Shards on an Evolution of a main-deck card. Most decks at 1,000-2,600 run no forms: a form is a bonus on a deck that already works.', 'sources': src('f2p', 'a4', 'a5', 'a6', 'a8'), 'confidence': 'high'},
  {'rule': 'Lucky Chests skip copies of max-level cards while you own < 60 max cards (since Feb 23 2026); do not max spare Commons to game it.', 'sources': src('f2p'), 'confidence': 'medium'},
  {'rule': 'Free income: daily battle rewards, free Pass Royale track (Hero Coins, Wild Shards, gems, gold crates), Clan Gifts (up to 10 a season, up to 850 gold each), Mastery tasks (gold). Request/donate in a clan.', 'sources': src('f2p'), 'confidence': 'medium'},
  {'rule': 'Do not spend gems on cosmetics.', 'sources': src('f2p'), 'confidence': 'high'},
  {'rule': 'Level gaps matter at low trophies: arena medians are 6-7 (Arena 4), 7 (Arena 5), 7-8 (Arena 6-7), ~8 (Arena 8, Giant/Royal Giant 9). Our cards are L3-5 vs ~L6 enemies.', 'sources': src('a4', 'a5', 'a6', 'a7', 'a8', 'ours'), 'confidence': 'high'}],
 'deck_upgrade_orders_seen': {'Hog Cycle': ['Hog Rider', 'Cannon', 'Musketeer'], 'Training Camp Giant': ['Giant', 'Musketeer', 'Mini P.E.K.K.A'], 'Goblin Barrel Witch': ['Goblin Barrel', 'Witch', 'Mini P.E.K.K.A'], 'P.E.K.K.A Battle Ram': ['P.E.K.K.A', 'Battle Ram'], 'Battle Ram Wizard': ['Battle Ram', 'Wizard'], 'Battle Ram Giant': ['Giant', 'Wizard']},
 'for_account-a': 'Our deck is the "Training Camp Giant" list with Spear Goblins in place of Fireball. The public list runs Fireball; we own Fireball (L3), Goblin Cage (L3) and Tombstone (L3). Upgrade order from the guides: Giant -> Musketeer -> Mini P.E.K.K.A.',
 'gaps': 'Trade tokens, King-level gates, Star Points and Evolution shard costs were not on the pages read.'}
json.dump(PR, open(os.path.join(OUT, 'progression.json'), 'w'), indent=1)

# ================= modes
MO = {'about': 'Game modes in brief.', **META, 'modes': [
 {'mode': 'Trophy Road', 'what': 'Main ladder by trophies and arenas (Arena 4 Spell Valley 1,000-1,300, Arena 5 Builder\'s Workshop 1,300-1,600, Arena 6 P.E.K.K.A\'s Playhouse 1,600-2,000, Arena 7 Royal Arena 2,000-2,300, Arena 8 Frozen Peak 2,300-2,600). Your own card levels. Seasonal holiday road to 1,000 seasonal trophies in S90. Our bots play here.', 'sources': src('a4', 'a5', 'a6', 'a7', 'a8', 's90')},
 {'mode': 'Ranked (Path of Legends)', 'what': 'Competitive 1v1 from 13,500 trophies (raised from 13,000 on Dec 7 2026). Seven Leagues: Master I-III, Champion, Grand Champion, Royal Champion, Ultimate Champion (rating + top-3 Hall of Fame). Own card levels; the season\'s boosted cards play at your King Tower level. League resets each season.', 'sources': src('ranked', 's90')},
 {'mode': 'Overtime and tiebreak', 'what': 'Regulation 3:00 (double elixir in the last 1:00). Level crowns -> overtime (first part double, then triple elixir; next tower wins). Still level at the end: all towers drain evenly until the lowest falls, so the side with the lowest tower loses.', 'sources': src('elix', 'playbeat'), 'confidence': 'medium'},
 {'mode': 'C.H.A.O.S / events', 'what': 'Rotating modifier modes (C.H.A.O.S Draft Dec 7-21, Legends of C.H.A.O.S Dec 21-Jan 4), Choose Your Path, Reigning Champ, Crown Series, Daily Puzzles. Rules differ: do not mix their logs into ladder training without a mode tag.', 'sources': src('s90')}]}
json.dump(MO, open(os.path.join(OUT, 'modes.json'), 'w'), indent=1)
print('towers/interactions/progression/modes', len(TOW['tower_troops']), len(I), len(PR['rules']), len(MO['modes']))
