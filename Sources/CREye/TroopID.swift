import Foundation
import Vision
import CoreGraphics
import CoreML

/// Names enemy troops (Dec 19 2026, Isidro: "eye still doesnt know ground from air troop"; Dec 20: "Yes, train it" /
/// "lets make enemy recognition spotless" / "Learn from few examples").
/// Each red badge's troop is cut out (x-60..x+60, y-30..y+110 around the badge, reference px, as tools/troop-crops.py
/// does) and turned into ONE Vision feature print. That print is named three ways, best first:
///  1. the trained namer (data/troops/TroopNamer.mlmodelc: a Create ML logistic regression on the print, trained by
///     tools/troop-train.sh from our own units recoloured red, the enemy crops and the replay labels): a name counts at
///     `minConf`;
///  2. few-shot: the nearest 5 labelled pictures (prints.bin from `cr-eye troops build` + protos.bin, a few clean
///     examples of every card) vote, so a card with only 3-5 pictures can still be named: 3 votes and the nearest
///     closer than `fewShotDist`, and the namer must not strongly say another card;
///  3. otherwise unknown (nil): never a low-confidence guess.
/// Game facts weigh the namer's answer before the cut (`fuse`): their deck so far in this battle (a card already named
/// is likelier; once 8 cards are named nothing new is possible), how many units showed up together (Minions come 3,
/// a Knight 1), and, for a troop not yet named after 1.2 s, its walking speed against data/card-mechanics.json.
/// A troop keeps its name while it walks; one still unnamed is read again every 0.4 s (up to 8 reads, its namer
/// answers averaged), so it can be named later. At most `budget` reads a frame keep the read time low.
/// Air/ground comes from the card table when the name is known, else from the votes.
final class TroopID {
    struct Known { let card: String; let air: Bool?; let print: VNFeaturePrintObservation }
    private(set) var known: [Known] = []
    static let cropBox = (dx0: -60, dy0: -30, dx1: 60, dy1: 110)
    private var model: MLModel? = nil
    private(set) var modelClasses: [String] = []
    private static func env(_ k: String) -> Double? { ProcessInfo.processInfo.environment[k].flatMap(Double.init) }
    /// namer confidence for a name at sight (`CR_EYE_TROOP_CONF`); a troop read several times needs `minConfLater`
    var minConf = env("CR_EYE_TROOP_CONF") ?? 0.85
    var minConfLater = env("CR_EYE_TROOP_CONF_LATER") ?? 0.85   // troop-lab 1.4: the 0.7 mean named 61% at only 70% right on replays
    /// strict mode (troop-lab 1.4, report 17-confidence): a battle where 30%+ of the namer's reads are unsure (top 0.3-0.95
    /// after 10 reads) is an unfamiliar opponent: answers are softened (temperature `strictT`), a name at sight needs
    /// `minConfStrict`, later names need 2 reads of one card at 0.9+ and none of another, and few-shot is off.
    /// Replays: 70% -> 81% right per crop, 94% per drop; own matches flagged 8 of 72. `CR_EYE_TROOP_STRICT=0` = off.
    var strictOn = ProcessInfo.processInfo.environment["CR_EYE_TROOP_STRICT"] != "0"
    var strictT = env("CR_EYE_TROOP_T") ?? 2
    var minConfStrict = env("CR_EYE_TROOP_CONF_STRICT") ?? 0.8
    /// a single read this sure of a real card replaces the track's name (troop-lab 1.4: 95.1% right vs 85.7% sticky)
    var replaceConf = env("CR_EYE_TROOP_REPLACE") ?? 0.85
    var minConfCrowded = env("CR_EYE_TROOP_CONF_CROWDED") ?? 0.95
    /// few-shot: the nearest labelled picture must be this close (feature-print distance)
    var fewShotDist: Float = Float(env("CR_EYE_TROOP_FEWSHOT") ?? 0.62)
    var useModel = ProcessInfo.processInfo.environment["CR_EYE_TROOP_MODEL"] != "0"
    var fuse = ProcessInfo.processInfo.environment["CR_EYE_TROOP_FUSE"] != "0"
    var budget = Int(env("CR_EYE_TROOP_BUDGET") ?? 4)
    var hasModel: Bool { model != nil }

