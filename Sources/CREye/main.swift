import ApplicationServices
import AppKit
import CoreGraphics
import Foundation

// cr-eye: watches Clash Royale in the iPhone Mirroring window and suggests moves. It NEVER taps or clicks.
setvbuf(stdout, nil, _IOLBF, 0)  // line by line, also through a pipe
let home = ProcessInfo.processInfo.environment["CR_EYE_HOME"] ?? (NSHomeDirectory() + "/Desktop/cr-eye")
let templateDir = home + "/templates"
var args = Array(CommandLine.arguments.dropFirst())
let cmd = args.isEmpty ? "help" : args.removeFirst()

func opt(_ name: String, _ def: Double) -> Double {
    if let i = args.firstIndex(of: name), i + 1 < args.count, let v = Double(args[i + 1]) { return v }
    return def
}
func flag(_ name: String) -> Bool { args.contains(name) }
func sopt(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
// --phone http://localhost:PORT : play a phone at home through iPhone Mirror 2's engine instead of the Mirroring window
if let u = sopt("--phone") {
    PhoneLink.shared = PhoneLink(base: u)
    print(Board.on ? "HANDS: the Clash Finger board taps and drags (\(Board.host!))" : "HANDS: no board answered; touches go through WebDriverAgent")
}
let onPhone = PhoneLink.shared != nil
func json<T: Encodable>(_ v: T) -> String {
    let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
    return String(data: try! e.encode(v), encoding: .utf8)!
}
func line(_ s: GameState, _ g: Suggestion) -> String {
    let hp = { (v: Int?) in v.map(String.init) ?? "-" }
    let mv = g.action == "play" ? "PLAY \(g.card!) @ \(g.spot!)" : "WAIT"
    return String(format: "%6.1fs %@ elix %@ | me %@/%@ them %@/%@ | %@ | %@ — %@ [%@] %.0fms",
                  s.t, s.timer ?? "-:--", s.elixir.map(String.init) ?? "-", hp(s.myLeft), hp(s.myRight), hp(s.enemyLeft), hp(s.enemyRight),
                  s.hand.joined(separator: ","), mv, g.reason, g.rule, s.ms)
}

if ["watch", "play", "grab", "tap", "swipe"].contains(cmd) { _ = NSApplication.shared; _ = CGMainDisplayID() }  // ScreenCaptureKit needs a window-server connection
// First run from Terminal (Play Clash.command): ask macOS for the two permissions instead of failing quietly.
if ["watch", "play", "grab", "tap", "swipe"].contains(cmd) && !onPhone && !CGPreflightScreenCaptureAccess() {
    _ = CGRequestScreenCaptureAccess()
    print("cr-eye needs Screen Recording: System Settings > Privacy & Security > Screen & System Audio Recording > turn on Terminal (or the app running this), then start again.")
    exit(1)
}
if !onPhone && (cmd == "tap" || cmd == "swipe" || (cmd == "play" && !CommandLine.arguments.contains("--dry"))) &&
    !AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary) {
    print("HANDS needs Accessibility to move the pointer: System Settings > Privacy & Security > Accessibility > turn on Terminal (or the app running this), then start again.")
    exit(1)
}

switch cmd {
case "read":
    // cr-eye read a.png b.png ... [--brain]
    // --account <name>: read with that account's deck (data/decks/<name>.json)
    let eye = Eye(templateDir: templateDir), brain = Brain()
    let acctArg = args.firstIndex(of: "--account").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    if let a = acctArg, let d = Account.deck(a) { eye.useDeck(d) }
    if flag("--any") { eye.useAnyDeck() }
    // --async-ocr: the phone's background number reads (Eye.asyncOCR); each picture is read 3 more times, 0.4 s apart, so its own numbers come back
    eye.asyncOCR = flag("--async-ocr")
    for p in args where !p.hasPrefix("--") && p != acctArg {
        guard let f = Frame.load(p) else { print("cannot read \(p)"); continue }
        var s = eye.read(f)
        for _ in 0..<3 where eye.asyncOCR && s.battle { usleep(400_000); s = eye.read(f) }   // the 2nd read starts this picture's job, the 3rd takes it
        if flag("--brain") { print(p + "\t" + line(s, brain.decide(s))) } else { print(p + "\t" + json(s)) }
    }

case "cut":
    // cr-eye cut frame.png <0-3|next> "<Card Name>"  -> templates/hand|next/<name>/<stamp>.png
    guard args.count >= 3, let f = Frame.load(args[0]) else { print("usage: cr-eye cut frame.png <0-3|next> \"Card Name\""); exit(2) }
    let isNext = args[1] == "next"
    let r = isNext ? Layout.nextCard : Layout.cards[Int(args[1])!]
    let dir = "\(templateDir)/\(isNext ? "next" : "hand")/\(args[2])"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let out = "\(dir)/\((args[0] as NSString).lastPathComponent.replacingOccurrences(of: ".png", with: ""))-\(args[1]).png"
    Frame.write(f.crop(r)!, to: out); print("saved \(out)")

case "replay":
    // cr-eye replay matches/x.jsonl [--hands] : run the current BRAIN on a logged match (no window needed)
    struct Line: Codable { let state: GameState }
    let brain = Brain(); var last: Suggestion? = nil, giantSeen = false, bSeen = 0
    brain.setMyDeck(Account.deck(sopt("--account") ?? "account-a") ?? [])   // live play sets it; --account picks the deck for replays
    // --hands: also run a dry HANDS on every battle frame (no taps) and print what it would play or refuse, and why
    let dryHands: Hands? = flag("--hands") ? Hands() : nil
    dryHands?.dry = true; dryHands?.minGap = Rules.load().minGap
    var skipNote = "", nPlayed = 0, nSkipped = 0
    // enemy tracking (Dec 19 2026): how many of their drops the BRAIN saw and named; --relabel: names from the saved
    // frames with the current troop reader instead of the log's
    let review = ElixirReview()
    brain.onDrop = { t, c, n, b in review.drop(t: t, cost: c, named: n, before: b) }
    brain.onName = { d, n, t in review.named(dropT: d, name: n, t: t) }
    struct RLine: StateLine { var state: GameState }
    var rlines = (try String(contentsOfFile: args[0], encoding: .utf8)).split(separator: "\n").compactMap { l in
        (try? JSONDecoder().decode(Line.self, from: Data(l.utf8)).state).map { RLine(state: $0) } }
    if flag("--relabel") { ElixirReview.relabelTroops(&rlines, PlaysReplay.frames(String(args[0].dropLast(6)))) }
    for st in rlines.map(\.state) {
        let g = brain.decide(st)
        if let h = dryHands, st.battle, g.action == "play" {
            switch h.act(g, st, t: st.t) {
            case .played(let what): nPlayed += 1; skipNote = ""
                print(String(format: "%6.1fs  >> HANDS %@", st.t, what))
            case .skipped(let why): nSkipped += 1
                if why + (g.card ?? "") != skipNote { skipNote = why + (g.card ?? ""); print(String(format: "%6.1fs  ! HANDS skipped %@ (%d,%d): %@", st.t, g.card ?? "?", g.x ?? 0, g.y ?? 0, why)) }
            }
        }
        if brain.giant != nil && !giantSeen { print(String(format: "%6.1fs  my Giant found at (%d,%d)", st.t, brain.giant!.x, brain.giant!.y)) }
        giantSeen = brain.giant != nil
        if brain.buildings.count != bSeen { bSeen = brain.buildings.count; print(String(format: "%6.1fs  enemy buildings: %@", st.t, brain.buildings.map { "(\($0.x),\($0.y))" }.joined(separator: " "))) }
        if g != last, st.battle { print(line(st, g)); last = g }
    }
    if dryHands != nil { print("HANDS (dry): \(nPlayed) plays, \(nSkipped) frames refused") }
    let tr = review.trackingScore()
    print(tr.summary); print("  drops: " + tr.dropList.joined(separator: "; "))

case "tap":
    // cr-eye tap X Y  (reference px of the 964 x 1448 frame) : one menu tap; refused while a battle is on screen
    guard args.count >= 2, let x = Double(args[0]), let y = Double(args[1]) else { print("usage: cr-eye tap X Y"); exit(2) }
    let cap: FrameSource = PhoneLink.shared.map { PhoneStream($0) } ?? WindowCapture(); try await cap.start(fps: 5)
    var img: CGImage? = nil
    for _ in 0..<40 where img == nil { try await Task.sleep(nanoseconds: 100_000_000); img = cap.take() }
    await cap.stop()
    guard let img else { print("no frame"); exit(1) }
    if Eye.isBattle(Frame(img)) { print("refused: a battle is on screen (HANDS only drags cards in a battle)"); exit(1) }
    if let why = Menus.notGuest(Frame(img)) { print("refused: not an allowed account (\(why)). Nothing tapped."); exit(1) }
    print(Hands.tap(CGFloat(x), CGFloat(y)) ? "tapped (\(Int(x)),\(Int(y)))" : "no Mirroring window")

case "deck":
    // The deck changer's first half: show the deck in data/deck.json with each card's role. Reading the collection
    // and swapping cards needs the Cards screen on the mirror (next step), so --apply changes nothing yet.
    let deck = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/deck.json")))) ?? []
    for c in deck { let r = CardDB.get(c); print("  \(c)  \(r.map { "\($0.elixir) elixir, " + $0.tags.joined(separator: " ") } ?? "not in the card table")") }
    // --suggest [collection.json]: the deck the chooser would build from the owned cards ({"Card": level, ...})
    if CommandLine.arguments.contains("--suggest") {
        let path = args.first { $0.hasSuffix(".json") } ?? (CardDB.dir + "/data/collection.json")
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)), let owned = try? JSONDecoder().decode([String: Int].self, from: d)
        else { print("No collection yet (\(path)): it is read from the Cards screen."); break }
        DeckChooser.loadForms(sopt("--account") ?? "account-a")
        let pick = DeckChooser.fromUltimate(owned) ?? DeckChooser.choose(owned)   // the ultimate deck + its swaps first
        print("Suggested deck: " + pick.deck.joined(separator: ", ")); pick.why.forEach { print("  " + $0) }
        let out = Set(deck.map(CardDB.norm)), inn = Set(pick.deck.map(CardDB.norm))
        print("Swaps: " + (out == inn ? "none" : "out " + deck.filter { !inn.contains(CardDB.norm($0)) }.joined(separator: ", ") + " / in " + pick.deck.filter { !out.contains(CardDB.norm($0)) }.joined(separator: ", ")))
    }
    // --apply (Clash Hands' Pick deck): pick the best deck from the owned cards and paste it into the game through a
    // copy-deck link (DeckPaste). Only from the home screen; the owned cards come from data/collection.json (read from
    // the Cards screen with `cr-eye collection --save`).
    // --restore <account>: paste that account's saved deck (data/decks/<account>.json) back into the open deck slot
    // (Dec 19 2026: an early Pick deck had pasted account-a's cards into account-c's deck 6)
    if let a = sopt("--restore") {
        guard let link = PhoneLink.shared, let d = Account.deck(a), (try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/decks/\(a).json"))) != nil
        else { print("Need --phone and data/decks/\(a).json. Nothing was tapped."); break }
        let words = DeckPaste.words(link).map { $0.0.lowercased() }
        if words.contains(where: { $0.contains("time left") }) { print("A battle is on. Nothing was tapped."); break }
        print("Restoring \(a)'s deck: " + d.joined(separator: ", "))
        print(DeckPaste.paste(d, link: link, log: { print($0) }) ? "Restored." : "Not restored.")
        break
    }
    if CommandLine.arguments.contains("--apply") {
        // One card list and one deck per account (Isidro, Dec 19 2026: on account-c "it also tried using deck with level 12
        // cards"): the account comes from the name on the home screen, its cards from data/collections/<name>.json
        // (account-a: data/collection.json), and its deck is saved to data/decks/<name>.json. No name on screen, or no
        // card list for that account = nothing is pasted, so one account's deck never lands on another.
        guard let link = PhoneLink.shared else { print("No phone link (--phone URL). Nothing was tapped."); break }
        let words = DeckPaste.words(link).map { $0.0 }
        guard !words.isEmpty else { print("No picture of the screen. Nothing was tapped."); break }
        if words.contains(where: { $0.lowercased().contains("time left") }) { print("A battle is on: pick the deck after it. Nothing was tapped."); break }
        let accounts = Account.current
        guard let acct = words.lazy.compactMap({ accounts.match($0) }).first else {
            print("Open the home screen (the account name must show) and press Pick deck again. Nothing was tapped."); break }
        let cp = CardDB.dir + (acct == "account-a" ? "/data/collection.json" : "/data/collections/\(acct).json")
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: cp)), let owned = try? JSONDecoder().decode([String: Int].self, from: d), owned.count >= 8
        else { print("No card list for \(acct) yet (\(cp.replacingOccurrences(of: CardDB.dir + "/", with: ""))): its deck stays as it is. Nothing was tapped."); break }
        DeckChooser.loadForms(acct)
        let pick = DeckChooser.fromUltimate(owned) ?? DeckChooser.choose(owned)
        print("Account \(acct), \(owned.count) cards. Best deck: " + pick.deck.joined(separator: ", ")); pick.why.forEach { print("  " + $0) }
        if DeckPaste.paste(pick.deck, link: link, log: { print($0) }) {
            try? FileManager.default.createDirectory(atPath: CardDB.dir + "/data/decks", withIntermediateDirectories: true)
            try? JSONEncoder().encode(pick.deck).write(to: URL(fileURLWithPath: CardDB.dir + "/data/decks/\(acct).json"))
            if acct == "account-a" { try? JSONEncoder().encode(pick.deck).write(to: URL(fileURLWithPath: CardDB.dir + "/data/deck.json")) }
            print("Deck pasted and saved to data/decks/\(acct).json: the BRAIN plays with it from the next match.")
        }
    }

