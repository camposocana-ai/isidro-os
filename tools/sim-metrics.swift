import Foundation
// Closed-loop replay with drop-timing metrics (scratch analysis tool, Dec 20 2026, mechanics fixes).
// Enemy and board from a logged match; MY elixir and hand follow the BRAIN's own plays (as crsim/simmain.swift).
// Per defence drop (troop or building, Value.isDefence): seconds until an enemy troop-hitter in the log first stands
// within its range + 0.5 tiles of the drop spot (contact). Loaded = deploy 1.0 + phone lag 0.35 s.
setvbuf(stdout, nil, _IOLBF, 0)
let home = ProcessInfo.processInfo.environment["CR_EYE_HOME"] ?? (NSHomeDirectory() + "/Desktop/cr-eye")
let templateDir = home + "/templates"
var args = Array(CommandLine.arguments.dropFirst())
func flag(_ name: String) -> Bool { args.contains(name) }
func sopt(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
let onPhone = false
func json<T: Encodable>(_ v: T) -> String { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; return String(data: try! e.encode(v), encoding: .utf8)! }
func line(_ s: GameState, _ g: Suggestion) -> String { "" }
enum Stop { nonisolated(unsafe) static var now = false }
final class TuneDone: @unchecked Sendable { private let lock = NSLock(); private var done = false
    func set() { lock.lock(); done = true; lock.unlock() }; func get() -> Bool { lock.lock(); defer { lock.unlock() }; return done } }
extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }
struct Line: Codable { let state: GameState }
let deck: [String] = sopt("--deck").map { $0.split(separator: ",").map { String($0) } } ?? (Account.deck("account-a") ?? [])
var tot = (drops: 0, late: 0, tight: 0, none: 0, gaps: [Double](), unans: 0, eps: 0, waits9: 0, arrows: 0, spent: 0, frames: 0, low: 0)
for path in args where path.hasSuffix(".jsonl") {
    let frames = (try String(contentsOfFile: path, encoding: .utf8)).split(separator: "\n").compactMap { try? JSONDecoder().decode(Line.self, from: Data($0.utf8)).state }
    let brain = Brain(); brain.setMyDeck(deck)
    var e: Double? = nil, hand: [String] = [], queue: [String] = [], lastT = 0.0, lastDrag = -9.0, lastTimer = 999, ot = false
    var spent = 0, nb = 0, low = 0, waitsBut9 = 0
    var byCard: [String: Int] = [:]
    var drops: [(t: Double, x: Int, y: Int, c: String, i: Int, rule: String)] = []
    var plays: [(t: Double, lane: String)] = []
    let battle = frames.enumerated().filter { $0.element.battle }
    for (i, st0) in frames.enumerated() {
        var st = st0
        guard st.battle else { _ = brain.decide(st); continue }
        if e == nil {
            e = st.elixirFrac ?? Double(st.elixir ?? 5)
            let h0 = st.hand.filter { deck.contains($0) }
            hand = Set(h0).count == 4 ? st.hand : Array(deck.prefix(4))
            queue = deck.filter { !hand.contains($0) }
            if let n = st.next, let j = queue.firstIndex(of: n) { queue.remove(at: j); queue.insert(n, at: 0) }
            lastT = st.t
        }
        if let ts = st.timerSec { if ts > lastTimer + 20 && lastTimer <= 10 { ot = true }; lastTimer = ts }
        let rate = (ot || (st.timerSec ?? 999) <= 60) ? 1 / 1.4 : 1 / 2.8
        let dt = max(0, min(1.5, st.t - lastT)); lastT = st.t
        var ee = e! + dt * rate
        if ee > 10 { ee = 10 }
        e = ee
        st.elixir = Int(ee); st.elixirFrac = ee; st.elixirOCR = nil; st.hand = hand; st.next = queue.first
        let g = brain.decide(st)
        nb += 1; if ee < 3 { low += 1 }
        if g.action == "wait", g.reason.hasPrefix("Attacker") && g.reason.contains(" but "), ee >= 9 { waitsBut9 += 1 }
        if g.action == "play", let c = g.card, let j = hand.firstIndex(of: c), Double(Brain.cost(c)) <= ee, st.t - lastDrag >= 0.9, let x = g.x, let y = g.y {
            e = ee - Double(Brain.cost(c)); lastDrag = st.t
            hand[j] = queue.removeFirst(); queue.append(c)
            brain.notePlayed(c, x, y, t: st.t)
            spent += Brain.cost(c); byCard[c, default: 0] += 1
            if abs(x - 482) <= 40 { plays.append((st.t, "left")); plays.append((st.t, "right")) } else { plays.append((st.t, x < 482 ? "left" : "right")) }
            if Value.isDefence(g), !CardDB.isSpell(c) { drops.append((st.t, x, y, c, i, g.rule)) }
            if flag("--plays") { print(String(format: "%6.1fs  SIMPLAY elix %.1f %@ @ (%d,%d) [%@] %@", st.t, ee, c, x, y, g.rule, g.spot ?? "")) }
        }
    }
    // contact per defence drop
    var late = 0, tight = 0, none = 0, gaps: [Double] = []
    for d in drops {
        let flyer = CardDB.get(d.c).map(CardDB.flies) ?? false
        var hit: Double? = nil
        for k in (d.i + 1)..<frames.count {
            let f = frames[k]; if f.t - d.t > 12 { break }
            for (j, b) in f.enemies.enumerated() {
                let ek = f.enemyKinds ?? []; let name = ek.indices.contains(j) ? ek[j] : nil
                let r = name.flatMap { CardDB.get($0) }
                if r?.buildingsOnly == true || r?.type == "Building" || r?.type == "Spell" { continue }
                if flyer, let r, r.hitsAir != true { continue }
                if b.y + 60 < Int(Layout.riverY) { continue }
                if Arena.tiles(b.x, b.y + 60, d.x, d.y) <= (r?.range ?? 1) + 0.5 { hit = f.t; break }
            }
            if hit != nil { break }
        }
        if let h = hit { let gp = h - d.t; gaps.append(gp); if gp < 1.35 { late += 1 }; if gp < 1.65 { tight += 1 } } else { none += 1 }
        if flag("--drops") { print(String(format: "  DROP %6.1fs %@ [%@] (%d,%d) contact %@", d.t, d.c, d.rule, d.x, d.y, hit.map { String(format: "+%.1f s", $0 - d.t) } ?? "none in 12 s")) }
    }
    // tower-hit episodes with no card of mine in that lane in the 10 s before
    var unans = 0, eps = 0, lastHit: [String: Double] = [:]
    for (_, f) in battle {
        for ln in ["left", "right"] {
            let tx = ln == "left" ? 289 : 674
            let hitting = f.enemies.enumerated().contains { (j, b) in
                let ek = f.enemyKinds ?? []; let name = ek.indices.contains(j) ? ek[j] : nil
                let r = name.flatMap { CardDB.get($0) }
                if r?.type == "Spell" { return false }
                return (b.x < 482) == (ln == "left") && b.y + 60 > 760 && Arena.tiles(b.x, b.y + 60, tx, 903) <= 1.5 + (r?.range ?? 1) + 0.6 }
            if hitting {
                if f.t - (lastHit[ln] ?? -99) > 4 { eps += 1; if !plays.contains(where: { $0.lane == ln && $0.t <= f.t + 1 && $0.t >= f.t - 10 }) { unans += 1 } }
                lastHit[ln] = f.t
            }
        }
    }
    let gs = gaps.sorted(), med = gs.isEmpty ? 0 : gs[gs.count / 2]
    print(String(format: "MATCH %@ defdrops %d late(<1.35) %d tight(<1.65) %d nocontact %d medGap %.1f | towerHitEps %d unanswered %d | waits@9+ %d | spent %d elix<3 %.0f%% | Arrows %d",
                 (path as NSString).lastPathComponent, drops.count, late, tight, none, med, eps, unans, waitsBut9, spent, 100 * Double(low) / Double(max(1, nb)), byCard["Arrows"] ?? 0))
    if flag("--cards") { print("  cards: " + byCard.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")) }
    tot.drops += drops.count; tot.late += late; tot.tight += tight; tot.none += none; tot.gaps += gaps; tot.unans += unans; tot.eps += eps
    tot.waits9 += waitsBut9; tot.arrows += byCard["Arrows"] ?? 0; tot.spent += spent; tot.frames += nb; tot.low += low
}
let gs = tot.gaps.sorted()
print(String(format: "TOTAL defdrops %d late %d (%.0f%%) tight %d (%.0f%%) nocontact %d medGap %.1f | towerHitEps %d unanswered %d | waits@9+ %d | spent %d elix<3 %.0f%% | Arrows %d",
             tot.drops, tot.late, 100 * Double(tot.late) / Double(max(1, tot.drops)), tot.tight, 100 * Double(tot.tight) / Double(max(1, tot.drops)), tot.none,
             gs.isEmpty ? 0 : gs[gs.count / 2], tot.eps, tot.unans, tot.waits9, tot.spent, 100 * Double(tot.low) / Double(max(1, tot.frames)), tot.arrows))
