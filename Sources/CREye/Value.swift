import Foundation

// MARK: The value engine (Isidro, Dec 19 2026: "Make the bot SMART so it adapts to change in play style etc. we need a
// perfect player.. uses math and probability and does it matter to defend if we can get king tower pfirst etc")
//
// 1 race math: how long my push on their side needs to take their tower (or King), and how long their push on my side
//   needs to take mine, from card HP/dps (data/cards-db.json) and the tower numbers read on screen. When mine clearly
//   comes first and the crowns say that wins (overtime, their King, or a crown they can't answer before the clock
//   ends), add to my push or delay theirs cheaply instead of a full defence (rule race-push).
// 2 expected value: every rule's candidate (the BRAIN collects them all instead of stopping at the first) plus "wait"
//   gets a score in elixir: elixir trade (value killed - spent), tower damage prevented or dealt, and the chance they
//   can answer (their likely hand and elixir). The old order breaks ties and wins unless another candidate is clearly
//   better (CR_EYE_V_MARGIN). One switch: value-engine.
// 3 their play style, learned during the match: how often they cross first, what a push of theirs costs, which lane,
//   whether they defend at the bridge or at the tower, and whether they punish my pushes. It tilts the scores.
// 4 priors from data: rule A/B trials (data/rule-trials.json), the loss review (outbox/loss-review-2026-12-19.md) and
//   the counter table's trade labels (data/counters.json). Every number below names where it comes from; numbers that
//   are design choices are knobs (Brain.knob) and say so.
// Foundation only: the phone build (Clash Pilot) compiles every file in Sources/CREye.

/// One unit for the race math (one badge = one unit). y is where it stands on the floor (feet), reference px.
struct VUnit {
    var x: Int, y: Int
    var hp: Double, dps: Double
    var pxps: Double            // walking speed, reference px a second (0: a building)
    var range: Double           // tiles
    var bOnly: Bool             // hits buildings only
    var building: Bool
    var air: Bool, hitsAir: Bool
    var elixir: Double          // its share of its card's elixir
    var delay: Double = 0       // seconds before it acts (deploy time)
    var card: String? = nil     // its card, when named (spell kill checks at real levels)
}

struct VTower { let x: Int, y: Int; let hp: Double; let max: Double; let dps: Double; let king: Bool; let lane: String }

struct SimOut {
    var ttk: Double? = nil      // seconds until the tower falls (nil: not within the horizon)
    var dmg = 0.0, dmg10 = 0.0  // tower damage within the horizon / within 10 s
    var killed = 0.0, killed10 = 0.0   // elixir worth of attackers dead
    var defLeft: [Double] = []  // each defender's HP left, as a share of its full HP
}

/// What the value engine keeps through a match: the opponent's style, the towers' full HP, the last race, my drop spots.
final class ValueMemory {
    var towerMax: [String: Int] = [:]          // "me" / "them" / "myKing" / "theirKing": highest HP read (confirmed)
    var maxVotes: [String: [Int: Int]] = [:]   // side -> a higher HP read -> how many times it was read
    var lastRead: [String: Int] = [:]
    // style
    var firstCross = (them: 0, me: 0)
    var lastAcross = (me: -99.0, them: -99.0)
    var myEpisodes = 0, punished = 0
    var myEpisodeOn = false, punishOpen: Double? = nil
    var defendOpen: Double? = nil, bridge = 0, late = 0
    var styleNote = "", styleNoteT = -99.0
    var race: (t: Double, mine: Double, theirs: Double?, target: String, king: Bool, ends: Bool)? = nil
    // vary-spots: each card's last drop spots this match
    var spots: [String: [(x: Int, y: Int)]] = [:]
    // vary-spot-any: every troop or building of mine dropped this match, whatever the card (spot and time)
    var drops: [(x: Int, y: Int, t: Double)] = []
    var lastPlay: Suggestion? = nil
    var diffs = 0, frames = 0
}

