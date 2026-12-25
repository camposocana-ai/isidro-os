import AppKit
import SwiftUI

/// Perfect deck (Isidro, Dec 20 2026: "perfect deck button would, go through the players collection and make a ultimate
/// dekc suggestion"). Pressing it sends the bot, between matches only, to Cards → Collection; it reads every card and
/// level page by page (Sources/CREye/PerfectDeck.swift), saves the account's cards, goes back home, and builds the plan:
/// the 8 cards to play now with levels and average elixir, why, the deck to grow into and its upgrade path, the copy link,
/// and "Use this deck" (pastes it through the copy-deck link, Pick deck's DeckPaste flow) after a confirm step here.
/// A match in progress is never touched: the scan waits for it to end. In Auto mode the bot is held between matches
/// with its own file, ~/Desktop/cr-eye/.hold (`.stop` is shared with the night runner and is never used here).

/// The engine's plan file, data/perfect-deck/<account>.json (PerfectDeck.Plan in the engine). Every field optional:
/// an older or newer engine still opens.
struct PDPlan: Codable {
    struct Card: Codable, Hashable { var name: String; var level: Int?; var elixir: Int? }
    var account: String?
    var made: String?
    var source: String?
    var owned: Int?
    var kingLevel: Int?
    var now: [Card]?
    var nowElixir: Double?
    var why: [String]?
    var growName: String?
    var grow: [Card]?
    var growElixir: Double?
    var path: [String]?
    var link: String?
    var app: String?
    var growLink: String?
    var summary: String?
    static func load(_ account: String) -> PDPlan? {
        (try? Data(contentsOf: URL(fileURLWithPath: home + "/data/perfect-deck/\(account).json"))).flatMap { try? JSONDecoder().decode(PDPlan.self, from: $0) }
    }
}

@MainActor final class PerfectDeckModel: ObservableObject {
    enum State: Equatable { case idle, queued, reading, building, ready, confirm, using, used, failed }
    @Published var state: State = .idle
    @Published var step = ""
    @Published var page = 0
    @Published var found = ""                     // "27 of 121 found"
    @Published var plan: PDPlan? = nil
    @Published var account = ""
    @Published var error = ""
    @Published var log: [String] = []
    @Published var copied = false
    weak var hands: Model?
    private var proc: Process?
    private var heldByUs = false
    private var sawPD = false
    private var waitTask: Task<Void, Never>?
    let demo: Bool
    static let holdPath = home + "/.hold"

    init(demo: Bool = false) { self.demo = demo }
    var busy: Bool { [.queued, .reading, .building, .using].contains(state) }

    /// The sheet opens: the first time (nothing read yet this session) it starts reading the cards.
    func opened(_ m: Model) {
        hands = m
        if account.isEmpty { account = m.account }
        if plan == nil, !account.isEmpty { plan = PDPlan.load(account) }
        if state == .idle && !demo { start() }
    }

    func say(_ s: String) { log.append(s); if log.count > 300 { log.removeFirst(log.count - 300) } }

    /// Read the cards (device through iPhone Mirror 2), then build.
    func start() { run(job: "read") }
    /// Paste the plan's deck (after the confirm step).
    func use() { run(job: "use") }
    /// Build again from the cards already on file (no taps).
    func rebuild() {
        guard !account.isEmpty else { fail("No account seen yet: press Read my cards first."); return }
        launch(["perfect-deck", "--account", account]); state = .building; step = "Building from \(account)'s saved cards…"
    }

