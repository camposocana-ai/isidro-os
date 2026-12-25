import CoreGraphics
import Foundation
import Vision

struct Blob: Codable { var x: Int; var y: Int; var size: Int }   // reference px, centre of a troop badge cluster

struct GameState: Codable {
    var t: Double = 0                  // seconds since watch start
    var battle = false
    var elixir: Int? = nil             // whole elixir 0-10 (bar)
    var elixirFrac: Double? = nil      // bar fill 0-10 incl. the segment that is filling
    var elixirOCR: Int? = nil          // digit read by Vision (cross-check)
    var timer: String? = nil           // "2:01"
    var timerSec: Int? = nil
    var myLeft: Int? = nil, myRight: Int? = nil, myKing: Int? = nil
    var enemyLeft: Int? = nil, enemyRight: Int? = nil, enemyKing: Int? = nil
    var hand: [String] = []            // 4 card names ("?" = unknown)
    var handConf: [Double] = []
    var handGrey: [Bool]? = nil        // per slot: drawn greyed out = the game says I can't pay for it (Eye.cardGrey)
    var next: String? = nil
    var enemies: [Blob] = []           // red level badges (enemy troops)
    var enemyKinds: [String?]? = nil   // per enemy badge: the unit's name when the troop detector is sure (TroopID)
    var enemyAir: [Bool?]? = nil       // per enemy badge: flies?
    var clocks: [Clock]? = nil         // deploy clocks on the field (Plays.swift): one per card being placed
    var flames: [Flame]? = nil         // big spell flames (a Fireball in flight or bursting)
    var playsRead: Bool? = nil         // the clock and flame reader ran on this stream (old logs: nil)
    var mine: [Blob] = []              // blue level badges (my troops)
    var oppTrophies: Int? = nil        // opponent's trophy count (top left)
    var ms: Double = 0                 // time spent reading this frame
}

/// The EYE: reads one frame. No training: Vision OCR for numbers, colour checks for the elixir bar
/// and troop badges, nearest-template matching for the cards.
final class Eye {
    let templateDir: String
    let troops = TroopID()
    let templates: CardTemplates
    let nextTemplates: CardTemplates
    var ocrEvery = 1                   // OCR every Nth frame (numbers change slowly); colour checks every frame
    private var trophyTick = 0
    private var towerFull = [Int?](repeating: nil, count: 6)   // each tower's full HP from the first 15 s of a battle
    private var myGone: [Double?] = [nil, nil]   // since when my (left, right) princess tower's HP has not been read
    /// time the junk filter took on the last frame (ms)
    private(set) var junkMs = 0.0
    /// the junk filter (Junk.swift) and what it dropped on the last frame (why, blob)
    let junk = JunkFilter()
    private(set) var lastJunk: [(s0: String, b: Blob)] = []
    private var n = 0
    private var last = GameState()
    var smooth = false                 // live mode: drop impossible tower readings (HP never goes up, never halves in one read)
    private var held: [String: (v: Int, n: Int)] = [:]

    private func steady(_ s: inout GameState) {
        func f(_ key: String, _ v: Int?) -> Int? {
            guard let v else { return nil }
            guard let h = held[key] else { held[key] = (v, 1); return v }
            if v == h.v || (v < h.v && h.v - v < 600) { held[key] = (v, 1); return v }
            // a big drop: believe it once 2 reads in a row agree; HP going UP: only after 5 (towers never heal)
            let need = v > h.v ? 5 : 2
            if let p = pending[key], p.v == v {
                if p.n + 1 >= need { held[key] = (v, 1); pending[key] = nil; return v }
                pending[key] = (v, p.n + 1); return h.v
            }
            pending[key] = (v, 1); return h.v
        }
        s.myLeft = f("ml", s.myLeft); s.myRight = f("mr", s.myRight); s.myKing = f("mk", s.myKing)
        s.enemyLeft = f("el", s.enemyLeft); s.enemyRight = f("er", s.enemyRight); s.enemyKing = f("ek", s.enemyKing)
    }
    private var pending: [String: (v: Int, n: Int)] = [:]
    func resetSmoothing() { held = [:]; pending = [:] }

    init(templateDir: String) {
        // Cut templates (exact, from real frames) first; templates from the 120 card pictures cover every other card.
        // CR_EYE_ART_ONLY=1 uses only the picture templates (to measure them).
        self.templateDir = templateDir
        let artOnly = ProcessInfo.processInfo.environment["CR_EYE_ART_ONLY"] != nil
        templates = CardTemplates(dirs: (artOnly ? [] : [templateDir + "/hand"]) + [templateDir + "/art-hand"])
        nextTemplates = CardTemplates(dirs: (artOnly ? [] : [templateDir + "/next"]) + [templateDir + "/art-next"])
        // A card picked up (selected, or held while a drag starts) rises ~15-20 px and its bottom shows the elixir drop
        // (13-40-31: 48 of 354 reads had a "?", nearly all the raised card). Each hand slot is also read 6-24 px higher
        // and 6 px lower; the closest fit wins (a moved box pays a small cost, so a card sitting where it belongs wins ties).
        templates.shifts = [0, -6, -12, -18, -24, 6]
        // The hand can only hold the deck's 8 cards: choosing among 8 instead of 120 makes the picture templates reliable.
        if let deck = Account.deck(nil) { useDeck(deck) }
    }

    /// Match the hand only against these 8 cards (the signed-in account's deck).
    /// No deck known: match the hand against every card with a template (Dec 19 2026: "when i click play it should
    /// switch to the deck thats selected").
    func useAnyDeck() { templates.allowed = nil; nextTemplates.allowed = nil; unlearned = []; deck = []; resetCycle() }
    func useDeck(_ deck: [String]) {
        self.deck = deck; resetCycle()
        let set = Set(deck.map(CardDB.norm) + ["empty"]); templates.allowed = set; nextTemplates.allowed = set
        let cut = Set(((try? FileManager.default.contentsOfDirectory(atPath: templateDir + "/hand")) ?? []).map(CardDB.norm))
        unlearned = set.subtracting(cut).subtracting(["empty"])
    }

    /// The 13 number boxes (timer, 6 towers twice, their trophies) for the gold badges found on a frame.
    private func numberBoxes(_ found: [CGRect?]) -> (boxes: [CGRect], readTrophies: Bool) {
        // Each tower's number sits right of its gold level badge. The towers are drawn at different heights from
        // match to match (34 px apart on Dec 19), so the box comes from where the badge is; the fixed box is the fallback.
        let fixed = [Layout.enemyLeftHP, Layout.enemyRightHP, Layout.enemyKingHP, Layout.myLeftHP, Layout.myRightHP, Layout.myKingHP]
        let hpBoxes = (0..<6).map { found[$0] ?? fixed[$0] }
        // Review Dec 20 2026 A6: 15 Vision reads took ~250 ms every other frame. The elixir digit is no longer read
        // (the bar is right 27/27; the digit was only a cross-check) and their trophies only until known in a battle
        // (and every 10th read): 13 boxes, mostly 12.
        let readTrophies = last.oppTrophies == nil || !last.battle || trophyTick % 10 == 0; trophyTick += 1
        let boxes = [Layout.timer] + hpBoxes + (0..<6).map { hpBoxes[$0].offsetBy(dx: 0, dy: found[$0] == nil ? Layout.hpShift : 4) }
            + (readTrophies ? [Layout.oppTrophies] : [])
        return (boxes, readTrophies)
    }

