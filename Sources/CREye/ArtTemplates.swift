import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Card templates made from the 120 public card pictures (data/card-art/<key>.png, 150 x 180), so the EYE can read
/// any card in the hand, not only the 8 we cut by hand. `cr-eye fitart` finds which part of a picture lines up with
/// the hand slot (and the small next-card box), using the cards we already have templates for, then writes
/// templates/art-hand/<Name>/{art,grey}.png and templates/art-next/<Name>/{art,grey}.png.
enum ArtTemplates {
    struct Fit: Codable { var x: Double; var y: Double; var w: Double; var h: Double; var score: Double }

    static func loadArt(_ key: String) -> CGImage? {
        let p = CardDB.dir + "/data/card-art/\(key).png"
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// The picture on the hand panel's blue (its corners are transparent), cropped to the fitted window.
    static func render(_ art: CGImage, _ f: Fit, outW: Int, outH: Int, grey: Bool) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 0.18, green: 0.33, blue: 0.62, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
        ctx.interpolationQuality = .high
        // map the art window (x, y, w, h in art px, y down) onto the whole output
        let sx = Double(outW) / f.w, sy = Double(outH) / f.h
        let dest = CGRect(x: -f.x * sx, y: Double(outH) - (Double(art.height) - f.y) * sy, width: Double(art.width) * sx, height: Double(art.height) * sy)
        ctx.draw(art, in: dest)
        guard var img = ctx.makeImage() else { return nil }
        if grey {   // a card you can't afford: grey and a little darker
            guard let g = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return img }
            g.draw(img, in: CGRect(x: 0, y: 0, width: outW, height: outH))
            g.setFillColor(CGColor(gray: 0, alpha: 0.18)); g.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
            img = g.makeImage() ?? img
        }
        return img
    }

    static func save(_ img: CGImage, _ path: String) {
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }

    static func dist(_ a: [Float], _ b: [Float]) -> Float { var d: Float = 0; for k in 0..<a.count { let e = a[k] - b[k]; d += e * e }; return d / Float(a.count) }

    /// Search the art window that best matches the existing (colour) templates of the known cards.
    static func fit(known: CardTemplates, aspect: Double, wRange: ClosedRange<Int>, label: String) -> Fit {
        var arts: [(CGImage, [[Float]])] = []
        for name in Set(known.items.map(\.name)) where name != "empty" {
            guard let key = CardDB.get(name)?.key, let art = loadArt(key) else { continue }
            arts.append((art, known.items.filter { $0.name == name }.map(\.v)))
        }
        var best = Fit(x: 0, y: 0, w: 150, h: 150 / aspect, score: .infinity)
        for w in stride(from: wRange.lowerBound, through: wRange.upperBound, by: 2) {
            let h = Double(w) / aspect
            guard h <= 180 else { continue }
            for x in stride(from: 0, through: 150 - w, by: 2) {
                for y in stride(from: 0.0, through: 180 - h, by: 2) {
                    let f = Fit(x: Double(x), y: y, w: Double(w), h: h, score: 0)
                    var s: Float = 0
                    for (art, vs) in arts {
                        guard let img = render(art, f, outW: CardTemplates.tw * 3, outH: CardTemplates.th * 3, grey: false) else { continue }
                        let v = CardTemplates.vec(img); s += vs.map { dist(v, $0) }.min() ?? 2
                    }
                    let score = Double(s) / Double(max(arts.count, 1))
                    if score < best.score { best = f; best.score = score }
                }
            }
        }
        print("\(label): art window x \(Int(best.x)) y \(Int(best.y)) w \(Int(best.w)) h \(Int(best.h)), mean distance \(String(format: "%.3f", best.score)) over \(arts.count) cards")
        return best
    }

    /// Fit both boxes and write templates for every card in the table.
    static func build(templateDir: String) {
        let hand = CardTemplates(dir: templateDir + "/hand"), next = CardTemplates(dir: templateDir + "/next")
        let fh = fit(known: hand, aspect: Double(Layout.cards[0].width / Layout.cards[0].height), wRange: 96...150, label: "hand")
        let fn = fit(known: next, aspect: Double(Layout.nextCard.width / Layout.nextCard.height), wRange: 60...150, label: "next")
        var n = 0
        for r in CardDB.all.values {
            guard let art = loadArt(r.key) else { continue }
            for (dir, f, w, h) in [("art-hand", fh, 124, 132), ("art-next", fn, 58, 50)] {
                for grey in [false, true] {
                    if let img = render(art, f, outW: w, outH: h, grey: grey) { save(img, "\(templateDir)/\(dir)/\(r.name)/\(grey ? "grey" : "art").png") }
                }
            }
            n += 1
        }
        if let d = try? JSONEncoder().encode(["hand": fh, "next": fn]) { try? d.write(to: URL(fileURLWithPath: templateDir + "/art-fit.json")) }
        print("templates for \(n) cards -> \(templateDir)/art-hand and art-next")
    }
}
