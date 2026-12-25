import Foundation

// MARK: support-follow ════════════════════════════════════════════════════════════════════════════════════════════════
// Isidro, Dec 20 2026: "i feel as the bot keeps placing certain troops in the same place, like the musketeer behind the
// tower, etc. even though it might be needed closer to a pekka it just placed to help with oncoming troops."
//
// ONE function picks the spot of every support troop (a shooter, Brain.shooter: Musketeer, Archers, Spear Goblins,
// Wizard, Minions, Baby Dragon...). Brain.play() hands every support drop to supportRoute() whatever rule asked for it
// (tank-in-front's shooter, defend-swarm, defend-ranged, defend-air, the counter table's behind_tower / path spots,
// tank-support, air-behind-giant, punish, pocket-support, push-open-lane, x2-counter-push, counter-push); the rule's own
// spot is only the fallback. Bait, kite and land-on drops keep their own spots (they are not support).
//
//  1. a tank of mine is fighting (or was just dropped) in that fight: my Knight, Mini PEKKA, Giant, Valkyrie, PEKKA...
//     followed live (its drop, its walk toward what it fights, snapped to its blue badge): the shooter goes 2-3 tiles
//     behind THAT troop, on the side away from their troops, where it still reaches what my troop fights (its range,
//     data/card-mechanics.json) and where nothing of theirs locks onto it or splashes it within the landing + 3 s
//     (a short walk of each of their troops at its own speed and sight: what is nearest in its sight is what it hits;
//     a troop already on my tank stays on it and only its splash counts). If no spot behind it is safe: the nearest
//     safe spot that still reaches the fight.
//  2. no tank of mine there (a plain defence): the spot where the shooter AND my tower both hit the attacker, from the
//     attacker's own path to my tower in its lane (its speed, range, where it stops to hit the tower), safe by the same
//     walk. Not one fixed spot: the path picks it.
//  3. same situation twice: a spot about as good (score within CR_EYE_SUPPORT_VARY, 0.15) that no troop of mine took in
//     the last 45 s is used instead (vary-spot-any), never a worse one.
//  Nothing found: the rule's own spot goes on as before (vary-spots, deploy-lead, protect-ranged: the tower fallback).
// Switch: "support-follow" in the Rules panel (on by default); CR_EYE_SUPPORT_OFF=1 turns it off for replays,
// CR_EYE_SUPPORT_LOG=1 prints one SUPPLAY line per support card that left the hand (tools/support-eval.py reads them).

/// A unit's mechanics (data/card-mechanics.json, first unit of the card): tiles, tiles a second, splash radius in tiles.
struct SupUnit { let range: Double; let sight: Double; let splash: Double; let tps: Double; let hitsAir: Bool
    let buildingsOnly: Bool; let flying: Bool; let building: Bool }

enum SupportMech {
    static let table: [String: SupUnit] = {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/card-mechanics.json")),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let cards = j["cards"] as? [String: [String: Any]] else { return [:] }
        var out: [String: SupUnit] = [:]
        for (name, c) in cards {
            guard let u = (c["units"] as? [[String: Any]])?.first else { continue }
            let num = { (k: String) -> Double? in (u[k] as? NSNumber)?.doubleValue }
            let tg = (u["targets"] as? String) ?? ""
            let building = (c["type"] as? String) == "Building" || tg.isEmpty
            out[CardDB.norm(name)] = SupUnit(range: num("range") ?? 1, sight: num("sight") ?? 5.5, splash: num("splash_radius") ?? 0,
                                             tps: num("tiles_per_s") ?? 1, hitsAir: tg.contains("air"), buildingsOnly: !tg.isEmpty && !tg.contains("troops"),
                                             flying: (u["flying"] as? Bool) ?? false, building: building)
        }
        return out
    }()
    static func get(_ c: String?) -> SupUnit? { c.flatMap { table[CardDB.norm($0)] } }
}

/// What support-follow keeps through a match (Brain.supMem, reset with the match).
final class SupportMemory {
    /// my troop drops this match, followed live: feet position (px), when it went down, when its badge was last matched
    struct Drop { let card: String; let rule: String; let t0: Double; var x: Int; var y: Int; var lastT: Double; var seen: Double? }
    var drops: [Drop] = []
    /// last suggestion per card (norm name): spot and words, for the drop record when the card leaves the hand
    var asked: [String: (x: Int, y: Int, t: Double, spot: String)] = [:]
    /// the last route worked out per "card|rule": time and a one-line summary (SUPPLAY log)
    var route: [String: (t: Double, info: String)] = [:]
    /// per-frame cache of picks
    var cache: [String: (spot: (x: Int, y: Int, words: String, why: String)?, info: String)] = [:]
    var cacheT = -1.0
}

