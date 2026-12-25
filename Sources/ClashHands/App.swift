import AppKit
import Network
import SwiftUI
import SystemConfiguration

// Clash Hands: the Mac app around the cr-eye engine. Play / Stop, a 5 s window between matches, the deck,
// a live log, and a small server on the home Wi-Fi so two iPhone Control Center buttons (Shortcuts) can press
// Play and Deck. Plays through iPhone Mirror 2 (our mirror: picture from WebDriverAgent, taps as touches, the
// iPhone or iPad unlocked); Apple's iPhone Mirroring is only the fallback (Isidro, Dec 19 2026: "clash hands, still
// relies on apples iphone mirroring rather than our version of iphone mirror 2"). The engine refuses any account
// that data/account.json doesn't allow.

let home = ProcessInfo.processInfo.environment["CR_EYE_HOME"] ?? (NSHomeDirectory() + "/Desktop/cr-eye")
let engine = Bundle.main.bundlePath.hasSuffix(".app") ? Bundle.main.bundlePath + "/Contents/MacOS/cr-eye" : home + "/.build/release/cr-eye"

@MainActor final class Model: ObservableObject {
    enum Phase: String { case idle = "Ready", mirror = "Waiting for iPhone Mirroring (lock your phone)", connecting = "Connecting through iPhone Mirror 2", waiting = "Waiting for you to tap Battle", starting = "Starting a match", battle = "Playing", between = "Match over",
                         countdown = "Next match in 5 s", stopping = "Stopping after this match", deck = "Changing the deck" }
    @Published var phase: Phase = .idle
    @Published var played = 0
    @Published var untilStopped = true
    @Published var iTapBattle = true          // default: HANDS takes over battles you start; it taps nothing between matches
    @Published var matches = 3
    @Published var log: [String] = []
    @Published var deck: [String] = []
    @Published var countdownEnds: Date? = nil
    /// Every finished match, from matches/results.jsonl, which the engine writes (Isidro, Dec 19 2026: "let clash hands
    /// record log if win or not along with other needed data to improve win ratio"). `cr-eye results` has the full report.
    @Published var results: [MatchRow] = []
    func loadResults() {
        let text = (try? String(contentsOfFile: home + "/matches/results.jsonl", encoding: .utf8)) ?? ""
        results = text.split(separator: "\n").compactMap { try? JSONDecoder().decode(MatchRow.self, from: Data($0.utf8)) }
    }
    var record: String {
        let w = results.filter { $0.result == "win" }.count, l = results.filter { $0.result == "loss" }.count
        let d = results.filter { $0.result == "draw" }.count
        return "\(w) W · \(l) L" + (d > 0 ? " · \(d) D" : "") + (w + l > 0 ? " · \(w * 100 / (w + l))% won" : "")
    }
    private var proc: Process? = nil
    // Always the newest engine (Isidro, Dec 20 2026: "make sure clash hands is ALWAYS running newest builds" / "like on
    // my duo"): tools/hands-update.sh installs each new build that passes the self-test into this app; when the engine
    // file is newer than the one playing, the app restarts it on the new build between matches (never mid-battle).
    private var lastPlay: [String] = [], engineStamp: Date? = nil, swapping = false
    private static func stamp() -> Date? { (try? FileManager.default.attributesOfItem(atPath: engine))?[.modificationDate] as? Date }
    private func swapIfNewer() {
        guard !swapping, lastPlay.first == "play", let p = proc, p.isRunning, let was = engineStamp, let now = Model.stamp(),
              now.timeIntervalSince(was) > 1 else { return }
        swapping = true; say("New engine build installed: restarting on it between matches."); p.terminate()
    }
    var running: Bool { proc?.isRunning == true }
    let token: String = {
        let p = home + "/.token"
        if let t = try? String(contentsOfFile: p, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), t.count >= 10 { return t }
        let t = String((0..<16).map { _ in "abcdefghjkmnpqrstuvwxyz23456789".randomElement()! }); try? t.write(toFile: p, atomically: true, encoding: .utf8); return t
    }()
    /// The Mac's Bonjour name (System Settings > General > Sharing > Local hostname), e.g. your-mac.local
    /// Tailscale's name for this Mac when Tailscale is set up (buttons work anywhere), else the home-network name.
    @Published var tailscaleHost: String? = nil
    var phoneURL: String { "http://\(tailscaleHost ?? ((SCDynamicStoreCopyLocalHostName(nil) as String?) ?? "mac") + ".local"):8765/\(token)" }
    func readTailscale() {
        DispatchQueue.global().async {
            let ts = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
            guard FileManager.default.fileExists(atPath: ts) else { return }
            let p = Process(); p.executableURL = URL(fileURLWithPath: ts); p.arguments = ["status", "--json"]
            let out = Pipe(); p.standardOutput = out; p.standardError = Pipe(); try? p.run()
            let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            let name = ((try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["Self"] as? [String: Any])?["DNSName"] as? String
            if let n = name?.trimmingCharacters(in: CharacterSet(charactersIn: ".")), !n.isEmpty { DispatchQueue.main.async { self.tailscaleHost = n } }
        }
    }

    /// Which device plays: the UDID of an iPhone or iPad driven through iPhone Mirror 2 (Control on, unlocked, cable or
    /// home Wi-Fi), the default; "apple" = the fallback, this Mac's iPhone Mirroring (phone locked, nearby); "" = not
    /// chosen yet: the first connected device is picked when the list arrives. Kept in data/phone.json.
    static let apple = "apple"
    @Published var target: String = ""
    @Published var phones: [(udid: String, name: String, connected: Bool)] = []
    var targetName: String { phones.first { $0.udid == target }?.name ?? "the device" }
    /// The accounts the engine may play (data/account.json), for the header.
    var accountsLine: String {
        let a = ((try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: home + "/data/account.json")))) as? [String: Any])?["allowed"] as? [String] ?? ["account-a"]
        let names = ["account-a": "account-a", "account-c": "account-c"]
        return a.map { names[$0] ?? $0 }.joined(separator: " + ")
    }
    /// iPhone Mirror 2's server port for a phone (same formula as MirrorMac.swift, so both talk to one server).
    static func port(_ udid: String) -> Int { udid == "00000000-0000000000000000" ? 8777 : 8778 + udid.utf8.reduce(0) { ($0 + Int($1)) % 20 } }

    init() {
        loadDeck(); loadResults(); readTailscale()
        if let d = try? Data(contentsOf: URL(fileURLWithPath: home + "/data/phone.json")),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: String] { target = j["udid"] ?? "" }
        refreshDevices()
        // Dec 19: the list was read once at launch, so a device that was locked or away then stayed "(not connected)"
        // for good (Isidro: "wont connect"). Read it again every 10 s.
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.refreshDevices() }
        // Always the newest build (Isidro, Dec 20 2026: "make sure clash hands is ALWAYS running newest builds" / "like on
        // my duo"): look for a new build now and every 60 s (tools/hands-update.sh installs it after the self-test).
        checkUpdate()
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in Task { @MainActor in self?.checkUpdate() } }
    }
    private let launched = Date()
    private var updating = false
    func checkUpdate() {
        guard !updating, Bundle.main.bundlePath.hasSuffix(".app") else { return }
        updating = true
        DispatchQueue.global().async { [weak self] in
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = [home + "/tools/hands-update.sh", "--once"]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            if (try? p.run()) != nil { p.waitUntilExit() }
            Task { @MainActor in self?.updating = false; self?.relaunchIfNewer() }
        }
    }
    /// The engine swaps to a new build between matches by itself (swapIfNewer); the window reopens on its new build
    /// only while nothing is playing.
    private func relaunchIfNewer() {
        let me = Bundle.main.bundlePath + "/Contents/MacOS/ClashHands"
        guard let m = (try? FileManager.default.attributesOfItem(atPath: me))?[.modificationDate] as? Date,
              m > launched.addingTimeInterval(5), !running, phase == .idle else { return }
        say("New Clash Hands build installed: reopening on it.")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", "sleep 2; open -a 'Clash Hands'"]
        try? p.run(); NSApp.terminate(nil)
    }
    func refreshDevices() {
        DispatchQueue.global().async {
            let p = Process(); p.executableURL = URL(fileURLWithPath: NSHomeDirectory() + "/.claude/bin/phone-devices"); p.arguments = ["--json"]
            let out = Pipe(); p.standardOutput = out; p.standardError = Pipe(); try? p.run()
            let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            let arr = (try? JSONSerialization.jsonObject(with: d)) as? [[String: String]] ?? []
            let list = arr.filter { let m = $0["model"] ?? ""; return m.hasPrefix("iPhone") || m.hasPrefix("iPad") }
                .map { (udid: $0["udid"] ?? "", name: $0["name"] ?? "iPhone", connected: $0["link"] == "connected") }
                .sorted { $0.connected && !$1.connected }                       // reachable devices first
            DispatchQueue.main.async {
                self.phones = list
                // not chosen yet (or the old default, Apple's mirroring, saved as ""): iPhone Mirror 2's first device
                if self.target.isEmpty, let d = list.first { self.setTarget(d.udid); self.say("Plays on \(d.name) through iPhone Mirror 2.") }
            }
        }
    }
    func setTarget(_ u: String) {
        target = u
        try? JSONSerialization.data(withJSONObject: ["udid": u, "name": phones.first { $0.udid == u }?.name ?? ""]).write(to: URL(fileURLWithPath: home + "/data/phone.json"))
    }

    /// Start the device's iPhone Mirror 2 server in the background (~/.claude/bin/phone-live, the same server the
    /// iPhone Mirror 2 app uses) and turn Control on (it starts WebDriverAgent: the device shows the "Automation Running"
    /// banner), then wait until the device answers. The iPhone Mirror 2 app itself is never opened: Clash Hands' Screen
    /// panel shows the picture (Isidro, Dec 19 2026: "clash hands still tries to open iphone mirror 2").
    func connectHomePhone() async -> String? {           // also Perfect deck's (PerfectDeckPanel.swift)
        let port = Model.port(target), udid = target
        await Task.detached {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            p.arguments = ["-lc", NSHomeDirectory() + "/.claude/bin/phone-live " + udid]
            var env = ProcessInfo.processInfo.environment; env["PHONE_LIVE_PORT"] = String(port); p.environment = env
            p.standardOutput = Pipe(); p.standardError = Pipe()
            try? p.run(); p.waitUntilExit()
        }.value
        var on = URLRequest(url: URL(string: "http://localhost:\(port)/control")!); on.httpMethod = "POST"
        on.httpBody = Data(#"{"on": true}"#.utf8); on.setValue("application/json", forHTTPHeaderField: "Content-Type")
        _ = try? await URLSession.shared.data(for: on)
        let base = "http://localhost:\(Model.port(target))"
        for i in 0..<120 {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if phase != .connecting { return nil }          // Stop pressed while connecting
            guard let (d, _) = try? await URLSession.shared.data(from: URL(string: base + "/health")!),
                  let h = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
            if h["control"] as? Bool == true && h["up"] as? Bool == true { return base }
            if h["failed"] as? Bool == true && i > 10 { say("Control didn't start on \(targetName): unlock it and keep it on the cable or the home Wi-Fi, then press Play again."); return nil }
        }
        say("\(targetName) didn't answer in 2 minutes."); return nil
    }

    /// The deck panel shows the account the bot last saw (Isidro, Dec 19 2026: "deck still shows old account-a deck
    /// not account-b"): data/decks/<account>.json, else data/deck.json.
    @Published var account = UserDefaults.standard.string(forKey: "lastAccount") ?? ""
    func loadDeck() {
        for p in (account.isEmpty ? [] : [home + "/data/decks/\(account).json"]) + [home + "/data/deck.json"] {
            if let d = try? Data(contentsOf: URL(fileURLWithPath: p)), let v = try? JSONDecoder().decode([String].self, from: d), v.count == 8 { deck = v; return }
        }
    }
    func noteAccount(_ line: String) {
        guard let r = try? NSRegularExpression(pattern: #"(?:^Account (\w+):|The hand matches (\w+)'s deck)"#),
              let m = r.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return }
        let a = [1, 2].compactMap { Range(m.range(at: $0), in: line).map { String(line[$0]) } }.first ?? ""
        // every "Account X: deck ..." line reloads the panel: the deck is re-learned from the hand each battle
        if !a.isEmpty { if a != account { account = a; UserDefaults.standard.set(a, forKey: "lastAccount") }; loadDeck() }
    }

    func say(_ s: String) { log.append(s); if log.count > 400 { log.removeFirst(log.count - 400) } }
    /// The live battle readout from the bot's battle lines: time left, my elixir, their elixir guess, tower HP.
    @Published var live = ""
    func readLive(_ s: String) {
        guard let r = try? NSRegularExpression(pattern: #"^\s*[\d.]+s (\S+) elix (\S+) \| me (\S+)/(\S+) them (\S+)/(\S+) .*\| them~([\d.]+)$"#),
              let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return }
        let g = { (i: Int) in String(s[Range(m.range(at: i), in: s)!]) }
        live = "⏱ \(g(1))   💧 mine \(g(2)) · theirs ~\(g(7))   🏰 me \(g(3))/\(g(4)) · them \(g(5))/\(g(6))"
    }
    /// The opponent's deck as the engine reads it ("Read opponent decks"): the cards seen so far, their win condition,
    /// and the card we are holding back for it. Cleared when a new battle starts or between matches.
    @Published var theirDeck: [String] = []
    @Published var theirWin = ""
    @Published var holding = ""
    /// The engine said "@status hold": Auto mode is paused between matches for Perfect deck (the .hold file).
    @Published var engineHeld = false
    func clearTheirDeck() { theirDeck = []; theirWin = ""; holding = "" }
    func readTheirDeck(_ s: String) {
        guard let r = try? NSRegularExpression(pattern: #">> THEIR DECK \((\d+)/8\): ([^;]*?)(?:; win condition ([^;]+?))?(?:; holding (.+?))?\s*$"#),
              let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return }
        let g = { (i: Int) in Range(m.range(at: i), in: s).map { String(s[$0]).trimmingCharacters(in: .whitespaces) } ?? "" }
        theirDeck = g(2).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        theirWin = g(3); holding = g(4)
    }

    /// Play button (and the phone's Play): start, or if already playing, stop cleanly between matches.
    func togglePlay() {
        if phase == .connecting { phase = .idle; say("Stopped connecting."); return }
        if running && phase != .deck { requestStop(); return }
        guard !running else { say("Busy changing the deck; press Play again when it's done."); return }
        played = 0
        let mode = iTapBattle ? [] : untilStopped ? ["--forever"] : ["--matches", "\(matches)"]
        if target == Model.apple || (target.isEmpty && phones.isEmpty) {
            if target.isEmpty { say("No iPhone or iPad found for iPhone Mirror 2: using this Mac's iPhone Mirroring as the fallback.") }
            run(["play", "--fps", "6"] + mode); return }
        if target.isEmpty, let d = phones.first { setTarget(d.udid) }
        phase = .connecting; say("Opening \(targetName) in iPhone Mirror 2 with Control on…")
        Task { @MainActor in
            guard let base = await connectHomePhone() else { if phase == .connecting { phase = .idle }; return }
            say("\(targetName) is ready. Open Clash Royale there and tap Battle: HANDS takes over.")
            run(["play", "--fps", "6", "--phone", base] + mode)
        }
    }
    func requestStop() {
        FileManager.default.createFile(atPath: home + "/.stop", contents: Data())
        if phase == .countdown || phase == .between || phase == .waiting { say("Stopping before the next match.") } else { phase = .stopping; say("Stopping after this match.") }
    }
    func stopNow() { proc?.interrupt(); say("Stopped now (a match in progress is left unplayed).") }
    /// Pick deck (Isidro, Dec 19 2026: "should read our cards available and pick the best, by pasting the deck onto the
    /// game"): the engine picks the best 8 from our cards and pastes them in through a copy-deck link on the device.
    func changeDeck() {
        guard !running else { say("Stop playing first, then pick the deck."); return }
        if target == Model.apple || (target.isEmpty && phones.isEmpty) { phase = .deck; run(["deck", "--apply"]); return }
        if target.isEmpty, let d = phones.first { setTarget(d.udid) }
        phase = .connecting; say("Picking the best deck from our cards for \(targetName)…")
        Task { @MainActor in
            guard let base = await connectHomePhone() else { if phase == .connecting { phase = .idle }; return }
            phase = .deck; run(["deck", "--apply", "--phone", base])
        }
    }

    private func run(_ args: [String]) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: engine); p.arguments = args
        var env = ProcessInfo.processInfo.environment; env["CR_EYE_HOME"] = home; env["CR_EYE_APP"] = "1"; p.environment = env
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        // A read can end mid-line (a long @result line comes in pieces): keep the unfinished end for the next read, and
        // decode only whole lines (a UTF-8 character split between reads stays whole too).
        let carry = LineCarry()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil }          // end of the engine's output
            let lines = carry.feed(d)
            guard !lines.isEmpty else { return }
            Task { @MainActor in for line in lines { self?.handle(line) } }
        }
        p.terminationHandler = { [weak self] _ in Task { @MainActor in
            guard let self else { return }
            if self.swapping {
                self.swapping = false
                var a = self.lastPlay
                if let i = a.firstIndex(of: "--matches"), i + 1 < a.count, let n = Int(a[i + 1]) { a[i + 1] = "\(max(1, n - self.played))" }
                self.run(a); return }
            self.phase = .idle; self.countdownEnds = nil; self.loadDeck(); self.say("— finished —") } }
        if args.first == "play" { lastPlay = args; engineStamp = Model.stamp() }
        do { try p.run(); proc = p; if phase != .deck { phase = .starting } ; say("> cr-eye \(args.joined(separator: " "))") }
        catch { say("Could not start the engine: \(error.localizedDescription)"); phase = .idle }
    }

    private func handle(_ line: String) {
        if line.hasPrefix("@result ") {
            if let r = try? JSONDecoder().decode(MatchRow.self, from: Data(line.dropFirst(8).utf8)) { results.append(r) }
            return
        }
        if line.hasPrefix("@status ") {
            let f = line.split(separator: " ")
            if f.count >= 3, let n = Int(f[2]) { played = n }
            engineHeld = f.count > 1 && f[1] == "hold"
            switch f.count > 1 ? f[1] : "" {
            case "battle": phase = .battle; countdownEnds = nil; clearTheirDeck()
            case "between": live = ""; clearTheirDeck(); if phase != .stopping { phase = .between; swapIfNewer() }
            case "countdown": phase = .countdown; countdownEnds = Date().addingTimeInterval(5)
            case "starting": phase = .starting; countdownEnds = nil
            case "waiting": live = ""; clearTheirDeck(); if phase != .stopping { phase = .waiting; swapIfNewer() }
            case "mirror": phase = .mirror
            default: break
            }
            return
        }
        readLive(line); noteAccount(line); readTheirDeck(line)
        // the per-frame lines are noisy: keep plays, emotes, taps, results and warnings
        if line.contains(">>") || line.contains("===") || line.contains("!") || !line.contains(" | ") { say(line) }
    }
}