    /// Loads data/troops/prints.bin (`cr-eye troops build`), protos.bin (few-shot examples, tools/troop-train.sh) and
    /// TroopNamer.mlmodelc. Empty when all are missing: the EYE then names nothing.
    init(dir: String = ProcessInfo.processInfo.environment["CR_EYE_TROOPS"] ?? CardDB.dir + "/data/troops") {   // CR_EYE_TROOPS: a model to test
        for f in ["prints.bin", "protos.bin"] { known += TroopID.loadPrints(dir + "/" + f) }
        let url = URL(fileURLWithPath: dir + "/TroopNamer.mlmodelc")
        if FileManager.default.fileExists(atPath: url.path) {
            let cfg = MLModelConfiguration(); cfg.computeUnits = .cpuOnly   // a 768 x K linear layer: CPU is fastest
            model = try? MLModel(contentsOf: url, configuration: cfg)
            modelClasses = (model?.modelDescription.classLabels as? [String]) ?? []
        }
    }
    static func loadPrints(_ path: String) -> [Known] {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let arr = try? NSKeyedUnarchiver.unarchivedObject(ofClasses: [NSArray.self, NSDictionary.self, NSString.self, NSNumber.self, VNFeaturePrintObservation.self], from: d) as? [[String: Any]]
        else { return [] }
        return arr.compactMap { e in
            guard let c = e["card"] as? String, let p = e["print"] as? VNFeaturePrintObservation else { return nil }
            return Known(card: c, air: (e["air"] as? NSNumber)?.boolValue, print: p)
        }
    }

    static func featurePrint(_ img: CGImage) -> VNFeaturePrintObservation? {
        let r = VNGenerateImageFeaturePrintRequest()
        try? VNImageRequestHandler(cgImage: img, options: [:]).perform([r])
        return r.results?.first as? VNFeaturePrintObservation
    }

    /// A red blob this big is the unit's own body (a Balloon read as a 64-80 blob at (539,831), 16-25-16), not a
    /// badge over its head: it is cut around its centre instead, framed the way the labelled pictures show a unit
    /// under its badge (body centre ~50 px below the badge). Measured Dec 19 on the 3 Balloon frames: this framing
    /// names all 3; a square ±70 around the centre lost the one at (610,681) (t146.0).
    static let bodySize = 40
    static let bodyBox = (dx0: -60, dy0: -80, dx1: 60, dy1: 60)

    /// The troop picture for a badge at (x, y), reference px, from a reference-size frame; `body`: (x, y) is the
    /// centre of the unit itself (a big red blob).
    static func crop(_ f: Frame, x: Int, y: Int, body: Bool = false) -> CGImage? {
        let sx = CGFloat(f.w) / Layout.refW, sy = CGFloat(f.h) / Layout.refH
        let b = body ? bodyBox : cropBox
        let r = CGRect(x: CGFloat(x + b.dx0) * sx, y: CGFloat(y + b.dy0) * sy,
                       width: CGFloat(b.dx1 - b.dx0) * sx, height: CGFloat(b.dy1 - b.dy0) * sy)
            .intersection(CGRect(x: 0, y: 0, width: f.w, height: f.h))
        guard r.width > 40, r.height > 40 else { return nil }
        return f.image.cropping(to: r.integral)
    }

    // MARK: the namer

