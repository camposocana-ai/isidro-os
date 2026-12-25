import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

/// Live capture of the iPhone Mirroring window with ScreenCaptureKit. View only: it never sends input.
final class WindowCapture: NSObject, SCStreamOutput {
    static let bundle = "com.apple.ScreenContinuity"
    private var stream: SCStream?
    private let q = DispatchQueue(label: "cr-eye.capture")
    private var latest: CGImage?
    private let lock = NSLock()
    private(set) var frames = 0

    func start(fps: Int) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let win = content.windows.first(where: { $0.owningApplication?.bundleIdentifier == WindowCapture.bundle && $0.frame.width > 200 })
        else { throw NSError(domain: "cr-eye", code: 1, userInfo: [NSLocalizedDescriptionKey: "iPhone Mirroring window not found (open it, phone connected)"]) }
        let filter = SCContentFilter(desktopIndependentWindow: win)
        let cfg = SCStreamConfiguration()
        cfg.width = Int(win.frame.width * 2); cfg.height = Int(win.frame.height * 2)
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.showsCursor = false
        cfg.queueDepth = 3
        let s = SCStream(filter: filter, configuration: cfg, delegate: nil)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: q)
        try await s.startCapture()
        stream = s
    }

    func stop() async { try? await stream?.stopCapture() }

    /// Newest frame (nil until the first arrives). Each frame is handed out once.
    func take() -> CGImage? { lock.lock(); defer { latest = nil; lock.unlock() }; return latest }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid,
              let att = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = att.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        guard let base = CVPixelBufferGetBaseAddress(pb),
              let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let img = ctx.makeImage() else { return }
        lock.lock(); latest = img; frames += 1; lock.unlock()
    }
}

/// Writes each battle as matches/<stamp>.jsonl (one line per frame: state + suggestion),
/// plus a half-size JPEG every second under matches/<stamp>/ for a later troop detector.
final class MatchLog {
    let dir: String
    private var fh: FileHandle?
    private(set) var current: String?
    private var lastPic = -10.0
    private var lastFull = -10.0      // full-size PNG every 5 s, for checking the EYE by hand
    private var lines = 0

    init(dir: String) { self.dir = dir; try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }

    func begin() {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let stamp = f.string(from: Date())
        current = stamp
        let path = "\(dir)/\(stamp).jsonl"
        FileManager.default.createFile(atPath: path, contents: nil)
        try? FileManager.default.createDirectory(atPath: "\(dir)/\(stamp)", withIntermediateDirectories: true)
        fh = FileHandle(forWritingAtPath: path); lines = 0; lastPic = -10; lastFull = -10
    }

    func write(_ s: GameState, _ g: Suggestion, frame: Frame?, enemy: EnemyRead? = nil) {
        guard let fh, let current else { return }
        struct Line: Codable { let state: GameState; let suggestion: Suggestion; let enemy: EnemyRead? }
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        if var d = try? enc.encode(Line(state: s, suggestion: g, enemy: enemy)) { d.append(0x0A); fh.write(d); lines += 1 }
        if let frame, s.t - lastFull >= 5 { lastFull = s.t; frame.save(String(format: "%@/%@/full_t%06.1f.png", dir, current, s.t)) }
        if let frame, s.t - lastPic >= 1 { lastPic = s.t; frame.save(String(format: "%@/%@/t%06.1f.jpg", dir, current, s.t), scale: 0.6, jpeg: true) }
    }

    func end() -> String? {
        try? fh?.close(); fh = nil
        defer { current = nil }
        return current.map { "\(dir)/\($0).jsonl (\(lines) lines)" }
    }
}


/// What the BRAIN thinks of the enemy at this frame, written into every match-log line (Isidro, Dec 19 2026: "data
/// gather by clash hands should include enemy elexir readings etc, so we can learn and adapt"). elixir = its running
/// guess of their elixir; drops = the enemy plays it counted since the last line (time, card if named, cost, and the
/// guess just before), so tools/match-patterns.py can line the guess up with what they really played.
struct EnemyDrop: Codable { let t: Double; let card: String?; let cost: Int; let before: Double }
struct EnemyRead: Codable { let elixir: Double; let drops: [EnemyDrop] }
