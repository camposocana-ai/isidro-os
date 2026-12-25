import Foundation

/// Isidro's own switches for BRAIN (Dec 19 2026: "install a direct plugin to clash hands to edit and update rules"):
/// data/rules.json, written by Clash Hands' Rules panel, read by BRAIN at the start of every match (Brain.reset).
/// A rule that is off is skipped and BRAIN falls through to the next one, as if that rule's condition were false.
struct RuleSettings: Codable, Equatable {
    var off: [String] = []          // rule names (the "rule" of a Suggestion) that BRAIN must not use
    var reserve: Int = 3            // elixir kept back for defence after an attack
    var minGap: Double = 0.9        // seconds between two card drags
}

enum Rules {
    static var path: String { CardDB.dir + "/data/rules.json" }
    static func load() -> RuleSettings {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let r = try? JSONDecoder().decode(RuleSettings.self, from: d) else { return RuleSettings() }
        var c = r; c.reserve = min(max(c.reserve, 0), 8); c.minGap = min(max(c.minGap, 0.3), 5)
        return c
    }
}
