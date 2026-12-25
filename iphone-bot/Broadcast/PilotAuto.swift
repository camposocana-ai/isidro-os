import CoreGraphics
import Foundation
import QuartzCore

// >>> auto-deck (whole file; Dec 20 2026)
/// Clash Pilot's "Auto deck & upgrades" (Isidro, Dec 20 2026: "always automatically let our bot suggest new decks, or
/// change something on a deck, allow it to upgrade cards if avaikable. etc" and "the clash pilot app. clash pilot app is
/// our app. our product."). Between matches, in Play, on the home screen, with the setting on:
///   1. gold upgrades (Chores.upgrade, the Mac's loop: gold only, stops on any buy word, a gem price or a battle),
///      every few matches, in the gold order: the deck in use first (lowest level first), then the grow-into deck;
///   2. every 10 matches (or after upgrades) the cards are read from Cards → Collection by the board (PerfectDeck.scan),
///      the deck is built here (PerfectDeck.build) and scored (AutoDeck.score); a clearly better deck is put in with the
///      game's own deck-edit taps (DeckEdit), and a deck that does clearly worse over 15 matches is switched back.
/// Everything the bot changed goes to the app ("What changed") through the stats. The menus are tapped through the
/// board in a 428-point-wide space (Chores' measured spots, data/chores-428x926.json): only a screen of that shape
/// (the iPhone 12 family) has its tab spots; another shape (the Duo unfolded, 1080 x 1536) waits for its own measure.
final class PilotChoreHands: ChoreHands {
    static let base = CGSize(width: 428, height: 926)
    let real: CGSize              // the upright frame (what PilotHands.boardPoint maps onto the board)
    let size = PilotChoreHands.base
    let orientation: UInt32, axes: String
    private let frame: (Double) -> CGImage?
    private var lastTouch = 0.0
    private let holdMs: Int

    /// nil on a screen not shaped like 428 x 926 (no tap spots there yet) or before the board axes are checked.
    init?(real: CGSize, orientation: UInt32, axes: String, holdMs: Int = 120, frame: @escaping (Double) -> CGImage?) {
        guard real.width > 0, !axes.isEmpty, abs(real.height / real.width - 926.0 / 428.0) / (926.0 / 428.0) < 0.03 else { return nil }
        self.real = real; self.orientation = orientation; self.axes = axes; self.frame = frame; self.holdMs = holdMs
    }
    /// A picture taken after the last touch had time to show (up to 3 s wait, then the newest).
    func picture() -> CGImage? { frame(lastTouch + 0.35) }
    private func board(_ x: Double, _ y: Double) -> (Int, Int) {
        PilotHands.boardPoint(CGPoint(x: x * real.width / size.width, y: y * real.height / size.height), real, orientation: orientation, axes: axes)
    }
    /// A menu tap: a longer press than a card play (Clash missed short touches on its menu buttons, Dec 19 2026). The
    /// pointer stays where it tapped (a move right after a release can turn into a drag).
    func press(_ x: Double, _ y: Double) {
        let (bx, by) = board(x, y)
        if BoardLink.v3 {
            let one = "#\(PilotHands.nextId()) TP 8 \(holdMs);AT \(bx) \(by)"
            if Board.send(one, to: BoardLink.current, wait: 1.0) == nil { _ = Board.send(one, to: BoardLink.current, wait: 1.0) }
        } else {
            _ = Board.send("TP 8 \(holdMs)", to: BoardLink.current, wait: 1.0)
            _ = Board.send("AT \(bx) \(by)", to: BoardLink.current, wait: 1.0)
        }
        lastTouch = CACurrentMediaTime()
    }
    /// A scroll: the board's drag ("AD x1 y1 x2 y2 ms"; it has no hold at the end, so a slow drag stands in for it).
    func scrollDrag(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, ms: Int, hold: Int) {
        let (ax, ay) = board(x0, y0), (bx, by) = board(x1, y1)
        _ = Board.send("AD \(ax) \(ay) \(bx) \(by) \(ms + hold)", to: BoardLink.current, wait: 2.0)
        lastTouch = CACurrentMediaTime() + Double(ms + hold) / 1000
    }
}

final class PilotAuto {
    private let q = DispatchQueue(label: "pilot.auto", qos: .utility)
    private let lock = NSLock()
    private var _running = false
    var running: Bool { lock.lock(); defer { lock.unlock() }; return _running }
    private var matchesSinceUpgrades = Int.max / 2       // upgrades on the first home screen of a broadcast
    private var lastTry = -1000.0
    private(set) var note = ""
    /// The deck the Eye learned from the hand in the last battle (the deck in use).
    var learnedDeck: [String]? = nil

