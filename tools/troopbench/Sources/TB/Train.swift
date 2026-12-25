import Foundation
import CreateML
import CoreML
import Vision

struct FeatRow { let card: String; let battle: String; let side: String; let src: String; let v: String; let path: String; let k: Int; let vec: [Float] }

func loadFeats(_ prefixes: [String]) -> [FeatRow] {
    var out: [FeatRow] = []
    for p in prefixes {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: p + ".f32")), let m = try? String(contentsOfFile: p + ".jsonl", encoding: .utf8) else { print("no feats \(p)"); continue }
        let lines = m.split(separator: "\n")
        let dim = d.count / 4 / max(1, lines.count)
        d.withUnsafeBytes { raw in
            let f = raw.bindMemory(to: Float.self)
            for (i, l) in lines.enumerated() {
                guard let j = try? JSONSerialization.jsonObject(with: Data(l.utf8)) as? [String: Any] else { continue }
                out.append(FeatRow(card: j["card"] as! String, battle: j["battle"] as! String, side: j["side"] as! String, src: j["src"] as! String,
                                   v: j["v"] as! String, path: j["path"] as! String, k: (j["k"] as? Int) ?? i, vec: Array(f[(i * dim)..<((i + 1) * dim)])))
            }
        }
    }
    return out
}

func loadSplit() -> Set<String> {
    let p = ProcessInfo.processInfo.environment["TB_SPLIT"] ?? CardDB.dir + "/data/troops/split.json"
    guard let d = try? Data(contentsOf: URL(fileURLWithPath: p)), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [] }
    return Set((j["test"] as? [String]) ?? [])
}

/// tb train OUTDIR prefix... : Create ML logistic regression on the prints (train battles only) -> OUTDIR/TroopNamer.mlmodelc,
/// plus OUTDIR/protos.bin (few-shot examples) and OUTDIR/classes.json
func train(_ outDir: String, _ prefixes: [String]) throws {
    let env = ProcessInfo.processInfo.environment
    let minBase = Int(env["TB_MIN_BASE"] ?? "6")!, cap = Int(env["TB_CAP"] ?? "900")!, floor = Int(env["TB_FLOOR"] ?? "150")!
    let test = loadSplit()
    let dropped = Set((ProcessInfo.processInfo.environment["TB_DROP"].flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? "").split(separator: "\n").map(String.init))
    // my units as they look (blue: variants o, f) are the class "_mine", so a picture showing my unit is not named
    // as their card; recoloured red (r, rf, rj) they teach the card (TB_MINE_NEG=0: old way, all variants = the card)
    let mineNeg = (ProcessInfo.processInfo.environment["TB_MINE_NEG"] ?? "1") == "1"
    let rows = loadFeats(prefixes).filter { !dropped.contains($0.path) && !test.contains($0.battle) && (!$0.card.hasPrefix("_") || $0.card == "_other") }
        .map { r in mineNeg && r.side == "mine" && (r.v == "o" || r.v == "f") ? FeatRow(card: "_mine", battle: r.battle, side: r.side, src: r.src, v: r.v, path: r.path, k: r.k, vec: r.vec) : r }
    var byCard: [String: [FeatRow]] = [:]; rows.forEach { byCard[$0.card, default: []].append($0) }
    var bases: [String: Set<String>] = [:]; rows.forEach { bases[$0.card, default: []].insert($0.path) }
    let classes = byCard.keys.filter { (bases[$0]?.count ?? 0) >= minBase }.sorted()
    print("classes \(classes.count): " + classes.map { "\($0) \(bases[$0]!.count)" }.joined(separator: ", "))
    var vecs: [MLDataValue.MultiArrayType] = [], labels: [String] = []
    var rng = SystemRandomNumberGenerator()
    for c in classes {
        var rs = byCard[c]!.shuffled(using: &rng)
        if rs.count > cap { rs = Array(rs.prefix(cap)) }
        var i = 0; let n0 = rs.count
        while rs.count < floor { rs.append(rs[i % n0]); i += 1 }
        for r in rs {
            let a = try MLMultiArray(shape: [NSNumber(value: r.vec.count)], dataType: .double)
            let p = a.dataPointer.bindMemory(to: Double.self, capacity: r.vec.count); for j in 0..<r.vec.count { p[j] = Double(r.vec[j]) }
            vecs.append(MLDataValue.MultiArrayType(a)); labels.append(c)
        }
    }
    var t = MLDataTable(); t.addColumn(MLDataColumn(vecs), named: "p"); t.addColumn(MLDataColumn(labels), named: "label")
    let params = MLLogisticRegressionClassifier.ModelParameters(validation: .none, maxIterations: Int(env["TB_ITERS"] ?? "60")!,
                                                                l1Penalty: 0, l2Penalty: Double(env["TB_L2"] ?? "0.01")!, stepSize: 1, convergenceThreshold: 0.005, featureRescaling: true)
    let t0 = Date()
    let m = try MLLogisticRegressionClassifier(trainingData: t, targetColumn: "label", featureColumns: ["p"], parameters: params)
    print(String(format: "trained on %d rows in %.0f s, training error %.3f", labels.count, Date().timeIntervalSince(t0), m.trainingMetrics.classificationError))
    try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
    let mu = URL(fileURLWithPath: outDir + "/TroopNamer.mlmodel")
    try? FileManager.default.removeItem(at: mu)
    try m.write(to: mu, metadata: MLModelMetadata(author: "cr-eye troop-train", shortDescription: "Names Clash Royale troops from a Vision feature print (768 floats)", version: "1"))
    let c = try MLModel.compileModel(at: mu)
    let dst = URL(fileURLWithPath: outDir + "/TroopNamer.mlmodelc"); try? FileManager.default.removeItem(at: dst)
    try FileManager.default.moveItem(at: c, to: dst)
    try JSONSerialization.data(withJSONObject: ["classes": classes, "bases": classes.map { bases[$0]!.count }]).write(to: URL(fileURLWithPath: outDir + "/classes.json"))
    // few-shot examples: up to TB_PROTOS per card (all cards, also the ones too rare for a class), enemy pictures first,
    // spread out (farthest-point), as Vision prints in protos.bin
    let per = Int(env["TB_PROTOS"] ?? "12")!
    var protos: [[String: Any]] = []
    for (card, rs) in byCard where !card.hasPrefix("_") {
        let base = rs.filter { $0.v == "o" || $0.v == "r" }
        let pool = base.filter { $0.side != "mine" } + base.filter { $0.side == "mine" }
        var pick: [FeatRow] = []
        if let f = pool.first { pick.append(f) }
        while pick.count < min(per, pool.count) {
            var bestI = 0, bestD: Float = -1
            for (i, r) in pool.enumerated() {
                var d = Float.greatestFiniteMagnitude
                for p in pick { var s: Float = 0; for j in 0..<p.vec.count { let q = p.vec[j] - r.vec[j]; s += q * q }; d = min(d, s) }
                if d > bestD { bestD = d; bestI = i }
            }
            pick.append(pool[bestI])
        }
        for r in pick {
            guard let img = Aug.load(r.path), let p = TroopID.featurePrint(Aug.variant(img, r.v)) else { continue }
            var e: [String: Any] = ["card": card, "print": p]
            if let fl = TroopID.mech[card]?.flying { e["air"] = NSNumber(value: fl) }
            protos.append(e)
        }
    }
    let d = try NSKeyedArchiver.archivedData(withRootObject: protos, requiringSecureCoding: true)
    try d.write(to: URL(fileURLWithPath: outDir + "/protos.bin"))
    print("protos.bin: \(protos.count) few-shot pictures for \(Set(protos.map { $0["card"] as! String }).count) cards")
}

