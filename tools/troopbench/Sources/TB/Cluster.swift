import Foundation
import CoreGraphics
import CoreML
import AppKit

/// tb cluster MINEDIR MODELDIR K OUTDIR [battle-filter] : k-means on the mined enemy prints, the namer's guess per cluster,
/// and sheets (6 clusters an image, 12 pictures a row: nearest the centre first) for labelling by eye.
func cluster(_ mine: String, _ modelDir: String, _ K: Int, _ out: String) {
    let d = try! Data(contentsOf: URL(fileURLWithPath: mine + "/prints.f32"))
    let meta0 = try! String(contentsOfFile: mine + "/meta.jsonl", encoding: .utf8).split(separator: "\n").map { try! JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
    let dim = 768, n0 = min(meta0.count, d.count / 4 / dim)
    // residual mode: TB_EXCLUDE (files already labelled, one a line) and TB_MAXP (skip pictures the namer is this sure of)
    let env = ProcessInfo.processInfo.environment
    let excl = Set((env["TB_EXCLUDE"].flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? "").split(separator: "\n").map(String.init))
    let maxP = Double(env["TB_MAXP"] ?? "2")!
    let cfg0 = MLModelConfiguration(); cfg0.computeUnits = .cpuOnly
    let model0 = try? MLModel(contentsOf: URL(fileURLWithPath: modelDir + "/TroopNamer.mlmodelc"), configuration: cfg0)
    var keepIdx: [Int] = []
    for i in 0..<n0 {
        if excl.contains(meta0[i]["file"] as! String) { continue }
        if maxP < 1.5, let model0 {
            let a = try! MLMultiArray(shape: [NSNumber(value: dim)], dataType: .double)
            let p = a.dataPointer.bindMemory(to: Double.self, capacity: dim)
            d.withUnsafeBytes { raw in let f = raw.bindMemory(to: Float.self); for j in 0..<dim { p[j] = Double(f[i * dim + j]) } }
            if let o = try? model0.prediction(from: MLDictionaryFeatureProvider(dictionary: ["p": a])), let pr = o.featureValue(for: "labelProbability")?.dictionaryValue as? [String: Double],
               let top = pr.max(by: { $0.value < $1.value }), top.value >= maxP { continue }
        }
        keepIdx.append(i)
    }
    let n = keepIdx.count
    print("clustering \(n) of \(n0) pictures")
    var X = [Float](repeating: 0, count: n * dim)
    d.withUnsafeBytes { raw in let f = raw.bindMemory(to: Float.self); for (r, i) in keepIdx.enumerated() { for j in 0..<dim { X[r * dim + j] = f[i * dim + j] } } }
    let meta = keepIdx.map { meta0[$0] }
    let src = keepIdx
    // normalise rows
    for i in 0..<n { var s: Float = 0; for j in 0..<dim { s += X[i * dim + j] * X[i * dim + j] }; let r = 1 / max(1e-6, s.squareRoot()); for j in 0..<dim { X[i * dim + j] *= r } }
    // k-means++ lite: random distinct starts, 12 rounds (cosine on unit rows = dot)
    var C = [Float](repeating: 0, count: K * dim)
    var rng = SystemRandomNumberGenerator()
    let starts = (0..<n).shuffled(using: &rng).prefix(K)
    for (k, i) in starts.enumerated() { for j in 0..<dim { C[k * dim + j] = X[i * dim + j] } }
    var assign = [Int](repeating: 0, count: n), sim = [Float](repeating: 0, count: n)
    for round in 0..<12 {
        DispatchQueue.concurrentPerform(iterations: 10) { part in
            var i = part
            while i < n {
                var best = -2 as Float, bk = 0
                X.withUnsafeBufferPointer { xp in C.withUnsafeBufferPointer { cp in
                    for k in 0..<K { var s: Float = 0; for j in 0..<dim { s += xp[i * dim + j] * cp[k * dim + j] }; if s > best { best = s; bk = k } } } }
                assign[i] = bk; sim[i] = best; i += 10
            }
        }
        var S = [Float](repeating: 0, count: K * dim), cnt = [Int](repeating: 0, count: K)
        for i in 0..<n { let k = assign[i]; cnt[k] += 1; for j in 0..<dim { S[k * dim + j] += X[i * dim + j] } }
        for k in 0..<K where cnt[k] > 0 { var s: Float = 0; for j in 0..<dim { s += S[k * dim + j] * S[k * dim + j] }; let r = 1 / max(1e-6, s.squareRoot()); for j in 0..<dim { C[k * dim + j] = S[k * dim + j] * r } }
        print("round \(round): mean sim \(sim.reduce(0, +) / Float(n))")
    }
    // namer guesses
    let cfg = MLModelConfiguration(); cfg.computeUnits = .cpuOnly
    let model = try? MLModel(contentsOf: URL(fileURLWithPath: modelDir + "/TroopNamer.mlmodelc"), configuration: cfg)
    var guess = [String](repeating: "-", count: n), gp = [Double](repeating: 0, count: n)
    if let model {
        for i in 0..<n {
            let a = try! MLMultiArray(shape: [NSNumber(value: dim)], dataType: .double)
            let p = a.dataPointer.bindMemory(to: Double.self, capacity: dim)
            d.withUnsafeBytes { raw in let f = raw.bindMemory(to: Float.self); for j in 0..<dim { p[j] = Double(f[src[i] * dim + j]) } }
            if let o = try? model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["p": a])), let pr = o.featureValue(for: "labelProbability")?.dictionaryValue as? [String: Double],
               let top = pr.max(by: { $0.value < $1.value }) { guess[i] = top.key; gp[i] = top.value }
        }
    }
    try? FileManager.default.createDirectory(atPath: out + "/sheets", withIntermediateDirectories: true)
    var clusters: [[String: Any]] = []
    let order = (0..<K).sorted { a, b in assign.filter { $0 == a }.count > assign.filter { $0 == b }.count }
    var sheetRows: [(Int, [Int], String)] = []
    for k in order {
        let mem = (0..<n).filter { assign[$0] == k }.sorted { sim[$0] > sim[$1] }
        guard !mem.isEmpty else { continue }
        var h: [String: Int] = [:]; mem.forEach { h[guess[$0] + (gp[$0] >= 0.6 ? "" : "?"), default: 0] += 1 }
        let top = h.sorted { $0.value > $1.value }.prefix(3).map { "\($0.key) \($0.value * 100 / mem.count)%" }.joined(separator: ", ")
        let battles = Set(mem.map { meta[$0]["battle"] as! String }).count
        clusters.append(["id": k, "n": mem.count, "battles": battles, "guess": top, "members": mem.map { meta[$0]["file"] as! String }, "sims": mem.map { Double(sim[$0]) }])
        // 12 shown: 8 nearest the centre, 4 from the far half
        let near = Array(mem.prefix(8)), far = mem.count > 16 ? stride(from: mem.count / 2, to: mem.count, by: max(1, mem.count / 8)).prefix(4).map { mem[$0] } : Array(mem.dropFirst(8).prefix(4))
        sheetRows.append((k, near + far, "c\(k)  n=\(mem.count)  in \(battles) battles  namer: \(top)"))
    }
    try! JSONSerialization.data(withJSONObject: clusters).write(to: URL(fileURLWithPath: out + "/clusters.json"))
    // sheets
    let cw = 80, ch = 93, per = 6
    for s in stride(from: 0, to: sheetRows.count, by: per) {
        let rows = sheetRows[s..<min(sheetRows.count, s + per)]
        let W = 12 * (cw + 2), H = rows.count * (ch + 16)
        let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.08, green: 0.08, blue: 0.08, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        let ns = NSGraphicsContext(cgContext: ctx, flipped: false); NSGraphicsContext.current = ns
        for (r, row) in rows.enumerated() {
            let y0 = H - (r + 1) * (ch + 16)
            (row.2 as NSString).draw(at: CGPoint(x: 4, y: y0 + ch + 2), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 11), .foregroundColor: NSColor.yellow])
            for (c, i) in row.1.enumerated() {
                guard let img = Aug.load(mine + "/crops/" + (meta[i]["file"] as! String)) else { continue }
                ctx.draw(img, in: CGRect(x: c * (cw + 2), y: y0, width: cw, height: ch))
            }
        }
        savePNG(ctx.makeImage()!, out + String(format: "/sheets/s%03d.png", s / per + 1))
    }
    print("\(clusters.count) clusters, \((sheetRows.count + per - 1) / per) sheets in \(out)/sheets")
}