extension Brain {
    static let supportOffEnv = ProcessInfo.processInfo.environment["CR_EYE_SUPPORT_OFF"] != nil
    static let supportLogEnv = ProcessInfo.processInfo.environment["CR_EYE_SUPPORT_LOG"] != nil
    static let supportDebug = ProcessInfo.processInfo.environment["CR_EYE_SUPPORT_DEBUG"] != nil
    var supportOn: Bool { !off.contains("support-follow") && !Brain.supportOffEnv }

    /// A support drop: a shooter sent to back a fight. Bait, kite and land-on drops are not (they keep their spots).
    func isSupportDrop(_ card: String, _ rule: String, _ spot: String) -> Bool {
        guard Brain.shooter(card) else { return false }
        if ["defend-king-bait", "bait-king-centre", "kite-centre", "defend-land-on", "race-push", "pocket-push", "hut-kill", "guard-open-lane"].contains(rule) { return false }
        if rule == "defend-counter" { return !spot.contains("beside the") && !spot.contains("King's") }
        if ["tank-support", "air-behind-giant", "punish", "pocket-support", "push-open-lane", "x2-counter-push", "counter-push"].contains(rule) { return spot.contains("behind") }
        return Value.defenceRules.contains(rule)
    }
    static func supportAttackRule(_ rule: String) -> Bool {
        ["tank-support", "air-behind-giant", "punish", "pocket-support", "push-open-lane", "x2-counter-push", "counter-push"].contains(rule)
    }
    /// A troop of mine that can stand in front of a shooter: not a shooter, a single ground troop with 600+ HP (Knight,
    /// Mini PEKKA, Valkyrie, Giant, PEKKA, Mega Knight...), or any push tank.
    static func frontTroop(_ c: String) -> Bool {
        guard let r = CardDB.get(c), r.type == "Troop", !Brain.shooter(c), r.air != true else { return false }
        return Brain.pushTank(c) || ((r.count ?? 1) == 1 && Double(r.hp ?? 0) >= Brain.knob("CR_EYE_TANK_HP", 600))
    }

