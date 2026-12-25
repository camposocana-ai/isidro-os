import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CoreText
import AppKit

// junkbench (Dec 20 2026, "make enemy recognition spotless"): how much of state.enemies is junk (river edges, crowns,
// the Enemy banner, tower HP bars, emotes, red screen text), and what the junk filter (Sources/CREye/Junk.swift) removes.
//   dump OUT.jsonl dirs..   every red blob on every saved frame (Eye.blobs, raw), its track (the `troopbench mine`
//                           tracker), the troop namer's answer for the track, and what the junk filter does with it
//   sheet OUT.png LIST.tsv  contact sheet: lines "dir<TAB>t<TAB>x<TAB>y<TAB>caption"
//   timing dirs..           Eye.read ms a frame with the filter on and off (full_t*.png frames)
setvbuf(stdout, nil, _IOLBF, 0)
let args = Array(CommandLine.arguments.dropFirst())
func savePNG(_ img: CGImage, _ path: String) {
    guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
}
func jline(_ m: [String: Any]) -> Data { var d = try! JSONSerialization.data(withJSONObject: m, options: [.sortedKeys]); d.append(10); return d }

switch args.first {
case "dump":
    let out = args[1]
    FileManager.default.createFile(atPath: out, contents: nil)
    let fh = FileHandle(forWritingAtPath: out)!
    // the troop namer to ask (the live data/troops has none yet on Dec 20: the candidate by default)
    let tid = TroopID(dir: ProcessInfo.processInfo.environment["JB_NAMER"] ?? CardDB.dir + "/data/troops/candidate-v0")
    if !tid.hasModel { print("no namer model") }
    let noNamer = ProcessInfo.processInfo.environment["JB_NONAMER"] == "1"
    let askNamer = ProcessInfo.processInfo.environment["JB_ASK"] == "1"
    for dir in args.dropFirst(2) {
        let name = (dir as NSString).lastPathComponent
        var tracks: [(id: Int, x: Int, y: Int, t: Double, saved: Double, n: Int)] = []; var nextID = 0
        var probs: [Int: [String: Double]] = [:]
        let junk = JunkFilter()
        var recs: [[String: Any]] = []
        for (t, f) in PlaysReplay.frames(dir) {
            let battle = Eye.isBattle(f), emote = Eye.emotePanel(f)
            recs.append(["battle": name, "t": (t * 10).rounded() / 10, "frame": true, "inBattle": battle, "emote": emote])
            guard battle, !emote else { continue }
            let (red, blue) = Eye.blobs(f)
            tracks.removeAll { t - $0.t > 1.6 }
            var ids: [Int] = []
            for b in red {
                var k = tracks.indices.filter { abs(tracks[$0].x - b.x) < 60 && b.y - tracks[$0].y > -40 && b.y - tracks[$0].y < 90 }
                    .min { abs(tracks[$0].x - b.x) + abs(tracks[$0].y - b.y) < abs(tracks[$1].x - b.x) + abs(tracks[$1].y - b.y) }
                if k == nil { tracks.append((nextID, b.x, b.y, t, -99, 0)); nextID += 1; k = tracks.count - 1 }
                let i = k!; let first = tracks[i].saved < 0
                tracks[i].x = b.x; tracks[i].y = b.y; tracks[i].t = t
                ids.append(tracks[i].id)
                guard !noNamer, (first || t - tracks[i].saved >= 2), tracks[i].n < 4 else { continue }
                guard let img = TroopID.crop(f, x: b.x, y: b.y, body: b.size >= TroopID.bodySize), let fp = TroopID.featurePrint(img),
                      let p = tid.modelProbs(fp) else { continue }
                tracks[i].saved = t; tracks[i].n += 1
                var acc = probs[tracks[i].id] ?? [:]
                for (c, v) in p { acc[c, default: 0] += v }
                acc["_n", default: 0] += 1
                probs[tracks[i].id] = acc
            }
            let kept = junk.filter(red, kinds: nil, t: t, frame: f, mine: blue, askNamer: askNamer ? { b in
                guard let img = TroopID.crop(f, x: b.x, y: b.y, body: b.size >= TroopID.bodySize), let p = TroopID.featurePrint(img) else { return nil }
                return tid.modelProbs(p)?["_other"] } : nil)
            let clocks = Plays.clocks(f).filter { $0.enemy == true }
            for (j, b) in red.enumerated() {
                recs.append(["battle": name, "t": (t * 10).rounded() / 10, "x": b.x, "y": b.y, "size": b.size, "track": ids[j],
                             "junk": kept.dropped[j] ?? "", "nblue": blue.count,
                             "look": (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(JunkFilter.look(f, b.x, b.y)))) ?? [:],
                             "clock": clocks.contains { abs($0.x - b.x) < 40 && abs($0.y - b.y) < 40 }])
            }
        }
        for r in recs {
            var m = r
            if let tr = r["track"] as? Int, let p = probs[tr], let n = p["_n"] {
                let top = p.filter { $0.key != "_n" }.max { $0.value < $1.value }!
                m["top"] = top.key; m["ptop"] = (top.value / n * 1000).rounded() / 1000
                m["pother"] = ((p["_other"] ?? 0) / n * 1000).rounded() / 1000
            }
            fh.write(jline(m))
        }
        print(name, recs.count)
    }
