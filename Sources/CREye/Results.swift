import CryptoKit
import Foundation

// Match results (Isidro, Dec 19 2026: "let clash hands record log if win or not along with other needed data to improve
// win ratio"). One line per battle in matches/results.jsonl: win / loss / draw, how it was decided, and what helps
// the win rate: crowns, tower damage per lane, when and where the first tower fell, elixir wasted at 10, the cards and
// rules played, the enemy cards seen, opponent trophies. `cr-eye results` sums them up (win rate and what differs
// between wins and losses); `cr-eye results --backfill` rebuilds lines for older match logs.

struct MatchResult: Codable {
    var log: String                     // the match log's stamp (matches/<log>.jsonl)
    var account: String? = nil
    var device: String = ""
    var deck: [String] = []
    var oppTrophies: Int? = nil
    var trophiesBefore: Int? = nil, trophiesAfter: Int? = nil, change: Int? = nil
    var result = "unknown"              // win, loss, draw, unknown
    var decidedBy = "towers"            // trophies (the home screen's count moved) or towers (crowns counted on screen)
    var crowns = 0, crownsAgainst = 0
    var seconds = 0.0
    var overtime = false
    var cut: Bool? = nil                // the run stopped before the battle ended (picture lost, or stopped)
    var fullView = true                 // false: the log started after the battle did (towers that fell before aren't counted)
    var damageTaken = 0, damageDealt = 0
    var myLeftLost = 0, myRightLost = 0, myKingLost = 0
    var firstTowerLost: String? = nil   // "left at 1:12" (battle clock), the first of mine to fall
    var firstTowerTaken: String? = nil  // theirs
    var leakSeconds = 0.0               // seconds sitting at 10 elixir (elixir that was wasted)
    var cardsPlayed = 0
    var plays: [String: Int] = [:]      // card -> times played
    var rules: [String: Int] = [:]      // Brain rule -> times it played a card
    var lanePlays: [String: Int] = [:]  // left / right / centre
    var enemyCards: [String: Int] = [:] // enemy unit -> frames seen (TroopID, when it was sure)
    var handUnknownPct = 0              // % of frames with an unread hand card (EYE quality)
    var note = ""                       // one line in plain words
    var plan: String? = nil                  // the comeback planner's modes and chances (Brain.comebackSummary)
    var elixir: ElixirReviewResult? = nil   // how good the guess of their elixir was, and what to fix (ElixirReview)
    // Traceability (review Dec 20 2026 C16): which build and settings played this battle, so a fix can be judged
    var build: String? = nil                 // ResultTracker.buildID: first 12 hex of the running binary's SHA-256 + its date
    var reserve: Int? = nil                  // the BRAIN's elixir reserve this battle (rules + tuning)
    var tuning: [String: Double]? = nil      // this battle's tuning snapshot (knobs + reserveDelta)
    var off: [String]? = nil                 // rules switched off this battle (Rules panel + the A/B trial arm)
}

/// Follows one battle frame by frame and writes its MatchResult once the result is known.
final class ResultTracker {
    let path: String
    private(set) var current: MatchResult? = nil
    var planNote: String? = nil                       // set by the player just before end(): Brain.comebackSummary()
    var settings: (reserve: Int, off: Set<String>)? = nil   // set by the player at battle start (C16 stamp)
    /// the running binary: SHA-256 (first 12 hex) and its file date, read once
    static let buildID: String = {
        guard let p = Bundle.main.executablePath, let d = FileManager.default.contents(atPath: p) else { return "unknown" }
        let h = SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined().prefix(12)
        let m = (try? FileManager.default.attributesOfItem(atPath: p)[.modificationDate] as? Date)?.map { ISO8601DateFormatter().string(from: $0) } ?? ""
        return "\(h) \(m)"
    }()
    private var pending: MatchResult? = nil          // battle over, waiting for the home screen's trophies
    private var pendingHome: Double? = nil
    private var homeTrophies: Int? = nil, homeT = -1.0, lastEnd = -1.0
    // per battle
    private var hp: [String: (max: Int, last: Int)] = [:]
    // a tower is tracked only after 3 reads in a row that agree (each the same or a little lower than the one before):
    // a single stray number (a notification banner read as a King, Dec 19 16-20-25) never starts one
    private var streak: [String: (first: Int, last: Int, n: Int)] = [:]
    private var lastTimerSec: Int? = nil
    private var missingSince: [String: (t: Double, clock: String)] = [:]   // when a tower's number vanished
    private var down: [String: String] = [:]          // tower key -> battle clock when it fell
    private var t0 = 0.0, lastT = 0.0, frames = 0, unknownHand = 0, lastTimer: String? = nil, timerRestarts = 0
    private var prevTimer: Int? = nil
    var onWrite: ((MatchResult) -> Void)? = nil
    private(set) var review = ElixirReview()