    // --- hooks (called from Brain.swift, each line marked "support-follow")
    func supportAsked(_ g: Suggestion, _ s: GameState) {
        guard s.battle, g.action == "play", let c = g.card, !CardDB.isSpell(c), let x = g.x, let y = g.y else { return }
        supMem.asked[CardDB.norm(c)] = (x, y, s.t, g.spot ?? "")
    }
    /// a card of mine left the hand (live: HANDS' spot; replays: the spot last asked for it)
    func supportNoteMine(_ card: String, _ rule: String, _ x: Int, _ t: Double) {
        guard !CardDB.isSpell(card) else { return }
        var at: (x: Int, y: Int)? = nil, words = ""
        if let p = placed[card], t - p.t < 3 { at = (p.x, p.y) }
        if let a = supMem.asked[CardDB.norm(card)], t - a.t < 4.5 { words = a.spot; if at == nil { at = (a.x, a.y) } }
        guard let p = at else { return }
        if supMem.drops.contains(where: { $0.card == card && abs($0.t0 - t) < 2 }) { return }
        supMem.drops.append(.init(card: card, rule: rule, t0: t, x: p.x, y: p.y, lastT: t, seen: nil))
        if supMem.drops.count > 16 { supMem.drops.removeFirst() }
        if Brain.supportLogEnv, isSupportDrop(card, rule, words), let s = now {
            // my troops fighting at this moment (both lanes), for tools/support-eval.py
            let anchors = ["left", "right"].compactMap { supportAnchor($0, p.x, p.y, attack: false, s) }
                .map { String(format: "%@@%d,%d%@", $0.card, $0.x, $0.y, $0.fresh ? "*" : "") }
            let info = supMem.route[CardDB.norm(card) + "|" + rule].map { t - $0.t < 4.5 ? $0.info : "-" } ?? "-"
            print(String(format: "SUPPLAY %.1f %@|%@|%d|%d|%@|%@|%@", t, card, rule, p.x, p.y, words.replacingOccurrences(of: "|", with: "/"),
                         anchors.isEmpty ? "-" : anchors.joined(separator: ";"), info))
        }
    }
    /// each battle frame: follow my troops (their walk toward what they fight, snapped to their blue badges)
    func supportTrack(_ s: GameState) {
        guard s.battle else { return }
        let river = Int(Layout.riverY)
        var keep: [SupportMemory.Drop] = []
        let badges = s.mine.map { (x: $0.x, y: $0.y + Arena.badgeToFeet) }
        for var d in supMem.drops {
            let age = s.t - d.t0
            if age > 40 || age < -1 { continue }
            if let seen = d.seen, s.t - seen > 3 { continue }                  // its badge gone 3+ s: dead
            if d.seen == nil && age > 12 { continue }                           // never seen hit in 12 s: out of the fight
            // never seen, yet their troops stand on it 3+ s after it landed: a troop being hit shows its badge, so it is
            // dead or not where it was thought to be
            if d.seen == nil, age > 3, s.enemies.contains(where: { Arena.tiles($0.x, $0.y + Arena.badgeToFeet, d.x, d.y) <= 1.5 }) { continue }
            let u = SupportMech.get(d.card), dt = min(max(0, s.t - d.lastT), 0.6)
            if age > Value.deployS, dt > 0, let u {
                // what it walks to: the nearest enemy it can hit in its sight, else up its lane
                let can = s.enemies.filter { b in
                    guard !u.buildingsOnly else { return SupportMech.get(kindOf(b))?.building == true }
                    return u.hitsAir || airOf(b) != true }
                let feet = can.map { (x: $0.x, y: $0.y + Arena.badgeToFeet) }
                let near = feet.map { (p: $0, d: Arena.tiles($0.x, $0.y, d.x, d.y)) }.filter { $0.d <= u.sight }.min { $0.d < $1.d }
                var goal: (x: Int, y: Int)? = nil
                if let n = near, n.d > u.range + 0.3 { goal = n.p }
                else if near == nil { goal = d.y > river + 20 ? (Brain.laneX(lane(of: d.x)), river) : (Brain.laneX(lane(of: d.x)), 330) }
                if let g = goal {
                    let dist = Arena.tiles(g.x, g.y, d.x, d.y), step = min(dist, u.tps * dt)
                    if dist > 0.01 {
                        d.x += Int((Double(g.x - d.x) * step / dist).rounded()); d.y += Int((Double(g.y - d.y) * step / dist).rounded())
                    }
                }
            }
            // its blue badge (shows once it is hit) corrects it
            if let b = badges.map({ (b: $0, d: Arena.tiles($0.x, $0.y, d.x, d.y)) }).filter({ $0.d <= 2.2 }).min(by: { $0.d < $1.d }) {
                d.x = b.b.x; d.y = b.b.y; d.seen = s.t
            }
            d.lastT = s.t
            keep.append(d)
        }
        supMem.drops = keep
    }

    /// The ONE router for support spots (see the top of this file). nil = not a support drop, the switch is off, or no
    /// spot of mine was found: the rule's own spot then goes on as before.
    func supportRoute(_ card: String, _ x: Int, _ y: Int, _ spot: String, _ rule: String, _ why: String) -> Suggestion? {
        guard let s = now, s.battle, isSupportDrop(card, rule, spot), supportOn || Brain.supportLogEnv else { return nil }
        if supMem.cacheT != s.t { supMem.cache = [:]; supMem.cacheT = s.t }
        let key = "\(card)|\(rule)|\(x)|\(y)"
        let pick = supMem.cache[key] ?? supportSpot(card, x, y, rule, s)
        supMem.cache[key] = pick
        supMem.route[CardDB.norm(card) + "|" + rule] = (s.t, pick.info)
        guard supportOn, let p = pick.spot else { return nil }
        if Brain.supportLogEnv { print(String(format: "%6.1fs  SUPPORT %@ [%@] (%d,%d) -> (%d,%d) %@", s.t, card, rule, x, y, p.x, p.y, p.words)) }
        return Suggestion(action: "play", card: card, x: p.x, y: p.y, px: p.x / 2, py: p.y / 2, spot: p.words, rule: rule, reason: why + p.why)
    }

