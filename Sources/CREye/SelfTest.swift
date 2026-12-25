import Foundation

/// tests/frames/<name>.png + <name>.json holding the true values (read by a person).
/// Only the keys present in the .json are checked. Exit 1 on any miss.
enum SelfTest {
    /// The deck tests/frames was recorded with (account-a, Dec 2026). Auto-deck: never read from data/decks.
    static let framesDeck = ["Giant", "Minions", "Musketeer", "Arrows", "Spear Goblins", "Knight", "Archers", "Mini PEKKA"]
    static func norm(_ v: Any) -> String {
        if let d = try? JSONSerialization.data(withJSONObject: [v], options: [.sortedKeys]) { return String(data: d, encoding: .utf8)! }
        return "\(v)"
    }
    static func run(home: String) -> Bool {
        let dir = home + "/tests/frames"
        let eye = Eye(templateDir: home + "/templates")
        // the test frames are the guest's (account-a) battles: check them against the deck they were played with,
        // pinned here (auto-deck, Dec 20 2026: the live data/decks/account-a.json changes when the bot or Isidro switches
        // the deck, and the selftest must not follow it: the Giant Cage switch made 4 hand checks fail)
        eye.useDeck(SelfTest.framesDeck)
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
        guard !files.isEmpty else { print("FAIL: no test frames in \(dir)"); return false }
        var checks = 0, misses: [String] = [], perKey: [String: (Int, Int)] = [:]
        for jf in files {
            let base = String(jf.dropLast(5))
            guard let data = FileManager.default.contents(atPath: "\(dir)/\(jf)"),
                  let want = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let f = Frame.load("\(dir)/\(base).png") else { misses.append("\(base): unreadable"); continue }
            let s = eye.read(f)
            let got = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(s))) as? [String: Any] ?? [:]
            for (k, w) in want where !k.hasPrefix("_") {
                checks += 1
                let g = got[k]
                let ok = (w is NSNull && g == nil) || (g != nil && norm(g!) == norm(w))
                var pk = perKey[k] ?? (0, 0); pk.1 += 1; if ok { pk.0 += 1 }; perKey[k] = pk
                if !ok { misses.append("\(base).\(k): want \(w), got \(g ?? "null")") }
            }
            // greyed cards (Dec 21 2026): the game draws a card grey exactly when it costs more than the bar holds
            if let hand = want["hand"] as? [String], let g = s.handGrey, let e = s.elixirFrac, s.battle {
                for (i, n) in hand.enumerated() where i < g.count && n != "empty" && n != "?" && abs(Double(CardDB.elixir(n)) - e) >= 0.15 {
                    let w = Double(CardDB.elixir(n)) > e
                    checks += 1; var pk = perKey["handGrey"] ?? (0, 0); pk.1 += 1
                    if g[i] == w { pk.0 += 1 } else { misses.append("\(base).handGrey[\(i)] \(n): want \(w ? "grey" : "colour") at \(e) elixir") }
                    perKey["handGrey"] = pk
                }
            }
        }
        // BRAIN (Dec 19): counter table + arena spots. One named attacker in my left lane (badge at `at`), a hand,
        // 7 elixir -> the card it must (or must not) answer with, and where. Skipped when data/counters.json is missing.
        if !Counters.all.isEmpty {
            typealias Case = (enemy: String?, at: (Int, Int), hand: [String], e: Int, want: String?, rule: String?, spot: (Int, Int)?, never: [String])
            let cases: [Case] = [
                ("Giant", (286, 760), ["Mini P.E.K.K.A", "Musketeer", "Arrows", "Knight"], 7, "Mini P.E.K.K.A", "defend-counter", nil, []),
                ("Hog Rider", (286, 760), ["Musketeer", "Cannon", "Knight", "Fireball"], 7, "Cannon", "defend-counter", (447, 804), []),
                ("Balloon", (286, 760), ["Knight", "Musketeer", "Mini P.E.K.K.A", "Arrows"], 7, "Musketeer", "defend-counter", nil, []),
                ("Minions", (286, 760), ["Knight", "Mini P.E.K.K.A", "Valkyrie", "Giant"], 7, nil, nil, nil, ["Knight", "Mini P.E.K.K.A", "Valkyrie"]),
                ("Musketeer", (286, 760), ["Archers", "Zap", "Giant", "Mega Minion"], 7, nil, nil, nil, ["Archers", "Zap"]),
                // wake my King: a Knight near my King's left corner follows Skeletons there
                ("Knight", (330, 775), ["Skeletons", "Mini P.E.K.K.A", "Arrows", "Giant"], 7, "Skeletons", "defend-king-bait", (429, 932), []),
                // no threat, 10 elixir, no win condition: Goblin Barrel on their left tower's ground centre, not its picture
                (nil, (0, 0), ["Goblin Barrel", "Arrows", "Knight", "Skeletons"], 10, "Goblin Barrel", "barrel-tower", (289, 364), []),
            ]
            var pk = (0, 0)
            func tally(_ ok: Bool, _ miss: String) { checks += 1; pk.1 += 1; if ok { pk.0 += 1 } else { misses.append(miss) } }
            for c in cases {
                var s = GameState(); s.battle = true; s.elixir = c.e; s.hand = c.hand
                if let en = c.enemy {
                    s.enemies = [Blob(x: c.at.0, y: c.at.1, size: 12)]
                    s.enemyKinds = [en]; s.enemyAir = [CardDB.get(en).map { CardDB.flies($0) }]
                }
                let g = Brain().raw(s)
                let ok = (c.want == nil || g.card == c.want) && (c.rule == nil || g.rule == c.rule) && !c.never.contains(g.card ?? "")
                    && (c.spot == nil || (g.x == c.spot!.0 && g.y == c.spot!.1))
                tally(ok, "brain \(c.enemy ?? "no threat") vs \(c.hand): want \(c.want ?? "not \(c.never)") \(c.rule ?? "") \(c.spot.map { "at \($0)" } ?? ""), got \(g.card ?? g.action) (\(g.rule)) at \(g.x ?? -1),\(g.y ?? -1)")
            }
            // unnamed flying pack (detector: air, no name): Arrows, never the Log (ultimate-deck fix 1)
            var fl = GameState(); fl.battle = true; fl.elixir = 7; fl.hand = ["The Log", "Arrows", "Knight", "Mini P.E.K.K.A"]
            fl.enemies = [Blob(x: 286, y: 760, size: 8), Blob(x: 310, y: 770, size: 8), Blob(x: 265, y: 780, size: 8)]
            fl.enemyKinds = [nil, nil, nil]; fl.enemyAir = [true, true, true]
            let fg = Brain().raw(fl)
            tally(fg.card == "Arrows", "brain unnamed flying pack: want Arrows, got \(fg.card ?? fg.action) (\(fg.rule))")
            // their King stays asleep while both their towers stand: a Fireball aimed near it is held
            let k = Brain().play("Fireball", 482, 300, "test", "test", "test")
            tally(k?.action == "wait" && k?.rule == "their-king-safe", "brain Fireball near their King: want wait (their-king-safe), got \(k?.action ?? "nil") \(k?.rule ?? "")")
            // a rule switched off in the Rules panel is skipped and the next rule answers (Giant: defend-counter off)
            let ro = Brain(); ro.off = ["defend-counter"]
            var rs = GameState(); rs.battle = true; rs.elixir = 7; rs.hand = ["Mini P.E.K.K.A", "Knight", "Arrows", "Musketeer"]
            rs.enemies = [Blob(x: 286, y: 760, size: 12)]; rs.enemyKinds = ["Giant"]; rs.enemyAir = [false]
            let rg = ro.raw(rs)
            tally(rg.rule != "defend-counter" && rg.action == "play", "rules off: defend-counter switched off, want another rule's play, got \(rg.card ?? rg.action) (\(rg.rule))")
            perKey["brain"] = pk
            // a level-15 badge's digits are never a tower's HP (account-c, iPad); real HP still reads
            var hk = (0, 0)
            for (txt, want) in [("15", nil), ("14", nil), ("16", nil), ("1592", 1592), ("176", 176), ("4424", 4424)] as [(String, Int?)] {
                checks += 1; hk.1 += 1
                if Eye.hp(txt) == want { hk.0 += 1 } else { misses.append("hp \"\(txt)\": want \(want.map(String.init) ?? "nil"), got \(Eye.hp(txt).map(String.init) ?? "nil")") }
            }
            perKey["hp"] = hk
        }
        for (ok, what) in Value.levelChecks() { checks += 1; if !ok { misses.append(what) } }   // review A5: card levels
        for (ok, what) in FingerAuth.checks() { checks += 1; if !ok { misses.append(what) } }  // review A2: board protocol v4
        for (ok, what) in TroopID.labChecks() { checks += 1; if !ok { misses.append(what) } }  // troop-lab Dec 21: namer rules
        for (ok, what) in Brain.fakeClockChecks() { checks += 1; if !ok { misses.append(what) } }  // troop-lab 1.3a: HUD "clocks"
        for (ok, what) in Brain.fireballChecks() { checks += 1; if !ok { misses.append(what) } }  // troop-lab 1.5: Fireball flight
        // troop-lab 1.8: "Goblins" may be Archers (2.1%), which shoot Minions down: Minions are unsafe, Arrows are not
        if !Counters.all.isEmpty {
            let saved = Lookalikes.table; Lookalikes.table = [CardDB.norm("Goblins"): ["Archers": 0.04], CardDB.norm("Valkyrie"): ["Mini P.E.K.K.A": 0.025]]
            for (ok, what) in [(Lookalikes.unsafe("Minions", against: "Goblins"), "1.8 Minions safe against Goblins that may be Archers"),
                               (!Lookalikes.unsafe("Arrows", against: "Goblins"), "1.8 Arrows unsafe against Goblins"),
                               (Lookalikes.of("Goblins", minP: 0.05).isEmpty, "1.8 look-alike under minP kept")] { checks += 1; if !ok { misses.append(what) } }
            Lookalikes.table = saved
        }
        for (k, v) in perKey.sorted(by: { $0.key < $1.key }) { print(String(format: "  %-11@ %d/%d", k, v.0, v.1)) }
        for m in misses { print("  MISS " + m) }
        print(misses.isEmpty ? "PASS: \(checks) checks on \(files.count) frames" : "FAIL: \(misses.count) of \(checks) checks missed")
        return misses.isEmpty
    }
}
