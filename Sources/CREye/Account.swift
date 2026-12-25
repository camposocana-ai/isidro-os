import Foundation

/// Which Clash Royale accounts HANDS may play (data/account.json). Started guest-only (account-a); Isidro allowed his
/// real account account-c on Dec 19 2026 (approval quoted in the file). Names are matched lowercased, letters and digits only,
/// against the name OCR reads on the home screen. Gems and money are never spent on any account.
struct Account: Decodable {
    var allowed: [String] = ["account-a"]
    var noTrophyLimit: [String] = []
    var upgradeWithGold: [String] = []
    var autoDeck: [String] = []          // auto-deck (Dec 20 2026): accounts whose deck the bot may change by itself (AutoDeck.swift)

    static var current: Account {
        (try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/account.json"))).flatMap { try? JSONDecoder().decode(Account.self, from: $0) } ?? Account()
    }
    /// The allowed account a home-screen name belongs to (OCR may cut the end: "elixirsa"), or nil.
    func match(_ name: String) -> String? {
        let n = CardDB.norm(name)
        guard n.count >= 5 else { return nil }
        return allowed.first { n.contains($0) || $0.hasPrefix(n) || n.hasPrefix(String($0.prefix(8))) }
    }
    /// Opponent trophy limit while playing this account (a guest at ~400 trophies meeting a 10k player means the
    /// wrong account is signed in; account-c's opponents are around 10k).
    func maxOpp(_ acct: String?) -> Int { acct.map { noTrophyLimit.contains($0) } == true ? Int.max : 1500 }
    /// The deck file of an account: data/decks/<name>.json, else data/deck.json.
    static func deck(_ acct: String?) -> [String]? {
        let p = acct.map { CardDB.dir + "/data/decks/\($0).json" }
        for path in [p, CardDB.dir + "/data/deck.json"].compactMap({ $0 }) {
            if let d = try? Data(contentsOf: URL(fileURLWithPath: path)), let v = try? JSONDecoder().decode([String].self, from: d), v.count == 8 { return v }
        }
        return nil
    }
}