    /// My troop that this support should back, live: a front troop of mine in this lane that is fighting (an enemy within
    /// 4 tiles) or went down in the last 3 s; else my push tank (Brain.giant) there. For an attack rule, the troop the
    /// rule named (just above its spot).
    func supportAnchor(_ ln: String, _ x: Int, _ y: Int, attack: Bool, _ s: GameState) -> (card: String, x: Int, y: Int, fresh: Bool)? {
        let foeFeet = s.enemies.filter { SupportMech.get(kindOf($0))?.building != true }.map { (x: $0.x, y: $0.y + Arena.badgeToFeet) }
        func fighting(_ px: Int, _ py: Int) -> Bool { foeFeet.contains { Arena.tiles($0.x, $0.y, px, py) <= 4 } }
        if attack {
            // the rule's troop: its badge is ~90 px above the rule's spot
            let want = (x: x, y: y - 90)
            if let d = supMem.drops.filter({ Brain.frontTroop($0.card) && Arena.tiles($0.x, $0.y, want.x, want.y + Arena.badgeToFeet) <= 3 }).max(by: { $0.t0 < $1.t0 }) {
                return (d.card, d.x, d.y, s.t - d.t0 < 3) }
            if let g = giant, Arena.tiles(g.x, g.y, want.x, want.y) <= 3 { return (giantName, g.x, g.y + 30, false) }
            if let b = s.mine.min(by: { Arena.tiles($0.x, $0.y, want.x, want.y) < Arena.tiles($1.x, $1.y, want.x, want.y) }),
               Arena.tiles(b.x, b.y, want.x, want.y) <= 2.5 { return ("troop", b.x, b.y + Arena.badgeToFeet, false) }
            return nil
        }
        let cands = supMem.drops.filter { d in Brain.frontTroop(d.card) && s.t - d.t0 >= 0
            && (lane(of: d.x) == ln || foeFeet.contains { lane(of: $0.x) == ln && Arena.tiles($0.x, $0.y, d.x, d.y) <= 5 })
            && (s.t - d.t0 < 3 || fighting(d.x, d.y)) }
        if let d = cands.max(by: { $0.t0 < $1.t0 }) { return (d.card, d.x, d.y, s.t - d.t0 < 3) }
        if let g = giant, lane(of: g.x) == ln, g.y > Int(Layout.riverY) - 60, fighting(g.x, g.y + Arena.badgeToFeet) {
            return (giantName, g.x, g.y + 30, false) }
        return nil
    }

    /// An enemy badge's mechanics; an unnamed one walks like the fastest walker of their deck, melee, and splashes as
    /// much as the biggest splash troop of their deck (a guess on the safe side).
    func supportFoeUnit(_ b: Blob) -> SupUnit {
        if let u = SupportMech.get(kindOf(b)) { return u }
        let deck = theirDeckKnown.compactMap { SupportMech.get($0) }.filter { !$0.building }
        let splash = deck.map(\.splash).max() ?? 1.5
        let air = airOf(b) == true
        return SupUnit(range: 1, sight: 5.5, splash: splash, tps: walkPxps(nil) / Arena.tileH, hitsAir: air || deck.isEmpty || deck.contains { $0.hitsAir && !$0.buildingsOnly },
                       buildingsOnly: false, flying: air, building: false)
    }