enum Value {
    // Towers (data/royaleapi/cards_stats.json): PrincessTower 1400 HP at level 1, TowerPrincessProjectile 50 damage every
    // 0.8 s, range 7.5 tiles; KingTower 2400 HP, KingProjectile 50 damage every 1.0 s. Towers and cards both grow ~10% a
    // level, so the level factor is read from a tower's full HP and every unit's level-1 stats (cards-db) are scaled by it.
    static let princessHP1 = 1400.0, princessDps1 = 50.0 / 0.8, kingHP1 = 2400.0, kingDps1 = 50.0
    static let towerRange = 7.5, towerHalf = 1.5   // tiles (a Princess tower is 3x3)
    static let deployS = 1.0                       // deploy_time 1000 ms for 115 of 123 characters in cards_stats
    /// spells on a crown tower (cards_stats crown_tower_damage_percent): Arrows, Fireball, Zap -70%, the Log -80%
    static func towerShare(_ spell: String) -> Double { CardDB.norm(spell) == "thelog" ? 0.2 : 0.3 }
    static func knob(_ k: String, _ d: Double) -> Double { Brain.knob(k, d) }
    /// The level factor for one card (review Dec 20 2026 A5). cards-db stores stats at the rarity's FIRST level (Common 1,
    /// Rare 3, Epic 6, Legendary 9, Champion 11), but this used to scale them by the tower ratio as if they were level 1:
    /// Epics x1.36, Legendaries x1.8, Champions x2.17 too strong (The Log 523 instead of 290 at L11), Commons 15% too weak.
    /// Now: the level a tower of full HP mul x 1400 belongs to (CardDB.princessHP), then the card's own curve from its
    /// first level (CardDB.atLevel, +10% a level). mul == 1 (no tower read) = level 1 as before.
    static func lvMul(_ card: String, mul: Double) -> Double {
        let hp = mul * princessHP1
        let lv = (CardDB.princessHP.enumerated().min { abs(Double($0.element) - hp) < abs(Double($1.element) - hp) }?.offset ?? 0) + 1
        return CardDB.atLevel(1, card, max(lv, CardDB.firstLevel(card)))
    }
    /// self-test (main selftest): Knight L11 1766 HP / 202 damage, Golem L11 ~5120, The Log L11 ~290 (card-mechanics.json)
    static func levelChecks() -> [(Bool, String)] {
        let m11 = Double(CardDB.princessHP[10]) / princessHP1
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) / b < 0.03 }
        let kn = Double(CardDB.get("Knight")?.hp ?? 0) * lvMul("Knight", mul: m11)
        let go = Double(CardDB.get("Golem")?.hp ?? 0) * lvMul("Golem", mul: m11)
        let lg = Double(CardDB.get("The Log")?.damage ?? 0) * lvMul("The Log", mul: m11)
        return [(near(kn, 1766), "level: Knight L11 HP \(Int(kn)) (want 1766)"), (near(go, 5120), "level: Golem L11 HP \(Int(go)) (want 5120)"),
                (near(lg, 290), "level: The Log L11 damage \(Int(lg)) (want 290)")]
    }

    static let troopRecs = CardDB.all.values.filter { $0.type == "Troop" && $0.hp != nil && $0.dps != nil }
    static func median(_ a: [Double]) -> Double { let s = a.sorted(); return s.isEmpty ? 0 : s[s.count / 2] }
    /// an unnamed badge with no deck to go by: the median troop of cards-db (720 HP, 95 dps at level 1)
    static let anyTroop = (hp: median(troopRecs.map { Double($0.hp!) }), dps: median(troopRecs.map { Double($0.dps!) }))
    /// an unnamed big badge (size 20+): the median of the tanks in Brain.tanks (~2000 HP, ~100 dps)
    static let anyTank: (hp: Double, dps: Double) = {
        let t = troopRecs.filter { Brain.tanks.contains(CardDB.norm($0.name)) }
        return (median(t.map { Double($0.hp!) }), median(t.map { Double($0.dps!) }))
    }()
    /// per-badge average of a deck's troops (a swarm card makes many badges, so each card counts once per unit)
    static func deckUnit(_ deck: [String]) -> (hp: Double, dps: Double)? {
        var hp = 0.0, dps = 0.0, n = 0.0
        for c in deck { guard let r = CardDB.get(c), r.type == "Troop", let h = r.hp, let d = r.dps else { continue }
            let k = Double(max(1, r.count ?? 1)); hp += Double(h) * k; dps += Double(d) * k; n += k }
        return n > 0 ? (hp / n, dps / n) : nil
    }

    static func units(_ card: String, x: Int, y: Int, mul: Double, delay: Double = deployS) -> [VUnit] {
        if CardDB.norm(card) == "goblinbarrel" { return Array(units("Goblins", x: x, y: y, mul: mul, delay: 1.1).prefix(3)) }  // 3 Goblins
        guard let r = CardDB.get(card), r.type != "Spell" else { return [] }
        let k = max(1, r.count ?? 1), lm = lvMul(card, mul: mul)
        let u = VUnit(x: x, y: y, hp: Double(r.hp ?? 0) * lm, dps: Double(r.dps ?? 0) * lm,
                      pxps: r.type == "Building" ? 0 : CardDB.pxPerSecond(card), range: r.range ?? 1, bOnly: r.buildingsOnly == true,
                      building: r.type == "Building", air: r.air == true, hitsAir: r.hitsAir == true,
                      elixir: Double(r.elixir) / Double(k), delay: delay, card: r.name)
        var out = Array(repeating: u, count: k)
        // a building that lets troops out (Dec 20 2026, data/card-mechanics.json at the rarity's first level, L3, like
        // cards-db): the Goblin Cage's Brawler (485 HP, 159 every 1.1 s, 1.5 tiles/s) once the cage is broken (~3.5 s
        // of a tank's hits); a Tombstone's 2 Skeletons at once and 4 when it breaks (38 HP, 38 a second each)
        func unit(_ hp: Double, _ dps: Double, _ tps: Double, _ rng: Double, _ d: Double) -> VUnit {
            VUnit(x: x, y: y, hp: hp * lm, dps: dps * lm, pxps: tps * Arena.tileH, range: rng, bOnly: false, building: false,
                  air: false, hitsAir: false, elixir: 0, delay: d)
        }
        switch CardDB.norm(card) {
        case "goblincage": out.append(unit(485, 159 / 1.1, 1.5, 0.8, delay + 3.5))
        case "tombstone": out += [unit(38, 38, 1.5, 0.5, delay), unit(38, 38, 1.5, 0.5, delay)] + Array(repeating: unit(38, 38, 1.5, 0.5, delay + 2.5), count: 4)
        default: break
        }
        return out
    }

    /// A spell's hit on the units around (x, y): radius as Arena.kingKeepOut minus 2 (Arrows 4 tiles in the game).
    /// Returns the elixir worth it killed. share (Dec 20 2026): the part of a named unit's HP the spell takes at my
    /// spell's level against their likely level (Brain.spellShare; their King ~2 levels above mine), so "Arrows kill
    /// Goblins" is checked at the levels really met; an unnamed unit, or levels unknown: damage x mul (equal level).
    static func spell(_ card: String, x: Int, y: Int, mul: Double, on us: inout [VUnit], share: ((String) -> Double?)? = nil) -> Double {
        guard let r = CardDB.get(card), r.type == "Spell", let d = r.damage else { return 0 }
        let rad = Arena.kingKeepOut(card) - 2 + 0.3, ground = Brain.groundOnlySpell(card), lm = lvMul(card, mul: mul)
        var killed = 0.0
        for i in us.indices where us[i].hp > 0 && Arena.tiles(us[i].x, us[i].y, x, y) <= rad && !(ground && us[i].air) {
            if let k = us[i].card, let sh = share?(k) { us[i].hp -= us[i].hp * min(1, sh) } else { us[i].hp -= Double(d) * lm }
            if us[i].hp <= 1e-6 { us[i].hp = 0; killed += us[i].elixir }
        }
        return killed
    }

    /// Attackers walk at a tower; defenders (troops or buildings standing in the way) fight them. A troop-hitter fights
    /// the first defender standing instead of the tower; a building-hitter only turns to a building. Defenders and the
    /// tower hit the front attacker. 0.25 s steps.
    static func sim(_ atk0: [VUnit], _ def0: [VUnit], _ tw: VTower, horizon: Double) -> SimOut {
        var atk = atk0, def = def0, hp = tw.hp, out = SimOut()
        let dt = 0.25
        func tps(_ u: VUnit) -> Double { u.pxps / Arena.tileH }
        func eta(_ u: VUnit, _ reach: Double) -> Double {
            let d = Arena.tiles(u.x, u.y, tw.x, tw.y) - towerHalf - reach
            return u.delay + (d <= 0 ? 0 : (tps(u) > 0 ? d / tps(u) : .infinity))
        }
        var reach = atk.map { eta($0, $0.range) }
        let inRange = atk.map { eta($0, towerRange) }
        var dead = atk.map { $0.hp <= 0 }
        let full = def.map { max(1, $0.hp) }
        var t = 0.0
        while t < horizon && hp > 0 {
            t += dt
            let alive = atk.indices.filter { !dead[$0] }
            if alive.isEmpty { break }
            for i in alive {
                if let j = def.indices.first(where: { def[$0].hp > 0 && def[$0].delay <= t && (atk[i].bOnly ? def[$0].building : true) }) {
                    def[j].hp -= atk[i].dps * dt; reach[i] += dt      // fighting, not walking
                } else if reach[i] <= t {
                    hp -= atk[i].dps * dt; out.dmg += atk[i].dps * dt; if t <= 10 { out.dmg10 += atk[i].dps * dt }
                }
            }
            let front = alive.sorted { reach[$0] < reach[$1] }
            // a building-hitter of mine standing in front (my Giant, tank-in-front) soaks but does not hit troops
            for j in def.indices where def[j].hp > 0 && def[j].delay <= t && def[j].dps > 0 && !(def[j].bOnly && !def[j].building) {
                if let i = front.first(where: { atk[$0].hp > 0 && (!atk[$0].air || def[j].hitsAir) }) { atk[i].hp -= def[j].dps * dt }
            }
            if let i = front.first(where: { atk[$0].hp > 0 && inRange[$0] <= t }) { atk[i].hp -= tw.dps * dt }
            for i in alive where atk[i].hp <= 0 { dead[i] = true; out.killed += atk[i].elixir; if t <= 10 { out.killed10 += atk[i].elixir } }
            if hp <= 0 { out.ttk = t }
        }
        out.defLeft = def.indices.map { max(0, def[$0].hp) / full[$0] }
        return out
    }

    /// What a tower's damage is worth in elixir. A full Princess tower = CR_EYE_V_TOWER elixir (design choice, default
    /// 20: each side earns ~90 elixir in regulation (5 + 120/2.8 + 60/1.4) and a match is usually decided by 1-2 towers,
    /// so a tower is worth 20-45; the low end keeps elixir trades in play). Half of it comes with the HP, half when it
    /// falls (a crown). A King is worth 1.5 towers (it ends the match).
    /// MY towers (Isidro, Dec 19 2026: "try to ALWAYS WIN.. AND DONT GET HIT.. no tower damage is our priority") count
    /// CR_EYE_V_MINE times as much (default 3), and every HP counts (80% with the HP, 20% at the fall), so HP lost
    /// weighs well above elixir trades and above damage dealt.
    static func towerValue(_ dmg: Double, _ tw: VTower, mine: Bool = false) -> Double {
        let te = knob("CR_EYE_V_TOWER", 20) * (tw.king ? 1.5 : 1) * (mine ? knob("CR_EYE_V_MINE", 3) : 1)
        let d = min(dmg, max(0, tw.hp)), hpShare = mine ? 0.8 : 0.5
        return te * (hpShare * d / max(1, tw.max) + (tw.hp > 0 && dmg >= tw.hp ? 1 - hpShare : 0))
    }

    static let defenceRules: Set<String> = ["defend-counter", "defend-king-bait", "arrows-locked", "arrows-lead", "defend-fireball", "defend-swarm", "defend-land-on",
        "defend-air", "defend-tank-inferno", "defend-tank", "defend-building", "defend-knight", "kite-centre", "defend-ranged", "guard-open-lane",
        "bait-king-centre", "tank-in-front", "escort-first"]
    static func isDefence(_ g: Suggestion) -> Bool { g.action == "play" && defenceRules.contains(g.rule) }

    // Loss review 2026-12-19 (tools/loss-review.py, 17 lost matches, 57 tower moments). Shares of the moments that
    // ended with the tower falling, used as extra weight on the damage the sim expects:
    static let waitedWith4 = 10.0 / 24      // "Waited 3+ s with 4+ elixir while they crossed": 24 moments, 10 falls
    static let waitedWithCounter = 7.0 / 29 // "Had the counter in hand and waited": 29 moments, 7 falls
    static let attackedBefore = 5.0 / 19    // "Spent elixir on attack in the 10 s before": 19 moments, 5 falls

    /// Rule A/B trials (data/rule-trials.json + the finished matches): win rate with the rule on minus off, each with a
    /// Beta(1,1) prior and shrunk by n/(n+10) (10 = the trial's own "needs 10 matches an arm" line), times
    /// CR_EYE_V_TRIAL elixir (default 2: a rule that wins every match more is worth 2 elixir a play; design choice).
    static let trialPrior: [String: Double] = {
        guard let plan = RuleTrials.load(RuleTrials.defaultPath) else { return [:] }
        var out: [String: Double] = [:]
        for (r, ab) in RuleTrials.stats(plan, matchesDir: RuleTrials.defaultMatches) {
            let pa = Double(ab.a.wins + 1) / Double(ab.a.matches + 2), pb = Double(ab.b.wins + 1) / Double(ab.b.matches + 2)
            let n = Double(min(ab.a.matches, ab.b.matches))
            out[r] = (pa - pb) * n / (n + 10)
        }
        return out
    }()
    /// the counter table's trade label for my card against a named attacker: positive +0.5, even 0, negative -0.5 elixir
    static func tradeLabel(_ mine: String, against: [String]) -> Double {
        for a in against { if let p = Counters.get(a)?.counters.first(where: { CardDB.norm($0.card) == CardDB.norm(mine) }) {
            return p.elixir_trade == "positive" ? 0.5 : p.elixir_trade == "negative" ? -0.5 : 0 } }
        return 0
    }

    /// bait-king-centre spots (Isidro, Dec 19 2026: "use bait close to king tower center of the lanes so both towers can
    /// give firepower to defend"): low, between the lanes, by my King (x ~400-565, y ~930-1010), off its footprint
    /// (x 411-552, y 946-1060). Never the top middle near the river.
    static func baitSpots(_ lane: String, building: Bool) -> [(x: Int, y: Int)] {
        let l: [(Int, Int)] = building ? [(394, 932), (404, 975), (400, 1005)] : [(429, 932), (445, 938), (404, 975), (404, 1000), (394, 932)]
        return lane == "left" ? l.map { (x: $0.0, y: $0.1) } : l.map { (x: 964 - $0.0, y: $0.1) }
    }
    /// the top middle: between the lanes and above y 900 (too easy for the other side to kill a troop there).
    /// no-top-middle (Isidro, Dec 20 2026: "just goes dead center"): widened from x 400-565 / y < 860 to x 380-585 /
    /// y < 900; only the low King spots (y 930+) may be in the middle.
    static func topMiddle(_ x: Int, _ y: Int) -> Bool { x >= 380 && x <= 585 && y < 900 }
}

