import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let args = Array(CommandLine.arguments.dropFirst())
func savePNG(_ img: CGImage, _ path: String) {
    guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
}
switch args.first {
case "topscan":
    // tb topscan OUTDIR match-folder... : red blobs above y 180 on every saved jpg frame (fake hunting)
    let out = args[1]; try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
    var n = 0, frames = 0, early = 0
    for dir in args.dropFirst(2) {
        let fr = PlaysReplay.frames(dir); guard let t0 = fr.first?.0 else { continue }
        for (t, f) in fr {
            frames += 1
            let (red, _) = Eye.blobs(f)
            for b in red where b.y < 180 {
                n += 1; if t - t0 < 2.5 { early += 1 }
                print(String(format: "%@ t%.1f (%d,%d) s%d%@", (dir as NSString).lastPathComponent, t, b.x, b.y, b.size, t - t0 < 2.5 ? " EARLY" : ""))
                if n <= 400, let c = f.crop(CGRect(x: b.x - 60, y: b.y - 40, width: 120, height: 120)) { savePNG(c, out + String(format: "/%04d_%@_t%.1f_x%d_y%d_s%d.png", n, (dir as NSString).lastPathComponent, t, b.x, b.y, b.size)) }
            }
        }
    }
    print("frames \(frames), red blobs above 180: \(n) (\(early) in the first 2.5 s)")
case "toptime":
    // tb toptime match-folder... : every red badge first seen above y 180 (the new top scan) and followed down: when the
    // old scan (y >= 180) would first have seen it. Prints each and the average seconds gained.
    var gains: [Double] = [], n = 0, fakeLike = 0
    for dir in args.dropFirst() {
        let fr = PlaysReplay.frames(dir)
        let reds = fr.map { ($0.0, Eye.blobs($0.1).0) }
        var used = Set<String>()
        for (k, (t, bs)) in reds.enumerated() {
            for b in bs where b.y < 180 {
                let key = "\(b.x / 40),\(b.y / 40)"; if used.contains(key + "\(Int(t / 6))") { continue }
                // was it there in the frame before (already counted)?
                if k > 0, reds[k - 1].1.contains(where: { abs($0.x - b.x) < 40 && abs($0.y - b.y) < 40 && $0.y < 180 }) { continue }
                n += 1; used.insert(key + "\(Int(t / 6))")
                var x = b.x, y = b.y, seen: Double? = nil, last = t
                for j in (k + 1)..<min(reds.count, k + 40) {
                    let (tj, bj) = reds[j]; if tj - last > 3 { break }
                    guard let m = bj.min(by: { abs($0.x - x) + abs($0.y - y) < abs($1.x - x) + abs($1.y - y) }), abs(m.x - x) < 70, m.y - y > -30, m.y - y < 110 else { continue }
                    x = m.x; y = m.y; last = tj
                    if m.y >= 180 { seen = tj; break }
                }
                let name = (dir as NSString).lastPathComponent
                if let s = seen { gains.append(s - t); print(String(format: "%@ t%.1f (%d,%d) s%d -> old scan sees it %.1f s later at y>=180", name, t, b.x, b.y, b.size, s - t)) }
                else { fakeLike += 1; print(String(format: "%@ t%.1f (%d,%d) s%d -> never reached y 180 in view (static / fake / killed)", name, t, b.x, b.y, b.size)) }
            }
        }
    }
    let srt = gains.sorted(); let med: Double = srt.isEmpty ? 0 : srt[srt.count / 2]
    let avg = gains.isEmpty ? 0 : gains.reduce(0, +) / Double(gains.count)
    print(String(format: "top sightings %d: %d later seen by the old scan, %.1f s earlier on average (median %.1f); %d never came down", n, gains.count, avg, med, fakeLike))
case "mine":
    // tb mine OUTDIR match-folder... : every enemy troop (red badge) on the saved frames, one crop per track every 2 s,
    // cut as TroopID cuts it, with its feature print. OUTDIR/crops/*.png, OUTDIR/meta.jsonl, OUTDIR/prints.f32
    let out = args[1]; try? FileManager.default.createDirectory(atPath: out + "/crops", withIntermediateDirectories: true)
    let meta = FileHandle(forWritingAtPath: out + "/meta.jsonl") ?? { FileManager.default.createFile(atPath: out + "/meta.jsonl", contents: nil); return FileHandle(forWritingAtPath: out + "/meta.jsonl")! }()
    let pf = FileHandle(forWritingAtPath: out + "/prints.f32") ?? { FileManager.default.createFile(atPath: out + "/prints.f32", contents: nil); return FileHandle(forWritingAtPath: out + "/prints.f32")! }()
    meta.seekToEndOfFile(); pf.seekToEndOfFile()
    var n = 0, dim = 0
    for dir in args.dropFirst(2) {
        let name = (dir as NSString).lastPathComponent
        var tracks: [(id: Int, x: Int, y: Int, t: Double, saved: Double, t0: Double, n: Int)] = []; var nextID = 0
        for (t, f) in PlaysReplay.frames(dir) {
            let (red, blue) = Eye.blobs(f)
            tracks.removeAll { t - $0.t > 1.6 }
            for b in red {
                var k = tracks.indices.filter { abs(tracks[$0].x - b.x) < 60 && b.y - tracks[$0].y > -40 && b.y - tracks[$0].y < 90 }
                    .min { abs(tracks[$0].x - b.x) + abs(tracks[$0].y - b.y) < abs(tracks[$1].x - b.x) + abs(tracks[$1].y - b.y) }
                if k == nil { tracks.append((nextID, b.x, b.y, t, -99, t, 0)); nextID += 1; k = tracks.count - 1 }
                let i = k!; let first = tracks[i].saved < 0
                tracks[i].x = b.x; tracks[i].y = b.y; tracks[i].t = t
                guard (first || t - tracks[i].saved >= 2), tracks[i].n < 4 else { continue }
                guard let img = TroopID.crop(f, x: b.x, y: b.y, body: b.size >= TroopID.bodySize), let fp = TroopID.featurePrint(img) else { continue }
                tracks[i].saved = t; tracks[i].n += 1
                let group = red.filter { abs($0.x - b.x) < 80 && abs($0.y - b.y) < 80 }.count
                let blueNear = blue.filter { abs($0.x - b.x) < 60 && abs($0.y - b.y) < 90 }.count
                let file = String(format: "%@_t%07.1f_x%d_y%d.png", name, t, b.x, b.y)
                savePNG(img, out + "/crops/" + file)
                dim = fp.elementCount
                fp.data.withUnsafeBytes { _ = pf.write(Data($0)) }
                let m: [String: Any] = ["i": n, "file": file, "battle": name, "t": (t * 10).rounded() / 10, "x": b.x, "y": b.y, "size": b.size,
                                        "track": "\(name)#\(tracks[i].id)", "age": ((t - tracks[i].t0) * 10).rounded() / 10, "group": group, "blueNear": blueNear,
                                        "w": img.width]
                meta.write(try! JSONSerialization.data(withJSONObject: m)); meta.write("\n".data(using: .utf8)!)
                n += 1
            }
        }
    }
    print("mined \(n) enemy crops, print dim \(dim)")
case "augsheet":
    // tb augsheet OUT.png crop.png... : each crop as o | r | rf | rj | j | k
    let vs = ["o", "r", "rf", "rj", "j", "k"], files = Array(args.dropFirst(2))
    let W = 122 * vs.count, H = 142 * files.count
    let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for (r, f) in files.enumerated() { guard let img = Aug.load(f) else { continue }
        for (c, v) in vs.enumerated() { ctx.draw(Aug.variant(img, v), in: CGRect(x: c * 122, y: H - (r + 1) * 142, width: 120, height: 140)) } }
    savePNG(ctx.makeImage()!, args[1])
case "feats":
    // tb feats MANIFEST.json OUTPREFIX : feature prints of every crop and its variants -> OUTPREFIX.f32 + OUTPREFIX.jsonl
    struct E: Decodable { let path: String; let card: String; let battle: String; let side: String; let src: String }
    let es = try! JSONDecoder().decode([E].self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
    FileManager.default.createFile(atPath: args[2] + ".f32", contents: nil); FileManager.default.createFile(atPath: args[2] + ".jsonl", contents: nil)
    let pf = FileHandle(forWritingAtPath: args[2] + ".f32")!, mf = FileHandle(forWritingAtPath: args[2] + ".jsonl")!
    let vsEnv = ProcessInfo.processInfo.environment["TB_VARIANTS"]
    var n = 0
    for (k, e) in es.enumerated() {
        guard let img = Aug.load(e.path) else { continue }
        let vs = vsEnv.map { $0.split(separator: ",").map(String.init) } ?? (e.side == "mine" ? ["r", "rf", "rj", "o"] : ["o", "f", "j", "k"])
        for v in vs {
            guard let fp = TroopID.featurePrint(Aug.variant(img, v)) else { continue }
            fp.data.withUnsafeBytes { _ = pf.write(Data($0)) }
            let m: [String: Any] = ["k": k, "card": e.card, "battle": e.battle, "side": e.side, "src": e.src, "v": v, "path": e.path]
            mf.write(try! JSONSerialization.data(withJSONObject: m)); mf.write("\n".data(using: .utf8)!); n += 1
        }
        if k % 2000 == 0 { print("  \(k)/\(es.count)") }
    }
    print("feats: \(n) vectors")
case "train":
    try! train(args[1], Array(args.dropFirst(2)))
case "eval":
    evaluate(args[1], args[2], args.count > 3 ? args[3] : nil)
case "cluster":
    cluster(args[1], args[2], Int(args[3])!, args[4])
case "clean":
    try! cleanLabels(args[1], Array(args.dropFirst(2)))
case "timing":
    // tb timing match-folder... : Eye.read on every full-size frame (real times), ms per frame, troop reads per frame
    let eye = Eye(templateDir: CardDB.dir + "/templates")
    var ms: [Double] = [], reads = 0, nb = 0, frames = 0
    for dir in args.dropFirst() {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasPrefix("full_t") }.sorted()
        if names.isEmpty { print("no full frames in", dir) }
        for n in names { guard let t = Double(n.dropFirst(6).dropLast(4)), let f = Frame.load(dir + "/" + n) else { print("skip", n); continue }
            let t0 = Date(); let s = eye.read(f, t: t); ms.append(Date().timeIntervalSince(t0) * 1000); frames += 1
            reads += eye.troops.lastReads; nb += s.enemies.count }
    }
    let srt = ms.sorted()
    print(String(format: "frames %d: read %.0f ms mean, %.0f median, %.0f p90; enemy badges %.1f a frame, troop reads %.2f a frame (model %@)", frames,
                 ms.reduce(0, +) / Double(max(1, ms.count)), srt.isEmpty ? 0 : srt[srt.count / 2], srt.isEmpty ? 0 : srt[srt.count * 9 / 10], Double(nb) / Double(max(1, frames)), Double(reads) / Double(max(1, frames)), eye.troops.hasModel ? "on" : "off"))
default: print("tb topscan | toptime | mine | augsheet | feats | train | eval | cluster | timing")
}