/// tb clean OUT.txt prefix... : 2-fold (by battle) check of the training labels: a picture whose own label gets < 10%
/// while another card gets >= 80% from a namer that never saw its battle is listed (path a line) to be left out.
func cleanLabels(_ out: String, _ prefixes: [String]) throws {
    let test = loadSplit()
    let rows = loadFeats(prefixes).filter { !test.contains($0.battle) }
    func fold(_ b: String) -> Int { Int(b.utf8.reduce(UInt32(7)) { $0 &* 31 &+ UInt32($1) } % 2) }
    var drop: [String] = [], checked = 0
    var why: [String: Int] = [:]
    for f in 0..<2 {
        let tr = rows.filter { fold($0.battle) != f }, te = rows.filter { fold($0.battle) == f && ($0.v == "o" || $0.v == "r") }
        var byCard: [String: [FeatRow]] = [:]; tr.forEach { byCard[$0.card, default: []].append($0) }
        let classes = byCard.keys.filter { Set(byCard[$0]!.map(\.path)).count >= 6 }
        var vecs: [MLDataValue.MultiArrayType] = [], labels: [String] = []
        for c in classes { for r in byCard[c]!.shuffled().prefix(700) {
            let a = try MLMultiArray(shape: [NSNumber(value: r.vec.count)], dataType: .double)
            let p = a.dataPointer.bindMemory(to: Double.self, capacity: r.vec.count); for j in 0..<r.vec.count { p[j] = Double(r.vec[j]) }
            vecs.append(MLDataValue.MultiArrayType(a)); labels.append(c) } }
        var t = MLDataTable(); t.addColumn(MLDataColumn(vecs), named: "p"); t.addColumn(MLDataColumn(labels), named: "label")
        let m = try MLLogisticRegressionClassifier(trainingData: t, targetColumn: "label", featureColumns: ["p"],
                    parameters: .init(validation: .none, maxIterations: 40, l1Penalty: 0, l2Penalty: 0.01, stepSize: 1, convergenceThreshold: 0.005, featureRescaling: true))
        for r in te where classes.contains(r.card) {
            let a = try MLMultiArray(shape: [NSNumber(value: r.vec.count)], dataType: .double)
            let p = a.dataPointer.bindMemory(to: Double.self, capacity: r.vec.count); for j in 0..<r.vec.count { p[j] = Double(r.vec[j]) }
            guard let o = try? m.model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["p": a])),
                  let pr = o.featureValue(for: "labelProbability")?.dictionaryValue as? [String: Double], let top = pr.max(by: { $0.value < $1.value }) else { continue }
            checked += 1
            if (pr[r.card] ?? 0) < 0.1 && top.value >= 0.8 && top.key != r.card { drop.append(r.path); why["\(r.card) -> \(top.key)", default: 0] += 1 }
        }
    }
    let uniq = Array(Set(drop))
    try uniq.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
    print("checked \(checked), left out \(uniq.count)")
    for (k, v) in why.sorted(by: { $0.value > $1.value }).prefix(15) { print("  \(v)x \(k)") }
}