    // the newest converted frame while a chore runs (the reader is paused then)
    private var frameImg: CGImage?, frameT = 0.0
    private let fLock = NSLock()
    func offer(_ img: CGImage) { fLock.lock(); frameImg = img; frameT = CACurrentMediaTime(); fLock.unlock() }
    func frame(after t: Double) -> CGImage? {
        let end = CACurrentMediaTime() + 3
        while CACurrentMediaTime() < end {
            fLock.lock(); let (i, ft) = (frameImg, frameT); fLock.unlock()
            if let i, ft >= t { return i }
            usleep(80_000)
        }
        fLock.lock(); defer { fLock.unlock() }; return frameImg     // a still screen sends few frames: the newest
    }

    init() { AutoDeck.dirOverride = Pilot.dir.appendingPathComponent("autodeck").path }

    static func key(_ a: String) -> String { a.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// What the app shows: the newest history lines in plain words.
    func recent(_ account: String, n: Int = 12) -> [String] {
        AutoDeck.history(PilotAuto.key(account), last: n).map { r in
            let at = (r["at"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }.map { d -> String in
                let f = DateFormatter(); f.dateFormat = "MMM d HH:mm"; return f.string(from: d) } ?? ""
            return at + " · " + AutoDeck.words(r) }
    }

    /// A match ended with this result ("" = not read): counted for the deck in use; a clear drop after a switch queues
    /// the switch back for the next home screen.
    func matchEnded(account: String, result: String) {
        let a = PilotAuto.key(account)
        q.async { [self] in
            matchesSinceUpgrades += 1
            var s = AutoDeck.load(a)
            switch AutoDeck.noteResult(&s, deck: learnedDeck, result: result) {
            case .revert(let to, let why)? where s.pendingKind != "switch": s.pending = to; s.pendingWhy = "switching back: " + why; s.pendingKind = "revert"
            case .keep(let why)?: AutoDeck.log(a, "kept", ["deck": s.judging ?? [], "why": why]); s.judging = nil
            default: break
            }
            AutoDeck.save(s)
        }
    }

    /// Anything to do on the home screen now? (cheap: no picture read)
    func due(account: String) -> String? {
        let a = PilotAuto.key(account), s = AutoDeck.load(a)
        if s.pending != nil { return "switch back" }
        if let p = AutoDeck.planDue(s) { return p }
        if let sp = Chores.spots(PilotChoreHands.base), matchesSinceUpgrades >= sp.everyMatches { return "upgrades" }
        return nil
    }

    /// Start one round on its own queue if one is due and none runs. `hands` is nil on a screen with no tap spots.
    func maybeStart(account: String, now: Double, hands: PilotChoreHands?, log: @escaping (String) -> Void, done: @escaping () -> Void) {
        guard now - lastTry >= 60, !running, let why = due(account: account) else { return }
        lastTry = now
        guard let hands else {
            note = "Auto deck waits: this screen has no measured Cards/Battle tab spots (only 428 x 926-shaped screens so far)"
            return }
        lock.lock(); _running = true; lock.unlock()
        q.async { [self] in
            run(hands, account: PilotAuto.key(account), why: why, log: log)
            lock.lock(); _running = false; lock.unlock()
            done()
        }
    }

    private func run(_ dev: PilotChoreHands, account a: String, why: String, log: (String) -> Void) {
        guard let sp = Chores.spots(PilotChoreHands.base) else { note = "no data/chores-428x926.json in the app"; return }
        let shot = { Chores.shot(dev) }
        guard let home = shot(), !home.battle, home.buyWord == nil, home.find("battle", minY: 650, maxY: 800) != nil, home.has("pass royale") else {
            note = "Auto deck: not on the home screen, nothing tapped"; return }
        log("auto deck: \(why)")
        var s = AutoDeck.load(a)
        if s.current == nil, let d = learnedDeck, d.count == 8 { s.current = d; AutoDeck.save(s) }
        // 1. gold upgrades
        if matchesSinceUpgrades >= sp.everyMatches || why == "upgrades" {
            matchesSinceUpgrades = 0
            let order = Chores.order(inUse: s.current ?? [], goldFirst: [], grow: s.grow ?? [], goal: Chores.goalFor(a), owned: s.owned ?? [:])
            if !order.isEmpty {
                let stopped = Chores.upgrade(dev, sp, order: order, shot: shot, log: log) { u in AutoDeck.noteUpgrade(a, u, saveTo: .phone) }
                if let stopped {
                    log("auto deck: upgrades stopped, \(stopped)"); note = "Upgrades stopped: \(stopped)"
                    if stopped.contains("battle") || stopped.contains("buy word") || stopped.contains("not") { return } }
                Chores.backHome(dev, sp, shot: shot)
            }
        }
        s = AutoDeck.load(a)
        // 2. a switch back queued after the last match
        if let p = s.pending, let cur = s.current {
            let why = s.pendingWhy ?? "switching back", kind = s.pendingKind ?? "revert"
            if DeckEdit.apply(dev, sp, to: p, from: cur, log: log) {
                if kind == "switch" { AutoDeck.applySwitch(&s, to: p) } else { AutoDeck.applyRevert(&s); s.current = p }
                AutoDeck.save(s)
                AutoDeck.log(a, kind, ["from": cur, "to": p, "why": kind == "switch" ? [why] as Any : why as Any])
                note = kind == "switch" ? "Switched to the queued deck" : "Switched back to the old deck"
            } else {
                AutoDeck.log(a, "failed", ["why": "switch back not done by taps", "to": p])
                note = "Couldn't switch back by taps: tap \"Copy to Clash\" in Clash Pilot"; pendingLink(p)
            }
            return
        }
        // 3. read the cards (every 10 matches) and plan
        guard let pw = AutoDeck.planDue(s) else { return }
        if pw != "the cards changed (upgrades)" || (s.owned?.count ?? 0) < 8 {
            if let r = PerfectDeck.scan(dev, account: a, say: { _ in }), !r.read.isEmpty {
                var o = s.owned ?? [:]
                for (k, v) in r.read { o[o.keys.first { CardDB.norm($0) == CardDB.norm(k) } ?? k] = v > 0 ? v : (o[k] ?? 1) }
                s.owned = o
                AutoDeck.log(a, "scan", ["cards": r.read.count, "pages": r.pages, "stopped": r.stopped as Any])
            } else { log("auto deck: the cards were not read") }
        }
        s.lastPlanAt = s.matches; s.collectionChanged = false; AutoDeck.save(s)
        let owned = s.owned ?? [:]
        guard owned.count >= 8 else { note = "Auto deck: only \(owned.count) cards read"; AutoDeck.log(a, "plan", ["why": "only \(owned.count) cards read"]); return }
        let plan = PerfectDeck.build(owned: owned, account: a)
        s.grow = plan.grow.filter { $0.level != nil }.map(\.name); AutoDeck.save(s)
        let cand = plan.now.map(\.name)
        let cs = AutoDeck.score(cand, owned), cur = s.current.map { AutoDeck.score($0, owned) }
        switch AutoDeck.decideSwitch(s, candidate: cand, candScore: cs, currentScore: cur, tie: AutoDeck.tiePhone) {
        case .switchTo(let deck, let reasons):
            let from = s.current ?? []
            log("auto deck: switching: " + reasons.joined(separator: "; "))
            if DeckEdit.apply(dev, sp, to: deck, from: from, log: log) {
                AutoDeck.applySwitch(&s, to: deck); AutoDeck.save(s)
                AutoDeck.log(a, "switch", ["from": from, "to": deck, "why": reasons, "score": cs, "was": cur as Any, "scorer": "AutoDeck.score (phone)",
                                           "in": deck.filter { c in !from.contains { CardDB.norm($0) == CardDB.norm(c) } },
                                           "out": from.filter { c in !deck.contains { CardDB.norm($0) == CardDB.norm(c) } }])
                note = "Switched to a better deck"
            } else {
                AutoDeck.log(a, "failed", ["why": "deck-edit taps did not finish", "to": deck, "reasons": reasons])
                note = "A better deck is ready: tap \"Copy to Clash\" in Clash Pilot"; pendingLink(deck)
            }
        case .keep(let w), .revert(_, let w):
            AutoDeck.log(a, "plan", ["why": w, "best": cand, "score": cs, "current": cur as Any, "scorer": "AutoDeck.score (phone)"])
            note = "Deck checked: " + w
        }
    }

    /// The copy link of a deck the taps couldn't put in (the app shows it as one button; the extension can't open links).
    private(set) var link = ""
    private func pendingLink(_ d: [String]) { link = PerfectDeck.links(d).1 }
}
// <<< auto-deck