    // asyncOCR (Isidro, Dec 21 2026: "can we make it a bit faster in general? response times in particular"): on the Duo
    // every 3rd read also ran the number boxes through Vision (~110 ms more, 147 ms p90 against 41 ms median), so a card
    // or troop could wait ~0.25 s to be seen. Now the boxes are cut and copied on the read (no frame is kept: the
    // broadcast extension has a 50 MB cap) and Vision reads them on a background queue; the read uses the newest finished
    // result (at most CR_EYE_OCR_STALE_S old, from this battle). A new job starts every CR_EYE_OCR_EVERY_S (0.3 s).
    var asyncOCR = false
    private let ocrQ = DispatchQueue(label: "cr-eye.ocr", qos: .userInitiated)
    private let ocrLock = NSLock()
    private var ocrBusy = false, ocrStart = -99.0, ocrGen = 0
    private var ocrDone: (raw: [String], found: [CGRect?], readTrophies: Bool, gen: Int, at: Double)? = nil
    private func asyncNumbers(_ f: Frame) -> (raw: [String], found: [CGRect?], readTrophies: Bool)? {
        let now = ProcessInfo.processInfo.systemUptime
        ocrLock.lock(); let done = ocrDone; ocrDone = nil; let busy = ocrBusy; let gen = ocrGen; ocrLock.unlock()
        if !busy, now - ocrStart >= Eye.knobE("CR_EYE_OCR_EVERY_S", 0.3) {
            let found = Eye.hpBoxes(f), nb = numberBoxes(found)
            let imgs: [CGImage?] = nb.boxes.map { r in f.crop(r).flatMap { Eye.upscale($0, 2) } }   // copies: f is not kept
            ocrStart = now
            ocrLock.lock(); ocrBusy = true; ocrLock.unlock()
            let rt = nb.readTrophies
            ocrQ.async { [weak self] in
                let raw = Eye.ocrImages(imgs)
                guard let self else { return }
                self.ocrLock.lock(); self.ocrDone = (raw, found, rt, gen, ProcessInfo.processInfo.systemUptime); self.ocrBusy = false; self.ocrLock.unlock()
            }
        }
        guard let d = done, d.gen == gen, now - d.at < Eye.knobE("CR_EYE_OCR_STALE_S", 1.0) else { return nil }
        return (d.raw, d.found, d.readTrophies)
    }
    static func knobE(_ k: String, _ d: Double) -> Double { ProcessInfo.processInfo.environment[k].flatMap(Double.init) ?? d }

