import CoreGraphics
import Foundation

/// Signs of a card being played that do not depend on troop badges (Isidro, Dec 19 2026: "lets make sure bot can see
/// ALL enemy troops..", "including fireball so we can predict it 100%"). Badges flicker and hide in fights, so the badge
/// count missed half their plays. Two things the game always draws:
/// - the deploy clock: every troop or building shows a stopwatch (gold rim, white face) at its spot while it deploys
///   (~1 s). The face fills RED for their card and LIGHT BLUE for mine: one clock = one card, swarms included.
/// - a spell in flight: a Fireball is a big yellow-orange flame that flies from their King to its target (~1.5 s).
struct Clock: Codable, Equatable { var x: Int; var y: Int; var enemy: Bool?; var fill: Int; var flash: Bool? = nil }   // flash: a deploy flash (a card landing), no face seen   // enemy nil: no fill yet   // fill: coloured cells
struct Flame: Codable, Equatable { var x: Int; var y: Int; var size: Int }

enum Plays {
    @inline(__always) static func isClockRed(_ c: (Int, Int, Int)) -> Bool { c.0 > 165 && c.1 < 90 && c.2 < 100 && c.0 - c.1 > 110 }
    @inline(__always) static func isClockBlue(_ c: (Int, Int, Int)) -> Bool { c.2 > 215 && c.1 > 165 && c.1 < 235 && c.0 < 160 && c.2 - c.0 > 90 }
    @inline(__always) static func isWhite(_ c: (Int, Int, Int)) -> Bool { min(c.0, c.1, c.2) > 185 && max(c.0, c.1, c.2) - min(c.0, c.1, c.2) < 45 }

    /// Grid components of a mask on a lattice over the arena (reference px).
    struct Comp { var i0: Int, i1: Int, j0: Int, j1: Int, cells: [Int] }
    static func comps(_ m: [Bool], cols: Int, rows: Int) -> [Comp] {
        var seen = [Bool](repeating: false, count: m.count), out: [Comp] = []
        for k in 0..<m.count where m[k] && !seen[k] {
            var stack = [k], c = Comp(i0: .max, i1: 0, j0: .max, j1: 0, cells: []); seen[k] = true
            while let q = stack.popLast() {
                let qi = q % cols, qj = q / cols
                c.cells.append(q); c.i0 = min(c.i0, qi); c.i1 = max(c.i1, qi); c.j0 = min(c.j0, qj); c.j1 = max(c.j1, qj)
                for (di, dj) in [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (-1, -1), (1, -1), (-1, 1)] {
                    let ni = qi + di, nj = qj + dj
                    guard ni >= 0, nj >= 0, ni < cols, nj < rows else { continue }
                    let nk = nj * cols + ni
                    if m[nk] && !seen[nk] { seen[nk] = true; stack.append(nk) }
                }
            }
            out.append(c)
        }
        return out
    }

