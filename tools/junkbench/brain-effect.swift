import Foundation
// Brain effect of the junk filter (Dec 20 2026; a copy of tools/sim-metrics.swift's closed loop).
// For each match log: the logged enemies as they were (BEFORE) and with the junk filter (AFTER: Junk.swift run on the
// logged blobs, looking at the match's saved frame nearest in time, within 0.6 s; between saved frames the junk spots it
// found stay junk only if they also show no badge on the nearest frame). The BRAIN plays both closed-loop (my elixir and
// hand follow its own plays). Real threats = the AFTER enemies, for both runs.
//   false-threat defence drop: a defence card (Value.isDefence) placed when no real enemy stands on my half or within
//   6 tiles of the drop, and none reaches it within 6 s
//   their elixir: the BRAIN's estimate of the opponent's elixir (enemyElixir), mean |BEFORE - AFTER| and plays counted
// Build: mkdir -p D && cp tools/junkbench/brain-effect.swift D/main.swift &&
//   swiftc -O -module-name crjunk $(ls Sources/CREye/*.swift | grep -v /main.swift) D/main.swift -o D/brain-effect
// Run: D/brain-effect [--deck "A,B,..."] [--write OUTDIR] matches/X.jsonl ...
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

/// AFTER states: the junk filter on the logged blobs.
func filtered(_ frames: [GameState], dir: String) -> ([GameState], Int) {
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasPrefix("t") && $0.hasSuffix(".jpg") }
    let jt = names.compactMap { n in Double(n.dropFirst().dropLast(4)).map { ($0, n) } }.sorted { $0.0 < $1.0 }
    let jf = JunkFilter()
    var cur: (String, Frame)? = nil, out: [GameState] = [], dropped = 0
    for st0 in frames {
        var st = st0
        guard st.battle, !st.enemies.isEmpty else { if !st.battle { jf.reset() }; out.append(st); continue }
        let near = jt.min { abs($0.0 - st.t) < abs($1.0 - st.t) }
        var f: Frame? = nil
        if let near, abs(near.0 - st.t) <= 0.6 {
            if cur?.0 != near.1 { cur = Frame.load(dir + "/" + near.1).map { (near.1, $0) } }
            f = cur?.1
        }
        let r = jf.filter(st.enemies, kinds: st.enemyKinds, t: st.t, frame: f, mine: st.mine)
        if !r.dropped.isEmpty {
            dropped += r.dropped.count
            st.enemies = r.keep.map { st0.enemies[$0] }
            if let k = st0.enemyKinds, k.count == st0.enemies.count { st.enemyKinds = r.keep.map { k[$0] } }
            if let a = st0.enemyAir, a.count == st0.enemies.count { st.enemyAir = r.keep.map { a[$0] } }
        }
        out.append(st)
    }
    return (out, dropped)
}

struct Run { var drops = 0, falseDrops = 0, falseElixir = 0, spent = 0, unans = 0, eps = 0, plays = 0; var elix: [Double] = [] }

func play(_ frames: [GameState], real: [GameState]) -> Run {
    let brain = Brain(); brain.setMyDeck(deck)
    var e: Double? = nil, hand: [String] = [], queue: [String] = [], lastT = 0.0, lastDrag = -9.0, lastTimer = 999, ot = false
    var run = Run()
    var plays: [(t: Double, lane: String)] = []
    for (i, st0) in frames.enumerated() {
        var st = st0
        guard st.battle else { _ = brain.decide(st); run.elix.append(-1); continue }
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
        run.elix.append(brain.enemyElixir)
        if g.action == "play", let c = g.card, let j = hand.firstIndex(of: c), Double(Brain.cost(c)) <= ee, st.t - lastDrag >= 0.9, let x = g.x, let y = g.y {
            e = ee - Double(Brain.cost(c)); lastDrag = st.t
            hand[j] = queue.removeFirst(); queue.append(c)
            brain.notePlayed(c, x, y, t: st.t)
            run.spent += Brain.cost(c)
            if abs(x - 482) <= 40 { plays.append((st.t, "left")); plays.append((st.t, "right")) } else { plays.append((st.t, x < 482 ? "left" : "right")) }
            if Value.isDefence(g), !CardDB.isSpell(c) {
                run.drops += 1
                // a real enemy near the drop now (my half, or 6 tiles), or reaching 6 tiles of it within 6 s?
                var real6 = false
                for k in i..<real.count {
                    let f = real[k]; if f.t - st.t > 6 { break }
                    if f.enemies.contains(where: { (k == i && $0.y + 60 > Int(Layout.riverY)) || Arena.tiles($0.x, $0.y + 60, x, y) <= 6 }) { real6 = true; break }
                }
                if !real6 { run.falseDrops += 1; run.falseElixir += Brain.cost(c) }
            }
        }
    }
    // tower-hit episodes by REAL enemies with no card of mine in that lane in the 10 s before
    var lastHit: [String: Double] = [:]
    for f in real where f.battle {
        for ln in ["left", "right"] {
            let tx = ln == "left" ? 289 : 674
            let hitting = f.enemies.enumerated().contains { (j, b) in
                let ek = f.enemyKinds ?? []; let name = ek.indices.contains(j) ? ek[j] : nil
                let r = name.flatMap { CardDB.get($0) }
                if r?.type == "Spell" { return false }
                return (b.x < 482) == (ln == "left") && b.y + 60 > 760 && Arena.tiles(b.x, b.y + 60, tx, 903) <= 1.5 + (r?.range ?? 1) + 0.6 }
            if hitting {
                if f.t - (lastHit[ln] ?? -99) > 4 { run.eps += 1; if !plays.contains(where: { $0.lane == ln && $0.t <= f.t + 1 && $0.t >= f.t - 10 }) { run.unans += 1 } }
                lastHit[ln] = f.t
            }
        }
    }
    run.plays = brain.theirPlays.count
    return run
}