    init(dir: String) { path = dir + "/results.jsonl" }

    /// The home screen's trophy count (device menus only). Finishes the waiting result once it has settled.
    func home(trophies: Int, t: Double) {
        homeTrophies = trophies; homeT = t
        guard pending != nil else { return }
        if pendingHome == nil { pendingHome = t }
        if t - pendingHome! >= 2.5 { finish() }       // the count animates for a moment after a result
    }

    func begin(log: String, account: String?, device: String, deck: [String], t: Double) {
        finish()
        var r = MatchResult(log: log); r.account = account; r.device = device; r.deck = deck
        if homeT > lastEnd { r.trophiesBefore = homeTrophies }
        current = r; hp = [:]; streak = [:]; missingSince = [:]; down = [:]; t0 = t; lastT = t; frames = 0; unknownHand = 0
        lastTimer = nil; lastTimerSec = nil; timerRestarts = 0; prevTimer = nil; review = ElixirReview()
    }

    /// The account became known during the battle (the opponent's trophies, or the deck read from the hand).
    func setAccount(_ a: String?) { if current != nil, let a { current!.account = a } }
    /// The deck read from the hand this battle (begin() only had the account's saved deck).
    func setDeck(_ d: [String]) { if current != nil, !d.isEmpty { current!.deck = d } }

    func frame(_ s: GameState) {
        guard var r = current else { return }
        let dt = min(max(s.t - lastT, 0), 1); lastT = s.t; frames += 1
        if frames == 1, let sec = s.timerSec, sec < 170 { r.fullView = false }
        if r.oppTrophies == nil { r.oppTrophies = s.oppTrophies }
        if (s.elixirFrac ?? Double(s.elixir ?? 0)) >= 9.95 { r.leakSeconds += dt }
        if s.hand.contains(where: { $0 == "?" || $0.isEmpty }) || s.hand.count < 4 { unknownHand += 1 }
        for (i, k) in (s.enemyKinds ?? []).enumerated() where k != nil && i < s.enemies.count { r.enemyCards[k!, default: 0] += 1 }
        // overtime: the clock runs out and starts again
        if let sec = s.timerSec { if let p = prevTimer, sec > p + 30 { timerRestarts += 1 }; prevTimer = sec; lastTimerSec = sec }
        if s.timer != nil { lastTimer = s.timer }
        let towers: [(String, Int?)] = [("myLeft", s.myLeft), ("myRight", s.myRight), ("myKing", s.myKing),
                                         ("enemyLeft", s.enemyLeft), ("enemyRight", s.enemyRight), ("enemyKing", s.enemyKing)]
        for (k, v) in towers {
            if let v {
                if hp[k] == nil {
                    if let c = streak[k], v <= c.last, c.last - v <= 1500 { streak[k] = (c.first, v, c.n + 1) } else { streak[k] = (v, v, 1) }
                    guard let c = streak[k], c.n >= 3 else { continue }
                    hp[k] = (c.first, v); streak[k] = nil; missingSince[k] = nil; continue
                }
                let old = hp[k]; hp[k] = (max(old?.max ?? v, v), v); missingSince[k] = nil
            } else if hp[k] == nil {
                streak[k] = nil
            } else if down[k] == nil, missingSince[k] == nil {
                missingSince[k] = (s.t, lastTimer ?? String(format: "%.0fs", s.t - t0))
            }
        }
        current = r
    }