    /// Deploy clocks on the arena. A face = a grey-white disc 21-60 px across (white + its red/blue fill), packed like a
    /// disc (text labels and badge digits are thin strokes). Whose: the fill's tint (red = theirs, light blue = mine);
    /// a clock that has only just started has no fill yet: enemy = nil, the BRAIN decides by side of the river.
    @inline(__always) static func tint(_ c: (Int, Int, Int)) -> Int {    // 1 reddish, 2 bluish, 0 neither
        if c.0 > 150 && c.0 - c.1 > 45 && c.0 - c.2 > 35 && c.1 < 200 { return 1 }
        if c.2 > 170 && c.2 - c.0 > 50 && c.1 > 120 { return 2 }
        return 0
    }
    static func clocks(_ f: Frame) -> [Clock] {
        let step: CGFloat = 3, a = Layout.arena
        let cols = Int(a.width / step), rows = Int(a.height / step)
        var cls = [UInt8](repeating: 0, count: cols * rows)    // 1 red 2 blue 3 white
        for j in 0..<rows { for i in 0..<cols {
            let (x, y) = f.p(a.minX + CGFloat(i) * step, a.minY + CGFloat(j) * step); let c = f.rgb(x, y)
            cls[j * cols + i] = isClockRed(c) ? 1 : isClockBlue(c) ? 2 : isWhite(c) ? 3 : 0
        }}
        let dbg = ProcessInfo.processInfo.environment["CR_EYE_CLOCKS"] != nil
        var out: [Clock] = []
        for c in comps(cls.map { $0 != 0 }, cols: cols, rows: rows) where c.cells.count >= 12 {
            let w = CGFloat(c.i1 - c.i0 + 1) * step, h = CGFloat(c.j1 - c.j0 + 1) * step
            if ProcessInfo.processInfo.environment["CR_EYE_CLOCKS_ALL"] != nil && c.cells.count >= 30 { print("   shape \(Int(a.minX + CGFloat(c.i0 + c.i1) / 2 * step)),\(Int(a.minY + CGFloat(c.j0 + c.j1) / 2 * step)) w\(Int(w)) h\(Int(h)) n \(c.cells.count) red \(c.cells.filter { cls[$0] == 1 }.count) white \(c.cells.filter { cls[$0] == 3 }.count)") }
            // A deploy flash: the white burst a card makes as it lands, a round white disc bigger than a clock face (the
            // face sits inside it, washed out). Dec 19 night, 14-52-34 at 290.3 (72x87) and 411.3 (57x66). A pale clock:
            // the BRAIN still wants a new badge of theirs beside it, and only on their side.
            if Brain.knob("CR_EYE_FLASH", 1) > 0, max(w, h) > 60, max(w, h) <= 100, min(w, h) >= 45, w / h >= 0.7, h / w >= 0.7,
               Double(c.cells.count) >= 0.6 * Double((c.i1 - c.i0 + 1) * (c.j1 - c.j0 + 1)),
               c.cells.filter({ cls[$0] == 3 }).count * 10 >= c.cells.count * 9 {
                let px = a.minX + CGFloat(c.i0 + c.i1) / 2 * step, py = a.minY + CGFloat(c.j0 + c.j1) / 2 * step
                if !Layout.blobMask.contains(where: { $0.contains(CGPoint(x: px, y: py)) }) {
                    out.append(Clock(x: Int(px), y: Int(py), enemy: nil, fill: 0, flash: true))
                    if dbg { print("   flash \(Int(px)),\(Int(py)) w\(Int(w)) h\(Int(h)) n \(c.cells.count)") }
                }
                continue
            }
            guard w >= 21, h >= 21, w <= 60, h <= 60, w / h > 0.6, h / w > 0.6 else { continue }
            let red = c.cells.filter { cls[$0] == 1 }.count, blue = c.cells.filter { cls[$0] == 2 }.count
            let white = c.cells.count - red - blue
            let box = Double((c.i1 - c.i0 + 1) * (c.j1 - c.j0 + 1))
            // a face that has just started is white with a thin wedge; near the end it is all red (or blue)
            // (an all-red face is at most ~33 px across; a 45 px red patch was a Tombstone flashing when hit, Dec 19 324.1)
            let mx = CGFloat(Brain.knob("CR_EYE_CLK_RED_MAX", 39))
            guard Double(c.cells.count) >= Brain.knob("CR_EYE_CLK_FILL", 0.45) * box, white >= 4 || (red + blue >= 40 && w <= mx && h <= mx && w / h >= 0.75 && h / w >= 0.75) else { continue }
            // the tint of every cell inside the box that is not plain white: the wedge, even a thin pale one
            var rt = red, bt = blue
            for j in c.j0...c.j1 { for i in c.i0...c.i1 where cls[j * cols + i] == 0 || cls[j * cols + i] == 3 {
                let (x, y) = f.p(a.minX + CGFloat(i) * step, a.minY + CGFloat(j) * step)
                switch tint(f.rgb(x, y)) { case 1: rt += 1; case 2: bt += 1; default: break }
            }}
            let ci = Double(c.i0 + c.i1) / 2, cj = Double(c.j0 + c.j1) / 2
            let px = a.minX + CGFloat(ci) * step, py = a.minY + CGFloat(cj) * step
            if Layout.blobMask.contains(where: { $0.contains(CGPoint(x: px, y: py)) }) { continue }
            // a few tinted cells can be a red troop behind a white face: call it only with a real wedge
            let enemy: Bool? = rt >= 6 && rt >= 2 * bt ? true : bt >= 6 && bt >= 2 * rt ? false : nil
            out.append(Clock(x: Int(a.minX + CGFloat(ci) * step), y: Int(a.minY + CGFloat(cj) * step), enemy: enemy, fill: red + blue))
            if dbg { print("   cand \(out.last!.x),\(out.last!.y) w\(Int(w)) h\(Int(h)) red \(red)/\(rt) blue \(blue)/\(bt) white \(white) n \(c.cells.count) of \(Int(box))") }
        }
        // Second pass: a red wedge on its own. A clock that touches a white deploy flash or a name label joins them into
        // one big white shape (too big for a face), but its red wedge is still a compact red patch with white beside it.
        // (Their level badges are red with a white digit too, but a quarter of the size.)
        for c in comps(cls.map { $0 == 1 }, cols: cols, rows: rows) where c.cells.count >= Int(Brain.knob("CR_EYE_WEDGE", 30)) {
            let w = CGFloat(c.i1 - c.i0 + 1) * step, h = CGFloat(c.j1 - c.j0 + 1) * step
            if ProcessInfo.processInfo.environment["CR_EYE_CLOCKS_ALL"] != nil { print("   red patch \(Int(a.minX + CGFloat(c.i0 + c.i1) / 2 * step)),\(Int(a.minY + CGFloat(c.j0 + c.j1) / 2 * step)) w\(Int(w)) h\(Int(h)) n \(c.cells.count)") }
            guard w >= 15, h >= 15, w <= 42, h <= 42, Double(c.cells.count) >= 0.5 * Double((c.i1 - c.i0 + 1) * (c.j1 - c.j0 + 1)) else { continue }
            // a wide flat red patch with white beside it is a unit's level badge and health bar ("4" + red bar), not a
            // wedge: a fill that sweeps from 12 o'clock is square, then tall (Dec 19: 750.0, 775.8, 311.7 were all bars)
            guard Double(w) < Brain.knob("CR_EYE_WEDGE_FLAT", 1.6) * Double(h) else { continue }
            let px = a.minX + CGFloat(c.i0 + c.i1) / 2 * step, py = a.minY + CGFloat(c.j0 + c.j1) / 2 * step
            // (letters of a name label are not clocks: a wedge beside "Mini P.E.K.K.A" was skipped for them, 14-52-34 347.8)
            if out.contains(where: { abs(CGFloat($0.x) - px) < 60 && abs(CGFloat($0.y) - py) < 60 && !isText($0, out) }) { continue }
            if Layout.blobMask.contains(where: { $0.contains(CGPoint(x: px, y: py)) }) { continue }
            var white = 0
            // the face beside it: white, or a light grey-pink face in shade (Dec 19 night, 14-52-34 at 347.8: e0cdcf, d2cac8)
            let lightFace = Brain.knob("CR_EYE_WEDGE_LIGHT", 1) > 0
            for j in max(0, c.j0 - 3)...min(rows - 1, c.j1 + 3) { for i in max(0, c.i0 - 3)...min(cols - 1, c.i1 + 3) {
                if cls[j * cols + i] == 3 { white += 1; continue }
                guard lightFace, cls[j * cols + i] == 0 else { continue }
                let (x, y) = f.p(a.minX + CGFloat(i) * step, a.minY + CGFloat(j) * step); let q = f.rgb(x, y)
                if min(q.0, q.1, q.2) > 170 && max(q.0, q.1, q.2) - min(q.0, q.1, q.2) < 50 { white += 1 }
            }}
            guard white >= 6 else { continue }
            out.append(Clock(x: Int(px), y: Int(py), enemy: true, fill: c.cells.count))
            if dbg { print("   wedge \(Int(px)),\(Int(py)) w\(Int(w)) h\(Int(h)) red \(c.cells.count) white near \(white)") }
        }
        // Third pass: a clock lit by its landing glow. The red fill washed out by the white burst reads salmon-pink, inside a
        // pale yellow-white rim (Dec 19 night, 14-52-34 at 390.2: face fe9599, rim ffe99f). Pink spell glows and the
        // bridge in the red overtime tint are pink too, but have no pale rim (0-5 rim cells against 68).
        if Brain.knob("CR_EYE_PINK", 1) > 0 {
            var pink = [Bool](repeating: false, count: cols * rows)
            for j in 0..<rows { for i in 0..<cols where cls[j * cols + i] == 0 {
                let (x, y) = f.p(a.minX + CGFloat(i) * step, a.minY + CGFloat(j) * step); let q = f.rgb(x, y)
                pink[j * cols + i] = q.0 > 230 && q.1 > 130 && q.1 < 185 && q.2 > 120 && q.2 < 185
            }}
            for c in comps(pink, cols: cols, rows: rows) where c.cells.count >= 40 {
                let w = CGFloat(c.i1 - c.i0 + 1) * step, h = CGFloat(c.j1 - c.j0 + 1) * step
                guard w >= 27, h >= 27, w <= 60, h <= 60, w / h >= 0.75, h / w >= 0.75,
                      Double(c.cells.count) >= 0.55 * Double((c.i1 - c.i0 + 1) * (c.j1 - c.j0 + 1)) else { continue }
                let px = a.minX + CGFloat(c.i0 + c.i1) / 2 * step, py = a.minY + CGFloat(c.j0 + c.j1) / 2 * step
                if out.contains(where: { abs(CGFloat($0.x) - px) < 40 && abs(CGFloat($0.y) - py) < 40 }) { continue }
                if Layout.blobMask.contains(where: { $0.contains(CGPoint(x: px, y: py)) }) { continue }
                var rim = 0
                for j in max(0, c.j0 - 3)...min(rows - 1, c.j1 + 3) { for i in max(0, c.i0 - 3)...min(cols - 1, c.i1 + 3)
                    where i < c.i0 + 1 || i > c.i1 - 1 || j < c.j0 + 1 || j > c.j1 - 1 {
                    let (x, y) = f.p(a.minX + CGFloat(i) * step, a.minY + CGFloat(j) * step); let q = f.rgb(x, y)
                    if q.0 > 235 && q.1 > 215 && q.2 > 140 { rim += 1 }
                }}
                if dbg { print("   pink \(Int(px)),\(Int(py)) w\(Int(w)) h\(Int(h)) n \(c.cells.count) rim \(rim)") }
                guard rim >= Int(Brain.knob("CR_EYE_PINK_RIM", 20)) else { continue }
                out.append(Clock(x: Int(px), y: Int(py), enemy: true, fill: c.cells.count))
            }
        }
        // a line of text ("Spear Goblins", "60 Seconds Left") breaks into many round letters on one row: not clocks
        // (a pale "?" disc beside one or two others on its row is a letter too: "Mini P.E.K.K.A" breaks into 3 far apart)
        return out.filter { !isText($0, out) }
    }
    static func isText(_ c: Clock, _ out: [Clock]) -> Bool {
        if c.flash == true { return false }
        let row = out.filter { abs($0.y - c.y) <= 8 && abs($0.x - c.x) <= 140 }.count
        let pale = c.enemy == nil && out.contains { $0 != c && $0.enemy == nil && $0.flash != true && abs($0.y - c.y) <= 8 && abs($0.x - c.x) <= 240 }
        return row >= 3 || pale
    }
}

