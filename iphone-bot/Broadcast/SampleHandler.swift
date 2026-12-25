import Vision
import UserNotifications
import CoreGraphics
import CoreMedia
import ImageIO
import QuartzCore
import ReplayKit
import UIKit
import UniformTypeIdentifiers

/// Clash Pilot's broadcast extension: the whole screen comes in here while Clash is in front.
/// Every frame is counted (fps); in modes watch/play the newest frame goes through Eye + Brain on a worker queue
/// whenever the last read is done (frames that arrive meanwhile are only counted). Numbers go to the app group every
/// second (and to the Mac listener when set). See ../PLAN.md.
final class SampleHandler: RPBroadcastSampleHandler {
    private let work = DispatchQueue(label: "pilot.eye", qos: .userInitiated)
    private let net = DispatchQueue(label: "pilot.net", qos: .userInitiated)
    private let lock = NSLock()
    private var busy = false

    private var settings = PilotSettings.load()
    private var stats = PilotStats()
    private let sLock = NSLock()
    private func upd(_ f: (inout PilotStats) -> Void) { sLock.lock(); f(&stats); sLock.unlock() }
    private var arrivals: [Double] = []
    private var readTimes: [Double] = []
    private var readMsSum = 0.0
    private var t0 = CACurrentMediaTime()
    private var lastSecond = 0.0, lastPing = 0.0, lastPointer = 0.0, lastSave = 0.0
    private var pointerFlip = false
    private var firstFrame = true
    private var lastRead = -10.0
    private var lastOrientation: UInt32 = 0

    // Eye + Brain, made on the first frame that needs them (so "proof" measures the extension without them)
    private var eye: Eye?
    private var brain: Brain?
    private let hands = PilotHands()
    private var profile: PhoneProfile?
    private var screen = CGSize.zero
    private var on = 0, off = 0, inBattle = false
    // Every match keeps its own record (Isidro, Dec 19 2026: "Yes, keep them"; rule: never delete match logs):
    // Documents/matches/<start>/ gets a frame every 2 s of the battle plus 12 s of the result screen, every play
    // (plays.txt) and a summary.json. Copy them to the Mac with tools/pull-matches.sh.
    private var matchDir: URL?, matchFrames = 0, matchPlays = 0, matchStart = 0.0, afterUntil = 0.0, lastMatchSave = -10.0
    private var matchReads = 0, matchReadMs = 0.0, matchMemPeak = 0.0, matchPlayList: [String] = []
    // the app is in the background while Clash plays: resend the finished match to it for 3 min (it keeps the newest)
    private var lastSummary: Data?, lastSummaryUntil = 0.0
    private var resultFound = false
    private var missedPings = 0, lastBoardHost = ""     // touched only on the net queue
    // emotes, as the Mac bot does them (main.swift): hello ~3 s in, a cheer once one of their towers has been down 4 s,
    // a laugh when their big push (7+ elixir in 12 s) is over and my towers lost under 150 HP. Quiet moments only.
    private var battleT0 = 0.0, greeted = false, towersDown = 0, cheer = false, downAt = 0.0, pushHP: Int?, laughed = -100.0
    private var lastResultTry = -100.0, endCrowns: (mine: Int, theirs: Int)? = nil
    private var lastUnmappedSave = -100.0, unmappedSaved = 0
    private var theirSpends: [(t: Double, cost: Int)] = [], lastEmoteName = ""
    private func pickEmote(_ o: [String]) -> String { o.first { $0 != lastEmoteName } ?? o[0] }