// MARK: the field as units, and the towers
struct VFrame {
    var threats: [String: [VUnit]] = ["left": [], "right": []]   // their troops on my side
    var home: [String: [VUnit]] = ["left": [], "right": []]      // my troops on my half
    var push: [String: [VUnit]] = ["left": [], "right": []]      // my troops on their half
    var theirDef: [String: [VUnit]] = ["left": [], "right": []]  // their troops on their half
    var named: [String: [String]] = ["left": [], "right": []]    // named attackers on my side
    var mulMe = 1.0, mulThem = 1.0
}

extension Brain {
    func vMul(_ k: String, base: Double) -> Double { max(0.8, Double(vmem.towerMax[k] ?? Int(base)) / base) }

    // MARK: levels for kill checks (Dec 20 2026, card mechanics: in 295 logged matches their King was L6 160 times, L5 63,
    // L7 50, L4 22; ours L4. Kill tables at equal level mislead: our Arrows L5 (210) kill L6 Archers (190) but not L8)
    /// my King level, from my towers' full HP read on screen (a Princess tower table number)
    var myKingLevel: Int? { vmem.towerMax["me"].flatMap { CardDB.kingLevel(towerHP: $0) } }
    /// their King level: from their towers' full HP once read, else mine + CR_EYE_LEVEL_GAP (2)
    var theirKingLevel: Int? {
        vmem.towerMax["them"].flatMap { CardDB.kingLevel(towerHP: $0) } ?? myKingLevel.map { $0 + Int(Brain.knob("CR_EYE_LEVEL_GAP", 2)) }
    }
    /// a card of mine: its level in data/collection.json while the guest (account-a) plays, else my King's level
    func myLevel(_ c: String) -> Int? {
        let guest = Tuning.account.map { $0 == "account-a" } ?? (!myDeck.isEmpty && myDeck.allSatisfy { CardDB.collection[CardDB.norm($0)] != nil })
        if guest, let l = CardDB.collection[CardDB.norm(c)] { return l }
        return myKingLevel
    }
    /// the part of a unit of theirs' HP one cast of my spell takes: my spell at its level, their card at their King's
    /// level (nil: a level is unknown or the card has no number)
    func spellShare(_ spell: String, on target: String) -> Double? {
        guard let d = CardDB.get(spell)?.damage, let h = CardDB.get(target)?.hp, h > 0, let ml = myLevel(spell), let tl = theirKingLevel else { return nil }
        return CardDB.atLevel(d, spell, ml) / CardDB.atLevel(h, target, tl)
    }

