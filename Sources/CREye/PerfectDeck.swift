import CoreGraphics
import Foundation
import ImageIO
import Vision

/// Perfect deck (Isidro, Dec 20 2026: "perfect deck button would, go through the players collection and make a ultimate
/// dekc suggestion"). Three parts, shared by the Mac engine (Clash Hands' Perfect deck sheet) and the iPhone
/// (Clash Pilot's broadcast extension and app):
///   1. CardPageReader: every owned card + level on one picture of the Cards screen (Collection tab), on any screen
///      size. The grid is found from the "Level N" labels themselves (Collection.swift's fixed columns are for the
///      964 x 1448 reference frame only), each card picture is matched against the card art with the window measured
///      in data/collection-fit.json.
///   2. CardTally: the cards of many pages (Mac) or many video frames (iPhone), each card kept at its best read.
///   3. Plan: the deck to play now, why, the deck to grow into and the upgrade path, the copy links. From
///      tools/deck-builder.py when it is there (data/decks/suggested-<account>.json), else from DeckChooser + the
///      ultimate deck (data/decks/ultimate/ultimate.json), here in Swift, so the iPhone builds it with no Mac.
/// The Mac's scan (scan(), below) taps only the Cards tab, the Collection tab and the Battle tab, and scrolls the grid;
/// it stops on any buy word, a battle, or an account not in data/account.json.
enum PerfectDeck {

    // MARK: the plan

    struct Card: Codable, Equatable, Hashable { var name: String; var level: Int?; var elixir: Int? }
    struct Plan: Codable {
        var account: String
        var made: String                 // ISO 8601
        var source: String               // where the deck came from
        var owned: Int                   // cards on file for this account
        var kingLevel: Int?
        var now: [Card]
        var nowElixir: Double
        var why: [String]
        var growName: String
        var grow: [Card]
        var growElixir: Double
        var path: [String]
        var link: String                 // https share link (opens Clash's copy screen on a phone with Clash)
        var app: String                  // clashroyale://copyDeck?deck=...
        var growLink: String
        var growApp: String
        var summary: String
    }

