import Foundation
import CoreGraphics
import ImageIO
import Vision
import UniformTypeIdentifiers

/// Augmentations that make our (blue) units look like enemies (red), and generic jitter.
enum Aug {
    static func load(_ path: String) -> CGImage? {
        guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(s, 0, nil)
    }
    static func rgba(_ img: CGImage, w: Int? = nil, h: Int? = nil, flip: Bool = false, zoom: CGFloat = 1, dy: CGFloat = 0) -> (buf: [UInt8], w: Int, h: Int) {
        let W = w ?? img.width, H = h ?? img.height
        var buf = [UInt8](repeating: 0, count: W * H * 4)
        let ctx = CGContext(data: &buf, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .high
        if flip { ctx.translateBy(x: CGFloat(W), y: 0); ctx.scaleBy(x: -1, y: 1) }
        let dw = CGFloat(W) * zoom, dh = CGFloat(H) * zoom
        ctx.draw(img, in: CGRect(x: (CGFloat(W) - dw) / 2, y: (CGFloat(H) - dh) / 2 - dy, width: dw, height: dh))
        return (buf, W, H)
    }
    static func image(_ b: [UInt8], _ w: Int, _ h: Int) -> CGImage {
        var b = b
        let ctx = CGContext(data: &b, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }
    /// Team colour swap: blue pixels (hue 190-250, saturated) turn red (hue ~350) with the same saturation and value.
    static func redTeam(_ b: inout [UInt8]) {
        for i in stride(from: 0, to: b.count, by: 4) {
            let r = Double(b[i]) / 255, g = Double(b[i + 1]) / 255, bl = Double(b[i + 2]) / 255
            let mx = max(r, g, bl), mn = min(r, g, bl), d = mx - mn
            guard mx > 0.3, d / mx > 0.35, mx == bl else { continue }
            var hue = 60 * ((r - g) / d + 4); if hue < 0 { hue += 360 }
            guard hue >= 188 && hue <= 252 else { continue }
            // map hue 190-250 -> 340-360 (crimson to red), keep s and v
            let nh = 345 + (hue - 220) / 3
            let s = d / mx, v = mx
            let c = v * s, hp = (nh.truncatingRemainder(dividingBy: 360)) / 60, x = c * (1 - abs(hp.truncatingRemainder(dividingBy: 2) - 1)), m = v - c
            var (rr, gg, bb): (Double, Double, Double)
            switch Int(hp) { case 0: (rr, gg, bb) = (c, x, 0); case 1: (rr, gg, bb) = (x, c, 0); case 2: (rr, gg, bb) = (0, c, x)
            case 3: (rr, gg, bb) = (0, x, c); case 4: (rr, gg, bb) = (x, 0, c); default: (rr, gg, bb) = (c, 0, x) }
            b[i] = UInt8(min(255, (rr + m) * 255)); b[i + 1] = UInt8(min(255, (gg + m) * 255)); b[i + 2] = UInt8(min(255, (bb + m) * 255))
        }
    }
    static func bright(_ b: inout [UInt8], _ k: Double) {
        for i in 0..<b.count where i % 4 != 3 { b[i] = UInt8(max(0, min(255, Double(b[i]) * k))) }
    }
    /// variants: "o" original, "f" flip, "r" red team, "rf" red+flip, "j" jitter (zoom 0.9 + brighter), "k" (zoom 1.1 + darker, shifted)
    static func small(_ img: CGImage) -> CGImage {
        let w = max(1, Int((Double(img.width) * 0.6).rounded())), h = max(1, Int((Double(img.height) * 0.6).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return img }
        ctx.interpolationQuality = .medium; ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let sm = ctx.makeImage() else { return img }
        let d = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(d as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return sm }
        CGImageDestinationAddImage(dst, sm, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary); CGImageDestinationFinalize(dst)
        guard let src = CGImageSourceCreateWithData(d as CFData, nil), let out = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return sm }
        return out
    }

    static func variant(_ img: CGImage, _ v: String) -> CGImage {
        switch v {
        case "o": return img
        // "s": what a saved match frame does to a crop (0.6 scale + JPEG 0.7, like Frame.save); "rs": the same on the red-team colours
        case "s": return small(img)
        case "rs": var (b, w, h) = rgba(img); redTeam(&b); return small(image(b, w, h))
        case "f": let (b, w, h) = rgba(img, flip: true); return image(b, w, h)
        case "r": var (b, w, h) = rgba(img); redTeam(&b); return image(b, w, h)
        case "rf": var (b, w, h) = rgba(img, flip: true); redTeam(&b); return image(b, w, h)
        case "rj": var (b, w, h) = rgba(img, zoom: 1.08, dy: 8); redTeam(&b); bright(&b, 1.12); return image(b, w, h)
        case "j": var (b, w, h) = rgba(img, zoom: 1.08, dy: 8); bright(&b, 1.12); return image(b, w, h)
        case "k": var (b, w, h) = rgba(img, flip: true, zoom: 1.12, dy: -8); bright(&b, 0.88); return image(b, w, h)
        default: return img
        }
    }
}