    func vEnemy(_ b: Blob, mul: Double) -> VUnit {
        let feet = b.y + Arena.badgeToFeet, air = airOf(b) ?? false
        if let k = kindOf(b), let r = CardDB.get(k), r.type != "Spell", var u = Value.units(k, x: b.x, y: feet, mul: mul, delay: 0).first {
            u.air = air || CardDB.flies(r); return u }
        let d = b.size >= 20 ? Value.anyTank : (Value.deckUnit(theirDeckKnown) ?? Value.anyTroop)
        return VUnit(x: b.x, y: feet, hp: d.hp * mul, dps: d.dps * mul, pxps: b.size >= 20 ? CardDB.pxPerSecond("Giant") : walkPxps(nil), range: 1, bOnly: false, building: false,
                     air: air, hitsAir: true, elixir: b.size >= 20 ? 5 : 1.5, delay: 0)
    }
    func vMine(_ b: Blob, mul: Double, t: Double) -> VUnit {
        let feet = b.y + Arena.badgeToFeet
        var card: String? = nil
        if let g = giant, abs(g.x - b.x) < 80, abs(g.y - b.y) < 90 { card = giantName }
        else if let p = placed.filter({ !CardDB.isSpell($0.key) && t - $0.value.t < 20 && lane(of: $0.value.x) == lane(of: b.x) })
                    .max(by: { $0.value.t < $1.value.t }) { card = p.key }
        if let c = card, let u = Value.units(c, x: b.x, y: feet, mul: mul, delay: 0).first { return u }
        let d = Value.deckUnit(myDeck) ?? Value.anyTroop
        return VUnit(x: b.x, y: feet, hp: d.hp * mul, dps: d.dps * mul, pxps: CardDB.pxPerSecondMedium, range: 1, bOnly: false, building: false,
                     air: false, hitsAir: true, elixir: 1.5, delay: 0)
    }
    func vFrame(_ s: GameState) -> VFrame {
        var f = VFrame()
        f.mulMe = vMul("me", base: Value.princessHP1); f.mulThem = vMul("them", base: Value.princessHP1)
        let river = Int(Layout.riverY)
        for b in s.enemies {
            let ln = lane(of: b.x)
            if b.y > river - 50 { f.threats[ln]!.append(vEnemy(b, mul: f.mulThem)); if let k = kindOf(b) { f.named[ln]!.append(k) } }
            else if b.y >= 230 && b.y < river - 20 && !(b.y < 300 && abs(b.x - Arena.theirKing.x) < 120) { f.theirDef[ln]!.append(vEnemy(b, mul: f.mulThem)) }
        }
        for b in s.mine where b.size >= 5 {
            // on their half, or a survivor walking up from just below the river (the counter-push rules' 640-760 band)
            if b.y < river + 120 && !(b.y >= river - 30 && s.enemies.contains { $0.y > river - 50 && self.lane(of: $0.x) == lane(of: b.x) }) {
                f.push[lane(of: b.x)]!.append(vMine(b, mul: f.mulMe, t: s.t)) }
            else { f.home[lane(of: b.x)]!.append(vMine(b, mul: f.mulMe, t: s.t)) }
        }
        return f
    }
    /// my tower in a lane, or my King once that tower is down
    func vMyTower(_ ln: String, _ s: GameState) -> VTower? {
        if myTowerDown.contains(ln) {
            let mx = Double(vmem.towerMax["myKing"] ?? Int(Value.kingHP1))
            return VTower(x: Arena.myKing.x, y: Arena.myKing.y, hp: Double(s.myKing ?? vmem.lastRead["myKing"] ?? Int(mx)), max: mx,
                          dps: Value.kingDps1 * mx / Value.kingHP1, king: true, lane: ln)
        }
        let hp = (ln == "left" ? s.myLeft : s.myRight) ?? vmem.lastRead[ln == "left" ? "myLeft" : "myRight"]
            ?? vmem.towerMax["me"] ?? vmem.towerMax["them"] ?? Int(Value.princessHP1)
        let mx = Double(vmem.towerMax["me"] ?? hp)
        return VTower(x: ln == "left" ? 289 : 674, y: 903, hp: Double(hp), max: mx, dps: Value.princessDps1 * mx / Value.princessHP1, king: false, lane: ln)
    }
    /// their tower in a lane, or their King once that tower is down
    func vTheirTower(_ ln: String, _ s: GameState) -> VTower? {
        if enemyTowerDown.contains(ln) {
            let mx = Double(vmem.towerMax["theirKing"] ?? Int(Value.kingHP1))
            return VTower(x: Arena.theirKing.x, y: Arena.theirKing.y, hp: Double(s.enemyKing ?? vmem.lastRead["theirKing"] ?? Int(mx)), max: mx,
                          dps: Value.kingDps1 * mx / Value.kingHP1, king: true, lane: ln)
        }
        // a tower whose number has not been read yet is taken as full
        let hp = (ln == "left" ? s.enemyLeft : s.enemyRight) ?? vmem.lastRead[ln == "left" ? "enemyLeft" : "enemyRight"]
            ?? vmem.towerMax["them"] ?? vmem.towerMax["me"] ?? Int(Value.princessHP1)
        let t = Arena.theirTower(ln), mx = Double(vmem.towerMax["them"] ?? hp)
        return VTower(x: t.x, y: t.y, hp: Double(hp), max: mx, dps: Value.princessDps1 * mx / Value.princessHP1, king: false, lane: ln)
    }