    private func run(job: String) {
        guard let m = hands, !busy else { return }
        error = ""; page = 0; found = ""
        if m.target == Model.apple || m.target.isEmpty {
            fail("Perfect deck reads the cards through iPhone Mirror 2: pick the iPhone or iPad under \"Plays on\". (Build from saved cards works now.)"); return }
        if m.phase == .deck || m.phase == .connecting { fail("Busy changing the deck or connecting: try again in a moment."); return }
        if job == "use", account.isEmpty || plan?.now?.count != 8 { fail("No deck to use yet."); return }
        if m.running {
            // the bot is playing: only between matches. Auto mode is held with .hold; "I tap Battle" taps nothing between
            // matches by itself, so its waiting screen is enough (don't start a battle while the cards are read).
            FileManager.default.createFile(atPath: PerfectDeckModel.holdPath, contents: Data()); heldByUs = true
            state = .queued
            step = m.phase == .battle || m.phase == .starting ? "A match is on: \(job == "use" ? "the deck goes in" : "the cards are read") right after it."
                : "Waiting for the bot to pause between matches…"
            say(step)
            waitTask?.cancel()
            waitTask = Task { @MainActor [weak self] in
                var ticks = 0
                while let self, !Task.isCancelled, self.state == .queued {
                    let ready = m.engineHeld || (m.iTapBattle && m.phase == .waiting) || !m.running
                    if ready { self.go(job, base: "http://localhost:\(Model.port(m.target))"); return }
                    ticks += 1
                    if ticks % 120 == 0 { FileManager.default.createFile(atPath: PerfectDeckModel.holdPath, contents: Data()) }   // keep it fresh (15 min rule)
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
            }
            return
        }
        state = .queued; step = "Connecting to \(m.targetName)…"; say(step)
        Task { @MainActor in
            guard let base = await m.connectHomePhone() else { if self.state == .queued { self.fail("\(m.targetName) didn't connect.") }; return }
            self.go(job, base: base)
        }
    }

    private func go(_ job: String, base: String) {
        guard state == .queued else { return }
        if job == "use" {
            state = .using; step = "Pasting the deck…"
            launch(["perfect-deck", "--use", "--account", account, "--phone", base])
        } else {
            state = .reading; step = "Opening Cards…"
            launch(["perfect-deck", "--phone", base])
        }
    }

    func cancel() {
        waitTask?.cancel(); proc?.terminate(); releaseHold()
        if busy { state = plan == nil ? .idle : .ready; step = "Stopped."; say("Stopped by you.") }
    }
    private func releaseHold() {
        if heldByUs { try? FileManager.default.removeItem(atPath: PerfectDeckModel.holdPath); heldByUs = false }
    }
    private func fail(_ s: String) { error = s; state = .failed; say(s) }

    private func launch(_ args: [String]) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CR_EYE_ENGINE"] ?? engine); p.arguments = args
        var env = ProcessInfo.processInfo.environment; env["CR_EYE_HOME"] = home; env["CR_EYE_APP"] = "1"; p.environment = env
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        let carry = LineCarry(); sawPD = false
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil }
            let lines = carry.feed(d)
            guard !lines.isEmpty else { return }
            Task { @MainActor in for l in lines { self?.handle(l) } }
        }
        p.terminationHandler = { [weak self] _ in Task { @MainActor in self?.ended() } }
        say("> cr-eye " + args.joined(separator: " "))
        do { try p.run(); proc = p } catch { fail("Could not start the engine: \(error.localizedDescription)") }
    }

    func handle(_ line: String) {
        guard line.hasPrefix("@pd ") else { if !line.hasPrefix("@") && !line.isEmpty { say(line) }; return }
        sawPD = true
        let rest = String(line.dropFirst(4))
        let (kind, text) = rest.firstIndex(of: " ").map { (String(rest[..<$0]), String(rest[rest.index(after: $0)...])) } ?? (rest, "")
        switch kind {
        case "step":
            step = text; say(text)
            if let r = text.range(of: #"page (\d+) \((\d+)( of (\d+))? found\)"#, options: .regularExpression) {
                let nums = text[r].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                if nums.count >= 2 { page = nums[0]; found = "\(nums[1])" + (nums.count >= 3 ? " of \(nums[2])" : "") + " found" }
            }
            if text.hasPrefix("Account ") { account = String(text.dropFirst(8).prefix { $0 != "." }) }
            if text.hasPrefix("Building") { state = .building }
        case "plan":
            if let d = try? Data(contentsOf: URL(fileURLWithPath: text)), let p = try? JSONDecoder().decode(PDPlan.self, from: d) {
                plan = p; account = p.account ?? account; state = .ready; step = "Done." }
            else { fail("The plan file couldn't be read (\(text)).") }
        case "used": state = .used; step = "Pasted: " + text + ". The bot learns it from the hand at the next battle."; say(step)
        case "error": fail(text)
        default: say(rest)
        }
    }

    private func ended() {
        releaseHold(); proc = nil
        if !sawPD && busy { fail("This engine build has no Perfect deck yet: it arrives with the next Clash Hands update (tools/hands-update.sh).") }
        else if busy { state = plan == nil ? .failed : .ready; if error.isEmpty && plan == nil { error = "Stopped before a deck was built." } }
    }
}