struct ContentView: View {
    @EnvironmentObject var m: Model
    @State private var showRules = false
    @State private var showBoards = false      // the iosayudante board flasher (BoardsPanel.swift)
    @State private var showPerfect = false     // Perfect deck (PerfectDeckPanel.swift)
    @StateObject private var perfect = PerfectDeckModel()
    @AppStorage("showScreen") private var showScreen = true
    let accent = Color(red: 0.98, green: 0.74, blue: 0.20)
    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            controls
            if showScreen { Divider(); ScreenPanel(accent: accent) }
        }
        .padding(22).frame(minWidth: showScreen ? 1200 : 820, minHeight: 560)
    }
    /// "Their deck n/8:" then 8 chips (seen cards, a dim "?" for the rest), then win con and the card we hold for it.
    private var theirDeckRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Their deck \(min(m.theirDeck.count, 8))/8:").font(.callout.weight(.semibold).monospacedDigit()).foregroundStyle(accent)
                ForEach(0..<8, id: \.self) { i in
                    let known = i < m.theirDeck.count
                    Text(known ? m.theirDeck[i] : "?")
                        .font(.caption.weight(known ? .semibold : .regular)).lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(known ? accent.opacity(0.18) : Color.white.opacity(0.05)))
                        .overlay(Capsule().strokeBorder(known ? accent.opacity(0.55) : Color.white.opacity(0.12), lineWidth: 1))
                        .foregroundStyle(known ? Color.primary : Color.secondary.opacity(0.6))
                }
            }
            let extra = [m.theirWin.isEmpty ? nil : "win con: \(m.theirWin)", m.holding.isEmpty ? nil : "holding \(m.holding)"].compactMap { $0 }
            if !extra.isEmpty { Text(extra.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary) }
        }
    }
    private var controls: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                Text("Clash Hands").font(.system(size: 26, weight: .bold, design: .rounded))
                Text(m.accountsLine).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Text(m.phase.rawValue + (m.played > 0 ? " · \(m.played) played" : "")).font(.callout.monospacedDigit()).foregroundStyle(accent)
            }
            if !m.live.isEmpty { Text(m.live).font(.system(size: 15, weight: .semibold, design: .monospaced)) }
            if !m.theirDeck.isEmpty { theirDeckRow }
            HStack(spacing: 14) {
                Button(action: m.togglePlay) {
                    Label((m.running && m.phase != .deck) || m.phase == .connecting ? "Stop" : "Play", systemImage: (m.running && m.phase != .deck) || m.phase == .connecting ? "stop.fill" : "play.fill")
                        .font(.title3.weight(.semibold)).frame(width: 150, height: 44)
                }.buttonStyle(.borderedProminent).tint((m.running && m.phase != .deck) || m.phase == .connecting ? .red : accent)
                VStack(alignment: .leading, spacing: 6) {
                    Picker("", selection: $m.iTapBattle) { Text("I tap Battle").tag(true); Text("Auto: it taps Battle").tag(false) }
                        .pickerStyle(.segmented).labelsHidden().disabled(m.running).frame(width: 260)
                    if !m.iTapBattle {
                        HStack { Toggle("Until I stop it", isOn: $m.untilStopped)
                            Stepper("\(m.matches)", value: $m.matches, in: 1...30).disabled(m.untilStopped) }.disabled(m.running)
                    } else { Text("HANDS takes over each battle you start").font(.caption).foregroundStyle(.secondary) }
                }
                if let end = m.countdownEnds {
                    TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                        Text("Next match in \(max(0, Int(end.timeIntervalSinceNow.rounded(.up)))) s").font(.title3.monospacedDigit()).foregroundStyle(accent)
                    }
                }
                Spacer()
                if m.running && m.phase != .deck { Button("Stop now", role: .destructive, action: m.stopNow).help("Leaves a match in progress unplayed") }
            }
            HStack(spacing: 10) {
                Text("Plays on").foregroundStyle(.secondary)
                Picker("", selection: Binding(get: { m.target }, set: { m.setTarget($0) })) {
                    if m.target.isEmpty { Text("Looking for an iPhone or iPad…").tag("") }
                    ForEach(m.phones, id: \.udid) { p in Text("\(p.name) through iPhone Mirror 2" + (p.connected ? "" : " (not connected)")).tag(p.udid) }
                    Divider()
                    Text("Fallback: this Mac's iPhone Mirroring (phone locked, nearby)").tag(Model.apple)
                }.labelsHidden().frame(width: 440).disabled(m.running || m.phase == .connecting)
                Spacer()
                Toggle("Screen", systemImage: "rectangle.righthalf.inset.filled", isOn: $showScreen.animation(.easeOut(duration: 0.2)))
                    .toggleStyle(.button).help(showScreen ? "Hide the device's live screen" : "Show the device's live screen beside the controls")
            }
            GroupBox {
                HStack(spacing: 8) {
                    ForEach(m.deck, id: \.self) { c in
                        VStack(spacing: 4) {
                            CardPicture(name: c).frame(width: 58, height: 70)
                            Text(c).font(.caption2).lineLimit(1).frame(width: 64)
                        }
                    }
                    Spacer()
                    Button("Pick deck", systemImage: "rectangle.stack", action: m.changeDeck).disabled(m.running)
                    Button("Perfect deck", systemImage: "wand.and.stars") { showPerfect = true }
                        .help("Reads all your cards between matches and builds the best deck + the deck to grow into")
                    Button("Rules", systemImage: "slider.horizontal.3") { showRules = true }
                    Button("Boards", systemImage: "cpu") { showBoards = true }.help("The Clash Finger board (status, Wi-Fi, networks, firmware) and the iosayudante USB flasher")
                }
            } label: { Text(m.account.isEmpty ? "Deck (read from the hand when a battle starts)" : "Deck · \(m.account) (read from the hand each battle)").font(.headline) }
            .sheet(isPresented: $showRules) { RulesPanel(running: m.running) }
            .sheet(isPresented: $showBoards) { BoardsHub(accent: accent) }   // Clash Finger control (FingerPanel.swift) + iosayudante flasher
            .sheet(isPresented: $showPerfect) { PerfectDeckPanel(pd: perfect, hands: m, accent: accent) }
            GroupBox {
                VStack(alignment: .leading, spacing: 3) {
                    if m.results.isEmpty { Text("No matches recorded yet. Each match's result is written to matches/results.jsonl.")
                        .font(.caption).foregroundStyle(.secondary) }
                    ForEach(m.results.suffix(4).reversed(), id: \.log) { r in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(r.result.uppercased()).font(.caption.weight(.bold)).frame(width: 62, alignment: .leading)
                                .foregroundStyle(r.result == "win" ? .green : r.result == "loss" ? .red : .secondary)
                            Text(r.note).font(.caption).lineLimit(1).truncationMode(.tail).help(r.note)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                HStack { Text("Results").font(.headline); Text(m.record).font(.callout.monospacedDigit()).foregroundStyle(accent)
                    if let t = m.results.last(where: { $0.trophiesAfter != nil })?.trophiesAfter { Text("· \(t) trophies").font(.callout).foregroundStyle(.secondary) } }
            }
            ScrollViewReader { sv in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(m.log.enumerated()), id: \.offset) { i, l in Text(l).font(.system(size: 11, design: .monospaced)).id(i) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }.background(.black.opacity(0.35)).clipShape(RoundedRectangle(cornerRadius: 8))
                .onChange(of: m.log.count) { _, n in sv.scrollTo(n - 1, anchor: .bottom) }
            }
            HStack {
                Image(systemName: "iphone").foregroundStyle(.secondary)
                Text("Phone buttons: \(m.phoneURL)/play · /deck · /status").font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
                Text(m.target == Model.apple ? "The pointer is borrowed for ~0.3 s per card while playing" : "Taps go to the device as touches: the Mac's pointer stays yours")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 776)
    }
}

