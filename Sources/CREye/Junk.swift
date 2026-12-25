import Foundation
import CoreGraphics

/// The junk filter (Dec 20 2026, Isidro via the coordinator: enemy recognition "spotless"). Red blobs that are not
/// enemy troops: the crown counters, the opponent's name panel drawn low, red screen text ("Not enough Elixir!"), a
/// magenta river glow, the red paint and HP bars of their towers, the Enemy banner's crown. They are dropped from
/// state.enemies before the BRAIN sees them, so it does not defend against them, spend on them or place around them.
/// Only blobs in a junk zone (Layout.junkZones) that TroopID did not name are judged (named blobs: namedJunk below). A real unit always carries its
/// level badge, whose digit sits just left of red (Look.digitRows 4-12 rows); junk shows 0-2. Ways, in order:
///  1. the crown counters' own spots (Layout.crownCounters) with no badge (<= 2 rows), at once;
///  2. a badge right above (digitRowsUp 2+, the red body of a Tombstone under its badge) keeps it;
///  3. at once with no badge (digitRows <= 1) in the crown, name-panel, text, King-paint and banner zones, and in the
///     river when the blob sits in magenta glow;
///  4. still: no badge (<= 2) and not moved 8 px for `staticS` s; the spot is kept for the match and a blob back on it
///     with at most 4 digit rows is dropped at once;
///  5. on their towers, still `longS` s (no building lives that long) with at most 4 narrow digit rows (tower art);
///  6. with a trained troop namer: its "_other" class at `otherConf`+, asked once per spot, at most once a frame.
/// Measured on the 78 held-out matches with tools/junkbench (README there). `CR_EYE_JUNK=0` turns it off.
final class JunkFilter {
    static var on = ProcessInfo.processInfo.environment["CR_EYE_JUNK"] != "0"
    private static func env(_ k: String) -> Double? { ProcessInfo.processInfo.environment[k].flatMap(Double.init) }
    var staticS = env("CR_EYE_JUNK_STATIC") ?? 1.0
    /// most badge rows a junk blob may show (a unit's badge digit gives 4-12; see Look)
    var maxDigit = Int(env("CR_EYE_JUNK_DIGIT") ?? 2)
    var otherConf = env("CR_EYE_JUNK_OTHER") ?? 0.95
    /// a blob still this long on their towers with few badge rows is the towers' own paint
    var longS = env("CR_EYE_JUNK_LONG") ?? 45
    struct Result { var keep: [Int]; var dropped: [Int: String] }
    private struct Spot { var x, y: Int; var t0, t: Double; var other: Double? = nil; var asked = false }
    private var spots: [Spot] = []
    private var junkSpots: [(x: Int, y: Int, kind: String)] = []
    private var lastT = -1.0

    private func remember(_ b: Blob, _ kind: String) {
        if !junkSpots.contains(where: { abs($0.x - b.x) <= 8 && abs($0.y - b.y) <= 8 }) { junkSpots.append((b.x, b.y, kind)) }
    }
    /// Forget the match (a new battle).
    func reset() { spots = []; junkSpots = []; lastT = -1 }