struct PerfectDeckPanel: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var pd: PerfectDeckModel
    var hands: Model?                              // nil in the picture render
    let accent: Color
    @State private var showLog = false
    @State private var showAllWhy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Perfect deck").font(.system(size: 22, weight: .bold, design: .rounded))
                Text(pd.account.isEmpty ? "reads your cards, builds the best 8" : pd.account).font(.callout).foregroundStyle(.secondary)
                Spacer()
                if pd.busy { Button("Stop", role: .destructive) { pd.cancel() } }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if pd.busy || pd.state == .failed || pd.state == .used { statusBox }
            if let p = pd.plan, p.now?.count == 8 { planView(p) }
            else if !pd.busy && pd.state != .failed {
                Text("No deck built yet for this account. Press Read my cards: between matches the bot opens Cards → Collection, reads every card and its level, and comes back home.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Button(pd.plan == nil ? "Read my cards" : "Read my cards again", systemImage: "rectangle.stack.badge.person.crop") { pd.start() }.disabled(pd.busy)
                Button("Build from saved cards", systemImage: "hammer") { pd.rebuild() }.disabled(pd.busy || pd.account.isEmpty)
                Spacer()
                Text("Only between matches · never gems or money").font(.caption).foregroundStyle(.secondary)   // auto-deck: upgrades are gold
            }
            if !pd.account.isEmpty { AutoChangesBox(account: pd.account, accent: accent) }   // auto-deck
            DisclosureGroup(isExpanded: $showLog) {
                ScrollViewReader { sv in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 1) {
                            ForEach(Array(pd.log.enumerated()), id: \.offset) { i, l in
                                Text(l).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled).id(i)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                    }.frame(height: 110).background(.black.opacity(0.35)).clipShape(RoundedRectangle(cornerRadius: 8))
                    .onChange(of: pd.log.count) { _, n in sv.scrollTo(n - 1, anchor: .bottom) }
                }
            } label: { Text("Log").font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
        }
        .padding(22).frame(width: 760)
        .onAppear { if let hands { pd.opened(hands) } }
    }

    private var statusBox: some View {
        HStack(alignment: .center, spacing: 12) {
            if pd.busy { ProgressView().controlSize(.small) }
            else { Image(systemName: pd.state == .used ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(pd.state == .used ? .green : .orange) }
            VStack(alignment: .leading, spacing: 3) {
                Text(pd.state == .failed ? pd.error : pd.step).font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                if pd.state == .reading && pd.page > 0 && !pd.step.contains("page") { Text("Page \(pd.page) · \(pd.found)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                if pd.state == .queued { Text("Never during a battle: it starts when the bot is back on the home screen.").font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
        }
        .padding(12).background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.05)))
    }

    private func planView(_ p: PDPlan) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // play now
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("Play now").font(.headline)
                    pill(String(format: "%.1f elixir", p.nowElixir ?? 0), Color(red: 0.86, green: 0.32, blue: 0.88))
                    if let k = p.kingLevel { pill("King \(k)", .secondary) }
                    if (p.source ?? "").hasPrefix("Cards from Supercell's API") { pill("Cards from Supercell's API", .green) }
                    Spacer()
                    Text(made(p)).font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) { ForEach(p.now ?? [], id: \.self) { tile($0, big: true) } }
                if let s = p.summary, !s.isEmpty { Text(s).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).lineLimit(4) }
                actions(p)
            }
            .padding(14).background(RoundedRectangle(cornerRadius: 12).fill(accent.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(accent.opacity(0.35), lineWidth: 1))
            HStack(alignment: .top, spacing: 16) {
                // why
                VStack(alignment: .leading, spacing: 6) {
                    Text("Why").font(.subheadline.weight(.semibold))
                    let why = p.why ?? []
                    ForEach(Array(why.prefix(showAllWhy ? 40 : 6).enumerated()), id: \.offset) { _, w in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Circle().fill(accent).frame(width: 4, height: 4).offset(y: -2)
                            Text(w).font(.caption).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if why.count > 6 { Button(showAllWhy ? "Less" : "All \(why.count)") { showAllWhy.toggle() }.buttonStyle(.link).font(.caption) }
                }.frame(maxWidth: .infinity, alignment: .leading)
                // grow into + path
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Grow into").font(.subheadline.weight(.semibold))
                        Text(p.growName ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        if let e = p.growElixir { Text(String(format: "%.1f", e)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                    }
                    HStack(spacing: 4) { ForEach(p.grow ?? [], id: \.self) { tile($0, big: false) } }
                    let path = p.path ?? []
                    if path.isEmpty { Text("This is already the deck to grow into: level it evenly.").font(.caption).foregroundStyle(.secondary) }
                    ForEach(Array(path.prefix(7).enumerated()), id: \.offset) { i, s in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(i + 1)").font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(accent).frame(width: 12)
                            Text(s).font(.caption).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14).background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.04)))
        }
    }

    @ViewBuilder private func actions(_ p: PDPlan) -> some View {
        if pd.state == .confirm {
            HStack(spacing: 10) {
                Image(systemName: "hand.raised.fill").foregroundStyle(accent)
                Text("Paste these 8 cards into \(p.account ?? "this account")'s open deck slot? Runs from the home screen, between matches; nothing is bought.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Cancel") { pd.state = .ready }
                Button("Paste it") { pd.use() }.buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black)
            }
            .padding(10).background(RoundedRectangle(cornerRadius: 8).fill(accent.opacity(0.12)))
        } else {
            HStack(spacing: 10) {
                Button {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(p.link ?? "", forType: .string); pd.copied = true
                } label: { Label(pd.copied ? "Copied" : "Copy link", systemImage: pd.copied ? "checkmark" : "link") }
                    .disabled((p.link ?? "").isEmpty).help(p.link ?? "")
                Button { pd.state = .confirm } label: { Label("Use this deck", systemImage: "square.and.arrow.down.on.square") }
                    .buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black).disabled(pd.busy || (p.app ?? "").isEmpty)
                Spacer()
                Text("\(p.owned ?? 0) cards on file · \(p.source ?? "")").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private func pill(_ s: String, _ c: Color) -> some View {
        Text(s).font(.caption.weight(.bold).monospacedDigit()).padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(c.opacity(0.18))).foregroundStyle(c)
    }
    private func tile(_ c: PDPlan.Card, big: Bool) -> some View {
        let owned = c.level != nil
        return VStack(spacing: 3) {
            ZStack(alignment: .topLeading) {
                CardPicture(name: c.name).frame(width: big ? 72 : 36, height: big ? 86 : 43).opacity(owned ? 1 : 0.35)
                if let e = c.elixir, big {
                    Text("\(e)").font(.system(size: 10, weight: .heavy)).foregroundStyle(.white).frame(width: 17, height: 17)
                        .background(Circle().fill(Color(red: 0.86, green: 0.32, blue: 0.88))).offset(x: -4, y: -4)
                }
            }
            if big { Text(c.name).font(.caption2.weight(.semibold)).lineLimit(1).frame(width: 78) }
            Text(owned ? "Lv \(c.level!)" : "locked").font(.system(size: big ? 10 : 9, weight: .semibold).monospacedDigit())
                .foregroundStyle(owned ? accent : .secondary)
        }.frame(width: big ? 80 : 40)
    }
    private func made(_ p: PDPlan) -> String {
        guard let s = p.made, let d = ISO8601DateFormatter().date(from: s) else { return "" }
        let f = DateFormatter(); f.dateStyle = .none; f.timeStyle = .short
        return "built " + (Calendar.current.isDateInToday(d) ? f.string(from: d) : DateFormatter.localizedString(from: d, dateStyle: .short, timeStyle: .short))
    }
}