    // MARK: their play style (updated every frame)
    func updateValueMemory(_ s: GameState) {
        let m = vmem
        for (k, v) in [("myLeft", s.myLeft), ("myRight", s.myRight), ("enemyLeft", s.enemyLeft), ("enemyRight", s.enemyRight), ("myKing", s.myKing), ("theirKing", s.enemyKing)] {
            guard let v, v > 0 else { continue }
            m.lastRead[k] = v
            let side = k.hasPrefix("my") ? (k == "myKing" ? "myKing" : "me") : (k == "theirKing" ? "theirKing" : "them")
            // A higher full HP only counts once read 2-3 times, and a Princess one only if it is a real tower level
            // (CardDB.kingLevel within 3%). Dec 20 2026: our own towers' OCR read 4734-4847 while they were ~1750 in 7
            // gate matches; the max kept the misread, so every card was scaled as level 15 ("one Arrows kills them all").
            if v > (m.towerMax[side] ?? 0) {
                if side == "me" || side == "them", CardDB.kingLevel(towerHP: v) == nil { continue }
                let n = (m.maxVotes[side]?[v] ?? 0) + 1
                m.maxVotes[side, default: [:]][v] = n
                // and, once a full HP is known, only in the first 15 s (towers are full then; later a higher number
                // is a misread: "me 4706/1750" while that tower was 1750, gate match 16-37-09)
                let early = (s.timerSec ?? 0) >= 165
                if m.towerMax[side] == nil ? n >= 2 : (n >= 3 && early) { m.towerMax[side] = v }
            }
        }
        let river = Int(Layout.riverY)
        let meAcross = s.mine.contains { $0.y < river - 30 && $0.size >= 8 }
        let themAcross = s.enemies.filter { $0.y > river + 20 }.count
        // a crossing: a side's troops over the river after 2 s with none over (pushes, not frames)
        if themAcross > 0 && s.t - m.lastAcross.them > 2 { m.firstCross.them += 1 }
        if meAcross && s.t - m.lastAcross.me > 2 { m.firstCross.me += 1 }
        // my push: did they defend at the bridge (a card on their half near the river) or at their tower / not at all?
        if meAcross && !m.myEpisodeOn { m.myEpisodeOn = true; m.myEpisodes += 1; m.defendOpen = s.t; m.punishOpen = nil }
        if let d = m.defendOpen {
            if let p = theirPlays.first(where: { $0.t > d && !$0.spell && $0.side != "mine" }) {
                if p.y >= 430 { m.bridge += 1 } else { m.late += 1 }; m.defendOpen = nil
            } else if s.mine.contains(where: { $0.y < 420 && $0.size >= 8 }) || s.t - d > 8 { m.late += 1; m.defendOpen = nil }
        }
        if !meAcross && m.myEpisodeOn && s.t - m.lastAcross.me > 2 { m.myEpisodeOn = false; m.punishOpen = s.t }
        if let p = m.punishOpen { if themAcross >= 2 { m.punished += 1; m.punishOpen = nil } else if s.t - p > 10 { m.punishOpen = nil } }
        if meAcross { m.lastAcross.me = s.t }
        if themAcross > 0 { m.lastAcross.them = s.t }
        let st = style()
        let note = String(format: "aggression %.2f (their pushes over the river %d of %d), push ~%.1f elixir, %@ lane %.0f%%, defend at bridge %d/%d, punish %d/%d",
                          st.aggression, m.firstCross.them, m.firstCross.them + m.firstCross.me, st.avgPush, st.leftShare >= 0.5 ? "left" : "right",
                          max(st.leftShare, 1 - st.leftShare) * 100, m.bridge, m.bridge + m.late, m.punished, m.myEpisodes)
        if note != m.styleNote, s.t - m.styleNoteT >= 20, theirPlays.count >= 3, !off.contains("value-engine") {
            m.styleNote = note; m.styleNoteT = s.t
            print(String(format: "%6.1fs  >> THEIR STYLE: ", s.t) + note)
        }
    }
    /// Beta(1,1) shares: 0.5 until the match shows otherwise
    func style() -> (aggression: Double, avgPush: Double, allIn: Double, leftShare: Double, punish: Double, bridge: Double) {
        let m = vmem
        let ag = Double(m.firstCross.them + 1) / Double(m.firstCross.them + m.firstCross.me + 2)
        var pushes: [Int] = [], cur = 0, lastT = -99.0
        for p in theirPlays { if p.t - lastT > 5, cur > 0 { pushes.append(cur); cur = 0 }; cur += p.cost; lastT = p.t }
        if cur > 0 { pushes.append(cur) }
        let avg = pushes.isEmpty ? 0 : Double(pushes.reduce(0, +)) / Double(pushes.count)
        let allIn = pushes.count >= 2 ? min(1, max(0, (avg - 4) / 4)) : 0
        let troops = theirPlays.filter { !$0.spell }
        let left = Double(troops.filter { $0.lane == "left" }.count + 1) / Double(troops.count + 2)
        return (ag, avg, allIn, left, Double(m.punished + 1) / Double(m.myEpisodes + 2), Double(m.bridge + 1) / Double(m.bridge + m.late + 2))
    }

    /// Chance they answer my card: one of its listed counters (data/counters.json) in their hand (4 of the cards not in
    /// their last 4 plays; an unseen card is a counter with the table's share of all cards), times the chance they have
    /// its elixir (their guess, give or take 1.6: tools/elixir-truth.py, Dec 19). A card with no table entry: 0.3.
    func pAnswer(_ card: String) -> Double {
        let answers = Set((Counters.get(card)?.counters ?? []).map { CardDB.norm($0.card) })
        guard !answers.isEmpty else { return 0.3 }
        let q = Double(answers.count) / Double(max(1, CardDB.all.count))
        let known = theirDeckKnown.map(CardDB.norm)
        let recent = Set(theirPlays.suffix(4).compactMap { $0.card.map(CardDB.norm) })
        let pool = 8 - Double(min(4, theirPlays.count))
        let a = Double(known.filter { answers.contains($0) && !recent.contains($0) }.count) + q * Double(max(0, 8 - known.count))
        var miss = 1.0
        for i in 0..<4 { let n = pool - Double(i); if n > 0 { miss *= max(0, (n - a) / n) } }
        let cheap = Double(known.filter { answers.contains($0) }.map { CardDB.elixir($0) }.min() ?? 2)
        let pE = elixirTrusted ? min(1, max(0, (enemyElixir - cheap) / 3.2 + 0.5)) : 0.9
        // they defend at the bridge more (or less) than an even coin: their answer comes more (or less) surely
        let st = style()
        return min(1, max(0, (1 - miss) * pE + 0.2 * (st.bridge - 0.5)))
    }

