import Foundation

// Rule A/B trials (Dec 19 2026: learn which BRAIN rules actually win). data/rule-trials.json holds a list of rules to
// try, each for N matches per arm: arm A plays with the rule on, arm B with it switched off (BRAIN skips it and the next
// rule is tried, the same as the Rules panel's off switch). At each battle start offFor(match:) says which rules to
// switch off for that match and records the arm; arms alternate A / B per match, and once both arms have N finished
// matches the next rule in the list is tried. `cr-eye trials` reads the finished matches (matches/results.jsonl for the
// Mac bots, matches/iphone/<id>/summary.json + plays.txt for the phone) and prints A vs B per rule.
// Foundation only: the phone build (iphone-bot, which takes every file in Sources/CREye) compiles this file too.

struct RuleTrial: Codable, Equatable {
    var rule: String
    var matches: Int                     // finished matches wanted in EACH arm
}

struct TrialMatch: Codable, Equatable {
    var match: String                    // the match id: the Mac log stamp (results.jsonl "log") or the phone's folder name
    var rule: String
    var arm: String                      // "A" = rule on, "B" = rule off
    var device: String? = nil
    var at: String? = nil                // when the arm was picked (local time)
    var alreadyOff: Bool? = nil          // the rule was already off in data/rules.json: arm A was not really "on"
}

struct TrialPlan: Codable {
    var note: String? = nil
    var trials: [RuleTrial] = []
    var state: [TrialMatch] = []         // which arm each match used (filled by offFor, one line per battle)
}

/// How a finished match ended, read from the logs.
struct TrialOutcome {
    var result: String                   // win, loss, draw ("" or unknown = not finished / not read)
    var crowns = 0, against = 0
    var fires: [String: Int] = [:]       // rule -> cards it played this match
    var decided: Bool { ["win", "loss", "draw"].contains(result) }
}

struct TrialArm {
    var matches = 0, wins = 0, losses = 0, draws = 0, crowns = 0, against = 0, fires = 0, pending = 0
    var winRate: Double { matches == 0 ? 0 : Double(wins) / Double(matches) }
}

enum RuleTrials {
    static var defaultPath: String { CardDB.dir + "/data/rule-trials.json" }
    static var defaultMatches: String { CardDB.dir + "/matches" }

    static func load(_ path: String) -> TrialPlan? {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return try? JSONDecoder().decode(TrialPlan.self, from: d)
    }