    /// `red`: the enemy blobs of this frame; `kinds`: TroopID's names for them (a named unit is judged only by namedJunk);
    /// `askNamer`: the troop namer's "_other" probability for a blob (only with a trained namer; asked at most once a
    /// frame, once per spot, and only for a badge-less blob in a junk zone no faster rule settled).
    /// Returns the blobs to keep and why the rest went.
    func filter(_ red: [Blob], kinds: [String?]?, t: Double, frame f: Frame?, mine: [Blob] = [], askNamer: ((Blob) -> Double?)? = nil) -> Result {
        if t < lastT || t - lastT > 20 { reset() }
        lastT = t
        spots.removeAll { t - $0.t > 2.5 }
        var keep: [Int] = [], dropped: [Int: String] = [:], asked = false
        for (i, b) in red.enumerated() {
            // how long something has stood on this spot
            var si = spots.firstIndex { abs($0.x - b.x) <= 8 && abs($0.y - b.y) <= 8 }
            let age: Double
            if let k = si { spots[k].t = t; age = t - spots[k].t0 } else { spots.append(Spot(x: b.x, y: b.y, t0: t, t: t)); si = spots.count - 1; age = 0 }
            let name = kinds.flatMap({ i < $0.count ? $0[i] : nil })
            if JunkFilter.on, let name {
                // A named blob is judged only by the two rules a name can't excuse (troop-lab 1.1, report 21-r4):
                if let why = JunkFilter.namedJunk(b, name: name, age: age, longS: longS) { dropped[i] = why } else { keep.append(i) }
                continue
            }
            guard JunkFilter.on, let f, let zone = Layout.junkZone(b.x, b.y) else { keep.append(i); continue }
            let lk = JunkFilter.look(f, b.x, b.y), d = lk.digitRows
            let mem = junkSpots.first(where: { abs($0.x - b.x) <= 8 && abs($0.y - b.y) <= 8 })?.kind
            var why: String? = nil
            // the pink band of my crown counter is a 39-42 blob whose gold crown above reads as 3+ digit rows: by size it is
            // the counter (a troop's badge blob is 10-22). iPhone 12, Dec 21 2026: 351 unnamed sightings at (786,566) in 6 matches.
            if zone == .crowns, d <= maxDigit || b.size >= Int(JunkFilter.env("CR_EYE_JUNK_CROWN_SIZE") ?? 30),
               Layout.crownCounters.contains(where: { abs(Int($0.x) - b.x) <= 12 && abs(Int($0.y) - b.y) <= 12 }) {
                why = zone.rawValue                                      // the counter itself (a troop's badge there shows 3+ rows)
            } else if lk.digitRowsUp >= 2 && d <= maxDigit {
                // a badge right above: the red body of a building under its own badge (a Tombstone) is real
            } else {
                switch zone {
                case .crowns, .namePanel, .text, .king, .banner: if d <= 1 { why = zone.rawValue }
                case .river: if d <= 1 && lk.magenta >= 30 { why = zone.rawValue }
                default: break
                }
                if why == nil, d <= maxDigit, age >= staticS { why = zone.rawValue; remember(b, zone.rawValue) }
                // their towers' paint and HP numbers show white by red (3-4 digit rows) but stand still for minutes;
                // no building lives 45 s with so few badge rows
                if why == nil, [.king, .leftTower, .rightTower].contains(zone), age >= longS, lk.narrowRows <= 4 { why = zone.rawValue; remember(b, zone.rawValue) }
                if why == nil, let mem, d <= 4 { why = mem }
                if why == nil, d <= maxDigit, lk.digitRowsUp < 2, let k = si, let askNamer {
                    if !spots[k].asked && !asked { spots[k].asked = true; asked = true; spots[k].other = askNamer(b) }
                    if let p = spots[k].other, p >= otherConf { why = zone.rawValue + " (namer)" }
                }
            }
            if let why { dropped[i] = why } else { keep.append(i) }
        }
        return Result(keep: keep, dropped: dropped)
    }

