import Foundation

/// A suggested move. x/y are reference pixels (964 x 1448 frame); px/py are iPhone Mirroring window points.
struct Suggestion: Codable, Equatable {
    var action: String            // "play" or "wait"
    var card: String? = nil
    var x: Int? = nil, y: Int? = nil
    var px: Int? = nil, py: Int? = nil
    var spot: String? = nil       // plain words: "left lane, in front of my tower"
    var rule: String
    var reason: String
}

/// The BRAIN: rules from the playbook (clash-royale-log.md + the conserve-elixir memory), in priority order.
/// 1 defend first: a named attacker gets its counter from the table (data/counters.json, Counters.swift) at its
///   spot; otherwise by role (troop in the threat's path ~2 tiles early; Mini P.E.K.K.A for tanks; distraction in the middle)
/// 2 Arrows only on small troops that are parked (or led 2 tiles ahead) - never on a lone troop
/// 3 air-hitter behind my Giant as it crosses
/// 4 pocket push after an enemy tower falls
/// 5 never sit at 10: at 9+ start a Giant from the back or cycle the cheapest card
/// 6 attack only with elixir left to defend (keep 3 after the play), otherwise wait
final class Brain {
    /// Costs and roles come from the card table (data/cards-db.json), so any deck works.
    static func cost(_ c: String) -> Int { CardDB.elixir(c) }

    var reserve = 3                // elixir kept back for defence after an attack (Rules panel: data/rules.json)
    var off = Set<String>()        // rules switched off in Clash Hands' Rules panel
    /// Read Isidro's rule switches (data/rules.json). At the start of every match, so a change applies to the next one.
    func applyRules() { Tuning.reload(); let r = Rules.load(); reserve = max(1, min(6, r.reserve + Tuning.current.reserveDelta)); baseReserve = reserve; off = Set(r.off) }

    // MARK: comeback planner (Isidro, Dec 19 2026: "we need to keep tabs on our elixir count and time left ... to even
    // gather data and plan a come back with all available information", "build the comeback planner while i play")
    // Every frame it reads crowns (towers down each side), time left, overtime, my elixir and the guess of theirs,
    // and picks a mode:
    //  - comeback: behind on crowns with 90 s or less left (or in overtime), or even crowns in overtime with my
    //    weakest tower lower than theirs. Keeps less back (reserve 1 while they are ~4 or less, else 2), and when
    //    they are low and I have 7+, pushes their weakest tower. In the last 12 s every spell goes on that tower.
    //  - protect: ahead with 60 s or less left (or in overtime). Keeps 5 back.
    //  - normal otherwise.
    // MARK: their deck (Isidro, Dec 19 2026: "Read opponent decks")
    // Every enemy troop the badge reader names for 5+ frames, and every named spell (the Fireball flame), is a card in
    // their deck. A troop that a building of theirs spawns (Goblin Hut -> Spear Goblins, Tombstone -> Skeletons) is not
    // counted once that building is seen. Their win condition and my best answer to it come from the counter table;
    // that answer is held back from attacks (unless I'm at 9+) so it is in hand when their win condition comes.
    private var kindFrames: [String: Int] = [:]
    private var kindSpots: [String: [(x: Int, y: Int, t: Double)]] = [:]   // building kinds: where read in the last 1.5 s
    private(set) var theirDeck: [String] = []
    var myDeck: [String] = []                // set by the player once the deck in play is learned
    private(set) var holdFor: (card: String, against: String)? = nil
    // Replay review of Dec 19 (7 matches, frames checked by eye): the troop reader names MY troops in a fight when a red
    // badge sits on them (my Knight read as Knight/Archers, my Giant at their bridge read as Giant), a goblin on the river
    // read as Goblin Hut, skeletons walking out of a Tombstone read as Tombstone. So a sighting counts only where a card
    // of theirs can be: on their half (or the lane where my tower fell), with no blue badge of mine on it, a troop not
    // standing by one of their buildings (what walks out of a hut or tombstone), and a building only once it stands still.
    private func deckSighting(_ k: String, _ b: Blob, _ s: GameState) -> Bool {
        let river = Int(Layout.riverY)
        // a "badge" 20+ big is red screen text (the ENEMY crown banner, "Not enough Elixir!"), not a unit's level badge
        guard b.size < Int(Brain.knob("CR_EYE_DECK_SIZE", 20)) else { return false }
        let building = CardDB.get(k)?.type == "Building"
        // a building of theirs stands on their half (a goblin standing on the river was read as Goblin Hut)
        guard b.y < river || (!building && myTowerDown.contains(lane(of: b.x)) && b.y < river + 260) else { return false }
        // a building must stand still (read twice at one spot within 1.5 s); my troops hitting it stand right by it,
        // so the blue-badge check below is for troops only (it lost a real Goblin Hut under my Minions, 15-45-31)
        if building {
            let seen = kindSpots[k, default: []].contains { abs($0.x - b.x) < 20 && abs($0.y - b.y) < 20 && s.t - $0.t <= 1.5 }
            kindSpots[k, default: []].append((b.x, b.y, s.t))
            return seen
        }
        let mine = Int(Brain.knob("CR_EYE_DECK_MINE", 40))
        if s.mine.contains(where: { abs($0.x - b.x) < mine && abs($0.y - b.y) < mine }) { return false }
        // by a building that stood still 8+ s, or a hut/tombstone read in the last 1.5 s: what it lets out
        let near = Int(Brain.knob("CR_EYE_DECK_BLD", 100))
        let spawners = kindSpots.filter { Brain.spawnOf[CardDB.norm($0.key)] != nil }.values.joined()
        return !buildings.contains { abs($0.x - b.x) < near && abs($0.y - b.y) < near }
            && !spawners.contains { abs($0.x - b.x) < near && abs($0.y - b.y) < near }
    }
    private func updateTheirDeck(_ s: GameState) {
        for k in kindSpots.keys { kindSpots[k]!.removeAll { s.t - $0.t > 1.5 } }
        var ok = Set<String>()
        for (i, b) in s.enemies.enumerated() {
            guard let k = s.enemyKinds?[safe: i] ?? nil, CardDB.get(k) != nil else { continue }
            if deckSighting(k, b, s) { ok.insert(k) }
        }
        var add: [String] = []
        for k in ok.sorted() {
            // a building read standing still is surer than a troop read: 3 frames (each already a second still read)
            kindFrames[k, default: 0] += 1
            if kindFrames[k] == (CardDB.get(k)?.type == "Building" ? Int(Brain.knob("CR_EYE_DECK_NB", 3)) : Int(Brain.knob("CR_EYE_DECK_N", 5))) { add.append(k) }
        }
        for r in recent where r.name != nil && CardDB.isSpell(r.name!) && !theirDeck.contains(r.name!) && !add.contains(r.name!) { add.append(r.name!) }
        // spawned troops are not cards once their building is known
        let spawned = Set((theirDeck + add).compactMap { Brain.spawnOf[CardDB.norm($0)] })
        let next = (theirDeck + add.filter { !theirDeck.contains($0) }).filter { !spawned.contains(CardDB.norm($0)) }
        guard next != theirDeck else { return }
        theirDeck = next
        matchKnown()
        pickHold()
        let wc = CardDB.winConditions(theirDeck)
        print(String(format: "%6.1fs  >> THEIR DECK (%d/8): %@", s.t, theirDeck.count, theirDeck.joined(separator: ", "))
              + (wc.isEmpty ? "" : "; win condition \(wc.joined(separator: "/"))")
              + (holdFor.map { "; holding \($0.card) for their \($0.against)" } ?? ""))
    }
    /// my best answer to their main threat (their win condition, else their priciest troop of 4+ elixir; holding a
    /// card back for Goblins or Skeletons costs more than it saves): the first counter in the table that is in my deck
    private func pickHold() {
        // known-decks: a win condition an earlier match with this deck showed counts before it shows up here
        let deck = theirDeckKnown
        let threats = CardDB.winConditions(deck)
            + deck.filter { CardDB.isTroop($0) && CardDB.elixir($0) >= 4 }.sorted { CardDB.elixir($0) > CardDB.elixir($1) }
        holdFor = nil
        for t in threats { if let e = Counters.get(t), let c = e.counters.first(where: { p in myDeck.contains { CardDB.norm($0) == CardDB.norm(p.card) } }) {
            holdFor = (myDeck.first { CardDB.norm($0) == CardDB.norm(c.card) }!, t); return } }
    }
    func setMyDeck(_ d: [String]) { myDeck = d; pickHold() }

    // MARK: their plays (Isidro, Dec 19 2026: "watch for placement of enemy troops to start strategizing a counterattack..
    // and perhaps their potential play, based off previous plays, or other game encounters with the same deck, we
    // already know how to defeat them")
    // Every card of theirs the elixir counter counts (a deploy clock, the Fireball flame, a badge in a stream with no
    // clocks) is kept for the whole match: when, where (lane; their back row, their half, or my side) and its name once
    // the troop that walks out of it is named. From it:
    //  - the lane they attack most this match (guard-their-lane),
    //  - how much defence stands in each lane on their half (push-open-lane: the counter-push goes where it is thin),
    //  - their cycle: a card played goes to the back of their 8-card queue and cannot come back for the next 4 plays
    //    (tank-cycle: right after their tank, the tank reserve is not needed),
    //  - decks met in earlier matches (data/opponent-decks.jsonl, tools/opponent-decks.py) that look like this one fill
    //    in the cards not seen yet (known-decks: their tank is expected and its counter held before it shows).
    struct TheirPlay { let t: Double; var card: String?; let x: Int, y: Int; let cost: Int
        var lane: String { x < Int(Layout.midX) ? "left" : "right" }
        /// "back" behind their King's row, "theirs" their half, "mine" at the bridge or on my side
        var side: String { y < 265 ? "back" : y < Int(Layout.riverY) - 20 ? "theirs" : "mine" }
        var spell: Bool { card.map(CardDB.isSpell) ?? false }
    }
    private(set) var theirPlays: [TheirPlay] = []
    /// cards of theirs not seen this match that decks met before (with the same cards) had, and how many decks matched
    private(set) var knownExtra: [String] = []
    private var knownN = 0
    private var cycleNote = ""
    // no Elixir Golem (Dec 20 2026, card mechanics): 1167 HP at L6 split into 2 and then 4 small pieces, and every piece
    // killed pays ME elixir (4 for its 3); it is a cheap swarm-like push, not a tank to hold answers back for
    /// Plays no elixir reserve may hold back: a crown (finishing spells, race, comeback plan) and the tank's own support.
    static let reserveExempt: Set<String> = ["race-push", "arrows-finish", "fireball-finish", "comeback-spell", "comeback-push", "tank-support"]
    /// Tanks the tank-reserve ignores (fliers and fast win conditions: answerReserve keeps their real answer).
    static let notGroundTanks: Set<String> = ["balloon", "lavahound", "hogrider", "ramrider", "battleram"]
    static let tanks: Set<String> = ["giant", "golem", "royalgiant", "pekka", "megaknight", "electrogiant",
                                     "goblingiant", "lavahound", "giantskeleton", "balloon", "ramrider", "hogrider", "battleram"]
    private func syncPlays(_ s: GameState) {
        for r in recent {
            if let i = theirPlays.lastIndex(where: { $0.t == r.t && $0.x == r.x && $0.y == r.y }) {
                if theirPlays[i].card == nil, let n = r.name { theirPlays[i].card = n }
            } else { theirPlays.append(TheirPlay(t: r.t, card: r.name, x: r.x, y: r.y, cost: r.cost)) }
        }
        let note = cycleLine()
        if !note.isEmpty, note != cycleNote { cycleNote = note; print(String(format: "%6.1fs  >> THEIR CYCLE: %@", s.t, note)) }
    }
    /// their deck as far as it is known: seen this match, plus what earlier matches against the same deck showed
    var theirDeckKnown: [String] { theirDeck + (off.contains("known-decks") ? [] : knownExtra.filter { k in !theirDeck.contains { CardDB.norm($0) == CardDB.norm(k) } }) }
    /// plays of theirs since this card was last played (nil: not seen played this match)
    func playsSince(_ c: String) -> Int? {
        theirPlays.lastIndex { $0.card.map(CardDB.norm) == CardDB.norm(c) }.map { theirPlays.count - 1 - $0 }
    }
    /// at the back of their cycle: played in their last 2 plays and under 25 s ago (a missed play leaves 1 of slack;
    /// an unnamed play of it only makes it look due sooner, the safe side)
    func cardAway(_ c: String, _ t: Double) -> Bool {
        guard let i = theirPlays.lastIndex(where: { $0.card.map(CardDB.norm) == CardDB.norm(c) }) else { return false }
        return theirPlays.count - 1 - i <= Int(Brain.knob("CR_EYE_CYCLE_AWAY", 2)) && t - theirPlays[i].t < Brain.knob("CR_EYE_CYCLE_S", 25)
    }
    /// their likely hand: cards of the known deck not among their last 4 plays, the ones they played most first
    func likelyHand() -> [String] {
        let last4 = Set(theirPlays.suffix(4).compactMap { $0.card.map(CardDB.norm) })
        let n = Dictionary(theirPlays.compactMap { $0.card.map(CardDB.norm) }.map { ($0, 1) }, uniquingKeysWith: +)
        return theirDeckKnown.filter { !last4.contains(CardDB.norm($0)) }.sorted { (n[CardDB.norm($0)] ?? 0) > (n[CardDB.norm($1)] ?? 0) }
    }
    private func cycleLine() -> String {
        let tanks = theirDeckKnown.filter { Brain.tanks.contains(CardDB.norm($0)) }
        guard !tanks.isEmpty, let t = now?.t else { return "" }
        return tanks.map { c -> String in
            let known = theirDeck.contains(c) ? "" : " (from \(knownN) earlier match\(knownN == 1 ? "" : "es"))"
            if cardAway(c, t) { return "\(c) just played: away for ~\(4 - (playsSince(c) ?? 0)) plays" }
            if let n = playsSince(c) { return n >= 4 ? "\(c) due (\(n) plays since)" : "\(c) maybe back (\(n) plays since)" }
            return "\(c) not played yet\(known)"
        }.joined(separator: "; ") + (likelyHand().isEmpty ? "" : "; likely hand: " + likelyHand().prefix(4).joined(separator: ", "))
    }
    /// the lane they attack most this match: plays on my side count 2, pushes started on their half 1; spells left out.
    /// nil until one lane leads by 2.
    func attackLane() -> String? {
        var n = ["left": 0, "right": 0]
        for p in theirPlays.suffix(10) where !p.spell { n[p.lane]! += p.side == "mine" ? 2 : 1 }
        return n["left"]! >= n["right"]! + 2 ? "left" : n["right"]! >= n["left"]! + 2 ? "right" : nil
    }
    /// their defence on their own half in a lane: badges between their King's row and the river (a big one counts 2),
    /// plus each card they dropped there in the last 5 s that shows no badge yet (2). Badges by their King's picture
    /// (static misreads at ~565,208 / 565,284) are left out.
    func theirDefence(_ s: GameState, _ ln: String) -> Int {
        let river = Int(Layout.riverY)
        let bs = s.enemies.filter { $0.y >= 230 && $0.y < river - 20 && lane(of: $0.x) == ln && !($0.y < 300 && abs($0.x - Arena.theirKing.x) < 120) }
        var n = bs.reduce(0) { $0 + ($1.size >= 15 ? 2 : 1) }
        for p in theirPlays where s.t - p.t < 5 && p.side != "mine" && p.lane == ln && !p.spell
            && !bs.contains(where: { abs($0.x - p.x) < 100 && abs($0.y - p.y) < 120 }) { n += 2 }
        return n
    }
    /// the lane whose half of theirs is clearly thinner (by 2+), and the other lane's defence
    func openLane(_ s: GameState) -> (lane: String, other: Int)? {
        let dl = theirDefence(s, "left"), dr = theirDefence(s, "right")
        guard abs(dl - dr) >= 2 else { return nil }
        return dl < dr ? ("left", dr) : ("right", dl)
    }
    private func matchKnown() {
        let k = OpponentDecks.extra(theirDeck)
        if k.cards != knownExtra {
            knownExtra = k.cards; knownN = k.n
            if !k.cards.isEmpty, !off.contains("known-decks") {
                print(String(format: "%6.1fs  >> KNOWN DECK: %d earlier match%@ with these cards also had %@", now?.t ?? 0, k.n, k.n == 1 ? "" : "es", k.cards.joined(separator: ", "))) }
        }
    }

    // MARK: double elixir and overtime (Isidro via the coordinator, Dec 19 2026): in the last 60 s and overtime elixir
    // comes twice as fast and a lost tower usually decides the match.
    /// the last minute (timer 1:00 or less) or overtime
    var doubleElixir: Bool { overtime || (now?.timerSec.map { $0 <= 60 } ?? false) }
    /// ahead on crowns in overtime: the next tower ends it, so only defend (x2-ahead-defend)
    func overtimeAhead() -> Bool { overtime && crowns().mine > crowns().theirs && !off.contains("x2-ahead-defend") }
    /// for the match note
    func theirDeckSummary() -> String? {
        guard !theirDeck.isEmpty else { return nil }
        return "Their deck (\(theirDeck.count)/8 seen): " + theirDeck.joined(separator: ", ") + "."
            + (holdFor.map { " Held \($0.card) for their \($0.against)." } ?? "")
    }

    /// Trust in the guess of their elixir (Dec 19 2026, account-c match 16-20-25 at ~10.4k trophies: 41 "plays" seen,
    /// 164 elixir "spent" of ~90 possible, 28 unaffordable; the bot thought they were broke and punished with its last
    /// 3 elixir again and again). After 4 unaffordable plays in a battle the guess is not trusted: punish-low and the
    /// comeback push's "they are low" test stop until the next battle.
    private(set) var impossibleDrops = 0
    private var punishedDrop = -1.0
    var elixirTrusted: Bool { impossibleDrops < Int(Brain.knob("CR_EYE_TRUST_MAX", 4)) }

    enum Plan: String { case normal, comeback, protect }
    private var baseReserve = 3
    private(set) var plan: Plan = .normal
    private var planLog: [(t: Double, plan: Plan)] = []
    /// comeback chances (behind, they ~4 or less, me 7+) and how many plays the plan made
    private(set) var comebackChances = 0
    var comebackTaken = 0           // counted by the player when HANDS really plays a comeback-* move
    private var lastChance = -100.0
    func secondsLeft(_ s: GameState) -> Int { s.timerSec ?? 180 }
    func crowns() -> (mine: Int, theirs: Int) { (enemyTowerDown.count, myTowerDown.count) }
    /// their weakest tower: the lane and where to hit it (with a tower down, that side leads to their King)
    func weakestTarget(_ s: GameState) -> (lane: String, x: Int, y: Int, hp: Int) {
        let l = enemyTowerDown.contains("left") ? nil : s.enemyLeft, r = enemyTowerDown.contains("right") ? nil : s.enemyRight
        let king = (lane: enemyTowerDown.contains("left") ? "left" : "right", x: Arena.theirKing.x, y: Arena.theirKing.y, hp: s.enemyKing ?? 9999)
        if !enemyTowerDown.isEmpty, (s.enemyKing ?? 9999) <= min(l ?? 9999, r ?? 9999) { return king }
        switch (l, r) {
        case let (a?, b?): let lane = a <= b ? "left" : "right"; let t = Arena.theirTower(lane); return (lane, t.x, t.y, min(a, b))
        case let (a?, nil): let t = Arena.theirTower("left"); return enemyTowerDown.contains("right") ? king : ("left", t.x, t.y, a)
        case let (nil, b?): let t = Arena.theirTower("right"); return enemyTowerDown.contains("left") ? king : ("right", t.x, t.y, b)
        default: return king
        }
    }
    private func updatePlan(_ s: GameState) {
        let left = secondsLeft(s), c = crowns()
        let myLow = [s.myLeft, s.myRight].compactMap { $0 }.min() ?? 0, theirLow = [s.enemyLeft, s.enemyRight].compactMap { $0 }.min() ?? 0
        let behind = c.theirs > c.mine || (c.theirs == c.mine && overtime && myLow > 0 && theirLow > 0 && myLow < theirLow)
        let ahead = c.mine > c.theirs
        let p: Plan = off.contains("comeback-planner") ? .normal
            : behind && (left <= 90 || overtime) ? .comeback : ahead && (left <= 60 || overtime) ? .protect : .normal
        if p != plan { plan = p; planLog.append((s.t, p))
            print(String(format: "%6.1fs  >> PLAN %@ (crowns %d-%d, %@ left, elixir %@, theirs ~%.1f)", s.t, p.rawValue, c.mine, c.theirs,
                         s.timer ?? "?", s.elixir.map(String.init) ?? "?", enemyElixir)) }
        reserve = plan == .comeback ? (enemyElixir <= 4 ? 1 : 2) : plan == .protect ? max(5, baseReserve) : baseReserve
    }
    /// one line for the match note
    func comebackSummary() -> String? {
        guard !planLog.isEmpty || comebackChances > 0 else { return nil }
        let modes = planLog.map { String(format: "%@ at %.0fs", $0.plan.rawValue, $0.t) }.joined(separator: ", ")
        return "Plan: \(modes); comeback chances \(comebackChances) (they ~4 or less, me 7+), comeback plays \(comebackTaken)."
    }
    init() { applyRules() }
    private var prev: GameState? = nil
    private var hist: [(t: Double, b: [Blob])] = []   // enemy badges over the last 1.5 s
    private var lastHP: [String: Int] = [:]
    private var missing: [String: Int] = [:]
    private var missingSince: [String: Double] = [:]
    private(set) var enemyTowerDown: Set<String> = []
    private(set) var myTowerDown: Set<String> = []
    private(set) var hurtUntil: [String: Double] = [:]   // lane -> time my tower last lost HP (+4 s)
    private var hurtLow: [String: Int] = [:], hurtPrev: [String: (v: Int, t: Double)] = [:]   // hurt-sanity: lowest confirmed read, last read
    private var hurtLowT: [String: Double] = [:], hurtPend: [String: Double] = [:]          // when the low was last read; a big drop pending since

    // --- memory of the field
    private var still: [(x: Int, y: Int, since: Double, seen: Double)] = []
    /// Enemy badges that have not moved for 8+ s on their side of the river: buildings (cannon, hut, tesla...).
    private(set) var buildings: [Blob] = []
    /// My Giant: found as the new blue badge that appears right after the Giant leaves my hand, then followed.
    private(set) var giant: (x: Int, y: Int, seen: Double)? = nil

    private func updateField(_ s: GameState) {
        var next: [(x: Int, y: Int, since: Double, seen: Double)] = []
        for b in s.enemies where b.y < Int(Layout.riverY) - 30 {
            if let o = still.first(where: { abs($0.x - b.x) < 10 && abs($0.y - b.y) < 10 }) { next.append((o.x, o.y, o.since, s.t)) }
            else { next.append((b.x, b.y, s.t, s.t)) }
        }
        for o in still where s.t - o.seen < 1.5 && !next.contains(where: { $0.x == o.x && $0.y == o.y }) { next.append(o) }
        still = next
        // a building stands alone: badges piled together are troops in a fight
        buildings = still.filter { o in s.t - o.since >= 8 &&
            !s.enemies.contains { !(abs($0.x - o.x) < 10 && abs($0.y - o.y) < 10) && abs($0.x - o.x) < 70 && abs($0.y - o.y) < 70 } }
            .map { Blob(x: $0.x, y: $0.y, size: 0) }

        // My Giant: placed when it leaves my hand (spot from HANDS, or from my own Giant suggestion when only watching).
        // tank-support: any push tank of mine by role (Mega Knight, Golem, P.E.K.K.A...), not only a building-hitter
        let tankCards = off.contains("tank-support") ? Array(CardDB.winConditions(prev?.hand ?? []).prefix(1))
            : CardDB.winConditions(prev?.hand ?? []) + (prev?.hand ?? []).filter { Brain.pushTank($0) && CardDB.get($0)?.buildingsOnly != true }
        if let p = prev, s.hand.count == 4, let wc = tankCards.first(where: { c in p.hand.firstIndex(of: c).map { s.hand[$0] == "empty" } ?? false }) {
            if let spot = placed[wc], s.t - spot.t < 3 { giantStart = (spot.x, spot.y, s.t); giantName = wc; tankPushT = s.t; tankSeenT = -99
                if !off.contains("tank-support") { oppNote(String(format: "%6.1fs  TANK-PUSH my %@ down at (%d,%d); support from their likely: %@%@", s.t, wc, spot.x, spot.y, likelyThreat()?.rawValue ?? "-", tankKilledBy.isEmpty ? "" : " (swarm memory: " + tankKilledBy.joined(separator: ", ") + ")")) } }
            else if let g = shown, g.card == wc, let x = g.x, let y = g.y { giantStart = (x, y, s.t); giantName = wc; tankPushT = s.t; tankSeenT = -99 }
        }
        if let g0 = giantStart {
            let walked = max(0, s.t - g0.t - 1) * CardDB.pxPerSecond(giantName)   // Giant 21.3 px/s (0.75 tiles/s), 1 s to deploy
            var est = (x: g0.x, y: max(g0.y - Int(walked), 330))
            // a blue badge near the estimate (it shows once the Giant is hit) corrects it
            if let n = s.mine.first(where: { abs($0.x - est.x) < 70 && abs($0.y - est.y) < 80 }) { est = (n.x, n.y); giantStart = (n.x, n.y, s.t - 1); tankSeenT = s.t }
            giant = (est.x, est.y, s.t)
            // tank-support memory (Isidro, Dec 20 2026: "maybe anticipate low troops so throw arrows if previous plays theyv
            // killed our giant or big tank with a tiny army, so next play we throw our arrows.."): a cheap swarm of theirs
            // next to my tank, then my tank's badge gone for 3+ s = it died to that swarm. Remembered for the match: the
            // next tank push waits for Arrows (or splash) and its elixir, and throws them the moment that swarm lands.
            if !off.contains("tank-support") {
                for b in s.enemies where Arena.tiles(b.x, b.y, est.x, est.y) <= 3 {
                    if let k = kindOf(b), let r = CardDB.get(k), r.elixir <= 5, Brain.threatClass(k) == .swarm || (Brain.threatClass(k) == .air && (r.count ?? 1) >= 2) {
                        swarmNearTank = (k, s.t) }
                }
                if tankSeenT > tankPushT, s.t - tankSeenT > 3, s.t - tankPushT > 4, let sw = swarmNearTank, s.t - sw.t < 5 {
                    if !tankKilledBy.contains(sw.card) { tankKilledBy.append(sw.card) }
                    oppNote(String(format: "%6.1fs  SWARM-MEMORY my %@ died to their %@: next tank push holds Arrows/splash for it", s.t, giantName, sw.card))
                    swarmNearTank = nil; giantStart = nil; giant = nil
                }
            }
            if s.t - g0.t > 25 { giantStart = nil; giant = nil }
        }
    }
    // --- their elixir (Isidro, Dec 19: "we should count their elixir use and use it to our advantage")
    /// Estimate of the opponent's elixir: refills like mine (1 per 2.8 s, twice as fast in the last minute and
    /// overtime), minus each new troop they drop. Spells can't be seen yet, so it only ever errs HIGH, never low:
    /// a punish fires only when they really spent.
    private(set) var enemyElixir: Double = 5
    /// Elixir review hook (Isidro, Dec 19 2026: "lets always look at last game and see how our elixir prediction was"):
    /// every counted enemy drop: time, guessed cost, unit name if known, the estimate just before it.
    var onDrop: ((_ t: Double, _ cost: Int, _ named: String?, _ before: Double) -> Void)? = nil
    /// Enemy tracking (Isidro, Dec 19 2026: "all enemy troops should be easily trackable"): a drop counted unnamed
    /// (a deploy clock has no name) that gets its name later: the drop's time, the name, and when it was named.
    var onName: ((_ dropT: Double, _ name: String, _ t: Double) -> Void)? = nil
    private var elixT: Double? = nil
    private var battleStartT = 0.0
    private(set) var overtime = false
    private var lastTimer: Int? = nil
    private var seen3: [(t: Double, b: [Blob])] = []          // enemy badges over the last 3 s
    private var drops: [(x: Int, y: Int, t: Double)] = []     // drops counted in the last 3 s
    private var pending: [(x: Int, y: Int, t: Double, size: Int, n: Int)] = []
    private(set) var lastDrop: (cost: Int, t: Double, x: Int, y: Int)? = nil
    private var kindHist: [(t: Double, n: [String: Int])] = []   // named enemy units per kind, last 4 s
    private var kindDrop: [String: Double] = [:]                   // last drop counted per kind
    private var recent: [(x: Int, y: Int, t: Double, cost: Int, name: String?, how: String)] = []   // drops counted, last 8 s
    /// deploy clocks being followed: where, first and last seen, turned red yet, a badge of theirs stood there before, counted
    /// spots where a "clock" stayed 2.5+ s: a building of theirs drawn in clock colours (Goblin Hut), not a card
    private var clockStatics: [(x: Int, y: Int, last: Double)] = []
    private var clockTracks: [(x: Int, y: Int, first: Double, last: Double, red: Bool, near0: Bool, counted: Bool, fill: Int, flash: Bool)] = []
    /// every red clock seen in the last 2 s (Duo match 2026-12-21_154033): a red thing that WALKS (a Cannon Cart's wheel)
    /// was counted as a new card each time it got 45 px from its last spot: 6 false plays in 15 s, their guess sat at 0,
    /// trust was lost at 20 s and punish never fired again
    private var redTrail: [(x: Int, y: Int, t: Double)] = []
    private var untrustedPushT = -99.0   // untrusted-push: the last one shown
    private var lastFireball = -99.0
    /// flames (40+ cells) of the last 1.6 s, for the Fireball flight rule (troop-lab 1.5); big flames that did not fly
    private var flameRing: [(t: Double, x: Int, y: Int)] = [], splashes = 0
    private var flashCounts: Set<Double> = []   // times of cards counted from a deploy flash alone
    private var fullSince: Double? = nil   // when the guess of their elixir last reached 10
    /// Spending can't beat earning (Dec 20, 14-52-34: 31 plays counted at 104 elixir, they could earn ~89, so the guess
    /// sat at 0 and ran 2+ low 21% of the time). Each play that costs more than the guess holds is cut at 0, and what was
    /// cut ("short") says the unnamed plays were cheaper than charged: later unnamed plays cost less by that share.
    private var unnamedCharged = 0.0, shortCut = 0.0
    private var charged: [Double: Double] = [:]   // what each counted play took off the guess, by its time
    /// where their clocks were counted in the last 60 s: a card that turns out to be a building (its badge appears just
    /// above the spot and stays put) leaves a spot where no card can be placed while it stands
    private var clockSpots: [(x: Int, y: Int, t: Double)] = []
    // enemy tracking (Dec 19 2026): named enemy units of the last 4 s, votes for the name of each unnamed drop, and my
    // own deploy clocks (a blue clock read red for one frame was counted as their card, 18-08-40 t89.5)
    private var namedHist: [(t: Double, x: Int, y: Int, k: String)] = []
    private var nameVotes: [Double: [String: Int]] = [:]
    private var blueClocks: [(x: Int, y: Int, t: Double)] = []
    private var clocksSeen = false

