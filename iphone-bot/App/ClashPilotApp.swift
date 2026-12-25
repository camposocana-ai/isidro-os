import UserNotifications
import ReplayKit
import SwiftUI

@main
struct ClashPilotApp: App {
    /// `--bench` (devicectl launch … -- --bench): time the Eye on the saved frame with no taps, result in bench.txt in the
    /// app group (the Mac copies it back with devicectl).
    init() {
        CardDB.dir = (Bundle.main.resourcePath ?? "") + "/crhome"     // the bundled card table (Perfect deck builds here)
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--bench") {
            let variant = i + 1 < args.count ? args[i + 1] : "default"     // default | serial | fast | serialfast
            DispatchQueue.global(qos: .userInitiated).async {
                let text = Bench.run(variant: variant)
                try? text.write(to: Pilot.dir.appendingPathComponent("bench-\(variant).txt"), atomically: true, encoding: .utf8)
                let mac = PilotSettings.load().mac
                if !mac.isEmpty, let d = try? JSONSerialization.data(withJSONObject: ["bench": text]) { UDP.send(d, host: mac, port: Pilot.macPort) }
            }
        }
    }
    var body: some Scene {
        WindowGroup { ContentView().preferredColorScheme(.dark) }
    }
}

/// Apple's own "start broadcast" button, aimed at our extension (iOS asks the user to confirm; an app can't start it alone).
struct BroadcastButton: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let v = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 64, height: 64))
        v.preferredExtension = "com.chenchosapps.clashpilot.broadcast"
        v.showsMicrophoneButton = false
        return v
    }
    func updateUIView(_ v: RPSystemBroadcastPickerView, context: Context) {}
}

// MARK: - The look (Dec 19 2026, Isidro: "give us a cool UI on the iphone app like what u did for the mac, the data etc.")
// Same family as the Mac's Clash Hands: dark, one warm amber accent, rounded bold title, card pictures, a results record.
enum Look {
    static let accent = Color(red: 0.98, green: 0.74, blue: 0.20)
    static let bg = Color(red: 0.055, green: 0.06, blue: 0.075)
    static let panel = Color.white.opacity(0.055)
    static let line = Color.white.opacity(0.09)
    static let elixir = Color(red: 0.86, green: 0.32, blue: 0.88)
    static let theirs = Color(red: 1.0, green: 0.38, blue: 0.36)
    static let mine = Color(red: 0.38, green: 0.62, blue: 1.0)
    static let win = Color(red: 0.36, green: 0.85, blue: 0.48)
}

struct Panel<Content: View>: View {
    var title: String? = nil
    var trailing: String? = nil
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if title != nil || trailing != nil {
                HStack(alignment: .firstTextBaseline) {
                    if let title { Text(title.uppercased()).font(.caption.weight(.bold)).tracking(1.2).foregroundStyle(.secondary) }
                    Spacer()
                    if let trailing { Text(trailing).font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(Look.accent) }
                }
            }
            content
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Look.panel))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Look.line, lineWidth: 1))
    }
}

/// A card's picture from the bundled card art (crhome/data/card-art/<key>.png, keys from cards-db.json).
enum CardArt {
    private static let keys: [String: String] = {
        let url = URL(fileURLWithPath: (Bundle.main.resourcePath ?? "") + "/crhome/data/cards-db.json")
        guard let d = try? Data(contentsOf: url), let a = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return [:] }
        var out: [String: String] = [:]
        for c in a { if let n = c["name"] as? String, let k = c["key"] as? String { out[norm(n)] = k } }
        return out
    }()
    private static var cache: [String: UIImage] = [:]
    static func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
    static func image(_ name: String) -> UIImage? {
        guard let k = keys[norm(name)] else { return nil }
        if let i = cache[k] { return i }
        let i = UIImage(contentsOfFile: (Bundle.main.resourcePath ?? "") + "/crhome/data/card-art/\(k).png")
        cache[k] = i; return i
    }
}

struct CardTile: View {
    let name: String
    var picked = false
    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06))
                if let img = CardArt.image(name), name != "empty" { Image(uiImage: img).resizable().scaledToFit().padding(3) }
                else { Image(systemName: name == "empty" ? "circle.dashed" : "questionmark").foregroundStyle(.tertiary) }
            }
            .aspectRatio(0.8, contentMode: .fit)
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(picked ? Look.accent : Color.clear, lineWidth: 2.5))
            .shadow(color: picked ? Look.accent.opacity(0.45) : .clear, radius: 8)
            Text(name == "empty" ? "—" : name).font(.caption2.weight(picked ? .bold : .regular)).lineLimit(1)
                .foregroundStyle(picked ? Look.accent : .secondary)
        }.frame(maxWidth: .infinity)
    }
}

