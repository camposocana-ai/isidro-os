// window-grab.swift : capture ONE window (by CGWindowID) with ScreenCaptureKit and write JPEG frames, without bringing
// anything to the front (works while the window sits behind other apps). Made Dec 20 2026 for tools/youtube-watch.py
// (Isidro: "can we find youtube videos too? on safari?"): it films our own Safari window playing a YouTube video.
// View only: it never sends input.
//
//   window-grab WINDOWID OUTDIR [--fps 12] [--rect x,y,w,h (window points)] [--height 1600] [--quality 0.8]
//               [--seconds N] [--stop FILE]
// Frames: OUTDIR/f<unix time, 3 decimals>.jpg . Stops after --seconds, when FILE exists, or on SIGTERM.
// Prints one line per second: "fps N" (frames written that second).
// Build: swiftc -O tools/window-grab.swift -o <scratch>/window-grab
import Foundation
import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

var args = Array(CommandLine.arguments.dropFirst())
func opt(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]; args.removeSubrange(i...(i + 1)); return v
}
let fps = Double(opt("--fps") ?? "12") ?? 12
let rectS = opt("--rect")
let outH = Int(opt("--height") ?? "0") ?? 0
let quality = Double(opt("--quality") ?? "0.8") ?? 0.8
let seconds = Double(opt("--seconds") ?? "0") ?? 0
let stopFile = opt("--stop")
guard args.count >= 2, let wid = UInt32(args[0]) else {
    FileHandle.standardError.write("usage: window-grab WINDOWID OUTDIR [--fps N] [--rect x,y,w,h] [--height H] [--seconds S] [--stop FILE]\n".data(using: .utf8)!)
    exit(2)
}
let outDir = args[1]
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

final class Grab: NSObject, SCStreamOutput, SCStreamDelegate {
    let q = DispatchQueue(label: "grab")
    let wq = DispatchQueue(label: "write", qos: .utility)
    var t0 = CFAbsoluteTimeGetCurrent()
    var written = 0, pending = 0
    var stream: SCStream?
    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid,
              let att = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = att.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        guard let base = CVPixelBufferGetBaseAddress(pb),
              let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let img = ctx.makeImage() else { CVPixelBufferUnlockBaseAddress(pb, .readOnly); return }
        CVPixelBufferUnlockBaseAddress(pb, .readOnly)
        let t = Date().timeIntervalSince1970   // wall clock (the same clock as the page's Date.now())
        if pending > 6 { return }   // the disk is behind: drop rather than pile up
        pending += 1
        wq.async {
            let path = String(format: "%@/f%.3f.jpg", outDir, t)
            if let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path + ".tmp") as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
                if CGImageDestinationFinalize(d) { rename(path + ".tmp", path) }
            }
            self.q.async { self.pending -= 1; self.written += 1 }
        }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        print("stopped: \(error.localizedDescription)"); fflush(stdout); exit(3)
    }
}

_ = NSApplication.shared
let g = Grab()
Task {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let win = content.windows.first(where: { $0.windowID == wid }) else { print("window \(wid) not found"); fflush(stdout); exit(1) }
        let filter = SCContentFilter(desktopIndependentWindow: win)
        let cfg = SCStreamConfiguration()
        var src = CGRect(origin: .zero, size: win.frame.size)
        if let r = rectS {
            let p = r.split(separator: ",").compactMap { Double($0) }
            if p.count == 4 { src = CGRect(x: p[0], y: p[1], width: p[2], height: p[3]) }
        }
        cfg.sourceRect = src
        let scale = outH > 0 ? Double(outH) / src.height : 2.0
        cfg.width = Int(src.width * scale); cfg.height = Int(src.height * scale)
        cfg.minimumFrameInterval = CMTime(value: 1000, timescale: CMTimeScale(fps * 1000))
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.showsCursor = false
        cfg.queueDepth = 5
        let s = SCStream(filter: filter, configuration: cfg, delegate: g)
        try s.addStreamOutput(g, type: .screen, sampleHandlerQueue: g.q)
        g.t0 = CFAbsoluteTimeGetCurrent()
        try await s.startCapture()
        g.stream = s
        print("capturing window \(wid) \(cfg.width)x\(cfg.height) at up to \(fps) fps"); fflush(stdout)
    } catch { print("error: \(error.localizedDescription)"); fflush(stdout); exit(1) }
}
signal(SIGTERM) { _ in exit(0) }
signal(SIGINT) { _ in exit(0) }
var last = 0
Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
    let n = g.q.sync { g.written }
    print("fps \(n - last)"); fflush(stdout); last = n
    let el = CFAbsoluteTimeGetCurrent() - g.t0
    if seconds > 0 && el >= seconds { exit(0) }
    if let f = stopFile, FileManager.default.fileExists(atPath: f) { exit(0) }
}
RunLoop.main.run()