// >>> auto-deck (Dec 20 2026)
/// What auto deck changed by itself on this account (the engine's data/decks/history-<account>.jsonl: deck switches
/// with their reasons, switches back, gold upgrades with the gold they cost), and its off switch
/// (data/autodeck-off.json: off = no deck switches and no gold upgrades on that account; free Pass rewards still).
struct AutoChangesBox: View {
    let account: String
    let accent: Color
    @State private var rows: [[String: Any]] = []
    @State private var off = false
    private let tick = Timer.publish(every: 5, on: .main, in: .common).autoconnect()
    static var offPath: String { home + "/data/autodeck-off.json" }
    static func offList() -> [String] {
        (try? Data(contentsOf: URL(fileURLWithPath: offPath))).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }
    static func setOff(_ a: String, _ isOff: Bool) {
        var l = offList().filter { $0 != a }; if isOff { l.append(a) }
        try? JSONEncoder().encode(l.sorted()).write(to: URL(fileURLWithPath: offPath), options: .atomic)
    }
    static func history(_ a: String) -> [[String: Any]] {
        guard let s = try? String(contentsOfFile: home + "/data/decks/history-\(a).jsonl", encoding: .utf8) else { return [] }
        return s.split(separator: "\n").suffix(80).compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    }
    static func words(_ r: [String: Any]) -> String {
        let list = { (k: String) in (r[k] as? [String])?.joined(separator: ", ") ?? "" }
        switch r["kind"] as? String ?? "" {
        case "switch": return "Deck switched: in \(list("in")); out \(list("out")). " + ((r["why"] as? [String])?.first ?? "")
        case "revert": return "Switched back to the old deck: " + (r["why"] as? String ?? "")
        case "kept": return "New deck kept: " + (r["why"] as? String ?? "")
        case "upgrade": return "Upgraded \(r["card"] as? String ?? "?")" + ((r["to"] as? Int).map { " to level \($0)" } ?? "") + " for \(r["gold"] as? Int ?? 0) gold"
        case "plan": return "Checked the deck: " + (r["why"] as? String ?? "")
        case "scan": return "Read \(r["cards"] as? Int ?? 0) cards"
        default: return "\(r["kind"] as? String ?? ""): " + (r["why"] as? String ?? "")
        }
    }
    private var spent: Int { rows.filter { $0["kind"] as? String == "upgrade" }.compactMap { $0["gold"] as? Int }.reduce(0, +) }
    private var switches: Int { rows.filter { ["switch", "revert"].contains($0["kind"] as? String ?? "") }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Auto changes").font(.subheadline.weight(.semibold))
                Text("\(switches) deck change\(switches == 1 ? "" : "s") · \(spent) gold on upgrades").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Toggle("Auto deck & upgrades", isOn: Binding(get: { !off }, set: { on in off = !on; AutoChangesBox.setOff(account, !on) }))
                    .toggleStyle(.switch).controlSize(.small).font(.caption)
            }
            let shown = rows.filter { ($0["kind"] as? String) != "plan" || rows.count < 8 }.suffix(6).reversed()
            if shown.isEmpty { Text(off ? "Off for \(account): no deck switches, no gold upgrades." : "Nothing yet: between matches the bot checks the deck every 10 matches and upgrades cards with gold.").font(.caption).foregroundStyle(.secondary) }
            ForEach(Array(shown.enumerated()), id: \.offset) { _, r in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(AutoChangesBox.when(r)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).frame(width: 74, alignment: .leading)
                    Text(AutoChangesBox.words(r)).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12).background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.04)))
        .onAppear { load() }.onReceive(tick) { _ in load() }.onChange(of: account) { _, _ in load() }
    }
    private func load() { rows = AutoChangesBox.history(account); off = AutoChangesBox.offList().contains(account) }
    static func when(_ r: [String: Any]) -> String {
        guard let s = r["at"] as? String, let d = ISO8601DateFormatter().date(from: s) else { return "" }
        let f = DateFormatter(); f.dateFormat = "MMM d HH:mm"; return f.string(from: d)
    }
}
// <<< auto-deck