struct ContentView: View {
    @State private var hinge = HingeReading()
    @State private var settings = PilotSettings.load()
    @State private var stats: PilotStats? = nil
    @State private var inbox = UDPInbox(port: Pilot.statsPort)
    @State private var matches = MatchRecord.loadAll()
    @State private var benchText = ""
    @State private var benching = false
    @State private var confirmPlay = false
    @State private var readHistory: [Double] = []
    private let tick = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    private var live: Bool { (stats?.running ?? false) && Date().timeIntervalSince1970 - (stats?.updated ?? 0) < 4 }
    private var record: (w: Int, l: Int, d: Int) {
        (matches.filter { $0.result == "win" }.count, matches.filter { $0.result == "loss" }.count, matches.filter { $0.result == "draw" }.count)
    }

    // Dec 21 2026, Isidro: "lets fix up the UI on the clash pilot app, clean it up and categorize it, settings and
    // "cheats"" + "under cheats it should be a list of games, for now just show clash". Four tabs: Live (the match and
    // the engine), Cheats (games -> Clash Royale: mode, emotes, auto deck, perfect deck, decks), Board (BoardControl.swift),
    // Settings.
    var body: some View {
        TabView {
            liveTab.tabItem { Label("Live", systemImage: "gauge.with.dots.needle.67percent") }
            cheatsTab.tabItem { Label("Cheats", systemImage: "gamecontroller.fill") }
            BoardControlView(settings: $settings).tabItem { Label("Board", systemImage: "cpu") }
            settingsTab.tabItem { Label("Settings", systemImage: "gearshape.fill") }
        }
        .tint(Look.accent)
        .task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
        .onReceive(tick) { _ in
            for d in inbox?.drain() ?? [] {
                if let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], o["kind"] as? String == "match" {
                    if let m = try? JSONDecoder().decode(MatchRecord.self, from: d) {
                        if let i = matches.firstIndex(where: { $0.started == m.started }) {
                            if matches[i].result.isEmpty, !m.result.isEmpty { matches[i].result = m.result; matches[i].crowns = m.crowns; MatchRecord.saveAll(matches) }
                        } else { matches.insert(m, at: 0); MatchRecord.saveAll(matches) }
                    }
                } else if let s = try? JSONDecoder().decode(PilotStats.self, from: d) {
                    if s.reads != stats?.reads, s.readMs > 0 { readHistory.append(s.readMs); if readHistory.count > 40 { readHistory.removeFirst() } }
                    stats = s
                }
            }
            settings.save()                       // the extension picks them up within a second
        }
        .alert("Play mode taps cards for real", isPresented: $confirmPlay) {
            Button("Play") { settings.mode = "play"; settings.save() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clash Pilot taps cards from your hand into the arena (and sends emotes if on). With Auto deck & upgrades on, it also works the Cards menu between matches: gold upgrades and deck changes, never gems, money or the Shop.")   // auto-deck
        }
    }