case "sheet":
    // sheet OUT.png LIST.tsv [cols]: 140 x 150 cells (crop 160 x 160 ref px around the blob, caption under)
    let lines = try! String(contentsOfFile: args[2], encoding: .utf8).split(separator: "\n").map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
    let cols = args.count > 3 ? Int(args[3])! : 10, cw = 140, ch = 156
    let rows = (lines.count + cols - 1) / cols
    let ctx = CGContext(data: nil, width: cols * cw, height: max(1, rows) * ch, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: cols * cw, height: rows * ch))
    var cache: [String: Frame] = [:]
    for (k, l) in lines.enumerated() where l.count >= 4 {
        let dir = l[0], t = Double(l[1])!, x = Int(l[2])!, y = Int(l[3])!
        let fname = dir + "/" + (((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasPrefix("t") && $0.hasSuffix(".jpg") }
            .min { abs((Double($0.dropFirst().dropLast(4)) ?? 0) - t) < abs((Double($1.dropFirst().dropLast(4)) ?? 0) - t) } ?? "")
        guard let f = cache[fname] ?? Frame.load(fname) else { continue }
        if cache.count > 50 { cache = [:] }; cache[fname] = f
        let cx = k % cols, cy = k / cols
        if let c = f.crop(CGRect(x: x - 80, y: y - 80, width: 160, height: 160)) {
            ctx.draw(c, in: CGRect(x: cx * cw + 2, y: (rows - cy) * ch - 2 - 136, width: 136, height: 136))
            // the blob centre
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 0, alpha: 1)); ctx.setLineWidth(1)
            ctx.stroke(CGRect(x: cx * cw + 2 + 68 - 5, y: (rows - cy) * ch - 2 - 68 - 5, width: 10, height: 10))
        }
        let cap = l.count > 4 ? l[4] : ""
        let attr = NSAttributedString(string: cap, attributes: [.font: CTFontCreateWithName("Menlo" as CFString, 9, nil), .foregroundColor: CGColor(red: 1, green: 1, blue: 1, alpha: 1)])
        let ln = CTLineCreateWithAttributedString(attr)
        ctx.textPosition = CGPoint(x: cx * cw + 3, y: (rows - cy - 1) * ch + 6); CTLineDraw(ln, ctx)
    }
    savePNG(ctx.makeImage()!, args[1])
case "timing":
    // Eye.read on every full-size frame, filter on (default) and off (CR_EYE_JUNK=0 in a second run)
    let eye = Eye(templateDir: CardDB.dir + "/templates")
    var ms: [Double] = [], nb = 0, frames = 0, fms: [Double] = []
    for dir in args.dropFirst() {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasPrefix("full_t") }.sorted()
        for n in names { guard let t = Double(n.dropFirst(6).dropLast(4)), let f = Frame.load(dir + "/" + n) else { continue }
            let t0 = Date(); let s = eye.read(f, t: t); ms.append(Date().timeIntervalSince(t0) * 1000); frames += 1; nb += s.enemies.count
            fms.append(eye.junkMs) }
    }
    let srt = ms.sorted()
    print(String(format: "frames %d: Eye.read %.1f ms mean, %.1f median, %.1f p90; junk filter %.2f ms mean, %.2f max; enemies %.2f a frame (filter %@)", frames,
                 ms.reduce(0, +) / Double(max(1, ms.count)), srt.isEmpty ? 0 : srt[srt.count / 2], srt.isEmpty ? 0 : srt[srt.count * 9 / 10],
                 fms.reduce(0, +) / Double(max(1, fms.count)), fms.max() ?? 0, Double(nb) / Double(max(1, frames)), JunkFilter.on ? "on" : "off"))
