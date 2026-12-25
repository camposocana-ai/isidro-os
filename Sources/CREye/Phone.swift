import CoreGraphics
import Foundation
import ImageIO

/// Where frames come from: the iPhone Mirroring window (WindowCapture) or a phone at home (PhoneStream).
protocol FrameSource: AnyObject {
    func start(fps: Int) async throws
    func stop() async
    func take() -> CGImage?
    var frames: Int { get }
}
#if os(macOS)
extension WindowCapture: FrameSource {}
#endif

/// One piece of a device's map: the reference rect `ref` (px of the 964 x 1448 reference frame) shows the device
/// screen rect `src` (screen points). Both are [x, y, w, h], top-left origin.
struct MapPiece {
    var name: String
    var ref: CGRect
    var src: CGRect
    /// Reference px -> device points (this piece's scale, also used outside the rect when no piece contains a point).
    func toDevice(_ p: CGPoint) -> CGPoint {
        CGPoint(x: src.minX + (p.x - ref.minX) * src.width / ref.width, y: src.minY + (p.y - ref.minY) * src.height / ref.height)
    }
}

/// How a device's screen becomes the reference frame. Clash lays the HUD out differently on a screen of another shape
/// (the iPad: the arena ~1.03x, the hand bar ~1.04x and lower, the timer and trophies in other corners), so a device can
/// have several pieces, pasted in order (a later piece covers an earlier one). data/phone-profile.json:
///   {"region": [x, y, w, h],                                   // old single region, fractions of the screen (any device)
///    "1032x1376": {"pieces": [{"name": "arena", "ref": [x, y, w, h], "src": [x, y, w, h]}, ...]}}   // per screen size (points)
/// No profile for the size = a map DERIVED from the mapped size closest in shape (derive(size:from:), key "auto-..."), so
/// the bot reads and plays on any screen; only with no usable map at all the old "region" (whole screen) as one piece.
/// (Isidro, Dec 19 2026: "Allow for the bot to tell screen sizes".)
struct PhoneProfile {
    var pieces: [MapPiece]
    var key: String                         // which entry of the file was used, for the log

    /// CR_EYE_PROFILE=/some/file.json reads another map file (tests: a copy with one size left out, to check derive()).
    static let path = ProcessInfo.processInfo.environment["CR_EYE_PROFILE"] ?? (CardDB.dir + "/data/phone-profile.json")
    static func sizeKey(_ s: CGSize) -> String { "\(Int(s.width.rounded()))x\(Int(s.height.rounded()))" }

    /// One piece: the whole reference frame shows `region` (fractions [x, y, w, h]) of the screen.
    static func region(_ r: [Double], size: CGSize) -> PhoneProfile {
        PhoneProfile(pieces: [MapPiece(name: "region", ref: CGRect(x: 0, y: 0, width: Layout.refW, height: Layout.refH),
                                       src: CGRect(x: r[0] * size.width, y: r[1] * size.height, width: r[2] * size.width, height: r[3] * size.height))],
                     key: "region \(r)")
    }

