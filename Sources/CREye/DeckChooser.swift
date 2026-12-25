import Foundation

/// The deck changer's brain: from every card the account owns (name -> level, read from the Cards screen into
/// data/collection.json) pick 8 that cover the roles the BRAIN plays with, favouring higher levels (a level is worth
/// more than a "better" card at this trophy range) and an average cost of at most 3.9 elixir.
/// Roles, in order: win condition, small spell, tank killer, 2 air defenders, splash (swarm answer), mini tank,
/// cheap cycle (<= 2 elixir). Then the best-level cards that keep the average in range fill the rest.
enum DeckChooser {
    struct Pick { let deck: [String]; let why: [String] }

    /// Evolutions and Heroes the account has unlocked (Isidro, Dec 19 2026: "when planning decks, account for evolutions
    /// and heroe cards"), from data/collections/<account>-forms.json. An unlocked one counts a level higher when
    /// picking (its slot makes it stronger than its level says), and the finished deck is ordered evolution first,
    /// Hero second, the wild slot's card third (data/card-forms.json: 1 Evolution, 1 Hero, 1 Wild slot).
    struct Forms: Decodable { var evolutions: [String] = []; var heroes: [String] = []; var wildSlot: Bool? = false }
    static var forms = Forms()
    static func loadForms(_ account: String) {
        let p = CardDB.dir + "/data/collections/\(account)-forms.json"
        forms = (try? JSONDecoder().decode(Forms.self, from: Data(contentsOf: URL(fileURLWithPath: p)))) ?? Forms()
    }
    static func isEvo(_ c: String) -> Bool { forms.evolutions.contains { CardDB.norm($0) == CardDB.norm(c) } }
    static func isHero(_ c: String) -> Bool { forms.heroes.contains { CardDB.norm($0) == CardDB.norm(c) } }
    /// slot order: [evolution, Hero, wild (another evolution or Hero, only with the wild slot), the rest]
    static func order(_ deck: [String], _ why: inout [String]) -> [String] {
        var rest = deck, front: [String] = []
        if let e = rest.first(where: isEvo) { front.append(e); rest.removeAll { $0 == e }; why.append("evolution slot: \(e)") }
        if let h = rest.first(where: isHero) { front.append(h); rest.removeAll { $0 == h }; why.append("Hero slot: \(h)") }
        if forms.wildSlot == true, let w = rest.first(where: { isEvo($0) || isHero($0) }) {
            front.append(w); rest.removeAll { $0 == w }; why.append("wild slot: \(w) (" + (isEvo(w) ? "evolution" : "Hero") + ")") }
        if front.isEmpty && (forms.evolutions + forms.heroes).isEmpty { why.append("no unlocked evolutions or Heroes on file for this account") }
        return front + rest
    }

    /// The ultimate deck (data/decks/ultimate/ultimate.json, "Claude's Hog Fortress") made from what the account owns:
    /// each slot's own card when owned at a usable level, else its first owned swap (tools/deck-swaps.py, from the
    /// counter table); a slot with neither is filled by `choose`, by role. nil when there is no ultimate deck file.
    static func fromUltimate(_ owned: [String: Int]) -> Pick? {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/decks/ultimate/ultimate.json")),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let deck = j["deck"] as? [String] else { return nil }
        let swaps = j["swaps"] as? [String: [String]] ?? [:]
        let top = owned.values.max() ?? 1
        let usable = { (c: String) -> String? in owned.first { CardDB.norm($0.key) == CardDB.norm(c) && $0.value >= top - 2 }?.key }
        var keep: [String] = [], why: [String] = []
        for c in deck {
            if let o = usable(c), !keep.contains(o) { keep.append(o); why.append("ultimate: \(c) (level \(owned[o]!))") }
            else if let s = (swaps[c] ?? []).compactMap(usable).first(where: { !keep.contains($0) }) {
                keep.append(s); why.append("ultimate: \(s) (level \(owned[s]!)) in for \(c), which isn't owned at a usable level") }
            else { why.append("ultimate: \(c) and its swaps aren't owned at a usable level: that slot is filled by role") }
        }
        let p = choose(owned, keep: keep)
        return Pick(deck: p.deck, why: why + p.why.filter { !$0.hasPrefix("kept: ") })
    }