/// --perfect-deck-selftest: the sheet's line reader and plan reader, then the engine's own `perfect-deck --selftest`
/// (the card reader on tests/collection; engine from CR_EYE_ENGINE, else the app's). --perfect-deck-render OUT.png
/// [reading|ready|confirm]: the sheet as a picture, no window shown.
enum PerfectDeckCLI {
    static func runIfAsked() {
        let a = CommandLine.arguments
        if a.contains("--perfect-deck-selftest") { exit(MainActor.assumeIsolated { selfTest() } ? 0 : 1) }
        if let i = a.firstIndex(of: "--perfect-deck-render"), i + 1 < a.count {
            MainActor.assumeIsolated { render(to: a[i + 1], mode: a.count > i + 2 ? a[i + 2] : "ready") }
            exit(0)
        }
    }

    static let samplePlan = PDPlan(account: "account-a", made: "2026-12-20T18:00:00Z", source: "tools/deck-builder.py", owned: 12, kingLevel: 4,
        now: [.init(name: "Giant", level: 5, elixir: 5), .init(name: "Mini P.E.K.K.A", level: 5, elixir: 4), .init(name: "Musketeer", level: 5, elixir: 4),
              .init(name: "Goblin Cage", level: 3, elixir: 4), .init(name: "Fireball", level: 3, elixir: 4), .init(name: "Arrows", level: 5, elixir: 3),
              .init(name: "Minions", level: 4, elixir: 3), .init(name: "Spear Goblins", level: 4, elixir: 2)],
        nowElixir: 3.6, why: ["Giant (in 97% of matches): best answer Mini P.E.K.K.A, the counter table also lists Goblin Cage, Minions",
                              "Goblins (in 96% of matches): Arrows clears them for 3 elixir", "A Giant answer is in a 4-card hand 86% of the time"],
        growName: "Deck to grow into",
        grow: [.init(name: "Arrows", level: 5, elixir: 3), .init(name: "Giant", level: 5, elixir: 5), .init(name: "Inferno Tower", level: nil, elixir: 5),
               .init(name: "Mega Minion", level: nil, elixir: 3), .init(name: "Mini P.E.K.K.A", level: 5, elixir: 4), .init(name: "Minions", level: 4, elixir: 3),
               .init(name: "Skeleton Army", level: nil, elixir: 3), .init(name: "Zap", level: nil, elixir: 2)],
        growElixir: 3.5, path: ["Mega Minion in for Musketeer: unlocks in arena 3 (~600 trophies); play it once it reaches L5",
                                "Inferno Tower in for Goblin Cage: unlocks in arena 4 (~1000 trophies); play it once it reaches L5",
                                "Gold first: Musketeer up: 5 → 6 (400 gold)"],
        link: "https://link.clashroyale.com/deck/en?deck=26000003;26000018;26000014;27000012;28000000;28000001;26000005;26000019",
        app: "clashroyale://copyDeck?deck=26000003;26000018;26000014;27000012;28000000;28000001;26000005;26000019", growLink: "",
        summary: "account-a: King 4, 1162 trophies. Play now: a Giant beatdown at 3.6 elixir. Grow into an Inferno Tower deck as the cards unlock.")