    static func avg(_ cards: [String]) -> Double {
        cards.isEmpty ? 0 : (Double(cards.map(CardDB.elixir).reduce(0, +)) / Double(cards.count) * 10).rounded() / 10
    }
    /// (https share link, clashroyale:// app link) for 8 cards; empty strings when a card has no id.
    static func links(_ deck: [String]) -> (String, String) {
        guard let app = DeckPaste.link(deck).url, let q = app.components(separatedBy: "deck=").last else { return ("", "") }
        return ("https://link.clashroyale.com/deck/en?deck=" + q, app)
    }
    static func ownedName(_ c: String, _ owned: [String: Int]) -> String? { owned.keys.first { CardDB.norm($0) == CardDB.norm(c) } }
    static func card(_ c: String, _ owned: [String: Int]) -> Card {
        Card(name: c, level: ownedName(c, owned).flatMap { owned[$0] }, elixir: CardDB.get(c)?.elixir)
    }
    static var ultimate: [String: Any]? {
        (try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/decks/ultimate/ultimate.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// The plan in Swift: the best deck now from DeckChooser (the ultimate deck made from owned cards, else by role),
    /// the ultimate deck as the deck to grow into, and its upgrade path in the ultimate's upgrade order.
    static func build(owned: [String: Int], account: String, kingLevel: Int? = nil) -> Plan {
        DeckChooser.loadForms(account)
        let pick = DeckChooser.fromUltimate(owned) ?? DeckChooser.choose(owned)
        let u = ultimate
        let goal = (u?["deck"] as? [String]) ?? pick.deck
        let goalName = (u?["name"] as? String) ?? "Best deck"
        let order = (u?["upgrade_order"] as? [String]) ?? goal
        let swaps = (u?["swaps"] as? [String: [String]]) ?? [:]
        let top = owned.values.max() ?? 1
        let inNow = Set(pick.deck.map(CardDB.norm))
        var path: [String] = []
        for c in order where goal.contains(where: { CardDB.norm($0) == CardDB.norm(c) }) {
            if let o = ownedName(c, owned), let l = owned[o] {
                if l < top { path.append("Level \(c) up: \(l) → \(top) (gold only, never gems)" + (inNow.contains(CardDB.norm(c)) ? "" : "; then it takes its slot")) }
            } else {
                let stand = (swaps[c] ?? []).first { s in ownedName(s, owned) != nil && inNow.contains(CardDB.norm(s)) }
                path.append("Unlock \(c) (chests, Pass Royale, trades)" + (stand.map { "; \($0) holds its slot until then" } ?? ""))
            }
        }
        let have = goal.filter { c in inNow.contains(CardDB.norm(c)) }.count
        let why = pick.why.filter { !$0.hasPrefix("average ") }
        let (l, a) = links(pick.deck), (gl, ga) = links(goal)
        var summary = "Read \(owned.count) cards. Best deck now: \(String(format: "%.1f", avg(pick.deck))) elixir, \(have) of the 8 \(goalName) cards in it."
        summary += path.isEmpty ? " It is the full \(goalName) already: keep levelling it evenly." : " \(path.count) step\(path.count == 1 ? "" : "s") to the full \(goalName)."
        return Plan(account: account, made: ISO8601DateFormatter().string(from: Date()), source: "DeckChooser + ultimate deck (Swift)",
                    owned: owned.count, kingLevel: kingLevel, now: pick.deck.map { card($0, owned) }, nowElixir: avg(pick.deck), why: why,
                    growName: goalName, grow: goal.map { card($0, owned) }, growElixir: avg(goal), path: path,
                    link: l, app: a, growLink: gl, growApp: ga, summary: summary)
    }

    /// tools/deck-builder.py's file (data/decks/suggested-<account>.json) as a plan. The file's keys are read loosely
    /// (its writer is another job): a deck is a list of names or of {"name"/"card", "level"}, alone or under
    /// "cards"/"deck"; the decks sit under now / best_now / best / deck and grow / grow_into / goal / target.
    static func fromBuilder(_ j: [String: Any], owned: [String: Int], account: String) -> Plan? {
        func cards(_ v: Any?) -> [Card]? {
            if let d = v as? [String: Any] {
                // {"deck": [...], "levels": {card: level}} (tools/deck-builder.py's best_now) or {"cards": [...]}
                guard var out = cards(d["cards"] ?? d["deck"]) else { return nil }
                if let lv = d["levels"] as? [String: Int] { for i in out.indices { if let l = lv.first(where: { CardDB.norm($0.key) == CardDB.norm(out[i].name) })?.value { out[i].level = l } } }
                return out }
            guard let a = v as? [Any], a.count == 8 else { return nil }
            let out = a.compactMap { x -> Card? in
                if let s = x as? String { return card(s, owned) }
                if let d = x as? [String: Any], let n = (d["name"] ?? d["card"]) as? String {
                    var c = card(n, owned); if let l = d["level"] as? Int { c.level = l }; return c }
                return nil }
            return out.count == 8 ? out : nil
        }
        func first(_ keys: [String], in d: [String: Any]) -> Any? { keys.lazy.compactMap { d[$0] }.first }
        func text(_ v: Any?) -> [String] {
            if let s = v as? String { return [s] }
            return (v as? [Any] ?? []).compactMap { x in
                if let s = x as? String { return s }
                guard let d = x as? [String: Any] else { return nil }
                if let s = (d["text"] ?? d["step"] ?? d["why"]) as? String { return s }
                // {"add", "replaces", "when"} (the builder's grow_into steps)
                if let add = d["add"] as? String {
                    return add + ((d["replaces"] as? String).map { " in for \($0)" } ?? " in") + ((d["when"] as? String).map { ": \($0)" } ?? "") }
                let c = (d["card"] ?? d["name"]) as? String ?? "?"
                if let f = d["from"], let t = d["to"] { return "Level \(c) up: \(f) → \(t)" + ((d["gold"] as? Int).map { " (\($0) gold)" } ?? "") }
                return d.isEmpty ? nil : c }
        }
        let nowV = first(["now", "best_now", "bestNow", "best", "deck"], in: j)
        guard let now = cards(nowV) else { return nil }
        let growV = first(["grow", "grow_into", "growInto", "goal", "target"], in: j)
        let grow = cards(growV) ?? now
        let nowD = nowV as? [String: Any] ?? [:], growD = growV as? [String: Any] ?? [:]
        var path = text(first(["upgrade_path", "upgradePath", "path", "steps"], in: growD) ?? first(["upgrade_path", "upgradePath", "path"], in: j))
        if path.isEmpty, let p = growD["upgrades"] { path = text(p) }
        // gold first: the builder's upgrade_first, best value per gold, top 3
        path += text(Array(((j["upgrade_first"] as? [Any]) ?? []).prefix(3))).map { "Gold first: " + $0.replacingOccurrences(of: "Level ", with: "") }
        let why = text(first(["why", "reasons"], in: nowD) ?? first(["why", "reasons"], in: j))
        let names = now.map(\.name), gnames = grow.map(\.name)
        var (l, a) = links(names), (gl, ga) = links(gnames)
        if let s = (nowD["link"] ?? nowD["copy_link"] ?? j["link"]) as? String, s.hasPrefix("http") { l = s }
        if let s = (nowD["app"] ?? j["app"]) as? String, s.hasPrefix("clashroyale") { a = s }
        if let s = (growD["link"] ?? growD["copy_link"]) as? String, s.hasPrefix("http") { gl = s }
        if let s = growD["app"] as? String, s.hasPrefix("clashroyale") { ga = s }
        let summary = (j["summary"] as? String) ?? (nowD["summary"] as? String) ?? "Read \(owned.count) cards."
        return Plan(account: account, made: ISO8601DateFormatter().string(from: Date()), source: "tools/deck-builder.py",
                    owned: owned.count, kingLevel: (j["king"] ?? j["king_level"] ?? j["kingLevel"]) as? Int, now: now, nowElixir: avg(names), why: why,
                    growName: (growD["name"] as? String) ?? (j["grow_name"] as? String) ?? "", grow: grow,
                    growElixir: avg(gnames), path: path, link: l, app: a, growLink: gl, growApp: ga, summary: summary)
    }

    // MARK: collection files
    // account-a: data/collection.json (plain {"Card": level}). Every other account: tools/deck-builder.py's profile
    // data/collections/<account>.json ({"king", "trophies", "cards": {...}} or "cardsFrom": "<file>"); a new account
    // gets a profile with its cards inside. An old plain file is read too.

    static func profilePath(_ account: String) -> String { CardDB.dir + "/data/collections/\(account).json" }
    static func profile(_ account: String) -> [String: Any]? {
        (try? Data(contentsOf: URL(fileURLWithPath: profilePath(account)))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
    /// The file the account's cards are in (what the sheet names).
    static func collectionPath(_ account: String) -> String {
        if account == "account-a" { return CardDB.dir + "/data/collection.json" }
        if let from = profile(account)?["cardsFrom"] as? String { return CardDB.dir + "/" + from }
        return profilePath(account)
    }
    static func plain(_ path: String) -> [String: Int]? {
        (try? Data(contentsOf: URL(fileURLWithPath: path))).flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) }
    }
    static func loadOwned(_ account: String) -> [String: Int] {
        if account == "account-a" { return plain(collectionPath(account)) ?? [:] }
        if let p = profile(account) {
            if let c = p["cards"] as? [String: Int] { return c }
            if p["cardsFrom"] is String { return plain(collectionPath(account)) ?? [:] }
        }
        return plain(profilePath(account)) ?? [:]
    }
    /// Cards read now replace their saved level; cards not seen this time keep theirs (a scan can stop early).
    @discardableResult static func saveOwned(_ read: [String: Int], account: String) -> [String: Int] {
        var owned = loadOwned(account)
        for (k, v) in read { let o = ownedName(k, owned) ?? k; owned[o] = v > 0 ? v : (owned[o] ?? 1) }
        try? FileManager.default.createDirectory(atPath: CardDB.dir + "/data/collections", withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .prettyPrinted]
        let stamp = ISO8601DateFormatter().string(from: Date())
        if account == "account-a" || profile(account)?["cardsFrom"] is String {
            try? e.encode(owned).write(to: URL(fileURLWithPath: collectionPath(account)))
        } else {
            var p = profile(account) ?? [:]
            if plain(profilePath(account)) != nil { p = [:] }              // an old plain file becomes a profile
            if p["_note"] == nil { p["_note"] = "Account profile for tools/deck-builder.py. Cards read from the Cards screen by Perfect deck (cr-eye perfect-deck)." }
            p["cards"] = owned; p["cardsReadAt"] = stamp
            if let d = try? JSONSerialization.data(withJSONObject: p, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: URL(fileURLWithPath: profilePath(account))) }
        }
        return owned
    }
    /// Where the plan is kept for the sheets: data/perfect-deck/<account>.json.
    static func planPath(_ account: String) -> String { CardDB.dir + "/data/perfect-deck/\(account).json" }
    static func savePlan(_ p: Plan) {
        try? FileManager.default.createDirectory(atPath: CardDB.dir + "/data/perfect-deck", withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .prettyPrinted]
        try? e.encode(p).write(to: URL(fileURLWithPath: planPath(p.account)))
    }
}

// MARK: - reading one picture of the Cards screen

/// Owned cards on one picture of the Cards screen, any screen size. Measured on the iPad's Collection pages (account-c,
/// Dec 19 2026) against the reference geometry (Collection.swift): the grid has 4 columns, the column spacing s sets the
/// scale, a card's picture window is 0.646 s x 0.623 s, centred 0.467 s above its "Level N" label.
final class CardPageReader {
    struct Seen { var name: String; var level: Int; var conf: Double; var second: String; var box: CGRect }
    struct Page {
        var cards: [Seen] = []
        var found: (got: Int, total: Int)? = nil     // "Found: 121/124"
        var cardsScreen = false                        // the Collection tab is open
        var deckPopup = false                          // a "Copy to deck" screen: its cards are not owned cards
        var notFoundSeen = false                       // the "Not found" heading is on screen: nothing owned below it
        var words: [(String, CGRect)] = []             // every word, pixel boxes, top-left origin
    }
    let fit: Collection.Fit
    private var arts: [(name: String, v: [Float])] = []
    var fast = false
    var minConf = 0.2

