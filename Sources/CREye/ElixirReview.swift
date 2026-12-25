import Foundation

// Elixir review (Isidro, Dec 19 2026: "lets always look at last game and see how our elixir prediction was, and how we
// can improve it"). The BRAIN only GUESSES the opponent's elixir (start 5, +1 every 2.8 s or 1.4 s in double elixir,
// minus each card it sees them drop). There is no true value on screen, so this checks the guess against itself and
// against what they did next:
// - impossible plays: they dropped a card that cost more than the guess said they had -> the guess was too LOW
//   (or a cost was over-guessed / a drop counted twice);
// - spend seen vs income: they earn about 1 elixir per 2.8 s; if far less was seen spent, drops were missed and
//   the guess runs HIGH (they look rich when they are poor: we wait when we could punish);
// - punishes that failed: we played "punish-low" and they dropped a card within 3 s -> they were not low;
// - stuck at 10: long stretches where the guess sat at 10 with no drop seen (real players rarely leak that long).
// Written after every match (results.jsonl -> elixir, and an "=== elixir review" line), and on demand with
// `cr-eye elixir-review [match log]` (default: the last match), which replays the log through a fresh BRAIN.

struct ElixirReviewResult: Codable {
    var drops = 0, named = 0
    var spentSeen = 0, income = 0              // elixir they were seen to spend / could have earned (incl. the 5 at start)
    var seenPct = 0                            // spentSeen / income
    var impossible = 0, impossibleElixir = 0.0 // drops the guess said they couldn't afford, and by how much
    var punishes = 0, punishesAnswered = 0     // punish-low plays, and how many they answered within 3 s
    var secondsAt10 = 0.0
    var grade = ""                             // good / runs high / runs low / mixed
    var fixes: [String] = []
    var summary = ""
    var tracking: EnemyTracking? = nil         // how well their drops were seen AND named (optional: older lines lack it)
}

/// Enemy tracking score (Isidro, Dec 19 2026: "lets make sure we can see the enemy too.. all enemy troops should be easily
/// trackable"): of the drops the BRAIN counted, how many got a card name (at once, or later as the troop walked out of its
/// deploy clock), and how long a name took. A deploy clock has no name, so "named at sight" alone undercounts.
struct EnemyTracking: Codable {
    var drops = 0, named = 0, namedAtSight = 0, namedLater = 0
    var namedPct = 0
    var avgSecondsToName = 0.0                 // over the named drops (0 for one named at sight)
    var dropList: [String] = []                // "48.9s Dark Prince (+0.6 s)", "52.2s unnamed"
    var summary = ""
}

final class ElixirReview {
    private var r = ElixirReviewResult()
    private var t0: Double? = nil, lastT = 0.0, firstTimer: Int? = nil, lastTimer: Int? = nil
    private var doubleSecs = 0.0, normalSecs = 0.0
    private var dropTimes: [Double] = []
    private var punishTimes: [Double] = []

    private var dropNames: [(t: Double, name: String?, at: Double?)] = []
    func drop(t: Double, cost: Int, named: String?, before: Double) {
        dropNames.append((t, named, named == nil ? nil : t))
        r.drops += 1; if named != nil { r.named += 1 }; r.spentSeen += cost; dropTimes.append(t)
        if Double(cost) > before + 0.5 { r.impossible += 1; r.impossibleElixir += Double(cost) - before }
    }

    /// a drop counted unnamed got its name at time t (Brain.onName); the first name sticks for the score
    func named(dropT: Double, name: String, t: Double) {
        guard let i = dropNames.lastIndex(where: { abs($0.t - dropT) < 0.01 }) else { return }
        if dropNames[i].name == nil { dropNames[i].name = name; dropNames[i].at = t }
    }

    func trackingScore() -> EnemyTracking {
        var e = EnemyTracking(); e.drops = dropNames.count
        let named = dropNames.filter { $0.name != nil }
        e.named = named.count; e.namedAtSight = r.named; e.namedLater = named.count - r.named
        e.namedPct = e.drops > 0 ? e.named * 100 / e.drops : 0
        let secs = named.map { max(0, ($0.at ?? $0.t) - $0.t) }
        e.avgSecondsToName = secs.isEmpty ? 0 : ((secs.reduce(0, +) / Double(secs.count)) * 10).rounded() / 10
        e.dropList = dropNames.map { d in String(format: "%.1fs ", d.t) + (d.name.map { n in n + (d.at.map { $0 - d.t > 0.05 ? String(format: " (+%.1f s)", $0 - d.t) : "" } ?? "") } ?? "unnamed") }
        e.summary = "Enemy tracking: \(e.named) of \(e.drops) drops named (\(e.namedPct)%; \(e.namedAtSight) at sight, \(e.namedLater) later), "
            + String(format: "%.1f s to a name on average.", e.avgSecondsToName)
        return e
    }