struct CardPicture: View {
    let name: String
    var body: some View {
        let key = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: home + "/data/cards-db.json")))) as? [[String: Any]]
        let norm = { (s: String) in s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let k = key?.first { norm($0["name"] as? String ?? "") == norm(name) }?["key"] as? String ?? ""
        if let img = NSImage(contentsOfFile: home + "/data/card-art/\(k).png") { Image(nsImage: img).resizable().scaledToFit() }
        else { RoundedRectangle(cornerRadius: 6).fill(.gray.opacity(0.3)) }
    }
}

/// The phone buttons: GET /<token>/play | /deck | /stop | /status on port 8765 of the home Wi-Fi.
final class PhoneServer {
    let model: Model; var listener: NWListener?
    init(model: Model) { self.model = model }
    func start() {
        listener = try? NWListener(using: .tcp, on: 8765)
        listener?.newConnectionHandler = { [weak self] c in self?.serve(c) }
        listener?.start(queue: .main)
    }
    private func serve(_ c: NWConnection) {
        c.start(queue: .main)
        c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self, let data, let req = String(data: data, encoding: .utf8), let first = req.split(separator: "\r\n").first else { c.cancel(); return }
            let parts = first.split(separator: " "); let path = parts.count > 1 ? String(parts[1]) : "/"
            Task { @MainActor in
                let (type, body, ok) = await self.answer(path)
                let head = "HTTP/1.1 \(ok ? "200 OK" : "403 Forbidden")\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
            }
        }
    }
    /// The phone remote (Isidro, Dec 19 2026: "set up the phone remote", to take Clash Hands on the go): /<token>/ is a
    /// page with the device's screen (refreshed every 1.5 s) and Play / Stop / Pick deck; /<token>/screen.jpg is the
    /// screen, fetched from the mirror server on this Mac (which only listens on the Mac itself) and shrunk to a JPEG.
    /// Everything needs the secret token; away from home it is reached through Tailscale.
    @MainActor private func answer(_ path: String) async -> (String, Data, Bool) {
        let p = path.split(separator: "?").first.map { $0.split(separator: "/").map(String.init) } ?? []
        guard p.first == model.token else { return ("text/plain", Data("forbidden".utf8), false) }
        if p.count == 1 { return ("text/html; charset=utf-8", Data(PhoneServer.page(model.token).utf8), true) }
        if p[1] == "screen.jpg" {
            let base = model.target.isEmpty || model.target == Model.apple ? nil : "http://localhost:\(Model.port(model.target))"
            if let base, let u = URL(string: base + "/shot"), let (d, _) = try? await URLSession.shared.data(from: u),
               let img = NSImage(data: d), let jpg = PhoneServer.small(img, width: 540) { return ("image/jpeg", jpg, true) }
            return ("text/plain", Data("no picture".utf8), true)
        }
        if p[1] == "info" {
            let j: [String: Any] = ["status": "\(model.phase.rawValue), \(model.played) played", "record": model.record, "live": model.live,
                                    "theirDeck": model.theirDeck, "theirWin": model.theirWin, "holding": model.holding,
                                    "device": model.targetName, "log": Array(model.log.suffix(6))]
            return ("application/json", (try? JSONSerialization.data(withJSONObject: j)) ?? Data(), true)
        }
        return ("text/plain; charset=utf-8", Data(route(path).utf8), true)
    }
    static func small(_ img: NSImage, width: CGFloat) -> Data? {
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let h = (CGFloat(cg.height) * width / CGFloat(cg.width)).rounded()
        guard let ctx = CGContext(data: nil, width: Int(width), height: Int(h), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium; ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: h))
        guard let out = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: out).representation(using: .jpeg, properties: [.compressionFactor: 0.6])
    }
    static func page(_ t: String) -> String { """
    <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
    <meta name="apple-mobile-web-app-capable" content="yes"><title>Clash Hands</title><style>
    body{margin:0;background:#0d0f12;color:#e8eaed;font:15px -apple-system,system-ui;padding:env(safe-area-inset-top) 12px 24px}
    h1{font-size:17px;margin:14px 0 4px}#st{color:#9aa0a6;min-height:20px}
    img{width:100%;border-radius:10px;background:#000;aspect-ratio:3/4;object-fit:contain;margin:8px 0}
    .b{display:flex;gap:8px}button{flex:1;padding:16px 0;border:0;border-radius:12px;font:600 16px -apple-system;color:#fff;background:#2b2f36}
    #play{background:#1f6feb}#msg{color:#f0b429;min-height:20px;margin-top:8px}pre{white-space:pre-wrap;color:#9aa0a6;font-size:12px}
    </style></head><body><h1>Clash Hands</h1><div id="st">…</div><div id="lv" style="font:600 16px ui-monospace,monospace;margin-top:6px"></div><div id="td" style="color:#f0b429;font-size:14px;margin-top:4px"></div><img id="v" alt="screen">
    <div class="b"><button id="play">Play / Stop</button><button id="stop">Stop after match</button><button id="deck">Pick deck</button></div>
    <div id="msg"></div><pre id="log"></pre><script>
    const T="/\(t)";
    async function go(c){document.getElementById('msg').textContent='…';const r=await fetch(T+'/'+c);document.getElementById('msg').textContent=await r.text();info()}
    const $=id=>document.getElementById(id);
    $('play').onclick=()=>go('play');$('stop').onclick=()=>go('stop');$('deck').onclick=()=>go('deck');
    async function info(){try{const j=await (await fetch(T+'/info')).json();$('st').textContent=j.device+' · '+j.status+' · '+j.record;$('lv').textContent=j.live||'';const d=j.theirDeck||[];$('td').textContent=d.length?('Their deck '+Math.min(d.length,8)+'/8: '+d.join(', ')+(j.theirWin?' · win con '+j.theirWin:'')+(j.holding?' · holding '+j.holding:'')):'';$('log').textContent=j.log.join('\\n')}catch(e){$('st').textContent='Mac not reachable'}}
    function frame(){const i=new Image();i.onload=()=>{$('v').src=i.src;setTimeout(frame,1500)};i.onerror=()=>setTimeout(frame,3000);i.src=T+'/screen.jpg?'+Date.now()}
    frame();info();setInterval(info,1500);
    </script></body></html>
    """ }

    @MainActor private func route(_ path: String) -> String {
        let p = path.split(separator: "/").map(String.init)
        guard p.count == 2, p[0] == model.token else { return "forbidden" }
        switch p[1] {
        case "play":
            let wasRunning = (model.running && model.phase != .deck) || model.phase == .connecting
            model.togglePlay()
            return wasRunning ? (model.phase == .stopping ? "Stopping after this match" : "Stopped")
                : model.target == Model.apple ? (model.iTapBattle ? "On. Tap Battle and HANDS takes over (lock the phone so mirroring connects)." : "Playing. Lock your phone so mirroring can connect.")
                : "Connecting to \(model.targetName). Open Clash there and tap Battle: HANDS takes over."
        case "stop": if model.running { model.requestStop() }; return "Stopping"
        case "deck": model.changeDeck(); return model.phase == .deck ? "Picking the best deck and pasting it into the game." : "Stop playing first"
        default: return "\(model.phase.rawValue), \(model.played) played"
        }
    }
}