    // MARK: header + broadcast
    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HingeReader(reading: $hinge).frame(width: 0, height: 0)
            HStack(alignment: .firstTextBaseline) {
                Text("Clash Pilot").font(.system(size: 32, weight: .heavy, design: .rounded))
                Spacer()
                if hinge.status != "unknown" {
                    Text("Duo \(hinge.status)" + (hinge.status == "half open" ? " \(Int(hinge.angle))°" : ""))
                        .font(.caption.weight(.heavy))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(Look.accent.opacity(0.15)))
                }
                HStack(spacing: 6) {
                    Circle().fill(live ? Look.win : Color.gray).frame(width: 8, height: 8)
                        .shadow(color: live ? Look.win : .clear, radius: 4)
                    Text(live ? "LIVE" : "OFF").font(.caption.weight(.heavy)).tracking(1)
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill((live ? Look.win : Color.gray).opacity(0.15)))
            }
            .padding(.top, 8)
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(Look.accent.opacity(0.16))
                    Circle().strokeBorder(Look.accent.opacity(0.6), lineWidth: 1.5)
                    BroadcastButton().frame(width: 44, height: 44)
                }.frame(width: 62, height: 62)
                VStack(alignment: .leading, spacing: 3) {
                    Text(live ? "Reading the screen" : "Tap to start the broadcast").font(.headline)
                    Text(live ? "Mode \(settings.mode.capitalized) · \(stats?.profile ?? "")" : "Then open Clash Royale and start a match.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
    }

    // MARK: the battle
    private func battlePanel(_ s: PilotStats) -> some View {
        let pick = suggestedCard(s.suggestion)
        return Panel(title: "Battle", trailing: s.commands > 0 ? "\(s.commands) played" : nil) {
            HStack(alignment: .lastTextBaseline) {
                Text(s.timer.isEmpty ? "–:––" : s.timer).font(.system(size: 46, weight: .bold, design: .rounded).monospacedDigit())
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(max(s.elixir, 0))").font(.system(size: 30, weight: .heavy, design: .rounded).monospacedDigit()).foregroundStyle(Look.elixir)
                    Text("ELIXIR").font(.caption2.weight(.bold)).tracking(1).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 3) {
                ForEach(0..<10, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 3).fill(i < s.elixir ? Look.elixir : Color.white.opacity(0.08)).frame(height: 10)
                }
            }
            if s.towers.count == 6 {
                VStack(spacing: 6) {
                    towerRow(Array(s.towers[0..<3]), Look.theirs, "Them")
                    towerRow(Array(s.towers[3..<6]), Look.mine, "Me")
                }
            }
            HStack(spacing: 8) {
                ForEach(Array((s.hand + Array(repeating: "empty", count: max(0, 4 - s.hand.count))).prefix(4).enumerated()), id: \.offset) { _, c in
                    CardTile(name: c, picked: pick != nil && CardArt.norm(c) == CardArt.norm(pick!))
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Label(s.suggestion.isEmpty ? "Thinking…" : s.suggestion, systemImage: "brain.head.profile")
                    .font(.footnote.weight(.semibold)).foregroundStyle(pick != nil ? Look.accent : .primary).lineLimit(2)
                if !s.lastPlay.isEmpty {
                    Label(s.lastPlay, systemImage: "hand.tap").font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                }
                if !s.lastEmote.isEmpty {
                    Label("Emote: \(s.lastEmote)", systemImage: "face.smiling").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func towerRow(_ hp: [Int], _ color: Color, _ who: String) -> some View {
        HStack(spacing: 8) {
            Text(who).font(.caption2.weight(.bold)).foregroundStyle(color).frame(width: 34, alignment: .leading)
            ForEach(Array(hp.enumerated()), id: \.offset) { i, v in
                HStack(spacing: 4) {
                    Image(systemName: i == 1 ? "crown.fill" : "building.columns.fill").font(.caption2)
                    Text(v < 0 ? "–" : v == 0 ? "down" : "\(v)").font(.caption.monospacedDigit().weight(.semibold))
                }
                .foregroundStyle(v == 0 ? Color.secondary : color)
                .frame(maxWidth: .infinity).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 8).fill(color.opacity(v == 0 ? 0.04 : 0.12)))
            }
        }
    }

    private func suggestedCard(_ s: String) -> String? {
        guard !s.isEmpty, !s.hasPrefix("wait"), let r = s.range(of: " (") else { return nil }
        return String(s[..<r.lowerBound])
    }

    private var idlePanel: some View {
        Panel(title: "Battle") {
            HStack(spacing: 12) {
                Image(systemName: live ? "eye" : "moon.zzz").font(.title2).foregroundStyle(Look.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(live ? "Watching for a battle" : "Not reading the screen").font(.headline)
                    Text(live ? "Start a match in Clash: Pilot takes over once the arena shows."
                              : "Start the broadcast with the round button above.").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: numbers
    private var vitals: some View {
        let s = stats
        return Panel(title: "Engine", trailing: live ? String(format: "%.0f fps", s?.fps ?? 0) : nil) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                vital("Read", s.map { String(format: "%.0f", $0.readMs) } ?? "–", "ms")
                vital("Reads", s.map { String(format: "%.1f", $0.readsPerSec) } ?? "–", "/ s")
                vital("Memory", s.map { String(format: "%.0f", $0.memMB) } ?? "–", "MB")
                vital("Board", s.map { $0.boardRTTms >= 0 ? String(format: "%.0f", $0.boardRTTms) : "none" } ?? "–",
                      s.map { $0.boardHost == "192.168.4.1" ? "ms · board Wi-Fi" : $0.boardHost.hasPrefix("172.20.10.") ? "ms · hotspot" : $0.boardRTTms >= 0 ? "ms · Wi-Fi" : "not found" } ?? "ms ping")
            }
            if readHistory.count > 2 { Spark(values: readHistory).frame(height: 34) }
            if let s, !s.boardNet.isEmpty {
                Label("Board on \(s.boardNet) · signal \(s.boardRSSI) dBm (\(s.boardRSSI >= -60 ? "strong" : s.boardRSSI >= -72 ? "ok" : "weak"))", systemImage: "wifi")
                    .font(.caption).foregroundStyle(s.boardRSSI >= -72 ? Color.secondary : Look.theirs)
            }
            if let s { Text("\(s.boardOK) board answers · \(s.boardFail) missed · \(s.reads) reads · peak \(Int(s.memPeakMB)) MB")
                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
        }
    }

    private func vital(_ k: String, _ v: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(k.uppercased()).font(.caption2.weight(.bold)).tracking(1).foregroundStyle(.secondary)
            HStack(alignment: .lastTextBaseline, spacing: 4) {
                Text(v).font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit())
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.04)))
    }

    // MARK: matches
    private var matchesPanel: some View {
        let r = record
        return Panel(title: "Matches", trailing: matches.isEmpty ? nil : "\(r.w)W · \(r.l)L · \(r.d)D") {
            if matches.isEmpty {
                Text("Each match Pilot plays shows up here with its plays. Tap how it ended so we can learn from it.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach($matches) { $m in
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(m.playList.enumerated()), id: \.offset) { _, p in Text(p).font(.caption2.monospaced()) }
                        Text("read \(m.readMsAvg) ms avg · peak \(m.memPeakMB) MB").font(.caption2).foregroundStyle(.secondary).padding(.top, 4)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(m.result.isEmpty ? "HOW DID IT GO?" : m.result.uppercased())
                                .font(.caption.weight(.heavy)).foregroundStyle(resultColor(m.result))
                            Spacer()
                            if !m.crowns.isEmpty { Text(m.crowns).font(.caption.monospacedDigit().weight(.bold)).foregroundStyle(resultColor(m.result)) }
                            Text("\(when(m.started)) · \(m.seconds / 60):\(String(format: "%02d", m.seconds % 60)) · \(m.plays) plays")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        if m.result.isEmpty {
                            HStack(spacing: 8) {
                                ForEach(["win", "loss", "draw"], id: \.self) { res in
                                    Button(res.capitalized) { m.result = res; MatchRecord.saveAll(matches) }
                                        .font(.caption.weight(.bold)).buttonStyle(.bordered).tint(resultColor(res))
                                }
                            }
                        }
                    }
                }
                .tint(.secondary)
                if m.id != matches.last?.id { Divider().overlay(Look.line) }
            }
        }
    }

    private func resultColor(_ r: String) -> Color { r == "win" ? Look.win : r == "loss" ? Look.theirs : r == "draw" ? .secondary : Look.accent }
    private func when(_ started: String) -> String {        // "2026-12-19_192245" -> "19:22"
        let p = started.split(separator: "_"); guard p.count == 2, p[1].count >= 4 else { return started }
        let t = Array(p[1]); return "\(t[0])\(t[1]):\(t[2])\(t[3])"
    }

    // MARK: tabs
    private var liveTab: some View {
        ScrollView {
            VStack(spacing: 14) {
                header
                if live, let s = stats, s.battle { battlePanel(s) } else { idlePanel }
                vitals
                matchesPanel
            }.padding(.horizontal, 16).padding(.bottom, 30)
        }.background(Look.bg.ignoresSafeArea())
    }

    private var cheatsTab: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    TabHeader(title: "Cheats", subtitle: "Pick a game")
                    NavigationLink { clashCheats } label: {
                        HStack(spacing: 14) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Look.accent.opacity(0.16))
                                Image(systemName: "crown.fill").font(.title2).foregroundStyle(Look.accent)
                            }.frame(width: 54, height: 54)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Clash Royale").font(.headline).foregroundStyle(.primary)
                                Text("Mode \(settings.mode.capitalized) · emotes \(settings.emotes ? "on" : "off") · auto deck \(settings.autoDeck ? "on" : "off")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(.tertiary)
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Look.panel))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Look.line, lineWidth: 1))
                    }.buttonStyle(.plain)
                    Text("More games can join this list later.").font(.caption).foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .leading)
                }.padding(.horizontal, 16).padding(.bottom, 30)
            }
            .background(Look.bg.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private var clashCheats: some View {
        ScrollView {
            VStack(spacing: 14) {
                Panel(title: "Bot") {
                    Picker("Mode", selection: Binding(get: { settings.mode }, set: { m in
                        if m == "play" { confirmPlay = true } else { settings.mode = m; settings.save() }
                    })) {
                        Text("Proof").tag("proof"); Text("Pointer").tag("pointer"); Text("Watch").tag("watch"); Text("Play").tag("play")
                    }.pickerStyle(.segmented)
                    Text(modeHelp).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Toggle("Emotes (hello, cheer, laugh)", isOn: Binding(get: { settings.emotes }, set: { settings.emotes = $0; settings.save() })).tint(Look.accent)
                    // >>> auto-deck
                    Toggle("Auto deck & upgrades", isOn: Binding(get: { settings.autoDeck }, set: { settings.autoDeck = $0; settings.save() })).tint(Look.accent)
                    Text("In Play, between matches: reads your cards every 10 matches, switches to a clearly better deck (and back if it does worse), upgrades cards with gold. Never gems, money or the Shop. Account: \(settings.autoAccount).")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    // <<< auto-deck
                }
                PerfectDeckPanel(settings: $settings, stats: stats, live: live)
                AutoChangesPanel(settings: settings, stats: stats)     // auto-deck: "What changed"
                DecksPanel()
            }.padding(.horizontal, 16).padding(.bottom, 30)
        }
        .background(Look.bg.ignoresSafeArea())
        .navigationTitle("Clash Royale").navigationBarTitleDisplayMode(.inline)
    }

    private var settingsTab: some View {
        ScrollView {
            VStack(spacing: 14) {
                TabHeader(title: "Settings")
                Panel(title: "Numbers to the Mac") {
                    TextField("Mac address (optional)", text: $settings.mac).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.numbersAndPunctuation).onSubmit { settings.save() }.textFieldStyle(.roundedBorder)
                    Text("Match numbers also go to the Mac at this address (home Wi-Fi only).").font(.caption).foregroundStyle(.secondary)
                }
                Panel(title: "Testing") {
                    Toggle("Save menu frames (max 40)", isOn: Binding(get: { settings.saveFrames }, set: { settings.saveFrames = $0; settings.save() })).tint(Look.accent)
                    Button(benching ? "Reading…" : "Time one read", systemImage: "stopwatch") { bench() }.buttonStyle(.bordered).tint(Look.accent).disabled(benching)
                    if !benchText.isEmpty { Text(benchText).font(.caption2.monospaced()) }
                }
                Panel(title: "About") {
                    Text("Clash Pilot \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") · board update \(BoardAPI.bundled?.0 ?? "none")")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 16).padding(.bottom, 30)
        }.background(Look.bg.ignoresSafeArea())
    }

    private var modeHelp: String {
        switch settings.mode {
        case "pointer": return "Moves the board's pointer between two spots every 2 s, never clicks."
        case "watch": return "Reads the screen and decides plays, but touches nothing."
        case "play": return settings.boardAxes.isEmpty ? "Board axes not checked yet: Play only shows what it would do." : "Taps the Brain's plays through the board."
        default: return "Counts frames, memory and board pings. Touches nothing."
        }
    }

    private func bench() {
        benching = true; benchText = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let text = Bench.run(variant: "fast")
            DispatchQueue.main.async { benchText = text; benching = false }
        }
    }
}