    /// A counted play gets its name: what it took off the guess becomes the card's cost (a clock's charge is only ever
    /// raised: a misread cheap name would hand back elixir that was really spent). Returns what to add back to the guess.
    private func recharge(_ t: Double, _ how: String, _ cardCost: Int, _ before: Int) -> Double {
        let was = how == "clock" ? charged[t] ?? Double(before) : Double(before)
        let now = how == "clock" ? max(Double(cardCost), was) : Double(cardCost)
        if how == "clock" { unnamedCharged -= was }   // named now: no longer part of the unnamed share
        charged[t] = now
        return was - now
    }

    private func countElixir(_ s: GameState) {
        if s.playsRead == true { clocksSeen = true }
        if let ts = s.timerSec { if let lt = lastTimer, lt <= 10, ts > 60 { overtime = true }; lastTimer = ts }
        if let t0 = elixT {
            let fast = overtime || (s.timerSec.map { $0 <= 60 } ?? false)
            enemyElixir = min(10, enemyElixir + min(s.t - t0, 3) / (fast ? 1.4 : 2.8))
            // Elixir review of Dec 19 (match 25): only ~40% of their spending is seen, so a guess that just counts up
            // sat at 10 for 83 s. Real players rarely leak: with no card seen for 8 s, they most likely spent unseen.
            // Ground truth of Dec 19 (tools/elixir-truth.py, 24 plays marked by hand): they spend nearly all they earn and
            // much of it unseen (spells leave no unit), so with no card seen for a while the guess drifts to a typical
            // level instead of climbing: lower in double elixir, when they spend twice as fast.
            let quiet = s.t - (lastDrop?.t ?? battleStartT)
            // With the deploy clocks read (Dec 19 evening) every play is seen and the cap only hurts (22-play truth:
            // off by 0.7 without it, 1.6 with it): it stays for a stream with no clocks.
            if quiet > Brain.knob("CR_EYE_CAP_S", clocksSeen ? 1e9 : 6) { enemyElixir = min(enemyElixir, fast ? Brain.knob("CR_EYE_CAP2", 4) : Brain.knob("CR_EYE_CAP", 5)) }
            // Even with clocks (Dec 19, 18-17-40: the guess sat at 10 for 25 s, the bot joined at 2:20 and missed their
            // opening; plays behind their towers hide their clocks): nothing seen for 8 s, they most likely spent unseen.
            // Only once the guess has sat FULL for a while (Dec 19 night, 14-59-44: a cut from 9.5 to 8 at 722.6, while they
            // really held ~9.5, left the guess 1.5 low until both hit 0 again; a guess that is merely high is no sign).
            if enemyElixir < 9.95 { fullSince = nil } else if fullSince == nil { fullSince = s.t }
            if quiet > Brain.knob("CR_EYE_CAP8_S", 8), let f = fullSince, s.t - f >= Brain.knob("CR_EYE_CAP8_FULL", 4) {
                enemyElixir = min(enemyElixir, Brain.knob("CR_EYE_CAP8", 8)) }
        } else {
            battleStartT = s.t
            // joined mid-battle: assume they are well stocked until they spend
            // from the clock: 5 at 3:00 plus what they earned since (the first frame read is often a few seconds in)
            let ts = Double(s.timerSec ?? 180)
            enemyElixir = ts >= 165 ? min(10, 5 + (180 - ts) / 2.8) : 8
        }
        elixT = s.t
        // Way 0 (Dec 19 evening; Isidro: "make sure the bot catches 24/24 plays", "including fireball"): the game draws a
        // deploy clock for every troop or building they place (red fill = theirs), and a Fireball is a big flame flying
        // from their King. Badges hide in fights and spells have none; these two are there for every play.
        let river = Int(Layout.riverY)
        func count(_ x: Int, _ y: Int, _ cost: Int, _ name: String?, _ how: String, charge: Double? = nil) {
            if Double(cost) > enemyElixir + 1.5 { impossibleDrops += 1 }   // a "play" they couldn't afford: a false read
            onDrop?(s.t, cost, name, enemyElixir)
            let ch = charge ?? Double(cost)
            shortCut += max(0, ch - enemyElixir); charged[s.t] = ch
            if name == nil { unnamedCharged += ch }
            enemyElixir = max(0, enemyElixir - ch); lastDrop = (cost, s.t, x, y)
            drops.append((x, y, s.t)); recent.append((x, y, s.t, cost, name, how))
            if how == "clock" { clockSpots.append((x, y, s.t)) }
            if let n = name { kindDrop[n] = s.t }
            if ProcessInfo.processInfo.environment["CR_EYE_ELIX"] != nil {
                print(String(format: "  [their elixir] %.1fs %@ at %d,%d %@ %.1f: now ~%.1f", s.t, how, x, y, name ?? "unnamed", ch, enemyElixir)) }
        }
        // Their buildings flash red and white when hit, and a Tombstone's insides are red: read as clocks (Dec 19: 4 of the
        // 4 false plays). A building is a counted card whose badge showed up just above its spot within 3 s and has not
        // moved for 8+ s (a troop fighting at the bridge stands still 2-6 s); nothing can be placed on it while it stands, so a "clock" between its badge and its foot is it.
        clockSpots.removeAll { s.t - $0.t > 60 }
        let standing: [(x: Int, top: Int, foot: Int)] = clockSpots.compactMap { p in
            guard let o = still.first(where: { abs($0.x - p.x) < 45 && $0.y - p.y >= -130 && $0.y - p.y <= 10 &&
                    $0.since >= p.t - 0.5 && $0.since <= p.t + 3 && s.t - $0.since >= Brain.knob("CR_EYE_BLD_STILL", 8) && s.t - $0.seen < 1.5 })
            else { return nil }
            return (p.x, o.y - 30, p.y + Int(Brain.knob("CR_EYE_BLD_FOOT", 20))) }
                for c in s.clocks ?? [] where c.enemy == false { blueClocks.append((c.x, c.y, s.t)) }
        blueClocks.removeAll { s.t - $0.t > 1.8 }
        let redNow = (s.clocks ?? []).filter { $0.enemy == true }.map { (x: $0.x, y: $0.y, t: s.t) }
        defer { redTrail.append(contentsOf: redNow) }   // every red one, also those dropped below: a walker's path has gaps otherwise
        for c in s.clocks ?? [] where c.enemy != false {
            if Brain.fakeClockSpot(c, timer: s.timerSec) { continue }   // HUD pieces read as clocks (troop-lab 1.3)
            // my own clock (read blue in the last 1.8 s) read red with no solid red cells: a tint, not their card
            if c.enemy == true && c.fill < Int(Brain.knob("CR_EYE_CLK_MINE_FILL", 5)),
               blueClocks.contains(where: { abs($0.x - c.x) < 60 && abs($0.y - c.y) < 60 }) { continue }
            // where they may place a card: their half, and my half in a lane where my tower is down
            guard c.y < river - 15 || (c.enemy == true && c.y < river + 260 && myTowerDown.contains(lane(of: c.x))) else { continue }
            // the same clock: same spot, seen again within 1.8 s (one missed frame of the saved ~1 fps ones), its fill not
            // started over (a fill that drops from most of the face to a sliver is the next card at that spot)
            // a deploy clock never moves: a red one just ahead of a red one seen under CR_EYE_CLK_MOVER_S (1.8 s) ago, toward
            // my side or across, is that same thing walking (Duo, 2026-12-21: 328,391 -> 306,783 in 15 s, 6 "cards")
            // (no live track by it: a fill that starts over at a clock's own spot is the next card there, counted below)
            let mover = c.enemy == true && Brain.knob("CR_EYE_CLK_MOVER", 1) > 0 && redTrail.contains { p in
                let dt = s.t - p.t, dx = abs(p.x - c.x), dy = c.y - p.y
                return dt > 0 && dt < Brain.knob("CR_EYE_CLK_MOVER_S", 1.8) && dx < 90 && dy >= -30 && dy < 90 }
                && !clockTracks.contains { abs($0.x - c.x) < 45 && abs($0.y - c.y) < 45 && s.t - $0.last < 1.8 }
            if let i = clockTracks.firstIndex(where: { abs($0.x - c.x) < 45 && abs($0.y - c.y) < 45 && s.t - $0.last < 1.8 && !($0.fill >= 40 && c.fill * 3 < $0.fill) }) {
                clockTracks[i].last = s.t; clockTracks[i].fill = c.fill; if c.enemy == true { clockTracks[i].red = true }
            } else if mover {
                if ProcessInfo.processInfo.environment["CR_EYE_CLOCKS"] != nil { print(String(format: "  clock %.1f %d,%d moving: not a card", s.t, c.x, c.y)) }
            } else {
                // a clock with no fill yet counts once a new badge of theirs shows by it: one that stood there before is not new
                let near0 = seen3.contains { s.t - $0.t <= 1.5 && $0.b.contains { abs($0.x - c.x) < Int(Brain.knob("CR_EYE_CLK_NEAR", 50)) && abs($0.y - c.y) < Int(Brain.knob("CR_EYE_CLK_NEAR", 50)) } }
                // back at a building's spot after it hid for a moment: still the building
                let building = clockStatics.contains { abs($0.x - c.x) < 40 && abs($0.y - c.y) < 40 && s.t - $0.last < 8 }
                    // a building of theirs that has stood there 8+ s flashes red and white when it is hit
                    || buildings.contains { abs($0.x - c.x) < Int(Brain.knob("CR_EYE_CLK_BLD", 50)) && abs($0.y - c.y) < Int(Brain.knob("CR_EYE_CLK_BLD", 50)) }
                    // one of their buildings that came from a counted clock (see standing above)
                    || standing.contains { abs($0.x - c.x) < 50 && c.y >= $0.top && c.y <= $0.foot }
                    // a clock already mostly red, first seen where their card was counted under 4 s ago: that card's own
                    // clock seen late, or the red insides of the building it made (a new card there starts mostly white)
                    || (c.enemy == true && c.fill >= 40 && recent.contains { $0.how == "clock" && s.t - $0.t < (flashCounts.contains($0.t) ? 2 : 4) && abs($0.x - c.x) < 60 && abs($0.y - c.y) < 60 })
                    // the same card seen a frame later a little off (the face hid behind its deploy flash)
                    || (c.enemy == true && recent.contains { $0.how == "clock" && s.t - $0.t < 1.5 && abs($0.x - c.x) < 100 && abs($0.y - c.y) < 100 })
                clockTracks.append((c.x, c.y, s.t, s.t, c.enemy == true, near0, building, c.fill, c.flash == true))
                if ProcessInfo.processInfo.environment["CR_EYE_CLOCKS"] != nil { print(String(format: "  clock %.1f %d,%d red %d near0 %d", s.t, c.x, c.y, c.enemy == true ? 1 : 0, near0 ? 1 : 0)) }
            }
        }
        // red ones first: a pale clock next to a red one is that same card's troop, not a second card
        for i in clockTracks.indices.sorted(by: { (clockTracks[$0].red ? 0 : 1) < (clockTracks[$1].red ? 0 : 1) }) where !clockTracks[i].counted {
            let k = clockTracks[i]
            // red: their card. No fill yet (it has only just started): theirs once a new badge of theirs shows by it.
            // a deploy flash on their side is a card landing: no badge needed (one of theirs often stands by already)
            let landed = k.flash && Brain.knob("CR_EYE_FLASH_COUNTS", 1) > 0
                && !placed.values.contains { s.t - $0.t < 2 && abs($0.x - k.x) < 150 && abs($0.y - k.y) < 150 }
                && !recent.contains { s.t - $0.t < 3 && abs($0.x - k.x) < 150 && abs($0.y - k.y) < 150 }
            let troop = landed || !k.near0 && s.t - k.first <= 3 && s.enemies.contains { abs($0.x - k.x) < 100 && abs($0.y - k.y) < 100 }
                && !recent.contains { s.t - $0.t < 3 && abs($0.x - k.x) < 220 && abs($0.y - k.y) < 220 }   // that card's troop, already counted
            guard k.red || troop else { continue }
            clockTracks[i].counted = true
            if k.flash && !k.red { flashCounts.insert(s.t) }   // a flash's own clock shows within ~1 s (Giant 2.9 s after one, 438.3)
            // unnamed: base cost, less the share of unnamed spending that was cut at 0 (never below CR_EYE_CLK_KMIN of it)
            let base = Brain.knob("CR_EYE_CLK_COST", 3)
            let adj = Brain.knob("CR_EYE_CLK_ADAPT", 1) > 0 ? max(Brain.knob("CR_EYE_CLK_KMIN", 0.75), 1 - shortCut / max(unnamedCharged, 12)) : 1
            count(k.x, k.y, Int(base), nil, "clock", charge: base * adj)   // unnamed: a unit (Dec 19 night: their unnamed plays averaged ~2.3-2.7 by what they could earn; Giants, buildings and Fireballs are named and priced on their own)
        }
        for k in clockTracks where k.last - k.first >= 2.5 && k.last == s.t {
            clockStatics.removeAll { abs($0.x - k.x) < 40 && abs($0.y - k.y) < 40 }; clockStatics.append((k.x, k.y, s.t)) }
        clockStatics.removeAll { s.t - $0.last > 8 }
        clockTracks.removeAll { s.t - $0.last > 1.8 }
        redTrail.removeAll { s.t - $0.t > 2 }
        // a Fireball: a flame bigger than any troop's (no troop is that yellow-orange); one per 3 s, and not mine
        // (the last-10-seconds countdown is a big orange number in the middle of the river: not a spell)
        let countdown = (s.timerSec ?? 99) <= 11
        flameRing.append(contentsOf: (s.flames ?? []).filter { $0.size >= 40 }.map { (t: s.t, x: $0.x, y: $0.y) })
        flameRing.removeAll { s.t - $0.t > 1.6 || $0.t > s.t }
        if let f = (s.flames ?? []).first(where: { Double($0.size) >= Brain.knob("CR_EYE_FIRE", 100) &&
                !(countdown && abs($0.x - Int(Layout.midX)) < 90 && abs($0.y - 679) < 90) }), s.t - lastFireball > 3,
           !(placed["Fireball"].map { s.t - $0.t < 3 } ?? false) {
            // Fireball flight rule (troop-lab 1.5, Dec 21 2026, report 13-spells): one big flame alone was ~55-60% right
            // (12 Fireballs counted in 21 matches whose opponent had none). Only a flame that flew counts: one seen in their
            // King zone, or one moving 250+ ref px/s away from their King. Not the crown of a unit of theirs on their half
            // (evo Royal Giant), not by my own drop of the last 0.6 s (the card-name text). `CR_EYE_FIRE_FLY=0` = off.
            let onUnit = f.y < river && s.enemies.contains { abs($0.x - f.x) < 40 && f.y - $0.y >= -20 && f.y - $0.y <= 80 }
            let byMine = placed.values.contains { s.t - $0.t < 0.6 && abs($0.x - f.x) < 100 && abs($0.y - f.y) < 100 }
            if Brain.knob("CR_EYE_FIRE_FLY", 1) <= 0 || (!onUnit && !byMine && Brain.flewFireball(flameRing, t: s.t)) {
                lastFireball = s.t
                count(f.x, f.y, CardDB.elixir("Fireball") > 0 ? CardDB.elixir("Fireball") : 4, "Fireball", "flame")
            } else if !onUnit && !byMine { splashes += 1 }   // a splash, no elixir charge
        }
        // The badge ways below count a card only in a stream with no clocks (old logs, or if the clock reader ever fails);
        // with clocks they just name what a clock counted (a badge seen alone in a fight was the main source of false plays).
        let badgeWays = Brain.knob("CR_EYE_BADGES", clocksSeen ? 0 : 1) > 0

        // a drop = a badge with no badge within 90 px in the last 3 s, on their half (deploy zone), away from
        // every other badge (a badge popping up inside a fight is flicker, not a card), that is still there 0.3-1.2 s
        // later. A swarm is one card. Cost guessed from badge size and count: errs low, so their estimate errs high.
        let all = s.enemies + s.mine
        let fresh = s.enemies.filter { b in b.y < river - 20 &&
            !seen3.contains { $0.b.contains { abs($0.x - b.x) < 90 && abs($0.y - b.y) < 90 } } &&
            !drops.contains { abs($0.x - b.x) < 150 && abs($0.y - b.y) < 150 } &&
            !pending.contains { abs($0.x - b.x) < 150 && abs($0.y - b.y) < 150 } }
        var left = fresh
        while let b = left.first {
            let group = left.filter { abs($0.x - b.x) < 150 && abs($0.y - b.y) < 150 }
            left.removeAll { g in group.contains { $0.x == g.x && $0.y == g.y } }
            let crowded = all.contains { o in !group.contains { $0.x == o.x && $0.y == o.y } && abs(o.x - b.x) < 130 && abs(o.y - b.y) < 130 }
            if !crowded { pending.append((b.x, b.y, s.t, group.map(\.size).max() ?? 0, group.count)) }
        }
        for p in pending where s.t - p.t >= 0.3 && s.enemies.contains(where: { abs($0.x - p.x) < 70 && abs($0.y - p.y) < 70 }) {
            // a goblin or skeleton walking out of their hut or tombstone is not a card
            if buildings.contains(where: { abs($0.x - p.x) < 120 && abs($0.y - p.y) < 120 }) { drops.append((p.x, p.y, s.t)); continue }
            let named = s.enemies.enumerated().first { abs($0.element.x - p.x) < 70 && abs($0.element.y - p.y) < 70 }
                .flatMap { s.enemyKinds?[safe: $0.offset] ?? nil }
            // a named unit costs at least its own card (Skeletons 1, Goblins 2, Knight 3...): exact, or low, never high
            let cost = named.map { CardDB.elixir($0) } ?? (p.size >= 20 ? 5 : (p.n >= 3 ? 4 : 3))
            // the same named card seen again a few seconds later (its badge hid in a fight and came back) is not a new card
            if let n = named, recent.contains(where: { $0.name == n && s.t - $0.t < 8 && abs($0.x - p.x) < 220 && abs($0.y - p.y) < 260 }) {
                drops.append((p.x, p.y, s.t)); continue }
            // the card a clock already counted (its troop walks out a second later): give it the name, count nothing
            if let i = recent.lastIndex(where: { s.t - $0.t < 4 && abs($0.x - p.x) < 220 && abs($0.y - p.y) < 260 && $0.name == nil }) {
                if let n = named {
                    enemyElixir = min(10, max(0, enemyElixir + recharge(recent[i].t, recent[i].how, cost, recent[i].cost)))
                    let cost = recent[i].how == "clock" ? max(cost, recent[i].cost) : cost
                    if ProcessInfo.processInfo.environment["CR_EYE_ELIX"] != nil {
                        print(String(format: "  [their elixir] named the %.1fs card %@: %d -> %d, now ~%.1f", recent[i].t, n, recent[i].cost, cost, enemyElixir)) }
                    recent[i].name = n; recent[i].cost = cost; onName?(recent[i].t, n, s.t) }
                drops.append((p.x, p.y, s.t)); continue }
            if !badgeWays { drops.append((p.x, p.y, s.t)); continue }
            onDrop?(s.t, cost, named, enemyElixir)
            enemyElixir = max(0, enemyElixir - Double(cost)); lastDrop = (cost, s.t, p.x, p.y)
            drops.append((p.x, p.y, s.t)); recent.append((p.x, p.y, s.t, cost, named, "badge"))
            if let n = named { kindDrop[n] = s.t }
            if ProcessInfo.processInfo.environment["CR_EYE_ELIX"] != nil {
                print(String(format: "  [their elixir] %.1fs drop at %d,%d (%d badges, size %d) %@ %d: now ~%.1f", s.t, p.x, p.y, p.n, p.size, named ?? "unnamed", cost, enemyElixir)) }
        }
        // Second way to see a card (elixir review, Dec 19: only 14-57% of their spending was seen, because a card
        // played into a fight or beside their own push is "crowded" above): the count of a NAMED unit kind goes up and
        // stays up for 0.6 s (1 Knight -> 2 Knights, 0 Goblins -> 3). A swarm is one card; a spawner's walkers are not.
        var now: [String: Int] = [:]
        for (i, _) in s.enemies.enumerated() { if let k = s.enemyKinds?[safe: i] ?? nil { now[k, default: 0] += 1 } }
        kindHist.append((s.t, now)); kindHist.removeAll { s.t - $0.t > 4 }
        // (a known spawner in their deck counts too: Bats around a Night Witch that is out of sight for a moment)
        let spawned = Set((Array(now.keys) + theirDeck).compactMap { Brain.spawnOf[CardDB.norm($0)] })
        recent.removeAll { s.t - $0.t > 8 }
        for (k, n) in now where !spawned.contains(CardDB.norm(k)) && s.t - (kindDrop[k] ?? -99) > 2.5 {
            let building = CardDB.get(k)?.type == "Building"
            let last = kindHist.filter { s.t - $0.t <= 0.6 }, before = kindHist.filter { s.t - $0.t > 0.8 }
            guard before.count >= 4, last.count >= 3 else { continue }
            let was = before.map { $0.n[k] ?? 0 }.max() ?? 0
            func recentK(_ k: String, _ was: Int) -> Bool { last.allSatisfy { ($0.n[k] ?? 0) > was } }
            guard recentK(k, was), n > was, !building || (was == 0 && s.t - (kindDrop[k] ?? -99) > 20) else { continue }
            // where: the badge of this kind with no other of its kind near it 1 s ago, else the first one
            let spots = s.enemies.enumerated().filter { (s.enemyKinds?[safe: $0.offset] ?? nil) == k }.map(\.element)
            guard let b = spots.first else { continue }
            kindDrop[k] = s.t
            let cost = CardDB.elixir(k)
            // the same card the badge way already counted (its name often comes 1-5 s later, as the unit walks out):
            // unnamed, it gets its name and the cost is corrected; named the same, nothing more to do
            if let i = recent.lastIndex(where: { abs($0.x - b.x) < 220 && abs($0.y - b.y) < 260 && ($0.name == nil || $0.name == k) }) {
                if recent[i].name == nil {
                    // a name only raises a clock's guessed cost (the troop reader misnames at low levels: a Goblin Cage
                    // read as Skeletons would drop 3 elixir that were really spent)
                    enemyElixir = min(10, max(0, enemyElixir + recharge(recent[i].t, recent[i].how, cost, recent[i].cost)))
                    let cost = recent[i].how == "clock" ? max(cost, recent[i].cost) : cost
                    if ProcessInfo.processInfo.environment["CR_EYE_ELIX"] != nil {
                        print(String(format: "  [their elixir] named the %.1fs card %@: %d -> %d, now ~%.1f", recent[i].t, k, recent[i].cost, cost, enemyElixir)) }
                    recent[i].name = k; recent[i].cost = cost; onName?(recent[i].t, k, s.t)
                }
                continue
            }
            if !badgeWays { continue }
            onDrop?(s.t, cost, k, enemyElixir)
            enemyElixir = max(0, enemyElixir - Double(cost)); lastDrop = (cost, s.t, b.x, b.y)
            drops.append((b.x, b.y, s.t)); recent.append((b.x, b.y, s.t, cost, k, "kind"))
            if ProcessInfo.processInfo.environment["CR_EYE_ELIX"] != nil {
                print(String(format: "  [their elixir] %.1fs %@ count %d -> %d: %d, now ~%.1f", s.t, k, was, n, cost, enemyElixir)) }
        }
        nameDrops(s)
        pending.removeAll { p in s.t - p.t > 1.2 || drops.contains { $0.x == p.x && $0.y == p.y } }
        drops.removeAll { s.t - $0.t > 3 }
        seen3.append((s.t, s.enemies)); seen3.removeAll { s.t - $0.t > 3 }
    }