extension Plays {
    /// Spell flames: a Fireball in flight or bursting is a big patch of bright yellow-orange (no troop is that colour).
    @inline(__always) static func isFlame(_ c: (Int, Int, Int)) -> Bool { c.0 > 235 && c.1 > 120 && c.1 < 215 && c.2 < 90 && c.1 - c.2 > 80 }
    static func flames(_ f: Frame) -> [Flame] {
        let step: CGFloat = 3, a = Layout.arena
        let cols = Int(a.width / step), rows = Int(a.height / step)
        var m = [Bool](repeating: false, count: cols * rows)
        for j in 0..<rows { for i in 0..<cols {
            let (x, y) = f.p(a.minX + CGFloat(i) * step, a.minY + CGFloat(j) * step); m[j * cols + i] = isFlame(f.rgb(x, y))
        }}
        return comps(m, cols: cols, rows: rows).filter { $0.cells.count >= 12 }.map { c in
            Flame(x: Int(a.minX + CGFloat(c.i0 + c.i1) / 2 * step), y: Int(a.minY + CGFloat(c.j0 + c.j1) / 2 * step), size: c.cells.count)
        }
    }
}

/// The saved frames of a match (matches/<log>/t<sec>.jpg, about one a second), for replays and the plays tool.
enum PlaysReplay {
    static func frames(_ folder: String) -> [(Double, Frame)] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasPrefix("t") && $0.hasSuffix(".jpg") }.sorted()
        return names.compactMap { n in
            guard let t = Double(n.dropFirst().dropLast(4)), let f = Frame.load(folder + "/" + n) else { return nil }
            return (t, f)
        }
    }
}
