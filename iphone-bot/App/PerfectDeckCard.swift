import SwiftUI
import UIKit

/// Perfect deck on the iPhone (Isidro, Dec 20 2026: "perfect deck button would, go through the players collection and
/// make a ultimate dekc suggestion"). Clash Pilot never taps menus, so the user scrolls: the button turns on the card
/// scan (settings.cardScan), the broadcast extension reads every owned card and level from the Cards screen as it goes by
/// (CardPageReader), and the count shows here live. When nothing new has shown for 5 s, the cards are saved for the
/// account and the deck is built on the phone (PerfectDeck.build: DeckChooser + the ultimate deck, Sources/CREye),
/// with why, the deck to grow into, the upgrade path, and the copy link (tap = Clash's own copy-deck screen).
struct PerfectDeckPanel: View {
    @Binding var settings: PilotSettings
    let stats: PilotStats?
    let live: Bool
    @AppStorage("pd.account") private var account = "account-b"   // the Duo plays account-b (Isidro, Dec 20: "the duo")
    @State private var plan: PerfectDeck.Plan? = nil
    @State private var phase = "idle"            // idle | scanning | built
    @State private var startedAt = 0.0
    @State private var copied = false
    @State private var note = ""
    @State private var api: Api? = nil            // tools/cr-api.py's collection for this account, when bundled
    @Environment(\.openURL) private var openURL
    private let tick = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    private var count: Int { stats?.scanCards.count ?? 0 }
    private var quietFor: Double { Date().timeIntervalSince1970 - max(stats?.scanLastNew ?? 0, startedAt) }