    static func load(size: CGSize) -> PhoneProfile {
        let j = (try? Data(contentsOf: URL(fileURLWithPath: path))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let key = sizeKey(size)
        if let dev = j[key] as? [String: Any] {
            let ps = pieces(dev)
            if !ps.isEmpty { return PhoneProfile(pieces: ps, key: key) }
            if let r = dev["region"] as? [Double], r.count == 4 { return region(r, size: size) }
        }
        if let auto = derive(size: size, from: j) { return auto }
        if let r = j["region"] as? [Double], r.count == 4 { return region(r, size: size) }
        return region([0, 0, 1, 1], size: size)
    }

    /// The pieces of one size's entry in the map file (empty when it has none).
    static func pieces(_ dev: [String: Any]?) -> [MapPiece] {
        func rect(_ v: Any?) -> CGRect? {
            guard let a = v as? [Double], a.count == 4, a[2] > 0, a[3] > 0 else { return nil }
            return CGRect(x: a[0], y: a[1], width: a[2], height: a[3])
        }
        return ((dev?["pieces"] as? [[String: Any]]) ?? []).enumerated().compactMap { i, p -> MapPiece? in
            guard let r = rect(p["ref"]), let s = rect(p["src"]) else { return nil }
            return MapPiece(name: p["name"] as? String ?? "piece \(i)", ref: r, src: s)
        }
    }

    /// A screen size with no map of its own: take the mapped size ("WxH" key with pieces) of the same orientation
    /// (portrait / landscape) whose shape (width / height) is closest, and scale its whole layout uniformly by
    /// min(W/W0, H/H0), the game area's centre kept at the same fraction of the screen (Clash fits its board to the
    /// tighter side and centres it). Key "auto-WxH from W0xH0". Checked Dec 19 2026: 1080x1536 derived from 1080x1572
    /// alone is within 15 px of its fitted map at every corner (a tile is ~35 px). nil when no map fits.
    static func derive(size: CGSize, from j: [String: Any]) -> PhoneProfile? {
        let W = Double(size.width), H = Double(size.height)
        guard W > 0, H > 0 else { return nil }
        let portrait = H >= W, shape = W / H
        var best: (d: Double, k: String, w: Double, h: Double, ps: [MapPiece])?
        for (k, v) in j {
            let wh = k.split(separator: "x")
            guard wh.count == 2, let w0 = Double(wh[0]), let h0 = Double(wh[1]), w0 > 0, h0 > 0, (h0 >= w0) == portrait else { continue }
            let ps = pieces(v as? [String: Any]); guard !ps.isEmpty else { continue }
            let d = abs(log((w0 / h0) / shape))
            if let b = best, d > b.d || (d == b.d && k > b.k) { continue }      // ties: the same pick every time
            best = (d, k, w0, h0, ps)
        }
        guard let b = best else { return nil }
        let s = min(W / b.w, H / b.h)
        let all = b.ps.dropFirst().reduce(b.ps[0].src) { $0.union($1.src) }            // the game area on the old screen
        let c = CGPoint(x: all.midX, y: all.midY), c2 = CGPoint(x: all.midX * W / b.w, y: all.midY * H / b.h)
        let moved = b.ps.map { p -> MapPiece in
            var q = p
            q.src = CGRect(x: c2.x + (p.src.minX - c.x) * s, y: c2.y + (p.src.minY - c.y) * s,
                           width: p.src.width * s, height: p.src.height * s)
            return q
        }
        return PhoneProfile(pieces: moved, key: "auto-\(sizeKey(size)) from \(b.k)")
    }

    /// Reference px -> device points, through the LAST piece that contains the point (the one on top), so a drag from a
    /// hand slot to the arena starts on the card and ends on the right tile. Outside every piece: the nearest piece.
    func toDevice(_ p: CGPoint) -> CGPoint {
        if let pc = pieces.last(where: { $0.ref.contains(p) }) { return pc.toDevice(p) }
        func dist(_ r: CGRect) -> CGFloat { hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY)) }
        guard let pc = pieces.min(by: { dist($0.ref) < dist($1.ref) }) else { return p }
        return pc.toDevice(p)
    }

    /// Compose one device frame into the 964 x 1448 reference frame. `size` = the screen in points (the frame may come in
    /// another pixel size). Parts of the reference no piece covers stay black.
    func compose(_ img: CGImage, size: CGSize) -> CGImage? {
        let W = CGFloat(img.width), H = CGFloat(img.height), RH = Layout.refH
        let px = W / size.width, py = H / size.height          // points -> image pixels
        guard let ctx = CGContext(data: nil, width: Int(Layout.refW), height: Int(RH), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: Layout.refW, height: RH))
        for pc in pieces {
            let s = CGRect(x: pc.src.minX * px, y: pc.src.minY * py, width: pc.src.width * px, height: pc.src.height * py)
            let kx = pc.ref.width / s.width, ky = pc.ref.height / s.height
            // CoreGraphics draws bottom-up: flip the top-left rects
            let top = pc.ref.minY - s.minY * ky
            let dest = CGRect(x: pc.ref.minX - s.minX * kx, y: RH - (top + H * ky), width: W * kx, height: H * ky)
            ctx.saveGState()
            ctx.clip(to: CGRect(x: pc.ref.minX, y: RH - pc.ref.maxY, width: pc.ref.width, height: pc.ref.height))
            ctx.draw(img, in: dest)
            ctx.restoreGState()
        }
        return ctx.makeImage()
    }
}