case "selftest":
    // selftest [TSV]: tools/junkbench/selftest.tsv (frame, x, y, drop|keep, note): each frame alone through a fresh filter
    // (the instant rules), plus a still-spot check: the same tower-paint blob 1.2 s apart is dropped the second time.
    let tsv = args.count > 1 ? args[1] : CardDB.dir + "/tools/junkbench/selftest.tsv"
    var n = 0, bad: [String] = []
    for l in (try! String(contentsOfFile: tsv, encoding: .utf8)).split(separator: "\n") where !l.hasPrefix("#") {
        let c = l.split(separator: "\t").map(String.init); guard c.count >= 4, let x = Int(c[1]), let y = Int(c[2]) else { continue }
        guard let f = Frame.load(CardDB.dir + "/" + c[0]) else { bad.append("unreadable \(c[0])"); continue }
        n += 1
        let (red, blue) = Eye.blobs(f)
        guard let i = red.indices.min(by: { abs(red[$0].x - x) + abs(red[$0].y - y) < abs(red[$1].x - x) + abs(red[$1].y - y) }),
              abs(red[i].x - x) + abs(red[i].y - y) <= 6 else { bad.append("\(c[0]) (\(x),\(y)): blob not found"); continue }
        let r = JunkFilter().filter(red, kinds: nil, t: 1, frame: f, mine: blue)
        let got = r.dropped[i] != nil ? "drop" : "keep"
        if got != c[3] { bad.append("\(c[0]) (\(x),\(y)) \(c.count > 4 ? c[4] : ""): want \(c[3]), got \(got) \(r.dropped[i] ?? "")") }
    }
    // still spot: a badge-less blob on their right tower's rim (745,370) is kept at first sight and dropped once it has
    // stood 1.2 s; a named unit is never dropped
    if let f = Frame.load(CardDB.dir + "/matches/2026-12-20_16-25-18/t2860.8.jpg") {
        let (red, blue) = Eye.blobs(f); let jf = JunkFilter()
        if let i = red.firstIndex(where: { abs($0.x - 745) + abs($0.y - 370) <= 6 }) {
            let r1 = jf.filter(red, kinds: nil, t: 10, frame: f, mine: blue)
            let r2 = jf.filter(red, kinds: nil, t: 11.2, frame: f, mine: blue)
            n += 2
            if r1.dropped[i] != nil { bad.append("still spot: dropped at first sight") }
            if r2.dropped[i] == nil { bad.append("still spot: kept after 1.2 s") }
            let r3 = JunkFilter().filter(red, kinds: red.map { _ in "Knight" }, t: 1, frame: f, mine: blue)
            n += 1; if !r3.dropped.isEmpty { bad.append("named units dropped: \(r3.dropped)") }
        } else { bad.append("still-spot blob not found") }
    } else { bad.append("still-spot frame missing") }
    // named junk (troop-lab 1.1): the river-centre ghost named Giant goes; a named Knight on a bridge, a named Minion over
    // the river centre and a Hog Rider jumping it stay; a named blob still 45 s on their tower goes, an Elixir Collector stays
    let nj: [(Blob, String, Double, Bool, String)] = [
        (Blob(x: 480, y: 620, size: 3), "Giant", 0, true, "river ghost Giant"),
        (Blob(x: 290, y: 620, size: 3), "Knight", 0, false, "Knight on the left bridge"),
        (Blob(x: 480, y: 620, size: 3), "Minions", 0, false, "Minions over the river"),
        (Blob(x: 480, y: 620, size: 3), "Hog Rider", 0, false, "Hog Rider jumping"),
        (Blob(x: 480, y: 620, size: 7), "Giant", 0, false, "big blob in the river"),
        (Blob(x: 340, y: 380, size: 4), "Giant", 46, true, "Giant still 46 s on their left tower"),
        (Blob(x: 340, y: 380, size: 4), "Giant", 10, false, "Giant 10 s on their left tower"),
        (Blob(x: 340, y: 380, size: 4), "Elixir Collector", 60, false, "Collector 60 s by their tower")]
    for (b, name, age, want, note) in nj {
        n += 1
        if (JunkFilter.namedJunk(b, name: name, age: age, longS: 45) != nil) != want { bad.append("named junk: \(note): want \(want ? "drop" : "keep")") }
    }
    if bad.isEmpty { print("PASS: \(n) junk-filter checks") } else { print("FAIL: \(bad.count) of \(n)"); bad.forEach { print("  " + $0) }; exit(1) }
default: print("junkbench dump | sheet | timing | selftest")
}