    var body: some View {
        Panel(title: "Perfect deck", trailing: phase == "scanning" ? "\(count) cards" : plan.map { String(format: "%.1f avg", $0.nowElixir) }) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text("Account").font(.subheadline).foregroundStyle(.secondary)
                    TextField("account", text: $account).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .font(.subheadline.weight(.semibold)).disabled(phase == "scanning")
                    Spacer()
                    if phase == "scanning" {
                        Button("Done") { finish() }.buttonStyle(.bordered).tint(.white).disabled(count == 0)
                        Button("Cancel", role: .cancel) { settings.cardScan = false; settings.save(); phase = plan == nil ? "idle" : "built" }
                            .buttonStyle(.bordered).tint(.white)
                    }
                }
                if phase == "scanning" { scanning } else {
                    // Supercell's own API (tools/cr-api.py): every card and level at once, no scrolling (Dec 20 2026)
                    if let a = api {
                        Button { use(a.cards, king: a.king, from: "Supercell API") } label: {
                            Label("Use my cards (from Supercell)", systemImage: "bolt.fill").frame(maxWidth: .infinity)
                        }.buttonStyle(.bordered).tint(Look.accent).font(.subheadline.weight(.semibold))
                        Text("Cards from Supercell's API, \(Self.age(a.when)) old · \(a.cards.count) cards" + (a.king.map { " · King \($0)" } ?? ""))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Button { start() } label: {
                        Label(plan == nil ? "Perfect deck: read my cards" : "Read my cards again", systemImage: "wand.and.stars").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).tint(Look.accent).foregroundStyle(.black).font(.subheadline.weight(.semibold))
                    if !note.isEmpty { Text(note).font(.caption).foregroundStyle(Look.theirs) }
                }
                if let p = plan, phase != "scanning" { planView(p) }
            }
        }
        .onAppear { load(); syncAuto() }
        .onChange(of: account) { _, _ in load(); syncAuto() }
        .onReceive(tick) { _ in
            guard phase == "scanning", let s = stats, s.scanOn else { return }
            // the whole collection seen (the game's "Found: n/m"), or 5 s with nothing new after at least 8 cards
            let total = s.scanFound.split(separator: "/").first.flatMap { Int($0) }
            if count >= 8 && (quietFor >= 5 || (total != nil && count >= total!)) { finish() }
        }
    }

    private var scanning: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(count)").font(.system(size: 34, weight: .heavy, design: .rounded).monospacedDigit()).foregroundStyle(Look.accent)
                Text(stats?.scanFound.isEmpty == false ? "of \(stats!.scanFound.split(separator: "/").first ?? "") found" : "cards read")
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                if live { ProgressView() } else { Text("broadcast off").font(.caption.weight(.bold)).foregroundStyle(Look.theirs) }
            }
            ForEach(Array(["Keep the broadcast on (round button at the top).", "In Clash: Cards → Collection.",
                           "Scroll down slowly to the last card. Nothing is tapped for you."].enumerated()), id: \.offset) { i, s in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(i + 1)").font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(Look.accent).frame(width: 12)
                    Text(s).font(.caption)
                }
            }
            Text(live ? (stats?.scanNote ?? "") + (count >= 8 ? " · saves after 5 s with nothing new" : "") : "Start the broadcast first, then open Clash's Cards screen.")
                .font(.caption2).foregroundStyle(.secondary)
            if let cards = stats?.scanCards, !cards.isEmpty {
                Text(cards.keys.sorted().prefix(40).map { "\($0) \(cards[$0]! > 0 ? String(cards[$0]!) : "?")" }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(4)
            }
        }
    }

    private func planView(_ p: PerfectDeck.Plan) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Play now").font(.headline)
                Text(String(format: "%.1f elixir", p.nowElixir)).font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(Look.elixir)
                Spacer()
                Text("\(p.owned) cards").font(.caption).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 8) {
                ForEach(p.now, id: \.self) { c in
                    VStack(spacing: 2) {
                        CardTile(name: c.name)
                        Text(c.level.map { "Lv \($0)" } ?? "").font(.caption2.weight(.bold).monospacedDigit()).foregroundStyle(Look.accent)
                    }
                }
            }
            Text(p.summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            // a plan saved before the app had the card ids has empty links: make them again from its 8 cards (Dec 20 2026)
            let names = p.now.map(\.name)
            let made = p.app.isEmpty ? PerfectDeck.links(names) : (p.link, p.app)
            let missing = made.1.isEmpty ? DeckPaste.link(names).missing : []
            HStack(spacing: 10) {
                Button {
                    if let u = URL(string: made.1) { openURL(u) { ok in if !ok, let w = URL(string: made.0) { openURL(w) } } }
                } label: { Label("Copy to Clash", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(Look.accent).foregroundStyle(.black).disabled(made.1.isEmpty)
                Button { UIPasteboard.general.string = made.0; copied = true } label: {
                    Label(copied ? "Copied" : "Copy link", systemImage: copied ? "checkmark" : "link").frame(maxWidth: .infinity)
                }.buttonStyle(.bordered).tint(.white).disabled(made.0.isEmpty)
            }.font(.subheadline.weight(.semibold))
            if made.1.isEmpty {
                Text(names.count != 8 ? "No copy link: the deck has \(names.count) cards, not 8."
                     : "No copy link: no card id for \(missing.joined(separator: ", ")).")
                    .font(.caption).foregroundStyle(.orange)
            }
            if !p.why.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("WHY").font(.caption2.weight(.bold)).tracking(1.2).foregroundStyle(.secondary)
                    ForEach(Array(p.why.prefix(8).enumerated()), id: \.offset) { _, w in
                        Text("• " + w).font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("GROW INTO").font(.caption2.weight(.bold)).tracking(1.2).foregroundStyle(.secondary)
                    Text(p.growName).font(.caption.weight(.semibold))
                    Spacer()
                    Text(String(format: "%.1f", p.growElixir)).font(.caption.monospacedDigit()).foregroundStyle(Look.elixir)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 8), spacing: 4) {
                    ForEach(p.grow, id: \.self) { c in
                        VStack(spacing: 1) {
                            Group {
                                if let img = CardArt.image(c.name) { Image(uiImage: img).resizable().scaledToFit() }
                                else { RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.06)).aspectRatio(0.8, contentMode: .fit) }
                            }.opacity(c.level == nil ? 0.35 : 1)
                            Text(c.level.map { "\($0)" } ?? "🔒").font(.system(size: 9, weight: .bold).monospacedDigit()).foregroundStyle(Look.accent)
                        }
                    }
                }
                ForEach(Array(p.path.prefix(8).enumerated()), id: \.offset) { i, s in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(i + 1)").font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(Look.accent).frame(width: 12)
                        Text(s).font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !p.growLink.isEmpty, p.growApp != p.app {
                    Button { if let u = URL(string: p.growApp) { openURL(u) } } label: { Label("Try the grow-into deck", systemImage: "arrow.up.forward.app") }
                        .font(.caption.weight(.semibold)).tint(Look.accent)
                }
            }
        }
    }

    // MARK: state

    private func start() {
        note = ""
        guard !account.trimmingCharacters(in: .whitespaces).isEmpty else { note = "Type the account name first."; return }
        startedAt = Date().timeIntervalSince1970; phase = "scanning"
        settings.cardScan = true; settings.save()
    }

    /// Stop the scan, keep the cards (merged with what this account had), build the deck here on the phone.
    private func finish() {
        settings.cardScan = false; settings.save()
        let read = stats?.scanCards ?? [:]
        var owned = Self.owned(account)
        for (k, v) in read { owned[k] = v > 0 ? v : (owned[k] ?? 1) }
        guard owned.count >= 8 else { phase = plan == nil ? "idle" : "built"; note = "Only \(owned.count) cards read: scroll the whole Collection, then try again."; return }
        use(owned, king: nil, from: "\(read.count) cards read")
    }

    /// Keep these cards for the account (Auto deck reads them too) and build the deck here on the phone.
    private func use(_ owned: [String: Int], king: Int?, from: String) {
        note = ""
        if let d = try? JSONEncoder().encode(owned) { UserDefaults.standard.set(d, forKey: "pd.owned." + key) }
        var p = PerfectDeck.build(owned: owned, account: key, kingLevel: king)
        if from == "Supercell API" { p.source = "Supercell API + " + p.source }
        plan = p; phase = "built"; copied = false
        if let d = try? JSONEncoder().encode(p) { UserDefaults.standard.set(d, forKey: "pd.plan." + key) }
        Pilot.log("perfect deck for \(key): \(from), \(owned.count) kept; " + p.now.map(\.name).joined(separator: ", "))
    }

    /// crhome/data/collections/<account>.json from tools/cr-api.py ("source": "api"): cards and game levels, King level,
    /// and when it was fetched (a "fetched"/"time" ISO field if the file has one, else the file's date in the bundle).
    struct Api { var cards: [String: Int]; var king: Int?; var when: Date }
    static func api(_ key: String) -> Api? {
        let path = (Bundle.main.resourcePath ?? "") + "/crhome/data/collections/\(key).json"
        guard !key.isEmpty, let d = FileManager.default.contents(atPath: path),
              let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], j["source"] as? String == "api",
              let cards = j["cards"] as? [String: Int], cards.count >= 8 else { return nil }
        let stamp = ((j["fetched"] ?? j["time"]) as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        let mtime = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        return Api(cards: cards, king: (j["towerLevel"] ?? j["king"]) as? Int, when: stamp ?? mtime ?? Date())
    }
    static func age(_ d: Date) -> String {
        let s = max(0, Date().timeIntervalSince(d))
        return s < 3600 ? "\(Int(s / 60)) min" : s < 86400 ? "\(Int(s / 3600)) h" : "\(Int(s / 86400)) d"
    }

    private var key: String { account.lowercased().filter { $0.isLetter || $0.isNumber } }
    /// auto-deck: the extension's Auto deck & upgrades works on the account named here
    private func syncAuto() { if !key.isEmpty, settings.autoAccount != key { settings.autoAccount = key; settings.save() } }
    static func owned(_ account: String) -> [String: Int] {
        let k = account.lowercased().filter { $0.isLetter || $0.isNumber }
        return UserDefaults.standard.data(forKey: "pd.owned." + k).flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) } ?? [:]
    }
    private func load() {
        api = Self.api(key)
        plan = UserDefaults.standard.data(forKey: "pd.plan." + key).flatMap { try? JSONDecoder().decode(PerfectDeck.Plan.self, from: $0) }
        if phase != "scanning" { phase = plan == nil ? "idle" : "built" }
    }
}

