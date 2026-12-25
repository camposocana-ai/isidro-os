#if os(macOS)
import AppKit
#endif
import Foundation

/// The menu screens between battles, read with OCR on a few fixed boxes (reference px of the 964 x 1448 frame).
/// `play --matches N` only taps Battle on the home screen when the name there is the guest account-a.
enum Menu: Equatable {
    case home(name: String)    // Battle button on screen
    case result                // after a battle: Play Again + OK
    case trophyRoad            // reward road with one OK at the bottom
    case mirrorPaused          // iPhone Mirroring's own "iPhone in Use ... Lock your iPhone to connect" + Connect button
    case other
}

enum Menus {
    static let name = CGRect(x: 120, y: 330, width: 230, height: 46)
    static let battleText = CGRect(x: 370, y: 1050, width: 250, height: 90)
    static let resultOK = CGRect(x: 500, y: 1235, width: 195, height: 80)
    static let playAgain = CGRect(x: 268, y: 1235, width: 197, height: 85)
    static let roadOK = CGRect(x: 395, y: 1305, width: 175, height: 80)
    static let battleTap = CGPoint(x: 480, y: 1098), resultTap = CGPoint(x: 597, y: 1275), roadTap = CGPoint(x: 482, y: 1343)
    static let pausedText = CGRect(x: 140, y: 700, width: 690, height: 180), connectText = CGRect(x: 380, y: 920, width: 210, height: 80)
    static let connectTap = CGPoint(x: 482, y: 958)

    static func read(_ f: Frame) -> Menu {
        let r = Eye.ocrMany(f, [name, battleText, resultOK, playAgain, roadOK, pausedText, connectText]).map { $0.lowercased().filter { !$0.isWhitespace } }
        if r[6].contains("connect") && (r[5].contains("iphoneinuse") || r[5].contains("lockyouriphone")) { return .mirrorPaused }
        if r[3].contains("play") && (r[2] == "ok" || r[2].contains("ok")) { return .result }
        if r[1].contains("battle") { return .home(name: r[0]) }
        if r[4] == "ok" { return .trophyRoad }
        return .other
    }

    /// Guest-only guard for every menu tap (Dec 19: the phone switched to the real account between two looks and a
    /// Cards-tab tap landed on it). Returns why the screen is NOT the guest's, or nil: a home screen whose name is not
    /// account-a, any card at level 9+ (the guest's are level 1-5), or a 4+ digit trophy count beside the name.
    static func notGuest(_ f: Frame) -> String? {
        let acc = Account.current
        if case .home(let n) = read(f), acc.match(n) == nil { return "the home screen shows \"\(n)\", not an allowed account" }
        // with only the guest allowed, a high-level card or a 4+ digit trophy bar means another account
        guard acc.noTrophyLimit.isEmpty else { return nil }
        for (t, _) in Collection.ocrAll(f) {
            if let l = Collection.level(t), l >= 9, l <= 16 { return "a level \(l) card is on screen (the guest's cards are level 1-5)" }
        }
        let top = Eye.ocrMany(f, [CGRect(x: 120, y: 320, width: 420, height: 60)])[0].lowercased()
        if !top.isEmpty, !top.contains("elixir"), top.range(of: #"\d{4,}"#, options: .regularExpression) != nil {
            return "the profile bar shows \"\(top)\" (4+ digit trophies)" }
        return nil
    }

    #if os(macOS)
    /// Open iPhone Mirroring if its window is not there (Clash Royale must already be the app open on the phone).
    static func ensureMirroring() -> Bool {
        if Hands.window() != nil { return true }
        print("Opening iPhone Mirroring...")
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/iPhone Mirroring.app"), configuration: .init())
        for _ in 0..<30 { usleep(500_000); if Hands.window() != nil { usleep(2_000_000); return true } }
        return false
    }
    #endif
}