    func read(_ f: Frame, t: Double = 0) -> GameState {
        let t0 = Date()
        var s = GameState(); s.t = t
        s.battle = Eye.isBattle(f)
        guard s.battle else { s.ms = Date().timeIntervalSince(t0) * 1000; last = s; ocrLock.lock(); ocrGen += 1; ocrDone = nil; ocrLock.unlock(); resetCycle(); junk.reset(); towerFull = [Int?](repeating: nil, count: 6); myGone = [nil, nil]; return s }
        (s.elixir, s.elixirFrac) = Eye.elixirBar(f)
        let doOCR = n % max(ocrEvery, 1) == 0; n += 1
        let fixed = [Layout.enemyLeftHP, Layout.enemyRightHP, Layout.enemyKingHP, Layout.myLeftHP, Layout.myRightHP, Layout.myKingHP]
        var job: (raw: [String], found: [CGRect?], readTrophies: Bool)? = nil
        if asyncOCR { job = asyncNumbers(f) }
        else if doOCR {
            let found = Eye.hpBoxes(f), nb = numberBoxes(found)
            job = (Eye.ocrMany(f, nb.boxes), found, nb.readTrophies)
        }
        if let job {
            let found = job.found, raw = job.raw, readTrophies = job.readTrophies
            var reads = Array(raw[0..<7])
            for i in 0..<6 {   // keep the read with more digits (a clipped number loses digits)
                let m = i == 2 || i == 5 ? Eye.kingMax : Eye.princessMax
                let a = Eye.hp(raw[1 + i], max: m), b = Eye.hp(raw[7 + i], max: m)
                if let b, (a == nil || String(b).count > String(a!).count) { reads[1 + i] = raw[7 + i] }
            }
            if ProcessInfo.processInfo.environment["CR_EYE_DEBUG"] != nil { FileHandle.standardError.write("badges: \(found.map { $0.map { "\(Int($0.minX)),\(Int($0.minY))" } ?? "-" })\nocr: \(reads)\n".data(using: .utf8)!) }
            // The phone's rounded corner clips the timer: a "0" reads as D/O/Q, a "1" as ")".
            let tr = String(reads[0].map { "ODQoU".contains($0) ? "0" : (")]|lI!".contains($0) ? "1" : $0) })
            if let m = tr.range(of: #"\d[:.;]?\d\d"#, options: .regularExpression) {
                let d = tr[m].filter(\.isNumber)
                let tx = "\(d.prefix(1)):\(d.suffix(2))"; s.timer = tx
                let p = tx.split(separator: ":"); s.timerSec = Int(p[0])! * 60 + Int(p[1])!
            }
            // A box found from its gold badge is always read. Without the badge (Dec 19 review, account-c 10k):
            // - a King box is not read at all: an iPhone notification banner over it read as "+915" (16-20-25 t99.6);
            // - a princess box is read only while that tower had a number on the last frame (or this is the first
            //   battle frame): a destroyed tower's rubble with a card label over it ("Dart Goblin lv.15") read as 135.
            let prev = [last.enemyLeft, last.enemyRight, last.enemyKing, last.myLeft, last.myRight, last.myKing]
            let use = (0..<6).map { i in found[i] != nil || (i != 2 && i != 5 && (prev[i] != nil || !last.battle)) }
            func tower(_ i: Int) -> Int? {
                guard use[i], let v = Eye.hp(reads[1 + i], max: i == 2 || i == 5 ? Eye.kingMax : Eye.princessMax) else { return nil }
                // A card-name label ("Dart Goblin" / elixir drop / "lv.15") over a tower whose badge it hides reads "135":
                // a 3-digit read from a fixed box with the label's magenta elixir drop in it is the label (16-20-25 t258.5).
                if found[i] == nil, v < 1000, Eye.magentaCount(f, fixed[i]) >= 30 { return nil }
                // Towers never heal: once their full HP is known (the reads of the first 15 s), a higher read is a misread
                // (Dec 20 2026: "me 4769/1629" while that tower was 1750 told the Brain a hurt tower was healthy).
                // Only while the clock runs on from the last frame (a jump of 10+ s is another match or a test frame).
                if (s.timerSec ?? 0) >= 165 { towerFull[i] = max(towerFull[i] ?? 0, v) }   // first 15 s: towers are full
                else if let full = towerFull[i], v > full + full / 30 + 20 { return prev[i] }
                return v
            }
            if let a = s.timerSec, let b = last.timerSec, abs(a - b) > 10 { towerFull = [Int?](repeating: nil, count: 6) }
            if s.timerSec == nil || last.timerSec == nil { towerFull = [Int?](repeating: nil, count: 6) }
            s.enemyLeft = tower(0); s.enemyRight = tower(1); s.enemyKing = tower(2)
            s.myLeft = tower(3); s.myRight = tower(4); s.myKing = tower(5)
            s.elixirOCR = last.elixirOCR
            if readTrophies, let m = raw[13].range(of: #"\d{1,5}"#, options: .regularExpression) { s.oppTrophies = Int(raw[13][m]) }
            else { s.oppTrophies = last.oppTrophies }
        } else {
            s.timer = last.timer; s.timerSec = last.timerSec
            s.enemyLeft = last.enemyLeft; s.enemyRight = last.enemyRight; s.enemyKing = last.enemyKing
            s.myLeft = last.myLeft; s.myRight = last.myRight; s.myKing = last.myKing; s.elixirOCR = last.elixirOCR; s.oppTrophies = last.oppTrophies
        }
        // The emote panel covers the cards and its icons sit on my half: no hand, no troops this frame.
        let emote = Eye.emotePanel(f)
        if !emote {
            var alts: [(name: String, d: Float)?] = []
            for r in Layout.cards {
                let n = templates.nearest(f, r)
                s.hand.append(n.d > 0.9 ? "?" : n.name); s.handConf.append((n.conf * 100).rounded() / 100); alts.append(n.alt)
            }
            s.handGrey = Layout.cards.map { Eye.colourShare(f, $0) < Eye.knobE("CR_EYE_GREY_MAX", 0.03) }
            // The hand never holds one card twice (8 different cards). Of two slots with the same name the less sure one
            // is a misread (599 of 4899 Mac reads had one, Dec 19): it takes its runner-up when that is a close fit not
            // already in the hand, else "?".
            for i in 0..<4 { for j in 0..<4 where j != i && s.hand[i] == s.hand[j] && s.hand[i] != "empty" && s.hand[i] != "?" {
                guard s.handConf[i] < s.handConf[j] || (s.handConf[i] == s.handConf[j] && i > j) else { continue }
                if let a = alts[i], a.d <= 0.9, a.name != "empty", !s.hand.contains(a.name) { s.hand[i] = a.name; s.handConf[i] = 0 } else { s.hand[i] = "?" }
            }}
            // While the deck is being learned (every card a candidate), an unsure name is a guess, mostly a greyed card read
            // as its look-alike (Duo 2026-12-21_154033: "Giant" median conf 0.07 and "Royal Hogs" 0.32 were a greyed Hog
            // Rider / Mini PEKKA; the bot was told it held them). Under CR_EYE_ADAPT_SHOW (0.4) it is "?": not played, not learned.
            if adapting { for i in s.hand.indices where s.hand[i] != "?" && s.hand[i] != "empty" && s.handConf[i] < Eye.knobE("CR_EYE_ADAPT_SHOW", 0.4) { s.hand[i] = "?" } }
            s.next = nextTemplates.match(f, Layout.nextCard).0
            repairDeckCard(f, s)
            learnNewCards(f, &s)
            // A card drawn greyed costs more than I have, so a name I could pay for is a misread (Duo 18:55, Dec 21 2026:
            // a greyed Executioner read as "Guards" (3) at 4.5 elixir was tapped 7 times and the game refused each one).
            if let g = s.handGrey, let e = s.elixirFrac {
                for i in s.hand.indices where i < g.count && g[i] && s.hand[i] != "?" && s.hand[i] != "empty"
                    && Double(CardDB.elixir(s.hand[i])) <= e - Eye.knobE("CR_EYE_GREY_SLACK", 0.3) { s.hand[i] = "?"; s.handConf[i] = 0 }
            }
            (s.enemies, s.mine) = Eye.blobs(f)
        }
        if !troops.known.isEmpty || troops.hasModel, !s.enemies.isEmpty {   // a model alone also names (review A2)
            // my princess tower counts as down once its HP has gone unread 3 s (a building may then stand on my half there)
            for (i, hp) in [s.myLeft, s.myRight].enumerated() { myGone[i] = hp == nil ? (myGone[i] ?? t) : nil }
            let down = (myGone[0].map { t - $0 >= 3 } ?? false, myGone[1].map { t - $0 >= 3 } ?? false)
            let l = troops.label(f, s.enemies, t: t, mine: s.mine, myDown: down); s.enemyKinds = l.map(\.0); s.enemyAir = l.map(\.1)
        }
        // Junk (crown counters, red text, river glow, their towers' paint and HP bars) out before the BRAIN sees it
        // (Sources/CREye/Junk.swift). After the troop namer: a named unit is dropped only as the river ghost or still tower paint.
        if JunkFilter.on, !s.enemies.isEmpty {
            let j0 = Date()
            let tid = troops, allRed = s.enemies
            let r = junk.filter(s.enemies, kinds: s.enemyKinds, t: t, frame: f, mine: s.mine, askNamer: tid.hasModel ? { b in
                guard let img = TroopID.crop(f, x: b.x, y: b.y, body: b.size >= TroopID.bodySize), let p = TroopID.featurePrint(img) else { return nil }
                return tid.modelProbs(p)?["_other"] } : nil)
            if !r.dropped.isEmpty {
                s.enemies = r.keep.map { s.enemies[$0] }
                if let k = s.enemyKinds { s.enemyKinds = r.keep.map { k[$0] } }
                if let a = s.enemyAir { s.enemyAir = r.keep.map { a[$0] } }
                if s.enemyKinds?.isEmpty == true { s.enemyKinds = nil; s.enemyAir = nil }
            }
            junkMs = Date().timeIntervalSince(j0) * 1000
            lastJunk = r.dropped.map { (s0: $0.value, b: allRed[$0.key]) }
        } else { junkMs = 0; lastJunk = [] }
        let cl = Plays.clocks(f), fl = Plays.flames(f).filter { $0.size >= 40 }
        if !cl.isEmpty { s.clocks = cl }; if !fl.isEmpty { s.flames = fl }; s.playsRead = true
        if smooth { steady(&s) }
        s.ms = (Date().timeIntervalSince(t0) * 1000).rounded()
        last = s
        return s
    }

    // MARK: learning a new card's real look
    /// Cards of the deck that have no template cut from a real frame yet (only the picture template).
    var unlearned: Set<String> = []
    private var learned: [String: Int] = [:]
    private var deck: [String] = []
    /// When a hand slot reads a deck card that has only a picture template, save that crop as a real template
    /// (2 in colour, 2 greyed) so the next reads are exact. Only deck cards; with 2+ new cards the read must be confident.
    /// Also names a "?" slot from the read before (below).
    // Adapt to any account's deck (Isidro, Dec 19 2026: "account-c. Allow any account and allow it to adapt to new decks."):
    // Clash Pilot read account-c's hand as ?,?,?,? because the Eye starts on data/deck.json (account-a's 8). With
    // autoAdapt on, a hand that stays unreadable (3+ of 4 "?" on 12 battle reads in a row, ~2-3 s) is read against every
    // card; the 8 cards then seen 5+ times (and 15%+ of the most seen) become the deck, and onDeck hands it to the Brain.
    // A later unreadable stretch starts it again, so a wrong card learned corrects itself. The Mac's play loop has its
    // own learner (main.swift) and leaves this off.
    var autoAdapt = false
    var onDeck: (([String]) -> Void)? = nil
    private var unreadRun = 0, adapting = false, seenAny: [String: Int] = [:], sureSeen: [String: Int] = [:]
    var adaptingDeck: Bool { adapting }
    func adapt(_ s: GameState) {
        guard autoAdapt, s.battle else { return }
        if !adapting {
            if s.hand.count == 4, s.hand.filter({ $0 == "?" }).count >= 3 { unreadRun += 1 } else { unreadRun = 0 }
            if unreadRun >= 12 { unreadRun = 0; adapting = true; seenAny = [:]; sureSeen = [:]; useAnyDeck() }
            return
        }
        // greyed cards are where the look-alike misreads come from (Guards / Giant / Royal Hogs): only coloured ones count
        let grey = s.handGrey ?? []
        let colour = s.hand.indices.filter { !($0 < grey.count && grey[$0]) }.map { s.hand[$0] }
        let cards = (colour + [s.next ?? ""]).filter { $0 != "?" && $0 != "empty" && !$0.isEmpty }
        if Set(cards).count == cards.count { for c in cards { seenAny[c, default: 0] += 1 } }     // a doubled card = a misread
        // a card joins only after CR_EYE_ADAPT_SURE_N (3) reads at CR_EYE_ADAPT_SURE (0.7)+: every real card shows in colour,
        // read sure, some of the time (Duo 2026-12-21: p90 0.74-1.00); a look-alike misread never does (Giant 0.29, Royal Hogs 0.49)
        for (i, (c, k)) in zip(s.hand, s.handConf).enumerated() where c != "?" && c != "empty" && !(i < grey.count && grey[i])
            && k >= Eye.knobE("CR_EYE_ADAPT_SURE", 0.7) { sureSeen[c, default: 0] += 1 }
        let top = seenAny.values.max() ?? 0
        let sure = seenAny.filter { $0.value >= 5 && Double($0.value) >= 0.15 * Double(top)
            && (sureSeen[$0.key] ?? 0) >= Int(Eye.knobE("CR_EYE_ADAPT_SURE_N", 3)) }.sorted { $0.value > $1.value }.map(\.key)
        if sure.count >= 8 { adapting = false; let d = Array(sure.prefix(8)); useDeck(d); onDeck?(d) }
    }

    // One card of the deck list is wrong (Dec 19 phone matches 21-26 to 21-50: the deck file said Spear Goblins, the
    // hand held a Fireball, so that slot read "?" in every read and the card was never played; 15-52-25: an evolved
    // Tesla in a account-c deck list without it). The adapter above only wakes on 3+ "?" slots. Here: when exactly one
    // slot reads "?" and, read against every card, it is the same card outside the deck (close fit, clear winner, not
    // shown in another slot) on 4 such reads, it joins the deck in place of the deck card not seen for the longest
    // (never one in the hand or next right now). The swapped-out card coming back is repaired the same way.
    // Every account, Mac and phone; onDeck tells the Brain.
    var repairDeck = true
    private var seenAt: [String: Int] = [:], deckReads = 0, stranger: (card: String, n: Int)? = nil
    private func repairDeckCard(_ f: Frame, _ s: GameState) {
        guard repairDeck, !adapting, deck.count == 8, s.hand.count == 4 else { return }
        deckReads += 1
        let shown = Set((s.hand + [s.next ?? ""]).map(CardDB.norm))
        for k in shown { seenAt[k] = deckReads }
        let qs = (0..<4).filter { s.hand[$0] == "?" }
        guard qs.count == 1 else { return }
        let keep = templates.allowed; templates.allowed = nil
        let x = templates.nearest(f, Layout.cards[qs[0]]); templates.allowed = keep
        let deckKeys = Set(deck.map(CardDB.norm)), xk = CardDB.norm(x.name)
        guard x.d < 0.6, x.conf >= 0.2, x.name != "?", xk != "empty", !deckKeys.contains(xk), !shown.contains(xk) else { stranger = nil; return }
        stranger = stranger?.card == x.name ? (x.name, stranger!.n + 1) : (x.name, 1)
        guard stranger!.n >= 4, let out = deck.filter({ !shown.contains(CardDB.norm($0)) })
                .min(by: { seenAt[CardDB.norm($0), default: 0] < seenAt[CardDB.norm($1), default: 0] }) else { return }
        let d = deck.map { $0 == out ? x.name : $0 }
        FileHandle.standardError.write("deck repaired: \(x.name) is in the deck, not \(out)\n".data(using: .utf8)!)
        stranger = nil; useDeck(d); onDeck?(d)
    }

    func learnNewCards(_ f: Frame, _ s: inout GameState) {
        defer { prevHand = s.hand }
        guard s.hand.count == 4 else { return }
        if !unlearned.isEmpty, let e = s.elixir {
            for i in 0..<4 {
                let name = s.hand[i]; let k = CardDB.norm(name)
                guard unlearned.contains(k), unlearned.count == 1 || s.handConf[i] >= 0.3 else { continue }
                let grey = e < CardDB.elixir(name), key = k + (grey ? "|grey" : "")
                guard learned[key, default: 0] < 2, let c = f.crop(Layout.cards[i]) else { continue }
                learned[key, default: 0] += 1
                ArtTemplates.save(c, templateDir + "/hand/\(name)/auto-\(grey ? "grey" : "art")-\(learned[key]!).png")
                templates.items.append((name, CardTemplates.vec(c)))
                FileHandle.standardError.write("learned the real look of \(name)\(grey ? " (greyed)" : "")\n".data(using: .utf8)!)
                if learned[k, default: 0] >= 2 && learned[k + "|grey", default: 0] >= 2 { unlearned.remove(k) }
            }
        }
        nameUnknownSlot(f, &s)
    }

    // A slot that reads "?" (the evolved Tesla in its lit look, Dec 19 16-20-25) is named from the read before:
    // - it changed while the next card changed (N -> M): a card was played there and N came in, so it is N;
    // - it was card X and the next card stayed the same: nothing was played, it is still X (lit, greyed or dragged).
    // Only when that slot alone changed, both next reads are known, and the name is a deck card not shown in another
    // slot. The name sticks while the slot stays "?". The "?" crop is saved as that card's template once the same
    // answer held for 3+ reads over 1.5+ s (never on one read: a card sliding in).
    private var prevHand: [String] = [], prevNext: String? = nil
    private var unknownSlot: (slot: Int, card: String, since: Double, n: Int)? = nil
    private func resetCycle() { prevHand = []; prevNext = nil; unknownSlot = nil }

    private func nameUnknownSlot(_ f: Frame, _ s: inout GameState) {
        defer { prevNext = s.next }
        let known = { (c: String?) in c != nil && c != "?" && c != "empty" }
        let qs = (0..<4).filter { s.hand[$0] == "?" }
        guard qs.count == 1, let slot = qs.first else { unknownSlot = nil; return }
        var name: String? = unknownSlot.flatMap { $0.slot == slot ? $0.card : nil }
        if name == nil, prevHand.count == 4, (0..<4).filter({ prevHand[$0] != s.hand[$0] }) == [slot], prevHand[slot] != "?",
           known(prevNext), known(s.next) {
            name = s.next != prevNext ? prevNext : (known(prevHand[slot]) ? prevHand[slot] : nil)
        }
        let deckKeys = Set(deck.map(CardDB.norm))
        guard let nm = name, deckKeys.contains(CardDB.norm(nm)),
              !s.hand.contains(where: { CardDB.norm($0) == CardDB.norm(nm) }) else { unknownSlot = nil; return }
        s.hand[slot] = nm
        if let u = unknownSlot, u.slot == slot, u.card == nm { unknownSlot = (slot, nm, u.since, u.n + 1) } else { unknownSlot = (slot, nm, s.t, 1) }
        guard let u = unknownSlot, u.n >= 3, s.t - u.since >= 1.5, let e = s.elixir, let c = f.crop(Layout.cards[slot]) else { return }
        let grey = e < CardDB.elixir(nm), key = CardDB.norm(nm) + (grey ? "|slot-grey" : "|slot")
        // the picture must agree: a greyed crop named as a card I could pay for is a wrong name (Dec 21: a greyed
        // Executioner was saved as templates/hand/Archers/auto-slot-grey-1.png)
        if let g = s.handGrey, slot < g.count, g[slot] != grey { return }
        guard learned[key, default: 0] < 2 else { return }
        learned[key, default: 0] += 1
        ArtTemplates.save(c, templateDir + "/hand/\(nm)/auto-slot-\(grey ? "grey" : "art")-\(learned[key]!).png")
        templates.items.append((nm, CardTemplates.vec(c)))
        FileHandle.standardError.write("learned another look of \(nm) (named from the card cycle)\n".data(using: .utf8)!)
    }

    // MARK: colour checks

    /// Share of strongly coloured pixels (channel spread > 25) in the middle of a card box. Clash draws a card it can't
    /// pay for in grey: 0.007 or less on the Duo's 18:55 match pictures (Dec 21 2026), every coloured card 0.27 or more.
    static func colourShare(_ f: Frame, _ r: CGRect) -> Double {
        var n = 0, c = 0
        for j in 0..<14 { for i in 0..<12 {
            // the middle of the art only: the box's top rows are the blue board above the card (Mac frames, Dec 21)
            let x = r.minX + r.width * (0.22 + 0.56 * CGFloat(i) / 11), y = r.minY + r.height * (0.35 + 0.55 * CGFloat(j) / 13)
            let (px, py) = f.p(x, y); let (R, G, B) = f.rgb(px, py)
            n += 1; if max(R, G, B) - min(R, G, B) > 25 { c += 1 }
        } }
        return n > 0 ? Double(c) / Double(n) : 1
    }

    /// Where each tower's HP number is: [enemyLeft, enemyRight, enemyKing, myLeft, myRight, myKing], nil when no badge
    /// is seen (tower down, or covered). Searches a band around each tower for a cluster of gold rows.
    static func hpBoxes(_ f: Frame) -> [CGRect?] {
        // (x range of the badge search, y range, width of the number box)
        let zones: [(ClosedRange<Int>, ClosedRange<Int>)] = [
            (220...272, 170...320), (610...662, 170...320), (390...452, 60...200),
            (220...272, 840...960), (610...662, 840...960), (390...452, 1020...1120)]
        return zones.map { (xs, ys) -> CGFloat? in
            var rows: [(Int, Int, Int)] = []     // (y, gold count, right-most gold x)
            for y in stride(from: ys.lowerBound, through: ys.upperBound, by: 2) {
                var n = 0, rx = 0
                for x in xs { let (px, py) = f.p(CGFloat(x), CGFloat(y)); if isBadgeGold(f.rgb(px, py)) { n += 1; rx = x } }
                rows.append((y, n, rx))
            }
            // longest run of rows with gold (gaps of one row allowed: the level digit is dark)
            var best: [(Int, Int, Int)] = [], cur: [(Int, Int, Int)] = [], gap = 0
            for r in rows {
                if r.1 >= 2 { cur.append(r); gap = 0 } else if !cur.isEmpty { gap += 1; if gap > 1 { if cur.count > best.count { best = cur }; cur = []; gap = 0 } }
            }
            if cur.count > best.count { best = cur }
            guard best.count >= 5, best.count <= 16 else { return nil }    // a badge is ~22 px tall = 11 rows
            return CGFloat(best.first!.0 + best.last!.0) / 2
        }.enumerated().map { i, cy in
            // x never moves; the number's centre is 9 px above the badge centre on enemy towers (it sits over the
            // bar) and 9 px below it on mine (it sits in the bar). Measured Dec 19 on both matches.
            guard let cy else { return nil }
            let fixed = [Layout.enemyLeftHP, Layout.enemyRightHP, Layout.enemyKingHP, Layout.myLeftHP, Layout.myRightHP, Layout.myKingHP][i]
            let mid = cy + (i < 3 ? -9 : 9)
            return CGRect(x: fixed.minX, y: mid - fixed.height / 2, width: fixed.width, height: fixed.height)
        }
    }

    /// Bright magenta pixels (an elixir drop) in a box, sampled every 2 px.
    static func magentaCount(_ f: Frame, _ r: CGRect) -> Int {
        var n = 0
        for y in stride(from: r.minY, to: r.maxY, by: 2) { for x in stride(from: r.minX, to: r.maxX, by: 2) {
            let (px, py) = f.p(x, y); if isMagenta(f.rgb(px, py)) { n += 1 }
        }}
        return n
    }

    /// The gold shield with the tower level that sits left of every tower's HP number.
    static func isBadgeGold(_ c: (Int, Int, Int)) -> Bool { c.0 > 200 && c.1 > 140 && c.2 < 90 && c.0 - c.2 > 140 }

    static func isMagenta(_ c: (Int, Int, Int)) -> Bool { c.0 > 170 && c.2 > 190 && c.1 > 80 && c.1 < 175 }

    /// Battle = the purple elixir drop and the blue card panel are both where they belong.
    static func isBattle(_ f: Frame) -> Bool {
        var drop = 0, blue = 0
        for dx in stride(from: 270, through: 300, by: 5) { let (x, y) = f.p(CGFloat(dx), 1360); if isMagenta(f.rgb(x, y)) { drop += 1 } }
        for (rx, ry) in [(240, 1205), (860, 1300), (240, 1150), (860, 1170), (120, 1250)] {
            let (x, y) = f.p(CGFloat(rx), CGFloat(ry)); let c = f.rgb(x, y)
            if c.2 > 100 && c.2 > c.0 + 50 && c.1 > 40 { blue += 1 }
        }
        return drop >= 2 && blue >= 3
    }

    /// Walk the bar from the left: count bright magenta (full) pixels; the paler filling segment counts as a fraction.
    static func elixirBar(_ f: Frame) -> (Int?, Double?) {
        // The digit sits on the left of the bar, so scan the whole row and take the right-most full / filling pixel.
        let seg = (Layout.barX1 - Layout.barX0) / 10
        var fullEnd = Layout.barX0, partEnd = Layout.barX0
        var x = Layout.barX0
        while x < Layout.barX1 {
            var full = 0, part = 0
            for dy in [-6, 0, 6] as [CGFloat] {
                let (px, py) = f.p(x, Layout.barY + dy); let c = f.rgb(px, py)
                if isMagenta(c) { full += 1 } else if c.2 > 130 && c.0 > 45 && c.2 > c.1 + 40 && c.0 < 170 { part += 1 }
            }
            if full >= 2 { fullEnd = x + 2 }
            if part >= 2 && x <= fullEnd + seg + 4 { partEnd = x + 2 }
            x += 2
        }
        partEnd = max(partEnd, fullEnd)
        let whole = Int(((fullEnd - Layout.barX0) / seg).rounded())
        let frac = Double((partEnd - Layout.barX0) / seg)
        return (min(whole, 10), (min(frac, 10) * 10).rounded() / 10)
    }

    /// Troop level badges: red = enemy, blue = mine. Grid flood fill on a 4 px lattice.
    static func blobs(_ f: Frame) -> ([Blob], [Blob]) {
        let step: CGFloat = 4
        let a = Layout.blobArena
        let cols = Int(a.width / step), rows = Int(a.height / step)
        var red = [Bool](repeating: false, count: cols * rows), blu = red
        let banner = enemyBanner(f)
        for j in 0..<rows { for i in 0..<cols {
            let rx = a.minX + CGFloat(i) * step, ry = a.minY + CGFloat(j) * step, pt = CGPoint(x: rx, y: ry)
            if Layout.blobMaskRed.contains(where: { $0.contains(pt) }) { continue }
            // my princess bodies: red is read there (enemies on my tower or its ruins), blue is not (my tower's paint)
            let myBody = Layout.myPrincessBody.contains(where: { $0.contains(pt) })
            let (x, y) = f.p(rx, ry); let c = f.rgb(x, y)
            if isEnemyRed(c), !Layout.redMask.contains(where: { $0.contains(pt) }), !(banner && Layout.enemyBanner.contains(pt)) { red[j * cols + i] = true }
            if isMyBlue(c), !myBody { blu[j * cols + i] = true }
        }}
        // While a card is dragged, the placement zone's red border runs along the arena's top (y ~208), its sides
        // (x ~162 / ~798), the river edges (y ~620 / ~652) and around a fallen tower's lane, broken by masks and
        // troops into bar-sized pieces (16-20-25 t83.6; 13-40-31 t150.9: 6 fake enemies on y 204-212 alone).
        // A row of 4+ separate red pieces over 400+ px (25+ cells), or 12+ cells in 4+ pieces on a river edge, is
        // that line; so is a column with 15+ red cells over 160+ px. Cleared with their neighbours. Two real bars
        // on one row (one per lane) are 2 pieces and stay.
        func pieces(_ idx: [Int]) -> Int { zip(idx, idx.dropFirst()).filter { $1 - $0 > 2 }.count + (idx.isEmpty ? 0 : 1) }
        var lineRows: [Int] = [], lineCols: [Int] = []
        for j in 0..<rows {
            let xs = (0..<cols).filter { red[j * cols + $0] }
            guard let x0 = xs.first, let x1 = xs.last else { continue }
            let river = Layout.riverEdges.contains(a.minY + CGFloat(j) * step)
            if pieces(xs) >= 4 && ((xs.count >= 25 && x1 - x0 >= 100) || (river && xs.count >= 12)) { lineRows.append(j) }
        }
        for i in 0..<cols {
            let ys = (0..<rows).filter { red[$0 * cols + i] }
            if let y0 = ys.first, let y1 = ys.last, ys.count >= 15, y1 - y0 >= 40 { lineCols.append(i) }
        }
        for j in lineRows { for jj in max(0, j - 2)...min(rows - 1, j + 2) { for i in 0..<cols { red[jj * cols + i] = false } } }
        for i in lineCols { for ii in max(0, i - 1)...min(cols - 1, i + 1) { for j in 0..<rows { red[j * cols + ii] = false } } }
        func comps(_ m: [Bool]) -> [Blob] {
            var seen = m.map { _ in false }, out: [Blob] = []
            for k in 0..<m.count where m[k] && !seen[k] {
                var stack = [k], cells: [Int] = []; seen[k] = true
                var i0 = Int.max, i1 = 0, j0 = Int.max, j1 = 0
                while let q = stack.popLast() {
                    cells.append(q)
                    let qi = q % cols, qj = q / cols
                    i0 = min(i0, qi); i1 = max(i1, qi); j0 = min(j0, qj); j1 = max(j1, qj)
                    for (di, dj) in [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (-1, -1), (2, 0), (-2, 0)] {
                        let ni = qi + di, nj = qj + dj
                        guard ni >= 0, nj >= 0, ni < cols, nj < rows else { continue }
                        let nk = nj * cols + ni
                        if m[nk] && !seen[nk] { seen[nk] = true; stack.append(nk) }
                    }
                }
                let n = cells.count, bw = i1 - i0 + 1, bh = j1 - j0 + 1
                // Past the badge (the left 6 columns) a health bar is at most 3 cells tall; red screen text
                // ("Not enough Elixir!", "No card selected") is letters 5-8 cells tall all along.
                func thinTail(_ cs: [Int], _ i0: Int) -> Bool {
                    let tail = cs.filter { $0 % cols > i0 + 5 }.map { $0 / cols }
                    guard let lo = tail.min(), let hi = tail.max() else { return true }
                    return hi - lo <= 2
                }
                func centre(_ cs: [Int]) -> (Int, Int) {
                    let sx = cs.reduce(0) { $0 + $1 % cols }, sy = cs.reduce(0) { $0 + $1 / cols }
                    return (Int(a.minX + CGFloat(sx) / CGFloat(cs.count) * step), Int(a.minY + CGFloat(sy) / CGFloat(cs.count) * step))
                }
                // A level badge is a small square: a troop. (One cell wide is a thin upright line: a bridge edge under
                // the red placement tint, 16-20-25 t83.6.)
                if n >= 3 && bh >= 3 && bw >= 2 && Double(bh) / Double(bw) >= 0.5 {
                    let (cx, cy) = centre(cells); out.append(Blob(x: cx, y: cy, size: n))
                } else if bw >= 4 && bw <= 32 && bh <= 8, thinTail(cells, i0) {
                    // A health bar (2-3 cells tall, 16-128 px long), alone or with its badge on its left end, is a troop too
                    // (Dec 19 review: at 10k a level-15/16 badge is dark crimson or dark blue with gold digits, and often only
                    // the bar shows). Placed where the badge sits, at the bar's left end. Size capped under 20: a bar's cell
                    // count says nothing about the unit, and 20+ means red screen text to the BRAIN.
                    let (cx, cy) = centre(cells.filter { $0 % cols <= i0 + 5 })
                    out.append(Blob(x: cx, y: cy, size: min(n, 19)))
                }
            }
            return out
        }
        // The opponent's emote (a white speech bubble with a pink-cheeked King, by their name) reads as red badges
        // at the top of the field: a red blob above y 260 with a quarter of the 100 px around it near-white is dropped.
        let reds = comps(red).filter { b in
            guard b.y < 260 else { return true }
            var n = 0, w = 0
            for yy in stride(from: CGFloat(b.y - 50), through: CGFloat(b.y + 50), by: 6) { for xx in stride(from: CGFloat(b.x - 50), through: CGFloat(b.x + 50), by: 6) {
                guard xx >= 0, yy >= 0, xx < Layout.refW, yy < Layout.refH else { continue }
                let (px, py) = f.p(xx, yy); let c = f.rgb(px, py); n += 1
                if min(c.0, c.1, c.2) > 225 { w += 1 }
            }}
            return w * 4 < n
        }
        return (reds, comps(blu))
    }

    /// An enemy troop's badge or health bar. Bright red/pink (low trophies) or the dark crimson of a level-15/16 badge
    /// (r 95-167, g 1-30, b 20-78, Dec 19 account-c frames).
    static func isEnemyRed(_ c: (Int, Int, Int)) -> Bool {
        (c.0 > 170 && c.1 < 75 && c.2 > 55 && c.2 < 140) || (c.0 > 85 && c.1 < 50 && c.0 > c.2 + 45 && c.0 > 3 * c.1 && c.2 < 110)
    }
    /// My troop's badge or health bar: blue; the bar's light blue reaches g ~210 (~(112, 208, 253)).
    static func isMyBlue(_ c: (Int, Int, Int)) -> Bool { c.2 > 180 && c.2 > c.0 + 80 && c.0 > 40 && c.0 < 135 && c.1 > 110 && c.1 < 215 }

    /// The red "ENEMY" crown banner (after one of my towers falls) is up: its pink word shows over the field.
    static func enemyBanner(_ f: Frame) -> Bool {
        let r = Layout.enemyBannerWord; var n = 0, t = 0
        for y in stride(from: r.minY, through: r.maxY, by: 3) { for x in stride(from: r.minX, through: r.maxX, by: 3) {
            let (px, py) = f.p(x, y); let c = f.rgb(px, py); t += 1
            if c.0 > 215 && c.1 > 75 && c.1 < 130 && c.2 > 105 && c.2 < 170 { n += 1 }
        }}
        return n * 5 >= t   // the word fills ~25% of its box; nothing else on the field is this pink
    }

    /// The emote panel is open: white quick-chat buttons cover the cards (16-25-16 t78.9).
    static func emotePanel(_ f: Frame) -> Bool {
        Layout.emoteRows.allSatisfy { y0 in
            var n = 0, t = 0
            for y in stride(from: y0, through: y0 + 16, by: 4) { for cx in Layout.emoteButtonsX { for x in stride(from: cx - 60, through: cx + 60, by: 6) {
                let (px, py) = f.p(x, y); let c = f.rgb(px, py); t += 1
                if min(c.0, c.1, c.2) > 215 { n += 1 }
            }}}
            return n * 10 >= t * 4
        }
    }

    // MARK: OCR

    /// Highest HP a tower shows (Dec 19 review, 10k trophies): princess towers up to ~5500, Kings up to ~8000
    /// (6999, 7032, 6850, 6304 seen on level-15/16 Kings).
    static let princessMax = 5600, kingMax = 8000

    static func hp(_ s: String, max: Int = princessMax) -> Int? {
        let fixed = s.replacingOccurrences(of: "O", with: "0").replacingOccurrences(of: "o", with: "0")
            .replacingOccurrences(of: "l", with: "1").replacingOccurrences(of: "I", with: "1").replacingOccurrences(of: "S", with: "5")
        // A tower number reads with at most one stray mark ("-1512", "$352", "H1337"). Two or more letters or symbols
        // is other text: an iPhone notification over the King box read "/O UG.7U +915".
        guard fixed.filter({ !$0.isNumber && !$0.isWhitespace }).count < 2 else { return nil }
        // The trailing 2-4 digits of each run: the level badge's "1" glued in front read "13918" for 3918; a 5+ digit
        // run keeps its last 4. Of several numbers the longest wins (a "15" badge read beside "4424").
        var runs: [Int] = [], from = fixed.startIndex
        while let r = fixed.range(of: #"\d{2,4}(?!\d)"#, options: .regularExpression, range: from..<fixed.endIndex) {
            if let v = Int(fixed[r]) { runs.append(v) }; from = r.upperBound
        }
        guard let v = runs.max(by: { String($0).count < String($1).count }) else { return nil }   // ties: the first
        // 20+: a level badge's "14" / "15" / "16" (account-c's level-15 towers) is not HP. A tower under 20 HP is a sliver
        // that dies the next hit; missing it there is harmless (live smoothing keeps the last good number).
        return (20...max).contains(v) ? v : nil
    }

    /// iPhone broadcast extension knobs (50 MB memory cap; Dec 19 2026 the parallel .accurate reads took a test iPhone
    /// app to 121 MB): `ocrSerial` reads the boxes one after another, `ocrFast` uses Vision's small fast model.
    /// Both off on the Mac.
    static var ocrSerial = false
    static var ocrFast = false

    /// OCR several small boxes in one Vision pass each, run in parallel.
    static func ocrMany(_ f: Frame, _ boxes: [CGRect]) -> [String] {
        var out = [String](repeating: "", count: boxes.count)
        let lock = NSLock()
        let one: (Int) -> Void = { i in
            guard let c = f.crop(boxes[i]) else { return }
            let up = upscale(c, 2) ?? c
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = ocrFast ? .fast : .accurate
            req.usesLanguageCorrection = false
            req.minimumTextHeight = 0.25
            try? VNImageRequestHandler(cgImage: up).perform([req])
            let txt = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            lock.lock(); out[i] = txt; lock.unlock()
        }
        if ocrSerial { for i in boxes.indices { autoreleasepool { one(i) } } }
        else { DispatchQueue.concurrentPerform(iterations: boxes.count, execute: one) }
        return out
    }

    /// ocrMany for boxes already cut and upscaled (asyncOCR): one at a time, like ocrSerial
    static func ocrImages(_ imgs: [CGImage?]) -> [String] {
        imgs.map { img in autoreleasepool {
            guard let img else { return "" }
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = ocrFast ? .fast : .accurate
            req.usesLanguageCorrection = false
            req.minimumTextHeight = 0.25
            try? VNImageRequestHandler(cgImage: img).perform([req])
            return (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        } }
    }

    static func upscale(_ img: CGImage, _ k: Int) -> CGImage? {
        let w = img.width * k, h = img.height * k
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }
}

/// Card templates cut from real frames: templates/<card name>/<anything>.png.
/// Matching = nearest neighbour on a small z-scored RGB thumbnail (z-score copes with the greyed-out "can't afford" look).
final class CardTemplates {
    static let tw = 20, th = 22
    static let debug = ProcessInfo.processInfo.environment["CR_EYE_MATCH_DEBUG"] != nil
    var items: [(name: String, v: [Float])] = []

    convenience init(dir: String) { self.init(dirs: [dir]) }
    /// Several folders of <Card Name>/*.png. A card already named in an earlier folder keeps that name
    /// ("Mini PEKKA" from the cut templates, not "Mini P.E.K.K.A" from the pictures).
    init(dirs: [String]) {
        let fm = FileManager.default
        var display: [String: String] = [:]
        for dir in dirs {
            for name in ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted() where !name.hasPrefix(".") {
                let shown = display[CardDB.norm(name)] ?? name; display[CardDB.norm(name)] = shown
                let sub = dir + "/" + name
                for file in (try? fm.contentsOfDirectory(atPath: sub)) ?? [] where file.hasSuffix(".png") {
                    if let fr = Frame.load(sub + "/" + file) {
                        items.append((shown, CardTemplates.vec(fr.image)))
                        if dir.hasSuffix("/art-hand") || dir.hasSuffix("/art-next") { artItems.insert(items.count - 1) }
                    }
                }
            }
        }
    }

    static func vec(_ img: CGImage) -> [Float] {
        var buf = [UInt8](repeating: 0, count: tw * th * 4)
        buf.withUnsafeMutableBytes { b in
            let ctx = CGContext(data: b.baseAddress, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: tw * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.interpolationQuality = .medium
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: tw, height: th))
        }
        var v: [Float] = []
        for i in 0..<(tw * th) { v += [Float(buf[i * 4]), Float(buf[i * 4 + 1]), Float(buf[i * 4 + 2])] }
        let mean = v.reduce(0, +) / Float(v.count)
        let sd = max(sqrt(v.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(v.count)), 1)
        return v.map { ($0 - mean) / sd }
    }

    /// Greyed look ("not enough elixir"): almost no colour inside the card (|r-g| + |g-b| of the z-scored thumbnail,
    /// border left out: the blue panel round it stays blue). Greyed cards measure 0.00-0.06, coloured ones 0.5 and up.
    static func isGrey(_ v: [Float]) -> Bool {
        var s: Float = 0, n: Float = 0
        for y in 4..<(th - 4) { for x in 3..<(tw - 3) { let i = (y * tw + x) * 3; s += abs(v[i] - v[i + 1]) + abs(v[i + 1] - v[i + 2]); n += 1 } }
        return s / n < 0.2
    }
    private var greyItem: [Bool] = [], colourCut: Set<String> = [], artItems: Set<Int> = []

    /// Added to the distance of a moved box (any shift after the first): the card where it belongs wins a near tie.
    var poseCost: Float = 0.03

    /// Only these cards can be in the hand (the 8 of the deck, data/deck.json, plus "empty"); nil = any card.
    var allowed: Set<String>? = nil
    /// Vertical offsets (reference px) the box is read at; the best fit wins. See Eye.init.
    var shifts: [CGFloat] = [0]
    /// Returns (name, confidence 0-1). Unknown art gives "?".
    func match(_ f: Frame, _ r: CGRect) -> (String, Double) {
        let n = nearest(f, r)
        return n.d > 0.9 ? ("?", n.conf) : (n.name, n.conf)
    }
    /// The closest card whatever its distance (mean squared, z-scored), its confidence 0-1, and the runner-up.
    /// No templates: ("?", inf, 0, nil).
    func nearest(_ f: Frame, _ r: CGRect) -> (name: String, d: Float, conf: Double, alt: (name: String, d: Float)?) {
        guard !items.isEmpty else { return ("?", .infinity, 0, nil) }
        let vs = shifts.compactMap { dy in f.crop(r.offsetBy(dx: 0, dy: dy)).map(CardTemplates.vec) }
        guard !vs.isEmpty else { return ("?", .infinity, 0, nil) }
        if greyItem.count < items.count {
            while greyItem.count < items.count { greyItem.append(CardTemplates.isGrey(items[greyItem.count].v)) }
            colourCut = Set(items.indices.filter { !greyItem[$0] && !artItems.contains($0) }.map { items[$0].name })
        }
        let greyCrop = vs.map(CardTemplates.isGrey)
        var best: [String: Float] = [:], bestPose: [String: Int] = [:]
        for (j, it) in items.enumerated() where allowed == nil || allowed!.contains(CardDB.norm(it.name)) {
            for (vi, v) in vs.enumerated() {
                // A card in colour is not a greyed one: a card's grey templates answer only grey crops once it has a
                // colour template cut from a real frame (a coloured Guards read as a greyed Archers template, Dec 19
                // phone 21-17-36). Royal Hogs and Mega Knight have only grey cuts so far and keep using them.
                if greyItem[j] && !greyCrop[vi] && colourCut.contains(it.name) { continue }
                var d: Float = 0
                for k in 0..<v.count { let e = v[k] - it.v[k]; d += e * e }
                d /= Float(v.count)
                if vi > 0 { d += poseCost }
                if d < best[it.name] ?? .infinity { best[it.name] = d; if CardTemplates.debug { bestPose[it.name] = vi } }
            }
        }
        guard !best.isEmpty else { return ("?", .infinity, 0, nil) }
        let sorted = best.sorted { $0.value < $1.value }
        let d0 = sorted[0].value, d1 = sorted.count > 1 ? sorted[1].value : 2
        if CardTemplates.debug { FileHandle.standardError.write(("pose \(bestPose[sorted[0].key] ?? -1)  " + sorted.prefix(3).map { "\($0.key) \(String(format: "%.2f", $0.value))" }.joined(separator: ", ") + "\n").data(using: .utf8)!) }
        let conf = Double(max(0, min(1, 1 - d0 / max(d1, 0.001))))
        return (sorted[0].key, d0, conf, sorted.count > 1 ? (sorted[1].key, sorted[1].value) : nil)
    }
}
