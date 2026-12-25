import Foundation

// >>> auto-deck (whole file; Dec 20 2026)
/// Auto deck: the bot keeps its own deck and cards improving between matches (Isidro, Dec 20 2026: "always automatically
/// let our bot suggest new decks, or change something on a deck, allow it to upgrade cards if avaikable. etc"; accounts
/// bot (Duo), account-a and "account-c too"; "the clash pilot app. clash pilot app is our app. our product.").
/// Shared by the Mac engine (main.swift's play loop + AutoDeckMac below) and Clash Pilot's broadcast extension.
///
/// The rules, all in `decide…` below so they are tested offline (`cr-eye autodeck --selftest`):
///   - every 10 matches (and whenever upgrades changed the cards) the cards are read again and the planner runs;
///   - the deck in use is switched only when the new one scores clearly better (gain >= the tie margin: a smaller gap
///     is a tie and nothing changes), never while the last switch is still being judged, never twice in 10 matches,
///     never to a deck that was tried and switched back;
///   - the old deck is kept; after 15 decided matches the new deck's win rate is compared with the old deck's, and a
///     drop of 20+ points switches back and marks the new deck as tried;
///   - every switch, revert, plan and upgrade is a line in history-<account>.jsonl (data/decks on the Mac).
/// Never touches data/decks/ultimate/ultimate.json. Never buys anything: decks change through the copy link (Mac) or the
/// game's own deck-edit taps (phone); upgrades are gold only (Chores).
enum AutoDeck {
    static var everyMatches = 10
    static var minSwitchGap = 10
    static var judgeMatches = 15
    static var revertMargin = 0.20
    static var minBaseline = 8          // the old deck's win rate counts from 8 decided matches; fewer = 50%
    static let tieMac = 1.0             // tools/deck-score.py totals (~30-36): the builder calls 0.5 a tie; "clearly" = 2x
    static let tiePhone = 1.5           // AutoDeck.score below (2 per deck check, 0.5 per level under the top)

    /// Where the state and history live: data/decks on the Mac; the phone sets its own writable folder.
    static var dirOverride: String? = nil
    static var dir: String { dirOverride ?? CardDB.dir + "/data/decks" }
    static func statePath(_ a: String) -> String { dir + "/autodeck-\(a).json" }
    static func historyPath(_ a: String) -> String { dir + "/history-\(a).jsonl" }
    /// Clash Hands' per-account off switch (data/autodeck-off.json, a list of account names): off = no deck switches
    /// and no gold upgrades on that account (free Pass Royale rewards still claimed).
    static var offPath: String { CardDB.dir + "/data/autodeck-off.json" }
    static func isOff(_ a: String) -> Bool {
        let off = (try? Data(contentsOf: URL(fileURLWithPath: offPath))).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        return off.contains(a)
    }

    static func key(_ d: [String]) -> String { d.map(CardDB.norm).sorted().joined(separator: ",") }