    // MARK: race-push
    /// Their push in `lane` against my push on their side: who takes a tower first, and do the crowns say race?
    func racePush(_ s: GameState, lane: String, hand h: [String], e: Int) -> Suggestion? {
        guard !off.contains("race-push"), let mine = vMyTower(lane, s) else { return nil }
        let f = vFrame(s)
        guard !f.threats[lane]!.isEmpty, !(f.push["left"]!.isEmpty && f.push["right"]!.isEmpty) else { return nil }
        let was = collecting; collecting = false           // the options are built with play(): see them, don't collect them
        // "clearly before": 5 s (design choice; Isidro: no tower damage is the priority, so only a clear race skips a defence)
        let margin = Value.knob("CR_EYE_RACE_MARGIN", 5)
        let theirs0 = Value.sim(f.threats[lane]!, f.home[lane]!, mine, horizon: 40).ttk
        let c = crowns(), left = Double(secondsLeft(s))
        func have(_ c: String) -> Bool { c != "empty" && c != "?" && e >= Brain.cost(c) }
        var best: (sg: Suggestion, gap: Double, note: (Double, Double?, String, Bool, Bool))? = nil
        for L in ["left", "right"] where !f.push[L]!.isEmpty {
            guard let tw = vTheirTower(L, s) else { continue }
            // Isidro, Dec 19 2026: "DONT GET HIT.. no tower damage is our priority": a race only skips a defence when it
            // wins the match (overtime's first tower, or their King), with their King's HP really read
            guard overtime || tw.king, !tw.king || s.enemyKing != nil, s.timerSec != nil else { continue }
            let mine0 = Value.sim(f.push[L]!, f.theirDef[L]!, tw, horizon: 40).ttk
            // options: nothing more, a card added to my push, or a cheap delay in front of their push
            var opts: [(card: String?, x: Int, y: Int, spot: String, mine: Double?, theirs: Double?)] = [(nil, 0, 0, "", mine0, theirs0)]
            for cd in Set(h).sorted() where have(cd) {
                let spell = CardDB.isSpell(cd)
                if spell && CardDB.towerSpells([cd]).isEmpty { continue }
                let sp: (x: Int, y: Int) = spell ? (tw.x, tw.y) : (enemyTowerDown.contains(L) ? (Brain.laneX(L), 420) : Arena.bridgeHead(L))
                let add = Value.units(cd, x: sp.x, y: sp.y, mul: f.mulMe)
                if !add.isEmpty, CardDB.buildings([cd]).isEmpty {
                    opts.append((cd, sp.x, sp.y, spell ? "on their \(L) \(tw.king ? "King" : "tower")" : "at the \(L) bridge, with my push",
                                 Value.sim(f.push[L]! + add, f.theirDef[L]!, tw, horizon: 40).ttk, theirs0))
                }
                if !spell, Brain.cost(cd) <= 3, CardDB.get(cd)?.buildingsOnly != true {
                    // a cheap delay goes to the low bait spot by my King (never the top middle)
                    let k = Value.baitSpots(lane, building: !CardDB.buildings([cd]).isEmpty)[0]
                    let d = Value.units(cd, x: k.x, y: k.y, mul: f.mulMe)
                    opts.append((cd, k.x, k.y, "by my King, \(lane) side (cheap delay)", mine0,
                                 Value.sim(f.threats[lane]!, f.home[lane]! + d, mine, horizon: 40).ttk))
                }
            }
            for o in opts {
                // near-certain: done within CR_EYE_RACE_MAX_S (12 s, design choice) and before the clock ends
                guard let tm = o.mine, tm <= Value.knob("CR_EYE_RACE_MAX_S", 12), tm < left || overtime else { continue }
                let tt = o.theirs ?? .infinity
                guard tm + margin < tt else { continue }
                // crown math: race = my crown, and theirs too if they finish before the clock; defend = their push
                // stopped, and my push takes its tower on its own only if it can
                let ends = overtime || tw.king      // overtime: the first tower ends it; their King: 3 crowns
                let theyFinish = tt < left && !overtime
                let race = (c.mine + 1) - (c.theirs + (theyFinish ? 1 : 0))
                let defend = c.mine + ((mine0 ?? .infinity) < left ? 1 : 0) - c.theirs
                guard ends || race > defend else { continue }
                // a race my push wins with nothing added (and that does not end the match) is no reason to skip a defence
                if o.card == nil && !ends { continue }
                let gap = min(tt, 60) - tm - Double(o.card.map(Brain.cost) ?? 0) * 0.1
                let words = String(format: "Race: my push takes their %@ %@ (%.0f HP) in ~%.1f s, theirs takes my %@ %@ in %@; crowns %d-%d -> %d-%d%@.",
                                   L, tw.king ? "King" : "tower", tw.hp, tm, lane, mine.king ? "King" : "tower",
                                   tt.isFinite ? String(format: "~%.1f s", tt) : "never (it dies first)", c.mine, c.theirs, tw.king ? 3 : c.mine + 1, c.theirs + (theyFinish ? 1 : 0),
                                   overtime ? " (overtime: the first tower wins)" : tw.king ? " (their King: a 3-crown win)" : "")
                let sg: Suggestion? = o.card.map { cd in
                    play(cd, o.x, o.y, o.spot, "race-push", words + " \(cd) \(o.spot.contains("delay") ? "slows theirs" : "speeds mine").") }
                    ?? Suggestion(action: "wait", rule: "race-push", reason: words + " No defence needed: keep the elixir.")
                // a card the safety checks moved home (protect-ranged) no longer speeds the push
                if let g = sg, g.action == "play", o.card != nil, !o.spot.contains("delay"), let gy = g.y, gy > o.y + 100 { continue }
                if let sg, best.map({ gap > $0.gap }) ?? true { best = (sg, gap, (tm, o.theirs, L, tw.king, ends)) }
            }
        }
        collecting = was
        guard let b = best else { return nil }
        vmem.race = (s.t, b.note.0, b.note.1, b.note.2, b.note.3, b.note.4)
        return emit(b.sg)
    }