    func played(card: String, rule: String, x: Int) {
        guard current != nil else { return }
        current!.cardsPlayed += 1; current!.plays[card, default: 0] += 1; current!.rules[rule, default: 0] += 1
        let mid = Double(Layout.midX), lane = abs(Double(x) - mid) < 40 ? "centre" : (Double(x) < mid ? "left" : "right")
        current!.lanePlays[lane, default: 0] += 1
    }

    /// The battle screen is gone: work out what can be known now; the trophies settle it on the home screen.
    /// cut: the run stopped mid-battle (no picture, or stopped): the end wasn't seen, so the result is unknown.
    func end(t: Double, cut: Bool = false) {
        guard var r = current else { return }
        current = nil; lastEnd = t
        r.plan = planNote; planNote = nil
        r.seconds = (lastT - t0).rounded()
        r.overtime = timerRestarts > 0 || r.seconds > 190
        r.handUnknownPct = frames > 0 ? unknownHand * 100 / frames : 0
        // A princess tower whose number vanished and stayed gone has fallen (low before: 1 s gone; else 5 s). A King
        // never falls mid-battle (its number vanishing then is a misread: the 915 "King" of 16-20-25 was a banner), and
        // numbers that vanish in the last 6 s are the end screen taking over, not towers falling...
        func isKing(_ k: String) -> Bool { k.hasSuffix("King") }
        for (k, m) in missingSince where down[k] == nil && m.t < lastT - 6 && !isKing(k) {
            let gone = lastT - m.t, low = (hp[k]?.last ?? 9999) < 500
            if (low && gone >= 1) || gone >= 5 { down[k] = m.clock }
        }
        // ...except what ended the battle. A battle that stops with time left on the clock was ended by a tower: a King
        // (three crowns), or in overtime the first princess tower to fall. Kings fall exactly then (16-25-16: our King at
        // 749 with 1:23 left was saved as 0-1, not 0-3). The tower must have been low (under 1000) and either still
        // showing on the last battle frame or gone in the last 6 s.
        let endedOnClock = (lastTimerSec ?? 0) <= 3
        if !cut, !endedOnClock {
            let lastClock = lastTimer ?? String(format: "%.0fs", lastT - t0)
            let ends = hp.filter { k, h in down[k] == nil && h.last < 1000 && (missingSince[k].map { $0.t >= lastT - 6 } ?? true) }
            let kings = ends.filter { isKing($0.key) }
            if let k = kings.min(by: { $0.value.last < $1.value.last }) { down[k.key] = missingSince[k.key]?.clock ?? lastClock }
            else if timerRestarts > 0, let k = ends.min(by: { $0.value.last < $1.value.last }) { down[k.key] = missingSince[k.key]?.clock ?? lastClock }
        }
        func lost(_ k: String) -> Int { guard let h = hp[k] else { return 0 }; return down[k] != nil ? h.max : h.max - h.last }
        r.myLeftLost = lost("myLeft"); r.myRightLost = lost("myRight"); r.myKingLost = lost("myKing")
        r.damageTaken = r.myLeftLost + r.myRightLost + r.myKingLost
        r.damageDealt = lost("enemyLeft") + lost("enemyRight") + lost("enemyKing")
        r.crowns = down["enemyKing"] != nil ? 3 : ["enemyLeft", "enemyRight"].filter { down[$0] != nil }.count
        r.crownsAgainst = down["myKing"] != nil ? 3 : ["myLeft", "myRight"].filter { down[$0] != nil }.count
        func first(_ keys: [String]) -> String? {
            let d = keys.compactMap { k in down[k].map { (k, $0) } }
            // the clock counts down: the larger time fell first (overtime clocks can't be told apart; keep the first found)
            guard let f = d.max(by: { clock($0.1) < clock($1.1) }) else { return nil }
            return "\(f.0.replacingOccurrences(of: "my", with: "").replacingOccurrences(of: "enemy", with: "").lowercased()) at \(f.1)"
        }
        r.firstTowerLost = first(["myLeft", "myRight", "myKing"]); r.firstTowerTaken = first(["enemyLeft", "enemyRight", "enemyKing"])
        r.result = r.crowns > r.crownsAgainst ? "win" : r.crowns < r.crownsAgainst ? "loss" : "draw"
        if !r.fullView && r.result != "win" { r.result = "unknown" }    // a tower may have fallen before the log began
        if cut { r.result = "unknown"; r.cut = true }
        r.elixir = review.finish()
        pending = r; pendingHome = nil
    }