    init?(fit: Collection.Fit? = Collection.savedFit) {
        guard let fit else { return nil }
        self.fit = fit
        // one vector per card picture, made once (Collection.read makes all 120 again for every picture)
        for r in CardDB.all.values.sorted(by: { $0.name < $1.name }) {
            autoreleasepool { if let a = ArtTemplates.loadArt(r.key) { arts.append((r.name, Collection.artVec(a, fit))) } }
        }
        if arts.count < 2 { return nil }
    }
    var artCount: Int { arts.count }

    static func ocr(_ img: CGImage, fast: Bool) -> [(String, CGRect)] {
        let req = VNRecognizeTextRequest(); req.recognitionLevel = fast ? .fast : .accurate; req.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: img).perform([req])
        let W = CGFloat(img.width), H = CGFloat(img.height)
        return (req.results ?? []).compactMap { o in
            guard let s = o.topCandidates(1).first?.string else { return nil }
            let b = o.boundingBox
            return (s, CGRect(x: b.minX * W, y: (1 - b.maxY) * H, width: b.width * W, height: b.height * H))
        }
    }
    static func clean(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0 == " " }.trimmingCharacters(in: .whitespaces) }

    func read(_ img: CGImage, words given: [(String, CGRect)]? = nil) -> Page {
        let W = CGFloat(img.width), H = CGFloat(img.height)
        var page = Page()
        let t = given ?? CardPageReader.ocr(img, fast: fast)
        page.words = t
        let low = t.map { (CardPageReader.clean($0.0), $0.1) }
        page.deckPopup = low.contains { $0.0.contains("to deck") || $0.0.hasPrefix("copy to") }
        // the screen's header ("Card Collection", "Found: 121/124"); the plain "Found" heading lower down is not one
        let header = t.filter { w in let c = CardPageReader.clean(w.0); return c.contains("card collection") || (c.hasPrefix("found") && w.0.contains("/")) }
            .map { (CardPageReader.clean($0.0), $0.1) }
        page.cardsScreen = !header.isEmpty || low.contains { $0.0 == "found" || $0.0 == "boosted" || $0.0 == "not found" }
        if let f = t.first(where: { $0.0.lowercased().contains("found") && $0.0.contains("/") }),
           let m = f.0.range(of: #"(\d+)\s*/\s*(\d+)"#, options: .regularExpression) {
            let n = f.0[m].split(separator: "/").map { Int($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
            if n.count == 2, n[1] > 0 { page.found = (n[0], n[1]) }
        }
        if page.deckPopup { return page }
        let notFound = low.first { $0.0 == "not found" || $0.0.hasPrefix("not found ") }?.1.minY ?? .infinity
        page.notFoundSeen = notFound.isFinite
        let headerBottom = header.map(\.1.maxY).max() ?? H * 0.07
        let labels = t.compactMap { s, r -> (Int, CGRect)? in Collection.level(s).map { ($0, r) } }
            .filter { $0.1.minY < notFound && $0.1.midY > max(headerBottom, H * 0.07) && $0.1.midY < H * 0.95 && $0.1.width < W * 0.3 }
        guard !labels.isEmpty else { return page }
        // columns: the labels' centres, merged when closer than 5% of the width
        var xs: [CGFloat] = []
        for x in labels.map(\.1.midX).sorted() { if let l = xs.last, x - l < W * 0.05 { xs[xs.count - 1] = (l + x) / 2 } else { xs.append(x) } }
        let gaps = zip(xs.dropFirst(), xs).map { $0 - $1 }.filter { $0 > W * 0.1 }
        let s = gaps.min() ?? W * 0.183
        // the 4-column grid that holds every column seen, as centred on the screen as possible
        var cols: [CGFloat] = []
        for j in 0...3 {
            let c = (0...3).map { xs[0] + (CGFloat($0) - CGFloat(j)) * s }
            guard c[0] > s * 0.3, c[3] < W - s * 0.3, xs.allSatisfy({ x in c.contains { abs($0 - x) < s * 0.3 } }) else { continue }
            if cols.isEmpty || abs((c[0] + c[3]) / 2 - W / 2) < abs((cols[0] + cols[3]) / 2 - W / 2) { cols = c }
        }
        if cols.isEmpty { cols = xs }
        var rows: [CGFloat] = []
        for (_, r) in labels.sorted(by: { $0.1.midY < $1.1.midY }) where !rows.contains(where: { abs($0 - r.midY) < s * 0.3 }) { rows.append(r.midY) }
        let f = Frame(img)
        for y in rows {
            let inRow = labels.filter { abs($0.1.midY - y) < s * 0.3 }
            // a section's rows fill left to right: a gap left of the rightmost label is a label the OCR missed
            let last = cols.lastIndex { x in inRow.contains { abs($0.1.midX - x) < s * 0.3 } } ?? 0
            for x in cols.prefix(last + 1) {
                var level = inRow.first { abs($0.1.midX - x) < s * 0.3 }?.0
                if level == nil {
                    let box = CGRect(x: x - s * 0.36, y: y - s * 0.11, width: s * 0.72, height: s * 0.22)
                    let ref = CGRect(x: box.minX * Layout.refW / W, y: box.minY * Layout.refH / H, width: box.width * Layout.refW / W, height: box.height * Layout.refH / H)
                    level = Collection.level(Eye.ocrMany(f, [ref])[0]) ?? 0
                }
                let art = CGRect(x: x - s * 0.323, y: y - s * 0.467 - s * 0.3117, width: s * 0.646, height: s * 0.6234)
                // a picture cut by the top of the screen or the header is read on the next page instead
                guard art.minY >= max(headerBottom, H * 0.06), art.minX >= 0, art.maxX <= W,
                      let crop = img.cropping(to: art.integral) else { continue }
                let v = Collection.vec(crop)
                guard !v.isEmpty else { continue }
                var best = (n: "", d: Float.infinity), second = (n: "", d: Float.infinity)
                for a in arts {
                    let d = ArtTemplates.dist(v, a.v)
                    if d < best.d { second = best; best = (a.name, d) } else if d < second.d { second = (a.name, d) }
                }
                var conf = 1 - Double(best.d / max(second.d, 0.0001))
                // a tower troop (Tower Princess: purple hair, crown) reads as Archer Queen at ~0.2-0.3; a real Champion's
                // own picture reads far surer, so a Champion needs 0.5
                if CardDB.get(best.n)?.rarity == "Champion", conf < 0.5 { conf = min(conf, 0.15) }
                page.cards.append(Seen(name: best.n, level: level ?? 0, conf: conf, second: second.n, box: art))
            }
        }
        return page
    }
}

/// The cards of many pictures: each card at its best read. A card counts once it was read at `minConf` on `minSeen`
/// pictures, or once at `sureConf` (the iPhone sees each card on many frames while the user scrolls).
final class CardTally {
    private(set) var best: [String: CardPageReader.Seen] = [:]
    private(set) var seen: [String: Int] = [:]
    private var levels: [String: [Int: Int]] = [:]
    var minConf = 0.25, minSeen = 1, sureConf = 0.45
    var found: (got: Int, total: Int)? = nil
    /// Adds a page; returns how many cards became counted with it.
    @discardableResult func add(_ p: CardPageReader.Page) -> Int {
        if let f = p.found { found = f }
        let before = owned.count
        for c in p.cards where c.conf >= minConf {
            seen[c.name, default: 0] += 1
            if c.level > 0 { levels[c.name, default: [:]][c.level, default: 0] += 1 }
            if c.conf > (best[c.name]?.conf ?? -1) { best[c.name] = c }
        }
        return owned.count - before
    }
    /// Counted cards with their level (the level read most often; 0 = not read).
    var owned: [String: Int] {
        var out: [String: Int] = [:]
        for (n, c) in best where (seen[n] ?? 0) >= minSeen || c.conf >= sureConf {
            out[n] = levels[n]?.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? 0
        }
        return out
    }
}

// MARK: - the scan (Clash Hands' Perfect deck through iPhone Mirror 2; auto deck on the Mac and on Clash Pilot)
// >>> auto-deck (Dec 20 2026): look/tabSpot/scan take any ChoreHands (the phone link or Clash Pilot's board) and are
// no longer Mac-only; the scan may be given the account (Clash Pilot: any account, its name is not checked).
extension PerfectDeck {
    struct Look { let img: CGImage; let page: CardPageReader.Page; let shot: Chores.Shot }

    /// One picture of the device: the reader's page (pixel boxes) and the same words in device points for taps.
    static func look(_ link: ChoreHands, _ reader: CardPageReader) -> Look? {
        guard let img = link.picture() else { return nil }
        let words = CardPageReader.ocr(img, fast: false)
        let k = link.size.width / CGFloat(img.width), ky = link.size.height / CGFloat(img.height)
        let pts = words.map { Chores.Word(s: $0.0, r: CGRect(x: $0.1.minX * k, y: $0.1.minY * ky, width: $0.1.width * k, height: $0.1.height * ky)) }
        let page = reader.read(img, words: words)
        return Look(img: img, page: page, shot: Chores.Shot(f: Frame(img), words: pts, k: CGFloat(img.width) / link.size.width))
    }
    static func battleOn(_ s: Chores.Shot) -> Bool { s.words.contains { $0.c.contains("time left") } }

    /// A tab spot in device points: data/chores-<W>x<H>.json, else the iPhone 12 Pro Max's spots scaled, only on a
    /// screen of nearly the same shape (an iPad lays the tab bar out differently: nil there).
    static func tabSpot(_ link: ChoreHands, _ which: KeyPath<Chores.Spots, [Double]>) -> CGPoint? {
        if let sp = Chores.spots(link.size) { let q = sp[keyPath: which]; return CGPoint(x: q[0], y: q[1]) }
        let base = CGSize(width: 428, height: 926)
        guard abs(link.size.width / link.size.height - base.width / base.height) < 0.03, let sp = Chores.spots(base) else { return nil }
        let q = sp[keyPath: which]
        return CGPoint(x: q[0] * link.size.width / base.width, y: q[1] * link.size.height / base.height)
    }

    struct ScanResult { var account: String; var read: [String: Int]; var found: (got: Int, total: Int)?; var pages: Int; var stopped: String? }

    /// Home → Cards → Collection, read every page while scrolling down, back to the home screen. `say` gets plain
    /// progress lines. nil = nothing was read (the reason went to `say`).
    static func scan(_ link: ChoreHands, account forced: String? = nil, say: (String) -> Void) -> ScanResult? {
        guard let reader = CardPageReader() else { say("No card pictures or no data/collection-fit.json: nothing tapped."); return nil }
        func press(_ p: CGPoint) { link.press(Double(p.x), Double(p.y)) }
        func wait(_ s: Double) { Thread.sleep(forTimeInterval: s) }
        let W = link.size.width, H = link.size.height
        guard let home = look(link, reader) else { say("No picture of the screen. Nothing tapped."); return nil }
        if battleOn(home.shot) { say("A battle is on: the cards are read after it. Nothing tapped."); return nil }
        if let b = home.shot.buyWord { say("A shop or offer is on screen (\"\(b)\"). Nothing tapped."); return nil }
        guard let account = forced ?? home.shot.words.lazy.compactMap({ Account.current.match($0.s) }).first,
              home.shot.words.contains(where: { $0.c == "battle" && $0.r.midY > H * 0.6 && $0.r.midY < H * 0.9 }) else {
            say("Open the home screen of an account in data/account.json (its name must show), then press Perfect deck again. Nothing tapped.")
            return nil }
        guard let cardsTab = tabSpot(link, \.cardsTab), let battleTab = tabSpot(link, \.battleTab) else {
            say("This screen (\(Int(W))x\(Int(H))) has no Cards-tab spot yet (data/chores-\(Int(W))x\(Int(H)).json). Nothing tapped."); return nil }
        say("Account \(account). Opening Cards…")
        press(cardsTab); wait(3)
        var cur = look(link, reader)
        if let s = cur?.shot, let c = s.words.first(where: { $0.c == "collection" && $0.r.midY < H * 0.25 }), !(cur?.page.cardsScreen ?? false) {
            press(CGPoint(x: c.r.midX, y: c.r.midY)); wait(3); cur = look(link, reader) }
        guard let first = cur, first.page.cardsScreen, first.shot.buyWord == nil, !battleOn(first.shot) else {
            say("The Collection tab didn't open (screen: " + (cur?.shot.words.prefix(8).map(\.s).joined(separator: " | ") ?? "no picture") + "). Going back home.")
            press(battleTab); wait(2.5); return nil }
        // to the top of the list first (it can open where it was left)
        let x = W / 2
        for _ in 0..<2 { link.scrollDrag(Double(x), Double((H * 0.3).rounded()), Double(x), Double((H * 0.85).rounded()), ms: 300, hold: 100); wait(1.2) }
        let tally = CardTally(); tally.minConf = 0.25
        var pages = 0, still = 0, stopped: String? = nil
        while pages < 30 {
            guard let l = look(link, reader) else { stopped = "no picture of the screen"; break }
            if let b = l.shot.buyWord { stopped = "a buy word (\"\(b)\") showed"; break }
            if battleOn(l.shot) { stopped = "a battle started"; break }
            if !l.page.cardsScreen && pages > 0 && l.page.cards.isEmpty { stopped = "the Cards screen closed"; break }
            pages += 1
            let new = tally.add(l.page)
            still = new == 0 ? still + 1 : 0
            let f = tally.found.map { " of \($0.got)" } ?? ""
            say("Reading cards… page \(pages) (\(tally.owned.count)\(f) found)")
            if let f = tally.found, tally.owned.count >= f.got { break }
            if l.page.notFoundSeen && still >= 1 { break }
            if still >= 3 { break }
            // one slow drag up (no fling), held still at the end so the list stops where the finger stops
            link.scrollDrag(Double(x), Double((H * 0.78).rounded()), Double(x), Double((H * 0.42).rounded()), ms: 700, hold: 250)
            wait(1.5)
        }
        // back to the home screen (Battle tab), checked once
        press(battleTab); wait(2.5)
        if let l = look(link, reader), !l.shot.words.contains(where: { $0.c == "battle" && $0.r.midY > H * 0.6 }) , l.shot.buyWord == nil { press(battleTab); wait(2) }
        return ScanResult(account: account, read: tally.owned, found: tally.found, pages: pages, stopped: stopped)
    }

}
// <<< auto-deck

#if os(macOS)
extension PerfectDeck {
    /// The builder: tools/deck-builder.py when it is there and writes data/decks/suggested-<account>.json, else Swift.
    static func plan(account: String, owned: [String: Int], current: [String]? = nil, say: (String) -> Void) -> Plan {   // current: auto-deck
        let script = CardDB.dir + "/tools/deck-builder.py", out = CardDB.dir + "/data/decks/suggested-\(account).json"
        if FileManager.default.fileExists(atPath: script) {
            let t0 = Date()
            // `--account X --write` (tools/deck-builder.py's own usage line); ~12 s on the Mac, stopped after 4 min
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); p.arguments = [script, "--account", account, "--write"] + (current.map { ["--current", $0.joined(separator: ";")] } ?? [])   // auto-deck: score the deck in use too
            p.currentDirectoryURL = URL(fileURLWithPath: CardDB.dir)
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            if (try? p.run()) != nil {
                let end = Date().addingTimeInterval(240)
                while p.isRunning && Date() < end { Thread.sleep(forTimeInterval: 0.3) }
                if p.isRunning { p.terminate(); say("The deck builder took over 4 minutes: stopped.") }
            }
            let fresh = ((try? FileManager.default.attributesOfItem(atPath: out))?[.modificationDate] as? Date).map { $0 >= t0.addingTimeInterval(-1) } ?? false
            if fresh, let d = try? Data(contentsOf: URL(fileURLWithPath: out)), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let p = fromBuilder(j, owned: owned, account: account) { return p }
            say("The deck builder's answer wasn't readable: built here instead.")
        }
        return build(owned: owned, account: account)
    }

    // MARK: Supercell's official API (Isidro, Dec 20 2026: "update perfect deck using the apis info etc. put it all together")
    /// The account's cards from its profile when tools/cr-api.py wrote it ("source": "api") under `maxAge` ago (its
    /// "fetched" stamp, else the file date): the whole collection at game levels, so no Collection scroll is needed.
    static func apiFresh(_ prof: [String: Any]?, fileDate: Date?, now: Date = Date(), maxAge: TimeInterval = 2 * 3600) -> (cards: [String: Int], age: TimeInterval)? {
        guard let p = prof, p["source"] as? String == "api", let c = p["cards"] as? [String: Int], c.count >= 8 else { return nil }
        guard let when = (p["fetched"] as? String).flatMap({ ISO8601DateFormatter().date(from: $0) }) ?? fileDate else { return nil }
        let age = now.timeIntervalSince(when)
        return age >= -300 && age < maxAge ? (c, max(0, age)) : nil
    }
    /// Refresh the account from Supercell's API (`python3 -I tools/cr-api.py <account>`, ~2 s; only for accounts with a
    /// tag in data/api/tags.json), then apiFresh on its profile. nil = scan the phone as before. The key stays in cr-api.py.
    static func apiCards(_ account: String, say: (String) -> Void) -> (cards: [String: Int], age: TimeInterval)? {
        let script = CardDB.dir + "/tools/cr-api.py", tags = CardDB.dir + "/data/api/tags.json"
        let tagged = (try? Data(contentsOf: URL(fileURLWithPath: tags))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?[account] != nil
        guard tagged, FileManager.default.fileExists(atPath: script) else { return nil }
        say("Account \(account). Asking Supercell's API for its cards…")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); p.arguments = ["-I", script, account]
        p.currentDirectoryURL = URL(fileURLWithPath: CardDB.dir)
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        if (try? p.run()) != nil {
            let end = Date().addingTimeInterval(45)
            while p.isRunning && Date() < end { Thread.sleep(forTimeInterval: 0.2) }
            if p.isRunning { p.terminate() }
        }
        let date = (try? FileManager.default.attributesOfItem(atPath: profilePath(account)))?[.modificationDate] as? Date
        let r = apiFresh(profile(account), fileDate: date)
        if r == nil { say("Supercell's API had no fresh cards for \(account): reading the Cards screen instead.") }
        return r
    }

    static func scaled(_ img: CGImage, width: Int) -> CGImage? {
        let h = img.height * width / img.width
        guard let ctx = CGContext(data: nil, width: width, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high; ctx.draw(img, in: CGRect(x: 0, y: 0, width: width, height: h)); return ctx.makeImage()
    }

    /// `cr-eye perfect-deck --selftest`: the reader on the saved Cards-screen shots (tests/collection/*.png|jpg with a
    /// <name>.json of true {"Card": level}), plus the Swift plan on every saved collection. Prints PASS/FAIL lines.
    static func selfTest() -> Bool {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { if !ok { fails += 1 }; print((ok ? "PASS " : "FAIL ") + what) }
        let dir = CardDB.dir + "/tests/collection"
        let shots = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".png") || $0.hasSuffix(".jpg") }.sorted()
        if let reader = CardPageReader() {
            check(reader.artCount >= 100, "card pictures loaded: \(reader.artCount)")
            if shots.isEmpty { print("SKIP no Cards-screen shots in tests/collection") }
            let tally = CardTally()
            for s in shots {
                guard let f = Frame.load(dir + "/" + s) else { check(false, "\(s): unreadable"); continue }
                let t0 = Date(), page = reader.read(f.image)
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                tally.add(page)
                if ProcessInfo.processInfo.environment["CR_EYE_DEBUG"] != nil {
                    for c in page.cards { print(String(format: "     %@ L%d conf %.2f (next %@) at %.0f,%.0f", c.name, c.level, c.conf, c.second, c.box.midX, c.box.midY)) }
                    for (w, r) in page.words where Collection.level(w) != nil || CardPageReader.clean(w).contains("found") || CardPageReader.clean(w).contains("collection") || CardPageReader.clean(w) == "boosted" {
                        print(String(format: "     word \"%@\" at %.0f,%.0f w %.0f", w, r.midX, r.midY, r.width)) }
                }
                let truthPath = dir + "/" + (s as NSString).deletingPathExtension + ".json"
                let got = page.cards.filter { $0.conf >= 0.25 }
                guard let td = try? Data(contentsOf: URL(fileURLWithPath: truthPath)), let truth = try? JSONDecoder().decode([String: Int].self, from: td) else {
                    print("INFO \(s): \(got.count) cards, no truth file: " + got.map { "\($0.name) \($0.level)" }.joined(separator: ", ")); continue }
                let right = got.filter { g in truth.contains { CardDB.norm($0.key) == CardDB.norm(g.name) && $0.value == g.level } }
                let wrong = got.filter { g in !truth.keys.contains { CardDB.norm($0) == CardDB.norm(g.name) } }
                let missed = truth.keys.filter { k in !got.contains { CardDB.norm($0.name) == CardDB.norm(k) } }
                check(wrong.isEmpty && right.count >= truth.count - 1,
                      "\(s): \(right.count)/\(truth.count) cards right, \(wrong.count) wrong\(wrong.isEmpty ? "" : " (" + wrong.map { "\($0.name) \(String(format: "%.2f", $0.conf))" }.joined(separator: ", ") + ")")\(missed.isEmpty ? "" : ", missed " + missed.sorted().joined(separator: ", ")), \(ms) ms")
                for g in got where truth.contains(where: { CardDB.norm($0.key) == CardDB.norm(g.name) && $0.value != g.level }) {
                    print("     level misread: \(g.name) read \(g.level), true \(truth.first { CardDB.norm($0.key) == CardDB.norm(g.name) }!.value)") }
                // the iPhone's way: the broadcast frame is 1000 px wide (the scan uses Vision's accurate text model: at this size
                // the fast one missed 5 of 20 labels, Dec 20 2026)
                if let small = scaled(f.image, width: 1000) {
                    let g2 = reader.read(small).cards.filter { $0.conf >= 0.25 }
                    let right2 = g2.filter { g in truth.contains { CardDB.norm($0.key) == CardDB.norm(g.name) && $0.value == g.level } }
                    let named2 = g2.filter { g in truth.keys.contains { CardDB.norm($0) == CardDB.norm(g.name) } }
                    let wrong2 = g2.filter { g in !truth.keys.contains { CardDB.norm($0) == CardDB.norm(g.name) } }
                    check(wrong2.isEmpty && named2.count >= truth.count - 1, "\(s) at 1000 px (the iPhone's frame): \(named2.count)/\(truth.count) named, \(right2.count) with the right level, \(wrong2.count) wrong" + (wrong2.isEmpty ? "" : " (" + wrong2.map { "\($0.name) \(String(format: "%.2f", $0.conf))" }.joined(separator: ", ") + ")"))
                }
            }
            if !shots.isEmpty { print("INFO all shots together: \(tally.owned.count) cards" + (tally.found.map { ", the screen says found \($0.got)/\($0.total)" } ?? "")) }
        } else { check(false, "reader: no card pictures or no data/collection-fit.json") }
        // the plan on each saved collection (no file is written)
        let accts = Set(["account-a"] + ((try? FileManager.default.contentsOfDirectory(atPath: CardDB.dir + "/data/collections")) ?? [])
            .filter { $0.hasSuffix(".json") && !$0.contains("-") }.map { String($0.dropLast(5)) })
        for acct in accts.sorted() {
            let owned = loadOwned(acct)
            guard owned.count >= 8 else { print("SKIP plan for \(acct): \(owned.count) cards on file"); continue }
            let p = build(owned: owned, account: acct)
            let names = p.now.map(\.name)
            check(p.now.count == 8 && Set(names.map(CardDB.norm)).count == 8 && names.allSatisfy { ownedName($0, owned) != nil },
                  "plan \(acct): 8 different owned cards (\(names.joined(separator: ", ")), \(p.nowElixir) elixir)")
            check(p.app.hasPrefix("clashroyale://copyDeck?deck=") && p.link.hasPrefix("https://link.clashroyale.com/deck/"), "plan \(acct): copy links")
            check(p.grow.count == 8, "plan \(acct): grow into \(p.growName), \(p.path.count) steps")
        }
        // the builder's file, read loosely
        let sample: [String: Any] = ["now": ["cards": [["name": "Knight", "level": 3], "Archers", "Arrows", "Fireball", "Giant", "Minions", "Musketeer", "Mini P.E.K.K.A"], "why": ["test"]],
                                     "grow": ["name": "G", "cards": ["Hog Rider", "Mini P.E.K.K.A", "Inferno Tower", "Musketeer", "Valkyrie", "Skeletons", "The Log", "Arrows"],
                                              "upgrade_path": [["card": "Hog Rider", "from": 1, "to": 5], "Unlock Valkyrie"]], "summary": "S"]
        let bp = fromBuilder(sample, owned: ["Knight": 3, "Archers": 4], account: "x")
        check(bp?.now.first?.level == 3 && bp?.now[1].level == 4 && bp?.growName == "G" && bp?.path.count == 2 && bp?.summary == "S", "builder file: decks, levels, path and summary read")
        check(fromBuilder(["now": ["A", "B"]], owned: [:], account: "x") == nil, "builder file: a 2-card deck is refused")
        // the builder's real files (data/decks/suggested-<account>.json), when it has written some
        for f in ((try? FileManager.default.contentsOfDirectory(atPath: CardDB.dir + "/data/decks")) ?? []).filter({ $0.hasPrefix("suggested-") && $0.hasSuffix(".json") && $0 != "suggested-src.json" }) {
            let acct = String(f.dropFirst(10).dropLast(5))
            let j = (try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/decks/" + f))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let p = j.flatMap { fromBuilder($0, owned: loadOwned(acct), account: acct) }
            check(p?.now.count == 8 && p?.grow.count == 8 && !(p?.app.isEmpty ?? true), "builder file \(f): " + (p.map { "now " + $0.now.map(\.name).joined(separator: ", ") + ", \($0.path.count) path steps" } ?? "not readable"))
        }
        // collection files in a scratch folder: a new account gets a builder profile with its cards inside, a profile's
        // other keys stay, a "cardsFrom" profile gets its plain file written
        let keep = CardDB.dir, tmp = NSTemporaryDirectory() + "pdeck-selftest-\(getpid())"
        try? FileManager.default.createDirectory(atPath: tmp + "/data/collections", withIntermediateDirectories: true)
        CardDB.dir = tmp
        saveOwned(["Knight": 3, "Archers": 0], account: "newbie")
        let prof = profile("newbie")
        check((prof?["cards"] as? [String: Int]) == ["Knight": 3, "Archers": 1], "collection: a new account's profile holds its cards (unread level = 1)")
        try? JSONSerialization.data(withJSONObject: ["king": 9, "cards": ["Knight": 3]]).write(to: URL(fileURLWithPath: profilePath("pro")))
        saveOwned(["Knight": 4, "Zap": 2], account: "pro")
        check(profile("pro")?["king"] as? Int == 9 && loadOwned("pro") == ["Knight": 4, "Zap": 2], "collection: profile keys kept, levels updated")
        try? JSONSerialization.data(withJSONObject: ["cardsFrom": "data/x-cards.json"]).write(to: URL(fileURLWithPath: profilePath("ref")))
        saveOwned(["Zap": 5], account: "ref")
        check(plain(tmp + "/data/x-cards.json") == ["Zap": 5] && loadOwned("ref") == ["Zap": 5], "collection: a cardsFrom profile's file is written")
        // Supercell's API profile: used when "source" is "api" and it is under 2 hours old, else the scan runs
        let apiProf: [String: Any] = ["source": "api", "fetched": "2026-12-20T23:00:00Z", "cards": ["Knight": 6, "Archers": 6, "Giant": 6, "Minions": 6, "Musketeer": 5, "Arrows": 6, "Fireball": 5, "Zap": 6]]
        let t = ISO8601DateFormatter().date(from: "2026-12-20T23:30:00Z")!
        check(apiFresh(apiProf, fileDate: nil, now: t)?.cards.count == 8 && Int(apiFresh(apiProf, fileDate: nil, now: t)?.age ?? 0) == 1800, "API cards: fresh profile used (30 min old)")
        check(apiFresh(apiProf, fileDate: nil, now: t.addingTimeInterval(2 * 3600)) == nil, "API cards: over 2 hours old -> scan")
        check(apiFresh(apiProf.merging(["source": "screen"]) { $1 }, fileDate: t, now: t) == nil && apiFresh(nil, fileDate: t, now: t) == nil, "API cards: not from the API -> scan")
        check(apiCards("no-tag-account", say: { _ in }) == nil, "API cards: an account with no tag -> scan")
        CardDB.dir = keep; try? FileManager.default.removeItem(atPath: tmp)
        print(fails == 0 ? "perfect-deck selftest: all passed" : "perfect-deck selftest: \(fails) failed")
        return fails == 0
    }
}
#endif