// >>> auto-deck (Dec 20 2026)
/// "What changed": what Auto deck & upgrades did by itself (deck switches and why, switches back, upgrades and the gold
/// they cost), newest first. The extension sends its newest lines with the stats; the app keeps them (the extension's
/// files are its own: no app group). A deck the taps couldn't put in shows as one "Copy to Clash" button.
struct AutoChangesPanel: View {
    let settings: PilotSettings
    let stats: PilotStats?
    @AppStorage("auto.log") private var kept = ""
    @Environment(\.openURL) private var openURL
    private var lines: [String] { kept.split(separator: "\n").map(String.init) }

    var body: some View {
        Panel(title: "What changed", trailing: settings.autoDeck ? "auto on" : "auto off") {
            VStack(alignment: .leading, spacing: 6) {
                if let n = stats?.autoNote, !n.isEmpty { Text(n).font(.caption.weight(.semibold)) }
                if let l = stats?.autoLink, !l.isEmpty, let u = URL(string: l) {
                    Button { openURL(u) } label: { Label("Copy to Clash", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent).tint(Look.accent).foregroundStyle(.black).font(.subheadline.weight(.semibold))
                }
                if lines.isEmpty {
                    Text(settings.autoDeck ? "Nothing yet. In Play, between matches, the bot checks its deck every 10 matches and upgrades cards with gold."
                                           : "Auto deck & upgrades is off (Settings).").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array(lines.reversed().prefix(12).enumerated()), id: \.offset) { _, l in
                    Text(l).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onChange(of: stats?.autoLog ?? []) { _, new in
            var all = lines
            for l in new where !all.contains(l) { all.append(l) }
            kept = all.suffix(60).joined(separator: "\n")
        }
    }
}
// <<< auto-deck
