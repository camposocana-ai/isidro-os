import CoreGraphics
import Foundation
import Vision

/// The menu screens read straight from a RAW device frame (the device's whole screen, any pixel size), not from the
/// 964 x 1448 iPhone reference: on an iPad Clash lays its menus out differently. Boxes and tap spots come from
/// data/menus-ipad.json in device points (measured on the 1032 x 1376 pt iPad, Dec 19 2026) and are scaled to the
/// frame's pixels. Same answers as Menus.read (home with the name, result, reward road, other); mirrorPaused never
/// happens on a device (no iPhone Mirroring). The result and road OK are found by word, not by a fixed spot, because
/// no iPad frame of those screens was recorded yet.
enum MenusDevice {
    struct Profile: Decodable {
        struct Boxes: Decodable {
            let name, trophies, battleText, okBand: [Double]   // x, y, w, h (device points)
            let battleTap, resultTap, roadTap: [Double]         // x, y (device points)
            let okMinHeight: Double
        }
        let device: String
        let size: [Double]          // the screen (points) the boxes were measured on
        let menus: Boxes
    }

    /// What the screen is, plus where to tap on it (device points): Battle on home, the found OK on result / road.
    struct Look { let menu: Menu; let tap: CGPoint?; let trophies: String }

    static var file = CardDB.dir + "/data/menus-ipad.json"
    static let profile: Profile? = (try? Data(contentsOf: URL(fileURLWithPath: file))).flatMap { try? JSONDecoder().decode(Profile.self, from: $0) }
    /// A device with its own menu layout: data/menus-<W>x<H>.json (points; the iPhone 12 Pro Max is menus-428x926.json,
    /// Dec 19 2026), else the iPad's file.
    private static var bySize: [String: Profile?] = [:]
    static func profile(for size: CGSize) -> Profile? {
        let key = "\(Int(size.width.rounded()))x\(Int(size.height.rounded()))"
        if let p = bySize[key] { return p ?? profile }
        let own = (try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/menus-\(key).json"))).flatMap { try? JSONDecoder().decode(Profile.self, from: $0) }
        bySize[key] = own
        return own ?? profile
    }

    static func read(_ raw: Frame, size: CGSize) -> Menu { look(raw, size: size).menu }

    /// `raw`: the device's own screen picture (e.g. a WDA MJPEG frame, before any cut or scale); `size`: that screen in
    /// points (PhoneLink.size). A screen of another shape than the profile, or a landscape frame, reads .other.
    static func look(_ raw: Frame, size: CGSize) -> Look {
        guard let p = profile(for: size), p.size.count == 2, size.width > 0, size.height > 0 else { return Look(menu: .other, tap: nil, trophies: "") }
        let pw = p.size[0], ph = p.size[1]
        let shape = { (a: Double, b: Double) in abs(a / b - 1) < 0.03 }
        guard shape(Double(size.width / size.height), pw / ph), shape(Double(raw.w) / Double(raw.h), pw / ph) else {
            return Look(menu: .other, tap: nil, trophies: "") }
        let kx = Double(raw.w) / pw, ky = Double(raw.h) / ph                         // profile points -> frame pixels
        let dx = Double(size.width) / pw, dy = Double(size.height) / ph              // profile points -> this device's points
        func px(_ r: [Double]) -> CGRect { CGRect(x: r[0] * kx, y: r[1] * ky, width: r[2] * kx, height: r[3] * ky) }
        func dev(_ q: [Double]) -> CGPoint { CGPoint(x: (q[0] * dx).rounded(), y: (q[1] * dy).rounded()) }
        // Eye.ocrMany wants reference rects (it scales them by frame / 964 x 1448): hand it pixel rects in those units
        func ref(_ r: CGRect) -> CGRect {
            let sx = Layout.refW / CGFloat(raw.w), sy = Layout.refH / CGFloat(raw.h)
            return CGRect(x: r.minX * sx, y: r.minY * sy, width: r.width * sx, height: r.height * sy) }
        let m = p.menus
        let fixed = Eye.ocrMany(raw, [ref(px(m.name)), ref(px(m.battleText)), ref(px(m.trophies))])
        if debug { print("  ocr name \"\(fixed[0])\" battle \"\(fixed[1])\" trophies \"\(fixed[2])\"") }
        if fixed[1].lowercased().filter({ !$0.isWhitespace }).contains("battle") {
            return Look(menu: .home(name: fixed[0].lowercased().filter { !$0.isWhitespace }), tap: dev(m.battleTap), trophies: fixed[2]) }
        // result / reward road: a button word exactly "OK" in the bottom band; "Play Again" beside it = result
        let found = words(raw, px(m.okBand))
        if debug { print("  ocr band " + found.map { "\"\($0.0)\"@\(Int($0.1.midX / kx)),\(Int($0.1.midY / ky)) h\(Int($0.1.height / ky))" }.joined(separator: " ")) }
        let oks = found.filter { CardDB.norm($0.0) == "ok" && Double($0.1.height) / ky >= m.okMinHeight }
        guard let ok = oks.max(by: { $0.1.height < $1.1.height }) else { return Look(menu: .other, tap: nil, trophies: "") }
        let at = dev([Double(ok.1.midX) / kx, Double(ok.1.midY) / ky])
        let again = found.contains { CardDB.norm($0.0).contains("play") }
        return Look(menu: again ? .result : .trophyRoad, tap: at, trophies: "")
    }

    static var debug: Bool { ProcessInfo.processInfo.environment["CR_EYE_DEBUG"] == "1" }

    /// Every text line Vision finds in a box of the frame (frame pixels), with its own box in frame pixels.
    static func words(_ f: Frame, _ box: CGRect) -> [(String, CGRect)] {
        let r = box.integral.intersection(CGRect(x: 0, y: 0, width: f.w, height: f.h))
        guard !r.isEmpty, let c = f.image.cropping(to: r) else { return [] }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        req.minimumTextHeight = 0.02
        try? VNImageRequestHandler(cgImage: c).perform([req])
        let cw = CGFloat(c.width), ch = CGFloat(c.height)
        return (req.results ?? []).compactMap { o in
            guard let s = o.topCandidates(1).first?.string else { return nil }
            let b = o.boundingBox                                            // 0-1, origin bottom left
            return (s, CGRect(x: r.minX + b.minX * cw, y: r.minY + (1 - b.maxY) * ch, width: b.width * cw, height: b.height * ch))
        }
    }

    /// `cr-eye menu-device RAW.jpg ... [--size WxH]`: which menu screen each raw device frame shows, and the tap spot
    /// (device points). --size is the screen in points (default: the profile's, 1032x1376). Offline, taps nothing.
    static func cli(_ args: [String]) {
        var size: CGSize? = nil, files: [String] = [], i = 0
        while i < args.count {
            if args[i] == "--size", i + 1 < args.count {
                let v = args[i + 1].lowercased().split(separator: "x").compactMap { Double($0) }
                if v.count == 2 { size = CGSize(width: v[0], height: v[1]) }
                i += 2; continue }
            files.append(args[i]); i += 1
        }
        guard let p = profile else { print("no profile: \(file) missing or unreadable"); return }
        guard !files.isEmpty else { print("usage: cr-eye menu-device RAW.jpg ... [--size WxH]   (profile: \(p.device))"); return }
        let sz = size ?? CGSize(width: p.size[0], height: p.size[1])
        for a in files {
            guard let f = Frame.load(a) else { print(a.split(separator: "/").last!, "unreadable"); continue }
            let t0 = Date(); let l = look(f, size: sz)
            let tap = l.tap.map { " tap (\(Int($0.x)), \(Int($0.y)))" } ?? ""
            let acct = { () -> String in if case .home(let n) = l.menu { return Account.current.match(n).map { " account \($0)" } ?? " NOT an allowed account" }; return "" }()
            print(a.split(separator: "/").last!, l.menu, tap + acct + (l.trophies.isEmpty ? "" : " trophies \(l.trophies)"),
                  String(format: "%.0fms", Date().timeIntervalSince(t0) * 1000))
        }
    }
}