case "collection":
    // cr-eye collection shot.png [--fit "Name,Name,..."] : read owned cards + levels from a Collection screenshot.
    // --fit gives the names of the cells in reading order (left to right, top to bottom; "-" = unknown) to measure
    // the picture window once (data/collection-fit.json).
    guard let path = args.first(where: { $0.hasSuffix(".png") }), let fr = Frame.load(path) else { print("usage: cr-eye collection shot.png [--fit names]"); break }
    let cells = Collection.cells(fr)
    print("\(cells.count) owned cards on screen")
    if flag("--debug") { for (t, r) in Collection.ocrAll(fr) { print(String(format: "  ocr %@ at x %.0f-%.0f y %.0f-%.0f", t, r.minX, r.maxX, r.minY, r.maxY)) } }
    if let names = sopt("--fit")?.split(separator: ",").map({ String($0).trimmingCharacters(in: .whitespaces) }) {
        let known = zip(cells, names).compactMap { c, n -> (CGImage, String)? in n == "-" ? nil : fr.crop(c.art).map { ($0, n) } }
        let fit = Collection.fit(known)
        print(String(format: "picture window x %.0f y %.0f w %.0f h %.0f, mean distance %.3f over %d cards", fit.x, fit.y, fit.w, fit.h, fit.score, known.count))
        try? JSONEncoder().encode(fit).write(to: URL(fileURLWithPath: CardDB.dir + "/data/collection-fit.json"))
    }
    guard let fit = Collection.savedFit else { print("no data/collection-fit.json yet: run with --fit first"); break }
    let got = Collection.read(fr, fit: fit)
    for r in got { print(String(format: "  %@  level %d  (%.2f, next %@)", r.name, r.level, r.conf, r.second)) }
    // --save: merge into data/collection.json (a card read with level 0 keeps its saved level)
    if flag("--save") {
        let cp = CardDB.dir + "/data/collection.json"
        var owned = (try? JSONDecoder().decode([String: Int].self, from: Data(contentsOf: URL(fileURLWithPath: cp)))) ?? [:]
        for r in got where r.conf >= 0.25 { owned[r.name] = r.level > 0 ? r.level : (owned[r.name] ?? 1) }
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .prettyPrinted]
        try? e.encode(owned).write(to: URL(fileURLWithPath: cp)); print("saved \(owned.count) cards to data/collection.json")
    }

case "swipe":
    // cr-eye swipe X1 Y1 X2 Y2 (reference px): one menu swipe, e.g. to scroll the card collection; refused in a battle
    let v = args.compactMap { Double($0) }
    guard v.count >= 4 else { print("usage: cr-eye swipe X1 Y1 X2 Y2"); break }
    let cap: FrameSource = PhoneLink.shared.map { PhoneStream($0) } ?? WindowCapture(); try await cap.start(fps: 5)
    var img: CGImage? = nil
    for _ in 0..<40 where img == nil { try await Task.sleep(nanoseconds: 100_000_000); img = cap.take() }
    await cap.stop()
    if let img, Eye(templateDir: templateDir).read(Frame(img), t: 0).battle { print("refused: a battle is on screen"); break }
    if let img, let why = Menus.notGuest(Frame(img)) { print("refused: not the guest account (\(why)). Nothing tapped."); break }
    guard img != nil else { print("refused: no picture of the screen. Nothing tapped."); break }
    let ok = PhoneLink.shared.map { $0.post("/touch", ["fingers": [[$0.point(CGPoint(x: v[0], y: v[1])) + [0], $0.point(CGPoint(x: v[2], y: v[3])) + [450]]]]) }
        ?? Hands.swipe(CGPoint(x: v[0], y: v[1]), CGPoint(x: v[2], y: v[3]))
    print(ok ? "swiped" : "no window")