/// Read times as a small line (last ~40 reads).
struct Spark: View {
    let values: [Double]
    var body: some View {
        GeometryReader { g in
            let hi = max(values.max() ?? 1, 1), n = max(values.count - 1, 1)
            Path { p in
                for (i, v) in values.enumerated() {
                    let pt = CGPoint(x: g.size.width * CGFloat(i) / CGFloat(n), y: g.size.height * (1 - CGFloat(v / hi)))
                    if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
            }.stroke(Look.accent, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
    }
}

/// The Eye + Brain on the saved 964 x 1448 battle frame f44 (true: hand Minions, Arrows, Archers, Musketeer; elixir 8;
/// timer 0:21), 6 reads in a row; the first one pays for loading Vision's models.
enum Bench {
    /// Where the memory goes, one piece at a time in a fresh process: text model (fast), troop feature print, then a
    /// whole read. Each line = memory after that step.
    static func parts() -> String {
        CardDB.dir = (Bundle.main.resourcePath ?? "") + "/crhome"
        Eye.ocrFast = true; Eye.ocrSerial = true
        var out = String(format: "parts · start %.1f MB\n", Pilot.memoryMB().used)
        func step(_ name: String, _ f: () -> Void) {
            let t0 = Date(); autoreleasepool { f() }
            out += String(format: "%@: %.1f MB (%.0f ms)\n", name, Pilot.memoryMB().used, Date().timeIntervalSince(t0) * 1000)
        }
        guard let fr = Frame.load(CardDB.dir + "/samples/f44.png") else { return "sample frame missing" }
        step("frame loaded") {}
        step("text model, 1 box") { _ = Eye.ocrMany(fr, [Layout.timer]) }
        step("text model, 7 boxes") { _ = Eye.ocrMany(fr, [Layout.timer, Layout.enemyLeftHP, Layout.enemyRightHP, Layout.myLeftHP, Layout.myRightHP, Layout.myKingHP, Layout.elixirDigit]) }
        step("troop print, 1") { if let c = fr.crop(CGRect(x: 400, y: 500, width: 120, height: 140)) { _ = TroopID.featurePrint(c) } }
        var eye: Eye? = nil, brain: Brain? = nil
        step("Eye + Brain init") { eye = Eye(templateDir: CardDB.dir + "/templates"); brain = Brain() }
        step("whole read 1") { if let g = brain?.decide(eye!.read(fr, t: 0)) { _ = g } }
        step("whole read 2") { if let g = brain?.decide(eye!.read(fr, t: 1)) { _ = g } }
        return out
    }

    static func run(variant: String = "default") -> String {
        if variant == "parts" { return parts() }
        Eye.ocrSerial = variant.contains("serial"); Eye.ocrFast = variant.contains("fast")
        CardDB.dir = (Bundle.main.resourcePath ?? "") + "/crhome"
        let m0 = Pilot.memoryMB().used
        let i0 = Date()
        let eye = Eye(templateDir: CardDB.dir + "/templates"), brain = Brain()
        let initMs = Date().timeIntervalSince(i0) * 1000
        let mInit = Pilot.memoryMB().used
        guard let f = Frame.load(CardDB.dir + "/samples/f44.png") else { return "sample frame missing" }
        var ms: [Double] = [], eyeMs: [Double] = [], s = GameState(), g: Suggestion? = nil, peak = 0.0
        var mems: [Double] = []
        for i in 0..<12 {
            autoreleasepool {
                let r0 = Date()
                s = eye.read(f, t: Double(i))
                let r1 = Date()
                g = brain.decide(s)
                ms.append(Date().timeIntervalSince(r0) * 1000); eyeMs.append(r1.timeIntervalSince(r0) * 1000)
            }
            let m = Pilot.memoryMB().used; mems.append(m); peak = max(peak, m)
        }
        let m1 = Pilot.memoryMB().used
        let rest = ms.dropFirst().sorted()
        let text = String(format: "variant %@ · device %@ iOS %@\nEye+Brain init %.0f ms\nfirst read %.0f ms; next 11 median %.0f ms, min %.0f, max %.0f; Eye part median %.0f ms\nmemory %.1f -> %.1f after init -> peak %.1f, end %.1f MB\n",
                          variant, deviceModel(), UIDevice.current.systemVersion, initMs, ms[0], rest[rest.count / 2], rest.first!, rest.last!,
                          eyeMs.dropFirst().sorted()[5], m0, mInit, peak, m1)
            + "memory after each read: " + mems.map { String(format: "%.0f", $0) }.joined(separator: " ") + "\n"
            + "sees: battle \(s.battle), elixir \(s.elixir ?? -1), timer \(s.timer ?? "-"), hand \(s.hand.joined(separator: ", "))\n"
            + "towers: enemy \(s.enemyLeft.map(String.init) ?? "-")/\(s.enemyRight.map(String.init) ?? "-") mine \(s.myLeft.map(String.init) ?? "-")/\(s.myRight.map(String.init) ?? "-") (true 895/1260, -/1512)\n"
            + "brain: \(g?.action ?? "-") \(g?.card ?? "") \(g?.rule ?? "")\n"
        Pilot.log("bench: " + text.replacingOccurrences(of: "\n", with: " | "))
        return text
    }
    static func deviceModel() -> String {
        var u = utsname(); uname(&u)
        return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}


/// Suggested decks (Isidro, Dec 19 2026: "Allow to suggest new decks when done.. or deck improvements,, give us a deck
/// copy/ so we can paste it in game"). Read from the bundled data/decks/suggested.json (tools/deck-link.py --write).
/// "Copy to Clash" opens Clash's own copy-deck screen; "Copy link" puts the share link on the clipboard.
struct SuggestedDeck: Decodable, Identifiable {
    let account: String, name: String, cards: [String], why: String, change: String?, link: String, app: String, elixir: Double?
    var id: String { account + name }
    static func load() -> [SuggestedDeck] {
        struct F: Decodable { let decks: [SuggestedDeck] }
        let url = URL(fileURLWithPath: (Bundle.main.resourcePath ?? "") + "/crhome/data/decks/suggested.json")
        guard let d = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(F.self, from: d) else { return [] }
        return f.decks
    }
}

struct DecksPanel: View {
    @State private var decks = SuggestedDeck.load()
    @State private var copied = ""
    @Environment(\.openURL) private var openURL
    var body: some View {
        if !decks.isEmpty {
            Panel(title: "Suggested decks", trailing: "\(decks.count)") {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(decks) { d in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(d.account).font(.headline)
                                Text(d.name).font(.subheadline).foregroundStyle(.secondary)
                                Spacer()
                                if let e = d.elixir { Text(String(format: "%.1f avg", e)).font(.caption.monospacedDigit()).foregroundStyle(Look.elixir) }
                            }
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                                ForEach(d.cards, id: \.self) { CardTile(name: $0) }
                            }
                            if let c = d.change { Text(c).font(.caption.weight(.semibold)).foregroundStyle(Look.accent) }
                            Text(d.why).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 10) {
                                Button {
                                    if let u = URL(string: d.app) { openURL(u) { ok in if !ok, let w = URL(string: d.link) { openURL(w) } } }
                                } label: { Label("Copy to Clash", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity) }
                                    .buttonStyle(.borderedProminent).tint(Look.accent).foregroundStyle(.black)
                                Button {
                                    UIPasteboard.general.string = d.link; copied = d.id
                                } label: { Label(copied == d.id ? "Copied" : "Copy link", systemImage: copied == d.id ? "checkmark" : "link").frame(maxWidth: .infinity) }
                                    .buttonStyle(.bordered).tint(.white)
                            }.font(.subheadline.weight(.semibold))
                        }
                    }
                }
            }
        }
    }
}