    /// Way 3 (enemy tracking, Isidro Dec 19 2026: "all enemy troops should be easily trackable"): an unnamed drop (a
    /// deploy clock has no name) takes the name of the troop that walks out of it. Each frame, every named unit of theirs
    /// near the spot (CR_EYE_NAME_R px across, a bit more down: troops walk toward me) votes; a name read on 2 frames
    /// (CR_EYE_NAME_N) within 3 s of the drop (CR_EYE_NAME_S) names it. Not a vote: a unit of that kind that was already
    /// near the spot before the drop (a troop walking past), what one of their known spawners lets out (Night Witch ->
    /// Bats), a red badge on one of my troops (a blue badge right by it), or a kind another drop near it already took.
    private func nameDrops(_ s: GameState) {
        var now: [(x: Int, y: Int, k: String)] = []
        for (i, b) in s.enemies.enumerated() {
            guard let k = s.enemyKinds?[safe: i] ?? nil, CardDB.get(k) != nil, !CardDB.isSpell(k) else { continue }
            // (no size limit here: a troop by a red deploy clock with its health bar reads 20-40 big, 18-08-40 t95.5)
            if s.mine.contains(where: { abs($0.x - b.x) < 40 && abs($0.y - b.y) < 40 }) { continue }
            now.append((b.x, b.y, k))
        }
        namedHist.removeAll { s.t - $0.t > 4 }
        defer { namedHist += now.map { (s.t, $0.x, $0.y, $0.k) } }
        let win = Brain.knob("CR_EYE_NAME_S", 3), r = Int(Brain.knob("CR_EYE_NAME_R", 130)), need = Int(Brain.knob("CR_EYE_NAME_N", 2))
        nameVotes = nameVotes.filter { s.t - $0.key <= win + 0.5 }
        // spawned units are not cards once their spawner is known (in their deck, or seen this frame)
        let spawners = Set(theirDeck.map(CardDB.norm) + now.map { CardDB.norm($0.k) })
        let spawned = Set(spawners.compactMap { Brain.spawnOf[$0] })
        for i in recent.indices where recent[i].name == nil && s.t - recent[i].t <= win {
            let d = recent[i]
            var kinds = Set<String>()
            for u in now where abs(u.x - d.x) < r && u.y - d.y < r + 60 && d.y - u.y < r && !spawned.contains(CardDB.norm(u.k)) {
                // a unit of this kind was near the spot before the drop: a troop walking past, not this card
                if namedHist.contains(where: { $0.k == u.k && $0.t < d.t - 0.2 && abs($0.x - d.x) < r + 40 && abs($0.y - d.y) < r + 60 }) { continue }
                // another drop near here already has this name: its troop
                if recent.contains(where: { $0.name == u.k && abs($0.t - d.t) < 8 && abs($0.x - d.x) < 220 && abs($0.y - d.y) < 260 }) { continue }
                kinds.insert(u.k)
            }
            guard !kinds.isEmpty else { continue }
            for k in kinds { nameVotes[d.t, default: [:]][k, default: 0] += 1 }
            guard let best = nameVotes[d.t]!.filter({ $0.value >= need })
                .max(by: { ($0.value, CardDB.elixir($0.key)) < ($1.value, CardDB.elixir($1.key)) })?.key else { continue }
            // a name only raises a clock's guessed cost (a misnamed cheap card would drop elixir that was really spent)
            enemyElixir = min(10, max(0, enemyElixir + recharge(d.t, d.how, CardDB.elixir(best), d.cost)))
            let cost = d.how == "clock" ? max(CardDB.elixir(best), d.cost) : CardDB.elixir(best)
            if ProcessInfo.processInfo.environment["CR_EYE_ELIX"] != nil {
                print(String(format: "  [their elixir] named the %.1fs card %@ (walked out, %.1f s later): %d -> %d, now ~%.1f", d.t, best, s.t - d.t, d.cost, cost, enemyElixir)) }
            recent[i].name = best; recent[i].cost = cost; kindDrop[best] = s.t; nameVotes[d.t] = nil
            onName?(d.t, best, s.t)
        }
    }

    // --- my King (king-activation, arena tactics Dec 19): asleep until it loses HP; a bait at its corner wakes it
    private var kingHP0: Int? = nil
    private(set) var kingHit = false
    private var baitAt: (x: Int, y: Int, t: Double)? = nil
    // my plays this match as the BRAIN saw them leave the hand (live: HANDS' notePlayed too): card, rule, lane, time
    private(set) var myPlays: [(card: String, rule: String, lane: String, t: Double)] = []
    private var asked: [String: (rule: String, x: Int, t: Double)] = [:]   // last suggestion per card (norm name)
    // finish-sanity: lanes whose low HP number came from a sudden drop (rubble read as HP), the time a finishing spell
    // left my hand per lane, and lanes where one finishing spell did not drop the tower
    private var finishRubble: Set<String> = [], finishTried: [String: Double] = [:], finishFailed: Set<String> = []
    private var hpSeenT: [String: Double] = [:]
    func noteMine(_ card: String, _ rule: String, _ x: Int, _ t: Double) {
        let ln = lane(of: x)
        if myPlays.contains(where: { $0.card == card && abs($0.t - t) < 2 }) { return }
        myPlays.append((card, rule, ln, t))
        supportNoteMine(card, rule, x, t)   // support-follow (SupportSpot.swift): my drop, followed live
        spellHeld[card] = nil
        if rule == "arrows-finish" || rule == "fireball-finish" { finishTried[ln] = t }
    }
    // fireball-use: when each big spell came into my hand (it sits there blocking a slot otherwise)
    private var spellHeld: [String: Double] = [:]
    /// A big spell: 4+ elixir with damage (Fireball, Poison, Rocket), not one that IS the attack (Goblin Barrel).
    static func bigSpells(_ h: [String]) -> [String] {
        h.filter { c in guard let r = CardDB.get(c), r.type == "Spell", r.elixir >= 4, r.damage != nil else { return false }
            return CardDB.towerSpells([c]).isEmpty }
    }
    /// fireball-use: the best spot for a big spell on the named enemy units that `ok` lets through, and what it hits
    /// there: worth = for each unit its share of its card's elixir times the part of its HP the spell takes (Archers
    /// 1.5 each, Musketeer 3.8 of 4, a Giant 0.8 of 5), my spell at its level against their likely level (spellShare:
    /// their King ~2 above mine; Dec 20 2026), equal level only when no level is known. A one-unit
    /// card read as several spots counts once. tower: a tower of theirs the spell also hits.
    func bigSpellTarget(_ sp: String, _ s: GameState, _ ok: (Blob) -> Bool) -> (x: Int, y: Int, worth: Double, units: Int, names: [String], tower: String?)? {
        guard let r = CardDB.get(sp), let dmg = r.damage else { return nil }
        let rad = (r.radius ?? 2.5) + 0.3
        let us: [(x: Int, y: Int, k: String, w: Double, single: Bool)] = s.enemies.filter(ok).compactMap { b in
            guard let k = kindOf(b), let c = CardDB.get(k), c.type != "Spell" else { return nil }
            let n = max(1, c.count ?? 1)
            let share = spellShare(sp, on: k) ?? Double(dmg) / Double(max(1, c.hp ?? 1))
            return (b.x, b.y + Arena.badgeToFeet, k, Double(c.elixir) / Double(n) * min(1, share), n == 1)
        }
        var best: (x: Int, y: Int, worth: Double, units: Int, names: [String], tower: String?)? = nil
        for u in us {
            let hit = us.filter { Arena.tiles($0.x, $0.y, u.x, u.y) <= rad }
            let cx = hit.map(\.x).reduce(0, +) / hit.count, cy = hit.map(\.y).reduce(0, +) / hit.count
            let inR = us.filter { Arena.tiles($0.x, $0.y, cx, cy) <= rad }
            var seen = Set<String>(), worth = 0.0, n = 0
            for h in inR { if h.single { if !seen.insert(CardDB.norm(h.k)).inserted { continue } }; worth += h.w; n += 1 }
            let tower = ["left", "right"].first { ln in !enemyTowerDown.contains(ln) && Arena.tiles(Arena.theirTower(ln).x, Arena.theirTower(ln).y, cx, cy) <= rad + 1.5 }
            if best == nil || worth + (tower == nil ? 0 : 1) > best!.worth + (best!.tower == nil ? 0 : 1) {
                best = (cx, cy, worth, n, Array(Set(inR.map(\.k))).sorted(), tower)
            }
        }
        return best
    }
    /// the last time a bait-king-centre bait of mine went down in this lane
    func lastBait(_ ln: String) -> Double { myPlays.last { $0.rule == "bait-king-centre" && $0.lane == ln }?.t ?? -99 }
    /// Spells that only hit ground troops: never at a pack with a flyer in it.
    static func groundOnlySpell(_ c: String) -> Bool { ["thelog", "barbarianbarrel", "earthquake"].contains(CardDB.norm(c)) }
    /// Troops that jump the river anywhere and land ~1 s sooner than walkers: a threat from badge y 560.
    /// Units a building of theirs keeps making (folded names): not cards when they walk out.
    static let spawnOf: [String: String] = ["goblinhut": "speargoblins", "tombstone": "skeletons", "furnace": "firespirit",
                                            "barbarianhut": "barbarians", "goblincage": "goblinbrawler",
                                            "nightwitch": "bats"]   // Night Witch lets out Bats (18-08-40: Bats read for 30 s)
    /// A tuning number from the environment (for tools/elixir-truth.py's search), else the default.
    /// A setting: the environment (read once at launch), else this match's tuning snapshot, else the default.
    /// Review Dec 20 2026 A3: this decoded data/tuning.json on EVERY call (153 µs x ~117 call sites a frame), and
    /// auto-tune could rewrite the file mid-match, so one match mixed settings. Now one snapshot per battle.
    static let launchEnv = ProcessInfo.processInfo.environment
    /// Fixed spots where a "clock" of theirs is a HUD piece, not a card (troop-lab 1.3a, Dec 21 2026, report 22-false-red-clocks:
    /// ~28% of counted enemy clocks were not cards; these masks remove ~1.4 a match at ~100% precision): the crown counter
    /// (793,507; alone 73 hits in 69 of 80 matches, 10 of 10 false), the emote/Enemy banner (top left), the x2 elixir icon,
    /// a "clock" with 75+ coloured cells (bigger than any face), and the last-10-s countdown numbers over the river centre.
    /// `CR_EYE_CLK_MASK=0` turns it off. Reference px of the Mac mirror layout.
    static func fakeClockSpot(_ c: Clock, timer: Int?) -> Bool {
        guard knob("CR_EYE_CLK_MASK", 1) > 0 else { return false }
        if abs(c.x - 793) <= 30 && abs(c.y - 507) <= 25 { return true }            // crown counter
        if c.y <= 215 && c.x >= 250 && c.x <= 360 { return true }                   // emote / banner
        if abs(c.x - 773) <= 12 && abs(c.y - 210) <= 12 { return true }            // x2 icon
        if c.fill >= 75 { return true }                                             // too much colour for a face
        if let t = timer, t <= 11, abs(c.x - 482) <= 90, c.y >= 560, c.y <= 720 { return true }   // countdown numbers
        return false
    }
    static func fakeClockChecks() -> [(Bool, String)] {
        let C = { (x: Int, y: Int, fill: Int) in Clock(x: x, y: y, enemy: true, fill: fill) }
        return [(fakeClockSpot(C(795, 507, 20), timer: 100), "1.3 crown counter clock kept"),
                (fakeClockSpot(C(300, 200, 20), timer: 100), "1.3 emote clock kept"),
                (fakeClockSpot(C(775, 212, 20), timer: 100), "1.3 x2 icon clock kept"),
                (fakeClockSpot(C(480, 400, 80), timer: 100), "1.3 fill 80 clock kept"),
                (fakeClockSpot(C(480, 640, 20), timer: 8), "1.3 countdown clock kept"),
                (!fakeClockSpot(C(480, 640, 20), timer: 60), "1.3 river-centre clock dropped before the countdown"),
                (!fakeClockSpot(C(300, 420, 30), timer: 100), "1.3 a real clock by their left tower dropped")]
    }

    /// The flame ring shows a flying Fireball (troop-lab 1.5): a flame in their King zone (|x-482| < CR_EYE_FIRE_KZ, y < 340),
    /// or two flames <= 0.7 s apart moving CR_EYE_FIRE_V+ ref px/s with the later one farther from their King (482,230).
    static func flewFireball(_ ring: [(t: Double, x: Int, y: Int)], t: Double) -> Bool {
        let kz = knob("CR_EYE_FIRE_KZ", 120), v = knob("CR_EYE_FIRE_V", 250)
        if ring.contains(where: { $0.t <= t && Double(abs($0.x - 482)) < kz && $0.y < 340 }) { return true }
        func dk(_ p: (t: Double, x: Int, y: Int)) -> Double { hypot(Double(p.x - 482), Double(p.y - 230)) }
        for a in ring { for b in ring where b.t > a.t && b.t - a.t <= 0.7 {
            let d = hypot(Double(b.x - a.x), Double(b.y - a.y))
            if d / (b.t - a.t) >= v && dk(b) > dk(a) { return true }
        }}
        return false
    }
    static func fireballChecks() -> [(Bool, String)] {
        [(flewFireball([(0.0, 480, 300), (0.5, 400, 700)], t: 0.6), "1.5 Fireball from their King zone not counted"),
         (flewFireball([(0.0, 450, 450), (0.3, 420, 600)], t: 0.4), "1.5 flying Fireball (500 px/s away from their King) not counted"),
         (!flewFireball([(0.0, 300, 800), (0.4, 302, 801), (0.8, 300, 800)], t: 0.9), "1.5 still flame counted as a Fireball"),
         (!flewFireball([(0.0, 420, 600), (0.3, 450, 450)], t: 0.4), "1.5 flame flying toward their King counted")]
    }

    static func knob(_ k: String, _ d: Double) -> Double { launchEnv[k].flatMap(Double.init) ?? Tuning.current.knobs[k] ?? d }
    static func jumper(_ c: String?) -> Bool { c.map { ["hogrider", "royalhogs", "ramrider"].contains(CardDB.norm($0)) } ?? false }

    /// HANDS tells the BRAIN what it played and where.
    private(set) var placed: [String: (x: Int, y: Int, t: Double)] = [:]
    var supMem = SupportMemory()   // support-follow (SupportSpot.swift): my troops followed live, the last spot asked per card
    private var giantStart: (x: Int, y: Int, t: Double)? = nil
    var tankPushT = -99.0, tankSeenT = -99.0                // tank-support: when my push tank went down / was last seen
    var swarmNearTank: (card: String, t: Double)? = nil
    private(set) var tankKilledBy: [String] = []           // swarms that killed my tank this match
    private(set) var giantName = "Giant"            // my win condition being followed
    func notePlayed(_ card: String, _ x: Int, _ y: Int, t: Double) {
        placed[card] = (x, y, t)
        if !CardDB.isSpell(card) { noteDrop(x, y, t) }
        if let g = shown, g.card == card { noteMine(card, g.rule, x, t) }
    }
    /// Cards that left my hand between two reads. A card counts as played when it left its slot and is nowhere in the
    /// new hand, or shows again only in a slot that was "empty"/"?" before (a fresh draw read as the same name: Duo
    /// 104916 at 135.2 s, Musketeer played from slot 3 and slot 2 then read "Musketeer"). A card that only swapped
    /// slots with another named card is a misread, not a play.
    static func leftHand(_ ph: [String], _ h: [String]) -> [String] {
        guard ph.count == 4, h.count == 4 else { return [] }
        var out: [String] = []
        for (i, c) in ph.enumerated() where c != "empty" && c != "?" && h[i] != c && !out.contains(c) {
            let stays = h.indices.contains { j in h[j] == c && ph[j] != "empty" && ph[j] != "?" }
            if !stays { out.append(c) }
        }
        return out
    }

    func lane(of x: Int) -> String { x < Int(Layout.midX) ? "left" : "right" }

    func reset() { applyRules(); ghostSeen = []; ghosts = []; ghostT0 = nil; hist = []; still = []; buildings = []; giant = nil; giantStart = nil; placed = [:]; shown = nil; cand = nil; prev = nil; lastHP = [:]; missing = [:]; missingSince = [:]; enemyTowerDown = []; myTowerDown = []; hurtUntil = [:]; plan = .normal; planLog = []; comebackChances = 0; comebackTaken = 0; lastChance = -100; kindFrames = [:]; impossibleDrops = 0; punishedDrop = -1; kindSpots = [:]; theirDeck = []; holdFor = nil
        enemyElixir = 5; elixT = nil; overtime = false; lastTimer = nil; seen3 = []; drops = []; pending = []; lastDrop = nil; redTrail = []; untrustedPushT = -99; enemyRing = []
        clockTracks = []; clockStatics = []; clockSpots = []; flashCounts = []; fullSince = nil; unnamedCharged = 0; shortCut = 0; charged = [:]; lastFireball = -99; flameRing = []; splashes = 0; clocksSeen = false; recent = []; kindHist = []; kindDrop = [:]
        namedHist = []; nameVotes = [:]; blueClocks = []
        theirPlays = []; knownExtra = []; knownN = 0; cycleNote = ""
        kingHP0 = nil; kingHit = false; baitAt = nil; vmem = ValueMemory(); collecting = false; vCands = []
        myPlays = []; asked = [:]; finishRubble = []; finishTried = [:]; finishFailed = []; hpSeenT = [:]; spellHeld = [:]; budget = nil; mineSeenT = [:]
        hurtLow = [:]; hurtPrev = [:]; hurtLowT = [:]; hurtPend = [:]; cheap = nil
        leadNotes = []; supportNotes = []; supportCut = [:]; tankKilledBy = []; tankSeenT = -99; tankPushT = -99; swarmNearTank = nil
        supMem = SupportMemory()   // support-follow (SupportSpot.swift)
    }

    private func track(_ key: String, _ v: Int?, _ t: Double) {
        if let v {
            if key.hasPrefix("my") {
                let ln = key.contains("Left") ? "left" : "right"
                if off.contains("hurt-sanity") {
                    if let old = lastHP[key], v < old { hurtUntil[ln] = t + 4 }
                } else {
                    // hurt-sanity (drain review Dec 20, 51 iPhone 12 matches after 11:23: 217 of 758 drops in my tower's
                    // number were misreads, and each one opened the lane for 4 s: never "answered", defence-budget's "hurt"
                    // pass, the costly counters). The misreads seen: a high number (4305-5551, the King's) and runs of
                    // 2-3.5 s reading 750 or 550 on a full 1750 tower (11-24-41, 11-31-38). A tower never heals, so:
                    //  - a number at or above the lowest one confirmed is no hit (a flicker back up, a high misread);
                    //  - a drop a real attack can make (CR_EYE_HURT_JUMP, 450 HP, or 600 HP a second since the low was
                    //    last read) is a hit once two reads in a row are under the low;
                    //  - a bigger drop (1750 -> 750 in one frame) is a hit only if it is still there after
                    //    CR_EYE_HURT_HOLD_S (5) s with no read back at the low (the misread runs last 2-3.5 s).
                    if let low = hurtLow[key] {
                        if v >= low { hurtPend[key] = nil; if v == low { hurtLowT[key] = t } }
                        else if let pd = hurtPend[key] {
                            if t - pd >= Brain.knob("CR_EYE_HURT_HOLD_S", 5) { hurtUntil[ln] = t + 4; hurtLow[key] = v; hurtLowT[key] = t; hurtPend[key] = nil }
                        } else {
                            let since = max(0.2, t - (hurtLowT[key] ?? t))
                            if Double(low - v) <= max(Brain.knob("CR_EYE_HURT_JUMP", 450), Brain.knob("CR_EYE_HURT_RATE", 600) * since) {
                                if let p = hurtPrev[key], p.v < low, t - p.t < 1.5 { hurtUntil[ln] = t + 4; hurtLow[key] = v; hurtLowT[key] = t }
                            } else { hurtPend[key] = t }
                        }
                    } else if let p = hurtPrev[key], abs(p.v - v) * 20 <= max(p.v, v), t - p.t < 1.5 { hurtLow[key] = max(p.v, v); hurtLowT[key] = t }
                    hurtPrev[key] = (v, t)
                }
            }
            // finish-sanity (Duo 2026-12-19_221755: their right tower read 1136, then 34 0.3 s later and 38 for a minute:
            // the rubble of a fallen tower read as HP, and arrows-finish threw Arrows at it twice): a number of 60 or less
            // right after 700+ (within 1.2 s) is a misread, never a tower to finish. A reading of 100+ clears it.
            if key.hasPrefix("enemy") {
                let ln = key.contains("Left") ? "left" : "right"
                if let old = lastHP[key], old >= 700, v <= 60, t - (hpSeenT[key] ?? -99) <= 1.2 { finishRubble.insert(ln) }
                else if v >= 100 { finishRubble.remove(ln) }
                hpSeenT[key] = t
            }
            lastHP[key] = v; missing[key] = 0; missingSince[key] = nil
            // a tower whose HP reads again is standing: its number was only hidden (Dec 19 2026, 16-25-16: their left
            // tower at 584 HP was marked down after its number was covered, and the Goblin Barrel went to their King)
            if v > 0 { let lane = key.contains("Left") ? "left" : "right"
                if key.hasPrefix("enemy") { enemyTowerDown.remove(lane) } else { myTowerDown.remove(lane) } }
        } else if let old = lastHP[key] {
            missing[key, default: 0] += 1
            if missingSince[key] == nil { missingSince[key] = t }
            let gone = t - missingSince[key]!
            // A tower whose number vanished after being low (or vanished for a long time) is down. By time, not frames:
            // an emote or a troop over a full tower hid its number ~5 s (16-25-16) and it was taken as down.
            if (old < 500 && gone >= 0.8) || (old < 1500 && gone >= 3) || gone >= 20 {
                let lane = key.contains("Left") ? "left" : "right"
                if key.hasPrefix("enemy") { enemyTowerDown.insert(lane) } else { myTowerDown.insert(lane) }
            }
        }
    }

    static func laneX(_ lane: String) -> Int { lane == "left" ? Int(Layout.leftLaneX) : Int(Layout.rightLaneX) }

    // value engine (Value.swift): while `collecting`, every suggestion a rule makes is kept as a candidate and the rule
    // chain goes on as if it had failed; raw() then scores them all. vmem: the match memory (style, towers, spots).
    var vmem = ValueMemory()
    var collecting = false
    var vCands: [Suggestion] = []
    func emit(_ g: Suggestion) -> Suggestion? { if collecting { vCands.append(g); return nil }; return g }