    private var inbox: UDPInbox?
    // Perfect deck (Dec 20 2026): while settings.cardScan is on, frames of Clash's Cards screen are read for owned cards
    // and levels (CardPageReader, Sources/CREye/PerfectDeck.swift) as the user scrolls; nothing is tapped. Work queue only.
    private var scanReader: CardPageReader?, scanTally = CardTally(), scanWasOn = false
    // >>> auto-deck (Dec 20 2026): "Auto deck & upgrades" between matches (PilotAuto.swift). While it works the menus,
    // frames go to it and the Eye/Brain wait. autoNoted: this match's result was counted for the deck in use.
    private let auto = PilotAuto()
    private var lastAutoFrame = -10.0, lastAutoStats = -10.0, battleEndT = 0.0, autoNoted = true, autoCount = false
    private func noteAuto(_ result: String) {
        guard !autoNoted else { return }
        autoNoted = true
        if autoCount { auto.matchEnded(account: settings.autoAccount, result: result) }
    }
    // <<< auto-deck

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        CardDB.dir = (Bundle.main.resourcePath ?? "") + "/crhome"
        settings = PilotSettings.load()
        inbox = UDPInbox(port: Pilot.settingsPort)
        setenv("CR_EYE_BOARD", settings.board, 1)
        screen = UIScreen.main.bounds.size
        if screen.width > screen.height { screen = CGSize(width: screen.height, height: screen.width) }
        stats = PilotStats()
        stats.running = true; stats.started = Date().timeIntervalSince1970; stats.mode = settings.mode
        stats.memAtStartMB = Pilot.memoryMB().used
        t0 = CACurrentMediaTime()
        try? FileManager.default.createDirectory(at: Pilot.framesDir, withIntermediateDirectories: true)
        Pilot.log("broadcast started, mode \(settings.mode), board \(settings.board), screen \(Int(screen.width))x\(Int(screen.height)) pt, mem \(String(format: "%.1f", stats.memAtStartMB)) MB")
        net.async { [self] in BoardLink.find(name: settings.board) }   // find the board off the frame queue
        report(force: true)
    }

    override func broadcastFinished() {
        upd { $0.running = false; $0.note = "stopped" }
        report(force: true)
        // tell Isidro, so a match isn't played without Pilot (Dec 19: the broadcast stopped once between matches)
        let n = UNMutableNotificationContent(); n.title = "Clash Pilot stopped reading the screen"
        n.body = "Open Clash Pilot and tap the round button before your next match."; n.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "pilot.stopped", content: n, trigger: nil))
        Pilot.log("broadcast finished after \(stats.frames) frames, \(stats.reads) reads, peak \(String(format: "%.1f", stats.memPeakMB)) MB")
    }

    override func processSampleBuffer(_ sb: CMSampleBuffer, with type: RPSampleBufferType) {
        guard type == .video, let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        let now = CACurrentMediaTime() - t0
        arrivals.append(now); arrivals.removeAll { now - $0 > 2 }
        let fps = Double(arrivals.count) / min(2, max(now, 0.001))
        upd { $0.frames += 1; $0.fps = fps }
        if firstFrame {
            firstFrame = false
            let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), pf = PixelConvert.formatName(CVPixelBufferGetPixelFormatType(pb))
            upd { $0.frameW = w; $0.frameH = h; $0.pixelFormat = pf }
            Pilot.log("first frame \(w)x\(h) \(pf)")
        }

        if now - lastSecond >= 1 {
            lastSecond = now; takeSettings(); let md = settings.mode; upd { $0.mode = md }; report()
            sLock.lock(); let sum = now < lastSummaryUntil ? lastSummary : nil; sLock.unlock()
            if let sum { UDP.send(sum, host: "127.0.0.1", port: Pilot.statsPort) }
        }
        if now - lastPing >= 2 { lastPing = now; ping() }
        // >>> auto-deck: what the bot changed, for the app (every 5 s); while it works the menus, frames go to it only
        if now - lastAutoStats >= 5 {
            lastAutoStats = now
            let lines = auto.recent(settings.autoAccount), note = auto.note, link = auto.link
            upd { $0.autoLog = lines; $0.autoNote = note; $0.autoLink = link }
        }
        if auto.running {
            if now - lastAutoFrame >= 0.3 {
                lastAutoFrame = now
                let o = (CMGetAttachment(sb, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber)?.uint32Value ?? 1
                if let img = PixelConvert.image(pb, width: 1000).flatMap({ PixelConvert.upright($0, o) }) { auto.offer(img) }
            }
            return
        }
        // <<< auto-deck
        if settings.mode == "pointer", now - lastPointer >= 2 { lastPointer = now; pointerMove() }
        sLock.lock(); let saved = stats.savedFrames; sLock.unlock()
        let save = settings.saveFrames && now - lastSave >= 3 && saved < 40
        if save { lastSave = now }
        if matchDir != nil, !inBattle, now > afterUntil { matchDir = nil }
        let matchSave = matchDir != nil && (inBattle || now <= afterUntil) && now - lastMatchSave >= 2 && matchFrames < 400
        if matchSave { lastMatchSave = now }

        let scanning = settings.cardScan
        if !scanning { sLock.lock(); let was = stats.scanOn; sLock.unlock(); if was { upd { $0.scanOn = false } } }
        guard settings.mode == "watch" || settings.mode == "play" || save || matchSave || scanning else { return }
        // Dec 19 2026: converting every frame (~29 reads/s x ~29 ms, a whole core) and the broadcast stopped after
        // 14-21 s with no crash and 29 MB used. At most ~6 reads/s in a battle (the Mac bot's rate), 2/s outside one.
        // Dec 20 (Isidro #4 "faster reactions"): up to 10/s in a battle; `busy` still skips a frame while a read runs,
        // so a read starts as soon as the last one ends (~180 ms each) instead of waiting out a fixed 167 ms gap.
        guard save || matchSave || now - lastRead >= (inBattle ? 1.0 / 10 : 0.5) else { return }
        lastRead = now
        lock.lock(); if busy { lock.unlock(); return }; busy = true; lock.unlock()
        // convert here (the pixel buffer belongs to ReplayKit and must not outlive this call), read on the worker
        let c0 = CACurrentMediaTime()
        let o = (CMGetAttachment(sb, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber)?.uint32Value ?? 1
        let bw = CVPixelBufferGetWidth(pb), bh = CVPixelBufferGetHeight(pb), turn = o == 6 || o == 8
        // the map's units: pixels of the upright frame (data/phone-profile.json "1536x1080" = test iPhone unfolded)
        let size = CGSize(width: turn ? bh : bw, height: turn ? bw : bh)
        if o != lastOrientation { lastOrientation = o; Pilot.log("orientation \(o), upright \(Int(size.width))x\(Int(size.height))") }
        let img = PixelConvert.image(pb, width: 1000).flatMap { PixelConvert.upright($0, o) }
        let convertMs = (CACurrentMediaTime() - c0) * 1000
        guard let img else { lock.lock(); busy = false; lock.unlock(); return }
        let mode = settings.mode
        work.async { [self] in
            autoreleasepool {
                if save { saveFrame(img) }
                if matchSave, let dir = matchDir {
                    matchFrames += 1
                    saveFrame(img, to: dir.appendingPathComponent(String(format: "f%03d.jpg", matchFrames)), count: false)
                    // frame clock for training (Dec 20 2026): which second of the match each f###.jpg is, so the Mac can
                    // tie a frame to plays.txt (the troop namer labels a drop from the frames right after it)
                    Pilot.append(String(format: "f%03d.jpg %.2f\n", matchFrames, now - matchStart), to: dir.appendingPathComponent("frames.txt"))
                }
                if let dir = matchDir, !inBattle, !resultFound, now <= afterUntil, now - lastResultTry >= 0.25 {
                    lastResultTry = now; readResult(img, dir)
                }
                if scanning != scanWasOn { scanWasOn = scanning; scanStart(scanning) }
                if scanning && !inBattle { scanRead(img) }
                else if mode == "watch" || mode == "play" { read(img, t: now, convertMs: convertMs, play: mode == "play", size: size) }
            }
            lock.lock(); busy = false; lock.unlock()
        }
    }

    // MARK: Eye + Brain

    private func read(_ img: CGImage, t: Double, convertMs: Double, play: Bool, size: CGSize) {
        if size != screen || profile == nil {      // first frame, or the phone folded / unfolded / turned
            screen = size; profile = PhoneProfile.load(size: size)
            let key = profile?.key ?? ""; upd { $0.profile = key }
            Pilot.log("map \(key) for \(Int(size.width))x\(Int(size.height))")
        }
        Eye.ocrFast = settings.ocrFast; Eye.ocrSerial = true    // one text model at a time under the 50 MB cap
        if eye == nil {
            let e0 = CACurrentMediaTime()
            let e = Eye(templateDir: CardDB.dir + "/templates"); e.smooth = true
            e.ocrEvery = 3   // review Dec 20 2026 A6 / iphone B1: numbers every 3rd read (it read all 15 boxes on EVERY read: 4.6 reads/s)
            e.asyncOCR = true   // Dec 21 2026 ("faster ... response times"): numbers on a background queue, never in the read
            // any account, any deck (Isidro, Dec 19 2026): an unreadable hand switches to every card, learns the 8
            e.autoAdapt = true
            e.onDeck = { [weak self] d in self?.brain?.setMyDeck(d); self?.auto.learnedDeck = d; Pilot.log("deck learned: " + d.joined(separator: ", ")) }   // learnedDeck: auto-deck
            eye = e; brain = Brain()
            // a play is logged the moment it is counted, mostly before its troop is named (Duo 2026-12-21: 42 of 43 "?"):
            // the name the Brain gives it 1-3 s later goes in too, as {"named": card, "dropAt": s, "at": s}
            brain?.onName = { [weak self] dropT, name, t in
                guard let self, self.inBattle, let dir = self.matchDir else { return }
                let row: [String: Any] = ["named": name, "dropAt": (dropT - self.matchStart).rounded(toPlaces: 2), "at": (t - self.matchStart).rounded(toPlaces: 2)]
                if let d = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), let line = String(data: d, encoding: .utf8) {
                    Pilot.append(line + "\n", to: dir.appendingPathComponent("drops.jsonl"))
                }
            }
            brain?.onDrop = { [weak self] t, c, named, before in
                guard let self else { return }
                self.theirSpends.append((t, c))
                // every enemy card seen landing (drops.jsonl): what they play, when, and the elixir we thought they had
                if self.inBattle, let dir = self.matchDir {
                    let row: [String: Any] = ["at": (t - self.matchStart).rounded(toPlaces: 2), "cost": c, "card": named ?? "?", "enemyElixirBefore": before.rounded(toPlaces: 1)]
                    if let d = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), let line = String(data: d, encoding: .utf8) {
                        Pilot.append(line + "\n", to: dir.appendingPathComponent("drops.jsonl"))
                    }
                }
            }
            let ms = (CACurrentMediaTime() - e0) * 1000, mem = Pilot.memoryMB().used, key = profile?.key ?? ""
            upd { $0.eyeInitMs = ms; $0.memAfterEyeMB = mem; $0.profile = key }
            Pilot.log(String(format: "Eye + Brain ready in %.0f ms, mem %.1f MB, profile %@", ms, mem, key))
        }
        guard let eye, let brain, let profile else { return }
        // a screen size with no map yet (Dec 19: the Duo sent 1080x1536, new): keep a picture every 5 s (max 40) in
        // Documents/unmapped/ so the Mac can fit its map (pull with tools/pull-matches.sh); also on a derived "auto-" map,
        // so its exact fit can follow
        if profile.key.hasPrefix("region") || profile.key.hasPrefix("auto-"), t - lastUnmappedSave >= 5, unmappedSaved < 40 {
            lastUnmappedSave = t; unmappedSaved += 1
            let dir = Pilot.dir.appendingPathComponent("unmapped")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            saveFrame(img, to: dir.appendingPathComponent(String(format: "%dx%d_%02d.jpg", Int(size.width), Int(size.height), unmappedSaved)), count: false)
        }
        let r0 = CACurrentMediaTime()
        // the device frame is in pixels; compose maps screen points → the 964 x 1448 reference frame
        guard let ref = profile.compose(img, size: screen) else { return }
        let f = Frame(ref)
        let e0 = CACurrentMediaTime()
        let s = eye.read(f, t: t)
        eye.adapt(s)
        let b0 = CACurrentMediaTime()
        if s.battle { on += 1; off = 0 } else { off += 1; on = 0 }
        if s.battle && on >= 2 && !inBattle {      // 2 reads (~0.3 s), was 3: the first play comes sooner
            inBattle = true; brain.reset(); hands.newBattle(); Pilot.log("battle started")
            battleT0 = t; greeted = false; towersDown = 0; cheer = false; downAt = 0; pushHP = nil; laughed = -100; theirSpends = []
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HHmmss"
            let dir = Pilot.dir.appendingPathComponent("matches/" + f.string(from: Date()))
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            matchDir = dir; matchFrames = 0; matchPlays = 0; matchPlayList = []; resultFound = false; matchStart = t; matchReads = 0; matchReadMs = 0; matchMemPeak = 0
            // rule A/B trials (cr-eye trials): this match may run with one rule switched off; the arm is written to trial.json
            brain.off.formUnion(RuleTrials.offFor(match: dir.lastPathComponent, device: "phone",
                path: Pilot.dir.appendingPathComponent("rule-trials.json").path,
                matchesDir: Pilot.dir.appendingPathComponent("matches").path,
                seedFrom: CardDB.dir + "/data/rule-trials.json", markDir: dir.path))
        }
        if !s.battle && off >= 3 && inBattle {
            inBattle = false; eye.resetSmoothing(); Pilot.log("battle over")
            // >>> auto-deck: count this match for the deck in use once its result is read (or after 16 s without one)
            battleEndT = t; autoNoted = false; autoCount = play && settings.autoDeck
            DispatchQueue.main.asyncAfter(deadline: .now() + 16) { [weak self] in self?.work.async { self?.noteAuto("") } }
            // <<< auto-deck
            endCrowns = (brain.enemyTowerDown.count, brain.myTowerDown.count)
            let ec = endCrowns!
            DispatchQueue.main.asyncAfter(deadline: .now() + 13) { [weak self] in self?.crownFallback(ec) }
            afterUntil = t + 12                       // keep 12 s of the result screen (crowns, trophies)
            if let dir = matchDir {
                let sum: [String: Any] = ["started": dir.lastPathComponent, "seconds": Int(t - matchStart), "plays": matchPlays,
                    "mode": settings.mode, "profile": profile.key, "reads": matchReads,
                    "readMsAvg": matchReads > 0 ? Int(matchReadMs / Double(matchReads)) : 0, "memPeakMB": Int(matchMemPeak),
                    "framesBeforeResult": matchFrames, "result": ""]
                if let d = try? JSONSerialization.data(withJSONObject: sum, options: [.prettyPrinted, .sortedKeys]) {
                    try? d.write(to: dir.appendingPathComponent("summary.json"))
                }
                var forApp = sum; forApp["kind"] = "match"; forApp["plays"] = matchPlays; forApp["playList"] = matchPlayList
                if let d = try? JSONSerialization.data(withJSONObject: forApp) {
                    sLock.lock(); lastSummary = d; lastSummaryUntil = t + 180; sLock.unlock()
                }
            }
        }
        // >>> auto-deck: between matches (20 s after the last one, so its result screen has gone), in Play, setting on
        if !s.battle, !inBattle, play, settings.autoDeck, t - battleEndT >= 20, !profile.key.hasPrefix("region") {
            let hands = PilotChoreHands(real: screen, orientation: lastOrientation, axes: settings.boardAxes) { [weak self] after in self?.auto.frame(after: after) }
            let hold = self.hands.holdMs
            auto.maybeStart(account: settings.autoAccount, now: t, hands: hands, log: { Pilot.log($0) }) {
                // the board's tap timing back to the card plays' (a v1/v2 board keeps the last TP it was sent)
                if !BoardLink.v3 { _ = Board.send("TP 8 \(hold)", to: BoardLink.current, wait: 1.0) }
            }
        }
        // <<< auto-deck
        var g = brain.decide(s)
        let b1 = CACurrentMediaTime()
        var playedWhat: String? = nil
        if s.battle, inBattle, g.action == "play" {
            // no drags until this phone has its own screen map (a whole-screen "region" map puts them in wrong spots)
            // and none until the Pointer test shows the board's axes on this screen (it may be turned: the unfolded
            // test iPhone shows Clash sideways to its native frame). Until then Play logs what it would drag.
            let mapped = !profile.key.hasPrefix("region") && !settings.boardAxes.isEmpty
            switch hands.act(g, s, t: t, profile: profile, screen: screen, send: play && mapped,
                             orientation: lastOrientation, axes: settings.boardAxes) {
            case .played(let what):
                playedWhat = what
                if let sp = hands.lastSpot { g.x = sp.x; g.y = sp.y }
                if play { brain.notePlayed(g.card!, g.x!, g.y!, t: t); upd { $0.commands += 1 } }
                let line = String(format: "%.1fs %@", t, what)
                upd { $0.lastPlay = line }
                Pilot.log(line)
                if play, let dir = matchDir {
                    matchPlays += 1
                    let row = String(format: "%.1fs timer %@ elixir %d hand %@ | %@ [%@]\n", t - matchStart, s.timer ?? "-",
                                     s.elixir ?? -1, s.hand.joined(separator: ","), what, g.rule)
                    Pilot.append(row, to: dir.appendingPathComponent("plays.txt"))
                    matchPlayList.append(String(format: "%@ %@ · %@", s.timer ?? "-", g.card ?? "?", g.rule))
                }
            case .skipped: break
            }
        }
        // every read of the match (reads.jsonl, the Mac engine's match-log format plus extras): the whole screen state,
        // the Brain's choice and why, its guess of their elixir, its plan, timings and what was sent. Isidro, Dec 19 2026:
        // "Make sure our app is gathering EVERY SINGLE DATA POINT NESSESARY TO MAKE THIS BOT GREAT"
        if inBattle, let dir = matchDir {
            let row = ReadRow(state: s, suggestion: g, at: (t - matchStart).rounded(toPlaces: 2),
                              readMs: Int((b0 - e0) * 1000), brainMs: Int((b1 - b0) * 1000),
                              enemyElixir: brain.enemyElixir.rounded(toPlaces: 1), elixirTrusted: brain.elixirTrusted,
                              plan: "\(brain.plan)", played: playedWhat, mode: settings.mode)
            if let d = try? ReadRow.enc.encode(row), let line = String(data: d, encoding: .utf8) {
                Pilot.append(line + "\n", to: dir.appendingPathComponent("reads.jsonl"))
            }
        }
        if s.battle, inBattle, play, !profile.key.hasPrefix("region"), !settings.boardAxes.isEmpty, settings.emotes {
            let nDown = brain.enemyTowerDown.count
            if nDown > towersDown { towersDown = nDown; cheer = true; downAt = t } else if nDown < towersDown { towersDown = nDown; cheer = false }
            theirSpends.removeAll { t - $0.t > 12 }
            let myHP = [s.myLeft, s.myRight, s.myKing].compactMap { $0 }.reduce(0, +)
            let spent = theirSpends.map(\.cost).reduce(0, +)
            if spent >= 7, pushHP == nil { pushHP = myHP }
            let calm = !s.enemies.contains { $0.y > Int(Layout.riverY) - 50 }
            if t - battleT0 > 30 { greeted = true }
            if g.action == "wait", g.rule == "save", calm {
                var sent: String? = nil
                func go(_ e: String) -> Bool {
                    hands.emote(e, t: t, profile: profile, screen: screen, orientation: lastOrientation, axes: settings.boardAxes)
                }
                let held = pushHP.map { $0 - myHP < 150 } ?? false
                if !greeted, t - battleT0 > 3 { greeted = true; let e = pickEmote(["hello", "wow"]); if go(e) { sent = e } }
                else if cheer, t - downAt >= 4 { let e = pickEmote(["cry", "laugh", "happy"]); if go(e) { cheer = false; sent = e } }
                else if pushHP != nil, spent < 3, t - laughed > 40 {
                    if held { let e = pickEmote(["laugh", "cry", "oops"]); if go(e) { sent = e; laughed = t } }
                    pushHP = nil }
                if let e = sent {
                    lastEmoteName = e; Pilot.log(String(format: "%.1fs emote %@", t, e))
                    if let dir = matchDir { Pilot.append(String(format: "%.1fs emote %@\n", t - matchStart, e), to: dir.appendingPathComponent("plays.txt")) }
                    upd { $0.lastEmote = e }
                }
            } else if pushHP != nil, spent < 3, calm { pushHP = nil }
        }
        let ms = (CACurrentMediaTime() - r0) * 1000 + convertMs
        sLock.lock(); defer { sLock.unlock() }
        stats.reads += 1
        if inBattle { matchReads += 1; matchReadMs += ms; matchMemPeak = max(matchMemPeak, Pilot.memoryMB().used) }
        readTimes.append(t); readTimes.removeAll { t - $0 > 5 }
        stats.readsPerSec = Double(readTimes.count) / min(5, max(t, 0.001))
        stats.readMs = ms; readMsSum += ms; stats.readMsAvg = readMsSum / Double(stats.reads)
        stats.convertMs = convertMs + (e0 - r0) * 1000          // NV12 → RGB, + map into the reference frame
        stats.eyeMs = (b0 - e0) * 1000; stats.brainMs = (b1 - b0) * 1000
        stats.battle = s.battle; stats.elixir = s.elixir ?? -1; stats.hand = s.hand; stats.timer = s.timer ?? ""
        stats.towers = [s.enemyLeft, s.enemyKing, s.enemyRight, s.myLeft, s.myKing, s.myRight].map { $0 ?? -1 }
        stats.suggestion = g.action == "play" ? "\(g.card ?? "?") (\(g.x ?? 0),\(g.y ?? 0)) \(g.rule)" : "wait: \(g.rule)"
        let m = Pilot.memoryMB(); stats.memPeakMB = max(stats.memPeakMB, m.used)
    }

    // MARK: Perfect deck's card scan

    /// A scan starts (a fresh count) or ends (the reader's memory is let go; the app keeps the cards it was sent).
    private func scanStart(_ on: Bool) {
        scanTally = CardTally(); scanTally.minConf = 0.25; scanTally.minSeen = 2; scanTally.sureConf = 0.5
        scanReader = nil
        upd { $0.scanOn = on; $0.scanCards = [:]; $0.scanReads = 0; $0.scanFound = ""; $0.scanLastNew = Date().timeIntervalSince1970; $0.scanNote = on ? "open Cards → Collection" : "" }
        Pilot.log(on ? "card scan on" : "card scan off")
    }

    /// One frame of the Cards screen: count the owned cards on it (each card must be read twice, or once very surely).
    private func scanRead(_ img: CGImage) {
        if scanReader == nil {
            scanReader = CardPageReader()
            scanReader?.fast = false      // the fast text model misses "Level N" labels at 1000 px (selftest, Dec 20 2026)
            Pilot.log("card reader ready: \(scanReader?.artCount ?? 0) pictures, mem \(String(format: "%.1f", Pilot.memoryMB().used)) MB")
        }
        guard let reader = scanReader else { upd { $0.scanNote = "no card pictures in the app" }; return }
        let page = reader.read(img)
        let new = scanTally.add(page)
        let owned = scanTally.owned, found = scanTally.found.map { "\($0.got)/\($0.total)" } ?? ""
        let note = page.deckPopup ? "a deck to copy: not counted" : !page.cardsScreen && page.cards.isEmpty ? "open Cards → Collection" : "\(page.cards.count) cards on screen"
        let mem = Pilot.memoryMB().used
        upd { $0.scanCards = owned; $0.scanReads += 1; $0.scanFound = found; $0.scanNote = note; $0.memPeakMB = max($0.memPeakMB, mem)
              if new > 0 { $0.scanLastNew = Date().timeIntervalSince1970 } }
    }

    // MARK: board

    private func ping() {
        net.async { [self] in
            // no board yet, or 2 missed pings in a row: look for it again (home Wi-Fi name, or the phone's hotspot)
            if BoardLink.current == nil || missedPings >= 2 {
                let h = BoardLink.find(name: settings.board)
                if h != nil { missedPings = 0 }
                upd { $0.boardHost = h ?? "" }
                if let h, h != lastBoardHost { lastBoardHost = h; Pilot.log("board found at \(h)") }
            }
            guard let host = BoardLink.current else { upd { $0.boardRTTms = -1; $0.boardFail += 1 }; return }
            let p0 = CACurrentMediaTime()
            let r = Board.send("P", to: host, wait: 1.0)
            let ms = (CACurrentMediaTime() - p0) * 1000
            if let r, r.hasPrefix("OK") {
                missedPings = 0; BoardLink.note(r)
                func field(_ k: String) -> String? { r.split(separator: " ").first { $0.hasPrefix(k + "=") }.map { String($0.dropFirst(k.count + 1)) } }
                let net = field("net") ?? "", rssi = Int(field("rssi") ?? "") ?? 0
                upd { $0.boardRTTms = ms; $0.boardOK += 1; $0.boardNet = net; $0.boardRSSI = rssi }
            }
            else { missedPings += 1; upd { $0.boardRTTms = -1; $0.boardFail += 1 } }
        }
    }

    /// Mode "pointer": move the board's pointer between two spots, no click: (8000, 8000) and (24000, 8000) in the
    /// board's own axes, a quarter in from its top edge. Left-right across Clash = upright axes; up-down along one
    /// side = turned ("native") axes.
    private func pointerMove() {
        pointerFlip.toggle()
        let x = pointerFlip ? 8000 : 24000, y = 8000
        net.async { [self] in
            if Board.send("A \(x) \(y)", to: BoardLink.current, wait: 1.0)?.hasPrefix("OK") == true { upd { $0.commands += 1 } }
        }
    }

    // MARK: numbers out

    private func report(force: Bool = false) {
        let m = Pilot.memoryMB()
        upd { $0.memMB = m.used; $0.memLeftMB = m.left; $0.memPeakMB = max($0.memPeakMB, m.used); $0.updated = Date().timeIntervalSince1970 }
        sLock.lock(); let data = try? JSONEncoder().encode(stats); sLock.unlock()
        guard let data else { return }
        try? data.write(to: Pilot.statsURL, options: .atomic)
        let mac = settings.mac
        net.async {
            UDP.send(data, host: "127.0.0.1", port: Pilot.statsPort)          // the app, when it is open
            if !mac.isEmpty { UDP.send(data, host: mac, port: Pilot.macPort) }
        }
    }

    /// New settings from the app (it sends them on every change and every second while it is open).
    private func takeSettings() {
        guard let d = inbox?.drain().last, let s = try? JSONDecoder().decode(PilotSettings.self, from: d) else { return }
        if s != settings {
            Pilot.log("settings: mode \(s.mode), board \(s.board), mac \(s.mac)")
            if s.board != settings.board { setenv("CR_EYE_BOARD", s.board, 1) }
            if s.boardKeyStamp != settings.boardKeyStamp { FingerKey.reload() }   // the app saved or forgot the board key
            settings = s; s.save(send: false)
        }
    }

    /// The result screen (Dec 19 2026): "Winner!" sits over the winner's name, so it in the top half = they won, in the
    /// bottom half = I won; "+31" / "-29" next to my name is the trophy change. Fills summary.json and the app's list.
    private func readResult(_ img: CGImage, _ dir: URL) {
        let req = VNRecognizeTextRequest(); req.recognitionLevel = .fast; req.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: img).perform([req])
        let obs = req.results ?? []
        func top(_ o: VNRecognizedTextObservation) -> CGFloat { 1 - o.boundingBox.midY }   // 0 = top of the screen
        func txt(_ o: VNRecognizedTextObservation) -> String { o.topCandidates(1).first?.string ?? "" }
        // our own dashboard (its Win / Loss / Draw buttons) once Isidro switches apps: not Clash (a false "draw", Dec 19)
        if obs.contains(where: { txt($0).contains("Clash Pilot") || txt($0).contains("Reading the screen") }) { return }
        var result = ""
        if let w = obs.first(where: { ($0.topCandidates(1).first?.string.lowercased() ?? "").contains("winner") }) {
            // above "vs" = over their name = they won (measured old screen: theirs ~0.11, mine ~0.39 with vs at 0.36)
            let vs = obs.first(where: { txt($0).lowercased() == "vs" }).map(top)
            result = top(w) < (vs ?? 0.25) ? "loss" : "win"
        } else if obs.contains(where: { txt($0).lowercased() == "draw" }) && obs.contains(where: { txt($0).lowercased() == "vs" }) {
            result = "draw"
        } else if obs.contains(where: { txt($0).lowercased() == "vs" }) {
            // newer result screen (Dec 19 21:53): names + crowns, no "Winner!"; my trophy change "+30" / "-29" sits on my
            // row below "vs". Only a sign that was read counts ("•30" alone says nothing).
            let vs = obs.first(where: { txt($0).lowercased() == "vs" }).map(top) ?? 0.5
            for o in obs where top(o) > vs && top(o) < vs + 0.3 {
                let t = txt(o).replacingOccurrences(of: " ", with: "")
                if t.range(of: "\\+\\d{1,2}$", options: .regularExpression) != nil { result = "win"; break }
                if t.range(of: "[-−–]\\d{1,2}$", options: .regularExpression) != nil { result = "loss"; break }
            }
        }
        guard !result.isEmpty else { return }
        var trophies = ""
        // the trophy change sits on my name's row (~0.58); "+31" reads as "T•31", so take the digits, sign from the result
        let vsTop = obs.first(where: { txt($0).lowercased() == "vs" }).map(top) ?? 0.36
        for o in obs where top(o) > vsTop + 0.12 && top(o) < vsTop + 0.3 {
            let t = (o.topCandidates(1).first?.string ?? "").replacingOccurrences(of: " ", with: "")
            if let r = t.range(of: "\\d{1,2}$", options: .regularExpression), !t.lowercased().contains("clan") {
                trophies = (result == "win" ? "+" : result == "loss" ? "-" : "") + t[r]; break }
        }
        resultFound = true
        noteAuto(result)                                 // auto-deck
        Pilot.log("result: \(result) \(trophies)")
        let url = dir.appendingPathComponent("summary.json")
        if var sum = (try? Data(contentsOf: url)).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) {
            sum["result"] = result; sum["trophies"] = trophies; sum["resultFrom"] = "read from the result screen"
            if let d = try? JSONSerialization.data(withJSONObject: sum, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: url) }
            var forApp = sum; forApp["kind"] = "match"; forApp["playList"] = matchPlayList; forApp["crowns"] = trophies
            if let d = try? JSONSerialization.data(withJSONObject: forApp) { sLock.lock(); lastSummary = d; sLock.unlock() }
        }
    }

    /// No result screen read 13 s after the battle: the crowns the Brain counted decide (more towers taken = win).
    /// Equal crowns stay unmarked (a tie-break by tower health is not read here).
    private func crownFallback(_ c: (mine: Int, theirs: Int)) {
        work.async { [self] in
            guard !resultFound, !inBattle, let dir = matchDir, c.mine != c.theirs else { return }
            let result = c.mine > c.theirs ? "win" : "loss"
            resultFound = true
            noteAuto(result)                             // auto-deck
            Pilot.log("result from crowns: \(result) \(c.mine)-\(c.theirs)")
            let url = dir.appendingPathComponent("summary.json")
            if var sum = (try? Data(contentsOf: url)).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) {
                sum["result"] = result; sum["crowns"] = "\(c.mine)-\(c.theirs)"; sum["resultFrom"] = "crowns counted in battle"
                if let d = try? JSONSerialization.data(withJSONObject: sum, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: url) }
                var forApp = sum; forApp["kind"] = "match"; forApp["playList"] = matchPlayList; forApp["crowns"] = "\(c.mine)-\(c.theirs)"
                if let d = try? JSONSerialization.data(withJSONObject: forApp) { sLock.lock(); lastSummary = d; sLock.unlock() }
            }
        }
    }

    private func saveFrame(_ img: CGImage, to target: URL? = nil, count: Bool = true) {
        let url = target ?? Pilot.framesDir.appendingPathComponent(String(format: "f%03d.jpg", stats.savedFrames))
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        if CGImageDestinationFinalize(dest), count { upd { $0.savedFrames += 1 } }
    }
}


/// One line of reads.jsonl. "state" and "suggestion" are the Mac engine's match-log keys, so its tools read these too.
private struct ReadRow: Encodable {
    let state: GameState; let suggestion: Suggestion; let at: Double; let readMs: Int; let brainMs: Int
    let enemyElixir: Double; let elixirTrusted: Bool; let plan: String; let played: String?; let mode: String
    static let enc: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; return e }()
}

private extension Double {
    func rounded(toPlaces n: Int) -> Double { let m = pow(10, Double(n)); return (self * m).rounded() / m }
}