    private func clock(_ s: String) -> Int {
        let p = s.split(separator: ":").compactMap { Int($0) }; return p.count == 2 ? p[0] * 60 + p[1] : 0
    }

    /// Write the waiting result (with the trophies if the home screen showed them since).
    func finish() {
        guard var r = pending else { return }
        pending = nil; pendingHome = nil
        if homeT > lastEnd, let after = homeTrophies { r.trophiesAfter = after }
        if let b = r.trophiesBefore, let a = r.trophiesAfter, abs(a - b) <= 60 {
            r.change = a - b; r.decidedBy = "trophies"
            r.result = a > b ? "win" : a < b ? "loss" : (r.crowns == r.crownsAgainst ? "draw" : r.result)
        }
        r.note = ResultTracker.describe(r)
        if let e = r.elixir { r.note += " " + e.summary + (e.tracking.map { " " + $0.summary } ?? "") }
        if let c = r.plan { r.note += " " + c }
        r.build = ResultTracker.buildID
        if let st = settings { r.reserve = st.reserve; r.off = st.off.sorted() }
        var tu = Tuning.current.knobs; tu["reserveDelta"] = Double(Tuning.current.reserveDelta); r.tuning = tu
        ResultTracker.append(r, to: path)
        onWrite?(r)
    }

    static func describe(_ r: MatchResult) -> String {
        var s = r.result.uppercased() + " \(r.crowns)-\(r.crownsAgainst)"
        if let c = r.change { s += " (\(c >= 0 ? "+" : "")\(c)" + (r.trophiesAfter.map { ", \($0) trophies" } ?? "") + ")" }
        if r.overtime { s += " in overtime" }
        s += ". Took \(r.damageTaken) tower damage (left \(r.myLeftLost), right \(r.myRightLost), King \(r.myKingLost))"
        if let f = r.firstTowerLost { s += "; first tower lost: \(f)" }
        s += ". \(r.cardsPlayed) cards; \(Int(r.leakSeconds)) s at full elixir."
        if !r.fullView { s += " Joined mid-battle." }
        if r.cut == true { s += " Stopped before the battle ended (result not seen)." }
        return s
    }

    static func append(_ r: MatchResult, to path: String) {
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        guard var d = try? enc.encode(r) else { return }
        d.append(0x0A)
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        if let fh = FileHandle(forWritingAtPath: path) { fh.seekToEndOfFile(); fh.write(d); try? fh.close() }
    }