    func openCapped(_ card: String) -> Bool {
        guard !off.contains("open-cap"), let st = now, st.t - battleStartT < Brain.knob("CR_EYE_OPEN_S", 5), lastDrop == nil else { return false }
        return myPlays.filter({ $0.t >= battleStartT }).map({ Brain.cost($0.card) }).reduce(0, +) + Brain.cost(card) > Int(Brain.knob("CR_EYE_OPEN_SPEND", 4))
    }
    func play(_ card: String, _ x: Int, _ y: Int, _ spot: String, _ rule: String, _ why: String) -> Suggestion? {
        if off.contains(rule) { return nil }      // switched off in Clash Hands' Rules panel: try the next rule
        // open-cap (Isidro, Dec 21 2026, "Yes, fix all 4 (Recommended)"; Duo 2026-12-21_154033 spent 11 elixir in its first
        // 2.5 s on troops of its own read as theirs): in the first CR_EYE_OPEN_S (5) s of a battle, before any play of
        // theirs is counted, at most CR_EYE_OPEN_SPEND (4) elixir goes down
        if openCapped(card) { return nil }
        // defence-budget (budgetFor): while it is set for the lane being defended, a defence goes down only through an
        // exception; else no card (the lane's wait then says "held: <card> already defending <lane>")
        // cheap-push (set per lane in the rule chain): no defence card worth more than the push + 1 while my tower handles it
        if let c = cheap, Value.defenceRules.contains(rule), rule != "guard-open-lane",
           !(c.eta != nil && rule == "tank-in-front"),   // a tank going in front is placed before they arrive
           c.idle || Double(Brain.cost(card)) > c.worth + Brain.knob("CR_EYE_CHEAP_SLACK", 1) {
            cheap?.blocked = true
            if ProcessInfo.processInfo.environment["CR_EYE_CHEAP_LOG"] != nil {
                print(String(format: "%6.1fs  CHEAP-HOLD %@ %@ (%d) on %@: worth %.1f, tower takes %.0f alone", now?.t ?? 0, rule, card, Brain.cost(card), c.lane, c.worth, c.dmg)) }
            return nil
        }
        if let b = budget, Value.defenceRules.contains(rule), rule != "guard-open-lane" {
            if let pass = b.open ?? budgetCardPass(card, b, rule: rule) {
                budgetLog(String(format: "BUDGET-PASS %@ %@ %@ (%@ lane; last %@ %.1f s ago)", pass, rule, card, b.lane, b.last, (now?.t ?? 0) - b.lastT))
            } else {
                budget?.blocked = true
                budgetLog(String(format: "BUDGET-HOLD %@ %@ (%@ lane; %@ went down %.1f s ago)", rule, card, b.lane, b.last, (now?.t ?? 0) - b.lastT))
                return nil
            }
        }
        // keep-a-defender (Dec 19, match 15-24-43: with my right tower down it pushed at 0:31 and 0:25, then the open lane
        // let Skeletons, Goblins and Archers onto my King): while one of my towers is down, an attack must leave 3
        // elixir for the next defender.
        let attackRule = ["pocket-push", "pocket-support", "counter-push", "air-behind-giant", "hut-kill", "no-cap-giant", "giant-push", "no-cap-heavy", "punish-low", "untrusted-push", "comeback-push", "push-open-lane", "x2-counter-push", "tank-support", "punish"].contains(rule)
        // tank-support, cut losses: their counter is on my tank in that lane and I could not back it: no more cards after it
        // there for CR_EYE_CUT_S (6) s (below 9 elixir); the defence takes their counter-push
        if !off.contains("tank-support"), attackRule, let until = supportCut[lane(of: x)], (now?.t ?? 0) < until, (now?.elixir ?? 0) < 9 { return nil }
        // tank-support: a tank push (by role: Giant, Mega Knight, Golem...) starts only with one support for it affordable
        // within 3 s (their likely hand, and swarms that killed my tank this match, pick which). Never at 9+ (no sitting at 10).
        if !off.contains("tank-support"), ["giant-push", "counter-push", "push-open-lane", "x2-counter-push", "punish", "comeback-push"].contains(rule),
           Brain.pushTank(card), let st = now, (st.elixir ?? 0) < 9 {
            let r = supportReady(card, st)
            if !r.ok {
                do {
                    oppNote(String(format: "%6.1fs  SUPPORT-GATE held %@ [%@] at elixir %d: %@", st.t, card, rule, st.elixir ?? 0, r.why)) }
                return nil
            }
        }
        // x2-ahead-defend: ahead on crowns in overtime, the next tower ends the match: no attacks, no spells on towers
        // (a tower spell that finishes one still goes: arrows-finish)
        if overtimeAhead(), attackRule || ["barrel-with-push", "barrel-tower", "fireball-cycle"].contains(rule) { return nil }
        if let hf = holdFor, card == hf.card, attackRule, (now?.elixir ?? 0) < 9, !off.contains("hold-counter") { return nil }
        // counter-push only in double elixir (review Dec 20 2026 B8: its A/B trial went 3-7 on vs 7-2 off; x2-counter-push
        // stays). CR_EYE_COUNTERPUSH_SINGLE=1 brings the single-elixir one back.
        if rule == "counter-push", !doubleElixir, Brain.knob("CR_EYE_COUNTERPUSH_SINGLE", 0) < 0.5 { return nil }
        if !myTowerDown.isEmpty, ["pocket-push", "pocket-support", "counter-push", "air-behind-giant", "hut-kill", "punish-low", "untrusted-push", "barrel-with-push", "push-open-lane", "x2-counter-push", "giant-push", "fireball-cycle"].contains(rule),
           (now?.elixir ?? 0) - Brain.cost(card) < 3, !off.contains("keep-a-defender") { return nil }
        // tank-reserve (Isidro, Dec 19 2026: "Fix it here", after board match 18-08-40: it spent Arrows and cheap cycles,
        // then sat at 0-3 elixir for ~190 frames while their Giant and Elixir Golem took all three towers): once their deck
        // shows a tank, a play that is not a defence must leave enough elixir for my cheapest tank answer (Tesla 4).
        // At 9+ elixir it may still spend (never sit at 10).
        // known-decks: a tank an earlier match with the same cards showed counts before it is seen here.
        // tank-cycle: while every tank of theirs was played in their last 2 plays it sits at the back of their cycle and
        // cannot come yet: no reserve for it.
        // Review Dec 20 2026 A4: it had none of elixir-reserve's exemptions, so it refused escort-first and the Arrows
        // defences, finishing spells and comeback pushes (69 of 257 comeback chances played; 84 frames "save" with an
        // enemy tower at <= 40 HP and Arrows ready). Now one shared list (Brain.reserveExempt) for both reserves, and only
        // ground tanks count: Balloon / Lava Hound / Hog / Ram / Ram Rider need a different answer, which answerReserve keeps.
        if !rule.hasPrefix("defend"), !Value.defenceRules.contains(rule), !Brain.reserveExempt.contains(rule),
           !["react-at-drop"].contains(rule), !off.contains("tank-reserve") {
            let theirTanks = theirDeckKnown.filter { Brain.tanks.contains(CardDB.norm($0)) && !Brain.notGroundTanks.contains(CardDB.norm($0)) }
            // (the tank they just played must be gone from the field: one still walking at me needs the answer)
            let tankOut = now.map { st in st.enemies.contains { b in b.size >= 15 || (kindOf(b).map { Brain.tanks.contains(CardDB.norm($0)) } ?? false) } } ?? true
            let away = !off.contains("tank-cycle") && !theirTanks.isEmpty && !tankOut && theirTanks.allSatisfy { cardAway($0, now?.t ?? 0) }
            if !theirTanks.isEmpty, !away {
                let answers = CardDB.buildings(myDeck) + CardDB.tankKillers(myDeck) + CardDB.miniTanks(myDeck)
                let keep = min(answers.map { Brain.cost($0) }.min() ?? 0, 4)
                let e = now?.elixir ?? 0
                if keep > 0, e < 9, e - Brain.cost(card) < keep, !answers.contains(card) { return nil }
            }
        }
        // elixir-reserve (Isidro, Dec 20 2026: "it basically ignores enemy troops.." / "we need WINS"; 6 iPhone 12 matches
        // 10-49..11-05: 672 of 765 "Attacker ... but" waits came at 0-2 elixir): a play that is not a defence must leave
        // the cheapest real answer to what they can play next (answerReserve). It may spend below that only when they
        // are low (their trusted guess CR_EYE_RESERVE_THEM_LOW, 3, or less), as a counter-push off a defence that just
        // held, at 9+ elixir (never sit at 10), or for a crown (finishing spells, race, comeback plan).
        if !off.contains("elixir-reserve"), !Value.defenceRules.contains(rule),
           !Brain.reserveExempt.contains(rule),
           !(rule == "punish" && !off.contains("punish") && now.map({ punishWindow($0) != nil }) == true), let st = now {
            let e = st.elixir ?? 0, keep = answerReserve()
            let themLow = elixirTrusted && enemyElixir <= Brain.knob("CR_EYE_RESERVE_THEM_LOW", 3)
            let held = ["counter-push", "x2-counter-push", "push-open-lane"].contains(rule)
                && !st.enemies.contains { $0.y > Int(Layout.riverY) - 50 }
                && myPlays.contains { Value.defenceRules.contains($0.rule) && st.t - $0.t >= 0 && st.t - $0.t < Brain.knob("CR_EYE_RESERVE_HELD_S", 10) }
                && !hurtUntil.values.contains { $0 > st.t }
            if e - Brain.cost(card) < keep.n, Double(e) < Brain.knob("CR_EYE_RESERVE_FULL", 9), !themLow, !held {
                if ProcessInfo.processInfo.environment["CR_EYE_RESERVE_LOG"] != nil {
                    print(String(format: "%6.1fs  RESERVE-HELD %@ %@ (%d): elixir %d, keep %d for %@; they ~%.1f", st.t, rule, card, Brain.cost(card), e, keep.n, keep.why, enemyElixir)) }
                return nil
            }
        }
        // >>> support-follow (SupportSpot.swift; Isidro, Dec 20 2026: "i feel as the bot keeps placing certain troops in the
        // same place, like the musketeer behind the tower, etc. even though it might be needed closer to a pekka it just
        // placed"): EVERY support drop (a shooter backing a fight, whatever rule asked) gets its spot from supportSpot():
        // behind my fighting troop, else where it and my tower both hit the attacker; nil = the rule's spot as before.
        if let g = supportRoute(card, x, y, spot, rule, why) { return emit(g) }
        // <<< support-follow
        var x = x, y = y, spot = spot
        // deploy-bounds (Isidro, Dec 19 2026: "measure boundaries based off box placement, how far left, right, top and
        // down a troop can go, (except for spells lol"): a troop or building only lands where the game lets it: inside
        // the arena's side walls, below the river on my half, above my bottom wall; past the river only into the pocket
        // of a lane whose tower is down. Spells may go anywhere.
        if !CardDB.isSpell(card) {
            let a = Layout.arena, m = 18
            x = min(max(x, Int(a.minX) + m), Int(a.maxX) - m)
            y = min(y, Int(a.maxY) - m)
            let pocketOpen = enemyTowerDown.contains(lane(of: x))
            let top = pocketOpen ? 400 : Int(Layout.riverY) + 35
            y = max(y, top)
            // bait-king-centre (Isidro, Dec 19 2026: "It csn be in the middle sowcially if to attract enemy troops to fire on
            // bith but not the top, top can be killed by the other side to easily"): a defending troop never stands in the
            // top middle (between the lanes, above y 860); it goes low, by my King's corner on that side, where both
            // towers and the King fire.
            // no-top-middle (Isidro, Dec 20 2026, Duo match 103435: "the placement is still bad. just goes dead center"):
            // no troop or building of mine is ever dropped in the top middle (x ~380-585 above y 900), whatever rule asked:
            // it goes back into its lane (the lane line +/-30 px) at the same depth. The middle is for the LOW King spots
            // only (y 930+). Royal Hogs' 2-and-2 split at the river stays (an attack that is meant to split).
            // (a defensive building keeps its pull spot 4 tiles below the river, Arena.buildingSpot: it stays put and turns a
            // Hog or Giant into both towers' range; the selftest checks Cannon at 447,804. Neither phone deck has one.)
            if !off.contains("no-top-middle"), Value.topMiddle(x, y), CardDB.norm(card) != "royalhogs", CardDB.buildings([card]).isEmpty {
                let ln = lane(of: x), lx = Brain.laneX(ln)
                x = lx + min(max(x - lx, -30), 30)
                spot += " (moved into the \(ln) lane: never the top middle)"
            }
            if CardDB.isTroop(card), Value.defenceRules.contains(rule) || rule == "race-push", Value.topMiddle(x, y), !off.contains("bait-king-centre") {
                let b = Value.baitSpots(lane(of: x), building: false)[0]
                x = b.x; y = b.y; spot = "low by my King, \(lane(of: x)) side (not the top middle)"
            }
            // vary-spots: not the same spot as this card's last drops (Value.swift)
            if let v = varySpot(card, x, y, rule: rule, top: top) { x = v.x; y = v.y; spot += v.note }
            // deploy-lead: not where their front troop reaches it while it loads (see leadSpot)
            if !off.contains("deploy-lead"), CardDB.isTroop(card), let st = now,
               (Value.defenceRules.contains(rule) && !["defend-king-bait", "bait-king-centre", "defend-land-on"].contains(rule))
                || ["air-behind-giant", "tank-support", "counter-push", "x2-counter-push", "push-open-lane", "punish"].contains(rule)
                // race-push: only its "delay theirs" drop; a card that speeds my push stays with the push (moved home it
                // no longer speeds it, and racePush then waits at 10: open-loop replay 06-32-20 at 607.3 s)
                || (rule == "race-push" && spot.contains("delay")),
               let L = leadSpot(card, x, y, rule, st) { x = L.x; y = L.y; spot += L.note }
        }
        // their-king-safe (arena tactics, Dec 19): while both their towers stand, no spell lands near their King. A King
        // that is hit wakes up and shoots for the rest of the match. Slide the spot off it; if the spell would then
        // miss what it was aimed at, hold it.
        if CardDB.isSpell(card) && enemyTowerDown.isEmpty && !off.contains("their-king-safe") {
            let k = Arena.theirKing
            if Arena.rolls(card) {
                if Arena.rollWakesKing(x, y) {
                    return emit(Suggestion(action: "wait", rule: "their-king-safe", reason: "\(card) here would roll into their King and wake it: hold it."))
                }
            } else {
                let keep = Arena.kingKeepOut(card), d = Arena.tiles(x, y, k.x, k.y)
                if d < keep {
                    // radius = keep-out - 2: moved by under ~half its radius, the spell still covers its target
                    if keep - d > (keep - 2) * 0.5 || d < 0.01 {
                        return emit(Suggestion(action: "wait", rule: "their-king-safe", reason: "\(card) there would hit their King and wake it: hold it."))
                    }
                    let f = keep / d
                    x = k.x + Int((Double(x - k.x) * f).rounded()); y = k.y + Int((Double(y - k.y) * f).rounded())
                    spot += " (moved off their King)"
                }
            }
        }
        // every ranged-support drop goes through the safety check first
        if let st = now, Brain.fragileRanged(card), !off.contains("protect-ranged") {
            // on an attack only the same lane makes sense (a fallback behind my King does nothing for the push)
            let attack = ["pocket-support", "air-behind-giant", "pocket-push", "counter-push"].contains(rule)
            // keep-support-off-the-river: with no troop of mine in front of it, it stays 5 rows below the river
            if !attack, y < 804, !st.mine.contains(where: { $0.size >= 8 && abs($0.x - x) < 150 && $0.y < y && y - $0.y < 250 }) {
                y = 804; spot += " (kept 5 rows back from the river)"
            }
            guard let (sx, sy, note) = safeSpot(card, x, y, st, sameLaneOnly: attack) else {
                return emit(Suggestion(action: "wait", rule: "protect-ranged",
                                  reason: "\(card) would land within an enemy troop's reach anywhere it helps: hold it instead of feeding it."))
            }
            return emit(Suggestion(action: "play", card: card, x: sx, y: sy, px: sx / 2, py: sy / 2, spot: spot + note, rule: rule, reason: why))
        }
        return emit(Suggestion(action: "play", card: card, x: x, y: y, px: x / 2, py: y / 2, spot: spot, rule: rule, reason: why))
    }

    // MARK: defence-budget (Isidro via the coordinator, Dec 20 2026, after the elixir review of 6 iPhone 12 matches 10-49..11-05:
    // 58 of 128 defence plays, 165 of 385 defence elixir, were a 2nd-4th defender in the same lane within 6 s, and 672 of
    // 765 "Attacker ... but" waits came at 0-2 elixir). One troop or building of mine per push: no 2nd defender in a lane
    // within CR_EYE_BUDGET_S (6) s of my last troop defence there, unless
    //  gone      my defender there is not seen on my half for CR_EYE_BUDGET_GONE_S (1.5) s (CR_EYE_BUDGET_FRESH, 2 s, after the drop it counts as there)
    //  hurt      my tower in that lane lost HP in the last CR_EYE_BUDGET_HURT_S (2) s, or it is down (the lane leads to my King)
    //  tank      a tank of theirs in that lane: its answer (Mini PEKKA, Knight, a building), then one support behind it
    //  outnumber their units there >= mine + CR_EYE_BUDGET_OUTNUM (2)
    //  outworth  their push there is worth CR_EYE_BUDGET_WORTH (3) elixir more than my defence so far (Value's unit elixir)
    //  spell     one spell on a pack of 3+ that my defender there does not splash
    //  tank-in-front  my own tank-in-front pair: the shooter behind my tank just placed there, or my tank in front of a
    //            lone shooter of mine (one tank + one shooter per push)
    struct DefenceBudget { let lane: String; let last: String; let lastT: Double; let defs: [String]; let spells: Int
        let tank: Bool; let packed: Bool; var open: String?; var blocked = false; var myTank: String? = nil }
    var budget: DefenceBudget? = nil
    private var mineSeenT: [String: Double] = [:]
    func budgetLog(_ m: String) {
        if ProcessInfo.processInfo.environment["CR_EYE_BUDGET_LOG"] != nil { print(String(format: "%6.1fs  ", now?.t ?? 0) + m) }
    }
    /// my troops seen on my half, per lane (called every battle frame)
    func noteMineSeen(_ s: GameState) {
        for b in s.mine where b.size >= 5 && b.y > Int(Layout.riverY) - 60 { mineSeenT[lane(of: b.x)] = s.t }
    }
    /// the budget for a lane under attack, nil when no troop defence of mine went down there in the window
    func budgetFor(_ ln: String, bs: [Blob], units: Int, packed: Bool, tank: Bool, s: GameState) -> DefenceBudget? {
        guard !off.contains("defence-budget") else { return nil }
        let win = myPlays.filter { Value.defenceRules.contains($0.rule) && $0.lane == ln && s.t - $0.t >= 0 && s.t - $0.t < Brain.knob("CR_EYE_BUDGET_S", 6) }
        let troops = win.filter { !CardDB.isSpell($0.card) }
        guard let last = troops.last else { return nil }
        var b = DefenceBudget(lane: ln, last: last.card, lastT: last.t, defs: troops.map(\.card), spells: win.count - troops.count,
                              tank: tank, packed: packed, open: nil)
        b.myTank = troops.first { $0.rule == "tank-in-front" && !Brain.shooter($0.card) }?.card
        let fresh = s.t - last.t < Brain.knob("CR_EYE_BUDGET_FRESH", 2)
        let seen = (mineSeenT[ln] ?? -99) >= max(last.t + 0.5, s.t - Brain.knob("CR_EYE_BUDGET_GONE_S", 1.5))
        let hurtS = Brain.knob("CR_EYE_BUDGET_HURT_S", 2)
        let mineN = max(s.mine.filter { lane(of: $0.x) == ln && $0.y > Int(Layout.riverY) - 60 && $0.size >= 5 }.count,
                        troops.reduce(0) { $0 + max(1, CardDB.get($1.card)?.count ?? 1) })
        var counted = Set<String>(), worth = 0.0
        for e in bs {
            if let k = kindOf(e), (CardDB.get(k)?.count ?? 2) == 1, !counted.insert(CardDB.norm(k)).inserted { continue }
            worth += vEnemy(e, mul: 1).elixir
        }
        let mine = Double(win.reduce(0) { $0 + Brain.cost($1.card) })
        if myTowerDown.contains(ln) || (hurtUntil[ln] ?? -99) - 4 >= s.t - hurtS { b.open = "hurt" }
        else if !fresh && !seen { b.open = "gone" }
        else if units >= mineN + Int(Brain.knob("CR_EYE_BUDGET_OUTNUM", 2)) { b.open = String(format: "outnumber (%d vs %d)", units, mineN) }
        else if worth >= mine + Brain.knob("CR_EYE_BUDGET_WORTH", 3) { b.open = String(format: "outworth (%.1f vs %.0f)", worth, mine) }
        return b
    }
    /// the card-dependent exceptions: a tank's answer and one support behind it; one spell on a pack my defender can't splash
    func budgetCardPass(_ card: String, _ b: DefenceBudget, rule: String = "") -> String? {
        let answers = { (c: String) in !(CardDB.tankKillers([c]) + CardDB.miniTanks([c]) + CardDB.buildings([c])).isEmpty }
        // tank-in-front: the shooter behind my tank (the tank's own exception, extended to my tank), or my tank in front
        // of my lone shooter; never a 3rd troop
        if !off.contains("tank-in-front"), b.defs.count == 1 {
            if let t = b.myTank, b.defs[0] == t, Brain.shooter(card) { return "tank-in-front (shooter behind my \(t))" }
            if rule == "tank-in-front", Brain.frontTanks([card]) == [card], Brain.shooter(b.defs[0]) { return "tank-in-front (\(card) in front of my \(b.defs[0]))" }
        }
        if b.tank {
            if answers(card), !b.defs.contains(where: answers) { return "tank (its answer)" }
            if b.defs.count == 1, answers(b.defs[0]), !CardDB.airHitters([card]).isEmpty { return "tank (support behind \(b.defs[0]))" }
        }
        if CardDB.isSpell(card), b.packed, b.spells == 0, !b.defs.contains(where: { CardDB.get($0)?.splash == true }) { return "spell (pack)" }
        return nil
    }

    // MARK: cheap-push and tank-in-front (Dec 20 2026, see the rule chain)
    struct CheapPush { let lane: String; let worth: Double; let dmg: Double; let idle: Bool; let eta: Double?; var blocked = false }
    var cheap: CheapPush? = nil
    /// A shooter: a troop that hits troops from behind (range 4+ tiles) or from the air (Musketeer, Archers, Spear
    /// Goblins, Minions).
    static func shooter(_ c: String) -> Bool {
        guard let r = CardDB.get(c), r.type == "Troop", r.buildingsOnly != true else { return false }
        return (r.range ?? 0) >= 4 || r.air == true
    }
    /// High-HP single ground troops that can stand in front of a push, most HP first (Giant 1930, Knight 690, Mini
    /// P.E.K.K.A 642 at level 1; CR_EYE_TANK_HP, 600, is the floor). Not a jumper (a Hog Rider runs to their tower).
    static func frontTanks(_ h: [String]) -> [String] {
        h.filter { c in guard let r = CardDB.get(c), r.type == "Troop", (r.count ?? 1) == 1, r.air != true, !Brain.jumper(c) else { return false }
            return Double(r.hp ?? 0) >= Brain.knob("CR_EYE_TANK_HP", 600) }
            .sorted { (CardDB.get($0)?.hp ?? 0) > (CardDB.get($1)?.hp ?? 0) }
    }
    /// A push in Value's elixir (vEnemy: a named unit its share of its card, an unnamed one 1.5, a big badge 5; each
    /// one-unit kind once): all of it; the part that hits troops and its units; whether a building-hitter or tank of
    /// theirs walks with it.
    func pushWorth(_ bs: [Blob]) -> (all: Double, troop: Double, units: Int, theirTank: Bool) {
        var counted = Set<String>(), all = 0.0, troop = 0.0, n = 0, tk = false
        for b in bs {
            let k = kindOf(b)
            if let k, (CardDB.get(k)?.count ?? 2) == 1, !counted.insert(CardDB.norm(k)).inserted { continue }
            let el = vEnemy(b, mul: 1).elixir
            all += el
            let bOnly = k.flatMap { CardDB.get($0)?.buildingsOnly } ?? (b.size >= 20)
            if bOnly || b.size >= 20 || (k.map { Brain.tanks.contains(CardDB.norm($0)) } ?? false) { tk = true; continue }
            troop += el; n += 1
        }
        return (all, troop, n, tk)
    }
    /// Walking speed of an enemy badge, px a second: its card's (CardDB.pxPerSecond, the true speed since Dec 20 2026).
    /// An unnamed badge walks as fast as the fastest walker of their known deck (else fast, 90): most of their drops are
    /// unnamed when they land and Goblins (very fast) came in 97% of the guest's Dec 20 matches, so a medium guess made
    /// drops late (259 closed-loop replays: 6.6% of defence drops landed under 1.35 s before contact vs 4.1% before the
    /// speed fix, with the old ~1.8x speeds standing in for "fast").
    func walkPxps(_ k: String?) -> Double {
        if let k { return CardDB.pxPerSecond(k) }
        let fastest = theirDeckKnown.compactMap { c -> Double? in
            guard let r = CardDB.get(c), r.type == "Troop", r.buildingsOnly != true, r.speed != nil else { return nil }
            return CardDB.pxPerSecond(c) }.max()
        return fastest ?? 90.0 / 60 * Arena.tileH
    }
    /// Seconds until an enemy badge reaches its attack range of my tower: its walk at its own speed (an unnamed one at
    /// the fastest of their known deck, walkPxps), from its feet, minus its range and the tower's half width.
    func etaToTower(_ b: Blob, _ tw: VTower) -> Double {
        let k = kindOf(b)
        let tps = walkPxps(k) / Arena.tileH
        let reach = k.flatMap { CardDB.get($0)?.range } ?? 1
        return max(0, Arena.tiles(b.x, b.y + Arena.badgeToFeet, tw.x, tw.y) - Value.towerHalf - reach) / max(0.1, tps)
    }
    /// tank-in-front, for one lane: step 2 (the shooter behind my tank), else step 1 (my highest-HP card worth the push,
    /// in front), else, when only a little elixir is missing for it and the push is still far, a wait for it.
    func tankInFront(_ lane: String, bs: [Blob], pw: (all: Double, troop: Double, units: Int, theirTank: Bool), deepest: Blob,
                     hand h: [String], e: Int, s: GameState, melee: (x: Int, y: Int), shooter sp: (x: Int, y: Int),
                     canPlay: (String) -> Bool, canHit: (String) -> Bool, allowed: (String) -> Bool, otherQuiet: Bool,
                     airOnly: Bool, spellPack: Bool) -> Suggestion? {
        let win = Brain.knob("CR_EYE_TANK_SHOOT_S", 6)
        let towerUp = !myTowerDown.contains(lane)
        // step 2: my tank went down here in the last 6 s: ONE shooter behind my tower (the tower helps) while it soaks
        if let mt = myPlays.last(where: { $0.rule == "tank-in-front" && $0.lane == lane && !Brain.shooter($0.card) && s.t - $0.t >= 0 && s.t - $0.t < win }) {
            guard !myPlays.contains(where: { $0.lane == lane && $0.t > mt.t && Brain.shooter($0.card) }) else { return nil }
            let air = bs.contains { airOf($0) == true }
            for c in CardDB.supportBehind(h) + h.filter({ Brain.shooter($0) && CardDB.get($0)?.hitsAir != true })
            where Brain.shooter(c) && canHit(c) && (!air || CardDB.get(c)?.hitsAir == true) {
                if let p = play(c, sp.x, sp.y, "behind my \(lane) tower, while my \(mt.card) soaks in front", "tank-in-front",
                                "My \(mt.card) holds their push in front; \(c) behind the tower kills them while it soaks.") { return p }
            }
            return nil
        }
        // step 1: a real push of troop-hitters, none of their building-hitters or tanks with it. Not a flying-only push
        // (my ground tank can't touch it: defend-air) and not a bunched pack one small spell of mine clears (arrows-*).
        let real = (pw.units >= 2 && pw.troop >= Brain.knob("CR_EYE_TANK_UNITS_WORTH", 3)) || pw.troop >= Brain.knob("CR_EYE_TANK_PUSH", 5)
        guard real, !pw.theirTank, !airOnly, !spellPack else { return nil }
        // one tank per push
        if myPlays.contains(where: { $0.lane == lane && s.t - $0.t >= 0 && s.t - $0.t < win && Value.defenceRules.contains($0.rule)
            && Brain.frontTanks([$0.card]) == [$0.card] }) { return nil }
        // Value's elixir: the tank costs no more than their push is worth (+ CR_EYE_TANK_SLACK, 0)
        let worthIt = Brain.frontTanks(h).filter { allowed($0) && Double(Brain.cost($0)) <= pw.troop + Brain.knob("CR_EYE_TANK_SLACK", 0) }
        // with my tower in this lane down, a shooter must be affordable right after (the tower is not there to shoot)
        let keep = towerUp ? 0 : (h.filter(Brain.shooter).map(Brain.cost).min() ?? 0)
        if ProcessInfo.processInfo.environment["CR_EYE_TANK_LOG"] != nil {
            print(String(format: "%6.1fs  TANK-CHECK %@ units %d troops %.1f elixir %.1f deepest y %d worth-it [%@] hand %@", s.t, lane, pw.units, pw.troop,
                         s.elixirFrac ?? Double(e), deepest.y, worthIt.joined(separator: ","), h.joined(separator: ","))) }
        var offered = false
        for c in worthIt where canPlay(c) && e - Brain.cost(c) >= keep {
            let n = vCands.count
            let why = String(format: "Their %d troops (~%.1f elixir) coming %@: my %@ (%d HP) in front draws their fire while my tower and a shooter behind kill them; it walks on as my counter-push.",
                             pw.units, pw.troop, lane, c, CardDB.get(c)?.hp ?? 0)
            if let p = play(c, melee.x, melee.y, "in the \(lane) lane, between their push and my tower (tank in front)", "tank-in-front", why) { return p }
            if vCands.count > n { offered = true }
        }
        // the wait (tank-wait): no tank is affordable yet, but one is at most CR_EYE_TANK_WAIT_E (2) elixir away and it
        // lands in front in time: the elixir it needs comes in (2.8 s an elixir, 1.4 in double elixir), plus its 1 s
        // deploy and CR_EYE_TANK_WAIT_MARGIN (1) s, before their front troop reaches my tower (its walk at its own speed,
        // an unnamed one at medium; minus its range). Only while my tower there stands and is not being hit
        // (hurt-sanity's real hits), the other lane is quiet, and nothing but one shooter of mine went down here: then
        // wait for the tank instead of dripping one more cheap card into the push. Never at 9-10 elixir (it is at most
        // 5 - 0.1). The highest-HP tank that makes it in time is the one waited for.
        guard !offered, !off.contains("tank-wait"), towerUp, otherQuiet, (hurtUntil[lane] ?? 0) < s.t,
              budget.map({ $0.defs.count == 1 && Brain.shooter($0.defs[0]) }) ?? true, let tw = vMyTower(lane, s) else { return nil }
        let frac = s.elixirFrac ?? Double(e)
        let eta = bs.map { etaToTower($0, tw) }.min() ?? 0
        let perE = doubleElixir ? 1.4 : 2.8
        for c in worthIt where Brain.cost(c) > e {
            let short = Double(Brain.cost(c)) - frac
            guard short > 0, short <= Brain.knob("CR_EYE_TANK_WAIT_E", 2) else { continue }
            let ready = short * perE + Value.deployS + Brain.knob("CR_EYE_TANK_WAIT_MARGIN", 1)
            guard ready <= eta else { continue }
            return Suggestion(action: "wait", rule: "tank-in-front",
                              reason: String(format: "Their %d troops (~%.1f elixir) coming %@, ~%.1f s from my tower: %@ goes in front in ~%.1f s (%.1f of %d elixir); one more cheap card now would leave nothing for it. The tower holds them meanwhile.",
                                             pw.units, pw.troop, lane, eta, c, short * perE, frac, Brain.cost(c)))
        }
        return nil
    }