@main struct ClashHandsApp: App {
    @StateObject private var model = Model()
    @State private var server: PhoneServer? = nil
    @State private var awake: NSObjectProtocol? = nil
    init() { BoardsCLI.runIfAsked(); PerfectDeckCLI.runIfAsked() }   // --boards-* (BoardsPanel.swift), --perfect-deck-* (PerfectDeckPanel.swift)
    var body: some Scene {
        WindowGroup("Clash Hands") {
            ContentView().environmentObject(model).preferredColorScheme(.dark)
                .onAppear {
                    if server == nil { let s = PhoneServer(model: model); s.start(); server = s }
                    // keep the Mac awake while the app is open, so the phone buttons always answer (a closed lid still sleeps)
                    if awake == nil { awake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated], reason: "Clash Hands phone buttons") }
                }
        }.windowResizability(.contentMinSize)
    }
}

/// The engine's output split into whole lines. Bytes after the last newline wait for the next read; an empty read
/// (end of the pipe) hands over what is left.
final class LineCarry: @unchecked Sendable {
    private var buf = Data()
    private let lock = NSLock()
    func feed(_ d: Data) -> [String] {
        lock.lock(); defer { lock.unlock() }
        if d.isEmpty {                                    // the engine closed its output
            defer { buf.removeAll() }
            return buf.isEmpty ? [] : [String(decoding: buf, as: UTF8.self)]
        }
        buf.append(d)
        guard let last = buf.lastIndex(of: 0x0A) else { return [] }
        let whole = buf[buf.startIndex..<last]
        buf = Data(buf[buf.index(after: last)...])
        return String(decoding: whole, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }
}

/// One finished match as the engine writes it (the full record is in matches/results.jsonl).
struct MatchRow: Codable {
    var log: String
    var result: String
    var note: String
    var trophiesAfter: Int?
}