    static func load(_ path: String) -> [MatchResult] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? JSONDecoder().decode(MatchResult.self, from: Data($0.utf8)) }
    }

    /// Rebuild results for match logs that have none (towers only: old logs have no trophies).
    static func backfill(dir: String) -> Int {
        let path = dir + "/results.jsonl"
        let have = Set(load(path).map(\.log))
        let logs = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".jsonl") && $0 != "results.jsonl" }.sorted()
        struct Line: Codable { let state: GameState; let suggestion: Suggestion }
        var n = 0
        for f in logs {
            let stamp = String(f.dropLast(6))
            guard !have.contains(stamp), let text = try? String(contentsOfFile: dir + "/" + f, encoding: .utf8) else { continue }
            let lines = text.split(separator: "\n").compactMap { try? JSONDecoder().decode(Line.self, from: Data($0.utf8)) }
            let battle = lines.filter { $0.state.battle }
            guard battle.count >= 30 else { continue }      // a few frames: not a real battle
            let tr = ResultTracker(dir: NSTemporaryDirectory()); tr.homeT = -1
            tr.begin(log: stamp, account: nil, device: "backfill", deck: [], t: battle[0].state.t)
            for l in battle {
                tr.frame(l.state)
                let g = l.suggestion
                if g.action == "play", g.reason.contains("[hands: played]"), let c = g.card { tr.played(card: c, rule: g.rule, x: g.x ?? 0) }
            }
            tr.end(t: battle.last!.state.t)
            guard var r = tr.pending else { continue }
            r.device = "backfill (towers only)"; r.note = describe(r)
            append(r, to: path); n += 1
        }
        return n
    }

    /// `cr-eye results`: the record, and what differs between wins and losses.
    static func report(dir: String) -> String {
        let all = load(dir + "/results.jsonl")
        guard !all.isEmpty else { return "No results yet (matches/results.jsonl). Play a match, or run cr-eye results --backfill." }
        var out: [String] = []
        let w = all.filter { $0.result == "win" }, l = all.filter { $0.result == "loss" }, d = all.filter { $0.result == "draw" }
        let decided = w.count + l.count
        out.append("Record: \(w.count) W / \(l.count) L / \(d.count) D (\(all.count - decided - d.count) unknown)" +
                   (decided > 0 ? ", win rate \(w.count * 100 / decided)%" : ""))
        for acct in Set(all.compactMap(\.account)).sorted() {
            let a = all.filter { $0.account == acct }, aw = a.filter { $0.result == "win" }.count, al = a.filter { $0.result == "loss" }.count
            out.append("  \(acct): \(aw) W / \(al) L" + (aw + al > 0 ? " (\(aw * 100 / (aw + al))%)" : "") + (a.last?.trophiesAfter.map { ", now \($0) trophies" } ?? ""))
        }
        func avg(_ g: [MatchResult], _ f: (MatchResult) -> Double) -> String { g.isEmpty ? "-" : String(format: "%.0f", g.map(f).reduce(0, +) / Double(g.count)) }
        out.append("")
        out.append("                         wins    losses")
        for (name, f) in [("tower damage taken", { (r: MatchResult) in Double(r.damageTaken) }), ("tower damage dealt", { Double($0.damageDealt) }),
                          ("seconds at full elixir", { $0.leakSeconds }), ("cards played", { Double($0.cardsPlayed) }),
                          ("opponent trophies", { Double($0.oppTrophies ?? 0) }), ("unread hand frames %", { Double($0.handUnknownPct) })] as [(String, (MatchResult) -> Double)] {
            out.append(name.padding(toLength: 24, withPad: " ", startingAt: 0) + avg(w, f).padding(toLength: 8, withPad: " ", startingAt: 0) + avg(l, f))
        }
        let lostFirst = all.compactMap { $0.firstTowerLost?.split(separator: " ").first.map(String.init) }
        if !lostFirst.isEmpty { out.append("First tower lost: " + Dictionary(grouping: lostFirst, by: { $0 }).map { "\($0.key) \($0.value.count)×" }.sorted().joined(separator: ", ")) }
        func top(_ g: [MatchResult], _ key: KeyPath<MatchResult, [String: Int]>, _ n: Int = 5) -> String {
            var c: [String: Int] = [:]; for r in g { for (k, v) in r[keyPath: key] { c[k, default: 0] += v } }
            return c.sorted { $0.value > $1.value }.prefix(n).map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        }
        out.append("Enemy cards in losses: " + top(l, \.enemyCards)); out.append("Enemy cards in wins:   " + top(w, \.enemyCards))
        out.append("Rules in losses: " + top(l, \.rules)); out.append("Rules in wins:   " + top(w, \.rules))
        out.append(""); out.append("Last 10:")
        for r in all.suffix(10) { out.append("  \(r.log)  " + (r.note.isEmpty ? describe(r) : r.note)) }
        return out.joined(separator: "\n")
    }
}
