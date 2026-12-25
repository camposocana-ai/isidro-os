import CoreGraphics
import Foundation
import ImageIO

/// Between-match chores on a phone (Isidro, Dec 19 2026: "use macs clash hands to run it 24/7 to gather training data..
/// including troop upgrades crate openings, etc." and "build the chest opening and upgrades next"):
///   1. Pass Royale: claims every FREE reward (the "Claim" buttons) and taps through the reward screens.
///   2. Cards: upgrades cards whose bar is green, with GOLD only: battle-deck cards first, then cheap other cards
///      (they give King XP = tower hitpoints) while a gold reserve stays.
/// Never spends gems or money: never taps Pass Royale's "Upgrade!" (buys the pass), Shop, Buy, Top Up or any button
/// whose price icon is not gold (checked by colour); a screen with a buy word on it stops the chores, nothing tapped.
/// Runs only on an account listed in data/account.json upgradeWithGold, and only on a screen size with
/// data/chores-<W>x<H>.json (tap spots in device points, measured on the iPhone 12 Pro Max, 428 x 926, Dec 19 2026).
enum Chores {
    struct Spots: Decodable {
        let cardsTab, battleTab, passTap, continueTap, closeMenuTap: [Double]
        let goldBox: [Double]            // x, y, w, h: the gold count in the top bar
        let reserveGold, maxOtherCost, maxUpgrades, everyMatches: Int
        let barOffset: Double            // the card's progress bar centre, below its "Level N" label (points)
        let tapAbove: Double             // tap the card this far above its label
        let offerClose: [[Double]]       // where an offer pop-up's red close button sits (points)
    }