    static func choose(_ owned: [String: Int], keep: [String] = []) -> Pick {
        // a card more than 2 levels under the best one is too weak to play (a level 1 Bomber against level 5 cards)
        let top = owned.values.max() ?? 1
        let weak = owned.keys.filter { (owned[$0] ?? 0) < top - 2 && CardDB.get($0) != nil }.sorted()
        let names = owned.keys.filter { CardDB.get($0) != nil && (owned[$0] ?? 0) >= top - 2 }
        func lvl(_ c: String) -> Int { (owned[c] ?? 0) + (isEvo(c) || isHero(c) ? 1 : 0) }
        var deck: [String] = [], why: [String] = []
        func avg(_ d: [String]) -> Double { d.isEmpty ? 0 : Double(d.map(CardDB.elixir).reduce(0, +)) / Double(d.count) }
        func take(_ role: String, _ pool: [String], prefer: (String) -> Double = { _ in 0 }) {
            // a full deck stays 8 (Dec 20 2026: account-c's whole API collection kept all 8 ultimate cards, then the splash
            // role added a 9th, Wizard)
            guard deck.count < 8 else { return }
            let left = pool.filter { !deck.contains($0) }
            // highest level first; inside a level, the role's own preference, then cheaper
            guard let c = left.max(by: { (lvl($0), prefer($0), -Double(CardDB.elixir($0))) < (lvl($1), prefer($1), -Double(CardDB.elixir($1))) })
            else { why.append("\(role): none owned at a usable level"); return }
            deck.append(c); why.append("\(role): \(c) (level \(owned[c] ?? 0)\(isEvo(c) ? ", evolution" : "")\(isHero(c) ? ", Hero" : ""), \(CardDB.elixir(c)) elixir)")
        }
        for c in keep where owned[c] != nil && deck.count < 8 { deck.append(c); why.append("kept: \(c)") }
        let rec = { (c: String) in CardDB.get(c)! }
        if CardDB.winConditions(deck).isEmpty { take("win condition", CardDB.winConditions(names), prefer: { Double(rec($0).hp ?? 0) / 1000 }) }
        if CardDB.smallSpells(deck).isEmpty { take("small spell", CardDB.smallSpells(names), prefer: { rec($0).splash == true ? 1 : 0 }) }
        if CardDB.tankKillers(deck).isEmpty { take("tank killer", CardDB.tankKillers(names), prefer: { Double(rec($0).dps ?? 0) / 100 }) }
        while CardDB.airHitters(deck).filter({ CardDB.isTroop($0) }).count < 2 {
            let before = deck.count
            take("air defence", CardDB.airHitters(names).filter { CardDB.isTroop($0) }, prefer: { Double(rec($0).dps ?? 0) / 100 })
            if deck.count == before { break }
        }
        if !deck.contains(where: { CardDB.isTroop($0) && rec($0).splash == true }) {
            take("splash (swarms)", names.filter { CardDB.isTroop($0) && rec($0).splash == true && rec($0).buildingsOnly != true }) }
        if CardDB.miniTanks(deck).isEmpty { take("mini tank", CardDB.miniTanks(names), prefer: { Double(rec($0).hp ?? 0) / 1000 }) }
        if !deck.contains(where: { CardDB.isTroop($0) && CardDB.elixir($0) <= 2 }) {
            take("cheap cycle", names.filter { CardDB.isTroop($0) && CardDB.elixir($0) <= 2 }) }
        // fill: best level, only while the average stays <= 3.9; never a second win condition or a third spell
        while deck.count < 8 {
            let ok = names.filter { c in !deck.contains(c) && avg(deck + [c]) <= 3.9 &&
                !(rec(c).buildingsOnly == true && !CardDB.winConditions(deck).isEmpty) &&
                !(CardDB.isSpell(c) && deck.filter(CardDB.isSpell).count >= 2) }
            // same level: a card that also hits air wins (air is common at these trophies), then the cheaper one
            let air = { (c: String) in rec(c).hitsAir == true ? 1 : 0 }
            guard let c = ok.max(by: { (lvl($0), air($0), -CardDB.elixir($0)) < (lvl($1), air($1), -CardDB.elixir($1)) }) ?? names.filter({ !deck.contains($0) }).min(by: { CardDB.elixir($0) < CardDB.elixir($1) })
            else { break }
            deck.append(c); why.append("fill: \(c) (level \(owned[c] ?? 0))")
        }
        why.append(String(format: "average %.1f elixir", avg(deck)))
        if !weak.isEmpty { why.append("too low to use (would need gold upgrades, never done without asking): " + weak.map { "\($0) level \(owned[$0]!)" }.joined(separator: ", ")) }
        return Pick(deck: order(deck, &why), why: why)
    }
}