/// The Clash Finger board (esp32-finger, Flipper Wi-Fi Dev Board in the iPad's USB-C port): a USB pointer that taps
/// and drags at exact spots, ~38 ms a tap, instead of WebDriverAgent's touches (Clash reacts to those 2-5 s late).
/// Commands go by UDP to port 4210: "AT x y" tap, "AD x1 y1 x2 y2 ms" drag, x/y = 0..32767 across/down the screen.
/// Protocol v4 (Dec 20 2026): with a key for the board (FingerKey) every packet is signed; a keyed board takes nothing else.
/// OFF unless asked for: CR_EYE_BOARD=on (or =host) turns it on. Dec 20 2026: the board lives in Isidro's Duo (Clash
/// Pilot drives it from the phone); a Mac run that found it by ping sent the iPhone 12's drags to the Duo instead.
/// (Isidro, Dec 19 2026: "then let our bot run a match using the board as the mouse".)
enum Board {
    static let host: String? = {
        let e = ProcessInfo.processInfo.environment["CR_EYE_BOARD"]
        guard let e, e != "off", !e.isEmpty else { return nil }
        let name = e == "on" ? "clash-finger.local" : e
        let h = numeric(name) ?? name   // look the name up ONCE (mDNS costs ~0.3 s a time)
        return send("P", to: h, wait: 1.0)?.hasPrefix("OK finger") == true ? h : nil
    }()
    /// "clash-finger.local" -> "192.168.x.y", so each play skips the name lookup.
    static func numeric(_ name: String) -> String? {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_DGRAM, ai_protocol: 0, ai_addrlen: 0,
                             ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, &hints, &res) == 0, let a = res else { return nil }
        defer { freeaddrinfo(res) }
        var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(a.pointee.ai_addr, a.pointee.ai_addrlen, &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
        return String(cString: buf)
    }
    static var on: Bool { host != nil }
    /// One command, its reply (nil when the board did not answer in time).
    @discardableResult static func send(_ c: String, to h: String? = nil, wait: Double = 1.5) -> String? {
        guard let target = h ?? host else { return nil }
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_DGRAM, ai_protocol: 0, ai_addrlen: 0,
                             ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(target, "4210", &hints, &res) == 0, let a = res else { return nil }
        defer { freeaddrinfo(res) }
        let fd = socket(AF_INET, SOCK_DGRAM, 0); guard fd >= 0 else { return nil }
        defer { close(fd) }
        var tv = timeval(tv_sec: Int(wait), tv_usec: Int32((wait - Double(Int(wait))) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let bytes = Array(FingerAuth.wire(c).utf8)   // v4: signed with the board's key when we have one (FingerAuth.swift)
        guard sendto(fd, bytes, bytes.count, 0, a.pointee.ai_addr, a.pointee.ai_addrlen) == bytes.count else { return nil }
        var buf = [UInt8](repeating: 0, count: 256)
        let n = recv(fd, &buf, buf.count, 0)
        let r = n > 0 ? String(decoding: buf[0..<n], as: UTF8.self) : nil
        if r?.hasPrefix("ERR auth") == true { FingerKey.reload() }   // key changed in Settings or on disk: read it again
        return r
    }
    /// Self-calibration (tools/placement.py --update, run after every match by auto-tune): per arena area, how far to
    /// shift a board drag's drop point so the unit lands where Brain aimed. Areas match placement.py's area().
    static let aim: [String: (Double, Double)] = {
        let f = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        var dirs = [URL(fileURLWithPath: FileManager.default.currentDirectoryPath)]
        dirs.append(URL(fileURLWithPath: CardDB.dir))   // Clash Pilot: the app's crhome copy (Dec 21 2026: the phone never found it)
        dirs.append(URL(fileURLWithPath: NSHomeDirectory() + "/Desktop/cr-eye")); _ = f
        for d in dirs {
            let u = d.appendingPathComponent("data/aim-correction.json")
            if let data = try? Data(contentsOf: u), let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let a = j["areas"] as? [String: [String: Double]] {
                return a.mapValues { ($0["dx"] ?? 0, $0["dy"] ?? 0) }
            }
        }
        return [:]
    }()
    static func corrected(_ p: CGPoint) -> CGPoint {
        let key = (p.x < 482 ? "L" : "R") + (p.y >= 960 ? "0" : p.y >= 800 ? "1" : "2")
        guard let c = aim[key] else { return p }
        return CGPoint(x: p.x + c.0, y: p.y + c.1)
    }
    /// A screen point of the device -> the board's 0..32767 scale.
    static func scale(_ x: Double, _ y: Double, _ size: CGSize) -> (Int, Int) {
        (Int((x / Double(size.width) * 32767).rounded()), Int((y / Double(size.height) * 32767).rounded()))
    }
}


/// The home-phone path: an iPhone at home driven through iPhone Mirror 2's engine (~/.claude/bin/phone-mirror-server.py,
/// WebDriverAgent on the phone). Frames come from WDA's MJPEG stream; touches go to the server's /touch, which refuses
/// them while Mirror 2's Control is off. Works with the phone unlocked and never borrows the Mac's pointer.
final class PhoneLink {
    static var shared: PhoneLink?
    let base: String                       // e.g. http://localhost:8796
    var size = CGSize(width: 440, height: 956)   // screen points, from /size
    /// How this screen maps onto the reference layout (964 x 1448, iPhone Mirroring of the iPhone Duo): the pieces for
    /// this screen size from data/phone-profile.json, else its old single `region` (whole screen when there is none),
    /// because a device of another shape lays Clash out differently.
    var profile: PhoneProfile

    init(base: String) {
        self.base = base.hasSuffix("/") ? String(base.dropLast()) : base
        profile = PhoneProfile.region([0, 0, 1, 1], size: size)
        if let d = get("/size"), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Double],
           let w = j["width"], let h = j["height"] { size = CGSize(width: w, height: h) }
        profile = PhoneProfile.load(size: size)
    }

    func get(_ path: String, timeout: Double = 4) -> Data? {
        var r = URLRequest(url: URL(string: base + path)!); r.timeoutInterval = timeout
        return sync(r)
    }
    @discardableResult func post(_ path: String, _ body: Any, timeout: Double = 4) -> Bool {
        var r = URLRequest(url: URL(string: base + path)!); r.httpMethod = "POST"; r.timeoutInterval = timeout
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return sync(r) != nil
    }
    private func sync(_ r: URLRequest) -> Data? {
        let sem = DispatchSemaphore(value: 0); var out: Data?
        URLSession.shared.dataTask(with: r) { d, resp, _ in
            if (resp as? HTTPURLResponse)?.statusCode == 200 { out = d ?? Data() }; sem.signal() }.resume()
        _ = sem.wait(timeout: .now() + r.timeoutInterval + 1); return out
    }

    var health: [String: Any] { self.get("/health").flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:] }
    var controlOn: Bool { health["control"] as? Bool ?? false }