    @MainActor static func selfTest() -> Bool {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { if !ok { fails += 1 }; print((ok ? "PASS " : "FAIL ") + what) }
        let pd = PerfectDeckModel(demo: true)
        pd.state = .reading
        pd.handle("@pd step Account account-c. Opening Cards…")
        check(pd.account == "account-c", "line: account from \"Account account-c.\"")
        pd.handle("@pd step Reading cards… page 3 (27 of 121 found)")
        check(pd.page == 3 && pd.found == "27 of 121 found" && pd.step.hasPrefix("Reading cards"), "line: page 3, 27 of 121 found")
        pd.handle("@pd step Reading cards… page 4 (31 found)")
        check(pd.page == 4 && pd.found == "31 found", "line: page without a total")
        pd.handle("@pd step Building the deck…")
        check(pd.state == .building, "line: building")
        let tmp = NSTemporaryDirectory() + "pd-plan-\(getpid()).json"
        try? JSONEncoder().encode(samplePlan).write(to: URL(fileURLWithPath: tmp))
        pd.handle("@pd plan " + tmp)
        check(pd.state == .ready && pd.plan?.now?.count == 8 && pd.plan?.path?.count == 3, "line: plan file read, 8 cards, 3 steps")
        try? FileManager.default.removeItem(atPath: tmp)
        pd.state = .using; pd.handle("@pd error Open account-c's home screen first. Nothing was tapped.")
        check(pd.state == .failed && pd.error.hasPrefix("Open account-c"), "line: error")
        // auto-deck: the Auto changes lines
        check(AutoChangesBox.words(["kind": "upgrade", "card": "Knight", "to": 4, "gold": 50]) == "Upgraded Knight to level 4 for 50 gold", "auto changes: an upgrade line")
        check(AutoChangesBox.words(["kind": "switch", "in": ["Knight"], "out": ["Archers"], "why": ["scores +1.50 better"]]) == "Deck switched: in Knight; out Archers. scores +1.50 better", "auto changes: a switch line")
        // an engine plan with fields this sheet doesn't know, and one missing most fields, both open
        let odd = #"{"account":"x","now":[{"name":"Knight","level":3}],"extra":1}"#
        check((try? JSONDecoder().decode(PDPlan.self, from: Data(odd.utf8)))?.now?.first?.level == 3, "plan: unknown and missing fields are fine")
        // the engine's own selftest (card reader on tests/collection, plan, collection files)
        let exe = ProcessInfo.processInfo.environment["CR_EYE_ENGINE"] ?? engine
        let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = ["perfect-deck", "--selftest"]
        var env = ProcessInfo.processInfo.environment; env["CR_EYE_HOME"] = home; p.environment = env
        let out = Pipe(); p.standardOutput = out; p.standardError = out
        if (try? p.run()) != nil {
            let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            let text = String(decoding: d, as: UTF8.self)
            text.split(separator: "\n").filter { !$0.contains("label retry") }.forEach { print("  engine: " + $0) }
            check(p.terminationStatus == 0 && text.contains("perfect-deck selftest: all passed"), "engine perfect-deck --selftest (\(exe))")
        } else { check(false, "engine not found at \(exe)") }
        print(fails == 0 ? "perfect-deck panel selftest: all passed" : "perfect-deck panel selftest: \(fails) failed")
        return fails == 0
    }