    /// every battle frame, with the estimate after the BRAIN read it and the rule it chose
    func frame(_ s: GameState, estimate: Double, played rule: String?) {
        guard s.battle else { return }
        if t0 == nil { t0 = s.t; firstTimer = s.timerSec }
        let dt = min(max(s.t - lastT, 0), 1); lastT = s.t
        if let ts = s.timerSec { lastTimer = ts }
        let fast = (s.timerSec.map { $0 <= 60 } ?? false)
        if fast { doubleSecs += dt } else { normalSecs += dt }
        if estimate >= 9.95, !dropTimes.contains(where: { abs($0 - s.t) < 3 }) { r.secondsAt10 += dt }
        if rule == "punish-low" { punishTimes.append(s.t) }
    }

    func finish() -> ElixirReviewResult {
        // income: 5 to start (if we saw the start) + 1 per 2.8 s, 1 per 1.4 s in the last minute / overtime, capped by
        // nothing (a perfect player never leaks): an upper bound on what they could spend.
        let start = (firstTimer ?? 0) >= 170 ? 5.0 : 0.0
        r.income = Int((start + normalSecs / 2.8 + doubleSecs / 1.4).rounded())
        r.seenPct = r.income > 0 ? r.spentSeen * 100 / r.income : 0
        r.punishes = punishTimes.count
        r.punishesAnswered = punishTimes.filter { p in dropTimes.contains { $0 > p && $0 - p <= 3 } }.count
        var fixes: [String] = []
        let high = r.seenPct < 60 || r.secondsAt10 > 20
        let low = r.impossible >= 2
        if r.seenPct < 60 {
            fixes.append("Only \(r.seenPct)% of their possible elixir was seen spent: drops are being missed (badges hidden in fights, spells have no badge). Count spells (their Arrows/Fireball/Log hitting my troops or towers) and drops near crowded fights; or let the guess drain to ~5 when no drop is seen for 10 s.")
        }
        if r.secondsAt10 > 20 { fixes.append(String(format: "The guess sat at 10 for %.0f s with no drop seen: real players rarely leak that long, so cap the guess at ~8 when nothing is seen for 8 s.", r.secondsAt10)) }
        if low { fixes.append(String(format: "%d drops cost more than the guess said they had (%.1f elixir short in all): a cost was over-guessed (unnamed size-based costs 3-5) or one card was counted twice. Name more units (TroopID) and merge drops within 1.5 s in the same lane.", r.impossible, r.impossibleElixir)) }
        if r.punishes > 0 && r.punishesAnswered * 2 > r.punishes { fixes.append("\(r.punishesAnswered) of \(r.punishes) punishes were answered within 3 s: they weren't low. Punish only when the guess is <= 2 AND it was confirmed by an expensive card (5+) in the last 4 s.") }
        let tr = trackingScore(); r.tracking = tr
        if tr.named * 2 < tr.drops { fixes.append("Only \(tr.named) of \(tr.drops) drops were named (\(tr.namedAtSight) at sight, \(tr.namedLater) later); the rest used a typical cost. Teach TroopID the unnamed troops (tools/troop-crops.py -> data/troops/labels.json -> cr-eye troops build).") }
        r.grade = high && low ? "mixed" : high ? "runs high (they had less than we thought)" : low ? "runs low (they had more than we thought)" : "good"
        r.fixes = fixes
        r.summary = "Elixir guess: \(r.grade). \(r.drops) drops seen (\(r.named) named), \(r.spentSeen) of ~\(r.income) possible elixir seen spent (\(r.seenPct)%), \(r.impossible) impossible, punishes answered \(r.punishesAnswered)/\(r.punishes), \(Int(r.secondsAt10)) s stuck at 10."
        return r
    }