    // MARK: scoring
    /// The value of one candidate in elixir, and a few words with the numbers.
    func vScore(_ g: Suggestion, _ s: GameState, _ f: VFrame, counterCand: Bool) -> (v: Double, why: String) {
        let e = Double(s.elixir ?? 0), st = style()
        let defMul = 1 + Value.knob("CR_EYE_V_AGGR", 0.6) * (st.aggression - 0.5) + 0.2 * st.allIn   // design weights
        var threatCost = 0.0
        var threatLanes: [String] = []
        for ln in ["left", "right"] where !f.threats[ln]!.isEmpty {
            guard let tw = vMyTower(ln, s) else { continue }
            threatLanes.append(ln)
            threatCost += Value.towerValue(Value.sim(f.threats[ln]!, f.home[ln]!, tw, horizon: 10).dmg10, tw, mine: true)
        }
        let prior = Value.trialPrior[g.rule].map { $0 * Value.knob("CR_EYE_V_TRIAL", 2) } ?? 0
        let leak = max(0, e + 5 / (doubleElixir ? 1.4 : 2.8) - 10)   // elixir that would spill in the next 5 s
        if g.action == "wait" {
            if g.rule == "race-push", let r = vmem.race, s.t - r.t < 1, r.ends { return (Value.knob("CR_EYE_V_WIN", 100), String(format: "race: wins the match in ~%.1f s, no card needed", r.mine)) }
            var cost = threatCost * defMul
            if !threatLanes.isEmpty { cost *= (1 + (e >= 4 ? Value.waitedWith4 : 0)) * (1 + (counterCand ? Value.waitedWithCounter : 0)) }
            return (-leak - cost, String(format: "wait: leak %.1f, their push %.1f", leak, cost))
        }
        guard let card = g.card, let x = g.x, let y = g.y else { return (0, "") }
        let cost = Double(Brain.cost(card))
        let spell = CardDB.isSpell(card)
        // a defence: the lane of the attackers nearest the spot
        let defLane = threatLanes.min { a, b in
            let da = f.threats[a]!.map { abs($0.x - x) + abs($0.y - y) }.min() ?? 9999, db = f.threats[b]!.map { abs($0.x - x) + abs($0.y - y) }.min() ?? 9999
            return da < db }
        if Value.isDefence(g), let ln = defLane, let tw = vMyTower(ln, s) {
            let atk = f.threats[ln]!
            let base = Value.sim(atk, f.home[ln]!, tw, horizon: 10)
            var atk2 = atk, def2 = f.home[ln]!, spellKill = 0.0
            if spell { spellKill = Value.spell(card, x: x, y: y, mul: f.mulMe, on: &atk2, share: { self.spellShare(card, on: $0) }) }
            else { def2 += Value.units(card, x: x, y: y, mul: f.mulMe) }
            // a bait low by my King pulls the attackers into my other tower's and my King's fire as well: the
            // tower's fire counts 2.8 times (one more Princess tower, plus the King's 50 a second against its 62.5)
            let low = (g.rule == "bait-king-centre" || g.rule == "defend-king-bait") && y >= 900 && x >= 380 && x <= 585
            let tw2 = low && !tw.king ? VTower(x: tw.x, y: tw.y, hp: tw.hp, max: tw.max, dps: tw.dps * 2.8, king: false, lane: ln) : tw
            let w = Value.sim(atk2, def2, tw2, horizon: 10)
            let prevented = Value.towerValue(base.dmg10, tw, mine: true) - Value.towerValue(w.dmg10, tw, mine: true)
            let trade = (w.killed10 + spellKill - base.killed10) - cost
            let added = Array(w.defLeft.suffix(def2.count - f.home[ln]!.count))
            // a defender left alive keeps half its worth (design choice)
            let survive = spell || added.isEmpty ? 0 : cost * 0.5 * added.reduce(0, +) / Double(added.count)
            let label = Value.tradeLabel(card, against: f.named[ln]!)
            // Isidro, Dec 19 2026: "Lets use BAIT cards alot": a bait gets CR_EYE_V_BAIT elixir more (design choice, 1)
            let bait = ["bait-king-centre", "defend-king-bait", "kite-centre"].contains(g.rule) ? Value.knob("CR_EYE_V_BAIT", 1) : 0
            let v = (prevented + trade + survive) * defMul + label + prior + bait
            return (v, String(format: "defend %@: prevents %.0f HP (%.1f), trade %+.1f, survives %.1f, table %+.1f, style x%.2f",
                              ln, base.dmg10 - w.dmg10, prevented, trade, survive, label, defMul))
        }
        // an attack (or a spare card): the tower in the lane it goes to
        let ln = lane(of: x)
        guard let tw = vTheirTower(ln, s) else { return (-cost * 0.5 + prior, "attack: tower unread") }
        let base = Value.sim(f.push[ln]!, f.theirDef[ln]!, tw, horizon: 25)
        var dealt = 0.0
        if spell && CardDB.towerSpells([card]).isEmpty {
            // a spell on the tower: its crown-tower share of the damage, plus what it kills next to it
            var near = f.theirDef[ln]!
            let k = Value.spell(card, x: x, y: y, mul: f.mulMe, on: &near, share: { self.spellShare(card, on: $0) })
            let hit = Arena.tiles(x, y, tw.x, tw.y) <= Arena.kingKeepOut(card) - 2 + 1.5
            let sd = CardDB.get(card)?.damage ?? 0, sdl = myLevel(card).map { CardDB.atLevel(sd, card, $0) } ?? Double(sd) * f.mulMe
            dealt = Value.towerValue(base.dmg + (hit ? sdl * Value.towerShare(card) : 0), tw)
                - Value.towerValue(base.dmg, tw) + k
        } else {
            let add = Value.units(card, x: x, y: y, mul: f.mulMe)
            let w = Value.sim(f.push[ln]! + add, f.theirDef[ln]!, tw, horizon: 25)
            dealt = Value.towerValue(w.dmg, tw) - Value.towerValue(base.dmg, tw)
        }
        let pa = pAnswer(card)
        let cp = ["counter-push", "x2-counter-push", "push-open-lane"].contains(g.rule) ? 1 + 0.5 * st.allIn : 1
        var v = dealt * (1 - 0.8 * pa) * cp - cost       // an answered card does ~20% of its damage (design choice)
        // a cheap card cycled at 9-10 elixir saves what would spill and stands at home as a defender
        if g.rule == "no-cap-cycle" || g.rule == "guard-open-lane" { v += cost * 0.5 + leak } else { v += leak }
        // they punish my pushes (or don't): the elixir an attack leaves out costs more (or less)
        v -= (st.punish - 0.5) * 0.5 * cost
        if !threatLanes.isEmpty && g.rule != "race-push" { v -= Value.attackedBefore * threatCost }
        // a race that ends the match (their King, or overtime's first tower) is a win: worth CR_EYE_V_WIN (100) elixir
        if g.rule == "race-push", let r = vmem.race, s.t - r.t < 1, r.ends { v += Value.knob("CR_EYE_V_WIN", 100) }
        v += prior
        return (v, String(format: "attack %@: deals %.1f, answer %.0f%%, punish %.2f", ln, dealt, pa * 100, st.punish))
    }