    struct Outcome: Codable, Equatable { var deck: String; var result: String }
    struct State: Codable, Equatable {
        var account: String
        var matches = 0                  // matches noted for this account since auto deck began
        var lastPlanAt: Int? = nil       // `matches` at the last plan
        var lastSwitchAt: Int? = nil     // `matches` at the last switch or revert
        var collectionChanged = false    // upgrades since the last plan
        var current: [String]? = nil     // the deck in use
        var previous: [String]? = nil    // the deck before the last switch (kept for a revert)
        var previousRate: Double? = nil  // its win rate when it was left (nil = too few matches: 50% is used)
        var judging: [String]? = nil     // the deck switched to, until its 15 matches are judged
        var tried: [String] = []         // keys of decks switched to and reverted: never auto-picked again
        var pending: [String]? = nil     // a revert or switch decided but not done yet (done on the next home screen)
        var pendingWhy: String? = nil
        var pendingKind: String? = nil   // "switch" (an approved switch queued by hand: `cr-eye autodeck --queue`) or "revert" (nil)
        var outcomes: [Outcome] = []     // newest last, at most 200
        var owned: [String: Int]? = nil  // the phone keeps its cards here (the Mac: data/collections)
        var grow: [String]? = nil        // the phone's grow-into deck (the Mac: suggested-<account>.json)
        init(account: String) { self.account = account }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            account = try c.decode(String.self, forKey: .account)
            matches = (try? c.decode(Int.self, forKey: .matches)) ?? 0
            lastPlanAt = try? c.decode(Int.self, forKey: .lastPlanAt)
            lastSwitchAt = try? c.decode(Int.self, forKey: .lastSwitchAt)
            collectionChanged = (try? c.decode(Bool.self, forKey: .collectionChanged)) ?? false
            current = try? c.decode([String].self, forKey: .current)
            previous = try? c.decode([String].self, forKey: .previous)
            previousRate = try? c.decode(Double.self, forKey: .previousRate)
            judging = try? c.decode([String].self, forKey: .judging)
            tried = (try? c.decode([String].self, forKey: .tried)) ?? []
            pending = try? c.decode([String].self, forKey: .pending)
            pendingWhy = try? c.decode(String.self, forKey: .pendingWhy)
            pendingKind = try? c.decode(String.self, forKey: .pendingKind)
            outcomes = (try? c.decode([Outcome].self, forKey: .outcomes)) ?? []
            owned = try? c.decode([String: Int].self, forKey: .owned)
            grow = try? c.decode([String].self, forKey: .grow)
        }
    }

    static func load(_ a: String) -> State {
        (try? Data(contentsOf: URL(fileURLWithPath: statePath(a)))).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State(account: a)
    }
    static func save(_ s: State) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .prettyPrinted]
        try? e.encode(s).write(to: URL(fileURLWithPath: statePath(s.account)), options: .atomic)
    }

    /// One history line (kind: switch, revert, kept, plan, upgrade, scan, failed) with its reasons.
    static func log(_ a: String, _ kind: String, _ fields: [String: Any]) {
        var row = fields; row["kind"] = kind; row["account"] = a; row["at"] = ISO8601DateFormatter().string(from: Date())
        guard let d = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), var line = String(data: d, encoding: .utf8) else { return }
        line += "\n"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if let h = FileHandle(forWritingAtPath: historyPath(a)) { h.seekToEndOfFile(); h.write(Data(line.utf8)); h.closeFile() }
        else { try? line.write(toFile: historyPath(a), atomically: true, encoding: .utf8) }
    }
    /// The newest `n` history lines, oldest first.
    static func history(_ a: String, last n: Int = 50) -> [[String: Any]] {
        guard let s = try? String(contentsOfFile: historyPath(a), encoding: .utf8) else { return [] }
        return s.split(separator: "\n").suffix(n).compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    }
    /// A history line in plain words (Clash Pilot's "What changed", the Mac log).
    static func words(_ r: [String: Any]) -> String {
        let to = (r["to"] as? [String])?.joined(separator: ", ") ?? ""
        switch r["kind"] as? String ?? "" {
        case "switch": return "Deck switched: in \((r["in"] as? [String])?.joined(separator: ", ") ?? to); out \((r["out"] as? [String])?.joined(separator: ", ") ?? "") (\((r["why"] as? [String])?.first ?? ""))"
        case "revert": return "Switched back to the old deck: \(r["why"] as? String ?? "")"
        case "kept": return "New deck kept: \(r["why"] as? String ?? "")"
        case "upgrade": return "Upgraded \(r["card"] as? String ?? "?")\((r["to"] as? Int).map { " to level \($0)" } ?? "") for \(r["gold"] as? Int ?? 0) gold"
        case "plan": return "Checked the deck: \(r["why"] as? String ?? "")"
        case "scan": return "Read \(r["cards"] as? Int ?? 0) cards"
        case "queued": return "Deck switch queued: \(to) (\(r["why"] as? String ?? ""))"
        default: return "\(r["kind"] as? String ?? ""): \(r["why"] as? String ?? "")"
        }
    }

    // MARK: matches

    /// A match ended. Counts it, keeps its result for the deck it was played with (the deck in use when the read hand
    /// shares 6+ of its cards), and returns the revert review's decision when the switched-to deck has its 15 matches.
    @discardableResult static func noteResult(_ s: inout State, deck: [String]?, result: String) -> Decision? {
        s.matches += 1
        var k = deck.map(key) ?? ""
        if let cur = s.current {
            let a = Set(cur.map(CardDB.norm)), b = Set((deck ?? []).map(CardDB.norm))
            if deck == nil || deck!.count < 8 || a.intersection(b).count >= 6 { k = key(cur) }
            else if let d = deck, d.count == 8, a.intersection(b).count <= 4 {
                // 4+ cards changed that auto deck didn't change: the deck was changed by hand. It is the deck in use now;
                // a judgement in progress ends (its deck is gone) and the old deck is no longer the one to go back to.
                s.current = d; s.judging = nil; s.previous = nil; s.previousRate = nil
                if s.pendingKind != "switch" { s.pending = nil; s.pendingWhy = nil }   // a queued approved switch stays
            }
        } else if let d = deck, d.count == 8 { s.current = d; k = key(d) }
        let r = ["win", "loss", "draw"].contains(result) ? result : ""
        s.outcomes.append(Outcome(deck: k, result: r))
        if s.outcomes.count > 200 { s.outcomes.removeFirst(s.outcomes.count - 200) }
        return review(s)
    }

    /// Win rate of a deck over its newest `last` decided matches (a draw is half a win), and how many there were.
    static func rate(_ s: State, deck: [String], last: Int = 30, since: Int? = nil) -> (rate: Double, n: Int) {
        let k = key(deck)
        var rows = s.outcomes
        if let since { rows = Array(rows.suffix(max(0, s.matches - since))) }
        let d = rows.filter { $0.deck == k && !$0.result.isEmpty }.suffix(last)
        guard !d.isEmpty else { return (0.5, 0) }
        let w = d.map { $0.result == "win" ? 1.0 : $0.result == "draw" ? 0.5 : 0 }.reduce(0, +)
        return (w / Double(d.count), d.count)
    }

    // MARK: decisions

    enum Decision: Equatable { case keep(String), switchTo([String], [String]), revert([String], String) }

    /// Why a plan is due now, or nil: "every N matches" (read the cards again) or "the cards changed" (upgrades: plan
    /// from the saved cards).
    static func planDue(_ s: State) -> String? {
        guard let last = s.lastPlanAt else { return "first plan" }
        if s.matches - last >= everyMatches { return "every \(everyMatches) matches" }
        if s.collectionChanged { return "the cards changed (upgrades)" }
        return nil
    }

    /// Switch to the planner's deck? `candScore` and `currentScore` come from the same scorer; `tie` is its margin.
    static func decideSwitch(_ s: State, candidate: [String], candScore: Double, currentScore: Double?, tie: Double) -> Decision {
        guard candidate.count == 8 else { return .keep("the planner gave no 8-card deck") }
        guard let cur = s.current, cur.count == 8 else { return .keep("the deck in use is not known yet (it is read from the hand at the next battle)") }
        if key(candidate) == key(cur) { return .keep("the deck in use is already the best") }
        if let j = s.judging { return .keep("the last switch is still being judged (\(rate(s, deck: j, since: s.lastSwitchAt).n) of \(judgeMatches) matches)") }
        if let l = s.lastSwitchAt, s.matches - l < minSwitchGap { return .keep("at most 1 switch per \(minSwitchGap) matches (the last was \(s.matches - l) ago)") }
        if s.tried.contains(key(candidate)) { return .keep("that deck was tried and switched back") }
        guard let cs = currentScore else { return .keep("the deck in use has no score (a card not on file)") }
        let gain = candScore - cs
        if gain < tie { return .keep(String(format: "a tie: %+.2f is under the %.1f margin (new %.2f, in use %.2f)", gain, tie, candScore, cs)) }
        let inn = candidate.filter { c in !cur.contains { CardDB.norm($0) == CardDB.norm(c) } }
        let out = cur.filter { c in !candidate.contains { CardDB.norm($0) == CardDB.norm(c) } }
        return .switchTo(candidate, [String(format: "scores %+.2f better (%.2f vs %.2f, tie margin %.1f)", gain, candScore, cs, tie),
                                     "in: " + inn.joined(separator: ", "), "out: " + out.joined(separator: ", ")])
    }

    /// The judged deck's review: nil until it has 15 decided matches; then revert (20+ points worse than the old deck)
    /// or keep.
    static func review(_ s: State) -> Decision? {
        guard let j = s.judging, let since = s.lastSwitchAt, let prev = s.previous else { return nil }
        let k = key(j)
        let after = Array(s.outcomes.suffix(max(0, s.matches - since))).filter { $0.deck == k && !$0.result.isEmpty }
        guard after.count >= judgeMatches else { return nil }
        let first = after.prefix(judgeMatches)
        let newRate = first.map { $0.result == "win" ? 1.0 : $0.result == "draw" ? 0.5 : 0 }.reduce(0, +) / Double(judgeMatches)
        let base = s.previousRate ?? 0.5
        let txt = String(format: "the new deck won %.0f%% of its %d matches, the old one %.0f%%%@", newRate * 100, judgeMatches, base * 100, s.previousRate == nil ? " (too few old matches: 50% used)" : "")
        if newRate <= base - revertMargin + 1e-9 { return .revert(prev, txt + String(format: ": %.0f+ points worse", revertMargin * 100)) }
        return .keep(txt)
    }

    /// The switch was made in the game: the old deck and its win rate are kept, the new one is judged from now.
    static func applySwitch(_ s: inout State, to deck: [String]) {
        if let cur = s.current {
            let r = rate(s, deck: cur)
            s.previous = cur; s.previousRate = r.n >= minBaseline ? r.rate : nil
        }
        s.current = deck; s.judging = deck; s.lastSwitchAt = s.matches; s.pending = nil; s.pendingWhy = nil; s.pendingKind = nil
    }
    /// The revert was made in the game: the judged deck is marked as tried.
    static func applyRevert(_ s: inout State) {
        if let j = s.judging ?? s.current, !s.tried.contains(key(j)) { s.tried.append(key(j)) }
        s.current = s.previous ?? s.current; s.previous = nil; s.previousRate = nil; s.judging = nil
        s.lastSwitchAt = s.matches; s.pending = nil; s.pendingWhy = nil; s.pendingKind = nil
    }

    /// A gold upgrade was made (Chores.upgrade): the card's new level goes into the saved cards (the Mac's
    /// data/collections file, or the phone's state), the next home screen plans again from them, and a history line.
    enum Store { case mac, phone }
    static func noteUpgrade(_ a: String, _ u: Chores.Upgraded, saveTo: Store) {
        var s = load(a); s.collectionChanged = true
        if let l = u.level {
            switch saveTo {
            case .mac: PerfectDeck.saveOwned([u.card: l], account: a)
            case .phone:
                var o = s.owned ?? [:]
                o[o.keys.first { CardDB.norm($0) == CardDB.norm(u.card) } ?? u.card] = l; s.owned = o
            }
        }
        save(s)
        log(a, "upgrade", ["card": u.card, "to": u.level as Any, "gold": u.cost, "goldBefore": u.goldBefore, "goldAfter": u.goldAfter as Any, "tier": u.tier])
    }

    // MARK: the phone's deck score (the Mac uses tools/deck-score.py's)

    /// 2 points per deck check the builder uses (win condition, building, small spell, big spell, 2+ air troops, tank
    /// killer, average 3.3-3.8), minus 0.5 per level a card sits under the account's best level (a card not owned: 0).
    static func score(_ deck: [String], _ owned: [String: Int]) -> Double {
        let top = owned.values.max() ?? 1
        let lvl = { (c: String) in owned.first { CardDB.norm($0.key) == CardDB.norm(c) }?.value ?? 0 }
        let avg = Double(deck.map(CardDB.elixir).reduce(0, +)) / Double(max(1, deck.count))
        let checks = [!CardDB.winConditions(deck).isEmpty, deck.contains { CardDB.get($0)?.type == "Building" },
                      !CardDB.smallSpells(deck).isEmpty, deck.contains { CardDB.isSpell($0) && CardDB.elixir($0) >= 4 },
                      CardDB.airHitters(deck).filter(CardDB.isTroop).count >= 2, !CardDB.tankKillers(deck).isEmpty,
                      avg >= 3.3 && avg <= 3.8]
        let under = deck.map { Double(max(0, top - lvl($0))) }.reduce(0, +)
        return Double(checks.filter { $0 }.count) * 2 - 0.5 * under
    }

    // MARK: selftest

    /// `cr-eye autodeck --selftest`: the decisions (switch, tie, rate limit, judging, tried, revert, keep), the state
    /// file and the history, in a scratch folder. Prints PASS/FAIL lines; returns the failures.
    static func selfTest() -> Int {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { if !ok { fails += 1 }; print((ok ? "PASS " : "FAIL ") + what) }
        let A = ["Giant", "Mini P.E.K.K.A", "Musketeer", "Arrows", "Spear Goblins", "Goblin Cage", "Archers", "Minions"]
        let B = ["Giant", "Mini P.E.K.K.A", "Musketeer", "Arrows", "Spear Goblins", "Goblin Cage", "Knight", "Minions"]
        let C = ["Giant", "Mini P.E.K.K.A", "Musketeer", "Arrows", "Bomber", "Goblin Cage", "Knight", "Minions"]
        var s = State(account: "t"); s.current = A; s.matches = 30
        // switch
        if case .switchTo(let d, let why) = decideSwitch(s, candidate: B, candScore: 34.0, currentScore: 32.5, tie: tieMac) {
            check(d == B && why.first?.contains("+1.50") == true && why.contains("in: Knight") && why.contains("out: Archers"), "switch: +1.5 over a 1.0 margin switches (\(why.joined(separator: "; ")))")
        } else { check(false, "switch: +1.5 over a 1.0 margin switches") }
        // tie
        if case .keep(let why) = decideSwitch(s, candidate: B, candScore: 33.1, currentScore: 32.5, tie: tieMac) { check(why.hasPrefix("a tie"), "tie: +0.6 under the 1.0 margin keeps the deck (\(why))") }
        else { check(false, "tie: +0.6 under the 1.0 margin keeps the deck") }
        if case .switchTo = decideSwitch(s, candidate: B, candScore: 33.5, currentScore: 32.5, tie: tieMac) { check(true, "tie: exactly the margin switches") } else { check(false, "tie: exactly the margin switches") }
        check(decideSwitch(s, candidate: A.reversed(), candScore: 40, currentScore: 32.5, tie: tieMac) == .keep("the deck in use is already the best"), "same 8 cards in another order: no switch")
        var u = s; u.current = nil
        if case .keep = decideSwitch(u, candidate: B, candScore: 40, currentScore: nil, tie: tieMac) { check(true, "deck in use unknown: no switch") } else { check(false, "deck in use unknown: no switch") }
        // apply the switch, then the rate limit and the judging block
        for i in 0..<20 { noteResult(&s, deck: A, result: i < 12 ? "win" : "loss") }      // A: 12 of 20 = 60%
        check(rate(s, deck: A).n == 20 && abs(rate(s, deck: A).rate - 0.6) < 1e-9, "the deck in use's results counted (12 of 20)")
        applySwitch(&s, to: B)
        check(s.previous == A && abs((s.previousRate ?? 0) - 0.6) < 1e-9 && s.judging == B && s.lastSwitchAt == s.matches, "switch kept the old deck and its 60%")
        for _ in 0..<5 { noteResult(&s, deck: B, result: "win") }
        if case .keep(let why) = decideSwitch(s, candidate: C, candScore: 50, currentScore: 30, tie: tieMac) { check(why.contains("being judged"), "rate limit: no second switch while the last is judged (\(why))") }
        else { check(false, "rate limit: no second switch while the last is judged") }
        var r = s; r.judging = nil
        if case .keep(let why) = decideSwitch(r, candidate: C, candScore: 50, currentScore: 30, tie: tieMac) { check(why.hasPrefix("at most 1 switch per 10"), "rate limit: 5 matches after a switch keeps the deck (\(why))") }
        else { check(false, "rate limit: 5 matches after a switch keeps the deck") }
        r.matches = r.lastSwitchAt! + 10
        if case .switchTo = decideSwitch(r, candidate: C, candScore: 50, currentScore: 30, tie: tieMac) { check(true, "rate limit: 10 matches after a switch may switch again") } else { check(false, "rate limit: 10 matches after a switch may switch again") }
        // review: not before 15 decided matches; undecided ones don't count
        noteResult(&s, deck: B, result: "unknown")
        check(review(s) == nil, "review waits for 15 decided matches (5 so far, 1 unknown)")
        // revert: 5 wins then 10 losses = 33% vs 60%
        var w = s
        var last: Decision? = nil
        for _ in 0..<10 { last = noteResult(&w, deck: B, result: "loss") }
        if case .revert(let d, let why) = last { check(d == A, "revert: 33% vs the old 60% switches back (\(why))") } else { check(false, "revert: 33% vs the old 60% switches back (got \(String(describing: last)))") }
        applyRevert(&w)
        check(w.current == A && w.judging == nil && w.tried == [key(B)], "revert: old deck back, the new one marked as tried")
        w.matches += 10
        if case .keep(let why) = decideSwitch(w, candidate: B, candScore: 50, currentScore: 30, tie: tieMac) { check(why.contains("tried"), "a tried deck is not picked again (\(why))") } else { check(false, "a tried deck is not picked again") }
        // keep: 8 wins of 15 = 53% vs 60% (under 20 points worse)
        var k = s
        for i in 0..<10 { last = noteResult(&k, deck: B, result: i < 3 ? "win" : "loss") }
        if case .keep(let why) = last { check(why.contains("53%"), "keep: 53% vs 60% is not a clear drop (\(why))") } else { check(false, "keep: 53% vs 60% is not a clear drop") }
        // a misread hand still counts for the deck in use (6+ cards shared)
        var m = State(account: "t"); m.current = A
        noteResult(&m, deck: Array(A.prefix(7)) + ["Bomber"], result: "win")
        check(m.outcomes.last?.deck == key(A), "a hand read with 7 of the 8 cards counts for the deck in use")
        // plan due
        var p = State(account: "t"); check(planDue(p) == "first plan", "plan due: first time")
        p.lastPlanAt = 0; p.matches = 9; check(planDue(p) == nil, "plan due: not after 9 matches")
        p.matches = 10; check(planDue(p) == "every 10 matches", "plan due: every 10 matches")
        p.matches = 3; p.collectionChanged = true; check(planDue(p) == "the cards changed (upgrades)", "plan due: after upgrades")
        // phone score: a level gap costs, a missing win condition costs
        let owned = Dictionary(uniqueKeysWithValues: (A + ["Knight", "Bomber"]).map { ($0, 5) })
        var low = owned; low["Archers"] = 2
        check(score(A, owned) > score(A, low), "phone score: a card 3 levels under costs")
        check(score(A, owned) > score(["Knight", "Bomber", "Musketeer", "Arrows", "Spear Goblins", "Goblin Cage", "Archers", "Minions"], owned), "phone score: no win condition scores lower")
        // files, in a scratch folder
        let keep = dirOverride, tmp = NSTemporaryDirectory() + "autodeck-selftest-\(getpid())"
        dirOverride = tmp
        save(w); check(load("t") == w, "state file: saved and read back the same")
        log("t", "switch", ["to": B, "in": ["Knight"], "out": ["Archers"], "why": ["scores +1.50 better"]])
        log("t", "upgrade", ["card": "Knight", "to": 4, "gold": 50])
        let h = history("t")
        check(h.count == 2 && words(h[1]) == "Upgraded Knight to level 4 for 50 gold" && words(h[0]).hasPrefix("Deck switched: in Knight; out Archers"), "history: 2 lines in plain words")
        // a deck changed by hand (5+ cards) becomes the deck in use and ends a judgement
        var hand = State(account: "t"); hand.current = A; hand.judging = A; hand.previous = B; hand.lastSwitchAt = 0
        noteResult(&hand, deck: C.map { $0 == "Giant" ? "Hog Rider" : $0 == "Musketeer" ? "Valkyrie" : $0 == "Arrows" ? "Zap" : $0 }, result: "win")
        check(hand.current?.contains("Hog Rider") == true && hand.judging == nil && hand.previous == nil, "a deck changed by hand becomes the deck in use")
        // an approved switch queued by hand survives a hand-changed deck and is cleared once it is made
        var qd = State(account: "t"); qd.current = A; qd.pending = C; qd.pendingKind = "switch"
        noteResult(&qd, deck: ["Hog Rider", "Valkyrie", "Zap", "Bomber", "Knight", "Minions", "Goblin Cage", "Mini P.E.K.K.A"], result: "win")
        check(qd.pending == C, "a queued switch stays when the deck was changed by hand")
        applySwitch(&qd, to: C)
        check(qd.pending == nil && qd.pendingKind == nil && qd.current == C && qd.judging == C, "a queued switch, once made, is judged like any other")
        dirOverride = keep; try? FileManager.default.removeItem(atPath: tmp)
        return fails
    }
}

