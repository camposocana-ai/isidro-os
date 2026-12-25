import CoreGraphics
import Foundation

/// Every place the EYE looks, in pixels of the reference frame: the iPhone Mirroring window
/// captured at 2x (964 x 1448 px for the 482 x 724 pt window). Scaled to the real frame size.
enum Layout {
    static let refW: CGFloat = 964
    static let refH: CGFloat = 1448

    // Text boxes (OCR)
    static let timer       = CGRect(x: 822, y: 108, width: 112, height: 40)
    static let enemyLeftHP  = CGRect(x: 258, y: 234, width: 92, height: 32)
    static let enemyRightHP = CGRect(x: 646, y: 234, width: 92, height: 32)
    static let enemyKingHP  = CGRect(x: 455, y: 86, width: 112, height: 38)   // mirrors my King; not yet seen damaged
    static let myLeftHP     = CGRect(x: 258, y: 889, width: 92, height: 32)
    static let myRightHP    = CGRect(x: 646, y: 889, width: 92, height: 32)
    static let myKingHP     = CGRect(x: 455, y: 1066, width: 112, height: 38)
    /// Some arenas draw the towers ~15 px lower: HP boxes are also read this far down and the better read wins.
    static let hpShift: CGFloat = 16
    /// Opponent's trophies under their name, top left (guard: the guest meets ~300-trophy players).
    static let oppTrophies  = CGRect(x: 76, y: 150, width: 100, height: 42)
    static let elixirDigit  = CGRect(x: 308, y: 1330, width: 50, height: 44)

    // Elixir bar: 10 segments; sample one row through the middle.
    static let barX0: CGFloat = 300, barX1: CGFloat = 830, barY: CGFloat = 1360

    // Cards in hand (4) and next card
    static let cards: [CGRect] = [
        CGRect(x: 280, y: 1148, width: 124, height: 132),
        CGRect(x: 420, y: 1148, width: 124, height: 132),
        CGRect(x: 560, y: 1148, width: 124, height: 132),
        CGRect(x: 700, y: 1148, width: 124, height: 132),
    ]
    static let nextCard = CGRect(x: 150, y: 1306, width: 58, height: 50)

    // Arena (for troop badge blobs), river line, lanes
    static let arena = CGRect(x: 150, y: 180, width: 660, height: 880)
    /// Where troop badges are looked for: the arena down to my side's bottom, and up to the real top of the field
    /// (y ~72), so a troop dropped behind or beside their King (their back row, y 70-180) is seen at once, not when it
    /// walks down past y 180 (Dec 20 2026, coordinator: "make enemy recognition spotless"). `CR_EYE_TOP` moves the top
    /// (180 = the old scan).
    static let blobTop: CGFloat = CGFloat(Double(ProcessInfo.processInfo.environment["CR_EYE_TOP"] ?? "") ?? 72)   // 72: the 4 px lattice stays on the old one (180 - 27 x 4)
    static var blobArena: CGRect { CGRect(x: arena.minX, y: blobTop, width: arena.width, height: arena.maxY - blobTop) }
    static let riverY: CGFloat = 640
    static let leftLaneX: CGFloat = 286, rightLaneX: CGFloat = 676, midX: CGFloat = 482
    /// Areas inside the arena to ignore for blobs (tower HP bars and crown icons).
    static let blobMask: [CGRect] = [
        CGRect(x: 225, y: 230, width: 130, height: 40), CGRect(x: 615, y: 230, width: 130, height: 40),
        CGRect(x: 225, y: 880, width: 130, height: 45), CGRect(x: 615, y: 880, width: 130, height: 45),
        CGRect(x: 400, y: 60, width: 170, height: 60),  CGRect(x: 400, y: 1020, width: 170, height: 60),
        // tower bodies (their red/blue paint is not a troop)
        CGRect(x: 405, y: 120, width: 155, height: 205),                                   // enemy King
        CGRect(x: 235, y: 270, width: 115, height: 120), CGRect(x: 625, y: 270, width: 115, height: 120), // enemy princesses
        CGRect(x: 235, y: 805, width: 115, height: 80),  CGRect(x: 625, y: 805, width: 115, height: 80),  // my princesses
        CGRect(x: 415, y: 895, width: 135, height: 125),                                   // my King
        // the top of the field, scanned since Dec 20 (blobTop): the opponent's pink name (x 150-440, y ~85-120, read
        // as red on every frame of 30 sampled matches) and its trophy box, the timer box with its pink 2x badge and the
        // red "Overtime" box (x 650+), the King's HP bar once he is hit (red in a gold frame, x ~440-620, y ~82), and
        // the King's red sides
        CGRect(x: 150, y: 64, width: 300, height: 64), CGRect(x: 150, y: 64, width: 66, height: 110),   // + clan shield
        CGRect(x: 650, y: 60, width: 180, height: 100), CGRect(x: 392, y: 120, width: 215, height: 70),
        CGRect(x: 392, y: 60, width: 240, height: 62),
    ]