    /// Pick among the collected candidates (old order first). The old pick stays unless another is better by
    /// CR_EYE_V_MARGIN elixir (design choice, 1.5). Never an attack over a defence (only race-push may), and never a wait
    /// over a defence with 4+ elixir (loss review: waiting with 4+ elixir while they crossed lost 10 towers of 24 moments).
    func vChoose(_ cands: [Suggestion], _ s: GameState) -> Suggestion {
        guard let legacy = cands.first else { return Suggestion(action: "wait", rule: "save", reason: "No candidate.") }
        let f = vFrame(s)
        let counterCand = cands.contains { $0.rule == "defend-counter" }
        var scored = cands.map { (g: $0, sc: vScore($0, s, f, counterCand: counterCand)) }
        // always a plain wait to compare with
        if !cands.contains(where: { $0.action == "wait" }) {
            let w = Suggestion(action: "wait", rule: "value-wait", reason: "")
            scored.append((w, vScore(w, s, f, counterCand: counterCand)))
        }
        let e = s.elixir ?? 0
        let l = scored[0]
        var best = l, bestI = 0
        for (i, c) in scored.enumerated().dropFirst() {
            if Value.isDefence(legacy) && !Value.isDefence(c.g) && c.g.rule != "race-push" { continue }
            if c.g.action == "wait" && legacy.action == "play" && (Value.isDefence(legacy) || legacy.rule == "race-push") && e >= 4 { continue }
            // with nothing of theirs on my side, the rule chain's attack-or-save call stands (its reserve rules); the
            // scores only pick between attacks there (the push sim is too rough to cancel a push on its own)
            if c.g.action == "wait" && legacy.action == "play" && !Value.isDefence(legacy)
                && f.threats["left"]!.isEmpty && f.threats["right"]!.isEmpty { continue }
            if c.sc.v > best.sc.v + (bestI == 0 ? Value.knob("CR_EYE_V_MARGIN", 1.5) : 0) { best = c; bestI = i }
        }
        vmem.frames += 1
        if bestI == 0 { return legacy }
        vmem.diffs += 1
        var g = best.g
        if g.rule == "value-wait" { g = Suggestion(action: "wait", rule: "value-wait", reason: "Value: nothing here is worth its elixir; wait.") }
        g.reason += String(format: " [value %+.1f vs %@ %+.1f: %@]", best.sc.v, legacy.card ?? legacy.action, l.sc.v, best.sc.why)
        if ProcessInfo.processInfo.environment["CR_EYE_VALUE_LOG"] != nil {
            print(String(format: "%6.1fs  VALUE-DIFF %@ %@ (%+.1f) -> %@ %@ (%+.1f) | %@ | %@", s.t, legacy.rule, legacy.card ?? "-", l.sc.v,
                         g.rule, g.card ?? "-", best.sc.v, l.sc.why, best.sc.why)) }
        return g
    }

    // MARK: vary-spots (Isidro, Dec 19 2026: "When placing troops try to avoid patterns.. example pekka in the same
    // place etc etc"). A troop or building whose spot is within ~1.5 tiles (50 px) of one of that card's last 3 drops
    // this match goes to another spot that is as good: beside the lane line (+/-30 px), 1-2 tiles nearer or farther
    // (+/-45-55 px), or both; a bait rotates among the low bait spots by my King. Never nearer the middle between the
    // lanes than the rule's own spot, never the top middle (Isidro: "Still putting troops on top center position right
    // in the middle of both lanes"). With the value engine on, the scores pick among the spots; else the first free one.
    func varySpot(_ card: String, _ x: Int, _ y: Int, rule: String, top: Int) -> (x: Int, y: Int, note: String)? {
        guard !off.contains("vary-spots"), !CardDB.isSpell(card), !["defend-land-on", "defend-king-bait"].contains(rule) else { return nil }
        let past = vmem.spots[CardDB.norm(card)] ?? []
        // vary-spot-any (Isidro, Dec 20 2026, Duo match 104916: "places them still in the same place": Minions, Archers
        // and Musketeer went 4 times to (651-659, 986-989) behind my right tower; vary-spots only compared a card with
        // its OWN last drops): a spot that ANY troop of mine took in the last ~45 s (within ~40 px) counts as used too (the 4 drops there
        // spanned 43 s: 15 s would have caught one of them).
        let t = now?.t ?? 0
        let recent = off.contains("vary-spot-any") ? [] : vmem.drops.filter { t - $0.t >= 0 && t - $0.t < Value.knob("CR_EYE_VARY_ANY_S", 45) }
        guard !past.isEmpty || !recent.isEmpty else { return nil }
        let near = { (px: Int, py: Int) in past.contains { abs($0.x - px) < 50 && abs($0.y - py) < 50 }
            || recent.contains { abs($0.x - px) < 40 && abs($0.y - py) < 40 } }
        guard near(x, y) else { return nil }
        let mid = Int(Layout.midX), a = Layout.arena
        var opts: [(x: Int, y: Int)] = []
        if rule == "bait-king-centre" && y >= 900 && x >= 380 && x <= 585 {   // a low bait by my King rotates among the low bait spots
            opts = Value.baitSpots(lane(of: x), building: !CardDB.buildings([card]).isEmpty).filter { !near($0.x, $0.y) }
        } else {
            let out = x < mid ? -1 : 1                         // away from the middle
            for (dx, dy) in [(30, 0), (0, 45), (0, -45), (30, 45), (30, -45), (-30, 0), (0, 55), (-30, 45), (-30, -45), (60, 0), (60, 45)] {
                let nx = x + dx * out, ny = y + dy
                guard abs(nx - mid) >= abs(x - mid) - 5 || dx >= 0, nx >= Int(a.minX) + 18, nx <= Int(a.maxX) - 18, ny >= top, ny <= Int(a.maxY) - 18,
                      (nx < mid) == (x < mid), !Value.topMiddle(nx, ny), !Arena.onFootprint(nx, ny), !near(nx, ny) else { continue }
                // only toward the middle when the rule's own spot is already well inside the lane (60+ px from the middle)
                if dx < 0 && abs(nx - mid) < 120 { continue }
                opts.append((nx, ny))
            }
        }
        guard !opts.isEmpty else { return nil }
        var pick = opts[0]
        if !off.contains("value-engine"), let st = now, opts.count > 1 {
            let f = vFrame(st)
            let sc = opts.prefix(4).map { o -> Double in
                vScore(Suggestion(action: "play", card: card, x: o.x, y: o.y, rule: rule, reason: ""), st, f, counterCand: false).v }
            if let i = sc.indices.max(by: { sc[$0] < sc[$1] }), sc[i] > sc[0] + 0.05 { pick = opts[i] }
        }
        return (pick.x, pick.y, " (moved \(abs(pick.x - x) + abs(pick.y - y)) px: not the same spot as my last drops)")
    }
    /// a card that left my hand was played at the spot last suggested for it (live: where HANDS dropped it)
    func noteSpots(_ s: GameState, prevHand: [String]?) {
        guard let ph = prevHand else { return }
        for c in Brain.leftHand(ph, s.hand) where !CardDB.isSpell(c) {
            var spot: (x: Int, y: Int)? = nil
            if let p = placed[c], s.t - p.t < 3 { spot = (p.x, p.y) }
            else if let g = vmem.lastPlay, g.card == c, let x = g.x, let y = g.y { spot = (x, y) }
            guard let sp = spot else { continue }
            vmem.spots[CardDB.norm(c), default: []].append(sp)
            if vmem.spots[CardDB.norm(c)]!.count > 3 { vmem.spots[CardDB.norm(c)]!.removeFirst() }
            noteDrop(sp.x, sp.y, s.t)
        }
    }
    /// vary-spot-any: one drop of mine (live from HANDS, in replays from the hand); the same drop twice is kept once
    func noteDrop(_ x: Int, _ y: Int, _ t: Double) {
        if vmem.drops.contains(where: { abs($0.x - x) < 10 && abs($0.y - y) < 10 && abs($0.t - t) < 3 }) { return }
        vmem.drops.append((x, y, t)); if vmem.drops.count > 12 { vmem.drops.removeFirst() }
        if ProcessInfo.processInfo.environment["CR_EYE_DROP_LOG"] != nil { print(String(format: "%6.1fs  drop noted at (%d,%d)", t, x, y)) }
    }
}