case "phonemap":
    // cr-eye phonemap IN.jpg OUT.png [--size 1032x1376] : one raw device frame -> the 964 x 1448 reference frame, with the
    // pieces of data/phone-profile.json for that screen size (points; default: the picture's own size). Offline check.
    // cr-eye phonemap --size 1032x1376 --point X Y [X Y ...] : where reference points land on the device (what a touch
    // would hit; nothing is touched).
    var size: CGSize? = nil
    if let s = sopt("--size") {
        let v = s.lowercased().split(separator: "x").compactMap { Double($0) }
        guard v.count == 2 else { print("--size wants WxH, e.g. 1032x1376"); exit(2) }
        size = CGSize(width: v[0], height: v[1])
    }
    if let i = args.firstIndex(of: "--point") {
        guard let size else { print("--point needs --size WxH (the device screen in points)"); exit(2) }
        let prof = PhoneProfile.load(size: size)
        let v = args[(i + 1)...].prefix { Double($0) != nil }.compactMap { Double($0) }
        print("profile \(prof.key): " + prof.pieces.map(\.name).joined(separator: ", "))
        for k in stride(from: 0, to: v.count - 1, by: 2) {
            let p = CGPoint(x: v[k], y: v[k + 1]), d = prof.toDevice(p)
            let on = prof.pieces.last(where: { $0.ref.contains(p) })?.name ?? "outside every piece (nearest used)"
            print(String(format: "  ref (%.0f, %.0f) -> device (%.1f, %.1f)  [%@]", p.x, p.y, d.x, d.y, on))
        }
        break
    }
    guard args.count >= 2, let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[0]) as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { print("usage: cr-eye phonemap IN.jpg OUT.png [--size WxH]"); exit(2) }
    let size2 = size ?? CGSize(width: img.width, height: img.height)
    let prof = PhoneProfile.load(size: size2)
    guard let out = PhoneStream.toReference(img, prof, size: size2) else { print("could not compose"); exit(1) }
    Frame.write(out, to: args[1])
    print("saved \(args[1]) (\(out.width)x\(out.height)) from \(img.width)x\(img.height), profile \(prof.key): " + prof.pieces.map(\.name).joined(separator: ", "))

case "fitart":
    // cr-eye fitart : make hand + next-card templates for all 120 cards from data/card-art (see ArtTemplates.swift)
    ArtTemplates.build(templateDir: templateDir)

case "adapt-test":
    // cr-eye adapt-test REF.png ... [--rounds 6] : the Eye's deck adapter (Clash Pilot) on saved reference frames, starting
    // from data/deck.json; prints when it switches to every card and the deck it learns. Offline.
    let files = args.dropFirst().filter { !$0.hasPrefix("--") && Int($0) == nil }
    let e = Eye(templateDir: templateDir); e.autoAdapt = true
    var learned: [String]? = nil; e.onDeck = { learned = $0 }
    var n = 0
    outer: for _ in 0..<Int(opt("--rounds", 6)) { for p in files {
        guard let fr = Frame.load(p) else { continue }
        let st = e.read(fr); e.adapt(st); n += 1
        if learned != nil { break outer } } }
    print(learned.map { "learned after \(n) reads: " + $0.joined(separator: ", ") } ?? "no deck learned in \(n) reads (adapting: \(e.adaptingDeck))")

case "chores":
    // cr-eye chores --phone http://localhost:PORT : one round of between-match chores now (free Pass Royale rewards, gold
    // upgrades), from the home screen. Same rules as in play: upgradeWithGold accounts only (it trusts --account, default account-a).
    guard let link = PhoneLink.shared, Chores.spots(link.size) != nil else { print("needs --phone and data/chores-<WxH>.json for that screen"); break }
    guard Account.current.upgradeWithGold.contains(sopt("--account") ?? "account-a") else { print("account not in upgradeWithGold"); break }
    Chores.run(link, played: 0, account: sopt("--account") ?? "account-a") { print($0) }   // account: auto-deck's gold order

case "menu-device":
    // cr-eye menu-device RAW.jpg ... [--size 1032x1376] : the iPad's menus read from raw device frames (MenusDevice)
    MenusDevice.cli(args)
case "menu":
    // cr-eye menu a.png ... : which menu screen each saved frame shows (home / result / trophyRoad / other)
    for a in args { guard let f = Frame.load(a) else { continue }; print(a.split(separator: "/").last!, Menus.read(f), Eye.isBattle(f) ? "(battle)" : "") }

case "pix":
    // cr-eye pix <png> X0 X1 Y0 Y1 : per row, the gold-pixel count and the colour in the middle (reference px; debugging)
    guard let f = Frame.load(args[0]) else { print("cannot read"); exit(1) }; let v = args[1...4].map { Int($0)! }
    for y in stride(from: v[2], through: v[3], by: 2) {
        var gold = 0
        for x in v[0]...v[1] { let (px, py) = f.p(CGFloat(x), CGFloat(y)); if Eye.isBadgeGold(f.rgb(px, py)) { gold += 1 } }
        let (mx, my) = f.p(CGFloat((v[0] + v[1]) / 2), CGFloat(y)); print(y, gold, f.rgb(mx, my))
    }

case "troops":
    // cr-eye troops build : data/troops/labels.json + crops -> prints.bin (the troop detector's memory)
    // cr-eye troops test  : leave-one-out accuracy of names and air/ground on the labelled pictures
    let dir = CardDB.dir + "/data/troops"
    struct L: Decodable { let file: String; let card: String; let air: Bool? }
    guard let ld = try? Data(contentsOf: URL(fileURLWithPath: dir + "/labels.json")), let labels = try? JSONDecoder().decode([L].self, from: ld) else {
        print("no data/troops/labels.json"); exit(1) }
    if args.first == "build" {
        var out: [[String: Any]] = []
        for l in labels {
            guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: dir + "/crops/" + l.file) as CFURL, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil), let p = TroopID.featurePrint(img) else { continue }
            var e: [String: Any] = ["card": l.card, "print": p]; if let a = l.air { e["air"] = NSNumber(value: a) }
            out.append(e)
        }
        let d = try NSKeyedArchiver.archivedData(withRootObject: out, requiringSecureCoding: true)
        try d.write(to: URL(fileURLWithPath: dir + "/prints.bin")); print("prints.bin: \(out.count) labelled troop pictures")
    } else {
        let id = TroopID(); var nOK = 0, nNamed = 0, nCard = 0, aOK = 0, aN = 0, flyN = 0, flyOK = 0, flyFalse = 0
        var wrong: [String: Int] = [:]
        for (i, k) in id.known.enumerated() {
            // leave this picture out: compare it with all the others
            var ds: [(Float, Int)] = []
            for (j, o) in id.known.enumerated() where j != i { var d: Float = 0; if (try? k.print.computeDistance(&d, to: o.print)) != nil { ds.append((d, j)) } }
            let near = ds.sorted { $0.0 < $1.0 }.prefix(5).map { id.known[$0.1] }
            var c: [String: Int] = [:]; near.forEach { c[$0.card, default: 0] += 1 }
            let best = c.max { $0.value < $1.value }
            let guess = (best?.value ?? 0) >= 3 && !(best?.key.hasPrefix("_") ?? true) ? best?.key : nil
            if !k.card.hasPrefix("_") { nCard += 1; if let g = guess { nNamed += 1; if g == k.card { nOK += 1 } else { wrong["\(k.card) -> \(g)", default: 0] += 1 } } }
            let truthAir = k.air ?? (k.card == "_air" ? true : k.card == "_ground" ? false : nil)
            let av = near.compactMap { $0.air ?? ($0.card == "_air" ? true : $0.card == "_ground" ? false : nil) }
            if let ta = truthAir, av.count >= 3 { aN += 1; let g = av.filter { $0 }.count * 2 > av.count; if g == ta { aOK += 1 }; if ta { flyN += 1; if g { flyOK += 1 } } else if g { flyFalse += 1 } }
        }
        print("\(id.known.count) pictures. Names: \(nNamed) of \(nCard) named, \(nOK) right (\(nNamed > 0 ? nOK * 100 / nNamed : 0)% of named). Air/ground: \(aOK) of \(aN) right (\(aN > 0 ? aOK * 100 / aN : 0)%). Flyers caught: \(flyOK) of \(flyN); ground called flying: \(flyFalse).")
        for (k, v) in wrong.sorted(by: { $0.value > $1.value }).prefix(8) { print("  wrong \(v)x: \(k)") }
    }

case "elixir-review":
    // cr-eye elixir-review [match.jsonl] : how good the guess of their elixir was in the last match (or the one named)
    let dir = home + "/matches"
    let logs = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".jsonl") && $0 != "results.jsonl" }.sorted()
    var pick = args.first { $0.hasSuffix(".jsonl") }.map { $0.hasPrefix("/") ? $0 : dir + "/" + ($0 as NSString).lastPathComponent }
    if pick == nil { pick = logs.reversed().map { dir + "/" + $0 }.first { (try? String(contentsOfFile: $0, encoding: .utf8))?.split(separator: "\n").count ?? 0 > 100 } }
    guard let pick, let e = ElixirReview.replay(pick, relabel: flag("--relabel")) else { print("No match log to review."); exit(1) }
    print((pick as NSString).lastPathComponent + ": " + e.summary)
    if let tr = e.tracking { print("  " + tr.summary); print("  drops: " + tr.dropList.joined(separator: "; ")) }
    for f in e.fixes { print("  fix: " + f) }
    if e.fixes.isEmpty { print("  No fix needed.") }