    /// The trained namer's class probabilities for one print (nil without a model).
    func modelProbs(_ p: VNFeaturePrintObservation) -> [String: Double]? {
        guard useModel, let model, p.elementCount > 0,
              let arr = try? MLMultiArray(shape: [NSNumber(value: p.elementCount)], dataType: .double) else { return nil }
        let dst = arr.dataPointer.bindMemory(to: Double.self, capacity: p.elementCount)
        p.data.withUnsafeBytes { raw in
            if p.elementType == .double { let s = raw.bindMemory(to: Double.self); for i in 0..<p.elementCount { dst[i] = s[i] } }
            else { let s = raw.bindMemory(to: Float.self); for i in 0..<p.elementCount { dst[i] = Double(s[i]) } }
        }
        guard let out = try? model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["p": arr])) else { return nil }
        return out.featureValue(for: "labelProbability")?.dictionaryValue as? [String: Double]
    }

    /// Nearest 5 labelled pictures: (cards in distance order, distances)
    func nearest(_ p: VNFeaturePrintObservation, k: Int = 5) -> [(Known, Float)] {
        var ds: [(Float, Int)] = []; ds.reserveCapacity(known.count)
        for (i, kn) in known.enumerated() { var d: Float = 0; if (try? p.computeDistance(&d, to: kn.print)) != nil { ds.append((d, i)) } }
        return ds.sorted { $0.0 < $1.0 }.prefix(k).map { (known[$0.1], $0.0) }
    }

    /// Game facts for one read (`fuse`).
    struct Context {
        var seen: [String: Int] = [:]      // cards named in this battle (tracks)
        var group = 1                      // red badges within 80 px at first sight
        var speed: Double? = nil           // px/s measured on the track (down the screen), when it has walked 1.2 s+
    }

    /// Weighs the namer's probabilities with the game facts, renormalised.
    func fused(_ probs: [String: Double], _ c: Context) -> [String: Double] {
        guard fuse else { return probs }
        var out: [String: Double] = [:]
        let deck = Set(c.seen.keys.filter { !$0.hasPrefix("_") })
        for (card, pr) in probs {
            var w = 1.0
            if !card.hasPrefix("_") {
                if deck.count >= 8 { w *= deck.contains(card) ? 1 : 0.02 }      // their 8 cards are all known
                else if deck.contains(card) { w *= 1.6 }                        // a card of theirs comes back
                if let m = TroopID.mech[card] {
                    if m.count >= 3 && c.group == 1 { w *= 0.7 }                   // a swarm shows several badges
                    if m.count == 1 && c.group >= 4 { w *= 0.6 }
                    if let v = c.speed, v > 12 {
                        if m.speed < 1 { w *= 0.1 }                                // a building does not walk
                        else if v > m.speed * 1.7 { w *= 0.3 }                     // faster than that card walks
                    }
                }
            }
            out[card] = pr * w
        }
        let s = out.values.reduce(0, +)
        return s > 0 ? out.mapValues { $0 / s } : probs
    }

    /// (card or nil, air or nil, votes of 5); `ctx` adds the game facts; `probs` (out) the fused namer answer.
    func name(_ img: CGImage, ctx: Context = Context()) -> (card: String?, air: Bool?, votes: Int) {
        guard let p = TroopID.featurePrint(img) else { return (nil, nil, 0) }
        return name(print: p, ctx: ctx).r
    }

    /// `strict`: an unfamiliar opponent (see strictOn). `single` (out): this read alone, fused (and softened when strict):
    /// its top real card and probability.
    func name(print p: VNFeaturePrintObservation, ctx: Context = Context(), prior: [String: Double]? = nil, reads: Int = 1, crowded: Bool = false,
              strict: Bool = false)
        -> (r: (card: String?, air: Bool?, votes: Int), probs: [String: Double]?, single: (card: String, p: Double)?) {
        let near = nearest(p)
        var count: [String: Int] = [:]; near.forEach { count[$0.0.card, default: 0] += 1 }
        let best = count.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }
        let airVotes = near.compactMap { $0.0.air ?? ($0.0.card == "_air" ? true : $0.0.card == "_ground" ? false : nil) }
        let up = airVotes.filter { $0 }.count, down = airVotes.count - up
        let votedAir: Bool? = down >= 4 ? false : up >= 3 ? true : nil
        var card: String? = nil
        var probs = modelProbs(p)
        var single: (card: String, p: Double)? = nil
        func soften(_ q: [String: Double]) -> [String: Double] {
            guard strict, strictT > 0 else { return q }
            let w = q.mapValues { pow($0, 1 / strictT) }; let z = w.values.reduce(0, +); return z > 0 ? w.mapValues { $0 / z } : q
        }
        if let raw = probs {
            if let top = soften(fused(raw, ctx)).max(by: { $0.value < $1.value }) { single = (top.key, top.value) }   // "_other" (not a troop) and "_mine" (my blue unit) are never names
            // averaged with the earlier reads of the same troop
            var avg = raw
            if let prior, reads > 1 { for (k, v) in prior { avg[k] = (v * Double(reads - 1) + (raw[k] ?? 0)) / Double(reads) } }
            probs = avg
            let f = soften(fused(avg, ctx))
            let need = crowded ? minConfCrowded : strict ? minConfStrict : reads > 1 ? minConfLater : minConf
            if let top = f.max(by: { $0.value < $1.value }), !top.key.hasPrefix("_"), top.value >= need { card = top.key }
            if card == nil, !crowded, !strict, let b = best, b.value >= 3, !b.key.hasPrefix("_"), let d0 = near.first?.1, d0 <= fewShotDist,
               near.first?.0.card == b.key {
                // few-shot: the namer must not strongly say another card
                let other = f.filter { $0.key != b.key && !$0.key.hasPrefix("_") }.max { $0.value < $1.value }
                if (other?.value ?? 0) < 0.5 && (f[b.key] ?? 0) * 3 >= (other?.value ?? 0) { card = b.key }
            }
        } else if let b = best, b.value >= 3, !b.key.hasPrefix("_"), let d0 = near.first?.1, d0 <= fewShotDist {
            card = b.key     // no namer: the old 3-of-5 vote, now only when the nearest print is close (review Dec 20 2026
                             // A2: with no distance cut a tower foot was always "near" something and got a name)
        }
        // "_air" / "_ground" = pictures whose labelers agreed only on flying or not
        // Unnamed: "ground" needs 4 of the 5 nearest pictures to say ground (Dec 19 review: unnamed blobs at 10k
        // came out false, and the BRAIN then answered a flyer with a ground card); air keeps the 3-vote majority.
        let air: Bool? = card.flatMap { CardDB.get($0) }.map { CardDB.flies($0) }
            ?? card.flatMap { TroopID.mech[$0]?.flying } ?? votedAir
        return ((card, air, best?.value ?? 0), probs, single)
    }

    // MARK: tracks

    private struct Track { var x, y: Int; var t, t0: Double; var x0, y0: Int; var card: String?; var air: Bool?
        var probs: [String: Double]?; var reads: Int; var lastRead: Double; var group: Int
        // troop-lab 1.4: strict-mode hits (cards read at 0.9+), a frozen building name, the still anchor (moved < 15 px since aT)
        var hits: [String: Int] = [:]; var frozen = false; var ax = 0, ay = 0; var aT = 0.0
        // troop-lab 1.6: the last 5 s of (t, x, y, free: none of mine within 110 px) and how many motion audits ran
        var ring: [(t: Double, x: Int, y: Int, free: Bool)] = []; var audits = 0 }
    /// battle familiarity (strict mode): namer reads this battle and how many were unsure (top 0.3-0.95)
    private var battleReads = 0, unsureReads = 0
    var strict: Bool { strictOn && battleReads >= 10 && unsureReads * 10 >= battleReads * 3 }
    private var tracks: [Track] = []
    private var seen: [String: Int] = [:]
    private var lastT = -1.0
    /// reads made by the last label() call (for timing)
    private(set) var lastReads = 0

    /// Labels each enemy badge, re-using the label of a badge seen within 45 px in the last 0.6 s (same troop walking).
    /// `mine`: my troops' blue badges this frame; a red badge with one of mine inside its picture is crowded (the picture
    /// may show my unit, and my cards are what the namer knows best): a name there needs `minConfCrowded` (Dec 20 2026:
    /// replays of 15 matches named my own Knight / Mini P.E.K.K.A / Musketeer as theirs when they stood together).
    /// `myDown`: my (left, right) princess tower is down (a building may then stand on my half in that lane).
    func label(_ f: Frame, _ enemies: [Blob], t: Double, mine: [Blob] = [], myDown: (Bool, Bool) = (false, false)) -> [(String?, Bool?)] {
        guard !known.isEmpty || model != nil else { return enemies.map { _ in (nil, nil) } }
        if t < lastT || t - lastT > 20 { seen = [:]; tracks = []; stills.reset(); battleReads = 0; unsureReads = 0 }      // a new battle
        lastT = t
        tracks.removeAll { t - $0.t > 0.6 || $0.t > t }
        var out: [(String?, Bool?)] = [], reads = 0
        // new badges first, then unnamed tracks, then named ones (their once-a-second re-reads take what budget is left)
        func rank(_ e: Blob) -> Int {
            guard let k = tracks.firstIndex(where: { abs($0.x - e.x) < 45 && abs($0.y - e.y) < 45 }) else { return 0 }
            return tracks[k].card == nil ? 1 : 2
        }
        let order = enemies.indices.sorted { rank(enemies[$0]) < rank(enemies[$1]) }
        var res = [(String?, Bool?)](repeating: (nil, nil), count: enemies.count)
        var trackOf = [Int?](repeating: nil, count: enemies.count)
        var claimed = Set<Int>()
        for idx in order {
            let b = enemies[idx]
            let ti = tracks.indices.filter { !claimed.contains($0) && abs(tracks[$0].x - b.x) < 45 && abs(tracks[$0].y - b.y) < 45 }
                .min { abs(tracks[$0].x - b.x) + abs(tracks[$0].y - b.y) < abs(tracks[$1].x - b.x) + abs(tracks[$1].y - b.y) }
            if let i = ti {
                claimed.insert(i); trackOf[idx] = i
                tracks[i].x = b.x; tracks[i].y = b.y; tracks[i].t = t
                tracks[i].ring.append((t, b.x, b.y, !mine.contains { abs($0.x - b.x) < 110 && abs($0.y - b.y) < 110 }))
                tracks[i].ring.removeAll { t - $0.t > 5 }
                audit(i, t)
                if abs(b.x - tracks[i].ax) > 15 || abs(b.y - tracks[i].ay) > 15 { tracks[i].ax = b.x; tracks[i].ay = b.y; tracks[i].aT = t }
                // a named track is read again at most once a second (troop-lab 1.4: the first name used to stick for good)
                if tracks[i].frozen || tracks[i].reads >= 8 || t - tracks[i].lastRead < (tracks[i].card != nil ? 1.0 : 0.4) || reads >= budget {
                    res[idx] = (tracks[i].card, tracks[i].air); continue
                }
                reads += 1
                read(i, f, b, t, crowded: crowded(b, mine))
                res[idx] = (tracks[i].card, tracks[i].air)
            } else {
                let group = enemies.filter { abs($0.x - b.x) < 80 && abs($0.y - b.y) < 80 }.count
                tracks.append(Track(x: b.x, y: b.y, t: t, t0: t, x0: b.x, y0: b.y, card: nil, air: nil, probs: nil, reads: 0, lastRead: -9, group: group,
                                    ax: b.x, ay: b.y, aT: t, ring: [(t, b.x, b.y, !mine.contains { abs($0.x - b.x) < 110 && abs($0.y - b.y) < 110 })]))
                let i = tracks.count - 1; claimed.insert(i); trackOf[idx] = i
                if reads < budget || model == nil { reads += 1; read(i, f, b, t, crowded: crowded(b, mine)) }
                res[idx] = (tracks[i].card, tracks[i].air)
            }
        }
        lastReads = reads
        // building stillness gate (troop-lab 1.2): a building name stands only on a spot still 1.5 s+ on their half
        if TroopID.buildingGate {
            for idx in enemies.indices {
                let b = enemies[idx], still = stills.update(b, t: t, building: res[idx].0.map(TroopID.isBuilding) ?? false)
                guard let c = res[idx].0, TroopID.isBuilding(c),
                      !TroopID.buildingOK(x: b.x, y: b.y, stillFor: still, myDown: myDown) else { continue }
                // the best non-building answer of the track's averaged namer reads, else unknown
                let alt = trackOf[idx].flatMap { tracks[$0].probs }?
                    .filter { !$0.key.hasPrefix("_") && !TroopID.isBuilding($0.key) && $0.value >= minConf }.max { $0.value < $1.value }?.key
                res[idx] = (alt, alt.flatMap { CardDB.get($0) }.map { CardDB.flies($0) } ?? alt.flatMap { TroopID.mech[$0]?.flying })
            }
            stills.prune(t)
        }
        out = res
        return out
    }

    // MARK: building stillness gate (troop-lab 1.2, Dec 21 2026; reports 14-buildings, 14-gated-enemycards-stats-r2)
    // 43% of building names (21k frames) sat on our half/the river or on moving blobs; gated, building presence per match
    // went 0.72 -> 0.93 precision on 36 API-checked matches with no real building lost. `CR_EYE_BUILDING_GATE=0` = off.

    static var buildingGate = ProcessInfo.processInfo.environment["CR_EYE_BUILDING_GATE"] != "0"
    static func isBuilding(_ card: String) -> Bool { CardDB.get(card)?.type == "Building" }
    /// A building name may stand at (x, y) after `stillFor` s on one spot: on their half (above the river by 30), or on my
    /// half in a lane whose princess tower is down (up to 260 below the river), and still for 1.5 s+.
    static func buildingOK(x: Int, y: Int, stillFor: Double, myDown: (Bool, Bool)) -> Bool {
        guard stillFor >= 1.5 else { return false }
        if CGFloat(y) < Layout.riverY - 30 { return true }
        let down = CGFloat(x) < Layout.refW / 2 ? myDown.0 : myDown.1
        return down && CGFloat(y) < Layout.riverY + 260
    }
    /// Spots red badges stand on: a badge within 10 px of a spot seen in the last 1.5 s (10 s for a spot that carried a
    /// building name: a Tesla hides underground) joins it; `update` returns how long the spot has been held.
    struct StillSpots {
        struct Spot { var x, y: Int; var t0, t: Double; var building: Bool }
        var spots: [Spot] = []
        mutating func reset() { spots = [] }
        mutating func update(_ b: Blob, t: Double, building: Bool) -> Double {
            if let k = spots.firstIndex(where: { abs($0.x - b.x) <= 10 && abs($0.y - b.y) <= 10 && t - $0.t <= ($0.building ? 10 : 1.5) }) {
                spots[k].t = t; spots[k].building = spots[k].building || building; return t - spots[k].t0
            }
            spots.append(Spot(x: b.x, y: b.y, t0: t, t: t, building: building)); return 0
        }
        mutating func prune(_ t: Double) { spots.removeAll { t - $0.t > ($0.building ? 10 : 1.5) } }
    }
    private var stills = StillSpots()

    /// Self-test checks for the troop-lab rules in this file.
    static func labChecks() -> [(Bool, String)] {
        var out: [(Bool, String)] = []
        // 1.2: a "Tombstone" walking down our half is never a building; one still 2 s at (360,500) on their half stays
        var sp = StillSpots(); var still = 0.0
        for k in 0..<10 { still = sp.update(Blob(x: 360, y: 700 + k * 12, size: 10), t: Double(k) * 0.2, building: true) }
        out.append((!buildingOK(x: 360, y: 808, stillFor: still, myDown: (false, false)), "1.2 moving Tombstone on our half kept its name"))
        sp = StillSpots()
        for k in 0..<11 { still = sp.update(Blob(x: 360 + k % 2, y: 500, size: 10), t: Double(k) * 0.2, building: true) }
        out.append((buildingOK(x: 360, y: 500, stillFor: still, myDown: (false, false)), "1.2 still Tombstone at (360,500) for 2 s lost its name"))
        out.append((!buildingOK(x: 360, y: 500, stillFor: 1.0, myDown: (false, false)), "1.2 building named before 1.5 s still"))
        out.append((buildingOK(x: 300, y: 760, stillFor: 2, myDown: (true, false)) && !buildingOK(x: 700, y: 760, stillFor: 2, myDown: (true, false)),
                    "1.2 fallen-tower lane exception"))
        // Tesla: back on its spot 8 s later keeps the spot's age
        sp = StillSpots(); _ = sp.update(Blob(x: 400, y: 450, size: 10), t: 0, building: true); _ = sp.update(Blob(x: 400, y: 450, size: 10), t: 2, building: true)
        out.append((sp.update(Blob(x: 401, y: 451, size: 10), t: 10, building: true) >= 10, "1.2 Tesla spot forgotten after 8 s underground"))
        out.append((isBuilding("Tombstone") && !isBuilding("Knight"), "1.2 card types"))
        // 1.4: a confident new read replaces the first name; an unsure one keeps it; a still building read wins and freezes;
        // strict mode needs 2 agreeing sure reads
        func P(_ cur: String?, _ s: (String, Double)?, _ m: String?, reads: Int = 3, strict: Bool = false, hits: [String: Int] = [:], still: Double = 0, crowded: Bool = false) -> (card: String?, frozen: Bool) {
            pick(current: cur, single: s.map { (card: $0.0, p: $0.1) }, meanCard: m, reads: reads, strict: strict, hits: hits, stillFor: still, crowded: crowded, replaceConf: 0.85, crowdedConf: 0.95)
        }
        out.append((P("Goblins", ("Archers", 0.93), nil).card == "Archers", "1.4 confident read did not replace"))
        out.append((P("Goblins", ("Archers", 0.6), nil).card == "Goblins", "1.4 unsure read replaced the name"))
        out.append((P("Goblins", ("Archers", 0.9), nil, crowded: true).card == "Goblins", "1.4 crowded read replaced at 0.9"))
        out.append((P("Goblins", ("_other", 0.99), nil).card == "Goblins", "1.4 _other replaced a name"))
        let b = P("Knight", ("Tombstone", 0.9), nil, still: 2.5); out.append((b.card == "Tombstone" && b.frozen, "1.4 still building read did not win and freeze"))
        out.append((P("Knight", ("Tombstone", 0.9), nil, still: 1).card == "Knight", "1.4 moving building read replaced a troop"))
        out.append((P(nil, ("Knight", 0.95), nil, strict: true, hits: ["Knight": 1]).card == nil, "1.4 strict named on one read"))
        out.append((P(nil, ("Knight", 0.95), nil, strict: true, hits: ["Knight": 2]).card == "Knight", "1.4 strict 2 agreeing reads not named"))
        out.append((P(nil, ("Knight", 0.95), nil, strict: true, hits: ["Knight": 2, "Valkyrie": 1]).card == nil, "1.4 strict named with a disagreeing read"))
        // 1.6: a "Tombstone" that walked 3 tiles loses its name; one that stayed keeps it; slow "Goblins" are re-picked;
        // fast ones and a slow Giant stay
        out.append((motionVerdict(card: "Tombstone", p75: 0.8, netDy: 90) == .unname, "1.6 walking Tombstone kept its name"))
        out.append((motionVerdict(card: "Tombstone", p75: 0.1, netDy: 10) == .keep, "1.6 still Tombstone lost its name"))
        out.append((mech["Goblins"].map { $0.speed >= 50 } ?? false, "1.6 Goblins not very fast in card-mechanics"))
        out.append((motionVerdict(card: "Goblins", p75: 0.6, netDy: 60) == .downweight, "1.6 slow Goblins kept"))
        out.append((motionVerdict(card: "Goblins", p75: 1.6, netDy: 150) == .keep, "1.6 fast Goblins re-picked"))
        out.append((motionVerdict(card: "Giant", p75: 0.7, netDy: 80) == .keep, "1.6 slow Giant re-picked"))
        let ring = (0..<25).map { k in (t: Double(k) * 0.2, x: 300, y: 400 + k * 6, free: true) }   // 30 px/s ~ 1.06 tiles/s
        out.append((cruise(ring).map { abs($0.p50 - 30 / tilePx) < 0.05 && $0.windows >= 3 } ?? false, "1.6 cruise speed"))
        return out
    }

    private func crowded(_ b: Blob, _ mine: [Blob]) -> Bool {
        mine.contains { abs($0.x - b.x) < 50 && $0.y - b.y > -20 && $0.y - b.y < 100 }
    }

    private func read(_ i: Int, _ f: Frame, _ b: Blob, _ t: Double, crowded: Bool = false) {
        guard let img = TroopID.crop(f, x: b.x, y: b.y, body: b.size >= TroopID.bodySize), let p = TroopID.featurePrint(img) else { return }
        var tr = tracks[i]
        tr.reads += 1; tr.lastRead = t
        var ctx = Context(seen: seen, group: tr.group)
        // the too-fast rule reads the free-walk p75 once there are 3 windows (speed from birth counts the deploy and stops)
        if let c = TroopID.cruise(tr.ring), c.windows >= 3 { ctx.speed = c.p75 * TroopID.tilePx }
        else if t - tr.t0 >= 1.2 { ctx.speed = Double(tr.y - tr.y0) / (t - tr.t0) }
        let st = strict
        let r = name(print: p, ctx: ctx, prior: tr.probs, reads: tr.reads, crowded: crowded, strict: st)
        battleReads += 1; if let q = r.single?.p, q >= 0.3, q < 0.95 { unsureReads += 1 }
        tr.probs = r.probs
        if let c = r.single, c.p >= 0.9, !c.card.hasPrefix("_") { tr.hits[c.card, default: 0] += 1 }
        let pick = TroopID.pick(current: tr.card, single: r.single, meanCard: r.r.card, reads: tr.reads, strict: st, hits: tr.hits,
                                stillFor: t - tr.aT, crowded: crowded, replaceConf: replaceConf, crowdedConf: minConfCrowded)
        if pick.card != tr.card {
            tr.card = pick.card; if let c = pick.card { seen[c, default: 0] += 1 }   // seen counts a card once per name change
            tr.air = pick.card.flatMap { CardDB.get($0) }.map { CardDB.flies($0) } ?? pick.card.flatMap { TroopID.mech[$0]?.flying } ?? r.r.air ?? tr.air
        } else { tr.air = tr.card == nil ? (r.r.air ?? tr.air) : tr.air }
        tr.frozen = pick.frozen
        if TroopID.debug {   // CR_EYE_TROOP_DBG=1: one line per namer read (where at-sight naming fails, Dec 21 2026)
            let q = r.single.map { String(format: "%@ %.2f", $0.card, $0.p) } ?? "-"
            print(String(format: "TROOPDBG t=%.2f x=%d y=%d size=%d read=%d single=%@ mean=%@ picked=%@ strict=%d crowded=%d",
                         t, b.x, b.y, b.size, tr.reads, q, r.r.card ?? "-", tr.card ?? "-", st ? 1 : 0, crowded ? 1 : 0))
        }
        tracks[i] = tr
    }
    static let debug = ProcessInfo.processInfo.environment["CR_EYE_TROOP_DBG"] != nil

    // MARK: motion re-check (troop-lab 1.6, Dec 21 2026, report 07-motion): >= 35% of "Goblins" tracks walk like slow troops
    // or junk, and 22-57% of building-named tracks moved 2+ tiles. `CR_EYE_TROOP_MOTION=0` = off.

    static var motionCheck = ProcessInfo.processInfo.environment["CR_EYE_TROOP_MOTION"] != "0"
    static let tilePx = 28.38   // reference px per tile, down the screen
    /// Free-walk speed down the screen, tiles/s: |dy| over 1.5 s windows in which none of my units came within 110 px.
    static func cruise(_ ring: [(t: Double, x: Int, y: Int, free: Bool)]) -> (p50: Double, p75: Double, windows: Int)? {
        var v: [Double] = []
        for i in ring.indices {
            guard let j = ring.indices.first(where: { $0 > i && ring[$0].t - ring[i].t >= 1.5 }) else { break }
            guard ring[i...j].allSatisfy({ $0.free }) else { continue }
            v.append(Double(abs(ring[j].y - ring[i].y)) / tilePx / (ring[j].t - ring[i].t))
        }
        guard !v.isEmpty else { return nil }
        v.sort(); return (v[v.count / 2], v[min(v.count - 1, v.count * 3 / 4)], v.count)
    }
    /// At 2 s and 4 s of a named track's life, with 3+ free-walk windows: a building that moved 2+ tiles loses its name;
    /// a very fast card (Goblins, Skeletons...) whose p75 is under 1 tile/s has its share x0.3 and is picked again. Both
    /// may be read again (a soft re-pick, never a hard veto: 14% of real Skeletons look slow).
    private func audit(_ i: Int, _ t: Double) {
        guard TroopID.motionCheck, let card = tracks[i].card, tracks[i].audits < 2, t - tracks[i].t0 >= (tracks[i].audits == 0 ? 2.0 : 4.0) else { return }
        guard let c = TroopID.cruise(tracks[i].ring), c.windows >= 3 else { return }
        tracks[i].audits += 1
        switch TroopID.motionVerdict(card: card, p75: c.p75, netDy: abs(tracks[i].y - tracks[i].y0)) {
        case .unname:
            tracks[i].card = nil; tracks[i].frozen = false; tracks[i].reads = 0; tracks[i].hits = [:]
        case .downweight:
            if var pr = tracks[i].probs {
                pr[card] = (pr[card] ?? 0) * 0.3
                let z = pr.values.reduce(0, +); if z > 0 { pr = pr.mapValues { $0 / z } }
                tracks[i].probs = pr
                let top = pr.filter { !$0.key.hasPrefix("_") }.max { $0.value < $1.value }
                tracks[i].card = top.flatMap { $0.value >= minConfLater ? $0.key : nil }
            } else { tracks[i].card = nil }
            tracks[i].hits[card] = nil; tracks[i].reads = min(tracks[i].reads, 6)
        case .keep: break
        }
    }
    enum MotionVerdict { case keep, unname, downweight }
    static func motionVerdict(card: String, p75: Double, netDy: Int) -> MotionVerdict {
        let m = mech[card]
        if isBuilding(card) || (m.map { $0.speed < 1 } ?? false) { return Double(netDy) >= 2 * tilePx ? .unname : .keep }
        if let m, m.speed >= 50, p75 < 1.0 { return .downweight }
        return .keep
    }

    /// A track's name after one more read (troop-lab 1.4, reports 02-track-labels and 17-confidence):
    ///  - a building read at `replaceConf`+ on a spot still 2 s+ (within 15 px) wins and freezes (never read again);
    ///  - strict: the first read names at the strict cut (meanCard); later, 2 reads of one card at 0.9+ and none of another;
    ///  - normal: a single read at `replaceConf`+ of a real troop (a building only by the still rule above) replaces the name (`crowdedConf` when one of mine is in
    ///    the picture); else the running mean's name (meanCard, cut `minConfLater`); else the name stays.
    static func pick(current: String?, single: (card: String, p: Double)?, meanCard: String?, reads: Int, strict: Bool,
                     hits: [String: Int], stillFor: Double, crowded: Bool, replaceConf: Double, crowdedConf: Double) -> (card: String?, frozen: Bool) {
        if let s = single, !s.card.hasPrefix("_"), isBuilding(s.card), s.p >= replaceConf, stillFor > 2 { return (s.card, true) }
        if strict {
            if reads <= 1, let m = meanCard { return (m, false) }
            if hits.count == 1, let h = hits.first, h.value >= 2 { return (h.key, false) }
            return (current, false)
        }
        if let s = single, !s.card.hasPrefix("_"), !isBuilding(s.card), s.p >= (crowded ? crowdedConf : replaceConf) { return (s.card, false) }
        if let m = meanCard { return (m, false) }
        return (current, false)
    }

    // MARK: card facts (data/card-mechanics.json): units per card, walking speed down the screen, flying

    struct Mech { let count: Int; let speed: Double; let flying: Bool }
    static let mech: [String: Mech] = {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/card-mechanics.json")),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let cards = j["cards"] as? [String: [String: Any]] else { return [:] }
        var out: [String: Mech] = [:]
        for (name, c) in cards {
            let units = (c["units"] as? [[String: Any]]) ?? []
            let n = units.reduce(0) { $0 + (($1["count"] as? Int) ?? 1) }
            let sp = units.compactMap { $0["px_per_s_down"] as? Double }.max() ?? 0
            let fl = units.first.flatMap { $0["flying"] as? Bool } ?? false
            out[name] = Mech(count: max(1, n), speed: sp, flying: fl)
        }
        return out
    }()
}

extension CardDB {
    /// Flying units (Minions, Bats, Balloon, dragons, Lava Hound...): from the table's tags, else known names.
    static func flies(_ r: CardRecord) -> Bool {
        if r.air == true { return true }
        let k = r.key.replacingOccurrences(of: "-", with: "")
        return ["minions", "minionhorde", "megaminion", "bats", "balloon", "babydragon", "infernodragon", "electrodragon",
                "skeletondragons", "lavahound", "superlavahound", "phoenix", "flyingmachine"].contains(k)
    }
}