#if os(macOS)
/// The Mac engine's side (main.swift's play loop, between matches on the home screen, an account in data/account.json
/// "allowed" + "autoDeck" and not switched off in Clash Hands): read the cards, plan with tools/deck-builder.py (its
/// deck-score totals: duels and spell kills at the real levels against the opponent mix), switch through the copy link
/// (DeckPaste) when the gain is clear, write data/decks/<account>.json, and switch back after a clear drop.
enum AutoDeckMac {
    static func on(_ a: String) -> Bool {
        let acc = Account.current
        return acc.allowed.contains(a) && acc.autoDeck.contains(a) && !AutoDeck.isOff(a)
    }
    /// Why auto deck wants the home screen now, or nil.
    static func due(_ a: String) -> String? {
        guard on(a) else { return nil }
        let s = AutoDeck.load(a)
        if s.pending != nil { return s.pendingWhy ?? "a deck change is waiting" }
        return AutoDeck.planDue(s)
    }
    static func writeDeck(_ a: String, _ d: [String]) {
        try? FileManager.default.createDirectory(atPath: CardDB.dir + "/data/decks", withIntermediateDirectories: true)
        try? JSONEncoder().encode(d).write(to: URL(fileURLWithPath: CardDB.dir + "/data/decks/\(a).json"))
    }
    static func suggested(_ a: String) -> [String: Any]? {
        (try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/decks/suggested-\(a).json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// One auto-deck turn from the home screen; ends on the home screen. Returns the new deck in use when it changed.
    static func run(_ link: PhoneLink, account a: String, dry: Bool = false, log: (String) -> Void) -> [String]? {
        var s = AutoDeck.load(a)
        if s.current == nil { s.current = Account.deck(a) }
        func say(_ t: String) { log("AUTO DECK: " + t) }
        func hist(_ k: String, _ f: [String: Any]) { if !dry { AutoDeck.log(a, k, f) } }      // a dry run writes no state or history
        func backHome() { if !dry, let p = PerfectDeck.tabSpot(link, \.battleTab) { link.press(Double(p.x), Double(p.y)); Thread.sleep(forTimeInterval: 2.5) } }
        // 1. a switch back decided after the last match, or an approved switch queued with `cr-eye autodeck --queue`.
        // The game's deck and data/decks/<account>.json change together: the file only after the paste went through.
        if let p = s.pending {
            let why = s.pendingWhy ?? "switching back", kind = s.pendingKind ?? "revert"
            say(why + ". Pasting " + p.joined(separator: ", "))
            let from = s.current ?? []
            if !dry && DeckPaste.paste(p, link: link, log: say) {
                backHome()
                if kind == "switch" { AutoDeck.applySwitch(&s, to: p) } else { AutoDeck.applyRevert(&s); s.current = p }
                AutoDeck.save(s); writeDeck(a, p)
                AutoDeck.log(a, kind, ["from": from, "to": p, "why": kind == "switch" ? [why] as Any : why as Any,
                                       "in": p.filter { c in !from.contains { CardDB.norm($0) == CardDB.norm(c) } },
                                       "out": from.filter { c in !p.contains { CardDB.norm($0) == CardDB.norm(c) } }])
                return p
            }
            say("the old deck was not pasted: tried again after the next match")
            hist("failed", ["why": "switch back not pasted", "to": p]); backHome()
            return nil
        }
        let why = AutoDeck.planDue(s) ?? "asked"
        // 2. read the cards again (every 10 matches, or too few on file); after upgrades the saved cards already moved
        var owned = PerfectDeck.loadOwned(a)
        if !dry, why != "the cards changed (upgrades)" || owned.count < 8 {
            say("\(why): reading \(a)'s cards")
            if let r = PerfectDeck.scan(link, say: say), r.account == a, !r.read.isEmpty {
                owned = PerfectDeck.saveOwned(r.read, account: a)
                hist("scan", ["cards": r.read.count, "pages": r.pages, "stopped": r.stopped as Any])
            } else { say("the cards were not read: planning from the saved ones") }
        }
        // a failed turn waits for the next 10 matches too (no retry on every home screen)
        s.lastPlanAt = s.matches; s.collectionChanged = false; if !dry { AutoDeck.save(s) }
        guard owned.count >= 8 else {
            say("only \(owned.count) cards on file: no plan"); hist("plan", ["why": "only \(owned.count) cards on file"]); return nil }
        // 3. the plan and both scores from the same scorer
        let plan = PerfectDeck.plan(account: a, owned: owned, current: s.current, say: say)
        PerfectDeck.savePlan(plan)
        let cand = plan.now.map(\.name)
        var candScore: Double, curScore: Double?, tie = AutoDeck.tieMac, scorer = "tools/deck-score.py"
        if plan.source == "tools/deck-builder.py", let j = suggested(a), let c = (j["best_now"] as? [String: Any])?["score"] as? Double {
            candScore = c
            let cj = j["current"] as? [String: Any]
            curScore = (cj?["deck"] as? [String]).flatMap { d in s.current.map { AutoDeck.key($0) == AutoDeck.key(d) } == true ? cj?["score"] as? Double : nil }
        } else {
            tie = AutoDeck.tiePhone; scorer = "AutoDeck.score (Swift)"
            candScore = AutoDeck.score(cand, owned); curScore = s.current.map { AutoDeck.score($0, owned) }
        }
        let d = AutoDeck.decideSwitch(s, candidate: cand, candScore: candScore, currentScore: curScore, tie: tie)
        switch d {
        case .switchTo(let deck, let reasons):
            say("switching: " + reasons.joined(separator: "; "))
            guard !dry else { say("(dry run: nothing pasted)"); return nil }
            guard DeckPaste.paste(deck, link: link, log: say) else {
                AutoDeck.log(a, "failed", ["why": "the copy link did not paste", "to": deck, "reasons": reasons]); backHome(); return nil }
            backHome()
            let from = s.current ?? []
            AutoDeck.applySwitch(&s, to: deck); AutoDeck.save(s); writeDeck(a, deck)
            AutoDeck.log(a, "switch", ["from": from, "to": deck, "why": reasons, "score": candScore, "was": curScore as Any, "scorer": scorer,
                                       "in": deck.filter { c in !from.contains { CardDB.norm($0) == CardDB.norm(c) } },
                                       "out": from.filter { c in !deck.contains { CardDB.norm($0) == CardDB.norm(c) } }])
            return deck
        case .keep(let w), .revert(_, let w):
            say("no switch: " + w)
            hist("plan", ["why": w, "best": cand, "score": candScore, "current": curScore as Any, "scorer": scorer])
            return nil
        }
    }

    /// A match's result (main.swift's results.onWrite): counted for the deck; a finished judgement is logged, a switch
    /// back waits for the home screen.
    static func noteResult(account: String?, deck: [String], result: String) {
        guard let a = account, on(a) else { return }
        var s = AutoDeck.load(a)
        if s.current == nil { s.current = Account.deck(a) }
        switch AutoDeck.noteResult(&s, deck: deck, result: result) {
        case .revert(let to, let why)? where s.pendingKind != "switch": s.pending = to; s.pendingWhy = "switching back: " + why; s.pendingKind = "revert"
        case .keep(let why)?: AutoDeck.log(a, "kept", ["deck": s.judging ?? [], "why": why]); s.judging = nil
        default: break
        }
        AutoDeck.save(s)
    }
}
#endif
// <<< auto-deck