    @MainActor static func render(to path: String, mode: String) {
        let app = NSApplication.shared; app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .darkAqua)
        let pd = PerfectDeckModel(demo: true)
        pd.account = "account-a"
        pd.plan = (ProcessInfo.processInfo.environment["PD_RENDER_LIVE"] != nil ? PDPlan.load("account-a") : nil) ?? samplePlan
        pd.log = ["> cr-eye perfect-deck --phone http://localhost:8790", "Account account-a. Opening Cards…", "Reading cards… page 1 (8 of 12 found)",
                  "Reading cards… page 2 (12 of 12 found)", "Saved 12 cards read (12 on file, the game says 12 found) to data/collection.json", "Building the deck…"]
        switch mode {
        case "reading": pd.state = .reading; pd.step = "Reading cards… page 3 (27 of 121 found)"; pd.page = 3; pd.found = "27 of 121 found"; pd.plan = nil
        case "queued": pd.state = .queued; pd.step = "A match is on: the cards are read right after it."; pd.plan = nil
        case "confirm": pd.state = .confirm
        default: pd.state = .ready
        }
        let accent = Color(red: 0.98, green: 0.74, blue: 0.20)
        let view = PerfectDeckPanel(pd: pd, hands: nil, accent: accent).preferredColorScheme(.dark)
            .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua); win.contentView = host
        host.frame = NSRect(origin: .zero, size: size); host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { print("render: no bitmap"); return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        print("wrote \(path) (\(Int(size.width))x\(Int(size.height)))")
    }
}