    static func spots(_ size: CGSize) -> Spots? {
        let key = "\(Int(size.width.rounded()))x\(Int(size.height.rounded()))"
        return (try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/chores-\(key).json"))).flatMap { try? JSONDecoder().decode(Spots.self, from: $0) }
    }

    /// Words that mean money or gems are on offer: the chores stop instead of tapping anything else.
    static let buyWords = ["buy", "purchase", "top up", "topup", "special offer", "$", "€", "£", "not enough"]

    struct Word { let s: String; let r: CGRect; var c: String { s.lowercased().filter { $0.isLetter || $0 == " " }.trimmingCharacters(in: .whitespaces) } }
    struct Shot { let f: Frame; let words: [Word]; let k: CGFloat
        func has(_ w: String) -> Bool { words.contains { $0.c == w || $0.c.hasPrefix(w + " ") } }
        func find(_ w: String, minY: CGFloat = 0, maxY: CGFloat = 9999) -> Word? {
            words.first { ($0.c == w || $0.c.hasPrefix(w + " ")) && $0.r.midY >= minY && $0.r.midY <= maxY } }
        // a currency sign counts only as a real price ("$11.99", "€ 4,99"): the reward screen's "+818" gold reads "$818"
        // (Dec 19 2026), and that must not stop the chores
        /// A battle is on ("Time left" over the arena): the chores stop at once (auto-deck, Dec 20 2026).
        var battle: Bool { words.contains { $0.c.contains("time left") } }
        var buyWord: String? { words.first { w in let l = w.s.lowercased()
            if buyWords.contains(where: { $0.count > 1 && l.contains($0) }) { return true }
            return l.range(of: #"[$€£]\s?\d+[.,]\d\d"#, options: .regularExpression) != nil }?.s }
        /// An offer pop-up's red close button (white cross on red) at a spot. The plain red Pass Royale banner there
        /// reads ~0.86 red and no white; the button ~0.32 red + 0.16 white (Dec 19 2026, "Best Deal" $11.99 pop-up).
        func closeX(_ q: [Double]) -> Bool {
            var red = 0, wh = 0, n = 0
            for x in stride(from: q[0] - 12, to: q[0] + 12, by: 0.7) { for y in stride(from: q[1] - 12, to: q[1] + 12, by: 0.7) {
                let p = f.rgb(Int(CGFloat(x) * k), Int(CGFloat(y) * k)); n += 1
                if p.0 > 180 && p.1 < 110 && p.2 < 110 { red += 1 }
                if p.0 > 220 && p.1 > 220 && p.2 > 220 { wh += 1 } } }
            return n > 0 && Double(red) / Double(n) >= 0.2 && Double(wh) / Double(n) >= 0.08 && Double(red) / Double(n) <= 0.7
        }
        /// The whole screen is black (Dec 20 2026: Clash had closed and the phone sat with its display off; WDA said
        /// "not locked" but every shot was black, and the bot tapped "chest reveal" at it 11 times).
        var black: Bool {
            var dark = 0, n = 0
            for i in 1..<20 { for j in 1..<40 { let p = f.rgb(f.w * i / 20, f.h * j / 40); n += 1
                if Int(p.0) + Int(p.1) + Int(p.2) < 45 { dark += 1 } } }
            return n > 0 && Double(dark) / Double(n) > 0.98
        }
        /// Share of green pixels on a row (points), from x0 to x1.
        func green(y: CGFloat, x0: CGFloat, x1: CGFloat) -> Double {
            var g = 0, n = 0
            var x = x0
            while x <= x1 { let p = f.rgb(Int(x * k), Int(y * k)); n += 1
                if p.1 > 150 && p.1 > p.0 + 50 && p.1 > p.2 + 40 { g += 1 }; x += 1 }
            return n == 0 ? 0 : Double(g) / Double(n)
        }
        /// Gold coin right of a price: its yellow (r > 200, g 140-215, b < 100; the green Confirm button around it and a
        /// gem icon have none). Measured on the Bomber's 5-gold confirm, Dec 19 2026: ~10 yellow points.
        func goldIconRight(of r: CGRect) -> Bool {
            var y = 0
            for dx in stride(from: r.maxX + 1, through: r.maxX + 22, by: 1) { for dy in stride(from: r.minY - 2, through: r.maxY + 2, by: 1) {
                let p = f.rgb(Int(dx * k), Int(dy * k))
                if p.0 > 200 && p.1 > 140 && p.1 < 215 && p.2 < 100 { y += 1 } } }
            return y >= 6
        }
    }

    // >>> auto-deck: any ChoreHands (the Mac's phone link, Clash Pilot's board), not only the phone link
    static func shot(_ link: ChoreHands) -> Shot? {
        guard let img = link.picture() else { return nil }
        let f = Frame(img)
        // <<< auto-deck
        let kx = link.size.width / Layout.refW, ky = link.size.height / Layout.refH
        let w = Collection.ocrAll(f).map { s, r in Word(s: s, r: CGRect(x: r.minX * kx, y: r.minY * ky, width: r.width * kx, height: r.height * ky)) }
        if MenusDevice.debug { print("  words: " + w.map { "\"\($0.s)\"@\(Int($0.r.midX)),\(Int($0.r.midY))" }.joined(separator: " ")) }
        return Shot(f: f, words: w, k: CGFloat(f.w) / link.size.width)
    }

    /// Close an event pop-up that stops the bot between matches (Dec 19 2026: the holiday "Naughty or Nice?" pop-up after
    /// every match). Only a "Close" button or a red ✕ (white cross on red) is ever tapped, and nothing at all when the
    /// screen shows a buy word. Returns what was tapped, or nil.
    static var revealing = false
    static func closePopup(_ link: PhoneLink) -> String? {
        guard let s = shot(link) else { return nil }
        if s.buyWord != nil { return nil }
        // a black screen with no words is not a pop-up: Clash is not in front. Go home and open Clash again.
        if s.words.isEmpty && s.black {
            revealing = false; link.post("/home", [String: Any]()); Thread.sleep(forTimeInterval: 1.5)
            link.post("/url", ["url": "clashroyale://"], timeout: 20); return "black screen: reopened Clash" }
        func press(_ x: CGFloat, _ y: CGFloat) { _ = link.post("/touch", ["fingers": [[[x.rounded(), y.rounded(), 0], [x.rounded(), y.rounded(), 150]]]]) }
        if let w = s.words.first(where: { $0.c == "close" && $0.r.midY > link.size.height * 0.4 }) {
            press(w.r.midX, w.r.midY); return "Close button" }
        // a free chest or reward reveal (Dec 19 2026, "Tap to open" after a match): tap the words themselves
        if let w = s.words.first(where: { $0.c.hasPrefix("tap to") || $0.c == "tap anywhere" }) {
            revealing = true; press(w.r.midX, w.r.midY); return "\"\(w.s)\"" }
        if s.words.contains(where: { $0.c == "you got" || $0.c.hasPrefix("you got ") }) {
            press(link.size.width / 2, link.size.height * 0.85); return "reward \"You got\" (low middle)" }
        // the chest's card reveal (and chest upgrade animations) have no words: tap low in the middle
        // a card shown from a chest ("Battle Ram / Rare Card / Unlocked! / x10 / Upgrade Available!", Dec 20 2026)
        let reveal = s.words.contains { w in ["common card", "rare card", "epic card", "legendary card", "champion card",
            "unlocked", "new card", "upgrade available"].contains { w.c == $0 || w.c.hasPrefix($0 + " ") } }
        if reveal { revealing = true; press(link.size.width / 2, link.size.height * 0.88); return "card reveal (low middle)" }
        // a reward count under a reward picture ("Gold / x1600", Dec 20 2026): tap low in the middle
        if s.words.contains(where: { $0.c.range(of: #"^[x×]\s?\d{1,6}$"#, options: .regularExpression) != nil }), s.words.count < 12 {
            revealing = true; press(link.size.width / 2, link.size.height * 0.88); return "reward count (low middle)" }
        // the phone's status bar (clock, SOS, battery) is not part of the game screen
        let n = s.words.filter { $0.r.midY > link.size.height * 0.06 }.count
        if revealing || n < 3, n < 6 { press(link.size.width / 2, link.size.height * 0.75); return "chest reveal (low middle)" }
        revealing = false
        // red ✕ in the top right quarter of a pop-up
        let W = Double(link.size.width), H = Double(link.size.height)
        for y in stride(from: H * 0.12, to: H * 0.5, by: 4) { for x in stride(from: W * 0.72, to: W * 0.98, by: 4) where s.closeX([x, y]) {
            press(CGFloat(x), CGFloat(y)); return String(format: "red ✕ at %.0f,%.0f", x, y) } }
        return nil
    }

    static func gold(_ s: Shot, _ sp: Spots) -> Int? {
        let box = CGRect(x: sp.goldBox[0], y: sp.goldBox[1], width: sp.goldBox[2], height: sp.goldBox[3])
        let w = s.words.filter { box.contains(CGPoint(x: $0.r.midX, y: $0.r.midY)) }.map { $0.s.filter(\.isNumber) }.joined()
        return Int(w)
    }

    /// Gold goes ONLY to the ultimate goal deck (Isidro, Dec 19 2026: "When upgrading a troop make sure u are only aiming
    /// toward the ultimate goal deck.."): data/decks/ultimate/ultimate.json "deck" ("Claude's Hog Fortress").
    static var goal: [String] { goalFor("account-a") }
    /// Each account aims at ITS OWN goal deck (Isidro, Dec 20 2026, tapped "Yes, make both (Recommended)" to making one
    /// for account-c and bot): account-a's is data/decks/ultimate/ultimate.json, any other account's is
    /// data/decks/ultimate/ultimate-<account>.json. No goal deck on file = no gold spent on that account.
    static func goalFor(_ account: String?) -> [String] {
        let a = (account ?? "account-a").lowercased()
        let f = a == "account-a" ? "ultimate.json" : "ultimate-\(a).json"
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/decks/ultimate/" + f)),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [] }
        return (j["deck"] as? [String]) ?? []
    }
    /// The goal card a menu word names ("Mini PEKKA" for "Mini P.E.K.K.A"), or nil.
    static func goalCard(_ word: String, _ goal: [String]) -> String? {
        let n = CardDB.norm(word)
        guard n.count >= 4 else { return nil }
        return goal.first { g in let m = CardDB.norm(g); return m == n || (n.count >= 6 && (m.hasPrefix(n) || n.hasPrefix(m))) }
    }

    static var lastRun = -1
    static func due(played: Int, account: String?, size: CGSize) -> Bool {
        guard let a = account, Account.current.upgradeWithGold.contains(a), let sp = spots(size) else { return false }
        return lastRun < 0 || played - lastRun >= sp.everyMatches
    }

    // >>> auto-deck (Dec 20 2026): the upgrade order and the upgrade loop, shared with Clash Pilot
    /// One card in the gold order. Tier 0: the planner's "gold first" cards (tools/deck-builder.py upgrade_first: score
    /// gained per 1000 gold) that are in the deck in use; 1: the rest of the deck in use, lowest level first; 2: the
    /// planner's other gold-first cards and the grow-into deck; 3: the ultimate goal deck. Tiers 2-3 keep the gold
    /// reserve (Spots.reserveGold); tiers 0-1 may use the reserve too (the deck that plays comes first).
    struct Pick: Equatable { let card: String; let tier: Int }
    static func order(inUse: [String], goldFirst: [String], grow: [String], goal: [String], owned: [String: Int]) -> [Pick] {
        var out: [Pick] = []
        let has = { (c: String) in out.contains { CardDB.norm($0.card) == CardDB.norm(c) } }
        let inn = { (c: String) in inUse.contains { CardDB.norm($0) == CardDB.norm(c) } }
        let lvl = { (c: String) in owned.first { CardDB.norm($0.key) == CardDB.norm(c) }?.value }
        let mine = { (c: String) in owned.isEmpty || lvl(c) != nil }
        // Gold goes ONLY to ultimate goal deck cards (Isidro, Dec 20 2026, ~20:40, tapped "Ultimate deck only (Recommended)",
        // keeping his Dec 19 rule over the auto-deck agent's wider order). The planner only ranks INSIDE the goal deck:
        // goal cards it puts gold-first and that are in the deck in use (tier 0), other goal cards in use, lowest level
        // first, then goal cards it puts gold-first, then the rest of the goal deck (all tier <= 1: no reserve, as on Dec 19:
        // "how about leveling it up whenever possible (we have the coins)").
        let inGoal = { (c: String) in goal.contains { CardDB.norm($0) == CardDB.norm(c) } }
        let g = { (c: String) in goal.first { CardDB.norm($0) == CardDB.norm(c) } ?? c }
        for c in goldFirst where inGoal(c) && inn(c) && !has(c) { out.append(Pick(card: g(c), tier: 0)) }
        let rest = inUse.enumerated().sorted { (lvl($0.element) ?? 99, $0.offset) < (lvl($1.element) ?? 99, $1.offset) }.map(\.element)
        for c in rest where inGoal(c) && !has(c) { out.append(Pick(card: g(c), tier: 1)) }
        for c in goldFirst where inGoal(c) && !has(c) && mine(c) { out.append(Pick(card: g(c), tier: 1)) }
        for c in goal where !has(c) && mine(c) { out.append(Pick(card: c, tier: 1)) }
        _ = grow
        return out
    }
    /// May this upgrade be bought now? Never more than the gold there is; outside the deck in use, the reserve stays.
    static func allowed(cost: Int, gold: Int, tier: Int, reserve: Int) -> Bool { cost <= gold && (tier <= 1 || gold - cost >= reserve) }

    /// The Mac's order for an account: the deck in use (auto deck's state, else data/decks/<account>.json), the
    /// planner's data/decks/suggested-<account>.json (upgrade_first, grow_into), the ultimate deck, the saved cards.
    static func orderFor(_ account: String?) -> [Pick] {
        let st = account.map(AutoDeck.load)
        let inUse = st?.current ?? Account.deck(account) ?? []
        var goldFirst: [String] = [], grow: [String] = st?.grow ?? []
        if let a = account, let d = try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/decks/suggested-\(a).json")),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            goldFirst = ((j["upgrade_first"] as? [[String: Any]]) ?? []).compactMap { $0["card"] as? String }
            if let g = (j["grow_into"] as? [String: Any])?["deck"] as? [String] { grow = g }
        }
        let owned = st?.owned ?? account.map(PerfectDeck.loadOwned) ?? [:]
        return order(inUse: inUse, goldFirst: goldFirst, grow: grow, goal: goalFor(account), owned: owned)
    }

    struct Upgraded { let card: String; let level: Int?; let cost: Int; let goldBefore: Int; let goldAfter: Int?; let tier: Int }
    static var cardReader: CardPageReader? = nil
    private static var readerTried = false
    /// The cards on a Collection picture named by their art (CardPageReader), with their "Level N" label centre in
    /// points (a card's label sits 0.723 x its picture's width below the picture's centre: PerfectDeck.swift's grid).
    static func named(_ s: Shot) -> [(name: String, label: CGPoint)] {
        if !readerTried { readerTried = true; cardReader = CardPageReader() }
        guard let r = cardReader, s.k > 0 else { return [] }
        let words = s.words.map { ($0.s, CGRect(x: $0.r.minX * s.k, y: $0.r.minY * s.k, width: $0.r.width * s.k, height: $0.r.height * s.k)) }
        return r.read(s.f.image, words: words).cards.filter { $0.conf >= 0.25 }
            .map { c in (c.name, CGPoint(x: c.box.midX / s.k, y: (c.box.midY + 0.723 * c.box.width) / s.k)) }
    }

    /// Card upgrades with GOLD, from the home screen: Cards → Collection, each green bar named by its picture and taken
    /// in `order` (a card the order doesn't hold is never tapped; one whose menu names another card is skipped), the
    /// Upgrade button, then Confirm only when its price is the same number with the gold coin. Stops on any buy word, a
    /// battle, or a price that is not gold. Leaves the Cards screen open (the caller goes home). Returns why it stopped.
    static func upgrade(_ dev: ChoreHands, _ sp: Spots, order: [Pick], shot: () -> Shot?, log: (String) -> Void,
                        done: (Upgraded) -> Void) -> String? {
        func press(_ x: Double, _ y: Double) { dev.press(x, y) }
        func tap(_ q: [Double]) { press(q[0], q[1]) }
        func tapW(_ w: Word) { press(Double(w.r.midX), Double(w.r.midY)) }
        func wait(_ s: Double) { Thread.sleep(forTimeInterval: s) }
        let names = order.map(\.card)
        func rank(_ c: String) -> Int { order.firstIndex { CardDB.norm($0.card) == CardDB.norm(c) } ?? Int.max }
        var stopped: String? = nil, count = 0
        // (the Battle tab tapped while it is already open shows the Trophy Road: tap Cards straight from home)
        tap(sp.cardsTab); wait(3)
        if let s = shot(), let c = s.find("collection", maxY: 200) { tapW(c); wait(3) }
        var tries = 0, skip: [CGPoint] = []
        while count < sp.maxUpgrades, tries < sp.maxUpgrades + 8, stopped == nil {
            tries += 1
            guard let s = shot() else { break }
            if s.battle { stopped = "a battle is on"; break }
            if let b = s.buyWord { stopped = "buy word \"\(b)\" on the cards screen"; break }
            guard let g = gold(s, sp) else { log("CHORES: gold not read; upgrades skipped"); break }
            // green bars under "Level N" labels ("Levek1", "•Level 3": OCR misreads the label; upgrades re-sort and
            // scroll the grid, so cards are found anew each time)
            let labels = s.words.filter { w in w.c.hasPrefix("lev") && w.r.midY > 200 && w.r.midY < 860
                && !skip.contains(where: { p in abs(p.x - w.r.midX) < 30 && abs(p.y - w.r.midY) < 30 }) }
            let green = labels.filter { l in
                [-3.0, 0, 3].map { s.green(y: l.r.midY + CGFloat(sp.barOffset + $0), x0: l.r.midX - 35, x1: l.r.midX + 35) }.max()! >= 0.45 }
            if green.isEmpty { break }
            let seen = named(s)
            var ranked: [(w: Word, rank: Int)] = []
            for l in green {
                let n = seen.first { abs($0.label.x - l.r.midX) < 30 && abs($0.label.y - l.r.midY) < 30 }?.name
                if let n, rank(n) == Int.max {
                    skip.append(CGPoint(x: l.r.midX, y: l.r.midY))
                    if MenusDevice.debug { log("CHORES: \(n) is not in the gold order; skipped") }
                    continue }
                ranked.append((l, n.map(rank) ?? Int.max - 1))      // a picture not named: tried last, its menu decides
            }
            guard let card = ranked.min(by: { ($0.rank, $0.w.r.midY, $0.w.r.midX) < ($1.rank, $1.w.r.midY, $1.w.r.midX) })?.w else { continue }
            tap([Double(card.r.midX), Double(card.r.midY - CGFloat(sp.tapAbove))]); wait(2)
            guard let m = shot(), !m.battle, m.buyWord == nil, let up = m.words.first(where: { $0.c == "upgrade" && abs($0.r.midX - card.r.midX) < 90 && abs($0.r.midY - card.r.midY) < 140 }),
                  let cost = m.words.first(where: { Int($0.s.filter(\.isNumber)) != nil && $0.s.filter(\.isLetter).isEmpty && $0.r.minY > up.r.midY && $0.r.minY < up.r.maxY + 30 && abs($0.r.midX - up.r.midX) < 50 })
                    .flatMap({ Int($0.s.filter(\.isNumber)) }) else {
                if MenusDevice.debug { log("CHORES: no Upgrade menu at card \(Int(card.r.midX)),\(Int(card.r.midY)); skipped") }
                skip.append(CGPoint(x: card.r.midX, y: card.r.midY)); tap(sp.closeMenuTap); wait(1); continue }
            // the card's name in its menu, just above its label: only a card of the gold order
            let named = m.words.filter { abs($0.r.midX - card.r.midX) < 70 && $0.r.midY < up.r.midY && $0.r.midY > up.r.midY - 90 }
                .compactMap { Chores.goalCard($0.s, names) }.first
            guard let named else {
                if MenusDevice.debug { log("CHORES: card at \(Int(card.r.midX)),\(Int(card.r.midY)) is not in the gold order; skipped") }
                skip.append(CGPoint(x: card.r.midX, y: card.r.midY)); tap(sp.closeMenuTap); wait(1); continue }
            let tier = order.first { CardDB.norm($0.card) == CardDB.norm(named) }?.tier ?? 3
            guard allowed(cost: cost, gold: g, tier: tier, reserve: sp.reserveGold) else {
                log(cost > g ? "CHORES: \(named) costs \(cost) gold, have \(g): not now"
                             : "CHORES: \(named) costs \(cost) gold, have \(g): not now (not in the deck in use: \(sp.reserveGold) gold stay)")
                skip.append(CGPoint(x: card.r.midX, y: card.r.midY)); tap(sp.closeMenuTap); wait(1); continue }
            tapW(up); wait(2.5)
            // the card panel's Upgrade button, then CONFIRM (price must show the gold coin)
            var confirmed = false
            for _ in 0..<3 {
                guard let p = shot() else { break }
                if p.battle { stopped = "a battle is on"; break }
                if let b = p.buyWord { stopped = "buy word \"\(b)\" on the upgrade panel"; break }
                if let c = p.words.first(where: { $0.c.hasPrefix("confirm") }) {
                    let price = p.words.first { Int($0.s.filter(\.isNumber)) == cost && $0.r.minY > c.r.midY && $0.r.minY < c.r.maxY + 35 }
                    guard let price, p.goldIconRight(of: price.r) else { stopped = "confirm price is not \(cost) gold"; break }
                    tapW(c); confirmed = true; wait(3); break
                }
                if let b = p.words.first(where: { $0.c == "upgrade" && $0.r.midY > 560 }) { tapW(b); wait(2.5) } else { break }
            }
            guard confirmed else { tap(sp.continueTap); wait(1.5); tap(sp.closeMenuTap); wait(1); break }
            // stats / King level screens: tap through until the cards screen is back
            for _ in 0..<6 { guard let s2 = shot() else { break }
                if s2.has("battle deck") || s2.has("card collection") { break }
                if let b = s2.buyWord { stopped = "buy word \"\(b)\" after an upgrade"; break }
                if let ok = s2.find("ok", minY: 600) { tapW(ok) } else { tap(sp.continueTap) }; wait(2) }
            let after = shot().flatMap { gold($0, sp) }
            let level = Collection.level(card.s).map { $0 + 1 }
            count += 1
            done(Upgraded(card: named, level: level, cost: cost, goldBefore: g, goldAfter: after, tier: tier))
            log("CHORES: upgraded \(named)\(level.map { " to level \($0)" } ?? "") for \(cost) gold (gold \(g) -> \(after.map(String.init) ?? "?"))")
        }
        return stopped
    }

    /// Back to the home screen (its OK, else the Battle tab), unless a battle or a buy word is on screen.
    static func backHome(_ dev: ChoreHands, _ sp: Spots, shot: () -> Shot?) {
        guard let s = shot(), s.find("battle", minY: 650, maxY: 800) == nil, !s.battle, s.buyWord == nil else { return }
        if let ok = s.find("ok", minY: 800) { dev.press(Double(ok.r.midX), Double(ok.r.midY)) } else { dev.press(sp.battleTab[0], sp.battleTab[1]) }
        Thread.sleep(forTimeInterval: 2.5)
    }

    /// `cr-eye autodeck --selftest`'s upgrade-order checks. Returns the failures.
    static func orderSelfTest() -> Int {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { if !ok { fails += 1 }; print((ok ? "PASS " : "FAIL ") + what) }
        let inUse = ["Giant", "Minions", "Musketeer", "Arrows", "Spear Goblins", "Goblin Cage", "Archers", "Mini PEKKA"]
        let owned = ["Giant": 5, "Minions": 4, "Musketeer": 5, "Arrows": 5, "Spear Goblins": 4, "Goblin Cage": 3, "Archers": 4,
                     "Mini P.E.K.K.A": 5, "Knight": 3, "Bomber": 1]
        let o = order(inUse: inUse, goldFirst: ["Musketeer", "Archers", "Knight"], grow: ["Giant", "Inferno Tower", "Mega Minion", "Bomber"],
                      goal: ["Hog Rider", "Mini P.E.K.K.A", "Knight", "Valkyrie"], owned: owned)
        let names = o.map(\.card)
        check(o.first == Pick(card: "Mini P.E.K.K.A", tier: 1), "order: a goal card in the deck in use first (\(names.prefix(3).joined(separator: ", ")))")
        check(o.contains(Pick(card: "Knight", tier: 1)), "order: a goal card the planner puts gold-first next (Knight)")
        check(!names.contains { ["Musketeer", "Archers", "Giant", "Goblin Cage", "Bomber", "Minions"].contains($0) }, "order: ONLY ultimate goal deck cards (Isidro: Ultimate deck only)")
        check(!names.contains("Hog Rider") && !names.contains("Valkyrie"), "order: goal cards not owned are left out")
        check(Set(names.map(CardDB.norm)).count == names.count, "order: every card once (Mini PEKKA = Mini P.E.K.K.A)")
        // each account aims at its own goal deck; none on file = no gold
        let vg = goalFor("account-c")
        check(orderFor("account-c").allSatisfy { p in vg.contains { CardDB.norm($0) == CardDB.norm(p.card) } }, "order: account-c spends only on ITS goal deck (\(vg.count) cards on file)")
        check(goalFor("nosuchaccount").isEmpty && orderFor("nosuchaccount").isEmpty, "order: an account with no goal deck spends no gold")
        check(allowed(cost: 400, gold: 500, tier: 0, reserve: 3000), "gold: a deck card may use gold under the reserve")
        check(!allowed(cost: 600, gold: 500, tier: 0, reserve: 3000), "gold: never more than there is")
        check(!allowed(cost: 400, gold: 3200, tier: 2, reserve: 3000) && allowed(cost: 400, gold: 3400, tier: 2, reserve: 3000), "gold: a grow-into card keeps the 3000 reserve")
        check(goalCard("Mini P.E.K.K.A", names) != nil && goalCard("Hog Rider", names) == nil, "menu name check: only cards of the order")
        return fails
    }
    // <<< auto-deck

    /// One round of chores. Returns on the home screen (taps the Battle tab at the end) unless it stopped on a buy screen.
    static func run(_ link: PhoneLink, played: Int, account: String? = nil, log: (String) -> Void) {   // account: auto-deck, Dec 20 2026
        lastRun = played
        guard let sp = spots(link.size) else { return }
        // a 150 ms press: Clash missed some 60 ms touches on its menu buttons (Dec 19 2026, Pass / Trophy Road OK)
        func press(_ x: Double, _ y: Double) { _ = link.post("/touch", ["fingers": [[[x.rounded(), y.rounded(), 0], [x.rounded(), y.rounded(), 150]]]]) }
        func tap(_ q: [Double]) { press(q[0], q[1]) }
        func tapW(_ w: Word) { press(Double(w.r.midX), Double(w.r.midY)) }
        func wait(_ s: Double) { Thread.sleep(forTimeInterval: s) }
        var record: [String: Any] = ["at": ISO8601DateFormatter().string(from: Date()), "played": played]
        var claimed = 0, upgraded: [[String: Any]] = [], stopped: String? = nil, closedOffers = 0
        func shot(_ link: PhoneLink) -> Shot? {
            var s = Chores.shot(link)
            while let cur = s, cur.buyWord != nil, closedOffers < 4, let x = sp.offerClose.first(where: { cur.closeX($0) }) {
                log("CHORES: closed an offer pop-up (\"\(cur.buyWord!)\") with its close button"); closedOffers += 1
                tap(x); wait(2.5); s = Chores.shot(link) }
            return s
        }

        // only from the home screen (its big Battle button): on Pass Royale the pass spot is next to "Upgrade!" (buys the pass)
        guard let home = shot(link), home.find("battle", minY: 650, maxY: 800) != nil, home.has("pass royale") else {
            log("CHORES: not on the home screen; skipped"); return }
        // 1. Pass Royale free rewards
        tap(sp.passTap); wait(3)
        pass: for _ in 0..<14 {
            guard let s = shot(link) else { break }
            if let b = s.buyWord { stopped = "buy word \"\(b)\" on the Pass screen"; break }
            if s.has("pass royale") || s.find("ok", minY: 800) != nil {
                if let c = s.words.first(where: { $0.c.hasPrefix("claim") && $0.r.midY > 150 }) {
                    tapW(c); claimed += 1; wait(3); continue pass }
                if let ok = s.find("ok", minY: 800) { tapW(ok); wait(2.5) }
                break pass
            }
            tap(sp.continueTap); wait(2)          // a reward screen: tap through
        }
        if claimed > 0 { log("CHORES: Pass Royale, \(claimed) free reward(s) claimed") }

        // >>> auto-deck: 2. Card upgrades with gold, in the planner's "gold first" order (Chores.upgrade, shared with
        // Clash Pilot). Off for an account switched off in Clash Hands (data/autodeck-off.json).
        if stopped == nil, let a = account, AutoDeck.isOff(a) { log("CHORES: auto deck & upgrades are off for \(a) (Clash Hands): no upgrades") }
        else if stopped == nil {
            let order = Chores.orderFor(account)
            if order.isEmpty { log("CHORES: no deck in use, plan or goal deck on file; upgrades skipped") }
            else {
                let r = upgrade(link, sp, order: order, shot: { shot(link) }, log: log) { u in
                    upgraded.append(["card": u.card, "cost": u.cost, "goldBefore": u.goldBefore, "goldAfter": u.goldAfter as Any, "level": u.level as Any, "tier": u.tier])
                    if let a = account { AutoDeck.noteUpgrade(a, u, saveTo: .mac) }
                }
                stopped = r
            }
        }
        // <<< auto-deck
        if let stopped { log("CHORES: stopped, \(stopped). Nothing more tapped.") }
        else if let s = shot(link), s.find("battle", minY: 650, maxY: 800) == nil {
            if let ok = s.find("ok", minY: 800) { tapW(ok) } else { tap(sp.battleTab) }; wait(2.5) }
        record["claimed"] = claimed; record["upgrades"] = upgraded; record["stopped"] = stopped as Any; record["account"] = account as Any   // account: auto-deck
        if let d = try? JSONSerialization.data(withJSONObject: record), var line = String(data: d, encoding: .utf8) {
            line += "\n"
            let p = CardDB.dir + "/matches/chores.jsonl"
            if let h = FileHandle(forWritingAtPath: p) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile() }
            else { try? line.write(toFile: p, atomically: true, encoding: .utf8) }
        }
    }
}

// >>> auto-deck (Dec 20 2026)
/// Anything the between-match chores can drive. `size` is the tap space in points shaped like the iPhone 12 Pro Max
/// (428 wide): Chores' spots and word positions are measured there (data/chores-428x926.json).
protocol ChoreHands: AnyObject {
    var size: CGSize { get }
    func picture() -> CGImage?
    func press(_ x: Double, _ y: Double)                                       // a ~150 ms tap
    func scrollDrag(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, ms: Int, hold: Int)   // slow, then held still `hold` ms
}
extension PhoneLink: ChoreHands {
    func picture() -> CGImage? {
        guard let d = get("/shot", timeout: 15), let src = CGImageSourceCreateWithData(d as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
    // a 150 ms press: Clash missed some 60 ms touches on its menu buttons (Dec 19 2026)
    func press(_ x: Double, _ y: Double) { _ = post("/touch", ["fingers": [[[x.rounded(), y.rounded(), 0], [x.rounded(), y.rounded(), 150]]]]) }
    func scrollDrag(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, ms: Int, hold: Int) {
        _ = post("/touch", ["fingers": [[[x0.rounded(), y0.rounded(), 0], [x1.rounded(), y1.rounded(), Double(ms)], [x1.rounded(), y1.rounded(), Double(ms + hold)]]]])
    }
}
// <<< auto-deck
