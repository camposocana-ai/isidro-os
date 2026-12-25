import CoreGraphics
import Foundation

/// The phone's HANDS: a Brain play → card slot → one "AD" drag through the Clash Finger board.
/// Same guards as the Mac's Hands.act: battle only, min gap, card in hand, elixir (with plays the bar hasn't shown
/// yet), spot pulled inside the drop area. Only drags from the hand row into the arena: no menu taps here at all.
final class PilotHands {
    static let cardCentre: [CGPoint] = Layout.cards.map { CGPoint(x: $0.midX, y: $0.midY) }
    static var dropArea: CGRect { Layout.arena.insetBy(dx: 10, dy: 10) }
    static func clamp(_ x: Int, _ y: Int) -> (x: Int, y: Int) {
        let r = dropArea
        return (min(max(x, Int(r.minX.rounded(.up))), Int(r.maxX.rounded(.up)) - 1),
                min(max(y, Int(r.minY.rounded(.up))), Int(r.maxY.rounded(.up)) - 1))
    }

    var minGap = Rules.load().minGap
    var dragMs = 125                         // the fast drag the iPad uses
    private(set) var lastPlay = -10.0
    private(set) var lastSpot: (x: Int, y: Int)? = nil
    private var spends: [(t: Double, read: Int, cost: Int)] = []
    private static var idN = Int(Date().timeIntervalSince1970) % 100_000 * 100
    static let boardQ = DispatchQueue(label: "pilot.board")
    static func nextId() -> Int { idN += 1; return idN }
    private var tapTimingSet = false     // board tap timing TP 20 60 (settle, hold ms), sent before the first play

    // Faster taps that tune themselves (Isidro, Dec 19 2026: "Do both, learn from losses and faster taps"): the pause
    // between the card tap and the spot tap starts at 100 ms (was a fixed 150) and the press at 50 ms (was 60). A play
    // whose card is still in the same slot 1-4 s later missed: pause +30 ms (max 180), press +10 ms. Four landed plays in
    // a row: pause -10 ms (min 70), press -5 ms (min 35). Kept across matches while the broadcast runs.
    private(set) var gapMs = 60, holdMs = 35, landedRow = 0, missed = 0, landed = 0   // Dec 20 #4: 80-100 ms between the two taps (was 150 fixed, then 100). Dec 20 later: 60/35 ms, settle 8 (Isidro: "Too slow to land"); a miss still backs off +30/+10
    private var pending: (card: String, slot: Int, t: Double, retry: Bool)? = nil
    // Tap check (Isidro, Dec 21 2026: "Yes, send them (Recommended)"): a play that never landed (card still in its slot
    // 1.5-4 s later and the elixir bar not down by its cost) gives its elixir and its play gap back once, so the Brain can
    // play again at once with the slower taps above; a retry that misses too is not retried. The aim itself comes from
    // tools/placement.py's per-area correction (Board.corrected), learned after each match.
    private(set) var retries = 0
    private var retryUntil = -1.0, retryNext = false
    /// Did the last play land? Called with every new read that reaches act().
    func check(_ s: GameState, t: Double) {
        guard let p = pending, t - p.t >= 1.5 else { return }
        pending = nil
        guard t - p.t <= 4, s.battle, p.slot < s.hand.count else { return }
        let spend = spends.first { $0.t == p.t }
        let elixirDown = spend.map { sp in (s.elixir ?? 99) <= sp.read - sp.cost + 1 } ?? false   // the bar says it landed
        if s.hand[p.slot] == p.card && !elixirDown {
            missed += 1; landedRow = 0; gapMs = min(gapMs + 30, 180); holdMs = min(holdMs + 10, 70)
            Pilot.log("play missed: \(p.card) still in slot \(p.slot); tap pause now \(gapMs) ms, press \(holdMs) ms")
            if !p.retry {
                spends.removeAll { $0.t == p.t }; lastPlay = -10; retryUntil = t + 2.5; retryNext = true
                Pilot.log("tap check: \(p.card) may be played again once (elixir and gap given back)")
            }
        } else {
            landed += 1; landedRow += 1
            if landedRow >= 4 { landedRow = 0; gapMs = max(gapMs - 10, 50); holdMs = max(holdMs - 5, 30) }
        }
    }
    func newBattle() { retryNext = false; retryUntil = -1; pending = nil; lastPlay = -10; lastSpot = nil; spends = []; emotes = 0; lastEmote = -100; emoteBusyUntil = -1 }