case "loss-review":
    // cr-eye loss-review [--top N] [--min 3] [--print] : every LOST match (Mac + phone logs): when my towers lost big
    // chunks, what was near, what my bot did; ranked report in outbox/, counter suggestions in data/counters/learned-losses.json
    // (Isidro, Dec 19 2026: "learn from losses"). The work is tools/loss-review.py.
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    p.arguments = [home + "/tools/loss-review.py", "--home", home] + args
    try p.run(); p.waitUntilExit(); exit(p.terminationStatus)
case "plays":
    // cr-eye plays <match folder> : deploy clocks and spell flames seen in each saved frame (Plays.swift)
    guard let folder = args.first else { print("usage: cr-eye plays <match folder>"); exit(1) }
    for (t, f) in PlaysReplay.frames(folder) {
        let c = Plays.clocks(f), fl = Plays.flames(f)
        if c.isEmpty && fl.isEmpty { continue }
        print(String(format: "%.1f", t) + " " + c.map { "\($0.enemy.map { $0 ? "THEIR" : "my" } ?? "?") clock \($0.x),\($0.y) fill \($0.fill)" }.joined(separator: "; ")
              + (fl.isEmpty ? "" : " | " + fl.map { "flame \($0.x),\($0.y) size \($0.size)" }.joined(separator: "; ")))
    }
case "results":
    // cr-eye results [--backfill] : the win record and what differs between wins and losses (matches/results.jsonl)
    if flag("--backfill") { print("Added \(ResultTracker.backfill(dir: home + "/matches")) results from older match logs (towers only).") }
    print(ResultTracker.report(dir: home + "/matches"))
case "trials":
    // cr-eye trials [--seed] [--check] : rule A/B trials, A (rule on) vs B (rule off) win rates (RuleTrials.swift)
    if flag("--check") { let bad = RuleTrials.check(); print(bad.isEmpty ? "trials check: PASS" : "trials check FAIL: " + bad.joined(separator: "; ")); exit(bad.isEmpty ? 0 : 1) }
    if flag("--seed") { print(RuleTrials.seed(path: home + "/data/rule-trials.json", matchesDir: home + "/matches")) }
    print(RuleTrials.report(path: home + "/data/rule-trials.json", matchesDir: home + "/matches"))
case "selftest":
    exit(SelfTest.run(home: home) ? 0 : 1)

case "grab":
    // cr-eye grab out.png : one frame from the live window
    let cap: FrameSource = PhoneLink.shared.map { PhoneStream($0) } ?? WindowCapture()
    try await cap.start(fps: 5)
    var img: CGImage? = nil
    for _ in 0..<40 where img == nil { try await Task.sleep(nanoseconds: 100_000_000); img = cap.take() }
    await cap.stop()
    guard let img else { print("no frame"); exit(1) }
    Frame.write(img, to: args.first ?? "grab.png"); print("saved \(args.first ?? "grab.png") \(img.width)x\(img.height)")