    /// Safe for a support troop dropped at (px, py) now? Each enemy troop within 10 tiles walks for the drop's lag +
    /// load + 6 s (CR_EYE_SUPPORT_H, 6; 3 s behind my fighting troop): it locks the nearest target of mine in its sight (my troops, towers, and this
    /// troop once it lands); one that locks this troop and gets it in range is a danger, and so is one whose splash
    /// (data/card-mechanics.json splash_radius) covers it while it hits the troop it is on. Returns the time to the first
    /// danger past the window (margin, s) or nil when it is unsafe.
    func supportSafe(_ px: Int, _ py: Int, flyer: Bool, _ s: GameState, decoys: [(x: Int, y: Int)], behindMine: Bool = false) -> Double? {
        let lat = Brain.knob("CR_EYE_LEAD_LAT", 0.35)
        // behind my fighting troop the window is 3 s (CR_EYE_SUPPORT_H1): my troop and the shooter meet what comes later
        let H = lat + Value.deployS + (behindMine ? Brain.knob("CR_EYE_SUPPORT_H1", 3) : Brain.knob("CR_EYE_SUPPORT_H", 6))
        var towers: [(x: Int, y: Int, r: Double)] = []
        if !myTowerDown.contains("left") { towers.append((289, 903, Value.towerHalf)) }
        if !myTowerDown.contains("right") { towers.append((674, 903, Value.towerHalf)) }
        towers.append((Arena.myKing.x, Arena.myKing.y, 2.0))
        let troops: [(x: Int, y: Int, r: Double)] = decoys.filter { Arena.tiles($0.x, $0.y, px, py) > 0.8 }.map { ($0.x, $0.y, 0.5) }
        // a troop of mine holds only CR_EYE_SUPPORT_CAP (2) of their troop-hitters (the nearest); the rest of a swarm
        // spills around it to the next target (replays: Goblins and Bats walked past my Knight onto the shooter)
        let cap = Int(Brain.knob("CR_EYE_SUPPORT_CAP", 2))
        let hitters = s.enemies.filter { b in let u = supportFoeUnit(b); return !u.building && !u.buildingsOnly }
        let held: [Set<Int>] = troops.map { d in
            Set(hitters.sorted { Arena.tiles($0.x, $0.y + Arena.badgeToFeet, d.x, d.y) < Arena.tiles($1.x, $1.y + Arena.badgeToFeet, d.x, d.y) }
                .prefix(cap).map { $0.x * 10000 + $0.y }) }
        var margin = 9.0
        for b in s.enemies {
            let u = supportFoeUnit(b)
            if u.building || u.buildingsOnly || (flyer && !u.hitsAir) { continue }
            let mine = troops.indices.filter { held[$0].contains(b.x * 10000 + b.y) }.map { troops[$0] } + towers
            var ex = Double(b.x), ey = Double(b.y + Arena.badgeToFeet)
            if Arena.tiles(Int(ex), Int(ey), px, py) > 10 { continue }
            func dist(_ tx: Int, _ ty: Int) -> Double { Arena.tiles(Int(ex), Int(ey), tx, ty) }
            func splashes(_ t: (x: Int, y: Int, r: Double)) -> Bool {
                guard u.splash > 0 else { return false }
                let c = u.range < 2 ? (x: Int(ex), y: Int(ey)) : (x: t.x, y: t.y)
                return Arena.tiles(c.x, c.y, px, py) <= u.splash + 0.5 + (u.range < 2 ? 0 : t.r - 0.5)
            }
            // already on a troop or tower of mine (standing within its range): it stays on it; only its splash counts
            if !moving(b), let t = mine.first(where: { dist($0.x, $0.y) - $0.r <= u.range + 0.7 }) {
                if splashes(t) { if Brain.supportDebug { print(String(format: "      unsafe (%d,%d) by %@ at (%d,%d) %@ t%.1f", px, py, kindOf(b) ?? "?", b.x, b.y + Arena.badgeToFeet, "splash-held", 0.0)) }; return nil }
                continue
            }
            let tps = max(0.3, u.tps)
            var t = 0.0, locked: (x: Int, y: Int, r: Double, me: Bool)? = nil
            let ln = lane(of: b.x)
            let home = towers.first { lane(of: $0.x) == ln && $0.r < 2 } ?? towers.last!
            while t <= H {
                // a walking troop keeps turning to the nearest target in its sight; once one is in range it hits it
                do {
                    var opts = mine.map { (x: $0.x, y: $0.y, r: $0.r, me: false) }
                    // this troop counts CR_EYE_SUPPORT_TIE (1) tile nearer than it is: a near tie with my tower or troop is a risk
                    if t >= lat { opts.append((px, py, 0.5 + Brain.knob("CR_EYE_SUPPORT_TIE", 1), true)) }
                    locked = opts.filter { dist($0.x, $0.y) - $0.r <= u.sight }.min { dist($0.x, $0.y) - $0.r < dist($1.x, $1.y) - $1.r }
                }
                let goal = locked.map { (x: $0.x, y: $0.y, r: $0.me ? 0.5 : $0.r) } ?? (x: home.x, y: home.y, r: home.r)
                let d = dist(goal.x, goal.y) - goal.r
                if let l = locked, d <= u.range {
                    if l.me { if Brain.supportDebug { print(String(format: "      unsafe (%d,%d) by %@ at (%d,%d) %@ t%.1f", px, py, kindOf(b) ?? "?", b.x, b.y + Arena.badgeToFeet, "locks", t)) }; return nil }
                    if splashes((l.x, l.y, l.r)) { if Brain.supportDebug { print(String(format: "      unsafe (%d,%d) by %@ at (%d,%d) %@ t%.1f", px, py, kindOf(b) ?? "?", b.x, b.y + Arena.badgeToFeet, "splash", t)) }; return nil }
                    break
                }
                // walk 0.1 s toward the goal (straight; a troop on their side crosses at its lane's bridge first)
                var gx = Double(goal.x), gy = Double(goal.y)
                if ey < Double(Layout.riverY) - 10 && !u.flying { gx = Double(Brain.laneX(ln)); gy = Double(Layout.riverY) + 20 }
                let dx = (gx - ex) / Arena.tileW, dy = (gy - ey) / Arena.tileH, dl = max(0.001, hypot(dx, dy))
                let step = min(dl, tps * 0.1)
                ex += dx / dl * step * Arena.tileW; ey += dy / dl * step * Arena.tileH
                t += 0.1
            }
            if let l = locked, l.me { margin = min(margin, t - H) }
        }
        return margin
    }