    static func save(_ p: TrialPlan, to path: String) {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? e.encode(p) else { return }
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? d.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    /// BATTLE START HOOK. The rules to switch off for this match (empty for arm A or when no trial is running). Picks
    /// and records the arm the first time a match id is seen; later calls for the same id return the same answer, so
    /// it is safe to call again after anything that reloads brain.off (Brain.applyRules).
    /// - path: the trial file. On the phone the bundle is read-only: pass a writable path; a missing file there is
    ///   copied from `seedFrom` (the bundled data/rule-trials.json) first.
    /// - matchesDir: where the finished matches are (results.jsonl, iphone/<id>/, or <id>/summary.json).
    /// - markDir: a match folder to write trial.json into (the phone), so the Mac's report sees the phone's arms.
    @discardableResult
    static func offFor(match: String, device: String = "", path: String = defaultPath, matchesDir: String = defaultMatches,
                       seedFrom: String? = nil, markDir: String? = nil, rulesOff: [String] = []) -> Set<String> {
        let fm = FileManager.default
        if !fm.fileExists(atPath: path), let s = seedFrom, s != path, fm.fileExists(atPath: s) {
            try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? fm.copyItem(atPath: s, toPath: path)
        }
        guard var plan = load(path) else { return [] }
        if let had = plan.state.first(where: { $0.match == match }) { return had.arm == "B" ? [had.rule] : [] }
        let out = outcomes(matchesDir: matchesDir)
        guard let (rule, arm) = next(plan, out) else { return [] }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let m = TrialMatch(match: match, rule: rule, arm: arm, device: device.isEmpty ? nil : device, at: f.string(from: Date()),
                           alreadyOff: rulesOff.contains(rule) ? true : nil)
        plan.state.append(m)
        save(plan, to: path)
        if let markDir {
            let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
            try? e.encode(m).write(to: URL(fileURLWithPath: markDir + "/trial.json"), options: .atomic)
        }
        return arm == "B" ? [rule] : []
    }

    /// The rule under trial and the arm for the next match, or nil when every trial has N finished matches per arm.
    static func next(_ plan: TrialPlan, _ out: [String: TrialOutcome]) -> (rule: String, arm: String)? {
        for t in plan.trials {
            let mine = plan.state.filter { $0.rule == t.rule }
            let a = mine.filter { $0.arm == "A" && out[$0.match]?.decided == true }.count
            let b = mine.filter { $0.arm == "B" && out[$0.match]?.decided == true }.count
            if a >= t.matches && b >= t.matches { continue }
            if a >= t.matches { return (t.rule, "B") }
            if b >= t.matches { return (t.rule, "A") }
            if a != b { return (t.rule, a < b ? "A" : "B") }
            return (t.rule, mine.last?.arm == "A" ? "B" : "A")     // even: the other arm from the last one picked
        }
        return nil
    }

    /// Every finished match the logs know, by match id.
    static func outcomes(matchesDir dir: String) -> [String: TrialOutcome] {
        var out: [String: TrialOutcome] = [:]
        for r in ResultTracker.load(dir + "/results.jsonl") {
            out[r.log] = TrialOutcome(result: r.result, crowns: r.crowns, against: r.crownsAgainst, fires: r.rules)
        }
        for base in [dir + "/iphone", dir] {
            for id in (try? FileManager.default.contentsOfDirectory(atPath: base)) ?? [] where out[id] == nil {
                if let o = phoneOutcome(base + "/" + id) { out[id] = o }
            }
        }
        return out
    }

    /// A phone match folder: summary.json (result, crowns "3-1") and plays.txt (each play ends with "[rule]").
    static func phoneOutcome(_ folder: String) -> TrialOutcome? {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: folder + "/summary.json")),
              let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
        var o = TrialOutcome(result: (j["result"] as? String) ?? "")
        if let c = j["crowns"] as? String {
            let p = c.split(separator: "-").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if p.count == 2 { o.crowns = p[0]; o.against = p[1] }
        }
        if let text = try? String(contentsOfFile: folder + "/plays.txt", encoding: .utf8) {
            for l in text.split(separator: "\n") {
                let s = l.trimmingCharacters(in: .whitespaces)
                guard s.hasSuffix("]"), let open = s.lastIndex(of: "[") else { continue }
                let rule = String(s[s.index(after: open)..<s.index(before: s.endIndex)])
                if !rule.isEmpty && !rule.contains(" ") { o.fires[rule, default: 0] += 1 }
            }
        }
        return o
    }

    /// The arms the logs know: the trial file's state, plus trial.json in phone match folders (matches/iphone/<id>/).
    static func assignments(_ plan: TrialPlan, matchesDir dir: String) -> [TrialMatch] {
        var all = plan.state, seen = Set(plan.state.map(\.match))
        for base in [dir + "/iphone", dir] {
            for id in ((try? FileManager.default.contentsOfDirectory(atPath: base)) ?? []).sorted() where !seen.contains(id) {
                guard let d = try? Data(contentsOf: URL(fileURLWithPath: base + "/" + id + "/trial.json")),
                      let m = try? JSONDecoder().decode(TrialMatch.self, from: d) else { continue }
                all.append(m); seen.insert(m.match)
            }
        }
        return all
    }

    static func stats(_ plan: TrialPlan, matchesDir: String) -> [String: (a: TrialArm, b: TrialArm)] {
        let out = outcomes(matchesDir: matchesDir)
        var s: [String: (a: TrialArm, b: TrialArm)] = [:]
        for m in assignments(plan, matchesDir: matchesDir) {
            var arms = s[m.rule] ?? (TrialArm(), TrialArm())
            var arm = m.arm == "B" ? arms.b : arms.a
            if let o = out[m.match], o.decided {
                arm.matches += 1; arm.crowns += o.crowns; arm.against += o.against; arm.fires += o.fires[m.rule] ?? 0
                if o.result == "win" { arm.wins += 1 } else if o.result == "loss" { arm.losses += 1 } else { arm.draws += 1 }
            } else { arm.pending += 1 }
            if m.arm == "B" { arms.b = arm } else { arms.a = arm }
            s[m.rule] = arms
        }
        return s
    }

    /// A simple note on whether A and B really differ: under 10 decided matches in an arm there is too little to say;
    /// above that, a two-proportion z-test on the win rate (|z| >= 1.96 is about 95% sure, >= 1.64 about 90%).
    static func significance(_ a: TrialArm, _ b: TrialArm) -> String {
        if a.matches < 10 || b.matches < 10 { return "needs more matches (\(max(0, 10 - a.matches)) A, \(max(0, 10 - b.matches)) B to go)" }
        let n1 = Double(a.matches), n2 = Double(b.matches), p = Double(a.wins + b.wins) / (n1 + n2)
        let se = (p * (1 - p) * (1 / n1 + 1 / n2)).squareRoot()
        guard se > 0 else { return "no difference (same win rate)" }
        let z = (a.winRate - b.winRate) / se, side = z > 0 ? "rule ON wins more" : "rule OFF wins more"
        if abs(z) >= 1.96 { return "\(side): likely real (z \(String(format: "%.1f", z)), ~95%)" }
        if abs(z) >= 1.64 { return "\(side): a hint (z \(String(format: "%.1f", z)), ~90%); keep testing" }
        return "no clear difference yet (z \(String(format: "%.1f", z)))"
    }

    /// `cr-eye trials`: A vs B for every rule in the plan (and any other rule with recorded arms).
    static func report(path: String = defaultPath, matchesDir: String = defaultMatches) -> String {
        guard let plan = load(path) else { return "No trial plan (\(path)). Seed one with: cr-eye trials --seed" }
        let s = stats(plan, matchesDir: matchesDir)
        var lines = ["Rule trials: A = rule on, B = rule off (BRAIN skips it). Win rate = wins / decided matches (draws count as not won)."]
        if let (r, arm) = next(plan, outcomes(matchesDir: matchesDir)) { lines.append("Now testing: \(r), next match arm \(arm).") }
        else { lines.append("Every trial has its matches: add rules to \(path) to keep testing.") }
        lines.append("")
        func fmt(_ x: TrialArm, _ name: String) -> String {
            let wr = x.matches == 0 ? "  -" : String(format: "%3.0f%%", x.winRate * 100)
            let cr = x.matches == 0 ? "-" : String(format: "%.1f-%.1f", Double(x.crowns) / Double(x.matches), Double(x.against) / Double(x.matches))
            return "  \(name) \(x.wins)W \(x.losses)L \(x.draws)D of \(x.matches) (\(wr)), crowns/match \(cr), fired \(x.fires)" +
                (x.pending > 0 ? ", \(x.pending) not finished/read" : "")
        }
        let order = plan.trials.map(\.rule) + s.keys.filter { k in !plan.trials.contains { $0.rule == k } }.sorted()
        for r in order {
            let want = plan.trials.first { $0.rule == r }?.matches
            let (a, b) = s[r] ?? (TrialArm(), TrialArm())
            lines.append("\(r)" + (want.map { " (\($0) per arm)" } ?? " (not in the plan)"))
            lines.append(fmt(a, "A on: "))
            lines.append(fmt(b, "B off:"))
            var note = "  -> " + significance(a, b)
            if b.fires > 0 { note += ". WARNING: it fired \(b.fires)x in arm B (was the trial's off-set applied?)" }
            if plan.state.contains(where: { $0.rule == r && $0.alreadyOff == true }) { note += ". Note: it was off in rules.json for some A matches" }
            lines.append(note)
        }
        return lines.joined(separator: "\n")
    }

    /// How often each rule played a card in the logs (results.jsonl + the phone's plays.txt), most first.
    static func fireCounts(matchesDir: String = defaultMatches) -> [(rule: String, n: Int)] {
        var c: [String: Int] = [:]
        for (_, o) in outcomes(matchesDir: matchesDir) { for (r, n) in o.fires { c[r, default: 0] += n } }
        return c.map { ($0.key, $0.value) }.sorted { $0.n != $1.n ? $0.n > $1.n : $0.rule < $1.rule }
    }

    /// A fresh plan with the `top` rules that fire most, N matches per arm. Never overwrites a plan that has state.
    @discardableResult
    static func seed(path: String = defaultPath, matchesDir: String = defaultMatches, top: Int = 5, n: Int = 10) -> String {
        if let p = load(path), !p.state.isEmpty { return "\(path) already has \(p.state.count) recorded matches: left as it is." }
        let picks = fireCounts(matchesDir: matchesDir).prefix(top)
        var plan = TrialPlan()
        plan.note = "Rule A/B trials. A = rule on, B = rule off. Seeded \(DateFormatter.localizedString(from: Date(), dateStyle: .short, timeStyle: .none)) " +
            "with the \(top) rules that played the most cards: " + picks.map { "\($0.rule) \($0.n)" }.joined(separator: ", ") + "."
        plan.trials = picks.map { RuleTrial(rule: $0.rule, matches: n) }
        save(plan, to: path)
        return "Seeded \(path): " + plan.trials.map(\.rule).joined(separator: ", ") + " (\(n) matches per arm)."
    }

    /// A self-check in a temporary folder (alternation, idempotence, moving on, phone outcomes). Empty = all good.
    static func check() -> [String] {
        var bad: [String] = []
        let dir = NSTemporaryDirectory() + "rule-trials-check-\(UUID().uuidString)", mdir = dir + "/matches", path = dir + "/rule-trials.json"
        try? FileManager.default.createDirectory(atPath: mdir + "/iphone", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        save(TrialPlan(trials: [RuleTrial(rule: "r1", matches: 2), RuleTrial(rule: "r2", matches: 1)]), to: path)
        func finish(_ id: String, _ result: String) {
            var r = MatchResult(log: id); r.result = result; r.crowns = result == "win" ? 1 : 0; r.rules = ["r1": 2]
            ResultTracker.append(r, to: mdir + "/results.jsonl")
        }
        var arms: [String] = []
        for i in 1...4 { let off = offFor(match: "m\(i)", path: path, matchesDir: mdir); arms.append(off.contains("r1") ? "B" : "A"); finish("m\(i)", i % 2 == 0 ? "win" : "loss") }
        if arms != ["A", "B", "A", "B"] { bad.append("alternation: \(arms)") }
        if offFor(match: "m2", path: path, matchesDir: mdir) != ["r1"] { bad.append("same match id must give the same arm") }
        // a cut match (no result) is not counted: the next match takes the arm still short
        let o5 = offFor(match: "m5", path: path, matchesDir: mdir)
        if !o5.isEmpty && o5 != ["r2"] { bad.append("after r1 is full the next rule must be r2, got \(o5)") }
        if (load(path)?.state.last?.rule) != "r2" { bad.append("did not move on to r2") }
        // phone folder outcome
        let pf = mdir + "/iphone/p1"
        try? FileManager.default.createDirectory(atPath: pf, withIntermediateDirectories: true)
        try? #"{"result":"win","crowns":"3-1"}"#.write(toFile: pf + "/summary.json", atomically: true, encoding: .utf8)
        try? "4.9s timer | Archers slot 0 -> (1,2) [AT 1 2, 0 ms] [no-cap-cycle]\n6.2s x [counter-push]\n".write(toFile: pf + "/plays.txt", atomically: true, encoding: .utf8)
        let po = phoneOutcome(pf)
        if po?.result != "win" || po?.crowns != 3 || po?.against != 1 || po?.fires["counter-push"] != 1 || po?.fires["no-cap-cycle"] != 1 {
            bad.append("phone outcome read wrong: \(String(describing: po))")
        }
        let s = stats(load(path)!, matchesDir: mdir)["r1"]
        if s?.a.matches != 2 || s?.b.matches != 2 || s?.b.wins != 2 || s?.a.fires != 4 { bad.append("stats wrong: \(String(describing: s))") }
        return bad
    }
}
