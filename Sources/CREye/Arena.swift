import Foundation

/// The arena floor in reference pixels (964 x 1448 frame), measured from the floor's checkerboard on the test frames
/// (data/arena-tactics.md, Dec 19 2026). 18 x 32 tiles; the camera is tilted, so a tile is 35.06 px across but only
/// 28.38 px up-down. X 0..18 from the left edge, Y 0..32 up from MY back wall. Cards land on the floor under the
/// finger, not on the picture of a tower, and a troop's feet are ~60 px below its level badge.
enum Arena {
    static let tileW = 35.06, tileH = 28.38
    static func px(_ X: Double, _ Y: Double) -> (x: Int, y: Int) { (Int((166 + tileW * X).rounded()), Int((1088 - tileH * Y).rounded())) }
    /// Distance in tiles between two reference-px points.
    static func tiles(_ ax: Int, _ ay: Int, _ bx: Int, _ by: Int) -> Double { hypot(Double(ax - bx) / tileW, Double(ay - by) / tileH) }
    static let badgeToFeet = 60

    static func L(_ lane: String) -> Bool { lane == "left" }
    // ground centres
    static func theirTower(_ lane: String) -> (x: Int, y: Int) { L(lane) ? (289, 364) : (674, 364) }
    static let theirKing = (x: 482, y: 265)
    static let myKing = (x: 482, y: 1003)
    /// Last row before the river: fast cards go here.
    static func bridgeHead(_ lane: String) -> (x: Int, y: Int) { L(lane) ? (289, 676) : (674, 676) }
    /// Back corner: slow tanks start here.
    static func backCorner(_ lane: String) -> (x: Int, y: Int) { L(lane) ? (289, 1045) : (674, 1045) }
    /// Between my tower and my King: ranged anti-air stays out of a flyer's reach and both towers cover it.
    static func towerKingGap(_ lane: String) -> (x: Int, y: Int) { L(lane) ? (394, 932) : (569, 932) }
    /// Touching my King's corner: a troop-hitting attacker that follows a bait here walks into my King's range.
    static func kingCorner(_ lane: String, splashAttacker: Bool = false) -> (x: Int, y: Int) {
        splashAttacker ? (L(lane) ? (464, 932) : (499, 932)) : (L(lane) ? (429, 932) : (534, 932))
    }
    /// Beside my King (not on it): cycle cards and the "behind my King" fallback.
    static func besideKing(_ lane: String) -> (x: Int, y: Int) { L(lane) ? (394, 1045) : (569, 1045) }
    /// Defensive building: dead centre 4 tiles below the river while the attacker is still at the bridge; once it is
    /// past, lean toward its lane so it still turns to the building.
    /// Pull spots from the mechanics tables (Dec 20 2026, data/card-mechanics.json derived.pulls / pull_latest_drop_Y,
    /// outbox/2026-12-20-card-mechanics.md B): a slow tank (Giant, Golem, Elixir Golem, Goblin/Electro Giant) is pulled
    /// furthest into the 2-tower box from tile (9.5, 10.5) = (499, 790) for a left-lane attacker (mirrored (464, 790));
    /// Battle Ram, Ram Rider and Lava Hound (sight 5.5) never see the centre: (8, 10) = (447, 804) / (516, 804). The
    /// centre only pulls while the building lands before the attacker passes tile Y 14.1 (Giant, ~1 s of our lag: badge
    /// y 628), 14.35 (Balloon, 621) or 15.35 (Hog Rider, Royal Hogs, Wall Breakers at 2 tiles/s: 592); later, lean.
    static func buildingSpot(_ lane: String, attackerBadgeY: Int, attacker: String? = nil) -> (x: Int, y: Int) {
        let k = attacker.map(CardDB.norm) ?? ""
        let lean = L(lane) ? (x: 447, y: 804) : (x: 516, y: 804)
        if ["battleram", "ramrider", "lavahound"].contains(k) { return lean }
        let latest = ["hogrider", "royalhogs", "wallbreakers"].contains(k) ? 592 : k == "balloon" ? 621 : attacker == nil ? 660 : 628
        guard attackerBadgeY < latest else { return lean }
        if ["giant", "golem", "elixirgolem", "goblingiant", "electrogiant"].contains(k) { return L(lane) ? (499, 790) : (464, 790) }
        return (482, 804)
    }
    /// Kite spot: a cheap troop 3 tiles beside the attacker toward the middle, so both towers shoot it.
    static func kite(_ lane: String, attacker b: Blob) -> (x: Int, y: Int) {
        let x = b.x + (L(lane) ? 105 : -105), y = min(max(b.y + 88, 760), 900)
        return onFootprint(x, y) ? (L(lane) ? (429, 790) : (534, 790)) : (x, y)
    }
    /// My buildings' footprints: nothing can be dropped there (the game shoves it aside).
    static func onFootprint(_ x: Int, _ y: Int) -> Bool {
        let tower = (y >= 861 && y <= 946) && ((x >= 236 && x <= 341) || (x >= 622 && x <= 727))
        let king = x >= 411 && x <= 552 && y >= 946 && y <= 1060
        return tower || king
    }

    /// Spells that must stay this many tiles from their King's centre while both their towers stand (radius + 2: the
    /// King is 4x4). Arrows' radius is 4 in the game (cards-db.json says 1.4). nil radius: cards-db radius + 2.
    static func kingKeepOut(_ spell: String) -> Double {
        switch CardDB.norm(spell) {
        case "arrows": return 6
        case "zap", "fireball", "giantsnowball": return 4.5
        case "goblinbarrel": return 4
        default: return (CardDB.get(spell)?.radius ?? 2.5) + 2
        }
    }
    /// The Log and Barbarian Barrel roll up the screen: never cast up the middle (it rolls into their King).
    static func rolls(_ spell: String) -> Bool { ["thelog", "barbarianbarrel"].contains(CardDB.norm(spell)) }
    static func rollWakesKing(_ x: Int, _ y: Int) -> Bool { y < 662 && x >= 341 && x <= 622 }
}