    /// A legal drop spot for a troop of mine: my half (their pocket when that tower is down), inside the walls, not on a
    /// building's footprint, never the top middle.
    func supportLegal(_ x: Int, _ y: Int) -> Bool {
        let a = Layout.arena, top = enemyTowerDown.contains(lane(of: x)) ? 400 : Int(Layout.riverY) + 35
        return x >= Int(a.minX) + 18 && x <= Int(a.maxX) - 18 && y >= top && y <= min(Int(a.maxY) - 18, 1040)
            && !Arena.onFootprint(x, y) && !Value.topMiddle(x, y)
    }

    /// keep-support-off-the-river (protect-ranged's rule): above y 804 only with a troop of mine in front of it
    func supportRiverOK(_ x: Int, _ y: Int, _ decoys: [(x: Int, y: Int)]) -> Bool {
        y >= 804 || decoys.contains { abs($0.x - x) < 150 && $0.y < y && y - $0.y < 250 }
    }
    /// vary-spot-any: a spot near one of my drops of the last 45 s (or this card's last 3)
    func supportUsed(_ card: String, _ x: Int, _ y: Int, _ t: Double) -> Bool {
        if off.contains("vary-spot-any") && off.contains("vary-spots") { return false }
        let past = off.contains("vary-spots") ? [] : (vmem.spots[CardDB.norm(card)] ?? [])
        let recent = off.contains("vary-spot-any") ? [] : vmem.drops.filter { t - $0.t >= 0 && t - $0.t < Value.knob("CR_EYE_VARY_ANY_S", 45) }
        return past.contains { abs($0.x - x) < 50 && abs($0.y - y) < 50 } || recent.contains { abs($0.x - x) < 40 && abs($0.y - y) < 40 }
    }

