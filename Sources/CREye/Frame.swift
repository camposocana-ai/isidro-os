import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One captured frame as an RGBA8 buffer (top-left origin), plus the CGImage for OCR crops.
final class Frame {
    let image: CGImage
    let w: Int, h: Int
    private(set) var px: [UInt8]

    init(_ image: CGImage) {
        self.image = image
        w = image.width; h = image.height
        px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
    }

    static func load(_ path: String) -> Frame? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return Frame(img)
    }

    @inline(__always) func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let i = (min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)) * 4
        return (Int(px[i]), Int(px[i + 1]), Int(px[i + 2]))
    }

    /// Point of the reference layout -> pixel of this frame.
    @inline(__always) func p(_ x: CGFloat, _ y: CGFloat) -> (Int, Int) {
        (Int(x * CGFloat(w) / Layout.refW), Int(y * CGFloat(h) / Layout.refH))
    }

    func crop(_ ref: CGRect) -> CGImage? { image.cropping(to: Layout.scaled(ref, w: w, h: h)) }

    func save(_ path: String, scale: CGFloat = 1, jpeg: Bool = false) {
        var img = image
        if scale != 1 {
            let nw = Int(CGFloat(w) * scale), nh = Int(CGFloat(h) * scale)
            if let ctx = CGContext(data: nil, width: nw, height: nh, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.interpolationQuality = .medium
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: nw, height: nh))
                if let s = ctx.makeImage() { img = s }
            }
        }
        Frame.write(img, to: path, jpeg: jpeg)
    }

    static func write(_ img: CGImage, to path: String, jpeg: Bool = false) {
        let type = (jpeg ? UTType.jpeg : UTType.png).identifier as CFString
        guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, type, 1, nil) else { return }
        CGImageDestinationAddImage(d, img, jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary : nil)
        CGImageDestinationFinalize(d)
    }
}
