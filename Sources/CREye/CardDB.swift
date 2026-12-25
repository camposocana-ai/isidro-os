import Foundation

/// Every Clash Royale card, from data/cards-db.json (built by tools/build-cards-db.py from RoyaleAPI's public data).
/// The BRAIN asks for roles ("a tank killer in my hand"), never for card names, so any deck works.
struct CardRecord: Decodable {
    let name: String
    let key: String
    let elixir: Int
    let type: String               // Troop, Building, Spell
    var count: Int? = nil
    var hp: Int? = nil
    var dps: Int? = nil
    var damage: Int? = nil
    var speed: Int? = nil          // 45 slow, 60 medium, 90 fast, 120 very fast
    var range: Double? = nil       // tiles
    var radius: Double? = nil      // spells, tiles
    var air: Bool? = nil
    var hitsAir: Bool? = nil
    var buildingsOnly: Bool? = nil
    var splash: Bool? = nil
    var rarity: String? = nil
    let tags: [String]
}

enum CardDB {
    static var dir = ProcessInfo.processInfo.environment["CR_EYE_HOME"] ?? (NSHomeDirectory() + "/Desktop/cr-eye")
    static let all: [String: CardRecord] = {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: dir + "/data/cards-db.json")),
              let list = try? JSONDecoder().decode([CardRecord].self, from: d) else { return [:] }
        return Dictionary(list.map { (norm($0.name), $0) }, uniquingKeysWith: { a, _ in a })
    }()
    /// "Mini PEKKA" (template name) and "Mini P.E.K.K.A" (game name) are the same card.
    static func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
    static func get(_ name: String) -> CardRecord? { all[norm(name)] }

    static func elixir(_ c: String) -> Int { get(c)?.elixir ?? 3 }
    static func isTroop(_ c: String) -> Bool { get(c)?.type == "Troop" }
    static func isSpell(_ c: String) -> Bool { get(c)?.type == "Spell" }

    // Roles, each list ordered best-first. Checked against the Dec 19 deck: the order reproduces the old hand-written lists.
    /// Cheap spell that clears small troops (Arrows, Zap, Log, ...).
    static func smallSpells(_ h: [String]) -> [String] {
        h.filter { c in guard let r = get(c), r.type == "Spell", r.elixir <= 3 else { return false }
            return r.damage != nil || ["thelog", "barbarianbarrel"].contains(r.key.replacingOccurrences(of: "-", with: "")) }
            .sorted { elixir($0) < elixir($1) }
    }
    /// Against a pack of troops without a spell: splash first, then ranged, then cheap.
    static func swarmAnswers(_ h: [String]) -> [String] {
        h.filter { c in guard let r = get(c), r.type == "Troop", r.buildingsOnly != true else { return false }
            return r.hitsAir == true || r.splash == true }
            .sorted { key($0) < key($1) }
    }
    private static func key(_ c: String) -> (Int, Int, Int) {
        let r = get(c); return ((r?.splash ?? false) ? 0 : 1, (r?.range ?? 0) >= 4 ? 0 : 1, r?.elixir ?? 9)
    }
    /// Single troop with big damage that is not a win condition (Mini P.E.K.K.A, P.E.K.K.A, Lumberjack...).
    static func tankKillers(_ h: [String]) -> [String] {
        h.filter { c in guard let r = get(c), r.type == "Troop", r.buildingsOnly != true, (r.count ?? 1) == 1 else { return false }
            return (r.dps ?? 0) >= 150 && r.air != true }
            .sorted { elixir($0) < elixir($1) }
    }
    /// Sturdy single troop that holds a lane (Knight, Valkyrie...).
    static func miniTanks(_ h: [String]) -> [String] {
        let tk = Set(tankKillers(h))
        return h.filter { c in guard let r = get(c), r.type == "Troop", r.buildingsOnly != true, (r.count ?? 1) == 1, !tk.contains(c) else { return false }
            return (r.hp ?? 0) >= 600 }
            .sorted { elixir($0) < elixir($1) }
    }
    /// Cheap troop to pull an attacker into the middle (Spear Goblins, Skeletons, Bats, spirits...).
    static func distractions(_ h: [String]) -> [String] {
        // Guards (3 elixir, shielded) pull and hold a single attacker well (16-25-16: waited with Guards in hand)
        // not the Bomber: a fragile splash thrower dies to the first melee hit, it pulls nothing (Isidro, Dec 21 2026: "bot
        // dropped a bomber right infront of a mini pekka"; Duo 19:09 match, 18.2 s: kite-centre sent it at an unnamed walker)
        h.filter { c in guard let r = get(c), r.type == "Troop", r.buildingsOnly != true, norm(c) != "bomber" else { return false }; return r.elixir <= 2 || norm(c) == "guards" }
            .sorted { elixir($0) < elixir($1) }
    }
    /// Troops that hit air, strongest single hit first (Musketeer, Archers, Minions...).
    static func airHitters(_ h: [String]) -> [String] {
        h.filter { c in guard let r = get(c), r.type == "Troop", r.buildingsOnly != true else { return false }; return r.hitsAir == true }
            .sorted { (get($0)?.dps ?? 0) > (get($1)?.dps ?? 0) }
    }
    /// Air hitters that stay behind a push: ranged first, then the rest, strongest first.
    static func supportBehind(_ h: [String]) -> [String] {
        let k = { (c: String) in ((get(c)?.range ?? 0) >= 4 ? 0 : 1, -(get(c)?.dps ?? 0)) }
        return airHitters(h).sorted { k($0) < k($1) }
    }
    /// Troops that only hit buildings (Giant, Hog Rider, Battle Ram, Balloon...).
    static func winConditions(_ h: [String]) -> [String] {
        h.filter { get($0)?.type == "Troop" && get($0)?.buildingsOnly == true }
    }
    /// Defensive buildings (Tesla, Cannon, Inferno Tower, Bomb Tower...): set in the middle they pull attackers.
    static func buildings(_ h: [String]) -> [String] {
        h.filter { get($0)?.type == "Building" && !["elixircollector", "goblindrill"].contains(get($0)!.key.replacingOccurrences(of: "-", with: "")) }
            .sorted { elixir($0) < elixir($1) }
    }
    /// Spells that ARE the attack: dropped on a tower (Goblin Barrel).
    static func towerSpells(_ h: [String]) -> [String] {
        h.filter { get($0).map { $0.type == "Spell" && ["goblinbarrel"].contains($0.key.replacingOccurrences(of: "-", with: "")) } ?? false }
    }
    /// Walking speed in reference px per second, down the screen: speed is tiles a minute (45 slow, 60 medium, 90 fast,
    /// 120 very fast) and a tile is Arena.tileH (28.38) px up-down. The Giant (45) walks 21.3 px/s = 0.75 tiles/s; our
    /// 636 match logs measured a median 0.77 tiles/s for it (n 306), Knight 0.98, Archers 0.95, Minions 1.27
    /// (outbox/2026-12-20-card-mechanics.md). The old speed*38/45 (Dec 19, from one Giant) made every troop ~1.8x too fast.
    static func pxPerSecond(_ c: String) -> Double { Double(get(c)?.speed ?? 45) / 60 * Arena.tileH }
    /// an unnamed walker: medium speed (60), 28.4 px/s
    static let pxPerSecondMedium = 60.0 / 60 * Arena.tileH

    // MARK: card levels (Dec 20 2026: their King is ~2 levels above ours, 160 of 295 matches L6 vs our L4, so kill checks
    // at equal level mislead). cards-db holds each card at its rarity's first level (RoyaleAPI: Common 1, Rare 3, Epic 6,
    // Legendary 9, Champion 11: Fireball 325 is its L3 number, 689 at L11) and a card grows ~10% a level.
    static func firstLevel(_ c: String) -> Int {
        switch get(c)?.rarity { case "Rare": return 3; case "Epic": return 6; case "Legendary": return 9; case "Champion": return 11; default: return 1 }
    }
    /// a card's number at a level, from its cards-db number
    static func atLevel(_ base: Int, _ c: String, _ level: Int) -> Double { Double(base) * pow(1.1, Double(level - firstLevel(c))) }
    /// the guest's card levels (data/collection.json, read from its collection screen), folded names
    static let collection: [String: Int] = {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: dir + "/data/collection.json")),
              let m = try? JSONDecoder().decode([String: Int].self, from: d) else { return [:] }
        return Dictionary(m.map { (norm($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
    }()
    /// Princess tower HP by King level 1-16 (data/card-mechanics.json derived.towers; our logs read these exact numbers;
    /// L16 4858 is read in our Ultimate Champion replays, data/card-overrides.json levels)
    static let princessHP = [1400, 1512, 1624, 1750, 1890, 2030, 2184, 2352, 2534, 2786, 3052, 3346, 3668, 4032, 4424, 4858]
    /// the King level a full Princess tower's HP belongs to (nil: not a table number within 3%)
    static func kingLevel(towerHP hp: Int) -> Int? {
        guard let i = princessHP.indices.min(by: { abs(princessHP[$0] - hp) < abs(princessHP[$1] - hp) }),
              abs(Double(princessHP[i] - hp)) <= 0.03 * Double(princessHP[i]) else { return nil }
        return i + 1
    }
}