    /// THE support spot (see the top of this file). spot nil = nothing of mine beats the rule's spot; info = one line for
    /// the SUPPLAY log (case, my troop, their front troop).
    func supportSpot(_ card: String, _ x: Int, _ y: Int, _ rule: String, _ s: GameState) -> (spot: (x: Int, y: Int, words: String, why: String)?, info: String) {
        guard let me = SupportMech.get(card) else { return (nil, "no-mech") }
        let ln = lane(of: x), river = Int(Layout.riverY), attack = Brain.supportAttackRule(rule)
        let flyer = me.flying, reachPad = me.range < 3 ? 1.5 : 0.4
        // the decoys their troops lock onto instead: my front troops (followed live) and my push tank. Small troops of mine
        // (blue badges of shooters and swarms) die too fast to count: whatever is on them comes on next.
        var decoys: [(x: Int, y: Int)] = supMem.drops.filter { Brain.frontTroop($0.card) && s.t - $0.t0 >= 0 }.map { ($0.x, $0.y) }
        if let g = giant { decoys.append((g.x, g.y + 30)) }
        // in front of it, for keep-support-off-the-river: any troop of mine
        let infront = decoys + s.mine.filter { $0.size >= 8 }.map { ($0.x, $0.y + Arena.badgeToFeet) }
        // their troops my card can hit (not their buildings)
        let foes = s.enemies.filter { b in let u = SupportMech.get(kindOf(b)); return u?.building != true && (me.hitsAir || (airOf(b) != true && u?.flying != true)) }
        let anchor = supportAnchor(ln, x, y, attack: attack, s)
        let t = s.t
        typealias Cand = (x: Int, y: Int, score: Double, words: String)
        func pickVaried(_ cs: [Cand]) -> Cand? {
            guard let best = cs.max(by: { $0.score < $1.score }) else { return nil }
            if !supportUsed(card, best.x, best.y, t) { return best }
            let slack = Brain.knob("CR_EYE_SUPPORT_VARY", 0.15)
            return cs.filter { $0.score >= best.score - slack && !supportUsed(card, $0.x, $0.y, t) }.max { $0.score < $1.score }
                .map { ($0.x, $0.y, $0.score, $0.words + " (not the spot of my last drops)") } ?? best
        }
        func feet(_ b: Blob) -> (x: Int, y: Int) { (b.x, b.y + Arena.badgeToFeet) }

        if let A = anchor {
            // --- case 1: behind my troop that is fighting, away from their troops
            // a tank just dropped meets their push where it is coming from (up to 9 tiles); else what is within 5.5
            let near = foes.map { (b: $0, d: Arena.tiles(feet($0).x, feet($0).y, A.x, A.y)) }.filter { $0.d <= (A.fresh ? 9 : attack ? 6.5 : 5.5) }.sorted { $0.d < $1.d }
            let fight = Array(near.prefix(4))
            let info0 = String(format: "anchor=%@@%d,%d%@", A.card, A.x, A.y, A.fresh ? "(fresh)" : "")
            guard !fight.isEmpty else { return (nil, "1-nofoe " + info0) }
            // their side of my troop: the nearest ones count most
            var fx = 0.0, fy = 0.0, wsum = 0.0
            for f in fight { let w = 1 / max(0.5, f.d); fx += Double(feet(f.b).x) * w; fy += Double(feet(f.b).y) * w; wsum += w }
            fx /= wsum; fy /= wsum
            var ux = (fx - Double(A.x)) / Arena.tileW, uy = (fy - Double(A.y)) / Arena.tileH
            let ul = hypot(ux, uy)
            if ul < 0.3 { ux = 0; uy = -1 } else { ux /= ul; uy /= ul }
            let bx = -ux, by = -uy
            let ideal = (x: A.x + Int(bx * 2.5 * Arena.tileW), y: A.y + Int(by * 2.5 * Arena.tileH))
            // where each of them fights my troop: right in front of it (its own range from my troop, on its side), or
            // where it already stands when it is that close
            let meet: [(x: Int, y: Int)] = fight.map { f in
                let fu = supportFoeUnit(f.b), p = feet(f.b)
                guard f.d > fu.range + 1 else { return p }
                let k = (fu.range + 0.6) / f.d
                return (A.x + Int(Double(p.x - A.x) * k), A.y + Int(Double(p.y - A.y) * k)) }
            func reaches(_ px: Int, _ py: Int) -> Int { meet.filter { Arena.tiles($0.x, $0.y, px, py) <= me.range + reachPad }.count }
            let front = kindOf(fight[0].b) ?? "front troop"
            // a swarm on my troop (3+ of theirs within 2.5 tiles of it) spills around it: one tile further back
            let swarm = fight.filter { $0.d <= 2.5 }.count >= 3
            let want = (me.range < 3 ? 2.0 : 2.5) + (swarm ? 1 : 0)
            var ring: [Cand] = []
            // further back (up to 2 tiles more) only when nearer is not safe: the score prefers `want`
            for d in [want - 0.5, want, want + 0.5, want + 1, want + 1.5, want + 2] where d <= me.range + 1 {
                for deg in [0.0, 20, -20, 40, -40, 60, -60, 85, -85] {
                    let r = deg * .pi / 180, rx = bx * cos(r) - by * sin(r), ry = bx * sin(r) + by * cos(r)
                    let px = A.x + Int((rx * d * Arena.tileW).rounded()), py = A.y + Int((ry * d * Arena.tileH).rounded())
                    guard supportLegal(px, py), supportRiverOK(px, py, infront) else { continue }
                    let n = reaches(px, py)
                    guard n > 0, let m = supportSafe(px, py, flyer: flyer, s, decoys: decoys, behindMine: true) else { continue }
                    let inTower = ["left", "right"].contains { l in !myTowerDown.contains(l) && Arena.tiles(px, py, l == "left" ? 289 : 674, 903) <= Value.towerRange }
                    let score = 1.0 * Double(n) + (inTower ? 0.4 : 0) - 0.5 * abs(d - want) - 0.004 * abs(deg) + 0.05 * min(m, 3)
                    ring.append((px, py, score, String(format: "%.1f tiles behind my %@, away from their %@", d, A.card, front)))
                }
            }
            if let p = pickVaried(ring) {
                return ((p.x, p.y, p.words, " \(card) backs my \(A.card) from behind, in reach of their \(front)."),
                        String(format: "1-behind %@ foe=%@@%d,%d", info0, front, feet(fight[0].b).x, feet(fight[0].b).y))
            }
            // not safe behind it: the nearest safe spot that still reaches the fight
            var grid: [Cand] = []
            let p0 = meet[0], R = me.range + reachPad
            for gx in stride(from: -R, through: R, by: 0.75) { for gy in stride(from: -R, through: R, by: 0.75) where hypot(gx, gy) <= R {
                let px = p0.x + Int(gx * Arena.tileW), py = p0.y + Int(gy * Arena.tileH)
                // same side as my troop, within CR_EYE_SUPPORT_NEAREST (4.5) tiles of the spot behind it
                guard supportLegal(px, py), supportRiverOK(px, py, infront), lane(of: px) == lane(of: A.x),
                      Arena.tiles(px, py, ideal.x, ideal.y) <= Brain.knob("CR_EYE_SUPPORT_NEAREST", 4.5),
                      reaches(px, py) > 0, let m = supportSafe(px, py, flyer: flyer, s, decoys: decoys, behindMine: true) else { continue }
                grid.append((px, py, -Arena.tiles(px, py, ideal.x, ideal.y) + 0.05 * min(m, 3), "nearest safe spot in reach of their \(front) (behind my \(A.card) was in their reach)"))
            } }
            if let p = pickVaried(grid) {
                return ((p.x, p.y, p.words, " \(card) reaches the fight at my \(A.card) from the nearest safe spot."),
                        String(format: "1-nearest %@ foe=%@@%d,%d", info0, front, p0.x, p0.y))
            }
            return (nil, String(format: "1-none %@ foe=%@@%d,%d", info0, front, p0.x, p0.y))
        }
        // --- case 2: no troop of mine in this fight: where it and my tower both hit the attacker, from its path
        guard !attack, let tw = vMyTower(ln, s) else { return (nil, attack ? "attack-noanchor" : "no-tower") }
        let lanes = foes.filter { lane(of: $0.x) == ln && $0.y > river - 110 }
        guard let atk = lanes.min(by: { etaToTower($0, tw) < etaToTower($1, tw) }) else { return (nil, "2-nofoe") }
        let au = supportFoeUnit(atk), name = kindOf(atk) ?? "attacker"
        // its path: from its feet to where it stops to hit my tower (its range from the tower's edge), at its speed
        let tR = tw.king ? 2.0 : Value.towerHalf
        var path: [(x: Int, y: Int, t: Double)] = []
        var ex = Double(feet(atk).x), ey = Double(feet(atk).y), tt = 0.0
        while tt <= 8 {
            path.append((Int(ex), Int(ey), tt))
            var gx = Double(tw.x), gy = Double(tw.y)
            if ey < Double(river) - 10 && !au.flying { gx = Double(Brain.laneX(ln)); gy = Double(river) + 20 }
            let dx = (gx - ex) / Arena.tileW, dy = (gy - ey) / Arena.tileH, dl = hypot(dx, dy)
            if gx == Double(tw.x) && dl - tR <= au.range { break }
            let step = min(dl, max(0.3, au.tps) * 0.25)
            ex += dx / max(0.001, dl) * step * Arena.tileW; ey += dy / max(0.001, dl) * step * Arena.tileH
            tt += 0.25
        }
        let stop = path.last!
        let landT = Brain.knob("CR_EYE_LEAD_LAT", 0.35) + Value.deployS
        let others = lanes.filter { !($0.x == atk.x && $0.y == atk.y) }
        var cands: [Cand] = []
        let R = me.range + 0.2
        for gx in stride(from: -R, through: R, by: 0.75) { for gy in stride(from: -R, through: R, by: 0.75) where hypot(gx, gy) <= R {
            let px = stop.x + Int(gx * Arena.tileW), py = stop.y + Int(gy * Arena.tileH)
            guard supportLegal(px, py), supportRiverOK(px, py, infront), lane(of: px) == ln else { continue }
            // both hit it: points of its path after my troop has landed, in my range and in my tower's range
            let both = path.filter { $0.t >= landT && Arena.tiles($0.x, $0.y, px, py) <= R && Arena.tiles($0.x, $0.y, tw.x, tw.y) <= Value.towerRange + tR }
            guard let first = both.first, let m = supportSafe(px, py, flyer: flyer, s, decoys: decoys) else { continue }
            let extra = others.filter { Arena.tiles(feet($0).x, feet($0).y, px, py) <= R + 1 }.count
            let inTower = Arena.tiles(px, py, tw.x, tw.y) <= Value.towerRange
            // seconds both hit it in the next 6 s (once it stops at my tower it stays there)
            let cov = min(6, Double(both.count) * 0.25 + (both.last.map { $0.t == stop.t } == true ? max(0, 6 - stop.t) : 0))
            let score = 0.3 * cov - 0.3 * (first.t - landT) + 0.3 * Double(extra) + (inTower ? 0.5 : 0) + 0.1 * min(m, 3)
                - 0.02 * Arena.tiles(px, py, stop.x, stop.y)
            cands.append((px, py, score, "where my \(tw.king ? "King" : "\(ln) tower") and it both hit their \(name) on its path"))
        } }
        let info2 = String(format: "2-path foe=%@@%d,%d stop=%d,%d", name, feet(atk).x, feet(atk).y, stop.x, stop.y)
        if let p = pickVaried(cands) {
            return ((p.x, p.y, p.words, " \(card) and my tower both hit their \(name) where it stops."), info2)
        }
        return (nil, "2-none " + info2)
    }
}
// ════════════════════════════════════════════════════════════════════════════════════════════════ end support-follow