    // MARK: emotes (same rules as the Mac's Hands): at most 4 a match, 15 s apart, never within 1.5 s of a card play.
    // Bubble tap, ~0.45 s for the panel to slide up, then the emote; data/emotes.json has the spots (reference px).
    struct EmoteMap: Decodable { let bubble: [Double]; let slots: [String: [Double]] }
    /// Dec 20 2026 (Isidro: "when selecting emotes we get a message saying collect emotes"): the picture emotes
    /// (happy/angry/cry/laugh) belong to the account that was measured; a new account shows "Collect emotes" there.
    /// Every account owns the six text emotes, so the phone sends the nearest text one.
    static func textEmote(_ n: String) -> String {
        ["laugh": "wow", "happy": "thanks", "cry": "oops", "angry": "gg"][n] ?? n
    }
    private static let emoteMap: EmoteMap? = (try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/emotes.json")))
        .flatMap { try? JSONDecoder().decode(EmoteMap.self, from: $0) }
    private(set) var emotes = 0
    private var lastEmote = -100.0, emoteBusyUntil = -1.0
    func emote(_ name: String, t: Double, profile: PhoneProfile, screen: CGSize, orientation: UInt32, axes: String) -> Bool {
        guard emotes < 4, t - lastEmote >= 15, t - lastPlay >= 1.5, t >= emoteBusyUntil,
              let m = PilotHands.emoteMap, let p = m.slots[PilotHands.textEmote(name)], m.bubble.count == 2, p.count == 2 else { return false }
        let b = PilotHands.boardPoint(profile.toDevice(CGPoint(x: m.bubble[0], y: m.bubble[1])), screen, orientation: orientation, axes: axes)
        let e = PilotHands.boardPoint(profile.toDevice(CGPoint(x: p[0], y: p[1])), screen, orientation: orientation, axes: axes)
        emotes += 1; lastEmote = t; emoteBusyUntil = t + 1.6
        DispatchQueue.global(qos: .userInitiated).async {
            guard Board.send("AT \(b.0) \(b.1)", to: BoardLink.current, wait: 1.0)?.hasPrefix("OK") == true else { return }
            usleep(450_000)
            _ = Board.send("AT \(e.0) \(e.1)", to: BoardLink.current, wait: 1.0)
        }
        return true
    }

    enum Result { case played(String), skipped(String) }

    /// `send` = false: everything but the board command (mode "watch" logs what it would do).
    /// An upright-frame point → the board's 0..32767. axes "native": the board's axes follow the phone's native frame,
    /// which ReplayKit's orientation `o` says is turned (6: shown turned clockwise, 8: counter-clockwise, 3: 180°).
    static func boardPoint(_ p: CGPoint, _ size: CGSize, orientation o: UInt32, axes: String) -> (Int, Int) {
        var fx = Double(p.x / size.width), fy = Double(p.y / size.height)
        if axes == "native" {
            switch o {
            case 6: (fx, fy) = (fy, 1 - fx)
            case 8: (fx, fy) = (1 - fy, fx)
            case 3: (fx, fy) = (1 - fx, 1 - fy)
            default: break
            }
        }
        return (Int((min(max(fx, 0), 1) * 32767).rounded()), Int((min(max(fy, 0), 1) * 32767).rounded()))
    }

    func act(_ g: Suggestion, _ s: GameState, t: Double, profile: PhoneProfile, screen: CGSize, send: Bool,
             orientation: UInt32 = 1, axes: String = "upright") -> Result {
        check(s, t: t)
        guard g.action == "play", let card = g.card, let gx = g.x, let gy = g.y else { return .skipped("wait") }
        guard s.battle else { return .skipped("no battle") }
        // a defence may follow 0.5 s after the last play (loss review Dec 19: in 23 of 54 lost tower moments the Brain's
        // play was refused "too soon" in the 10 s before); attacks keep the full gap (0.9 s)
        let defence = g.rule.hasPrefix("defend") || g.rule.hasPrefix("arrows") || g.rule == "kite-centre"
        guard t - lastPlay >= (defence ? min(minGap, 0.5) : minGap) else { return .skipped("too soon") }
        guard t >= emoteBusyUntil else { return .skipped("an emote is being sent") }
        guard let slot = s.hand.firstIndex(of: card), slot < 4, card != "empty", card != "?" else { return .skipped("card not in hand") }
        // the game draws a card it won't take greyed: never tap one, whatever its name says (Duo 18:55, Dec 21 2026: a
        // greyed Executioner read as Guards was tapped 7 times, each refused for elixir, and retried)
        if let g = s.handGrey, slot < g.count, g[slot] { return .skipped("card is greyed: the game says not enough elixir") }
        guard var e = s.elixir else { return .skipped("elixir bar not read") }
        spends.removeAll { t - $0.t >= 2.5 }
        // a play counts as paid only once the bar is down by about its cost: right after a spend the bar flashes a
        // high reading for 1-2 frames (122.3 s: 6 -> 0 -> 5 -> 5 -> 1 for a 5-elixir Executioner)
        e -= spends.filter { e >= $0.read || e > $0.read - $0.cost + 1 }.map(\.cost).reduce(0, +)
        guard e >= Brain.cost(card) else { return .skipped("not enough elixir (\(e))") }
        let (x, y) = PilotHands.clamp(gx, gy)
        // the learned aim fix for this part of the arena (the Mac's Board.corrected, same data/aim-correction.json)
        let c = Board.corrected(CGPoint(x: x, y: y)); let (cx, cy) = PilotHands.clamp(Int(c.x.rounded()), Int(c.y.rounded()))
        let a = profile.toDevice(PilotHands.cardCentre[slot]), b = profile.toDevice(CGPoint(x: cx, y: cy))
        let (x1, y1) = PilotHands.boardPoint(a, screen, orientation: orientation, axes: axes)
        let (x2, y2) = PilotHands.boardPoint(b, screen, orientation: orientation, axes: axes)
        // Two taps, not a drag (Isidro, Dec 19 2026: "it can tap on where it wants the troops once a card is selected
        // it doesnt have to drag a troop"; 125 ms drags mostly missed on the iPhone): tap the card, pause, tap the spot.
        let cmd = "AT \(x1) \(y1) ; AT \(x2) \(y2)"
        if send {
            let t0 = Date()
            if BoardLink.v3 {
                // one packet: tap timing, card, 150 ms, spot, then park the pointer at the top of the arena (well inside the screen: edges are gestures) so its circle is
                // not over the cards. "#id" = run once, so a lost reply can be resent. Sent off the reader's thread:
                // the screen keeps being read while the board taps (~0.4 s). Firmware v3, Dec 19 2026.
                let park = PilotHands.boardPoint(profile.toDevice(CGPoint(x: 640, y: 70)), screen, orientation: orientation, axes: axes)   // Dec 20: off the arena (the top bar), not on their King
                _ = park   // Dec 20 2026: NO park move after the spot tap. Isidro: "Its not tapping, it's dragging.. The mouse/pointer keeps dragging
                // items to the top of the scren": when iOS had not taken the release yet, the move up to the park spot dragged the card
                // to the bridge. The pointer now stays where it dropped the troop.
                let one = "#\(PilotHands.nextId()) TP 8 \(holdMs);AT \(x1) \(y1);W \(gapMs);AT \(x2) \(y2)"
                PilotHands.boardQ.async {
                    var r = Board.send(one, to: BoardLink.current, wait: 0.8)
                    if r == nil { r = Board.send(one, to: BoardLink.current, wait: 0.8) }
                    if r?.hasPrefix("OK") != true { Pilot.log("board did not answer the play \(one)") }
                }
            } else {
                if !tapTimingSet { tapTimingSet = Board.send("TP 8 \(holdMs)", to: BoardLink.current, wait: 1.0)?.hasPrefix("OK") == true }
                guard let r1 = Board.send("AT \(x1) \(y1)", to: BoardLink.current, wait: 1.0), r1.hasPrefix("OK") else { return .skipped("board did not answer the card tap") }
                usleep(useconds_t(gapMs * 1000))
                guard let r = Board.send("AT \(x2) \(y2)", to: BoardLink.current, wait: 1.0), r.hasPrefix("OK") else { return .skipped("board did not answer the spot tap") }
            }
            let ms = Date().timeIntervalSince(t0) * 1000
            lastPlay = t; lastSpot = (x, y); spends.append((t, s.elixir ?? 0, Brain.cost(card)))
            let isRetry = retryNext && t <= retryUntil; if isRetry { retries += 1 }; retryNext = false
            pending = (card, slot, t, isRetry)
            return .played(String(format: "%@ slot %d -> (%d,%d) [%@, %.0f ms, pause %d press %d]", card, slot, x, y, cmd, ms, gapMs, holdMs))
        }
        lastPlay = t; lastSpot = (x, y); spends.append((t, s.elixir ?? 0, Brain.cost(card)))
        return .played("WATCH \(card) slot \(slot) -> (\(x),\(y)) [\(cmd)]")
    }
}