    /// Reference pixel -> phone screen point (through the piece on top at that point), kept on the screen.
    func point(_ p: CGPoint) -> [Double] {
        let d = profile.toDevice(p)
        return [Double(min(max(d.x, 0), size.width - 1)).rounded(), Double(min(max(d.y, 0), size.height - 1)).rounded()]
    }

    func tap(_ x: CGFloat, _ y: CGFloat) -> Bool {
        let p = point(CGPoint(x: x, y: y))
        if Board.on { let b = Board.scale(p[0], p[1], size); return Board.send("AT \(b.0) \(b.1)")?.hasPrefix("OK") == true }
        return post("/touch", ["fingers": [[[p[0], p[1], 0], [p[0], p[1], 60]]]])
    }
    /// A tap at a screen point of the device itself (MenusDevice's spots), not a reference pixel: no profile mapping.
    func tapDevice(_ q: CGPoint) -> Bool {
        let x = Double(min(max(q.x, 0), size.width - 1)).rounded(), y = Double(min(max(q.y, 0), size.height - 1)).rounded()
        if Board.on { let b = Board.scale(x, y, size); return Board.send("AT \(b.0) \(b.1)")?.hasPrefix("OK") == true }
        return post("/touch", ["fingers": [[[x, y, 0], [x, y, 60]]]])
    }

    /// Same finger path as the pointer drag: press, lift, glide (eased), hold still, release.
    /// Fast drag (Isidro, Dec 19 2026: "improve reaction time ... respond to that card placement in half a second",
    /// "Yes, try faster drag"): ~125 ms of gesture instead of ~221 ms. If Clash misses a fast drag (the card stays in
    /// its slot), Hands switches back to the slow one for the rest of this run (`fastDrag = false`).
    static var fastDrag = ProcessInfo.processInfo.environment["CR_EYE_SLOW_DRAG"] == nil
    /// Set once a fast drag was missed in this run: it stays slow whatever the account's tuning says.
    static var fastDragMissed = false
    /// The drag speed for the account in play: fast unless its tuning (data/tuning.json slowDrag), CR_EYE_SLOW_DRAG or a
    /// missed fast drag in this run says slow.
    static func useTuning(slowDrag: Bool) {
        fastDrag = !slowDrag && !fastDragMissed && ProcessInfo.processInfo.environment["CR_EYE_SLOW_DRAG"] == nil
    }
    private(set) var lastDragSeconds = 0.0
    func drag(from a: CGPoint, to b: CGPoint) -> Bool {
        if Board.on {   // the board: press on the card, slide to the spot, release (Dart Goblin test: 200 ms landed right)
            let p = point(a), q = point(Board.corrected(b)), s0 = Board.scale(p[0], p[1], size), s1 = Board.scale(q[0], q[1], size)
            let t0 = Date()
            let ok = Board.send("AD \(s0.0) \(s0.1) \(s1.0) \(s1.1) \(PhoneLink.fastDrag ? 150 : 220)")?.hasPrefix("OK") == true
            lastDragSeconds = Date().timeIntervalSince(t0)
            return ok
        }
        var path: [[Double]] = [], t = 0.0
        func add(_ q: CGPoint, _ dt: Double) { t += dt; let p = point(q); path.append([p[0], p[1], t]) }
        let fast = PhoneLink.fastDrag
        add(a, 0); add(a, fast ? 30 : 45)
        let lift = CGPoint(x: a.x, y: a.y - 60); add(lift, fast ? 10 : 16)
        let steps = fast ? 6 : 10
        for i in 1...steps { let k = Double(i) / Double(steps), f = (1 - cos(Double.pi * k)) / 2
            add(CGPoint(x: lift.x + (b.x - lift.x) * f, y: lift.y + (b.y - lift.y) * f), fast ? 10 : 12) }
        add(b, fast ? 25 : 40)
        let t0 = Date()
        let ok = post("/touch", ["fingers": [path]])
        lastDragSeconds = Date().timeIntervalSince(t0)
        return ok
    }