    /// Replay a match log through a fresh BRAIN and review its elixir guess.
    /// `relabel`: name the enemy troops again from the saved frames with the current TroopID (data/troops/prints.bin)
    /// instead of the names in the log, to see what a newly taught troop reader would have named.
    static func replay(_ path: String, relabel: Bool = false) -> ElixirReviewResult? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        struct Line: Codable, StateLine { var state: GameState; let suggestion: Suggestion }
        var lines = text.split(separator: "\n").compactMap { try? JSONDecoder().decode(Line.self, from: Data($0.utf8)) }
        // Logs from before the clocks and flames were read (Dec 19 evening): read them from the saved frames
        // (matches/<log>/t*.jpg, about one a second) and put them on the log line nearest each frame.
        if !lines.contains(where: { $0.state.clocks != nil || $0.state.flames != nil }) {
            let frames = PlaysReplay.frames(String(path.dropLast(6)))
            if !frames.isEmpty { for i in lines.indices { lines[i].state.playsRead = true } }
            for (t, f) in frames {
                guard let i = lines.indices.min(by: { abs(lines[$0].state.t - t) < abs(lines[$1].state.t - t) }), abs(lines[i].state.t - t) < 0.4 else { continue }
                let cl = Plays.clocks(f), fl = Plays.flames(f).filter { $0.size >= 40 }
                if !cl.isEmpty { lines[i].state.clocks = cl }; if !fl.isEmpty { lines[i].state.flames = fl }
            }
        }
        if relabel { relabelTroops(&lines, PlaysReplay.frames(String(path.dropLast(6)))) }
        guard lines.contains(where: { $0.state.battle }) else { return nil }
        let brain = Brain(), rv = ElixirReview()
        brain.onDrop = { t, c, n, b in rv.drop(t: t, cost: c, named: n, before: b) }
        brain.onName = { d, n, t in rv.named(dropT: d, name: n, t: t) }
        for l in lines where l.state.battle {
            _ = brain.decide(l.state)
            let played = l.suggestion.reason.contains("[hands: played]") ? l.suggestion.rule : nil
            rv.frame(l.state, estimate: brain.enemyElixir, played: played)
            if ProcessInfo.processInfo.environment["CR_EYE_ELIX_TRACE"] != nil { print(String(format: "@guess %.2f %.2f", l.state.t, brain.enemyElixir)) }
        }
        return rv.finish()
    }

    /// Re-names every enemy badge of the log lines from the saved frames (about one a second): a line with a frame is
    /// read by TroopID; the lines between frames carry the name of the badge within 60 px read in the last 1.2 s (the
    /// same troop walking), as the live EYE's own tracks do. Lines with no frame near get no names.
    static func relabelTroops<L>(_ lines: inout [L], _ frames: [(Double, Frame)]) where L: StateLine {
        guard !frames.isEmpty else { return }
        let id = TroopID()
        var at: [Int: Frame] = [:]
        for (t, f) in frames {
            guard let i = lines.indices.min(by: { abs(lines[$0].state.t - t) < abs(lines[$1].state.t - t) }), abs(lines[i].state.t - t) < 0.4 else { continue }
            at[i] = f
        }
        var seen: [(t: Double, x: Int, y: Int, k: String?, air: Bool?)] = []
        for i in lines.indices where lines[i].state.battle {
            let st = lines[i].state, t = st.t
            seen.removeAll { t - $0.t > 1.2 || $0.t > t }
            var ks: [String?] = [], airs: [Bool?] = []
            if let f = at[i] {
                for (b, l) in zip(st.enemies, id.label(f, st.enemies, t: t, mine: st.mine)) { ks.append(l.0); airs.append(l.1); seen.append((t, b.x, b.y, l.0, l.1)) }
                if ProcessInfo.processInfo.environment["CR_EYE_RELABEL_TRACE"] != nil {
                    print(String(format: "@relabel %.1f ", t) + zip(st.enemies, ks).map { "\($0.x),\($0.y)/\($0.size):\($1 ?? "-")" }.joined(separator: " ")) }
            } else {
                for b in st.enemies {
                    let m = seen.filter { abs($0.x - b.x) < 60 && abs($0.y - b.y) < 60 }.min { abs($0.x - b.x) + abs($0.y - b.y) < abs($1.x - b.x) + abs($1.y - b.y) }
                    ks.append(m?.k); airs.append(m?.air)
                    if let m { seen.append((t, b.x, b.y, m.k, m.air)) }
                }
            }
            lines[i].state.enemyKinds = ks; lines[i].state.enemyAir = airs
        }
        // The live EYE reads every frame (~6 a second); the saved frames are ~1 a second, so a badge first logged between
        // two frames looked unnamed until the next one. Like the live reader, a line between frames takes the name the
        // nearest frame (CR_EYE_RELABEL_NEAR s, 0.6; 0 = off) read for a badge within 60 px (Dec 20 2026).
        let near = Double(ProcessInfo.processInfo.environment["CR_EYE_RELABEL_NEAR"] ?? "") ?? 0.6
        guard near > 0 else { return }
        var reads: [(t: Double, x: Int, y: Int, k: String, air: Bool?)] = []
        for i in at.keys.sorted() { let st = lines[i].state
            let ks = st.enemyKinds ?? [], airs = st.enemyAir ?? []
            for (j, b) in st.enemies.enumerated() where j < ks.count { if let k = ks[j] { reads.append((st.t, b.x, b.y, k, j < airs.count ? airs[j] : nil)) } } }
        for i in lines.indices where lines[i].state.battle && at[i] == nil {
            let st = lines[i].state; var ks = st.enemyKinds ?? st.enemies.map { _ in nil }, airs = st.enemyAir ?? st.enemies.map { _ in nil }
            for (j, b) in st.enemies.enumerated() where j < ks.count && ks[j] == nil {
                if let m = reads.filter({ abs($0.t - st.t) <= near && abs($0.x - b.x) < 60 && abs($0.y - b.y) < 60 })
                    .min(by: { abs($0.t - st.t) * 100 + Double(abs($0.x - b.x) + abs($0.y - b.y)) < abs($1.t - st.t) * 100 + Double(abs($1.x - b.x) + abs($1.y - b.y)) }) {
                    ks[j] = m.k; if j < airs.count { airs[j] = m.air ?? airs[j] }
                }
            }
            lines[i].state.enemyKinds = ks; lines[i].state.enemyAir = airs
        }
    }
}

/// A match-log line with its game state (the replays' own Line structs).
protocol StateLine { var state: GameState { get set } }
