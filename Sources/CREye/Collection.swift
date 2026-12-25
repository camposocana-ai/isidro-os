import CoreGraphics
import Foundation
import Vision

/// The deck changer's eyes on the Cards screen (Collection tab, "Found" section): every owned card with its level.
/// Each card is found from its "Level N" label (OCR), its picture is the box above the label, and the picture is
/// matched against the 120 card pictures (data/card-art). `cr-eye collection --fit` measures which part of a card
/// picture shows in the box, from cells whose names are known (the deck), and keeps it in data/collection-fit.json.
enum Collection {
    struct Cell { let level: Int; let label: CGRect
        /// the middle of the card picture: clear of the elixir drop (top left), the New! tag (top right) and the level banner
        /// x from the grid column (an OCR box can include a stray "•" and sit off centre)
        var art: CGRect { let cx = Collection.cols.min { abs($0 - label.midX) < abs($1 - label.midX) }!
            return CGRect(x: cx - 58, y: label.midY - 140, width: 116, height: 112) } }
    struct Fit: Codable { var x: Double, y: Double, w: Double, h: Double, score: Double }
    static let vw = 30, vh = 32

    /// All text on the screen with its box (reference px).
    static func ocrAll(_ f: Frame) -> [(String, CGRect)] {
        let req = VNRecognizeTextRequest(); req.recognitionLevel = .accurate; req.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: f.image).perform([req])
        return (req.results ?? []).compactMap { o in
            guard let s = o.topCandidates(1).first?.string else { return nil }
            let b = o.boundingBox
            return (s, CGRect(x: b.minX * Layout.refW, y: (1 - b.maxY) * Layout.refH, width: b.width * Layout.refW, height: b.height * Layout.refH))
        }
    }

    /// The 4 card columns of the grid (label centres, reference px) and the row spacing.
    static let cols: [CGFloat] = [212, 391, 570, 751]

    static func level(_ text: String) -> Int? {
        // "•Level 3", "Level S", "Level3": keep letters and digits, take what follows "level"
        var w = text.lowercased().filter { $0.isLetter || $0.isNumber }
        guard let r = w.range(of: "level") else { return nil }
        w = String(w[r.upperBound...]).replacingOccurrences(of: "s", with: "5").replacingOccurrences(of: "o", with: "0")
            .replacingOccurrences(of: "l", with: "1").replacingOccurrences(of: "i", with: "1")
        return Int(w)
    }

    /// Owned cards on screen: rows come from the "Level N" labels the OCR finds (above the "Not found" heading:
    /// cards below it are not owned); each row has up to 4 cells at fixed columns; a label the OCR missed is read again
    /// on its own (upscaled). A cell with no readable label is taken as empty (the last row can be short).
    static func cells(_ f: Frame) -> [Cell] {
        let t = ocrAll(f)
        let notFound = t.first { $0.0.lowercased().contains("not found") }?.1.minY ?? .infinity
        let labels = t.compactMap { s, r -> (Int, CGRect)? in level(s).map { ($0, r) } }.filter { $0.1.minY < notFound && $0.1.midY > 260 }
        var rows: [CGFloat] = []
        for (_, r) in labels where !rows.contains(where: { abs($0 - r.midY) < 30 }) { rows.append(r.midY) }
        var out: [Cell] = []
        let sorted = rows.sorted()
        for (ri, y) in sorted.enumerated() {
            // the grid fills left to right: every row but the last is full; the last runs to its rightmost label
            let last = ri == sorted.count - 1 ? (cols.lastIndex { x in labels.contains { abs($0.1.midX - x) < 50 && abs($0.1.midY - y) < 30 } } ?? 0) : 3
            for x in cols.prefix(last + 1) {
                if let hit = labels.first(where: { abs($0.1.midX - x) < 50 && abs($0.1.midY - y) < 30 }) { out.append(Cell(level: hit.0, label: hit.1)); continue }
                let box = CGRect(x: x - 62, y: y - 19, width: 124, height: 38)
                let again = Eye.ocrMany(f, [box, box.insetBy(dx: -14, dy: -8)])
                if ProcessInfo.processInfo.environment["CR_EYE_DEBUG"] != nil { print("  label retry at \(Int(x)),\(Int(y)): \(again)") }
                out.append(Cell(level: level(again[0]) ?? level(again[1]) ?? 0, label: box))   // 0 = level not read
            }
        }
        return out
    }

    static func vec(_ img: CGImage) -> [Float] {
        guard let ctx = CGContext(data: nil, width: vw, height: vh, bitsPerComponent: 8, bytesPerRow: vw * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        ctx.interpolationQuality = .high; ctx.draw(img, in: CGRect(x: 0, y: 0, width: vw, height: vh))
        guard let d = ctx.data else { return [] }
        let p = d.bindMemory(to: UInt8.self, capacity: vw * vh * 4)
        var v = [Float](); v.reserveCapacity(vw * vh * 3)
        for i in 0..<(vw * vh) { for c in 0..<3 { v.append(Float(p[i * 4 + c])) } }
        let m = v.reduce(0, +) / Float(v.count), sd = max(sqrt(v.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Float(v.count)), 1)
        return v.map { ($0 - m) / sd }
    }

    static func artVec(_ art: CGImage, _ f: Fit) -> [Float] {
        let ff = ArtTemplates.Fit(x: f.x, y: f.y, w: f.w, h: f.h, score: 0)
        guard let img = ArtTemplates.render(art, ff, outW: vw * 3, outH: vh * 3, grey: false) else { return [] }
        return vec(img)
    }

    /// Find the art window that best matches the cells whose names are known.
    static func fit(_ known: [(CGImage, String)]) -> Fit {
        let arts = known.compactMap { c, n -> ([Float], CGImage)? in
            guard let k = CardDB.get(n)?.key, let a = ArtTemplates.loadArt(k) else { return nil }; return (vec(c), a) }
        var best = Fit(x: 0, y: 0, w: 150, h: 156, score: .infinity)
        let aspect = 116.0 / 112.0
        for w in stride(from: 70, through: 140, by: 2) {
            let h = Double(w) / aspect
            for x in stride(from: 0, through: 150 - w, by: 2) { for y in stride(from: 0.0, through: max(0, 180 - h), by: 2) {
                let f = Fit(x: Double(x), y: y, w: Double(w), h: h, score: 0)
                let s = arts.map { ArtTemplates.dist($0.0, artVec($0.1, f)) }.reduce(0, +) / Float(max(arts.count, 1))
                if Double(s) < best.score { best = f; best.score = Double(s) }
            } }
        }
        return best
    }

    static var savedFit: Fit? {
        (try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/collection-fit.json"))).flatMap { try? JSONDecoder().decode(Fit.self, from: $0) }
    }

    /// Name every owned card on screen: (name, level, confidence, second guess).
    static func read(_ f: Frame, fit: Fit) -> [(name: String, level: Int, conf: Double, second: String, cell: Cell)] {
        let all = CardDB.all.values.compactMap { r -> (String, [Float])? in ArtTemplates.loadArt(r.key).map { (r.name, artVec($0, fit)) } }
        return cells(f).compactMap { cell in
            guard let c = f.crop(cell.art) else { return nil }
            let v = vec(c)
            let ranked = all.map { ($0.0, ArtTemplates.dist(v, $0.1)) }.sorted { $0.1 < $1.1 }
            let conf = 1 - Double(ranked[0].1 / max(ranked[1].1, 0.0001))
            return (ranked[0].0, cell.level, conf, ranked[1].0, cell)
        }
    }
}