    /// WDA's MJPEG address, from the server (it knows which of cable / Wi-Fi / localhost really sends frames).
    func mjpegURL() -> URL? {
        if let d = get("/mjpeg", timeout: 6), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let s = j["url"] as? String {
            return URL(string: s) }
        // a server started before /mjpeg existed: its viewer page carries the same address
        guard let d = get("/bare", timeout: 6), let page = String(data: d, encoding: .utf8),
              let r = page.range(of: #"http://[A-Za-z0-9.\-]+:9100[^"' ]*"#, options: .regularExpression) else { return nil }
        return URL(string: String(page[r]))
    }
}

/// Reads WDA's MJPEG stream and hands out the newest frame, cut to the reference region and scaled to 964 x 1448.
final class PhoneStream: NSObject, FrameSource, URLSessionDataDelegate {
    let link: PhoneLink
    private var session: URLSession?
    private var buf = Data()
    private var latest: CGImage?
    private var latestRaw: CGImage?        // the device's own picture behind `latest` (for MenusDevice)
    private let lock = NSLock()
    private(set) var frames = 0
    private var minGap = 0.15, lastDecode = 0.0

    init(_ link: PhoneLink) { self.link = link }

    func start(fps: Int) async throws {
        minGap = 1 / Double(max(fps, 1))
        guard link.controlOn else { throw NSError(domain: "cr-eye", code: 2, userInfo: [NSLocalizedDescriptionKey: "Control is off in iPhone Mirror 2 for this phone (turn it on, phone unlocked)"]) }
        guard let url = link.mjpegURL() else { throw NSError(domain: "cr-eye", code: 3, userInfo: [NSLocalizedDescriptionKey: "the phone sends no picture (no MJPEG stream)"]) }
        let q = OperationQueue(); q.maxConcurrentOperationCount = 1
        let s = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: q); session = s
        s.dataTask(with: url).resume()
        for _ in 0..<60 { if frames > 0 { return }; try await Task.sleep(nanoseconds: 100_000_000) }
        throw NSError(domain: "cr-eye", code: 4, userInfo: [NSLocalizedDescriptionKey: "no frame from the phone in 6 s"])
    }
    func stop() async { session?.invalidateAndCancel() }
    func take() -> CGImage? { lock.lock(); defer { latest = nil; lock.unlock() }; return latest }
    /// The raw device frame of the newest picture (kept after take()).
    func raw() -> CGImage? { lock.lock(); defer { lock.unlock() }; return latestRaw }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        buf.append(data)
        var newest: Data?
        while let soi = buf.range(of: Data([0xFF, 0xD8])), let eoi = buf.range(of: Data([0xFF, 0xD9]), in: soi.upperBound..<buf.endIndex) {
            newest = buf.subdata(in: soi.lowerBound..<eoi.upperBound)
            buf.removeSubrange(buf.startIndex..<eoi.upperBound)
        }
        if buf.count > 4_000_000 { buf.removeAll() }
        let now = Date().timeIntervalSince1970
        guard let jpg = newest, now - lastDecode >= minGap,
              let src = CGImageSourceCreateWithData(jpg as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let out = PhoneStream.toReference(img, link.profile, size: link.size) else { return }
        lastDecode = now
        lock.lock(); latest = out; latestRaw = img; frames += 1; lock.unlock()
    }

    /// The device frame as the 964 x 1448 reference frame: every piece of the profile pasted in order.
    static func toReference(_ img: CGImage, _ p: PhoneProfile, size: CGSize) -> CGImage? { p.compose(img, size: size) }
}