    // MARK: deploy-lead (Isidro via the coordinator, Dec 20 2026, Duo: "when distracting enemies with our own troops, we
    // place them right infront of the enemy troops, giving the enemy troops mini secnds to do damage as our troop "loads"
    // we need to do better."). A dropped troop stands still for its deploy (1 s, Value.deployS) and the phones add
    // ~0.35 s from the read to the drop (Duo, Dec 20: tap, 90 ms, tap; ~0.4 s from the read to the landing); a troop that lands where their front troop reaches it sooner than that takes
    // hits for nothing. Every defending (and supporting) troop drop is checked: the enemy troop-hitter that reaches the
    // spot first (its walk at its own speed, CardDB.pxPerSecond, minus its range) must need at least deploy +
    // CR_EYE_LEAD_LAT (0.35) + CR_EYE_LEAD_MARGIN (0.3) s. Else the drop moves: further along their path toward my tower
    // (they walk into it as it finishes loading, my tower firing), else to a pull spot beside the lane, low toward the
    // middle (never the top middle), else behind my tower. A building-hitter (Giant, Hog) and a troop already hitting my
    // tower don't turn to it (instant-value drops: Mini PEKKA on a Giant at my tower stays where it is).
    static var leadS: Double { Value.deployS + Brain.knob("CR_EYE_LEAD_LAT", 0.35) + Brain.knob("CR_EYE_LEAD_MARGIN", 0.3) }
    /// replay evidence: one line per moved drop
    var leadNotes: [String] = []
    /// walking: not within 14 px of where it was 0.6+ s ago (same test as the rule chain's moved())
    func moving(_ b: Blob) -> Bool {
        guard let t = now?.t, let o = hist.last(where: { t - $0.t >= 0.6 }) else { return true }
        return !o.b.contains { abs($0.x - b.x) < 14 && abs($0.y - b.y) < 14 }
    }
    /// Seconds until an enemy badge can hit a troop of mine dropped at (px, py), and its distance in tiles; nil when it
    /// will not go for it (hits buildings only, can't hit a flyer of mine, or is standing at my tower hitting it).
    func reachTime(_ b: Blob, _ px: Int, _ py: Int, flyer: Bool, _ s: GameState) -> (t: Double, d: Double)? {
        let k = kindOf(b), r = k.flatMap { CardDB.get($0) }
        if r?.buildingsOnly == true || (k == nil && b.size >= 20) { return nil }
        if let r, r.type != "Troop" { return nil }
        if flyer, let r, r.hitsAir != true { return nil }
        let fx = b.x, fy = b.y + Arena.badgeToFeet, range = r?.range ?? 1
        if let tw = vMyTower(lane(of: b.x), s), !moving(b), Arena.tiles(fx, fy, tw.x, tw.y) <= Value.towerHalf + range + 0.7 { return nil }
        let tps = walkPxps(k) / Arena.tileH
        let d = Arena.tiles(fx, fy, px, py)
        return (max(0, d - range - 0.5) / max(0.1, tps), d)
    }
    func leadSpot(_ card: String, _ x: Int, _ y: Int, _ rule: String, _ s: GameState) -> (x: Int, y: Int, note: String)? {
        guard let me = CardDB.get(card), me.type == "Troop" else { return nil }
        let flyer = CardDB.flies(me), need = Brain.leadS
        let foes = s.enemies.filter { $0.y >= Int(Layout.riverY) - 160 && Arena.tiles($0.x, $0.y + Arena.badgeToFeet, x, y) <= 10 }
        func worst(_ px: Int, _ py: Int) -> (t: Double, d: Double, b: Blob)? {
            foes.compactMap { b in reachTime(b, px, py, flyer: flyer, s).map { (t: $0.t, d: $0.d, b: b) } }.min { $0.t < $1.t }
        }
        guard let w0 = worst(x, y), w0.t < need else { return nil }
        let ln = lane(of: x), lx = Brain.laneX(ln), inward = ln == "left" ? 1 : -1, mid = Int(Layout.midX)
        let a = w0.b, fx = Double(a.x), fy = Double(a.y + Arena.badgeToFeet), k = kindOf(a)
        let range = k.flatMap { CardDB.get($0)?.range } ?? 1
        let tps = walkPxps(k) / Arena.tileH
        // their path: toward the front of my tower in this lane (tiles)
        let gx = (Double(lx) - fx) / Arena.tileW, gy = (868 - fy) / Arena.tileH, gl = max(0.01, hypot(gx, gy))
        var cands: [(x: Int, y: Int, w: String)] = []
        for extra in [0.3, 1.0] {
            let D = tps * need + range + 0.5 + extra
            cands.append((Int(fx + gx / gl * D * Arena.tileW), Int(fy + gy / gl * D * Arena.tileH), "ahead on their path"))
        }
        cands += [(lx + inward * 115, 880, "beside the lane, low toward the middle (pull)"),
                  (lx + inward * 100, 930, "between my tower and my King (pull)"),
                  (lx + inward * 25, 985, "behind my tower (it covers the drop while it loads)")]
        let A = Layout.arena
        let legal = cands.filter { c in c.y >= Int(Layout.riverY) + 35 && c.y <= 1000 && c.x >= Int(A.minX) + 18 && c.x <= Int(A.maxX) - 18
            && !Arena.onFootprint(c.x, c.y) && !Value.topMiddle(c.x, c.y) && (c.x < mid) == (x < mid) }
        let scored = legal.map { c -> (c: (x: Int, y: Int, w: String), t: Double, d: Double) in
            guard let w = worst(c.x, c.y) else { return (c, 99, 99) }; return (c, w.t, w.d) }
        guard let pick = scored.first(where: { $0.t >= need }) ?? scored.max(by: { $0.t < $1.t }), pick.t >= w0.t + 0.4 else { return nil }
        let name = k ?? "front troop"
        let note = String(format: "%6.1fs  LEAD %@ [%@] (%d,%d) -> (%d,%d) %@: their %@ %.1f tiles / %.1f s away -> %.1f tiles / %@ (needs %.1f s)",
                          s.t, card, rule, x, y, pick.c.x, pick.c.y, pick.c.w, name, w0.d, w0.t, pick.d >= 99 ? 0 : pick.d,
                          pick.t >= 99 ? "none can reach" : String(format: "%.1f s", pick.t), need)
        oppNote(note, key: card + "|" + rule)
        return (pick.c.x, pick.c.y, String(format: " (deploy-lead: %@, their %@ ~%.1f s away, was %.1f s)", pick.c.w, name, min(pick.t, 9.9), w0.t))
    }

    // MARK: tank-support (Isidro via the coordinator, Dec 20 2026: "better backing up our giant, or giant tank whateer card
    // that might be, maybe a mega knight, etc, incase birds or others,"). My push tank is any card of the deck by role: a
    // building-hitter, or a single ground troop with CR_EYE_PUSH_TANK_HP (1200)+ HP (Giant, Golem, Royal Giant, Mega
    // Knight, P.E.K.K.A). Its support matches what threatens it: an air-hitter against flyers, a small spell (else a
    // splash/air troop) against a swarm, a damage card against a tank killer. It goes in as the tank crosses the bridge
    // (picked from their likely hand: air in their cycle = an air-hitter) or right after they reveal the counter, behind
    // the tank. A tank push starts only when one support is affordable within CR_EYE_SUPPORT_S (3) s. When their counter
    // is on my tank and nothing that answers it is affordable within ~1 s, no more cards go after it in that lane for
    // CR_EYE_CUT_S (6) s (cut losses): the defence takes their counter-push.
    static func pushTank(_ c: String) -> Bool {
        guard let r = CardDB.get(c), r.type == "Troop", (r.count ?? 1) == 1 else { return false }
        return r.buildingsOnly == true || (r.air != true && Double(r.hp ?? 0) >= Brain.knob("CR_EYE_PUSH_TANK_HP", 1200))
    }
    enum TankThreat: String { case air, swarm, killer }
    static func threatClass(_ k: String) -> TankThreat? {
        guard let r = CardDB.get(k) else { return nil }
        if r.type == "Troop", CardDB.flies(r), r.buildingsOnly != true { return .air }
        if r.type == "Troop", (r.count ?? 1) >= 3 { return .swarm }
        if !CardDB.tankKillers([k]).isEmpty || ["infernotower", "infernodragon"].contains(CardDB.norm(k)) { return .killer }
        return nil
    }
    /// my cards that answer a threat to my tank, best first
    static func supportFor(_ t: TankThreat?, _ h: [String]) -> [String] {
        switch t {
        case .air?: return CardDB.supportBehind(h)
        case .swarm?: return CardDB.smallSpells(h) + CardDB.swarmAnswers(h)
        case .killer?: return CardDB.tankKillers(h) + CardDB.miniTanks(h) + CardDB.supportBehind(h)
        case nil: return CardDB.supportBehind(h)
        }
    }
    var supportCut: [String: Double] = [:]
    var supportNotes: [String] = []
    /// replay evidence for deploy-lead / tank-support / punish / escort-first. A note about a play (key "card|rule") made
    /// while the value engine collects candidates waits until that play is the one picked (raw()); others go at once
    /// (the same note again within 1 s is dropped).
    var pendingNotes: [String: [String]] = [:]
    func oppNote(key: String? = nil, _ m: String) {
        if let key { pendingNotes[key, default: []].append(m); return }
        let body = String(m.dropFirst(9))
        if supportNotes.suffix(6).contains(where: { $0.dropFirst(9) == body[...] && abs((Double($0.prefix(7).trimmingCharacters(in: .whitespaces)) ?? 0) - (now?.t ?? 0)) < 1 }) { return }
        supportNotes.append(m); if supportNotes.count > 600 { supportNotes.removeFirst() }
        if m.contains("LEAD ") { leadNotes.append(m); if leadNotes.count > 400 { leadNotes.removeFirst() } }
        if ProcessInfo.processInfo.environment["CR_EYE_OPP_LOG"] != nil { print(m) }
    }
    func oppNote(_ m: String, key: String) { oppNote(key: key, m) }
    /// what their likely hand threatens my tank with (air first: it is what kills a lone tank)
    func likelyThreat() -> TankThreat? {
        if !tankKilledBy.isEmpty { return .swarm }
        let cl = likelyHand().compactMap(Brain.threatClass)
        return cl.contains(.air) ? .air : (cl.contains(.swarm) ? .swarm : (cl.contains(.killer) ? .killer : nil))
    }
    /// a tank push may start: one support for it is affordable within CR_EYE_SUPPORT_S (3) s after the tank
    func supportReady(_ tank: String, _ s: GameState) -> (ok: Bool, why: String) {
        var rest = s.hand.filter { $0 != tank && $0 != "empty" && $0 != "?" }
        if let n = s.next, n != "empty", n != "?" { rest.append(n) }
        let th = likelyThreat()
        let pool = Brain.supportFor(th, rest).filter { !CardDB.isSpell($0) || th == .swarm }
        let any = pool.isEmpty ? Brain.supportFor(nil, rest) : pool
        guard let c = any.min(by: { Brain.cost($0) < Brain.cost($1) }) else { return (false, "no support card for it in hand") }
        let perE = doubleElixir ? 1.4 : 2.8
        let left = (s.elixirFrac ?? Double(s.elixir ?? 0)) - Double(Brain.cost(tank)) + Brain.knob("CR_EYE_SUPPORT_S", 3) / perE
        return (left >= Double(Brain.cost(c)), String(format: "%@ (%d) for their %@ would have %.1f elixir 3 s after", c, Brain.cost(c), th?.rawValue ?? "answer", left))
    }

    // MARK: punish (Isidro via the coordinator, Dec 20 2026: "we need our bot to follow through on the plays, backing up our
    // troops specially if our ene,y is tight on elixir, or if we believe them to be low on elixir, lets PUNISH.").
    /// The punish window: their trusted guess is CR_EYE_PUNISH_LOW (3) or less, or they spent CR_EYE_PUNISH_SPENT (6)+ in
    /// the last CR_EYE_PUNISH_SPENT_S (3) s.
    func punishWindow(_ s: GameState) -> String? {
        // at most CR_EYE_PUNISH_MAX (2) punish cards per play of theirs: the window is their refill time, not a license
        // to empty my bar (closed-loop replays: with no cap the bot sat at 0-2 elixir in 60% of frames, Giants halved)
        let since = lastDrop?.t ?? -99
        if myPlays.filter({ $0.rule == "punish" && $0.t >= since }).count >= Int(Brain.knob("CR_EYE_PUNISH_MAX", 2)) { return nil }
        // the low guess counts while it is fresh (their last play under CR_EYE_PUNISH_FRESH_S, 5 s, ago): the guess drifts
        // low between plays (results: "runs low (they had more than we thought)")
        if elixirTrusted, enemyElixir <= Brain.knob("CR_EYE_PUNISH_LOW", 3), let d = lastDrop, s.t - d.t < Brain.knob("CR_EYE_PUNISH_FRESH_S", 5) {
            return String(format: "they have ~%.1f elixir", enemyElixir) }
        let spent = theirPlays.filter { s.t - $0.t >= 0 && s.t - $0.t < Brain.knob("CR_EYE_PUNISH_SPENT_S", 3) }.map(\.cost).reduce(0, +)
        if spent >= Int(Brain.knob("CR_EYE_PUNISH_SPENT", 6)) { return String(format: "they just spent %d elixir (~%.1f left)", spent, enemyElixir) }
        return nil
    }
    /// a cheap hard counter of theirs to my card: in their likely hand and affordable now
    func hardCounter(_ card: String) -> String? {
        let likely = Set(likelyHand().map(CardDB.norm))
        return Counters.get(card)?.counters.first { likely.contains(CardDB.norm($0.card)) && Double(CardDB.elixir($0.card)) <= enemyElixir + 0.5
            && $0.elixir_trade != "negative" }?.card
    }

    /// elixir-reserve: the elixir to keep for the next defence. For each card they can play next (likelyHand: their known
    /// deck minus their last 4 plays; while their deck is trusted, only troops and buildings they can afford within
    /// CR_EYE_RESERVE_SLACK (1.5) elixir), the cheapest card of my deck the counter table lists against it (else my
    /// cheapest troop that can hit it); while fewer than 8 of their cards are known, an unseen card needs
    /// CR_EYE_RESERVE_UNKNOWN (3). The reserve is the largest of these, within CR_EYE_RESERVE_MIN..MAX (2..4).
    func answerReserve() -> (n: Int, why: String) {
        let lo = Int(Brain.knob("CR_EYE_RESERVE_MIN", 2)), hi = Int(Brain.knob("CR_EYE_RESERVE_MAX", 4))
        let deck = myDeck.filter { CardDB.get($0) != nil }
        var need = theirDeckKnown.count < 8 ? Int(Brain.knob("CR_EYE_RESERVE_UNKNOWN", 3)) : 0
        var why = theirDeckKnown.count < 8 ? "an unseen card" : "nothing"
        guard !deck.isEmpty else { return (max(lo, min(hi, need)), why) }
        let slack = Brain.knob("CR_EYE_RESERVE_SLACK", 1.5)
        for c in likelyHand() {
            guard let r = CardDB.get(c), r.type != "Spell" else { continue }
            if elixirTrusted, Double(r.elixir) > enemyElixir + slack { continue }
            let listed = (Counters.get(c)?.counters ?? []).compactMap { p in deck.first { CardDB.norm($0) == CardDB.norm(p.card) } }
            let fallback = deck.filter { d in guard let m = CardDB.get(d), m.type == "Troop" else { return false }
                return !CardDB.flies(r) || m.hitsAir == true }
            guard let a = (listed.isEmpty ? fallback : listed).min(by: { Brain.cost($0) < Brain.cost($1) }) else { continue }
            if Brain.cost(a) > need { need = Brain.cost(a); why = "\(a) vs their \(c)" }
        }
        return (max(lo, min(hi, need)), why)
    }

    /// Ranged support that dies to whatever reaches it (Musketeer, Archers, Wizard, Executioner...): a troop with
    /// 4+ tiles of range, under 1000 HP, 3+ elixir. Dec 19 (Isidro: "the hands sacrificed the musketeer agaisnt a pekka"):
    /// never sent alone onto their side, never dropped within an enemy troop's reach.
    static func fragileRanged(_ c: String) -> Bool {
        guard let r = CardDB.get(c), r.type == "Troop", r.buildingsOnly != true else { return false }
        return (r.range ?? 0) >= 4 && (r.hp ?? 0) < 1000 && r.elixir >= 3
    }

    /// The spot itself when no enemy is close; else further back, behind my King, or behind my other tower (the
    /// attacker then walks across both towers' fire to reach it). A big badge cluster (size >= 15: a tank or a pack)
    /// must be 240 px (~5 tiles) away, any other enemy 130 px. nil = nowhere safe.
    func safeSpot(_ c: String, _ x: Int, _ y: Int, _ s: GameState, sameLaneOnly: Bool = false) -> (Int, Int, String)? {
        func ok(_ px: Int, _ py: Int) -> Bool {
            s.enemies.allSatisfy { b in hypot(Double(b.x - px), Double(b.y - py)) >= (b.size >= 15 ? 240 : 130) }
        }
        let other = x < Int(Layout.midX) ? Brain.laneX("right") : Brain.laneX("left")
        let bk = Arena.besideKing(x < Int(Layout.midX) ? "left" : "right")   // beside my King, not on its footprint
        let cands = [(x, y, ""), (x, min(y + 90, 1050), " (moved back: enemy close)"), (x, min(y + 180, 1050), " (moved back: enemy close)"),
                     (bk.x, bk.y, " (beside my King instead: enemy close)"), (other, 1000, " (behind my other tower instead: enemy close)")]
        // a spot on one of my buildings' footprints is skipped: the game would shove the troop somewhere else
        return cands.prefix(sameLaneOnly ? 3 : 5).first { !Arena.onFootprint($0.0, $0.1) && ok($0.0, $0.1) }
    }

    /// Hysteresis: a new suggestion must show up on 2 frames in a row before it replaces the shown one
    /// (an urgent defend/Arrows call replaces a wait at once).
    private var shown: Suggestion? = nil, cand: Suggestion? = nil
    func decide(_ s: GameState) -> Suggestion {
        // punish-low marks its drop only once its play is SHOWN (Duo 2026-12-21_154033, 79.0 s: it was picked, marked the
        // drop on that first frame, and the two-frame confirm below never saw it again: Hog Rider waited at 7 vs ~1)
        let before = shown
        let r = decide0(s)
        if r.action == "play", r.rule == "untrusted-push", before?.rule != "untrusted-push" { untrustedPushT = s.t }
        if r.action == "play", r.rule == "punish-low", !(before?.rule == "punish-low" && before?.card == r.card),
           let d = lastDrop, Brain.knob("CR_EYE_PUNISH_MARK_SHOWN", 1) > 0 { punishedDrop = d.t }
        return r
    }
    private func decide0(_ s: GameState) -> Suggestion {
        let g = raw(s)
        if s.battle, g.action == "play", let c = g.card, let x = g.x { asked[CardDB.norm(c)] = (g.rule, x, s.t) }
        supportAsked(g, s)   // support-follow (SupportSpot.swift)
        guard let cur = shown, s.battle else { shown = g; return g }
        // a shown play whose card just went down is spent: it is not held over by the 2-frame rule below (Duo 104916,
        // 135.5 s: the Musketeer just dropped at (651,1031) was suggested again for a misread "Musketeer" in the next
        // slot, at the same spot)
        if !off.contains("vary-spot-any"), cur.action == "play", let c = cur.card, g.card != c,
           myPlays.contains(where: { $0.card == c && s.t - $0.t < 2 }) { shown = g; cand = nil; return g }
        let same = { (a: Suggestion, b: Suggestion) in a.rule == b.rule && a.card == b.card }
        if same(g, cur) { shown = g; cand = nil; return g }
        let urgent = cur.action == "wait" && g.action == "play" && (g.rule.hasPrefix("defend") || g.rule.hasPrefix("arrows")
            || Value.defenceRules.contains(g.rule) || g.rule == "race-push")
        if urgent || (cand.map { same($0, g) } ?? false) { shown = g; cand = nil; return g }
        cand = g; return cur
    }

    /// The counter table's answer to the attackers in one lane, or nil (no named attacker, or no listed counter that
    /// fits). The main threat is the most expensive named attacker (the Giant, not the Musketeer behind it).
    /// Trades: positive or even counters first; a costly (negative) one only against a 4+ elixir card or when my tower
    /// is being hit. Never a ground-only card at a flyer, never a spell worth more than what it hits (unless hurt).
    private func counterMove(_ bs: [Blob], lane: String, hurt: Bool, moved: (Blob) -> Bool, can: (String) -> Bool) -> Suggestion? {
        let named = bs.compactMap { b in kindOf(b).map { (b: b, card: $0) } }
        guard let main = named.max(by: { CardDB.elixir($0.card) < CardDB.elixir($1.card) }),
              let entry = Counters.get(main.card) else { return nil }
        let tb = main.b, threat = main.card
        let flies = airOf(tb) == true || (CardDB.get(threat).map { CardDB.flies($0) } ?? false)
        let worth = CardDB.elixir(threat)
        let worthAll = Set(named.map(\.card)).map { CardDB.elixir($0) }.reduce(0, +)
        // a spell lands on the attackers bunched around the main one
        let group = bs.filter { abs($0.x - tb.x) < 110 && abs($0.y - tb.y) < 110 }
        let gx = group.map(\.x).reduce(0, +) / group.count, gy = group.map(\.y).reduce(0, +) / group.count
        let lx = Brain.laneX(lane)
        // look-alike safety (troop-lab 1.8): skip a counter that a likely look-alike of the named card beats or can't be
        // hit by, but only while another listed counter that is safe is in hand and affordable
        func fits(_ c: CounterPick) -> Bool {
            guard can(c.card), let r = CardDB.get(c.card) else { return false }
            let spell = r.type == "Spell"
            if flies && (spell ? Brain.groundOnlySpell(c.card) : r.hitsAir != true) { return false }
            if spell && Brain.cost(c.card) > worthAll && !hurt { return false }
            return true
        }
        let safeOther = entry.counters.contains { fits($0) && !Lookalikes.unsafe($0.card, against: threat) }
        for costly in [false, true] {
            if costly && worth < 4 && !hurt { break }
            for c in entry.counters where (c.elixir_trade == "negative") == costly && can(c.card) {
                guard let r = CardDB.get(c.card) else { continue }
                let spell = r.type == "Spell", building = r.type == "Building"
                if flies && (spell ? Brain.groundOnlySpell(c.card) : r.hitsAir != true) { continue }
                if spell && Brain.cost(c.card) > worthAll && !hurt { continue }
                if safeOther && Lookalikes.unsafe(c.card, against: threat) { continue }
                var x = lx, y = min(max(tb.y + 110, 700), 860), spot = "in the \(lane) lane, in the \(threat)'s path"
                // spots from the measured arena grid (Arena.swift, data/arena-tactics.md)
                switch c.spot {
                case "middle" where building:
                    (x, y) = Arena.buildingSpot(lane, attackerBadgeY: tb.y, attacker: threat); spot = "middle, 4 tiles below the river"
                case "middle":
                    (x, y) = Arena.kite(lane, attacker: tb); spot = "3 tiles beside the \(threat), toward the middle"
                case "behind_tower" where flies:
                    (x, y) = Arena.towerKingGap(lane); spot = "between my \(lane) tower and my King"
                case "behind_tower":
                    y = 960; spot = "behind my \(lane) tower"
                case "king":
                    (x, y) = Arena.kingCorner(lane); spot = "at my King's \(lane) corner"
                case "on_top" where spell:
                    // aim at the feet (~60 px below the badges); the Log and Barbarian Barrel are cast just below the
                    // troops and roll up through them; a walking target is led 2 rows for the cast time
                    let lead = !Arena.rolls(c.card) && moved(tb) && gy <= 820
                    x = gx; y = gy + (Arena.rolls(c.card) ? 88 : Arena.badgeToFeet) + (lead ? 57 : 0)
                    spot = lead ? "2 rows ahead of the \(threat)" : "on the \(threat)"
                case "on_top":
                    x = tb.x; y = min(max(tb.y + Arena.badgeToFeet, 700), 1040); spot = "right on the \(threat)"
                default: break     // "path"
                }
                if let p = play(c.card, x, y, spot, "defend-counter",
                            "\(threat) coming \(lane): \(c.card) counters it (\(c.why); trade \(c.elixir_trade)).") { return p }
            }
        }
        return nil
    }

    private(set) var now: GameState? = nil
    /// The troop detector's name / flying flag for an enemy badge of the current frame.
    func kindOf(_ b: Blob) -> String? {
        guard let st = now, let ks = st.enemyKinds, let i = st.enemies.firstIndex(where: { $0.x == b.x && $0.y == b.y }), i < ks.count else { return nil }
        return ks[i]
    }
    func airOf(_ b: Blob) -> Bool? {
        guard let st = now, let a = st.enemyAir, let i = st.enemies.firstIndex(where: { $0.x == b.x && $0.y == b.y }), i < a.count else { return nil }
        return a[i]
    }
    /// The rule chain in priority order, then (value-engine on) every candidate it made is scored and the best is
    /// picked (Value.swift: vChoose). value-engine off: the first rule that fires, as before.
    /// Arena pieces read as my troops (Dec 20, iPhone 12, 09-46-00: the green arena's blue bridge bands and blue sword
    /// statues showed as 5 blue badges from the first frame; a Mini PEKKA walked past them to my right tower while the
    /// brain called that lane "answered" by them, and the tower lost 860 before it reacted). A blue badge that stays put
    /// (within 6 px, CR_EYE_GHOST_N frames over 1.5 s), seen in the first 3 s of a battle and before I have placed a card, is part
    /// of the arena: my troops near that spot are left out for the rest of the match (CR_EYE_GHOSTS 0 = off).
    private var ghostSeen: [(x: Int, y: Int, n: Int, first: Double)] = [], ghosts: [(x: Int, y: Int)] = [], ghostT0: Double? = nil
    private func dropGhosts(_ s: GameState) -> [Blob] {
        guard s.battle, Brain.knob("CR_EYE_GHOSTS", 1) > 0 else { return s.mine }
        let t0 = ghostT0 ?? s.t; ghostT0 = t0
        if placed.isEmpty && s.t - t0 < 12 {
            for b in s.mine where !ghosts.contains(where: { abs($0.x - b.x) <= 10 && abs($0.y - b.y) <= 10 }) {
                if let i = ghostSeen.firstIndex(where: { abs($0.x - b.x) <= 6 && abs($0.y - b.y) <= 6 }) {
                    ghostSeen[i].n += 1
                    if ghostSeen[i].n >= Int(Brain.knob("CR_EYE_GHOST_N", 5)) && s.t - ghostSeen[i].first >= 1.5 {
                        ghosts.append((ghostSeen[i].x, ghostSeen[i].y))
                        if ProcessInfo.processInfo.environment["CR_EYE_ELIX"] != nil || ProcessInfo.processInfo.environment["CR_EYE_GHOST_LOG"] != nil {
                            print(String(format: "  [arena] %.1fs a blue badge at %d,%d never moves: part of the arena, not my troop", s.t, ghostSeen[i].x, ghostSeen[i].y)) }
                    }
                } else if s.t - t0 < 3 { ghostSeen.append((b.x, b.y, 1, s.t)) }   // there from the start: no card is down yet
            }
        }
        // the same piece read a little lower some frames (a bridge band at 626 and at 640-644): 18 px up and down.
        // Until a spot is confirmed (the first ~4.5 s), one seen in the first 3 s is left out as well: no troop of mine
        // stands there yet, and a "survivor" at 2:56 sent the Giant at a bridge band (09-42-25 replay).
        let early = placed.isEmpty && s.t - t0 < 4.5
        return s.mine.filter { b in !ghosts.contains { abs($0.x - b.x) <= 10 && abs($0.y - b.y) <= 18 }
            && !(early && ghostSeen.contains { abs($0.x - b.x) <= 10 && abs($0.y - b.y) <= 18 }) }
    }

    /// own-fresh (Isidro, Dec 21 2026, "Yes, fix all 4 (Recommended)"; Duo 2026-12-21_154033: our Archers at 569,1045 were
    /// read as their Knight at 638,1038 half a second later): a red badge on my half within 110 px of a troop of mine
    /// that went down under CR_EYE_OWN_FRESH_S (1.5) s ago, where no badge of theirs stood in the 2 s before it went
    /// down, is my own troop arriving, not theirs.
    private var enemyRing: [(x: Int, y: Int, t: Double)] = []
    private func dropOwnFresh(_ s: inout GameState) {
        let seen = enemyRing; enemyRing.removeAll { s.t - $0.t > 3 }
        enemyRing.append(contentsOf: s.enemies.map { ($0.x, $0.y, s.t) })
        let win = Brain.knob("CR_EYE_OWN_FRESH_S", 1.5)
        guard win > 0, !off.contains("own-fresh") else { return }
        let fresh = placed.filter { !CardDB.isSpell($0.key) && s.t - $0.value.t >= 0 && s.t - $0.value.t < win }.map(\.value)
        guard !fresh.isEmpty, !s.enemies.isEmpty else { return }
        let river = Int(Layout.riverY)
        let keep = s.enemies.indices.filter { i in
            let b = s.enemies[i]
            return !(b.y > river + 10 && fresh.contains { p in abs(b.x - p.x) < 110 && abs(b.y - p.y) < 130 &&
                !seen.contains { r in r.t < p.t && p.t - r.t < 2 && abs(r.x - b.x) < 90 && abs(r.y - b.y) < 110 } }) }
        guard keep.count < s.enemies.count else { return }
        s.enemies = keep.map { s.enemies[$0] }
        if let k = s.enemyKinds { s.enemyKinds = keep.map { k[safe: $0] ?? nil } }
        if let a = s.enemyAir { s.enemyAir = keep.map { a[safe: $0] ?? nil } }
    }

