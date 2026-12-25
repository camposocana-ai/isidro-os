import Foundation

/// The counter table (data/counters.json, merged by tools/merge-counters.py from data/counters/checked-*.json): for
/// each enemy card, the cards that beat it, best first, where each one goes, and the cards to keep away from it.
/// Researched by 5 agents and cross-checked by 5 more (Dec 19 2026; Isidro: "Use more agents to gather info on the
/// troops and use counter tactics etc."). The BRAIN uses it once the troop detector names an attacker.
struct CounterPick: Decodable {
    let card: String
    let spot: String          // path, middle, behind_tower, on_top, king
    let why: String
    let elixir_trade: String  // positive, even, negative
}
struct CounterAvoid: Decodable { let card: String; let why: String }
struct CounterEntry: Decodable { let air: Bool; let counters: [CounterPick]; let avoid: [CounterAvoid]; let notes: String }

enum Counters {
    static let all: [String: CounterEntry] = {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/counters.json")),
              let m = try? JSONDecoder().decode([String: CounterEntry].self, from: d) else { return [:] }
        var t = Dictionary(m.map { (CardDB.norm($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        // learned from losses, every night (tools/learn-counters.py -> data/counters/learned-live.json; Isidro, Dec 20
        // 2026: "Both, #1 and #4 (Recommended)"): those counters go first, their "keep away" cards are added. Delete
        // the file to undo; the checked table above is never changed.
        if let d = try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/counters/learned-live.json")),
           let l = try? JSONDecoder().decode([String: CounterEntry].self, from: d) {
            for (k, e) in l {
                let key = CardDB.norm(k)
                guard let b = t[key] else { t[key] = e; continue }
                let first = Set(e.counters.map { CardDB.norm($0.card) }), known = Set(b.avoid.map { CardDB.norm($0.card) })
                t[key] = CounterEntry(air: b.air, counters: e.counters + b.counters.filter { !first.contains(CardDB.norm($0.card)) },
                                      avoid: b.avoid + e.avoid.filter { !known.contains(CardDB.norm($0.card)) && !first.contains(CardDB.norm($0.card)) },
                                      notes: b.notes)
            }
        }
        return t
    }()
    static func get(_ enemy: String) -> CounterEntry? { all[CardDB.norm(enemy)] }
    /// Cards to keep away from any of these attackers (folded names).
    static func avoid(_ enemies: [String]) -> Set<String> {
        Set(enemies.flatMap { get($0)?.avoid.map { CardDB.norm($0.card) } ?? [] })
    }
}

/// Look-alikes of the installed troop namer (troop-lab 1.8, Dec 21 2026, report 21-counter-table-lookalikes-r5):
/// data/troops/lookalikes.json, {named card: {true card: P}} from the namer's held-out confusions (tools/lookalikes.py,
/// regenerated with every namer installed). The BRAIN does not answer a named troop with a card that one of its likely
/// look-alikes (P >= 2%) beats or can't hit, while another listed counter is in hand: live, "Goblins" that were really
/// Archers got Minions, which Archers shoot down (~0.5 worst-answer plays a match). `CR_EYE_LOOKALIKE=0` = off.
enum Lookalikes {
    static var table: [String: [String: Double]] = {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/troops/lookalikes.json")),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        var out: [String: [String: Double]] = [:]
        for (k, v) in j where !k.hasPrefix("_") { if let m = v as? [String: Double] { out[CardDB.norm(k)] = m } }
        return out
    }()
    /// The likely true cards behind a name (P >= `minP`).
    static func of(_ named: String, minP: Double = 0.02) -> [String] {
        guard ProcessInfo.processInfo.environment["CR_EYE_LOOKALIKE"] != "0" else { return [] }
        return (table[CardDB.norm(named)] ?? [:]).filter { $0.value >= minP }.map(\.key).sorted()
    }
    /// A counter `card` is unsafe against `named` when a look-alike lists it under "keep away", or flies and `card`
    /// can't hit air.
    static func unsafe(_ card: String, against named: String) -> Bool {
        of(named).contains { la in
            if Counters.avoid([la]).contains(CardDB.norm(card)) { return true }
            let laFlies = CardDB.get(la).map { CardDB.flies($0) } ?? false
            guard laFlies, let r = CardDB.get(card) else { return false }
            return r.type == "Spell" ? Brain.groundOnlySpell(card) : r.hitsAir != true
        }
    }
}

/// The lane to guard first (data/guard-lane.json, written by tools/match-patterns.py --write-guard from the match logs).
/// Isidro, Dec 19 2026: "Yes, guard left first" after the logs showed 65% of enemy troops and 16 of 18 first pushes
/// on my left. The BRAIN counts enemies in that lane as a threat ~2 tiles sooner (at the bridge), defends that lane
/// first when both are attacked about as deep, and cycles spare cards on that side so a defender is already home.
enum GuardLane {
    struct File: Decodable { let lane: String?; let share: Int?; let why: String? }
    static var lane: String? = {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/guard-lane.json")),
              let f = try? JSONDecoder().decode(File.self, from: d), let l = f.lane, l == "left" || l == "right" else { return nil }
        return l
    }()
}