    /// My princess towers' bodies (in blobMask too). For BLOBS they hide only blue, never red (troop-lab 1.9, Dec 21 2026,
    /// report 23-tile-masks-rules): after my princess tower falls, 8.3% of frames had enemy red inside its rect and 24 of
    /// 24 eyeballed were real enemy units on my ruins (swarms, Giant, Hog) one tile from my King; while it stands, ~17 of
    /// 23 were units hitting it. My King's rect stays masked for both (a red emote or King face). `CR_EYE_MYTOWER_RED=0`
    /// masks red there again.
    static let myPrincessBody: [CGRect] = [CGRect(x: 235, y: 805, width: 115, height: 80), CGRect(x: 625, y: 805, width: 115, height: 80)]
    /// blobMask without my princess bodies (the blob scan tests these for red; blue is still masked there)
    static let blobMaskRed: [CGRect] = ProcessInfo.processInfo.environment["CR_EYE_MYTOWER_RED"] == "0" ? blobMask : blobMask.filter { !myPrincessBody.contains($0) }

    /// Red only: the placement zone's red border meets the river at both sides while a card is dragged
    /// (read as enemies at (163,634) and (794,631), 16-20-25 t83.6; (204,656), (231,632), (771,632) on the low-trophy
    /// arena). Outside the bridges (x 245-330, 635-720), where walking troops cross.
    static let redMask: [CGRect] = [CGRect(x: 150, y: 605, width: 85, height: 60), CGRect(x: 740, y: 605, width: 70, height: 60)]
    /// Rows of the river's two edges, where the placement zone's border runs while a card is dragged.
    static let riverEdges: ClosedRange<CGFloat> = 592...672
    /// The red "ENEMY" crown banner after one of my towers falls (read as enemies at (381,472) and (417,475));
    /// masked for red only while its pink word (enemyBannerWord) shows, so troops there still count the rest of the time.
    static let enemyBanner = CGRect(x: 345, y: 395, width: 275, height: 115)
    static let enemyBannerWord = CGRect(x: 415, y: 399, width: 135, height: 24)
    /// Where red junk sits (Dec 20 2026, junk filter, Sources/CREye/Junk.swift; measured on the 78 held-out matches of
    /// data/troops/split.json with tools/junkbench): a red blob here with no level-badge digit by it is not a troop.
    /// The crown counters at the right edge (theirs ~(790,505), mine ~(785,562)), the opponent's name / trophy panel when
    /// it is drawn low, red screen text over my cards' edge ("Not enough Elixir!"), the river (a magenta-glow arena and
    /// the big countdown numbers), and the red paint of their towers (King sides, princess rims, HP bars drawn lower on
    /// some arenas, a fallen tower's ruins).
    enum JunkZone: String, CaseIterable { case crowns = "crown counter", namePanel = "name/trophy panel", text = "red screen text",
        river = "river glow/text", king = "King tower paint/HP", leftTower = "left tower paint/HP", rightTower = "right tower paint/HP",
        banner = "Enemy banner" }
    static let junkZones: [(JunkZone, CGRect)] = [
        (.crowns, CGRect(x: 740, y: 440, width: 80, height: 170)),
        (.king, CGRect(x: 330, y: 150, width: 310, height: 180)),
        (.leftTower, CGRect(x: 215, y: 215, width: 160, height: 200)),
        (.rightTower, CGRect(x: 605, y: 215, width: 160, height: 200)),
        (.river, CGRect(x: 150, y: 585, width: 660, height: 100)),
        (.namePanel, CGRect(x: 150, y: 150, width: 310, height: 95)),
        (.banner, enemyBanner),
        (.text, CGRect(x: 150, y: 930, width: 660, height: 130)),
    ]
    /// The crown counters (their red digit ~(795,505); the pink crown ~(786,566)): 608 junk blobs within 12 px of these
    /// on the held-out matches.
    static let crownCounters: [CGPoint] = [CGPoint(x: 790, y: 505), CGPoint(x: 785, y: 562)]
    static func junkZone(_ x: Int, _ y: Int) -> JunkZone? {
        let p = CGPoint(x: x, y: y); return junkZones.first { $0.1.contains(p) }?.0
    }
    /// The emote panel's two rows of white quick-chat buttons (top edges) and the buttons' centres.
    static let emoteRows: [CGFloat] = [1206, 1276]
    static let emoteButtonsX: [CGFloat] = [350, 546, 740]

    static func scaled(_ r: CGRect, w: Int, h: Int) -> CGRect {
        let sx = CGFloat(w) / refW, sy = CGFloat(h) / refH
        return CGRect(x: r.minX * sx, y: r.minY * sy, width: r.width * sx, height: r.height * sy).integral
    }
}