    func raw(_ s0: GameState) -> Suggestion {
        var s = s0; s.mine = dropGhosts(s0)
        if s.battle { dropOwnFresh(&s) }
        let ph = prev?.hand
        // the drops this read shows are noted before deciding (vary-spot-any: Duo 104916, 135.5 s, a second Musketeer
        // went to the spot the first had just taken, because the first was only noted after the decision)
        if s.battle { noteSpots(s, prevHand: ph) }
        guard s.battle, !off.contains("value-engine") else {
            pendingNotes = [:]
            let g = ruleChain(s)
            if g.action == "play", let c = g.card { for m in pendingNotes[c + "|" + g.rule] ?? [] { oppNote(m) } }
            pendingNotes = [:]; if s.battle { updateValueMemory(s); if g.action == "play" { vmem.lastPlay = g } }; return g }
        collecting = true; vCands = []; pendingNotes = [:]
        let last = ruleChain(s)
        collecting = false
        updateValueMemory(s)
        // tank-in-front's wait (under 1 elixir from the tank, their push still at the bridge) is not re-scored: the value
        // engine would trade it for one more cheap card, the drip this rule is there to stop
        if last.action == "wait", last.rule == "tank-in-front" { return last }
        var cands = vCands
        if !cands.contains(where: { $0.rule == last.rule && $0.card == last.card }) { cands.append(last) }
        let g = vChoose(cands, s)
        if g.action == "play", let c = g.card { for m in pendingNotes[c + "|" + g.rule] ?? [] { oppNote(m) } }
        pendingNotes = [:]
        if Brain.knob("CR_EYE_PUNISH_MARK_SHOWN", 1) <= 0, g.rule == "punish-low", let d = lastDrop { punishedDrop = d.t }   // (old: marked when picked; now decide() marks it when shown)
        if g.action == "play" { vmem.lastPlay = g }
        return g
    }
    private func ruleChain(_ s: GameState) -> Suggestion {
        now = s
        defer { prev = s }
        guard s.battle else { return Suggestion(action: "wait", rule: "no-battle", reason: "No battle on screen.") }
        budget = nil; cheap = nil
        noteMineSeen(s)
        updateField(s)
        supportTrack(s)   // support-follow (SupportSpot.swift): follow my troops (their walk, their blue badges)
        countElixir(s)
        syncPlays(s)
        updatePlan(s)
        updateTheirDeck(s)
        for (k, v) in [("enemyLeft", s.enemyLeft), ("enemyRight", s.enemyRight), ("myLeft", s.myLeft), ("myRight", s.myRight)] { track(k, v, s.t) }
        // my plays, from the hand (replays have no HANDS): a card that left it after I asked for it in the last 4 s
        if let ph = prev?.hand {
            for c in Brain.leftHand(ph, s.hand) { if let a = asked[CardDB.norm(c)], s.t - a.t < 4 { noteMine(c, a.rule, a.x, s.t) } }
        }
        for c in Brain.bigSpells(s.hand) where spellHeld[c] == nil { spellHeld[c] = s.t }
        // finish-sanity: 3 s after a finishing spell, a tower that still shows a number was not finished by it
        for (ln, t) in finishTried where s.t - t >= 3 {
            if (ln == "left" ? s.enemyLeft : s.enemyRight) != nil { finishFailed.insert(ln) }
            finishTried[ln] = nil
        }
        if let kh = s.myKing { if let k0 = kingHP0 { if kh < k0 { kingHit = true } } else { kingHP0 = kh } }
        let e = s.elixir ?? 0
        let hand = Set(s.hand)
        func have(_ c: String) -> Bool { c != "empty" && c != "?" && hand.contains(c) && e >= Brain.cost(c) }
        let h = s.hand.filter { $0 != "empty" && $0 != "?" }

        // --- threats: enemy badges on my side of the river, per lane
        let river = Int(Layout.riverY)
        var threat: [String: [Blob]] = ["left": [], "right": []]
        var clockAt = Set<String>()     // react-at-drop: threats that are a fresh deploy clock, not a troop yet (cheap-push skips them)
        // a named jumper (Hog Rider, Royal Hogs, Ram Rider) lands ~1 s sooner: a threat from badge y 560
        // the guarded lane (GuardLane, from the match logs) is a threat from the bridge approach, ~2 tiles sooner
        let guarded = GuardLane.lane
        for b in s.enemies {
            let ln = b.x < Int(Layout.midX) ? "left" : "right"
            // a lane whose tower of mine has fallen leads to my King: a threat from the bridge, like the guarded lane
            // x2-defend-all: in double elixir and overtime every lane is watched from the bridge approach
            // value-engine (Isidro, Dec 19 2026: "DONT GET HIT.. no tower damage is our priority"): every push is met from
            // the bridge approach, before it reaches a tower
            let early = ln == guarded || myTowerDown.contains(ln) || (doubleElixir && !off.contains("x2-defend-all")) || !off.contains("value-engine")
            if b.y > river - 50 || (b.y > 560 && Brain.jumper(kindOf(b))) || (early && b.y > river - 110) { threat[ln]!.append(b) }
        }
        // react-at-drop (Isidro, Dec 19 2026: "if oppstibe enemy sets a card down, we should be able to respond to that
        // card placement in half a second"): a deploy clock of theirs at the bridge or on my side is a threat the moment
        // it appears, not ~2 s later when the troop has walked over the river. Cards dropped at their back stay a slow
        // push (answered when they come). Spells (the Fireball flame) are no troop to answer.
        if !off.contains("react-at-drop") {
            for d in recent where d.how == "clock" && s.t - d.t < 1.5 && d.y >= river - Int(Brain.knob("CR_EYE_DROP_REACH", 90)) {
                let ln = d.x < Int(Layout.midX) ? "left" : "right"
                if threat[ln]!.contains(where: { abs($0.x - d.x) < 120 && abs($0.y - d.y) < 160 }) { continue }
                threat[ln]!.append(Blob(x: d.x, y: d.y, size: 8)); clockAt.insert("\(d.x),\(d.y)")
            }
        }
        // Parked = still within 14 px of where a badge was 0.6+ s ago. Frame to frame (0.2 s) a walking troop
        // moves under 14 px and looked parked (Dec 19), so the spell landed behind walkers instead of ahead.
        hist.append((s.t, s.enemies)); hist.removeAll { s.t - $0.t > 1.5 }
        let old = hist.last { s.t - $0.t >= 0.6 }
        func moved(_ b: Blob) -> Bool {
            guard let o = old else { return true }
            return !o.b.contains { abs($0.x - b.x) < 14 && abs($0.y - b.y) < 14 }
        }
        // tank-lane-first (loss review Dec 20, openings of 09-05-47 and 09-33-49: their Giant walked down the left lane while
        // Mini PEKKA went to the right lane against 2-elixir Goblins that were a row deeper; the Giant then took 1720 and
        // 741 HP): a lane with a tank of theirs (named, or a big badge) on my half or at the bridge comes first, and my
        // 4+ elixir tank answers are kept for it: no Mini PEKKA on cheap troops in the other lane.
        let isTank = { (b: Blob) -> Bool in b.size >= 20 || (self.kindOf(b).map { Brain.tanks.contains(CardDB.norm($0)) } ?? false) }
        let tankLanes: Set<String> = off.contains("tank-lane-first") ? [] : Set(["left", "right"].filter { ln in threat[ln]!.contains(where: isTank) })
        // Lanes sorted by danger: nearer my towers first, and a lane whose tower is being hit first.
        let lanes = ["left", "right"].filter { !threat[$0]!.isEmpty }.sorted {
            let ta = tankLanes.contains($0), tb = tankLanes.contains($1)
            if ta != tb { return ta }
            let a = (hurtUntil[$0] ?? 0) > s.t, b = (hurtUntil[$1] ?? 0) > s.t
            if a != b { return a }
            let ya = threat[$0]!.map(\.y).max()!, yb = threat[$1]!.map(\.y).max()!
            if let g = guarded, abs(ya - yb) < 60 { return $0 == g }   // about as deep: the guarded lane first
            return ya > yb
        }
        for lane in lanes {
            let bs = threat[lane]!
            let deepest = bs.max { $0.y < $1.y }!
            // flying attackers (troop detector): ground-only defenders can't touch them
            let airOnly = !bs.isEmpty && bs.allSatisfy { airOf($0) == true }
            let hitsAir = { (c: String) in CardDB.get(c)?.hitsAir == true || CardDB.isSpell(c) }
            // Already answered? my troops close to the attackers, at least as many
            // a bait just dropped at my King's corner does not count as an answer: a tank killer may still be needed
            let near = s.mine.filter { m in bs.contains { abs($0.x - m.x) < 150 && abs($0.y - m.y) < 170 } &&
                !(baitAt.map { s.t - $0.t < 4 && abs(m.x - $0.x) < 120 && abs(m.y - $0.y) < 120 } ?? false) }
            // possibly flying: flagged air, a big blob (a Balloon read as a 50-90 blob, 16-25-16), or their deck has a
            // flyer and this badge is unnamed
            let deckFlies = theirDeck.contains { CardDB.get($0).map(CardDB.flies) ?? false }
            let anyAir = bs.contains { airOf($0) == true || ($0.size >= 40 && kindOf($0) == nil) }
                || (deckFlies && bs.contains { kindOf($0) == nil || airOf($0) != false })
            // no small ground spell (the Log) on a tank or Balloon either: wasted (a Balloon misnamed Giant, 16-25-16)
            let noGroundSpell = anyAir || bs.contains { kindOf($0).map { ["giant", "golem", "elixirgolem", "royalgiant", "pekka", "megaknight", "balloon"].contains(CardDB.norm($0)) } ?? false }
            // my own badges show in only a third of frames: a troop HANDS put in this lane in the last 4 s counts too
            // (16-20-25 88.5 s: Mega Knight fighting at the bridge, Dart Goblin also sent)
            let covered = placed.contains { (c, p) in s.t - p.t < 4 && !CardDB.isSpell(c) && self.lane(of: p.x) == lane
                && bs.allSatisfy { abs($0.x - p.x) < 200 && abs($0.y - p.y) < 280 }
                && (!anyAir || CardDB.get(c)?.hitsAir == true) }
            // x2-defend-all: in double elixir a push counts as answered only by defenders seen standing at it, as many
            // as the attackers plus one (a card I just put down may already be dead; a lost tower now decides the match)
            let x2Tight = doubleElixir && !off.contains("x2-defend-all")
            if (x2Tight ? near.count > bs.count : (near.count >= bs.count || covered)) && (hurtUntil[lane] ?? 0) < s.t { continue }
            // bait-budget (loss review Dec 20: 106 loss moments began at 0-2 elixir; in the 12 s before them bait-king-centre
            // spent the most, 219 elixir, then defend-ranged 137 and defend-swarm 100: a bait, then a defender and another
            // on the same push): a bait that went down in this lane in the last 5 s is this lane's answer while my tower
            // there is not being hit and no tank of theirs walks in it. A tank still gets its answer.
            if !off.contains("bait-budget"), s.t - lastBait(lane) < Brain.knob("CR_EYE_BAIT_HOLD", 5), (hurtUntil[lane] ?? 0) < s.t,
               !bs.contains(where: isTank) { continue }
            let cx = bs.map(\.x).reduce(0, +) / bs.count, cy = bs.map(\.y).reduce(0, +) / bs.count
            // A big troop flashing red when hit (a Giant at my tower) shows as several red spots that the namer all calls
            // the same one-unit card: that is ONE troop, not a pack (Dec 19 Clash Pilot, Training 21:27: Arrows on a lone
            // Giant read as 6 spots; Isidro: "so many mistakes"). Each one-unit kind counts once.
            let units: Int = {
                var singles = Set<String>(), n = 0
                for b in bs {
                    if let k = kindOf(b), (CardDB.get(k)?.count ?? 2) == 1 { if singles.insert(CardDB.norm(k)).inserted { n += 1 } } else { n += 1 }
                }
                return n
            }()
            let packed = units >= 3 && bs.allSatisfy { abs($0.x - cx) < 110 && abs($0.y - cy) < 110 }
            let parked = bs.filter { !moved($0) }.count >= 2
            budget = budgetFor(lane, bs: bs, units: units, packed: packed, tank: bs.contains(where: isTank), s: s)
            // Value's view of this push: its elixir (pushWorth) and what my tower (and my troops there) take from it alone
            // in 10 s (Value.sim)
            let pw = pushWorth(bs)
            let myTw = vMyTower(lane, s)
            let aloneDmg: Double = {
                guard let tw = myTw else { return .infinity }
                let vf = vFrame(s)
                return Value.sim(bs.map { vEnemy($0, mul: vf.mulThem) }, vf.home[lane]!, tw, horizon: 10).dmg10
            }()
            // cheap-push (drain review Dec 20: after 11:23 the bot spent ~94 elixir a match, 97% of it on defence, one 2-4
            // elixir card the moment it could pay, 92% of them leaving 0-1 elixir; elixir sat at 0-2 in 62% of battle
            // frames and nothing was left for a tank or a counter-push). Value's sim decides whether this push needs a
            // card NOW:
            //  idle   my tower (and my troops already there) take CR_EYE_CHEAP_IDLE (25) HP or less from it in the next
            //         10 s: nothing to answer yet (a unit parked at their bridge, a slow tank still 10+ s away, one my
            //         defender already holds, one the tower kills on the way): no defence card; it is weighed again
            //         every frame and answered as soon as it would hurt
            //  cheap  worth CR_EYE_CHEAP_WORTH (2) elixir or less and the tower takes CR_EYE_CHEAP_DMG (150) HP or less:
            //         no card costing more than it is worth + 1 (Spear Goblins on 1.5 elixir of theirs, not Musketeer)
            //  early  (its own switch, answer-at-tower; CR_EYE_CHEAP_ETA, 2.5 s; 0 = off) their front troop is still more than 2.5 s from reaching my
            //         tower (its own speed and range, Value's walk): no defence card yet; it is answered at the tower,
            //         where the tower helps, not met at the bridge one card per elixir. Closed-loop replays (my elixir
            //         and hand follow the plays) of 6 losses + 3 wins after 11:23: elixir 0-2 in 82% -> 62% of frames,
            //         Giants 0 -> 1.4 a match. Not against a jumper (Hog Rider, Ram Rider, Royal Hogs: they cross in a
            //         blink); their tank counts unless CR_EYE_CHEAP_ETA_TANK is 0. tank-in-front's tank still goes.
            // Never while my tower there is down or being hit (hurt-sanity's real hits), on a fresh deploy clock (not
            // named yet), or at 9+ elixir (no sitting at 10).
            if ProcessInfo.processInfo.environment["CR_EYE_PUSH_LOG"] != nil {
                print(String(format: "%6.1fs  PUSH %@ units %d worth %.1f (troops %.1f%@) tower-alone %.0f HP/10 s, elixir %d, deepest y %d, hand %@", s.t, lane,
                             pw.units, pw.all, pw.troop, pw.theirTank ? ", their tank" : "", aloneDmg, e, deepest.y, h.joined(separator: ","))) }
            cheap = nil
            if !off.contains("cheap-push"), !myTowerDown.contains(lane), e < 9, (hurtUntil[lane] ?? 0) < s.t,
               !bs.contains(where: { clockAt.contains("\($0.x),\($0.y)") }) {
                let eta = myTw.map { tw in bs.map { etaToTower($0, tw) }.min() ?? 99 } ?? 0
                var etaHold = Brain.knob("CR_EYE_CHEAP_ETA", 2.5)
                // deploy-lead (Isidro, Dec 20 2026, Duo: troops are "Too slow to land"): answering at the tower must never
                // make my defender late. It is down and loaded (deploy 1 + phone lag 0.35 + margin 0.3 = Brain.leadS, 1.65 s)
                // before their front troop reaches the meet point: the hold ends at CR_EYE_CHEAP_ETA_LEAD (5) s, never under
                // leadS + CR_EYE_MEET_S (1) = 2.65 s, and CR_EYE_ETA_FAST (1) s earlier still against a fast or flying front
                // troop (Hog, Bats, Minions, Balloon, a Prince's charge): 6 s. Retuned Dec 20 for the true walking speed
                // (CardDB.pxPerSecond: the old speeds were ~1.8x too fast, so the old 3.5 s was ~6.2 s of real walking):
                // closed-loop replays of 259 Dec 20 logs, defence drops landing < 1.35 s before contact / tower hits with no
                // answer in that lane / waits at 9+ elixir: old speeds 227 / 232 / 1; true speeds at 3.5 s 224 / 237 / 1,
                // at 5 s 219 / 224 / 0, at 6.25 s 215 / 232 / 0.
                if !off.contains("deploy-lead"), let tw = myTw, let front = bs.min(by: { etaToTower($0, tw) < etaToTower($1, tw) }) {
                    let k = kindOf(front), r = k.flatMap { CardDB.get($0) }
                    let fast = (r?.speed ?? 60) >= 90 || r.map(CardDB.flies) == true || airOf(front) == true || Brain.jumper(k)
                        || ["prince", "darkprince"].contains(CardDB.norm(k ?? ""))
                    etaHold = max(etaHold, Brain.knob("CR_EYE_CHEAP_ETA_LEAD", 5), Brain.leadS + Brain.knob("CR_EYE_MEET_S", 1)) + (fast ? Brain.knob("CR_EYE_ETA_FAST", 1) : 0)
                }
                if aloneDmg <= Brain.knob("CR_EYE_CHEAP_IDLE", 25) { cheap = CheapPush(lane: lane, worth: pw.all, dmg: aloneDmg, idle: true, eta: nil) }
                else if etaHold > 0, !off.contains("answer-at-tower"), !pw.theirTank || Brain.knob("CR_EYE_CHEAP_ETA_TANK", 1) > 0, !bs.contains(where: { Brain.jumper(kindOf($0)) }), eta > etaHold { cheap = CheapPush(lane: lane, worth: pw.all, dmg: aloneDmg, idle: true, eta: eta) }
                else if pw.all <= Brain.knob("CR_EYE_CHEAP_WORTH", 2), aloneDmg <= Brain.knob("CR_EYE_CHEAP_DMG", 150) {
                    cheap = CheapPush(lane: lane, worth: pw.all, dmg: aloneDmg, idle: false, eta: nil) }
            }
            let side = lane == "left" ? "left" : "right"
            let lx = Brain.laneX(lane)
            // Placement that follows the fight (Isidro, Dec 19 2026: "Keeps putting troops IN THE SAME PLACE too middle
            // center" / "Its not strategic. The placing sucks"; 115 phone plays used ~6 fixed spots). Spots are worked out
            // from where the attackers are, toward the middle (into both towers' and the King's range), with a small
            // shift each play so no two are identical.
            let inward = lane == "left" ? 1 : -1
            let jit = { (n: Int) -> Int in (Int(s.t * 7) % (2 * n + 1)) - n }
            func clampX(_ x: Int) -> Int { min(max(x, 170), 790) }
            // Spots stay IN the lane (Isidro after the 22:17 match: "Still putting troops on top center position right in
            // the middle of both lanes"; the 3-tile pull to the middle put Knights at x 540-610 just below the river).
            // My towers stand at (289 / 674, ~903), my King at (482, 1003).
            // a shooter: right behind my tower, a little toward the King, out of the attackers' first reach
            func shooterSpot(_ ay: Int) -> (x: Int, y: Int) { (clampX(lx + inward * 25 + jit(8)), (ay < 760 ? 985 : 1010) + jit(6)) }
            // a melee defender: in the attacker's lane in front of my tower, so the tower shoots while they fight; still
            // across the river = wait for it ~3 tiles before the tower (y ~800), already on my side = right in its path
            func meleeSpot(_ a: Blob, buildingHitter: Bool) -> (x: Int, y: Int) {
                let x = clampX(lx + min(max(a.x - lx, -30), 30) + jit(8))
                if a.y < 680 { return (x, 800 + jit(6)) }
                return (x, min(max(a.y + Arena.badgeToFeet + 40, 780), 880))
            }
            let hitsBuildings = kindOf(deepest).flatMap { CardDB.get($0)?.buildingsOnly } ?? (deepest.size >= 20)
            let melee = meleeSpot(deepest, buildingHitter: hitsBuildings)
            // --- counter table (data/counters.json): the named attacker's listed counters, best first, at their spot.
            // Cards the table says to keep away from these attackers are left out of every rule below as well.
            let avoid = Counters.avoid(bs.compactMap(kindOf))
            // tank-lane-first: the other lane holds their tank and this one does not: my 4+ elixir tank answers wait for it
            let saveForTank = !tankLanes.isEmpty && !tankLanes.contains(lane)
            let tankAnswers = Set((CardDB.tankKillers(myDeck) + CardDB.miniTanks(myDeck) + CardDB.buildings(myDeck)).filter { Brain.cost($0) >= 4 }.map(CardDB.norm))
            let allowed = { (c: String) in !avoid.contains(CardDB.norm(c)) && !(saveForTank && tankAnswers.contains(CardDB.norm(c))) }
            let can = { (c: String) in have(c) && allowed(c) }
            // --- wake my King (arena tactics): a named ground attacker that hits troops follows a cheap bait to my King's
            // corner and walks into my King's range; a King that is hit shoots for the rest of the match. Only with the
            // detector's name (a Hog would ignore the bait), and before it reaches my tower. Suggested for 1 s (so the
            // hysteresis can show it), then not again for 6 s.
            let baitFresh = baitAt.map { s.t - $0.t < 1 } ?? true, baitStale = baitAt.map { s.t - $0.t > 6 } ?? true
            if myTowerDown.isEmpty, !kingHit, baitFresh || baitStale, deepest.y < 790,
               let k = kindOf(deepest), let r = CardDB.get(k), r.type == "Troop", r.buildingsOnly != true, !CardDB.flies(r) {
                let splash = ["wizard", "executioner", "bowler", "witch", "bomber", "babydragon"].contains(CardDB.norm(k))
                let bait = Arena.kingCorner(lane, splashAttacker: splash)
                if Arena.tiles(deepest.x, deepest.y + Arena.badgeToFeet, bait.x, bait.y) <= 5,
                   let c = h.first(where: { ["guards", "skeletons", "speargoblins", "goblins"].contains(CardDB.norm($0)) && can($0) }) {
                    if baitStale { baitAt = (bait.x, bait.y, s.t) }
                    if let p = play(c, bait.x, bait.y, "touching my King's \(side) corner", "defend-king-bait",
                                "\(k) coming \(side): \(c) at my King's corner pulls it into my King's range; a King that is hit shoots for the rest of the match.") { return p }
                }
            }
            // ground-only troops and spells never go at something that may fly
            let canHit = { (c: String) in can(c) && (!anyAir || hitsAir(c)) }
            // race-push (Value.swift): my push takes a tower clearly first and the crowns say that wins: add to it or
            // delay theirs cheaply instead of a full defence
            if let r = racePush(s, lane: lane, hand: h, e: e) { return r }
            // --- tank-in-front (Isidro, Dec 20 2026: "we arent using high elixir troops still. we need to use them as
            // distractions so our back troops can take out attackers. be smart about it"; 51 iPhone 12 matches after 11:23:
            // 0.6 Giants a match, 92% of defence plays left 0-1 elixir): against a real push of troop-hitters (2+ units
            // worth 3+ elixir, or 5+ elixir) on my half, my highest-HP card goes IN FRONT, in the lane between them and my
            // tower, so they lock onto it; then ONE shooter behind my tower kills them while it soaks (defence-budget lets
            // that pair through); the tank that survives walks on as the counter-push (the counter-push and Giant rules).
            // A tank only when the push is worth its elixir (Value's estimate: cost <= their worth + CR_EYE_TANK_SLACK, 0):
            // no Giant on 2-elixir Skeletons. Not against their building-hitter or tank (tank-lane-first, defend-tank).
            if !off.contains("tank-in-front"), let tif = tankInFront(lane, bs: bs, pw: pw, deepest: deepest, hand: h, e: e, s: s,
                                                                      melee: melee, shooter: shooterSpot(cy), canPlay: can, canHit: canHit, allowed: allowed,
                                                                      otherQuiet: lanes.count == 1, airOnly: airOnly,
                                                                      spellPack: packed && CardDB.smallSpells(h).contains(where: { can($0) && !(noGroundSpell && Brain.groundOnlySpell($0)) })) {
                return tif      // a "wait" here is kept by raw(): under 1 elixir more for the tank, not another cheap card
            }
            // bait-king-centre (Isidro, Dec 19 2026: "use bait close to king tower center of the lanes so both towers can
            // give firepower to defend", "Lets use BAIT cards alot"): an attacker that hits troops, still before my tower,
            // follows a cheap bait (a 3-elixir-or-less troop, or a building) low by my King's corner, between the lanes,
            // where both towers and the King fire on it. When the King's corner is farther from it than my tower, the bait
            // goes a few tiles in front of my tower toward the middle instead (it would lock onto the tower first).
            let troopHitter = kindOf(deepest).map { k in CardDB.get(k).map { $0.buildingsOnly != true && $0.type == "Troop" } ?? false }
                ?? (deepest.size < 20)
            if troopHitter, deepest.y < 800, !off.contains("bait-king-centre") {
                // the attacker must be able to hit the bait: a flying bait only for an attacker that hits air
                let atkHitsAir = kindOf(deepest).flatMap { CardDB.get($0)?.hitsAir } ?? false
                // bait-budget: a bait leaves CR_EYE_BAIT_FLOOR (3) elixir for one real defender; else the defenders below
                // answer alone (one real defender, not bait + defender)
                let floor = off.contains("bait-budget") ? 0 : Int(Brain.knob("CR_EYE_BAIT_FLOOR", 3))
                let baits = h.filter { c in guard canHit(c), e - Brain.cost(c) >= floor, let r = CardDB.get(c) else { return false }
                    return (r.type == "Troop" && r.buildingsOnly != true && r.elixir <= 3 && (!CardDB.flies(r) || atkHitsAir))
                        || !CardDB.buildings([c]).isEmpty }
                    .sorted { (Brain.cost($0), CardDB.buildings([$0]).count) < (Brain.cost($1), CardDB.buildings([$1]).count) }
                if let c = baits.first {
                    let building = !CardDB.buildings([c]).isEmpty
                    let feet = (x: deepest.x, y: deepest.y + Arena.badgeToFeet)
                    let splash = kindOf(deepest).map { ["wizard", "executioner", "bowler", "witch", "bomber", "babydragon", "valkyrie"].contains(CardDB.norm($0)) } ?? false
                    let king = building ? Value.baitSpots(lane, building: true)[0] : Arena.kingCorner(lane, splashAttacker: splash)
                    let tw = (x: lx, y: 903)
                    let low = Arena.tiles(feet.x, feet.y, king.x, king.y) <= Arena.tiles(feet.x, feet.y, tw.x, tw.y) + 1
                    let p = low ? king : (x: lx + inward * 70, y: min(max(feet.y + 40, 790), 900))
                    // no-top-middle (Duo 103435: all 8 baits went to this fallback, (356/606, 790-898), high between the
                    // lanes): a bait only goes to the LOW King spots; when the attacker would reach my tower first, no
                    // bait: the in-lane defenders below answer it
                    if low || off.contains("no-top-middle"), let m = play(c, p.x, p.y, low ? "low by my King's \(side) corner (bait)" : "in front of my \(side) tower, toward the middle (bait)", "bait-king-centre",
                                    "\(kindOf(deepest) ?? "Attacker") coming \(side): \(c) baits it \(low ? "to my King's corner" : "off my tower") so both towers and the King fire on it before it touches a tower.") { return m }
                }
            }
            // escort-first (opponent review Dec 20: vs Giant decks we went 100-72; in the 88 lost/drawn tower moments their
            // Giant led, 61 had Arrows in hand and affordable while Goblins walked with it, and the counter table's
            // "keep Mini PEKKA away from Goblins" kept my Mini PEKKA off the Giant: the Giant got Spear Goblins, Archers and
            // Minions instead, 74 times). Their tank walking with a cheap swarm (Goblins, Skeletons, Bats, Minions, Spear
            // Goblins) on my half: the small spell clears the swarm first (2 rows ahead while it walks); then nothing keeps
            // the tank killer away and the counter table sends it onto the tank.
            if !off.contains("escort-first"), let tk = bs.first(where: isTank) {
                let esc = bs.filter { b in !isTank(b) && Arena.tiles(b.x, b.y, tk.x, tk.y) <= 3.5 && b.y >= river - 40
                    && (kindOf(b).map { k in Brain.threatClass(k) == .swarm || (Brain.threatClass(k) == .air && (CardDB.get(k)?.count ?? 1) >= 2) } ?? false) }
                let worth = Set(esc.compactMap(kindOf)).map { CardDB.elixir($0) }.reduce(0, +)
                if esc.count >= 2, worth >= 2, let sp = CardDB.smallSpells(h).first(where: { have($0) && !avoid.contains(CardDB.norm($0)) && Brain.cost($0) <= worth + 1
                        && !(esc.contains { airOf($0) == true } && Brain.groundOnlySpell($0)) }) {
                    let ex = esc.map(\.x).reduce(0, +) / esc.count, ey = esc.map(\.y).reduce(0, +) / esc.count
                    let walking = esc.contains(where: moved) && ey <= 820
                    let ay = Arena.rolls(sp) ? ey + 88 : min(ey + Arena.badgeToFeet + (walking ? 57 : 0), 1030)
                    let names = Array(Set(esc.compactMap(kindOf))).sorted().joined(separator: " + ")
                    oppNote(key: sp + "|escort-first", String(format: "%6.1fs  ESCORT-FIRST %@ @ (%d,%d) on %@ with their %@, elixir %d", s.t, sp, ex, ay, names, kindOf(tk) ?? "tank", e))
                    if let p = play(sp, ex, ay, (walking ? "2 rows ahead of " : "on ") + "the \(names) walking with their \(kindOf(tk) ?? "tank")", "escort-first",
                                    "Their \(kindOf(tk) ?? "tank") comes \(side) with \(names): \(sp) clears the escort first, then my tank killer can go onto the tank.") { return p }
                }
            }
            if let m = counterMove(bs, lane: lane, hurt: (hurtUntil[lane] ?? 0) > s.t, moved: moved, can: canHit) { return m }
            if packed, let sp = CardDB.smallSpells(h).first(where: { can($0) && !(noGroundSpell && Brain.groundOnlySpell($0)) }) {
                // aim at the feet (~60 px below the badges); the Log / Barbarian Barrel just below them, to roll up through
                let feet = Arena.rolls(sp) ? 88 : Arena.badgeToFeet
                if parked || cy > 820 {
                    if let p = play(sp, cx, cy + feet, "on the \(bs.count) troops parked in the \(side) lane", "arrows-locked",
                                "\(bs.count) small troops bunched and not moving: one \(sp) kills them all (\(Brain.cost(sp)) elixir for more).") { return p }
                }
                let ly = Arena.rolls(sp) ? cy + feet : min(cy + feet + 57, 1000)   // lead 2 rows along their path
                if let p = play(sp, cx, ly, "2 rows ahead of the \(bs.count) troops walking down the \(side) lane", "arrows-lead",
                            "\(bs.count) small troops bunched; lead the spell 2 tiles for the lag.") { return p }
            }
            // fireball-use (loss review Dec 20: the Duo deck carries Fireball and no rule ever played it, so it sat in hand
            // and blocked a slot): a pack of 2+ units it hits for at least its own cost (Musketeer + Archers, Wizard +
            // anything, Barbarians, Three Musketeers, a hut and its goblins). Aimed at the pack's feet, 1 tile ahead when
            // it walks.
            if !off.contains("fireball-use"), let sp = Brain.bigSpells(h).first(where: can),
               let tg = bigSpellTarget(sp, s, { b in bs.contains { $0.x == b.x && $0.y == b.y } }),
               tg.units >= 2, tg.worth + (tg.tower == nil ? 0 : 1) >= Double(Brain.cost(sp)) - Brain.knob("CR_EYE_BIGSPELL_MARGIN", 0) {
                let lead = bs.contains(where: moved) ? 28 : 0
                if let p = play(sp, tg.x, min(tg.y + lead, 1030), "on the \(tg.names.joined(separator: " + ")) in the \(side) lane", "defend-fireball",
                                String(format: "\(sp) hits %d of their units worth ~%.1f elixir for \(Brain.cost(sp)).", tg.units, tg.worth)) { return p }
            }
            if packed, let c = CardDB.swarmAnswers(h).first(where: canHit) {
                // a card that deals damage where it lands (Mega Knight, Electro Wizard: data/card-facts.json) goes right on
                // the pack once it is over the river (Isidro, Dec 19 2026: "The mega knight causes damage when it lands on
                // troops.. facts like that we should take into account when strategizing")
                if CardFacts.landsWithDamage(c), cy >= Int(Layout.riverY) - 20,
                   let p = play(c, cx, min(cy + Arena.badgeToFeet, 1030), "right on the \(bs.count) troops in the \(side) lane", "defend-land-on",
                                "\(bs.count) troops coming \(side): \(c) deals damage where it lands, so it drops right on them.") { return p }
                let sp = shooterSpot(cy)
                if let p = play(c, sp.x, sp.y, "behind my \(side) tower, King side", "defend-swarm",
                            "\(bs.count) troops coming \(side); a ranged troop behind the tower lets the tower help.") { return p }
            }
            // Single / big attacker: tank killer in its path, placed ~2 tiles early
            if airOnly, let c = (CardDB.airHitters(h) + CardDB.buildings(h).filter(hitsAir)).first(where: can) {
                // a building in the middle; an air troop between my tower and King, out of the flyers' reach
                let p = CardDB.buildings(h).contains(c) ? Arena.buildingSpot(lane, attackerBadgeY: deepest.y, attacker: kindOf(deepest)) : Arena.towerKingGap(lane)
                if let p = play(c, p.x, p.y, "against the flyers in the \(side) lane", "defend-air",
                            "Flying attackers \(side) (\(bs.compactMap(kindOf).joined(separator: ", "))): only troops that hit air can answer.") { return p }
            }
            // fix 5 (ultimate deck): an unnamed big badge (a tank or a pack, size 20+) gets Inferno Tower first; named
            // tanks already got the counter table's answer
            if !airOnly, kindOf(deepest) == nil, deepest.size >= 20,
               let c = CardDB.buildings(h).first(where: { CardDB.norm($0) == "infernotower" && can($0) }) {
                let p = Arena.buildingSpot(lane, attackerBadgeY: deepest.y, attacker: kindOf(deepest))
                if let p = play(c, p.x, p.y, "middle, 4 tiles below the river", "defend-tank-inferno",
                            "A big attacker crossing \(side): Inferno Tower melts tanks and pulls it into both towers' range.") { return p }
            }
            if !airOnly, !anyAir, let c = CardDB.tankKillers(h).first(where: can) {
                if let p = play(c, melee.x, melee.y, "in the \(side) lane, in front of my tower", "defend-tank",
                            "Attacker crossing \(side). \(c) in its path kills tanks; survivors counter-push for free.") { return p }
            }
            // a Royal Giant shoots a building from the bridge, out of my towers' reach: no pull against it
            let royalGiant = kindOf(deepest).map { CardDB.norm($0) == "royalgiant" } ?? false
            if !royalGiant, let c = CardDB.buildings(h).first(where: { can($0) && (!airOnly || hitsAir($0)) }) {
                // middle, 4 tiles below the river: the attacker turns to it and walks into both towers' range
                let p = Arena.buildingSpot(lane, attackerBadgeY: deepest.y, attacker: kindOf(deepest))
                if let p = play(c, p.x, p.y, "middle, 4 tiles below the river", "defend-building",
                            "Attacker crossing \(side). \(c) in the middle pulls it off my tower into range of both towers.") { return p }
            }
            // no 6+ elixir troop (Mega Knight) for a cheap or unknown threat (16-25-16 75.9 s: Mega Knight at a Dart Goblin)
            let big = (hurtUntil[lane] ?? 0) > s.t || deepest.size >= 20 || (kindOf(deepest).map { Brain.cost($0) >= 5 } ?? false)
            // a big ground attacker (Giant, Elixir Golem) still gets the mini tank when a flyer comes with it (board match
            // 18-21-41: Mega Knight sat in hand all match while Giant + Balloon pushes took both towers)
            if !airOnly, !anyAir || big, let c = CardDB.miniTanks(h).first(where: { can($0) && (Brain.cost($0) <= 4 || big) }) {
                if CardFacts.landsWithDamage(c), deepest.y >= Int(Layout.riverY) - 20,
                   let p = play(c, deepest.x, min(deepest.y + Arena.badgeToFeet, 1030), "right on the attacker in the \(side) lane", "defend-land-on",
                                "Attacker crossing \(side): \(c) deals damage where it lands, so it drops right on it.") { return p }
                if let p = play(c, melee.x, melee.y, "in the \(side) lane, in front of my tower", "defend-knight",
                            "Attacker crossing \(side); \(c) is the cheapest troop that can hold it.") { return p }
            }
            // fix 4 (ultimate deck): a Hog, Ram, Giant, Royal Giant or Balloon ignores a cheap troop beside it
            let buildingsOnly = kindOf(deepest).flatMap { CardDB.get($0)?.buildingsOnly } ?? false
            if !buildingsOnly, let c = CardDB.distractions(h).first(where: { can($0) && (!airOnly || hitsAir($0)) }) {
                let p = Arena.kite(lane, attacker: deepest)   // 3 tiles beside it, toward the middle
                if let p = play(c, p.x, p.y, "3 tiles beside the attacker, toward the middle", "kite-centre",
                            "Pull the attacker away from my tower into range of both towers.") { return p }
            }
            if let c = CardDB.airHitters(h).first(where: can) {
                let p = airOnly ? Arena.towerKingGap(lane) : shooterSpot(deepest.y)
                if let p = play(c, p.x, p.y, airOnly ? "between my \(side) tower and my King" : "behind my \(side) tower", "defend-ranged",
                            "Attacker crossing \(side); answer before it reaches the tower.") { return p }
            }
            // cheap-push: the defenders were held back on purpose: my tower handles this one
            if let c = cheap, c.blocked {
                let w = Suggestion(action: "wait", rule: "cheap-push",
                                   reason: c.eta.map { String(format: "Their %@ push (~%.1f elixir) is still ~%.1f s from my tower: answer it at the tower, where the tower helps, not at the bridge; keep the elixir till then.", lane, c.worth, $0) }
                                                  ?? (c.idle ? String(format: "Their %@ push (~%.1f elixir) takes ~%.0f HP off my tower in the next 10 s: nothing to answer yet; keep the elixir and answer it when it would hurt.", lane, c.worth, c.dmg)
                                                  : String(format: "Their %@ push is worth ~%.1f elixir and my tower takes ~%.0f HP from it alone: no card worth more than it; keep the elixir.", lane, c.worth, c.dmg)))
                cheap = nil; budget = nil
                if collecting { vCands.append(w); continue }
                return w
            }
            cheap = nil
            // defence-budget: the defenders were held back, not missing
            if let b = budget, b.blocked {
                let w = Suggestion(action: "wait", rule: "defence-budget",
                                   reason: String(format: "held: %@ already defending %@ (went down %.1f s ago); one defender per push.", b.last, lane, s.t - b.lastT))
                budget = nil
                if collecting { vCands.append(w); continue }
                return w
            }
            budget = nil
            // the real reason (Duo 2026-12-21: "8 elixir is not enough for Mini PEKKA" while it could pay for it)
            let defenders = CardDB.tankKillers(h) + CardDB.miniTanks(h) + CardDB.distractions(h) + CardDB.airHitters(h)
            var seenD = Set<String>(); let uniq = defenders.filter { seenD.insert($0).inserted }
            let ready = uniq.filter(have), need = uniq.first ?? "a defender"
            let why: String
            if uniq.isEmpty { why = "no card in hand that defends it" }
            else if ready.isEmpty { why = "\(e) elixir is not enough for \(need) (\(Brain.cost(need)))" }
            else if let a = ready.first(where: { avoid.contains(CardDB.norm($0)) }), ready.allSatisfy({ !allowed($0) }) {
                why = "\(a) is a bad match for \(bs.compactMap(kindOf).first ?? "them") (counter table)" }
            else if ready.allSatisfy({ !allowed($0) }) { why = "\(ready[0]) is kept for their tank in the other lane" }
            else if ready.allSatisfy(openCapped) { why = "the opening cap (first 5 s, \(Int(Brain.knob("CR_EYE_OPEN_SPEND", 4))) elixir until a play of theirs is seen) holds \(ready[0])" }
            else if anyAir, !ready.contains(where: hitsAir) { why = "it flies (or is a big unread unit) and \(ready.joined(separator: ", ")) can't hit air" }
            else { why = "\(ready.joined(separator: ", ")) ready, but no defence spot fits this attacker" }
            let w = Suggestion(action: "wait", rule: "defend-wait",
                              reason: "Attacker \(side): \(why); wait and let the tower work.")
            // collecting: the other lane and the attack rules get their say too (the value engine weighs them)
            if collecting { vCands.append(w); continue }
            return w
        }
        budget = nil; cheap = nil

        // --- finish a low enemy tower with Arrows (L5 Arrows ~ finisher under ~40 HP)
        for (lane, hp) in [("left", s.enemyLeft), ("right", s.enemyRight)] {
            if let hp, hp <= 40, let sp = CardDB.smallSpells(h).first(where: have),
               off.contains("finish-sanity") || !(finishRubble.contains(lane) || finishFailed.contains(lane)) {
                let t = Arena.theirTower(lane)   // the tower's ground centre, not its picture
                if let p = play(sp, t.x, t.y, "on their \(lane) tower (\(hp) HP)", "arrows-finish",
                            "A tower can't dodge: \(sp) finishes it and hit what stands next to it.") { return p }
            }
        }

        if !off.contains("fireball-use"), let sp = Brain.bigSpells(h).first(where: have), let dmg = CardDB.get(sp)?.damage {
            // fireball-use: a tower of theirs it finishes (its crown-tower share), unless that number is rubble or a
            // finishing spell already failed there (finish-sanity)
            // my spell at its own level (a Fireball's crown-tower share does not grow with THEIR tower's level)
            let reach = (myLevel(sp).map { CardDB.atLevel(dmg, sp, $0) } ?? Double(dmg) * vMul("them", base: Value.princessHP1)) * Value.towerShare(sp)
            for (lane, hp) in [("left", s.enemyLeft), ("right", s.enemyRight)] {
                guard let hp, Double(hp) <= reach, !enemyTowerDown.contains(lane),
                      off.contains("finish-sanity") || !(finishRubble.contains(lane) || finishFailed.contains(lane)) else { continue }
                let t = Arena.theirTower(lane)
                if let p = play(sp, t.x, t.y, "on their \(lane) tower (\(hp) HP)", "fireball-finish",
                                String(format: "\(sp) takes ~%.0f off a tower: it finishes this one.", reach)) { return p }
            }
            // fireball-use: a pack on their half (support behind their tank, a hut and its goblins), keeping elixir for a
            // defender after it; it also counts a tower it hits
            if e - Brain.cost(sp) >= max(2, reserve - 1),
               let tg = bigSpellTarget(sp, s, { $0.y >= 230 && $0.y < river - 20 }), tg.units >= 2,
               tg.worth + (tg.tower == nil ? 0 : 1) >= Double(Brain.cost(sp)) {
                if let p = play(sp, tg.x, tg.y, "on the \(tg.names.joined(separator: " + ")) on their side" + (tg.tower.map { " (and their \($0) tower)" } ?? ""), "fireball-pack",
                                String(format: "\(sp) hits %d of their units worth ~%.1f elixir for \(Brain.cost(sp))", tg.units, tg.worth) + (tg.tower == nil ? "." : " and their tower.")) { return p }
            }
        }

        // --- tank-support (see supportReady): back my push tank against what threatens it, behind it
        if !off.contains("tank-support"), let g = giant {
            let ln = lane(of: g.x)
            let near = s.enemies.filter { Arena.tiles($0.x, $0.y, g.x, g.y) <= 4 }
            let named = near.compactMap { b in kindOf(b).map { (b: b, k: $0) } }
            let classes = named.compactMap { Brain.threatClass($0.k) }
            var th: TankThreat? = classes.contains(.air) ? .air : classes.contains(.swarm) ? .swarm : classes.contains(.killer) ? .killer
                : (near.filter { kindOf($0) == nil }.count >= 3 ? .swarm : nil)
            var aim: (x: Int, y: Int)? = nil
            // the swarm memory: a fresh drop of theirs next to my tank is answered at once (pre-aimed between the drop and
            // my tank, where the swarm spreads to hit it)
            if let d = lastDrop, s.t - d.t < 1.0, d.cost <= 5, !tankKilledBy.isEmpty, Arena.tiles(d.x, d.y, g.x, g.y) <= 4.5 {
                th = .swarm; aim = ((2 * d.x + g.x) / 3, (2 * d.y + g.y) / 3 + Arena.badgeToFeet / 2)
            }
            let backed = myPlays.filter { $0.lane == ln && $0.t >= tankPushT && ["tank-support", "air-behind-giant"].contains($0.rule) }
            let frac = s.elixirFrac ?? Double(e), perE = doubleElixir ? 1.4 : 2.8
            if let th, backed.count < 2, (supportCut[ln] ?? 0) < s.t {
                for c in Brain.supportFor(th, h) where have(c) {
                    var x = g.x, y = min(g.y + 90, 960), spot = "behind my \(giantName) in the \(ln) lane"
                    if CardDB.isSpell(c) {
                        let grp = near.filter { b in th != .swarm || kindOf(b).map { Brain.threatClass($0) == .swarm || Brain.threatClass($0) == .air } ?? true }
                        if let a = aim { (x, y) = a; spot = "between their fresh drop and my \(giantName)" }
                        else if !grp.isEmpty { x = grp.map(\.x).reduce(0, +) / grp.count; y = grp.map(\.y).reduce(0, +) / grp.count + Arena.badgeToFeet; spot = "on their swarm at my \(giantName)" }
                        else { continue }
                    }
                    let what = named.first(where: { Brain.threatClass($0.k) == th })?.k ?? (aim != nil ? "fresh drop" : "unnamed \(th.rawValue)")
                    oppNote(key: c + "|tank-support", String(format: "%6.1fs  TANK-SUPPORT %@ %@ @ (%d,%d) vs their %@ (%@) near my %@ at (%d,%d), elixir %.1f", s.t, c, CardDB.isSpell(c) ? "spell" : "troop", x, y, what, th.rawValue, giantName, g.x, g.y, frac))
                    if let p = play(c, x, y, spot, "tank-support",
                                    "Their \(what) went for my \(giantName) (\(th.rawValue)): \(c) answers it" + (tankKilledBy.isEmpty ? "." : " (it killed my tank before: \(tankKilledBy.joined(separator: ", "))).")) { return p }
                }
                // cut losses: their counter is on my tank and nothing that answers it comes within ~1 s
                let onTank = near.contains { Arena.tiles($0.x, $0.y, g.x, g.y) <= 2.5 }
                if onTank, !Brain.supportFor(th, h).contains(where: { Double(Brain.cost($0)) <= frac + 1 / perE }), (supportCut[ln] ?? 0) < s.t {
                    supportCut[ln] = s.t + Brain.knob("CR_EYE_CUT_S", 6)
                    do {
                        oppNote(String(format: "%6.1fs  TANK-CUT %@ lane: their %@ (%@) on my %@, nothing answers it at %.1f elixir: no more cards after it for %.0f s", s.t, ln, named.first(where: { Brain.threatClass($0.k) == th })?.k ?? "unnamed", th.rawValue, giantName, frac, Brain.knob("CR_EYE_CUT_S", 6))) }
                }
            } else if th == nil, backed.isEmpty, g.y > 520, g.y < 760, (supportCut[ln] ?? 0) < s.t {
                // crossing the bridge: one support from their likely hand (air in their cycle = an air-hitter)
                let lt = likelyThreat()
                for c in Brain.supportFor(lt == .swarm ? nil : lt, h) where !CardDB.isSpell(c) && have(c) && e - Brain.cost(c) >= reserve - 1 {
                    oppNote(key: c + "|tank-support", String(format: "%6.1fs  TANK-SUPPORT %@ behind my %@ at (%d,%d) as it crosses (their likely: %@), elixir %.1f", s.t, c, giantName, g.x, g.y, lt?.rawValue ?? "-", frac))
                    if let p = play(c, g.x, min(g.y + 90, 900), "right behind my \(giantName) in the \(ln) lane", "tank-support",
                                    "My \(giantName) is crossing: \(c) behind it" + (lt.map { " for their likely \($0.rawValue)" } ?? "") + ".") { return p }
                }
            }
        }

        // --- punish (see punishWindow): follow through on a live push of mine, and start one while they are low
        if !off.contains("punish"), !hurtUntil.values.contains(where: { $0 > s.t }) {
            let win = punishWindow(s)
            // a push of mine across the river (a defender that only stands at my bridge is not one)
            let live = s.mine.filter { $0.y < Int(Layout.riverY) - 10 && $0.size >= 8 }.min { $0.y < $1.y }
                ?? giant.flatMap { $0.y < Int(Layout.riverY) - 10 ? Blob(x: $0.x, y: $0.y, size: 10) : nil }
            let theirSide = !s.enemies.contains(where: { $0.y > river - 50 })
            let frac = s.elixirFrac ?? Double(e)
            func note(_ c: String, _ what: String) {
                do {
                    oppNote(key: c + "|punish", String(format: "%6.1fs  PUNISH %@ %@ | window: %@ | their elixir ~%.1f (trusted %@) | mine %.1f", s.t, c, what, win ?? "none (follow-through)", enemyElixir, elixirTrusted ? "yes" : "no", frac)) }
            }
            if let m = live, (supportCut[lane(of: m.x)] ?? 0) < s.t, theirSide || win != nil {
                let ln = lane(of: m.x)
                // one card at a time: CR_EYE_FOLLOW_GAP (2.5) s apart in the window, CR_EYE_FOLLOW_GAP_OUT (6) s outside it
                let gap = win != nil ? Brain.knob("CR_EYE_FOLLOW_GAP", 2.5) : Brain.knob("CR_EYE_FOLLOW_GAP_OUT", 6)
                let recent = myPlays.contains { $0.lane == ln && s.t - $0.t >= 0 && s.t - $0.t < gap }
                let connecting = enemyTowerDown.contains(ln) ? m.y < 450 : m.y < 560
                // outside the window only a real push is followed: my tank, or 2+ troops of mine past the river there
                let real = giant.map { abs($0.x - m.x) < 90 && abs($0.y - m.y) < 110 } == true
                    || s.mine.filter { lane(of: $0.x) == ln && $0.y < Int(Layout.riverY) - 10 && $0.size >= 8 }.count >= 2
                // (in the window too: a lone troop just over the river is no push to pour cards after)
                // outside the window a slow win condition in hand gets the elixir instead (giant-push at 8): closed-loop
                // replays had Giants 45 -> 31 a 45-match set while follow-through spent it on cheap supports
                let tankWaits = win == nil && !off.contains("tank-support")
                    && CardDB.winConditions(h).contains { (CardDB.get($0)?.speed ?? 45) <= 45 && !CardDB.isSpell($0) }
                if !recent, !tankWaits, connecting || real, win != nil || (connecting && real) {
                    // in the window keep CR_EYE_PUNISH_KEEP (2) for the next defence while the guess says they are low (a
                    // guess), nothing when they just spent 6+ (seen); outside it, the reserve + 1
                    let keep = win.map { $0.hasPrefix("they just spent") ? 0 : Int(Brain.knob("CR_EYE_PUNISH_KEEP", 2)) } ?? reserve + 1
                    if win != nil, m.y < 600 {
                        let pack = s.enemies.filter { Arena.tiles($0.x, $0.y, m.x, m.y) <= 3.5 && $0.y < river }
                        if pack.count >= 2, let sp = CardDB.smallSpells(h).first(where: { have($0) && e - Brain.cost($0) >= keep }) {
                            let cx = pack.map(\.x).reduce(0, +) / pack.count, cy = pack.map(\.y).reduce(0, +) / pack.count + Arena.badgeToFeet
                            note(sp, "spell on their defenders at (\(cx),\(cy))")
                            if let p = play(sp, cx, cy, "on their \(pack.count) defenders at my push", "punish",
                                            "Punish (\(win!)): \(sp) clears their defence so my push connects.") { return p }
                        }
                    }
                    for c in CardDB.supportBehind(h) + CardDB.tankKillers(h).filter({ !Brain.fragileRanged($0) }) + CardDB.miniTanks(h)
                    where have(c) && e - Brain.cost(c) >= keep && (win == nil || hardCounter(c) == nil) {
                        note(c, "behind my push at (\(m.x),\(m.y))")
                        if let p = play(c, m.x, min(m.y + 90, 900), "behind my troop in the \(ln) lane (follow-through)", "punish",
                                        win.map { "Punish (\($0)): \(c) backs my push while they can't answer." } ?? "Follow-through: my push is at their \(ln) tower; \(c) behind it keeps it hitting.") { return p }
                    }
                }
            } else if let w = win, live == nil, theirSide {
                // start one: opposite to where they just committed elixir on their side, else their weakest standing tower
                let l = enemyTowerDown.contains("left") ? 99999 : (s.enemyLeft ?? 9999), r = enemyTowerDown.contains("right") ? 99999 : (s.enemyRight ?? 9999)
                var ln = l <= r ? "left" : "right"
                if let big = theirPlays.last(where: { s.t - $0.t < 4 && $0.cost >= 4 && $0.y < river }) { ln = lane(of: big.x) == "left" ? "right" : "left" }
                let keep = w.hasPrefix("they just spent") ? 0 : Int(Brain.knob("CR_EYE_PUNISH_KEEP", 2))
                for c in CardDB.winConditions(h) + CardDB.tankKillers(h).filter({ !Brain.fragileRanged($0) }) where have(c) && e - Brain.cost(c) >= keep && hardCounter(c) == nil {
                    let b = Arena.bridgeHead(ln)
                    note(c, "starts a push at the \(ln) bridge")
                    if let p = play(c, b.x, b.y, "at the \(ln) bridge (punish)", "punish", "Punish (\(w)): \(c) at the \(ln) bridge before they refill.") { return p }
                }
            }
        }

        // --- air-hitter behind MY GIANT as it crosses the bridge (Minions were their best answer to it)
        // fix 2 (ultimate deck): only a slow tower-hitter (speed 45 or less) is followed; a Hog plus a Musketeer is an
        // 8-elixir push that leaves no defence
        if off.contains("tank-support"), let g = giant, g.y > 500, g.y < 800, (CardDB.get(giantName)?.speed ?? 45) <= 45 {
            let ln = lane(of: g.x)
            if let c = CardDB.supportBehind(h).first(where: { have($0) && e - Brain.cost($0) >= reserve - 1 }) {
                if let p = play(c, g.x, min(g.y + 90, 900), "right behind my \(giantName) in the \(ln) lane", "air-behind-giant",
                            "My \(giantName) is crossing: an air-hitter behind it stops Minions and swarms from killing it.") { return p }
            }
        }

        // --- pocket push once an enemy tower is down. Alone in the pocket: only a win condition or a sturdy tank killer.
        // Ranged support (Musketeer) only goes in BEHIND a troop of mine already there (Dec 19: a lone Musketeer in
        // the pocket was killed at once by a troop dropped on it).
        for lane in ["left", "right"] where enemyTowerDown.contains(lane) {
            let pocket = CardDB.winConditions(h) + CardDB.tankKillers(h).filter { !Brain.fragileRanged($0) }
            for c in pocket where have(c) && (e - Brain.cost(c) >= reserve || e >= 9) {
                if let p = play(c, Brain.laneX(lane), 420, "deep in the \(lane) pocket", "pocket-push",
                            "Their \(lane) tower is down: dropped in the pocket it walks straight to the King.") { return p }
            }
            if let lead = s.mine.filter({ self.lane(of: $0.x) == lane && $0.y < 560 && $0.size >= 8 }).max(by: { $0.size < $1.size }),
               let c = CardDB.supportBehind(h).first(where: { have($0) && Brain.fragileRanged($0) && e - Brain.cost($0) >= reserve }) {
                if let p = play(c, lead.x, min(lead.y + 90, 640), "behind my troop in the \(lane) pocket", "pocket-support",
                            "My troop is in their \(lane) pocket: \(c) behind it adds damage while it soaks the hits.") { return p }
            }
        }

        // --- hut-kill (Isidro, Dec 19 2026: "Yes, kill the huts"; match 15-24-43: 3 Goblin Huts and 2 Tombstones kept
        // sending troops into both lanes and the bot only ever answered the troops). A spawner building that keeps
        // making troops is hit at the source: a building-hitter (Giant) or a sturdy troop (Mini PEKKA, Knight) goes
        // to it, when nothing of theirs is on my side and elixir for a defender stays. Only where it can reach: in
        // their pocket once that tower is down, or at the bridge when the spawner stands in front of their tower
        // (the Giant takes the nearest building). Never a spell on a building.
        let spawners: Set<String> = ["goblinhut", "furnace", "barbarianhut", "tombstone"]
        if !s.enemies.contains(where: { $0.y > river - 50 }) {
            let huts = s.enemies.filter { b in b.y < river - 30 && kindOf(b).map { spawners.contains(CardDB.norm($0)) } == true }
            for hut in huts.sorted(by: { $0.y > $1.y }) {
                let ln = lane(of: hut.x), open = enemyTowerDown.contains(ln)
                guard open || hut.y >= 400 else { continue }
                let tomb = CardDB.norm(kindOf(hut) ?? "") == "tombstone"
                let hitters = CardDB.winConditions(h).filter { CardDB.get($0)?.buildingsOnly == true }
                    + (tomb ? [] : CardDB.miniTanks(h) + CardDB.tankKillers(h).filter { !Brain.fragileRanged($0) })
                for c in hitters where have(c) && (e - Brain.cost(c) >= reserve || e >= 9) {
                    let spot = open ? (x: min(max(hut.x, Brain.laneX(ln) - 60), Brain.laneX(ln) + 60), y: 420) : Arena.bridgeHead(ln)
                    if let p = play(c, spot.x, spot.y, open ? "in their \(ln) pocket, at their \(kindOf(hut)!)" : "at the \(ln) bridge, toward their \(kindOf(hut)!)",
                                    "hut-kill", "Their \(kindOf(hut)!) keeps making troops: \(c) goes to it and stops it at the source.") { return p }
                }
            }
        }

        let mySideClear = !s.enemies.contains(where: { $0.y > river - 50 })
        let survivors = s.mine.filter { $0.y >= 640 && $0.y <= 760 && $0.size >= 8 }
        // --- push-open-lane (Isidro, Dec 19 2026: "watch for placement of enemy troops to start strategizing a
        // counterattack"): after a defence, the push goes where their half is thin. (a) survivors in both lanes: support
        // follows the one in the open lane, not the biggest. (b) my survivor walks into their defence and they just spent
        // (a card in the last 5 s, their guess 6 or less): my win condition starts at the open lane's bridge instead.
        if mySideClear, !off.contains("push-open-lane"), let open = openLane(s), let big = survivors.max(by: { $0.size < $1.size }),
           lane(of: big.x) != open.lane {
            let L = open.lane, other = L == "left" ? "right" : "left"
            if let m = survivors.filter({ lane(of: $0.x) == L }).max(by: { $0.size < $1.size }),
               let c = CardDB.supportBehind(h).first(where: { have($0) && e - Brain.cost($0) >= reserve }) {
                if let p = play(c, m.x, min(m.y + 90, 900), "behind my troop in the open \(L) lane", "push-open-lane",
                                "Their defence waits in the \(other) lane: \(c) backs my troop in the \(L) lane, where nothing of theirs stands.") { return p }
            }
            let spent = theirPlays.last.map { s.t - $0.t < 5 && $0.cost >= 3 } ?? false
            if spent, !elixirTrusted || enemyElixir <= 6,
               let wc = CardDB.winConditions(h).first(where: { have($0) && e - Brain.cost($0) >= max(2, reserve - 1) }) {
                let b = Arena.bridgeHead(L)
                if let p = play(wc, b.x, b.y, "at the open \(L) bridge", "push-open-lane",
                                String(format: "They just spent (~%.0f left) and their defence stands \(other): \(wc) at the empty \(L) bridge splits them.", enemyElixir)) { return p }
            }
        }
        // --- x2-counter-push (double elixir and overtime): elixir comes back twice as fast, so each surviving defender
        // gets a push behind it: the win condition with it (any speed), else support, keeping only 1-2 back.
        if doubleElixir, mySideClear, !overtimeAhead(), let m = survivors.max(by: { $0.size < $1.size }) {
            let ln = lane(of: m.x), keep = max(1, reserve - 2)
            if let wc = CardDB.winConditions(h).first(where: { have($0) && e - Brain.cost($0) >= keep }) {
                if let p = play(wc, m.x, m.y + Arena.badgeToFeet, "with my troop in the \(ln) lane", "x2-counter-push",
                                "Double elixir: my defender survived in the \(ln) lane, \(wc) joins it while elixir refills twice as fast.") { return p }
            }
            if let c = CardDB.supportBehind(h).first(where: { have($0) && e - Brain.cost($0) >= keep }) {
                if let p = play(c, m.x, min(m.y + 90, 900), "behind my troop in the \(ln) lane", "x2-counter-push",
                                "Double elixir: my defender survived in the \(ln) lane, \(c) behind it turns the defence into a push.") { return p }
            }
        }
        // --- counter-push (arena tactics): nothing of theirs on my side and a troop of mine just past the river (a
        // defender that survived): a fast win condition with it, or support behind it.
        if mySideClear,
           let m = s.mine.filter({ $0.y >= 640 && $0.y <= 760 && $0.size >= 8 }).max(by: { $0.size < $1.size }) {
            let ln = lane(of: m.x)
            if let wc = CardDB.winConditions(h).first(where: { have($0) && (CardDB.get($0)?.speed ?? 45) > 45 && e >= Brain.cost($0) + 2 }) {
                if let p = play(wc, m.x, m.y + Arena.badgeToFeet, "with my troop in the \(ln) lane", "counter-push",
                            "My troop survived and walks up the \(ln) lane: \(wc) joins it for a cheap counter-push.") { return p }
            }
            // a slow tank (Giant) too, in front of the survivor at the bridge: the survivor shoots from behind it
            // (Isidro, Dec 20 2026: "its also not using the BIG tank, the GIANT"; 6 iPhone 12 matches: 0-3 Giants a match,
            // 9-16 Archers, because a slow win condition only came out at 9+ elixir)
            if !off.contains("giant-push"),
               let wc = CardDB.winConditions(h).first(where: { have($0) && (CardDB.get($0)?.speed ?? 45) <= 45 && e >= Brain.cost($0) + Int(Brain.knob("CR_EYE_GIANT_CP", 2)) }) {
                if let p = play(wc, m.x, max(m.y - 30, Int(Layout.riverY) + 35), "in front of my troop in the \(ln) lane", "counter-push",
                            "My troop survived in the \(ln) lane: \(wc) in front of it tanks while it shoots from behind.") { return p }
            }
            if let c = CardDB.supportBehind(h).first(where: { have($0) && e - Brain.cost($0) >= reserve }) {
                if let p = play(c, m.x, min(m.y + 90, 900), "behind my troop in the \(ln) lane", "counter-push",
                            "My troop survived and walks up the \(ln) lane: \(c) behind it turns the defence into a push.") { return p }
            }
        }

        // Royal Hogs split at the middle (2 down each lane) when both their towers stand, about even, and no building
        func splitHogs(_ wc: String) -> Bool {
            guard CardDB.norm(wc) == "royalhogs", enemyTowerDown.isEmpty, buildings.isEmpty, let l = s.enemyLeft, let r = s.enemyRight else { return false }
            return abs(l - r) <= 300
        }
        func onTower(_ lane: String) -> (x: Int, y: Int, words: String) {
            if enemyTowerDown.contains(lane) { return (Arena.theirKing.x, Arena.theirKing.y, "on their King") }
            let t = Arena.theirTower(lane); return (t.x, t.y, "on their \(lane) tower")
        }
        // --- comeback-push: behind and running out of time. In the last 12 s every spell goes on their weakest tower;
        // before that, when they are low and I have 7+, the win condition goes at the bridge of their weakest lane
        // (at the bridge even when slow: no time to walk from the back), and support follows it (air-behind-giant).
        if plan == .comeback {
            let tg = weakestTarget(s)
            // x2-comeback-early: in overtime the push starts at 6+ elixir and when they are ~5 or less (not 7 and 4)
            let early = overtime && !off.contains("x2-comeback-early")
            if secondsLeft(s) <= 12 {
                for sp in CardDB.towerSpells(h) + CardDB.smallSpells(h) where have(sp) {
                    if let p = play(sp, tg.x, tg.y, "on their weakest tower (\(tg.hp) HP)", "comeback-spell",
                                    "Behind with \(s.timer ?? "?") left: every spell on their weakest tower.") { return p }
                }
            }
            if e >= (early ? 6 : 7), enemyElixir <= (early ? 5 : 4) || !elixirTrusted {
                if s.t - lastChance > 4 { comebackChances += 1; lastChance = s.t }
                if let wc = CardDB.winConditions(h).first(where: have) {
                    let lane = tg.lane, pocket = enemyTowerDown.contains(lane)
                    let spot = pocket ? (x: Brain.laneX(lane), y: 420) : Arena.bridgeHead(lane)
                    if let p = play(wc, spot.x, spot.y, pocket ? "in their \(lane) pocket" : "at the \(lane) bridge", "comeback-push",
                                    String(format: "Behind with %@ left and they have ~%.0f: ", s.timer ?? "?", enemyElixir) + "\(wc) at their weakest tower (\(tg.hp) HP)." + (early ? " Overtime: started early." : "")) {
                        return p }
                }
            }
        }
        // --- never sit at 10
        // --- punish: they just spent and are low (~3 or less). Their answer can't come for a few seconds.
        // Review Dec 19 2026 (account-c 16-20-25, 16-25-16): every punish left 0-1 elixir, two fired off one drop, one
        // went in while my tower was being hit, and a fallen tower counted as "0 HP" sent the Barrel at their King.
        // Now: never while a tower of mine is hit, once per drop, keep max(2, reserve-1), aim at a standing tower.
        let hurtAny = hurtUntil.values.contains { $0 > s.t }
        if elixirTrusted, enemyElixir <= 3, let d = lastDrop, s.t - d.t < 6, !hurtAny, d.t > punishedDrop {
            let keep = max(2, reserve - 1)
            let l = enemyTowerDown.contains("left") ? 99999 : (s.enemyLeft ?? 9999), r = enemyTowerDown.contains("right") ? 99999 : (s.enemyRight ?? 9999)
            var lane = l <= r ? "left" : "right"
            let hasBuilding = { (ln: String) in self.buildings.contains { self.lane(of: $0.x) == ln } }
            if hasBuilding(lane) && !hasBuilding(lane == "left" ? "right" : "left") { lane = lane == "left" ? "right" : "left" }
            // fix 3 (ultimate deck): a building of theirs close to the river is siege (X-Bow, Mortar): attack INTO its lane
            if let siege = buildings.first(where: { $0.y >= 480 }) { lane = self.lane(of: siege.x) }
            // opposite-lane: a card dropped at their back (behind their towers) is the start of a push in that lane;
            // punish the other lane
            if d.y < 265 { lane = self.lane(of: d.x) == "left" ? "right" : "left" }
            let low = String(format: "they have ~%.0f elixir", enemyElixir)
            if let b = CardDB.towerSpells(h).first(where: { have($0) && e - Brain.cost($0) >= keep }) {
                let t = onTower(lane)
                if let p = play(b, t.x, t.y, t.words, "punish-low",
                            "Punish: \(low) after their last card; \(b) lands before they can answer.") { punishedDrop = d.t; return p }
            }
            if let wc = CardDB.winConditions(h).first(where: { have($0) && e - Brain.cost($0) >= keep }), (CardDB.get(wc)?.speed ?? 45) > 45 {
                let split = splitHogs(wc), p = split ? (x: 482, y: 676) : Arena.bridgeHead(lane)
                if let p = play(wc, p.x, p.y, split ? "at the middle of the river (splits 2 and 2)" : "at the \(lane) bridge", "punish-low",
                            "Punish: \(low) after their last card; \(wc) at the bridge reaches the tower before they refill.") { punishedDrop = d.t; return p }
            }
        }
        // untrusted-push (Isidro, Dec 21 2026, "Yes, fix all 4 (Recommended)": the Duo bot never attacked once the elixir
        // guess lost trust): with the guess untrusted, a fast win condition still goes at the bridge when I have
        // CR_EYE_UNTRUSTED_E (7)+ and either they just spent 5+ in 3 s, or nothing of mine has gone down for 10 s (a timed
        // push); never while a tower of mine is hit or their troops are on my side, at most once per CR_EYE_UNTRUSTED_GAP (12) s.
        if !elixirTrusted, Brain.knob("CR_EYE_UNTRUSTED_PUSH", 1) > 0, !hurtAny, mySideClear,
           e >= Int(Brain.knob("CR_EYE_UNTRUSTED_E", 7)), s.t - untrustedPushT >= Brain.knob("CR_EYE_UNTRUSTED_GAP", 12) {
            let spent = theirPlays.filter { s.t - $0.t >= 0 && s.t - $0.t < 3 }.map(\.cost).reduce(0, +)
            let idle = s.t - (myPlays.last?.t ?? battleStartT)
            let keep = max(2, reserve - 1)
            if spent >= 5 || idle >= 10,
               let wc = CardDB.winConditions(h).first(where: { have($0) && e - Brain.cost($0) >= keep && (CardDB.get($0)?.speed ?? 45) > 45 }) {
                let l = enemyTowerDown.contains("left") ? 99999 : (s.enemyLeft ?? 9999), r = enemyTowerDown.contains("right") ? 99999 : (s.enemyRight ?? 9999)
                let lane = l <= r ? "left" : "right", p = Arena.bridgeHead(lane)
                if let g = play(wc, p.x, p.y, "at the \(lane) bridge", "untrusted-push", spent >= 5
                                ? "Their elixir guess is not trusted, but they just spent \(spent): \(wc) at the bridge before they refill."
                                : "Their elixir guess is not trusted and nothing of mine went down for \(Int(idle)) s: \(wc) at the bridge keeps the pressure on.") {
                    if !collecting { untrustedPushT = s.t }; return g }
            }
        }
        // Goblin Barrel with my push: when my troop is at their tower, the goblins land while the tower is busy with it
        if let b = CardDB.towerSpells(h).first(where: { have($0) && e - Brain.cost($0) >= reserve }) {
            for lane in ["left", "right"] {
                if s.mine.contains(where: { self.lane(of: $0.x) == lane && $0.y < 520 && $0.size >= 8 }) {
                    let t = onTower(lane)
                    if let p = play(b, t.x, t.y, t.words, "barrel-with-push",
                                "My troop is at their \(lane) tower: \(b) lands while the tower shoots it.") { return p }
                }
            }
        }
        if e >= 9 {
            // Lane: one whose enemy tower is lower; keep away from a lane with many enemy troops on their side
            let l = s.enemyLeft ?? 9999, r = s.enemyRight ?? 9999
            var lane = l <= r ? "left" : "right"
            let crowd = { (ln: String) in s.enemies.filter { ($0.x < Int(Layout.midX)) == (ln == "left") }.count }
            // push-open-lane: a card they dropped on their half in the last 6 s is a defender (or a push) there too
            let fresh = { (ln: String) in self.off.contains("push-open-lane") ? 0 : self.theirPlays.filter { s.t - $0.t < 6 && $0.side != "mine" && $0.lane == ln && !$0.spell }.count }
            if crowd(lane) + 2 * fresh(lane) > crowd(lane == "left" ? "right" : "left") + 2 * fresh(lane == "left" ? "right" : "left") + 1 { lane = lane == "left" ? "right" : "left" }
            let hasBuilding = { (ln: String) in self.buildings.contains { self.lane(of: $0.x) == ln } }
            if hasBuilding(lane) && !hasBuilding(lane == "left" ? "right" : "left") { lane = lane == "left" ? "right" : "left" }
            // fix 3 (ultimate deck): a building of theirs close to the river is siege (X-Bow, Mortar): attack INTO its lane
            if let siege = buildings.first(where: { $0.y >= 480 }) { lane = self.lane(of: siege.x) }
            let open = lane == "left" ? "right" : "left"
            if myTowerDown.contains(open), let k = CardDB.miniTanks(h).first(where: have) {
                // where the fallen tower stood, beside my King (not on its footprint)
                let p = open == "left" ? (x: 394, y: 904) : (x: 569, y: 904)
                if let p = play(k, p.x, p.y, "beside my King, \(open) side (open lane)", "guard-open-lane",
                            "A tower is gone: its lane leads to the King. Keep a defender home before attacking.") { return p }
            }
            // a 6+ elixir troop that is only ever "saved" clogs the hand (board match 18-21-41: Mega Knight in hand for 560
            // frames, never played; the bot defended with 3 cards). At 9+ elixir it starts a push from behind my tower:
            // it walks slowly, elixir refills behind it, and it is home if their push comes first.
            if let big = h.first(where: { have($0) && Brain.cost($0) >= 6 && !CardDB.isSpell($0) && CardDB.miniTanks([$0]).contains($0) }) {
                let p = Arena.backCorner(lane)
                if let p = play(big, p.x, p.y, "at the back of the \(lane) lane", "no-cap-heavy",
                                "Elixir \(e): \(big) from behind my tower starts a slow push and is home to defend.") { return p }
            }
            if let wc = CardDB.winConditions(h).first(where: have) {
                // a slow tank starts at the back (time to refill and support); a fast one goes at the bridge
                let slow = (CardDB.get(wc)?.speed ?? 45) <= 45
                let split = !slow && splitHogs(wc)
                let p = slow ? Arena.backCorner(lane) : (split ? (x: 482, y: 676) : Arena.bridgeHead(lane))
                if let p = play(wc, p.x, p.y, slow ? "at the back of the \(lane) lane" : (split ? "at the middle of the river (splits 2 and 2)" : "at the \(lane) bridge"), "no-cap-giant",
                            "Elixir \(e): never sit at 10. " + (slow ? "A \(wc) from the back walks slowly, giving time to refill and support." : "\(wc) at the bridge hits the tower before they can answer.") + (buildings.isEmpty ? "" : " (lane without their building)")) { return p }
            }
            if let b = CardDB.towerSpells(h).first(where: have) {
                let t = onTower(lane)
                if let p = play(b, t.x, t.y, t.words, "barrel-tower",
                            "Elixir \(e) and no win condition in hand: \(b) straight onto their \(lane) tower.") { return p }
            }
            // fireball-use: a big spell that has sat in my hand 25+ s at 9+ elixir cycles: onto their best pack (worth 1.5+)
            // or their tower in the attack lane, instead of blocking a slot for the rest of the match
            if !off.contains("fireball-use"), let sp = Brain.bigSpells(h).first(where: { have($0) && s.t - (spellHeld[$0] ?? s.t) >= Brain.knob("CR_EYE_SPELL_HELD", 25) }) {
                let tg = bigSpellTarget(sp, s, { $0.y >= 230 && $0.y < river - 20 })
                let t = onTower(lane)
                let pack = tg.flatMap { $0.worth >= 1.5 ? $0 : nil }
                if let p = play(sp, pack?.x ?? t.x, pack?.y ?? t.y, pack.map { "on the \($0.names.joined(separator: " + ")) on their side" } ?? t.words, "fireball-cycle",
                                "Elixir \(e): \(sp) has sat in my hand \(Int(s.t - (spellHeld[sp] ?? s.t))) s; it goes " + (pack == nil ? "on their tower" : "on their troops") + " so it cycles instead of blocking a slot.") { return p }
            }
            // never cycle a building (board match 18-08-40: Tesla behind the King at 2:43, then nothing for the Elixir
            // Golem at 2:35): it is the tank answer; spilling a little elixir costs less
            let cheap = h.filter { !CardDB.isSpell($0) && have($0) && Brain.cost($0) <= 4 && !CardDB.buildings([$0]).contains($0) }.min { Brain.cost($0) < Brain.cost($1) }
            if let c = cheap {
                // guard-their-lane: on the side they attack most this match (else the guarded side from earlier matches)
                let their = off.contains("guard-their-lane") ? nil : attackLane()
                let p = Arena.besideKing(their ?? GuardLane.lane ?? lane)   // a spare card goes home on the guarded side
                if let p = play(c, p.x, p.y, "beside my King" + (their.map { ", \($0) side (they attack there most)" } ?? ""), "no-cap-cycle",
                            "Elixir \(e): never sit at 10. Cycle the cheapest card behind the King" + (their.map { " on the \($0) side, where they attack most this match." } ?? ".")) { return p }
            }
        }
        // --- giant-push (Isidro, Dec 20 2026: "its also not using the BIG tank, the GIANT. sort of when like the bot was
        // not using the mega knight"): with nothing of theirs on my side and 8+ elixir (CR_EYE_GIANT_BACK), a slow tank
        // starts from the back: it walks ~10 s to the bridge while elixir refills for its support, and the 3 left
        // answer a push. Before this, slow tanks waited for 9+, which the bot rarely reached (it spends on cheap cards).
        if mySideClear, !off.contains("giant-push"), e >= Int(Brain.knob("CR_EYE_GIANT_BACK", 8)),
           let wc = CardDB.winConditions(h).first(where: { have($0) && (CardDB.get($0)?.speed ?? 45) <= 45 && !CardDB.isSpell($0) }) {
            let l = enemyTowerDown.contains("left") ? 99999 : (s.enemyLeft ?? 9999), r = enemyTowerDown.contains("right") ? 99999 : (s.enemyRight ?? 9999)
            var lane = l <= r ? "left" : "right"
            let hasBuilding = { (ln: String) in self.buildings.contains { self.lane(of: $0.x) == ln } }
            if hasBuilding(lane) && !hasBuilding(lane == "left" ? "right" : "left") { lane = lane == "left" ? "right" : "left" }
            let p = Arena.backCorner(lane)
            if let p = play(wc, p.x, p.y, "at the back of the \(lane) lane", "giant-push",
                            "Elixir \(e) and nothing of theirs on my side: \(wc) from the back walks slowly while elixir refills for its support.") { return p }
        }
        return Suggestion(action: "wait", rule: "save",
                          reason: "No threat. Save elixir (\(e)/10) so the next push can be met; attack only with elixir left to defend.")
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// What tools/auto-tune.py learned for the account in play (data/tuning.json). One snapshot, read when the account is
/// set and at each battle start (Brain.applyRules): never mid-match (review Dec 20 2026 A3).
enum Tuning {
    struct Acct: Decodable { var reserveDelta: Int = 0; var slowDrag: Bool? = false; var knobs: [String: Double]? = [:] }
    struct File: Decodable { var accounts: [String: Acct]? = [:] }
    typealias Snap = (reserveDelta: Int, slowDrag: Bool, knobs: [String: Double])
    private static let lock = NSLock()
    private static var snap: Snap = (0, false, [:])
    static var account: String? = nil { didSet { if account != oldValue { reload() } } }
    static var current: Snap { lock.lock(); defer { lock.unlock() }; return snap }
    static func reload() { let s = load(account); lock.lock(); snap = s; lock.unlock() }
    static func load(_ a: String?) -> Snap {
        guard let a, let d = try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/tuning.json")),
              let f = try? JSONDecoder().decode(File.self, from: d), let t = f.accounts?[a] else { return (0, false, [:]) }
        return (max(-1, min(1, t.reserveDelta)), t.slowDrag ?? false, t.knobs ?? [:])
    }
}

/// Card mechanics that change where or when a card is best played (data/card-facts.json). Isidro, Dec 19 2026:
/// "The mega knight causes damage when it lands on troops.. facts like that we should take into account when strategizing".
enum CardFacts {
    struct Fact: Decodable { let card: String; let tags: [String]; let fact: String }
    static let all: [Fact] = {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/card-facts.json")),
              let f = try? JSONDecoder().decode([Fact].self, from: d) else { return [] }
        return f
    }()
    static func has(_ card: String, _ tag: String) -> Bool { all.contains { CardDB.norm($0.card) == CardDB.norm(card) && $0.tags.contains(tag) } }
    /// deals damage to troops where it is placed
    static func landsWithDamage(_ card: String) -> Bool { has(card, "deploy-damage") }
}

/// Decks met in earlier matches (data/opponent-decks.jsonl, made by tools/opponent-decks.py from the match logs).
/// known-decks (Isidro, Dec 19 2026: "other game encounters with the same deck, we already know how to defeat them").
/// CR_EYE_DECKS_BEFORE=<log stamp> keeps only decks from matches before that one (fair replays).
enum OpponentDecks {
    struct Known: Decodable { let log: String?; let deck: [String]; let result: String? }
    static let all: [Known] = {
        guard let txt = try? String(contentsOfFile: CardDB.dir + "/data/opponent-decks.jsonl", encoding: .utf8) else { return [] }
        let digits = { (x: String) in String(x.filter(\.isNumber)) }
        let before = ProcessInfo.processInfo.environment["CR_EYE_DECKS_BEFORE"].map(digits)
        return txt.split(separator: "\n").compactMap { try? JSONDecoder().decode(Known.self, from: Data($0.utf8)) }
            .filter { k in before.map { b in k.log.map { digits($0) < b } ?? false } ?? true }
    }()
    /// cards not seen yet from earlier decks that look like this one (3+ cards in common, and 3/4 of the cards seen so
    /// far): a card counts when at least half of those decks had it
    static func extra(_ seen: [String]) -> (cards: [String], n: Int) {
        let s = Set(seen.map(CardDB.norm))
        guard s.count >= 3 else { return ([], 0) }
        let hits = all.filter { k in let o = Set(k.deck.map(CardDB.norm)).intersection(s).count; return o >= 3 && o * 4 >= s.count * 3 }
        guard !hits.isEmpty else { return ([], 0) }
        var n: [String: Int] = [:], name: [String: String] = [:]
        for k in hits { for c in k.deck where !s.contains(CardDB.norm(c)) && name[CardDB.norm(c) + "#" + (k.log ?? "")] == nil {
            name[CardDB.norm(c) + "#" + (k.log ?? "")] = c; n[CardDB.norm(c), default: 0] += 1; name[CardDB.norm(c)] = c } }
        return (n.filter { $0.value * 2 >= hits.count }.keys.sorted().map { name[$0]! }, hits.count)
    }
}
