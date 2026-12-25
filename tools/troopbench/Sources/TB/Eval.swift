import Foundation
import Vision

/// tb eval MODELDIR TRUTH.json [TRAINMAN.json] : names every held-out picture (battles in the test split) with TroopID
/// from MODELDIR, in time order per battle (so the deck-so-far fusion works), with fusion on and off.
/// TRUTH rows: {path, card, battle, t?, group?, track?, y?}
func evaluate(_ dir: String, _ truthPath: String, _ trainMan: String?) {
    struct R: Decodable { let path: String; let card: String; let battle: String; let t: Double?; let group: Int?; let track: String?; let y: Int?; let src: String? }
    let test = loadSplit()
    var rows = (try! JSONDecoder().decode([R].self, from: Data(contentsOf: URL(fileURLWithPath: truthPath)))).filter { test.isEmpty || test.contains($0.battle) || $0.battle.hasPrefix("replay-") && ProcessInfo.processInfo.environment["TB_REPLAY_TEST"] != nil }
    rows.sort { ($0.battle, $0.t ?? 0) < ($1.battle, $1.t ?? 0) }
    var trainBases: [String: Int] = [:]
    if let tm = trainMan, let d = try? Data(contentsOf: URL(fileURLWithPath: tm)), let j = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] {
        for e in j where !test.contains(e["battle"] as? String ?? "") { trainBases[e["card"] as? String ?? "", default: 0] += 1 }
    }
    let id = TroopID(dir: dir)
    print("model \(id.hasModel ? "yes" : "no"), \(id.modelClasses.count) classes, \(id.known.count) few-shot pictures; \(rows.count) test pictures")
    // prints once
    var prints: [VNFeaturePrintObservation?] = []
    var tPrint = 0.0
    for r in rows { let t0 = Date(); prints.append(Aug.load(r.path).flatMap { TroopID.featurePrint($0) }); tPrint += Date().timeIntervalSince(t0) }
    print(String(format: "feature print %.1f ms a picture", tPrint * 1000 / Double(max(1, rows.count))))
    // threshold sweep on the namer alone
    var pairs: [(Double, Bool, Bool)] = []   // top prob, top is right, truth is a card
    for (i, r) in rows.enumerated() { guard let p = prints[i], let pr = id.modelProbs(p), let top = pr.max(by: { $0.value < $1.value }) else { continue }
        pairs.append((top.key.hasPrefix("_") ? 0 : top.value, top.key == r.card, !r.card.hasPrefix("_"))) }
    let nCards = pairs.filter { $0.2 }.count
    for th in [0.4, 0.5, 0.6, 0.7, 0.8, 0.85, 0.9, 0.95] {
        let named = pairs.filter { $0.0 >= th }, right = named.filter { $0.1 }.count, junk = named.filter { !$0.2 }.count
        print(String(format: "   namer alone >= %.2f: named %d of %d cards (%.0f%%), precision %.1f%%, junk named %d", th, named.count - junk, nCards, Double(named.count - junk) * 100 / Double(max(1, nCards)), Double(right) * 100 / Double(max(1, named.count)), junk))
    }
    for fuse in [false, true] {
        id.fuse = fuse
        var named = 0, right = 0, truthN = 0
        var per: [String: (n: Int, named: Int, right: Int, called: Int)] = [:]
        var conf: [String: Int] = [:]
        var seen: [String: Int] = [:], lastB = ""
        var trackSpeed: [String: (t: Double, y: Int)] = [:]
        var rare = (n: 0, named: 0, right: 0)
        var tModel = 0.0
        var listing: [String] = []
        for (i, r) in rows.enumerated() {
            if r.battle != lastB { seen = [:]; lastB = r.battle }
            guard let p = prints[i] else { continue }
            var ctx = TroopID.Context(seen: seen, group: r.group ?? 1)
            if let tr = r.track, let t = r.t, let y = r.y { if let s = trackSpeed[tr], t - s.t >= 1.2 { ctx.speed = Double(y - s.y) / (t - s.t) } else if trackSpeed[tr] == nil { trackSpeed[tr] = (t, y) } }
            let t0 = Date()
            let res = id.name(print: p, ctx: ctx).r
            tModel += Date().timeIntervalSince(t0)
            let truth = r.card
            let isOther = truth.hasPrefix("_")
            if !isOther { truthN += 1 }
            if let c = res.card { per[c, default: (0, 0, 0, 0)].called += 1; if fuse { seen[c, default: 0] += 1 } }
            if !isOther {
                per[truth, default: (0, 0, 0, 0)].n += 1
                if let c = res.card { named += 1; per[truth]!.named += 1; if c == truth { right += 1; per[truth]!.right += 1 } else { conf["\(truth) -> \(c)", default: 0] += 1 } }
                if (trainBases[truth] ?? 0) <= 5 { rare.n += 1; if let c = res.card { rare.named += 1; if c == truth { rare.right += 1 } } }
            } else if let c = res.card { conf["\(truth) -> \(c)", default: 0] += 1 }
            if fuse { listing.append("\(r.path)\t\(truth)\t\(res.card ?? "-")") }
        }
        print(String(format: "\n== fusion %@: named %d of %d (%.0f%%), right %d (precision %.1f%%), wrong %d; namer+few-shot %.2f ms a picture", fuse ? "ON" : "OFF",
                     named, truthN, Double(named) * 100 / Double(max(1, truthN)), right, Double(right) * 100 / Double(max(1, named)), named - right, tModel * 1000 / Double(max(1, rows.count))))
        print(String(format: "   rare cards (<=5 training pictures): %d pictures, named %d, right %d", rare.n, rare.named, rare.right))
        if fuse {
            print("   per card (truth n, named, right | precision of calls):")
            for (c, v) in per.sorted(by: { $0.value.n > $1.value.n }) where v.n > 0 || v.called > 0 {
                print(String(format: "   %-18@ n %3d  recall %3.0f%%  named %3d right %3d | called %3d precision %3.0f%%  (train %d)", c as NSString, v.n,
                             Double(v.right) * 100 / Double(max(1, v.n)), v.named, v.right, v.called, Double(v.right) * 100 / Double(max(1, v.called)), trainBases[c] ?? 0))
            }
            print("   confusions:"); for (k, v) in conf.sorted(by: { $0.value > $1.value }).prefix(15) { print("     \(v)x \(k)") }
            try? listing.joined(separator: "\n").write(toFile: dir + "/eval-listing.tsv", atomically: true, encoding: .utf8)
        }
    }
}