case "watch", "play":
    // cr-eye watch [--fps 6] [--seconds 0=forever] [--ocr-every 2]
    // cr-eye play  [same] [--dry] [--max-opp 1500] : watch + HANDS (card drags only, guest account only)
    let fps = Int(opt("--fps", 6)), secs = opt("--seconds", 0)
    let eye = Eye(templateDir: templateDir); eye.smooth = true; eye.ocrEvery = Int(opt("--ocr-every", 2))
    let brain = Brain(), log = MatchLog(dir: home + "/matches")
    let results = ResultTracker(dir: home + "/matches")      // win or not + what helps the win rate (results.jsonl)
    // a deck repair in the Eye (one off-list card seen 4 times) reaches the Brain and this match's results row too
    eye.onDeck = { d in brain.setMyDeck(d); results.setDeck(d) }
    // fine-tune after every match (Isidro, Dec 19 2026: "fine tune with every match"): tools/auto-tune.py in the
    // background as soon as the match's row is in results.jsonl (that happens once the home screen's trophies settle,
    // the next battle starts, or the run ends), told which match and account it is. One at a time.
    let tuneQueue = DispatchQueue(label: "cr-eye.auto-tune"), tuneGroup = DispatchGroup()
    func autoTune(log stamp: String, account acct: String?) {
        tuneQueue.async(group: tuneGroup) {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            p.arguments = [CardDB.dir + "/tools/auto-tune.py", "--log", stamp] + (acct.map { ["--account", $0] } ?? [])
            p.currentDirectoryURL = URL(fileURLWithPath: CardDB.dir)
            let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
            guard (try? p.run()) != nil else { print(">> auto-tune did not start"); return }
            let out = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            if let o = String(data: out, encoding: .utf8), !o.isEmpty { print(">> " + o.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
    }
    results.onWrite = { r in
        print("=== result: \(r.note) ===")
        if let d = try? JSONEncoder().encode(r), let j = String(data: d, encoding: .utf8) { print("@result " + j) }
        if let e = r.elixir { print("=== elixir review: \(e.summary) ==="); for f in e.fixes { print("    fix: " + f) }
            if let tr = e.tracking { print("=== enemy tracking: \(tr.summary) ===") } }
        autoTune(log: r.log, account: r.account)
        AutoDeckMac.noteResult(account: r.account, deck: r.deck, result: r.result)   // auto-deck: judge a switched deck
    }
    var enemyDrops: [EnemyDrop] = []                         // their plays since the last log line (EnemyRead)
    var spends: [(t: Double, cost: Int)] = []   // their recent plays, for the "laugh at a failed push" emote
    brain.onDrop = { t, c, n, b in
        results.review.drop(t: t, cost: c, named: n, before: b)
        enemyDrops.append(EnemyDrop(t: t, card: n, cost: c, before: (b * 10).rounded() / 10)); spends.append((t, c))
    }
    brain.onName = { d, n, t in results.review.named(dropT: d, name: n, t: t) }   // a drop named after it was counted
    let hands: Hands? = cmd == "play" ? Hands() : nil
    hands?.minGap = Rules.load().minGap   // Rules panel: seconds between two drags
    hands?.dry = flag("--dry")
    let accounts = Account.current
    var account: String? = nil                       // the allowed account last seen on the home screen
    var accountFrom = ""                             // how it is known: home, hand, deck, trophies (the weakest)
    var homeMiss: (name: String, n: Int) = ("", 0)   // a home-screen name no account matches, and how often in a row
    var oppSeen: (v: Int, n: Int) = (0, 0)           // the opponent's trophies and how many frames in a row read the same
    var unreadHand = 0                               // frames in a row with 3+ unreadable hand cards
    /// The account is known (or changed): its tuning (reserve, drag speed) and this match's result follow it.
    func setAccount(_ a: String?, from: String) {
        account = a; accountFrom = a == nil ? "" : from; Tuning.account = a
        PhoneLink.useTuning(slowDrag: Tuning.current.slowDrag)
        results.setAccount(a)
        if let id = log.current { brain.applyRules(); brain.off.formUnion(RuleTrials.offFor(match: id, path: home + "/data/rule-trials.json", matchesDir: home + "/matches")); results.settings = (brain.reserve, brain.off) }     // the reserve with this account's tuning, from now on
    }
    // The deck in play is learned from the hand each battle (Isidro, Dec 19 2026: "when i click play it should switch to
    // the deck thats selected. it still stays on the old one"): the hand is read against every card until 8 cards are
    // sure (seen on 5+ frames and at least 15% as often as the most seen card); those become the deck (and the account's
    // saved deck), then reads narrow to them. After 25 s with 6-7 sure, the rest is filled from the account's saved deck
    // for the BRAIN while the hand keeps being read for the missing ones.
    var deckLearn: [String: Int] = [:], learning = false, deckFilled = false
    /// The account whose saved deck (data/decks/<name>.json or <name>-*.json) holds these cards (all but one at most).
    func accountForDeck(_ cards: [String]) -> String? {
        let want = Set(cards.map(CardDB.norm)), dir = CardDB.dir + "/data/decks"
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        var best: [String] = [], bestN = 0
        for a in accounts.allowed {
            for fn in files where fn == "\(a).json" || (fn.hasPrefix("\(a)-") && fn.hasSuffix(".json")) {
                guard let d = try? Data(contentsOf: URL(fileURLWithPath: dir + "/" + fn)), let deck = try? JSONDecoder().decode([String].self, from: d) else { continue }
                let n = want.intersection(deck.map(CardDB.norm)).count
                if n > bestN { best = [a]; bestN = n } else if n == bestN, !best.contains(a) { best.append(a) }
            }
        }
        guard bestN >= 6, bestN >= want.count - 1, !best.isEmpty else { return nil }
        if best.count == 1 { return best[0] }
        // two accounts with the same cards (account-c's deck 6 held account-a's on Dec 19): the one already known, else
        // the one whose trophy limit fits this opponent, else nobody
        if let a = account, best.contains(a) { return a }
        let fit = best.filter { oppSeen.n >= 3 * max(1, eye.ocrEvery) && oppSeen.v <= accounts.maxOpp($0) }
        return fit.count == 1 ? fit[0] : nil
    }
    var maxOpp: Int { opt("--max-opp", 0) > 0 ? Int(opt("--max-opp", 0)) : accounts.maxOpp(account) }
    var oppOK = false, oppNote = false
    // --matches N: also taps Battle / OK between battles and stops after N battles (guest account only)
    // --forever: keep playing until Play/Stop is pressed (the app writes .stop); 5 s on the home screen before each Battle.
    let matches = cmd == "play" && !flag("--dry") ? (flag("--forever") ? Int.max : Int(opt("--matches", 0))) : 0
    var lastPopupTry = -99.0, popupTries = 0
    var played = 0, lastMenu = -9.0, lastMenuTap = -9.0, lastKnown = 0.0, homeSince: Double? = nil
    let stopFile = home + "/.stop"
    try? FileManager.default.removeItem(atPath: stopFile)
    func status(_ st: String) { print("@status \(st) \(played) \(matches == Int.max ? 0 : matches)") }
    // Perfect deck (Clash Hands, Dec 20 2026) reads the Cards screen between matches: while .hold is there (not .stop,
    // which the night runner shares), Auto taps nothing between matches. A .hold older than 15 min is stale: removed.
    let holdFile = home + "/.hold"
    var holdSaid = false
    func held() -> Bool {
        guard let m = (try? FileManager.default.attributesOfItem(atPath: holdFile))?[.modificationDate] as? Date,
              Date().timeIntervalSince(m) < 900 else {
            if FileManager.default.fileExists(atPath: holdFile) { try? FileManager.default.removeItem(atPath: holdFile) }
            if holdSaid { holdSaid = false; print("Perfect deck is done: back to playing."); status("between") }
            return false }
        if !holdSaid { holdSaid = true; print("Holding between matches: Perfect deck is reading the cards."); status("hold") }
        return true
    }
    if matches > 0 && !onPhone && !Menus.ensureMirroring() { print("iPhone Mirroring did not open: is the phone locked and nearby?"); exit(1) }
    // Dec 19 2026: after WebDriverAgent restarts, the iPad's stream can come out upside down (the bot then sees an "unknown
    // screen" and stops). PORTRAIT again turns it right; Clash is portrait, so the game doesn't change. Old servers: 404.
    if cmd == "play", let link = PhoneLink.shared { link.post("/portrait", [String: Any](), timeout: 8) }
    var cap: FrameSource = PhoneLink.shared.map { PhoneStream($0) } ?? WindowCapture()
    // play on your own phone: open iPhone Mirroring (in the background) and wait for it instead of quitting
    if cmd == "play", !onPhone, hands?.dry == false, Hands.window() == nil {
        print("Opening iPhone Mirroring. Lock your phone near the Mac so it can connect."); status("mirror")
        let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = false
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/iPhone Mirroring.app"), configuration: cfg)
    }
    var tries = 0
    while true {
        do { try await cap.start(fps: fps); break } catch {
            tries += 1
            if cmd != "play" || onPhone || tries > 400 { print("Can't see the game: \(error.localizedDescription)"); exit(1) }
            if tries == 1 { print("Waiting for the iPhone Mirroring window (lock your phone near the Mac)...") }
            if Stop.now || FileManager.default.fileExists(atPath: stopFile) { print("Stopped."); status("stopped"); exit(0) }
            try await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }
    var nextConnect = 0.0, connectGap = 15.0, lastFrames = 0, lastFrameT = 0.0
    if hands != nil && matches == 0 { print("Waiting for you to tap Battle: HANDS takes over every battle that appears."); status("waiting") }
    if let hands { print(hands.dry ? "HANDS: dry run (decides, never drags)." : "HANDS ON: card drags only, accounts " + accounts.allowed.joined(separator: ", ") + " (opponent over 1500 trophies only on " + (accounts.noTrophyLimit.isEmpty ? "none" : accounts.noTrophyLimit.joined(separator: ", ")) + ").") }
    print("cr-eye watching \(onPhone ? "the home iPhone (iPhone Mirror 2)" : "iPhone Mirroring") at \(fps) fps. \(hands == nil || hands!.dry ? "View only: no taps, no clicks." : "HANDS can drag cards.") Ctrl-C to stop.")
    let t0 = Date(); var on = 0, off = 0, last: Suggestion? = nil, lastPrint = -9.0
    var battleT0 = 0.0, greeted = false, towersDown = 0, cheer = false, downAt = 0.0
    var lastSkip = "", lastSkipT = -9.0
    // varied emotes (Isidro, Dec 19 2026: "we are only doing the same emoji, lets change it up, maybe mock the players a
    // bit with crying faces etc.."): which emote for which moment, never the same one twice in a row
    var lastEmoteName = "", pushHP: Int? = nil, laughed = -100.0
    func pickEmote(_ options: [String]) -> String { options.first { $0 != lastEmoteName } ?? options[0] }
    signal(SIGINT) { _ in Stop.now = true }
    // Started by Clash Hands: stop when Clash Hands is gone (it was quit or crashed). Twice on Dec 19 a run kept playing
    // on the iPad with no window to see or stop it, and doubled up with the next Play.
    let fromApp = ProcessInfo.processInfo.environment["CR_EYE_APP"] != nil
    while !Stop.now && (secs == 0 || Date().timeIntervalSince(t0) < secs) {
        if fromApp && getppid() == 1 { print("Clash Hands is closed: stopping."); status("stopped"); break }
        guard let img = cap.take() else {
            // the Mirroring window closed or was replaced (it does that when it reconnects): find it again
            let now = Date().timeIntervalSince(t0)
            if cap.frames != lastFrames { lastFrames = cap.frames; lastFrameT = now }
            // Dec 19 2026: Control went off mid-match and the bot sat frozen for 9 min with no word. On a device, a minute
            // without a picture ends the run (the match is recorded as unknown).
            else if onPhone && now - lastFrameT > 60 { print(String(format: "%6.1fs  No picture from the device for 60 s (Control off, or the device locked or asleep): stopping.", now)); status("stopped"); break }
            else if !onPhone && now - lastFrameT > 5 {
                await cap.stop(); lastFrameT = now
                let fresh = WindowCapture()
                if (try? await fresh.start(fps: fps)) != nil { cap = fresh; lastFrames = 0; print(String(format: "%6.1fs  (iPhone Mirroring window found again)", now)) }
            }
            try await Task.sleep(nanoseconds: 20_000_000); continue }
        lastFrames = cap.frames; lastFrameT = Date().timeIntervalSince(t0)
        let f = Frame(img), t = Date().timeIntervalSince(t0)
        var s = eye.read(f, t: t)
        // Which account is this? (Isidro, Dec 19 2026: "when i go to vaatomoto, the deck doesnt change to what the
        // account its using"): the home screen's name can be missed (a run started mid-battle), and then the hand is
        // read against the wrong deck and stays "?". After ~2 s of an unreadable hand, try every allowed account's
        // saved deck (data/decks/<name>.json) on this frame; the one that reads 3+ of the 4 cards is the account.
        if learning, s.battle {
            let cards = (s.hand + [s.next ?? ""]).filter { $0 != "?" && $0 != "empty" && !$0.isEmpty }
            if Set(cards).count == cards.count { for c in cards { deckLearn[c, default: 0] += 1 } }   // a doubled card = a misread frame
            let top = deckLearn.values.max() ?? 0
            let sure = deckLearn.filter { $0.value >= 5 && Double($0.value) >= 0.15 * Double(top) }.sorted { $0.value > $1.value }.map(\.key)
            // the deck names the account when nothing better did (no home screen seen, or only the opponent's trophies)
            if sure.count >= 6, account == nil || accountFrom == "trophies", let a = accountForDeck(Array(sure.prefix(8))), a != account {
                setAccount(a, from: "deck"); print("Account \(a): its saved deck holds the cards read from the hand")
            }
            if sure.count >= 8 {
                learning = false
                let deck = Array(sure.prefix(8))
                eye.useDeck(deck); brain.setMyDeck(deck); results.setDeck(deck)
                if let name = account {
                    try? FileManager.default.createDirectory(atPath: CardDB.dir + "/data/decks", withIntermediateDirectories: true)
                    try? JSONEncoder().encode(deck).write(to: URL(fileURLWithPath: CardDB.dir + "/data/decks/\(name).json"))
                    print("Account \(name): deck " + deck.joined(separator: ", ") + " (read from the hand)")
                } else { print("Deck in play: " + deck.joined(separator: ", ") + " (read from the hand; account not known, not saved)") }
            } else if !deckFilled, t - battleT0 > 25, sure.count >= 6 {
                deckFilled = true
                let saved = account.flatMap { a in (try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/decks/\(a).json"))).flatMap { try? JSONDecoder().decode([String].self, from: $0) } } ?? []
                let have = Set(sure.map(CardDB.norm))
                let deck = sure + saved.filter { !have.contains(CardDB.norm($0)) }.prefix(8 - sure.count)
                if deck.count == 8 {
                    brain.setMyDeck(deck); results.setDeck(deck)
                    print("Deck in play (\(sure.count) of 8 read, the rest from \(account!)'s saved deck): " + deck.joined(separator: ", ") + "; still reading the hand for the rest")
                } else { print("Deck in play (\(sure.count) of 8 seen): " + sure.joined(separator: ", ") + "; still reading every card") }
            }
        }
        if !learning, s.battle, s.hand.filter({ $0 == "?" }).count >= 3 { unreadHand += 1 } else { unreadHand = 0 }
        if unreadHand >= 10 {
            unreadHand = 0
            var best: (a: String, deck: [String], n: Int)? = nil
            // the account already known first; then one whose trophy limit fits this opponent (two accounts can carry
            // the same 8 cards: account-c's deck 6 held account-a's cards on Dec 19)
            let opp = s.oppTrophies ?? 0
            let order = accounts.allowed.sorted { a, b in
                let ka = (a == account ? 0 : 1, opp <= accounts.maxOpp(a) ? 0 : 1), kb = (b == account ? 0 : 1, opp <= accounts.maxOpp(b) ? 0 : 1)
                return ka < kb }
            // every saved deck of each account: data/decks/<name>.json and data/decks/<name>-*.json (its other deck tabs)
            let dir = CardDB.dir + "/data/decks"
            let files = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
            for a in order {
                for fn in files.filter({ $0 == "\(a).json" || ($0.hasPrefix("\(a)-") && $0.hasSuffix(".json")) }).sorted() {
                    guard let dd = try? Data(contentsOf: URL(fileURLWithPath: dir + "/" + fn)), let d = try? JSONDecoder().decode([String].self, from: dd), d.count == 8 else { continue }
                    eye.useDeck(d); let n = eye.read(f, t: t).hand.filter { $0 != "?" && $0 != "empty" }.count
                    if n >= 3 && n > (best?.n ?? 0) { best = (a, d, n) }
                }
            }
            if let b = best {
                eye.useDeck(b.deck); s = eye.read(f, t: t)
                if b.a != account { setAccount(b.a, from: "hand"); print("The hand matches \(b.a)'s deck: playing as \(b.a) (" + b.deck.joined(separator: ", ") + ")") }
            } else if let d = Account.deck(account) { eye.useDeck(d) }
        }
        if s.battle { on += 1; off = 0 } else { off += 1; on = 0 }
        // the EYE's smoothing holds values over from frame to frame: start each battle clean (reset on the menus, so the
        // battle's first read is already fresh, not 3 frames in)
        if !s.battle && off >= 3 { eye.resetSmoothing() }
        if s.battle && on >= 3 && log.current == nil { brain.reset(); log.begin(); print("=== battle started, logging \(log.current!) ===")
            results.begin(log: log.current!, account: account, device: PhoneLink.shared?.base ?? "iPhone Mirroring",
                          deck: Account.deck(account) ?? [], t: t)
            // rule A/B trials (Isidro, Dec 19 2026: "All 1-6"): arm B switches one rule off for the whole match
            brain.off.formUnion(RuleTrials.offFor(match: log.current!, device: PhoneLink.shared?.base ?? "iPhone Mirroring",
                path: home + "/data/rule-trials.json", matchesDir: home + "/matches", rulesOff: Rules.load().off))
            oppOK = false; oppNote = false; battleT0 = t; greeted = false; towersDown = 0; cheer = false; downAt = 0; spends = []; pushHP = nil; laughed = -100; hands?.newBattle()
            eye.useAnyDeck(); deckLearn = [:]; learning = true; deckFilled = false; oppSeen = (0, 0)
            status("battle") }
        if !s.battle && off >= fps * 5, let done = log.end() { print("=== battle over: \(done) ==="); eye.resetSmoothing(); results.planNote = [brain.theirDeckSummary(), brain.comebackSummary()].compactMap { $0 }.joined(separator: " ").nilIfEmpty; results.end(t: t); played += 1; status(matches > 0 ? "between" : "waiting") }
        if s.battle { lastKnown = t }      // the 90 s "unknown screen" clock only runs between battles
        // "I tap Battle" mode (play without --matches): taps nothing between matches; Stop is honoured between battles.
        if cmd == "play", matches == 0, log.current == nil, FileManager.default.fileExists(atPath: stopFile) {
            try? FileManager.default.removeItem(atPath: stopFile); print("Stopped between matches."); status("stopped"); Stop.now = true }
        // Every play mode reads the menus between battles (to know the account and its deck); only Auto taps them.
        if hands != nil, !s.battle, t - lastMenu > 1.2 {
            lastMenu = t
            // On a device whose menus MenusDevice knows (the iPad), read them from the raw device picture and tap in
            // device points: Clash lays its menus out differently there. Else the reference frame, as on the iPhone.
            var devTap: CGPoint? = nil
            var m = Menus.read(f)
            if let link = PhoneLink.shared, let raw = (cap as? PhoneStream)?.raw() {
                let look = MenusDevice.look(Frame(raw), size: link.size)
                if look.menu != .other { m = look.menu; devTap = look.tap }
                if case .home = look.menu, let n = Int(look.trophies.filter(\.isNumber)), n >= 0, n < 20000 { results.home(trophies: n, t: t) }
            }
            func menuTap(_ ref: CGPoint) -> Bool {
                if let d = devTap, let link = PhoneLink.shared { return link.tapDevice(d) }
                return Hands.tap(ref.x, ref.y)
            }
            if case .home(let name) = m {
                // a name read wrong once (OCR noise, a half-drawn screen) keeps the last account; only the same unknown
                // name read 3 times in a row means another account is signed in
                if let a = accounts.match(name) {
                    homeMiss = ("", 0)
                    if a != account || accountFrom != "home" {
                        let was = account; setAccount(a, from: "home")
                        if a != was, let deck = Account.deck(a) { eye.useDeck(deck); print("Account \(a): deck " + deck.joined(separator: ", ")) }
                    }
                } else {
                    let n = CardDB.norm(name)
                    homeMiss = n.count >= 5 && n == homeMiss.name ? (n, homeMiss.n + 1) : (n, n.count >= 5 ? 1 : 0)
                    if homeMiss.n == 3, account != nil {
                        setAccount(nil, from: "home"); print("HOME shows \"\(name)\" (not in data/account.json: logged as unknown, still played).")
                    }
                }
            }
          // Perfect deck has the screen: no taps. The hold starts on the home screen (a result screen still gets its OK).
          if matches > 0, holdSaid || { if case .home = m { return true }; return false }(), held() { lastKnown = t; homeSince = nil }
          if matches > 0, !holdSaid {
            if m != .other { lastKnown = t; popupTries = 0 }
            if case .home = m {} else { homeSince = nil }
            switch m {
            case .result, .trophyRoad:
                if t - lastMenuTap > 3 { let p = m == .result ? Menus.resultTap : Menus.roadTap
                    _ = menuTap(p); lastMenuTap = t; print(String(format: "%6.1fs  >> tapped OK (%@)", t, m == .result ? "result" : "reward road")) }
            case .home(let name):
                // any account plays (Isidro, Dec 19 2026: "who cares what account is playing"): the name only labels logs
                if FileManager.default.fileExists(atPath: stopFile) {
                    try? FileManager.default.removeItem(atPath: stopFile)
                    print("Stopped between matches (Play pressed). \(played) played."); status("stopped"); Stop.now = true; break }
                if played >= matches, homeSince == nil { homeSince = t }      // let the trophy count settle for the result
                if played >= matches, t - homeSince! < 3 { break }
                if played >= matches { print("Played \(played) of \(matches): done, back on the home screen."); status("stopped"); Stop.now = true; break }
                // chores between matches (free Pass Royale rewards, gold upgrades): accounts in upgradeWithGold only
                if homeSince == nil, let link = PhoneLink.shared, Chores.due(played: played, account: account, size: link.size) {
                    status("chores"); Chores.run(link, played: played, account: account) { print(String(format: "%6.1fs  ", t) + $0) }   // account: auto-deck
                    lastMenuTap = t; break }
                // >>> auto-deck (Dec 20 2026): every 10 matches / after upgrades, read the cards, plan, switch on a clear
                // gain, switch back after a clear drop (AutoDeck.swift). Accounts in "allowed" + "autoDeck", not off.
                if homeSince == nil, let link = PhoneLink.shared, let a = account, let why = AutoDeckMac.due(a) {
                    status("autodeck"); print(String(format: "%6.1fs  AUTO DECK (%@): %@", t, a, why))
                    if let deck = AutoDeckMac.run(link, account: a, log: { print(String(format: "%6.1fs  ", t) + $0) }) {
                        eye.useDeck(deck); brain.setMyDeck(deck); print("Account \(a): deck " + deck.joined(separator: ", ") + " (auto deck)") }
                    lastMenuTap = t; break }
                // <<< auto-deck
                if homeSince == nil { homeSince = t; status("countdown"); print("Next match in 5 s. Press Play (or Stop) now to stop.") }
                if log.current == nil, t - homeSince! >= 5, t - lastMenuTap > 5 { _ = menuTap(Menus.battleTap); lastMenuTap = t
                    homeSince = nil; status("starting")
                    print(String(format: "%6.1fs  >> tapped Battle (match %d%@)", t, played + 1, matches == Int.max ? "" : " of \(matches)")) }
            case .other:
                // event pop-ups (Dec 19 2026 "Naughty or Nice?"): after 15 s try its Close / red ✕ / "Tap to open", at most 15 taps
                if t - lastKnown > 15, t - lastPopupTry > 3, popupTries < 15, let link = PhoneLink.shared {
                    lastPopupTry = t; popupTries += 1
                    if let what = Chores.closePopup(link) { print(String(format: "%6.1fs  >> pop-up: tapped %@", t, what)) } }
                if t - lastKnown > 90 { print("An unknown screen for 90 s (a pop-up?): stopping, nothing tapped."); Stop.now = true }
            case .mirrorPaused: lastKnown = t       // handled below: wait for the phone to lock, click Connect
            }
          }
        }
        // Your phone was used: iPhone Mirroring shows "iPhone in Use ... Connect". Click Connect (pointer ~0.3 s) so play
        // resumes once the phone is locked again: every 15 s, backing off to 2 min while the phone stays in use.
        if hands != nil, !(hands!.dry), !onPhone, !s.battle, t >= nextConnect, Menus.read(f) == .mirrorPaused {
            _ = Hands.tap(Menus.connectTap.x, Menus.connectTap.y); lastKnown = t
            print(String(format: "%6.1fs  >> iPhone Mirroring paused (phone in use): clicked Connect", t))
            nextConnect = t + connectGap; connectGap = min(connectGap * 2, 120)
        }
        if s.battle { connectGap = 15 }
        var g = brain.decide(s)
        if let hands, s.battle, log.current != nil {
            // The opponent-trophy guard is gone (Isidro, Dec 19 2026: "u need to get rid of the account not shown its
            // causing losses": when he taps Battle himself the home screen is never read, the account stayed unknown and
            // HANDS sat out every account-c battle). The opponent's trophies now only name the account when it is
            // unknown: over 1500 = an account with no trophy limit (account-c), else the first allowed one.
            oppOK = true
            // only a steady read (3+ digits, the same on 3 OCR reads in a row) names the account
            if let o = s.oppTrophies, o >= 100 { oppSeen = o == oppSeen.v ? (o, oppSeen.n + 1) : (o, 1) }
            if account == nil, oppSeen.n >= 3 * max(1, eye.ocrEvery) {
                let o = oppSeen.v
                let a = o > 1500 ? accounts.allowed.first { accounts.maxOpp($0) == Int.max } : accounts.allowed.first
                if let a { setAccount(a, from: "trophies"); print("Account \(a) (from the opponent's \(o) trophies)") }
            }
            if let note = hands.verify(s, t: t) { print("  ! \(note)"); g.reason += " [hands: \(note)]" }
            if oppOK, g.action == "play" {
                switch hands.act(g, s, t: t) {
                case .played(let what):
                    if let sp = hands.lastSpot { g.x = sp.x; g.y = sp.y }        // where it really went (pulled inside the arena)
                    brain.notePlayed(g.card!, g.x!, g.y!, t: t); if g.rule.hasPrefix("comeback") { brain.comebackTaken += 1 }; results.played(card: g.card!, rule: g.rule, x: g.x!); print(String(format: "%6.1fs  >> HANDS played %@", t, what)); g.reason += " [hands: played]"
                    if let r = what.range(of: " [", options: .backwards), what.contains("drag") { g.reason += String(what[r.lowerBound...]) }
                case .skipped(let why):
                    // every refused play goes into the match log; stdout gets it when it changes (or every 3 s)
                    g.reason += " [hands: skipped: \(why)]"
                    let key = (g.card ?? "") + why
                    if key != lastSkip || t - lastSkipT >= 3 { lastSkip = key; lastSkipT = t
                        print(String(format: "%6.1fs  ! HANDS skipped %@ (%d,%d): %@", t, g.card ?? "?", g.x ?? 0, g.y ?? 0, why)) }
                }
            }
            // Emotes: a greeting ~3 s in, a cheer when one of their towers has stayed down 4 s, a laugh when their big
            // push is over. Only at a quiet moment: the BRAIN says "save" (no threat) and no enemy is on my half.
            let nDown = brain.enemyTowerDown.count
            if nDown > towersDown { towersDown = nDown; cheer = true; downAt = t } else if nDown < towersDown { towersDown = nDown; cheer = false }
            // a big push of theirs (7+ elixir in 12 s) that my towers took under 150 HP from: laugh at it once it is over
            spends.removeAll { t - $0.t > 12 }
            let myHP = [s.myLeft, s.myRight, s.myKing].compactMap { $0 }.reduce(0, +)
            let spent = spends.map(\.cost).reduce(0, +)
            if spent >= 7, pushHP == nil { pushHP = myHP }
            let calm = !s.enemies.contains { $0.y > Int(Layout.riverY) - 50 }
            if t - battleT0 > 30 { greeted = true }                                  // too late for hello
            if oppOK, g.action == "wait", g.rule == "save", calm {
                var sent: String? = nil
                let held = pushHP.map { $0 - myHP < 150 } ?? false
                if !greeted, t - battleT0 > 3 { greeted = true
                    let e = pickEmote(["hello", "wow"]); if hands.emote(e, t: t) { sent = e } }
                else if cheer, t - downAt >= 4 { let e = pickEmote(["cry", "laugh", "happy"])   // one of their towers fell
                    if hands.emote(e, t: t) { cheer = false; sent = e } }
                else if pushHP != nil, spent < 3, t - laughed > 40 {                   // their push is over
                    if held { let e = pickEmote(["laugh", "cry", "oops"]); if hands.emote(e, t: t) { sent = e; laughed = t } }
                    pushHP = nil }
                if let e = sent { lastEmoteName = e }
                if let sent { print(String(format: "%6.1fs  >> HANDS emote %@", t, sent)); g.reason += " [hands: emote \(sent)]" }
            } else if pushHP != nil, spent < 3, calm { pushHP = nil }                  // push over at a busy moment: no laugh
        }
        if log.current != nil {
            log.write(s, g, frame: f, enemy: s.battle ? EnemyRead(elixir: (brain.enemyElixir * 10).rounded() / 10, drops: enemyDrops) : nil)
            enemyDrops.removeAll()
            if s.battle { results.frame(s); results.review.frame(s, estimate: brain.enemyElixir, played: g.reason.contains("[hands: played]") ? g.rule : nil) }
        } else { enemyDrops.removeAll() }
        // live readout for Clash Hands and the phone page (Isidro, Dec 19 2026: "we need to keep tabs on our elixir count
        // and time left"): once a second, plus every change of move
        if s.battle && (g != last || t - lastPrint > 1) { print(line(s, g) + String(format: " | them~%.1f", brain.enemyElixir)); last = g; lastPrint = t }
    }
    await cap.stop()
    if let done = log.end() { print("=== stopped: \(done) ==="); results.end(t: Date().timeIntervalSince(t0), cut: true) }
    results.finish()
    // the last match's auto-tune runs before the process ends (it was started by the results write just above)
    let tuneDone = TuneDone(); tuneGroup.notify(queue: .global()) { tuneDone.set() }
    var waited = 0
    while !tuneDone.get() && waited < 300 { try await Task.sleep(nanoseconds: 100_000_000); waited += 1 }
    if !tuneDone.get() { print(">> auto-tune still running after 30 s: left to finish on its own") }
    print("frames read: \(cap.frames)")

// >>> auto-deck (Dec 20 2026)
case "autodeck":
    //   cr-eye autodeck --selftest                    the decisions (switch, tie, rate limit, revert) + the upgrade order
    //   cr-eye autodeck --account X                   X's auto-deck state, what is due, the gold order (no taps)
    //   cr-eye autodeck --account X --plan [--phone URL]   plan now from X's saved cards and print the decision; with
    //                                                 --phone it runs the whole turn (scan, paste) from the home screen
    if flag("--selftest") {
        let f = AutoDeck.selfTest() + Chores.orderSelfTest()
        print(f == 0 ? "autodeck selftest: all passed" : "autodeck selftest: \(f) failed"); exit(f == 0 ? 0 : 1)
    }
    guard let a = sopt("--account") else { print("usage: cr-eye autodeck --selftest | --account X [--plan] [--phone URL]"); break }
    // --queue "A;B;...;H" --why "...": an approved deck switch, done in-game (copy link) on the next home screen of a
    // play run, and data/decks/<account>.json written only after the paste went through (the game and the file together)
    if let q = sopt("--queue") {
        let d = q.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard d.count == 8, Set(d.map(CardDB.norm)).count == 8, DeckPaste.link(d).url != nil else { print("--queue needs 8 different cards with copy ids"); exit(1) }
        var q0 = AutoDeck.load(a)
        if q0.current == nil { q0.current = Account.deck(a) }
        q0.pending = d; q0.pendingKind = "switch"; q0.pendingWhy = sopt("--why") ?? "queued switch"
        AutoDeck.save(q0); AutoDeck.log(a, "queued", ["to": d, "why": q0.pendingWhy!])
        print("Queued for \(a): " + d.joined(separator: ", ") + " (pasted on the next home screen of a play run)")
    }
    let st = AutoDeck.load(a)
    if let p = st.pending { print("  waiting for the home screen: \(st.pendingKind ?? "revert") to " + p.joined(separator: ", ") + " (\(st.pendingWhy ?? ""))") }
    print("auto deck for \(a): " + (AutoDeckMac.on(a) ? "on" : "off (needs data/account.json allowed + autoDeck, and not off in Clash Hands)"))
    print("  matches noted \(st.matches), last plan at \(st.lastPlanAt.map(String.init) ?? "-"), last switch at \(st.lastSwitchAt.map(String.init) ?? "-")")
    print("  deck in use: " + ((st.current ?? Account.deck(a))?.joined(separator: ", ") ?? "unknown"))
    if let j = st.judging { let r = AutoDeck.rate(st, deck: j, since: st.lastSwitchAt); print("  judging the switch: \(r.n) of \(AutoDeck.judgeMatches) matches, \(Int(r.rate * 100))%") }
    print("  due: " + (AutoDeck.planDue(st) ?? "nothing (next plan after \(AutoDeck.everyMatches) matches)"))
    print("  gold order: " + Chores.orderFor(a).map { "\($0.card) (\($0.tier))" }.joined(separator: ", "))
    for h in AutoDeck.history(a, last: 8) { print("  history: " + AutoDeck.words(h)) }
    if flag("--plan") {
        guard AutoDeckMac.on(a) else { print("auto deck is off for \(a): nothing planned"); break }
        if let link = PhoneLink.shared { _ = AutoDeckMac.run(link, account: a, log: { print($0) }) }
        else { _ = AutoDeckMac.run(PhoneLink(base: "http://127.0.0.1:1"), account: a, dry: true, log: { print($0) }) }
    }
// <<< auto-deck

case "perfect-deck":
    // Clash Hands' Perfect deck (PerfectDeck.swift; Isidro, Dec 20 2026: "perfect deck button would, go through the
    // players collection and make a ultimate dekc suggestion"). Lines starting "@pd " are for the app's sheet.
    //   cr-eye perfect-deck --phone URL          home → Cards → Collection, read every page, save the account's cards,
    //                                            back home, build the plan (data/perfect-deck/<account>.json)
    //   cr-eye perfect-deck --account X          the plan from X's saved cards (no phone)
    //   cr-eye perfect-deck --use --account X --phone URL   paste the plan's deck (X's home screen only)
    //   cr-eye perfect-deck --selftest           the card reader on tests/collection + the plan on saved collections
    if flag("--selftest") { exit(PerfectDeck.selfTest() ? 0 : 1) }
    func pd(_ s: String) { print("@pd " + s) }
    var lastSay = ""
    func say(_ s: String) { lastSay = s; pd("step " + s) }
    if flag("--use") {
        guard let link = PhoneLink.shared, let acct = sopt("--account"),
              let d = try? Data(contentsOf: URL(fileURLWithPath: PerfectDeck.planPath(acct))),
              let plan = try? JSONDecoder().decode(PerfectDeck.Plan.self, from: d), plan.now.count == 8
        else { pd("error No phone link or no saved deck for that account. Nothing was tapped."); break }
        let words = DeckPaste.words(link).map { $0.0 }
        guard !words.isEmpty else { pd("error No picture of the screen. Nothing was tapped."); break }
        if words.contains(where: { $0.lowercased().contains("time left") }) { pd("error A battle is on: use the deck after it. Nothing was tapped."); break }
        guard words.lazy.compactMap({ Account.current.match($0) }).first == acct else {
            pd("error Open \(acct)'s home screen first (its name must show). Nothing was tapped."); break }
        let deck = plan.now.map(\.name)
        say("Pasting " + deck.joined(separator: ", ") + "…")
        // the engine learns the deck from the hand at the next battle and saves it for the account itself
        if DeckPaste.paste(deck, link: link, log: { say($0) }) { pd("used " + deck.joined(separator: ", ")) }
        else { pd("error The deck was not pasted: " + lastSay) }
        break
    }
    var account = sopt("--account") ?? "", owned: [String: Int] = [:], fromAPI: TimeInterval? = nil
    // Supercell's official API first (tools/cr-api.py): a fresh "source": "api" profile has every card at its game level,
    // so the Collection scroll is skipped; the account comes from --account or its name on the home screen (no tap)
    if account.isEmpty, let link = PhoneLink.shared { account = DeckPaste.words(link).lazy.compactMap({ Account.current.match($0.0) }).first ?? "" }
    if !account.isEmpty, let a = PerfectDeck.apiCards(account, say: say) {
        owned = a.cards; fromAPI = a.age
        say("Account \(account). Cards from Supercell's API (\(Int(a.age / 60)) min old): \(owned.count) cards, no scrolling.")
    }
    if fromAPI != nil {
    } else if let link = PhoneLink.shared {
        guard let r = PerfectDeck.scan(link, say: say) else { pd("error " + (lastSay.isEmpty ? "Nothing was read." : lastSay)); break }
        account = r.account
        if let s = r.stopped { say("Stopped early: \(s).") }
        guard !r.read.isEmpty else { pd("error No cards were read on \(r.pages) page(s). Nothing was saved."); break }
        owned = PerfectDeck.saveOwned(r.read, account: account)
        say("Saved \(r.read.count) cards read (\(owned.count) on file" + (r.found.map { ", the game says \($0.got) found" } ?? "") + ") to "
            + PerfectDeck.collectionPath(account).replacingOccurrences(of: CardDB.dir + "/", with: ""))
    } else {
        guard !account.isEmpty else { pd("error Needs --phone URL or --account NAME."); break }
        owned = PerfectDeck.loadOwned(account)
    }
    guard owned.count >= 8 else { pd("error Only \(owned.count) cards on file for \(account): a deck needs 8."); break }
    say("Building the deck…")
    var plan = PerfectDeck.plan(account: account, owned: owned, say: say)
    if fromAPI != nil { plan.source = "Cards from Supercell's API · " + plan.source }
    PerfectDeck.savePlan(plan)
    print("Perfect deck for \(account): " + plan.now.map { "\($0.name) \($0.level.map(String.init) ?? "?")" }.joined(separator: ", ") + String(format: " (%.1f elixir)", plan.nowElixir))
    pd("plan " + PerfectDeck.planPath(account))

default:
    print("""
    cr-eye — watches Clash Royale in iPhone Mirroring and suggests moves (never taps).
      cr-eye play [--dry] [--max-opp 1500] [same as watch]               watch + HANDS: plays the suggestion by dragging the card (guest only)
      cr-eye play --matches N                                            also taps Battle and OK between battles; stops after N battles
      cr-eye watch [--fps 6] [--seconds N] [--ocr-every 2]           live: state + suggestion, logs battles to matches/
      cr-eye read a.png ... [--brain]                                    read saved frames (JSON, or one line with the suggestion)
      cr-eye cut frame.png <0-3|next> "Card Name"                        add a card template
      cr-eye grab out.png                                                save one live frame
      cr-eye phonemap IN.jpg OUT.png [--size 1032x1376]                  a device frame -> reference frame (data/phone-profile.json)
      cr-eye phonemap --size 1032x1376 --point X Y [X Y ...]           where reference points land on that device (no touch)
      cr-eye menu-device RAW.jpg ... [--size 1032x1376]               which iPad menu a raw device frame shows (data/menus-ipad.json)
      cr-eye selftest                                                    check the EYE on tests/frames against the true values
      cr-eye perfect-deck --phone URL | --account X | --selftest         read the Cards screen, build the best deck + the path
      cr-eye loss-review [--top N] [--min 3] [--print]                   lost matches: what lost my towers -> outbox/loss-review-<date>.md
    """)
}

enum Stop { nonisolated(unsafe) static var now = false }
/// Set by the auto-tune queue once the last tune has finished (read from the main loop).
final class TuneDone: @unchecked Sendable {
    private let lock = NSLock(); private var done = false
    func set() { lock.lock(); done = true; lock.unlock() }
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return done }
}

extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }
