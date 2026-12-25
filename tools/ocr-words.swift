// ocr-words IMAGE [x y w h] : every text line Vision finds (accurate, no language correction), one JSON array per
// line: ["text", x, y, w, h] in image pixels (top-left origin), optionally only inside the box. Used by
// tools/replay-watch.py to read Clash Royale menus (Dec 20 2026). Build: swiftc -O tools/ocr-words.swift -o tools/ocr-words
import Foundation
import Vision
import ImageIO
let a = CommandLine.arguments
guard a.count >= 2, let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: a[1]) as CFURL, nil),
      var img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { print("usage: ocr-words IMAGE [x y w h]"); exit(2) }
var ox = 0.0, oy = 0.0
if a.count >= 6, let x = Double(a[2]), let y = Double(a[3]), let w = Double(a[4]), let h = Double(a[5]),
   let c = img.cropping(to: CGRect(x: x, y: y, width: w, height: h)) { img = c; ox = x; oy = y }
let req = VNRecognizeTextRequest(); req.recognitionLevel = .accurate; req.usesLanguageCorrection = false
try? VNImageRequestHandler(cgImage: img).perform([req])
let W = Double(img.width), H = Double(img.height)
for o in req.results ?? [] {
    guard let s = o.topCandidates(1).first?.string else { continue }
    let b = o.boundingBox
    let row: [Any] = [s, Int(ox + b.minX * W), Int(oy + (1 - b.maxY) * H), Int(b.width * W), Int(b.height * H)]
    if let d = try? JSONSerialization.data(withJSONObject: row), let t = String(data: d, encoding: .utf8) { print(t) }
}