// MARK: the Duo's hinge (Isidro, Dec 20 2026: "when i open clash pilot look for duo positioning if open or closed").
// iOS 27.1's UIHingeInteraction reports only to the app in front, so Clash Pilot reads it while it is open and saves the
// last reading to hinge.json in the shared folder (the broadcast tells open from closed during a match by frame size).
struct HingeReading: Equatable { var status = "unknown"; var angle = 0.0 }

struct HingeReader: UIViewRepresentable {
    @Binding var reading: HingeReading
    func makeUIView(context: Context) -> UIView {
        let v = UIView(frame: .zero); v.isUserInteractionEnabled = false
        if #available(iOS 27.1, *) {
            v.addInteraction(UIHingeInteraction { _, update in
                guard let h = update.hinge else { reading = HingeReading(status: "unknown", angle: 0); return }
                let s: String
                switch h.status { case .closed: s = "closed"; case .partiallyOpen: s = "half open"; case .fullyOpen: s = "open"; default: s = "unknown" }
                let r = HingeReading(status: s, angle: Double(h.angle) * (abs(h.angle) <= 3.2 ? 180 / .pi : 1))
                reading = r
                let j = ["status": r.status, "angle": String(Int(r.angle.rounded())), "at": String(Date().timeIntervalSince1970)]
                if let d = try? JSONSerialization.data(withJSONObject: j) { try? d.write(to: Pilot.dir.appendingPathComponent("hinge.json")) }
            })
        }
        return v
    }
    func updateUIView(_ v: UIView, context: Context) {}
}
