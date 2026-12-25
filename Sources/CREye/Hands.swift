import AppKit
import CoreGraphics
import Foundation

/// HANDS: plays a card by dragging it from the hand into the arena, as one finger path.
/// Events go straight to the iPhone Mirroring app (postToPid), so the Mac's cursor and keyboard stay free.
///
/// Guards (it can do nothing else):
/// - only a DRAG that starts on one of the 4 hand cards and ends inside the arena; never a plain tap,
///   so it can never press a button, open the shop or spend anything
/// - only during a battle (EYE sees the elixir bar + card panel), only cards the EYE recognised
/// - stops for a battle whose opponent shows over `maxOpponentTrophies` (that would mean the real account
///   is signed in, not the ~300-trophy guest account-a)
/// - at most one play per `minGap` seconds; after each play it checks the card left the hand
final class Hands {
    struct Win { let pid: pid_t; let id: Int64; let rect: CGRect }
    static let cardCentre: [CGPoint] = Layout.cards.map { CGPoint(x: $0.midX, y: $0.midY) }

    var minGap = 0.9
    var dry = false
    private(set) var lastPlay = -10.0
    private var pendingCheck: (slot: Int, card: String, t: Double)? = nil
    private let src = CGEventSource(stateID: .hidSystemState)

    static func window() -> Win? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in list where (w[kCGWindowOwnerName as String] as? String) == "iPhone Mirroring" && (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let b = w[kCGWindowBounds as String] as? [String: Double], let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let id = w[kCGWindowNumber as String] as? Int else { continue }
            let r = CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!)
            if r.width > 200 && r.height > 300 { return Win(pid: pid, id: Int64(id), rect: r) }
        }
        return nil
    }

    /// Reference pixel (964 x 1448 capture) -> screen point.
    static func screen(_ x: CGFloat, _ y: CGFloat, _ r: CGRect) -> CGPoint {
        CGPoint(x: r.minX + x / Layout.refW * r.width, y: r.minY + y / Layout.refH * r.height)
    }

    /// Where a card may be dropped: inside the arena (spells anywhere in it; troops are checked by the game).
    static var dropArea: CGRect { Layout.arena.insetBy(dx: 10, dy: 10) }
    static func allowed(_ x: Int, _ y: Int) -> Bool {
        dropArea.contains(CGPoint(x: x, y: y))
    }
    /// The nearest point inside the drop area. Dec 19 2026 (match 16-25-16, 112-115 s): the BRAIN's safe spot sat on
    /// y = 1050, the area's edge (CGRect.contains leaves maxY out), so HANDS refused "Dart Goblin (676,1050)" for 17
    /// frames in a row and the tower fell. A spot just outside is pulled in instead of refused.
    static func clamp(_ x: Int, _ y: Int) -> (x: Int, y: Int) {
        let r = dropArea
        return (min(max(x, Int(r.minX.rounded(.up))), Int(r.maxX.rounded(.up)) - 1),
                min(max(y, Int(r.minY.rounded(.up))), Int(r.maxY.rounded(.up)) - 1))
    }

    enum Result { case played(String), skipped(String) }

    /// Try to carry out a suggestion. Returns what happened, for the log.
    /// Plays of the last 2.5 s (counted from when each drag returned): the reading the bar showed then, and the cost.
    private var spends: [(t: Double, read: Int, cost: Int)] = []
    /// Where the last played card really went (the suggestion's spot, pulled inside the drop area when it was outside).
    private(set) var lastSpot: (x: Int, y: Int)? = nil
    /// Frame time until which an emote's taps may still be running (off the frame loop): no drag meanwhile.
    private var emoteBusyUntil = -1.0
    func act(_ g: Suggestion, _ s: GameState, t: Double) -> Result {
        guard g.action == "play", let card = g.card, let gx = g.x, let gy = g.y else { return .skipped("wait") }
        guard s.battle else { return .skipped("no battle") }
        // defence waits less (loss review Dec 19 2026: "too soon" refused a defend play 3+ times in the 10 s before 23 tower
        // moments, 11 of them falls); the elixir bookkeeping of recent plays (spends) still stops a double spend
        let gap = g.rule.hasPrefix("defend") || g.rule.hasPrefix("react") ? min(minGap, 0.5) : minGap
        guard t - lastPlay >= gap else { return .skipped("too soon") }
        guard t >= emoteBusyUntil else { return .skipped("an emote is being sent") }
        guard let slot = s.hand.firstIndex(of: card), card != "empty", card != "?" else { return .skipped("card not in hand") }
        guard var e = s.elixir else { return .skipped("not enough elixir (bar not read)") }
        // Dec 19 2026 (match 14-59-44, "Not enough Elixir!" twice): on the iPad the elixir bar drops 1-3 s after a play,
        // so right after Archers the bar still read 3 and the Knight was dragged with 0. Every play of the last 2.5 s whose
        // drop the bar doesn't show yet (it still reads at least what it read then) has its cost taken off the reading.
        spends.removeAll { t - $0.t >= 2.5 }
        let owed = spends.filter { e >= $0.read }.map(\.cost).reduce(0, +)
        e -= owed
        guard e >= Brain.cost(card) else { return .skipped("not enough elixir (\(e) after the last \(spends.count == 1 ? "play" : "\(spends.count) plays"))") }
        let (x, y) = Hands.clamp(gx, gy)
        let moved = (x, y) != (gx, gy) ? " (pulled in from (\(gx),\(gy)))" : ""
        guard Hands.allowed(x, y) else { return .skipped("spot outside the arena") }
        if dry { lastPlay = t; lastSpot = (x, y); spends.append((t, s.elixir ?? 0, Brain.cost(card))); return .played("DRY \(card) slot \(slot) -> (\(x),\(y))\(moved)") }
        let t0 = Date()
        if let ph = PhoneLink.shared {
            guard ph.drag(from: Hands.cardCentre[slot], to: CGPoint(x: x, y: y)) else { return .skipped("phone refused the touch (Control off?)") }
        } else {
            guard let w = Hands.window() else { return .skipped("no Mirroring window") }
            drag(from: Hands.cardCentre[slot], to: CGPoint(x: x, y: y), w)
        }
        // the drag can take ~1 s on the device: the gap, the lag window and the check start when it returned
        let done = t + Date().timeIntervalSince(t0)
        lastPlay = done; lastSpot = (x, y)
        spends.append((done, s.elixir ?? 0, Brain.cost(card)))
        pendingCheck = (slot, card, done)
        let how = PhoneLink.shared.map { String(format: " [%@ drag %.2fs]", PhoneLink.fastDrag ? "fast" : "slow", $0.lastDragSeconds) } ?? ""
        return .played("\(card) slot \(slot) -> (\(x),\(y))\(moved)\(how)")
    }

    /// After a play: the card should have left its slot within ~1.5 s. Returns a note when it did not.
    func verify(_ s: GameState, t: Double) -> String? {
        guard let p = pendingCheck, t - p.t > 0.4 else { return nil }
        if s.hand.count == 4 && s.hand[p.slot] != p.card { pendingCheck = nil; return nil }
        if t - p.t > 1.5 { pendingCheck = nil; lastPlay = t - minGap
            if PhoneLink.shared != nil && PhoneLink.fastDrag { PhoneLink.fastDrag = false; PhoneLink.fastDragMissed = true
                return "drag of \(p.card) did not register (fast drag: back to the slow drag for the rest of this run)" }
            return "drag of \(p.card) did not register" }
        return nil
    }

    // MARK: emotes
    /// Where the speech bubble and each emote sit (reference px), measured on the live panel and kept in data/emotes.json:
    /// {"bubble":[182,1200],"slots":{"hello":[x,y],"happy":[x,y]}}. No file = no emotes.
    struct EmoteMap: Decodable { let bubble: [Double]; let slots: [String: [Double]] }
    private(set) var emotes = 0
    private var lastEmote = -100.0
    func newBattle() { emotes = 0; lastEmote = -100; pendingCheck = nil; spends = []; lastSpot = nil; emoteBusyUntil = -1 }
    /// One emote: at most 4 a match, 15 s apart, never within 1.5 s of a card play. Only emotes the account already has.
    /// The two taps (bubble, wait ~0.45 s for the panel to slide up, the emote) run off the frame loop, so the loop keeps
    /// reading; no card is dragged until they are done (`emoteBusyUntil`).
    func emote(_ name: String, t: Double) -> Bool {
        guard !dry, emotes < 4, t - lastEmote >= 15, t - lastPlay >= 1.5, t >= emoteBusyUntil,
              let d = try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/emotes.json")),
              let m = try? JSONDecoder().decode(EmoteMap.self, from: d), let p = m.slots[name], m.bubble.count == 2, p.count == 2
        else { return false }
        if PhoneLink.shared == nil && Hands.window() == nil { return false }
        emotes += 1; lastEmote = t; emoteBusyUntil = t + 1.6     // two taps of up to ~0.5 s each + the slide
        DispatchQueue.global(qos: .userInitiated).async {
            guard Hands.tap(CGFloat(m.bubble[0]), CGFloat(m.bubble[1])) else { return }
            usleep(450_000)                   // the panel slides up
            _ = Hands.tap(CGFloat(p[0]), CGFloat(p[1]))
        }
        return true
    }

    /// A mouse event for the Mirroring window, stamped with its window number so the app takes it
    /// while it is in the background (a bare postToPid was ignored).
    static func send(_ t: CGEventType, _ p: CGPoint, _ w: Win, _ src: CGEventSource?) {
        guard let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: screen(p.x, p.y, w.rect), mouseButton: .left) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: 1)
        e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: w.id)
        e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: w.id)
        // iPhone Mirroring ignores events posted to it in the background (tested Dec 19), so the real pointer is used:
        // each tap/drag takes ~0.25 s, then the pointer and the app in front are put back.
        e.post(tap: .cghidEventTap)
    }

    /// Run a pointer gesture, then put the pointer back and give focus back to the app that was in front.
    /// iPhone Mirroring only takes a click while it is the front app (tested Dec 19: a tap with Claude in front did
    /// nothing, the same tap with Mirroring in front worked), so it is brought forward first and the app that was in
    /// front gets focus back after.
    static func borrowPointer(_ w: Win, _ body: () -> Void) {
        let home = CGEvent(source: nil)?.location ?? .zero
        let front = frontPid()
        if front != w.pid {
            NSRunningApplication(processIdentifier: w.pid)?.activate()
            for _ in 0..<25 where frontPid() != w.pid { usleep(10_000) }
            usleep(60_000)
        }
        body()
        usleep(30_000)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: home, mouseButton: .left)?.post(tap: .cghidEventTap)
        if let front, front != w.pid { NSRunningApplication(processIdentifier: front)?.activate() }
    }

    /// The app in front: owner of the top normal window (works without a run loop, unlike NSWorkspace's cached value).
    static func frontPid() -> pid_t? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        return list.first { ($0[kCGWindowLayer as String] as? Int) == 0 && (($0[kCGWindowBounds as String] as? [String: Double])?["Width"] ?? 0) > 100 }?[kCGWindowOwnerPID as String] as? pid_t
    }

    /// A menu swipe (scrolling a list): press, move in steps, release. Never used in a battle.
    static func swipe(_ a: CGPoint, _ b: CGPoint, ms: Int = 450) -> Bool {
        guard let w = window() else { return false }
        let src = CGEventSource(stateID: .hidSystemState)
        borrowPointer(w) {
            send(.mouseMoved, a, w, src); usleep(30_000); send(.leftMouseDown, a, w, src); usleep(40_000)
            let n = 18
            for i in 1...n { let k = Double(i) / Double(n)
                send(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k), w, src); usleep(useconds_t(ms * 1000 / n)) }
            usleep(150_000); send(.leftMouseUp, b, w, src)
        }
        return true
    }

    /// A single tap, for a person or a chat navigating menus with `cr-eye tap` (refuses during a battle).
    /// `play` never calls this: HANDS in a battle only drags cards.
    static func tap(_ x: CGFloat, _ y: CGFloat) -> Bool {
        if let ph = PhoneLink.shared { return ph.tap(x, y) }
        guard let w = window() else { return false }
        let src = CGEventSource(stateID: .hidSystemState)
        borrowPointer(w) {
            send(.mouseMoved, CGPoint(x: x, y: y), w, src); usleep(50_000)
            send(.leftMouseDown, CGPoint(x: x, y: y), w, src); usleep(60_000)
            send(.leftMouseUp, CGPoint(x: x, y: y), w, src)
        }
        return true
    }

    /// One finger path: press on the card, lift it, glide to the spot, hold still, release (~200 ms).
    /// Multi-point path drags register every time; a plain 2-point drag sometimes showed "No card selected".
    private func drag(from a: CGPoint, to b: CGPoint, _ w: Win) {
        func ev(_ t: CGEventType, _ p: CGPoint) { Hands.send(t, p, w, src) }
        Hands.borrowPointer(w) {
        ev(.mouseMoved, a); usleep(25_000)
        ev(.leftMouseDown, a); usleep(45_000)
        let lift = CGPoint(x: a.x, y: a.y - 60)
        ev(.leftMouseDragged, lift); usleep(16_000)
        let n = 10
        for i in 1...n {
            let k = Double(i) / Double(n), f = (1 - cos(Double.pi * k)) / 2
            ev(.leftMouseDragged, CGPoint(x: lift.x + (b.x - lift.x) * f, y: lift.y + (b.y - lift.y) * f)); usleep(12_000)
        }
        ev(.leftMouseDragged, b); usleep(40_000)
        ev(.leftMouseUp, b)
        }
    }
}