    /// Named junk (troop-lab 1.1, Dec 21 2026). The namer names the river-centre ghost "Giant" (1,528 small badges at
    /// x 380-620, y 590-650 on 36 API-checked matches, 99% "Giant"; a ground unit can't stand in the water away from the
    /// bridges) and the still red paint on their towers; both used to pass because "a named unit is never junk".
    ///  1. river ghost: a small blob (size < 5) in the river centre box, named a ground card that does not jump the river;
    ///  2. their towers: a blob still `longS` s on a tower spot whatever its name (Elixir Collector, the one building that
    ///     can live that long, excepted).
    static let riverGhost = CGRect(x: 380, y: 590, width: 240, height: 60)
    static func namedJunk(_ b: Blob, name: String, age: Double, longS: Double) -> String? {
        // my crown counter's pink band (39-42 px) gets names like "Rascals" on a single read; no troop stands on it
        if b.size >= Int(env("CR_EYE_JUNK_CROWN_SIZE") ?? 30),
           Layout.crownCounters.contains(where: { abs(Int($0.x) - b.x) <= 12 && abs(Int($0.y) - b.y) <= 12 }) { return "crown counter (named \(name))" }
        if b.size < 5, riverGhost.contains(CGPoint(x: b.x, y: b.y)), name != "_air", !(TroopID.mech[name]?.flying ?? false),
           !riverJumpers.contains(name) { return "river ghost (named \(name))" }
        if age >= longS, let z = Layout.junkZone(b.x, b.y), [.king, .leftTower, .rightTower].contains(z),
           !name.lowercased().contains("collector") { return z.rawValue + " (named \(name), still)" }
        return nil
    }
    /// Cards whose units jump or cross the river away from the bridges (data/card-mechanics.json "jumps" tags), and
    /// spawn-anywhere cards.
    static let riverJumpers: Set<String> = {
        var out: Set<String> = ["Hog Rider", "Ram Rider", "Royal Hogs", "Mega Knight", "Prince", "Dark Prince", "Raging Prince"]
        if let d = try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/card-mechanics.json")),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let cards = j["cards"] as? [String: Any] {
            for (k, v) in cards { if let vd = try? JSONSerialization.data(withJSONObject: v), let vs = String(data: vd, encoding: .utf8),
                                      vs.contains("jumps") { out.insert(k) } }
        }
        return out
    }()

    /// What sits around a red blob at (x, y), reference px, sampled every 2 px over x-56..x+40, y-66..y+26 (a unit's
    /// badge and bar can sit up to ~60 px above or left of the blob's centre: a Tombstone's red body is its own blob).
    /// digitRows: rows (y-50..y+26) where a light digit (white, or gold on a level-15/16 crimson badge) sits just left of
    /// red (within 14 px) — a unit's badge number by its bar gives 4-12, junk 0-2; digitRowsUp: the same over y-66..y-52;
    /// narrowRows: digit rows whose light run is at most 20 px wide (a 1-2 digit level, not a 4-digit tower HP or text);
    /// wideRows: rows with a light run 30+ px wide (tower HP numbers, screen text); magenta: samples of the glowing river.
    struct Look: Codable { var digitRows = 0; var digitRowsUp = 0; var narrowRows = 0; var wideRows = 0; var red = 0; var light = 0; var magenta = 0 }
    static func look(_ f: Frame, _ x: Int, _ y: Int) -> Look {
        var lk = Look()
        for yy in stride(from: y - 66, through: y + 26, by: 2) {
            var lastRed = -999, lastLight = -999, lightStart = -999, widest = 0, digit = false, narrow = false
            for xx in stride(from: x - 56, through: x + 40, by: 2) {
                let (px, py) = f.p(CGFloat(xx), CGFloat(yy)); let c = f.rgb(px, py)
                if Eye.isEnemyRed(c) {
                    lk.red += 1
                    if lastLight > -999, xx - lastLight <= 14, lastLight > lastRed || xx - lastRed <= 24 {
                        digit = true; if lastLight - lightStart <= 20 { narrow = true }
                    }
                    lastRed = xx
                } else if isLight(c) {
                    lk.light += 1
                    if xx - lastLight > 6 { lightStart = xx }
                    lastLight = xx; widest = max(widest, lastLight - lightStart)
                }
            }
            if yy < y - 50 { if digit { lk.digitRowsUp += 1 }; continue }
            if digit { lk.digitRows += 1 }
            if narrow { lk.narrowRows += 1 }
            if widest >= 30 { lk.wideRows += 1 }
        }
        // magenta (the glowing river of one arena): every 4 px over x-40..x+40, y-20..y+20 (231 samples; troops 0-5,
        // the glow 30+)
        for yy in stride(from: y - 20, through: y + 20, by: 4) { for xx in stride(from: x - 40, through: x + 40, by: 4) {
            let (px, py) = f.p(CGFloat(xx), CGFloat(yy)); let c = f.rgb(px, py)
            if c.0 > 170 && c.1 < 110 && c.2 >= 140 { lk.magenta += 1 }
        }}
        return lk
    }
    @inline(__always) static func isLight(_ c: (Int, Int, Int)) -> Bool {
        (min(c.0, c.1, c.2) > 185) || (c.0 > 200 && c.1 > 150 && c.2 < 130 && c.0 - c.2 > 90)
    }
}