var tb = Run(), ta = Run(), dElix: [Double] = [], nDropped = 0, nEnemies = 0
let out = sopt("--write")
for path in args where path.hasSuffix(".jsonl") {
    let frames = (try String(contentsOfFile: path, encoding: .utf8)).split(separator: "\n").compactMap { try? JSONDecoder().decode(Line.self, from: Data($0.utf8)).state }
    let (after, nd) = filtered(frames, dir: String(path.dropLast(6)))
    nDropped += nd; nEnemies += frames.reduce(0) { $0 + ($1.battle ? $1.enemies.count : 0) }
    if let out {
        let lines = after.map { json(Line(state: $0)) }.joined(separator: "\n")
        try? lines.write(toFile: out + "/" + (path as NSString).lastPathComponent, atomically: true, encoding: .utf8)
    }
    let b = play(frames, real: after), a = play(after, real: after)
    for (x, y) in zip(b.elix, a.elix) where x >= 0 && y >= 0 { dElix.append(abs(x - y)) }
    print(String(format: "MATCH %@ junk dropped %d | BEFORE defdrops %d false %d (%d elixir) spent %d unanswered %d/%d theirPlays %d | AFTER defdrops %d false %d (%d elixir) spent %d unanswered %d/%d theirPlays %d",
                 (path as NSString).lastPathComponent, nd, b.drops, b.falseDrops, b.falseElixir, b.spent, b.unans, b.eps, b.plays,
                 a.drops, a.falseDrops, a.falseElixir, a.spent, a.unans, a.eps, a.plays))
    for (t, r) in [(0, b), (1, a)] {
        var x = t == 0 ? tb : ta
        x.drops += r.drops; x.falseDrops += r.falseDrops; x.falseElixir += r.falseElixir; x.spent += r.spent; x.unans += r.unans; x.eps += r.eps; x.plays += r.plays
        if t == 0 { tb = x } else { ta = x }
    }
}
let me = dElix.isEmpty ? 0 : dElix.reduce(0, +) / Double(dElix.count)
let big = dElix.filter { $0 >= 1 }.count
print(String(format: "TOTAL junk dropped %d of %d logged enemy entries (%.1f%%)", nDropped, nEnemies, 100 * Double(nDropped) / Double(max(1, nEnemies))))
print(String(format: "TOTAL BEFORE defdrops %d false-threat %d (%d elixir) spent %d unanswered %d/%d theirPlays %d", tb.drops, tb.falseDrops, tb.falseElixir, tb.spent, tb.unans, tb.eps, tb.plays))
print(String(format: "TOTAL AFTER  defdrops %d false-threat %d (%d elixir) spent %d unanswered %d/%d theirPlays %d", ta.drops, ta.falseDrops, ta.falseElixir, ta.spent, ta.unans, ta.eps, ta.plays))
print(String(format: "their-elixir estimate: mean |before - after| %.2f elixir over %d frames; %.1f%% of frames differ by 1+", me, dElix.count, 100 * Double(big) / Double(max(1, dElix.count))))
