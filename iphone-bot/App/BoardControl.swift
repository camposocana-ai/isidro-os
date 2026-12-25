import SwiftUI

// MARK: - Board tab (Dec 21 2026, Isidro: "give full control of the board through our app, maybe even firmware updates,
// passwords etc.."). Talks to the board's JSON API (esp32-finger/src/usb_main.cpp: /api/status, /api/net, /api/wifi,
// /api/restart, /api/update/ask, /api/update) over the same Wi-Fi or the Personal Hotspot. Passwords only go TO the
// board (typed here, sent, then cleared); the board never sends one back. Firmware updates use the signed file this app
// carries (App/Firmware/finger-update.bin, made by esp32-finger/flash.sh app) and need a press of the board's BOOT button.

struct BoardStatus: Decodable {
    struct Net: Decodable { var name: String; var on: Bool }
    struct Upd: Decodable { var asking: Bool; var armed: Bool }
    var board: String; var version: String; var net: String; var own: Bool; var ip: String; var rssi: Int
    var home: Net; var hotspot: Net; var keyed: Bool; var lastTap: Int; var up: Int
    var update: Upd?
}

enum BoardAPI {
    static func url(_ host: String, _ path: String) -> URL? { URL(string: "http://\(host)\(path)") }
    static func status(_ host: String) async -> BoardStatus? {
        guard let u = url(host, "/api/status") else { return nil }
        var r = URLRequest(url: u); r.timeoutInterval = 3
        guard let (d, _) = try? await URLSession.shared.data(for: r) else { return nil }
        return try? JSONDecoder().decode(BoardStatus.self, from: d)
    }
    /// POST a form (x-www-form-urlencoded); returns (ok, message).
    @discardableResult static func post(_ host: String, _ path: String, _ form: [String: String] = [:], timeout: Double = 5) async -> (Bool, String) {
        guard let u = url(host, path) else { return (false, "bad address") }
        var r = URLRequest(url: u); r.httpMethod = "POST"; r.timeoutInterval = timeout
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        r.httpBody = form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").data(using: .utf8)
        do {
            let (d, resp) = try await URLSession.shared.data(for: r)
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200
            let say = ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["say"] as? String ?? ""
            return (ok, say)
        } catch { return (false, "No answer from the board.") }
    }
    /// The signed update, as a multipart upload (field "fw").
    static func upload(_ host: String, file: Data) async -> (Bool, String) {
        guard let u = url(host, "/api/update") else { return (false, "bad address") }
        let b = "----clashpilot\(UInt32.random(in: 0...UInt32.max))"
        var body = Data()
        body.append("--\(b)\r\nContent-Disposition: form-data; name=\"fw\"; filename=\"finger-update.bin\"\r\nContent-Type: application/octet-stream\r\n\r\n".data(using: .utf8)!)
        body.append(file)
        body.append("\r\n--\(b)--\r\n".data(using: .utf8)!)
        var r = URLRequest(url: u); r.httpMethod = "POST"; r.timeoutInterval = 120
        r.setValue("multipart/form-data; boundary=\(b)", forHTTPHeaderField: "Content-Type")
        do {
            let (d, resp) = try await URLSession.shared.upload(for: r, from: body)
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200
            let say = ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["say"] as? String ?? ""
            return (ok, say.isEmpty ? (ok ? "Updated." : "Nothing was installed.") : say)
        } catch {
            return (false, "The board dropped off during the update. If its light comes back green, check its version here.")
        }
    }
    /// The update this app carries: (version, file) or nil.
    static var bundled: (String, Data)? {
        let b = Bundle.main
        let bin = b.url(forResource: "finger-update", withExtension: "bin") ?? b.url(forResource: "finger-update", withExtension: "bin", subdirectory: "Firmware")
        let ver = b.url(forResource: "finger-version", withExtension: "txt") ?? b.url(forResource: "finger-version", withExtension: "txt", subdirectory: "Firmware")
        guard let bin, let ver, let d = try? Data(contentsOf: bin),
              let v = try? String(contentsOf: ver, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return (v, d)
    }
    /// "3.4.0" > "3.3.1"
    static func newer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) { let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0; if p != q { return p > q } }
        return false
    }
}

struct BoardControlView: View {
    @Binding var settings: PilotSettings
    @State private var host: String? = nil
    @State private var st: BoardStatus? = nil
    @State private var looking = false
    @State private var note = ""
    @State private var busy = false
    // Wi-Fi forms (passwords are never kept: cleared after each send)
    @State private var homeName = ""; @State private var homePass = ""
    @State private var hotName = ""; @State private var hotPass = ""
    @State private var editHome = false; @State private var editHot = false
    // update
    @State private var updStep = ""          // "", "ask", "send", "wait"
    @State private var updNote = ""
    @State private var confirmRestart = false
    // key + ping (moved from Settings)
    @State private var keyField = ""
    @State private var keySet = FingerKey.current != nil
    @State private var keyNote = ""
    @State private var pingText = ""
    private let tick = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                TabHeader(title: "Board", subtitle: st.map { "\($0.board) · firmware \($0.version)" } ?? "Clash Finger")
                statusPanel
                if let st { networksPanel(st); wifiPanel(st); updatePanel(st) }
                keyPanel
                toolsPanel
            }.padding(.horizontal, 16).padding(.bottom, 30)
        }
        .background(Look.bg.ignoresSafeArea())
        .task { await refresh(find: true) }
        .onReceive(tick) { _ in if !busy && updStep.isEmpty { Task { await refresh(find: false) } } }
        .alert("Restart the board?", isPresented: $confirmRestart) {
            Button("Restart") { Task { busy = true; if let h = host { await BoardAPI.post(h, "/api/restart") }; note = "Restarting: back in about 10 s."; try? await Task.sleep(nanoseconds: 9_000_000_000); busy = false; await refresh(find: true) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Don't restart it in the middle of a match: the board lets go of the screen while it starts up.") }
    }

    // MARK: status
    private var statusPanel: some View {
        Panel(title: "Status", trailing: looking ? "looking…" : nil) {
            if let st {
                HStack(spacing: 10) {
                    Circle().fill(st.own ? Look.accent : Look.win).frame(width: 10, height: 10).shadow(color: st.own ? Look.accent : Look.win, radius: 4)
                    Text(st.own ? "On its own Wi-Fi (Clash Finger)" : "Ready on \(st.net)").font(.headline)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    cell("Signal", st.own ? "–" : "\(st.rssi)", st.own ? "" : "dBm · \(st.rssi >= -60 ? "strong" : st.rssi >= -72 ? "ok" : "weak")")
                    cell("Address", st.ip, "")
                    cell("Last tap", st.lastTap < 0 ? "–" : "\(st.lastTap)", st.lastTap < 0 ? "not yet" : "s ago")
                    cell("Up for", "\(st.up / 3600)h \(st.up / 60 % 60)m", "")
                }
                Label(st.keyed ? "Commands signed (board key set)" : "Commands open (no board key)", systemImage: st.keyed ? "lock.fill" : "lock.open")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 12) {
                    Image(systemName: looking ? "antenna.radiowaves.left.and.right" : "wifi.exclamationmark").font(.title2).foregroundStyle(Look.accent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(looking ? "Looking for the board…" : "Board not found").font(.headline)
                        Text("At home: same Wi-Fi as this phone. Away: Personal Hotspot on, with Maximize Compatibility.")
                            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Button("Look again", systemImage: "arrow.clockwise") { Task { await refresh(find: true) } }.buttonStyle(.bordered).tint(Look.accent).disabled(looking)
            }
            if !note.isEmpty { Text(note).font(.caption).foregroundStyle(Look.accent).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func cell(_ k: String, _ v: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(k.uppercased()).font(.caption2.weight(.bold)).tracking(1).foregroundStyle(.secondary)
            HStack(alignment: .lastTextBaseline, spacing: 4) {
                Text(v).font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
                Text(unit).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.04)))
    }

    // MARK: networks (on/off)
    private func networksPanel(_ st: BoardStatus) -> some View {
        Panel(title: "Networks") {
            netRow(0, "house.fill", "Home Wi-Fi", st.home, current: !st.own && st.net == st.home.name)
            Divider().overlay(Look.line)
            netRow(1, "personalhotspot", "Hotspot", st.hotspot, current: !st.own && st.net == st.hotspot.name)
            Text("A network switched off is never joined. Switch home off to test the hotspot without the router; switch both off and the board makes its own Wi-Fi.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func netRow(_ i: Int, _ icon: String, _ label: String, _ n: BoardStatus.Net, current: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).frame(width: 22).foregroundStyle(n.on ? Look.accent : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.subheadline.weight(.semibold))
                Text(n.name.isEmpty ? "none saved" : n.name + (current ? " · connected" : "")).font(.caption).foregroundStyle(current ? Look.win : .secondary)
            }
            Spacer()
            Toggle("", isOn: Binding(get: { n.on }, set: { on in Task { await setNet(i, on, current: current) } }))
                .labelsHidden().tint(Look.accent).disabled(n.name.isEmpty || busy)
        }
    }

    private func setNet(_ i: Int, _ on: Bool, current: Bool) async {
        guard let h = host else { return }
        busy = true
        let (ok, _) = await BoardAPI.post(h, "/api/net", ["i": "\(i)", "on": on ? "1" : "0"])
        note = !ok ? "The board didn't take it." : (!on && current) ? "The board is leaving that network now; this page finds it again on the other one." : ""
        busy = false
        if !on && current { try? await Task.sleep(nanoseconds: 6_000_000_000); await refresh(find: true) } else { await refresh(find: false) }
    }

    // MARK: Wi-Fi names + passwords
    private func wifiPanel(_ st: BoardStatus) -> some View {
        Panel(title: "Wi-Fi") {
            wifiEditor("Home Wi-Fi", "New router or new password", expanded: $editHome, name: $homeName, pass: $homePass) { await saveWifi("home") }
            Divider().overlay(Look.line)
            wifiEditor("Hotspot", "This iPhone: Settings › General › About › Name", expanded: $editHot, name: $hotName, pass: $hotPass) { await saveWifi("hotspot") }
            Text("Passwords go to the board and are cleared here; the board never shows them again. The hotspot needs Maximize Compatibility on.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func wifiEditor(_ title: String, _ hint: String, expanded: Binding<Bool>, name: Binding<String>, pass: Binding<String>, save: @escaping () async -> Void) -> some View {
        DisclosureGroup(isExpanded: expanded) {
            VStack(alignment: .leading, spacing: 10) {
                TextField("Wi-Fi name", text: name).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                SecureField("Password", text: pass).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                Text(hint).font(.caption2).foregroundStyle(.secondary)
                Button("Save to board", systemImage: "square.and.arrow.down") { Task { await save() } }
                    .buttonStyle(.borderedProminent).tint(Look.accent).disabled(name.wrappedValue.isEmpty || busy)
            }.padding(.top, 8)
        } label: { Text("Change \(title.lowercased())").font(.subheadline.weight(.semibold)).foregroundStyle(.primary) }
        .tint(.secondary)
    }

    private func saveWifi(_ slot: String) async {
        guard let h = host else { return }
        let home = slot == "home"
        busy = true
        let (ok, say) = await BoardAPI.post(h, "/api/wifi", ["slot": slot, "s": home ? homeName : hotName, "p": home ? homePass : hotPass])
        if home { homePass = ""; editHome = false } else { hotPass = ""; editHot = false }   // the password never stays on screen
        note = ok ? "Saved \(home ? homeName : hotName) as the \(home ? "home Wi-Fi" : "hotspot")." : (say.isEmpty ? "The board didn't take it." : say)
        busy = false; await refresh(find: false)
    }

    // MARK: firmware
    private func updatePanel(_ st: BoardStatus) -> some View {
        let b = BoardAPI.bundled
        let newer = b.map { BoardAPI.newer($0.0, than: st.version) } ?? false
        return Panel(title: "Firmware", trailing: st.version) {
            if st.board != "Clash Finger" {
                Text("This board updates from its own page (iosayudante).").font(.footnote).foregroundStyle(.secondary)
            } else if let b {
                Text(newer ? "Update ready: \(b.0) (this board runs \(st.version))." : "Up to date (\(st.version)).")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(newer ? Look.accent : .primary)
                if st.update == nil {
                    Text("This board's firmware is too old to update from the app: update it once from the Mac (flash.sh wifi).")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else if updStep.isEmpty {
                    Button(newer ? "Update to \(b.0)" : "Reinstall \(b.0)", systemImage: "arrow.down.circle") { Task { await runUpdate(b.1) } }
                        .buttonStyle(newer ? AnyPrimitiveButtonStyle(.borderedProminent) : AnyPrimitiveButtonStyle(.bordered)).tint(Look.accent).disabled(busy)
                    Text("Only between matches. You'll press the board's BOOT button once to allow it; only updates signed by us are taken.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if !updNote.isEmpty {
                    HStack(spacing: 10) {
                        if !updStep.isEmpty { ProgressView() }
                        Text(updNote).font(.footnote.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                Text("No update file in this app.").font(.footnote).foregroundStyle(.secondary)
            }
            Button("Restart board", systemImage: "power") { confirmRestart = true }.buttonStyle(.bordered).tint(.secondary).disabled(busy || !updStep.isEmpty)
        }
    }

    private func runUpdate(_ file: Data) async {
        guard let h = host else { return }
        busy = true; updStep = "ask"; updNote = "Asking the board…"
        let (ok, _) = await BoardAPI.post(h, "/api/update/ask")
        guard ok else { updStep = ""; updNote = "The board didn't answer. Try again."; busy = false; return }
        updNote = "Press the BOOT button on the board once (its light blinks blue)."
        var armed = false
        for _ in 0..<120 {                       // up to 2 minutes for the press
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if let s = await BoardAPI.status(h), s.update?.armed == true { armed = true; break }
        }
        guard armed else { updStep = ""; updNote = "No button press in 2 minutes: nothing changed."; busy = false; return }
        updStep = "send"; updNote = "Sending the update… keep the board plugged in."
        let (done, say) = await BoardAPI.upload(h, file: file)
        if done {
            updStep = "wait"; updNote = "Installed. The board is restarting…"
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            await refresh(find: true)
            updNote = st.map { "Done: the board runs \($0.version)." } ?? "Installed; the board hasn't answered yet (give it a few seconds)."
        } else { updNote = say }
        updStep = ""; busy = false
    }

    // MARK: key
    private var keyPanel: some View {
        Panel(title: "Board key") {
            // Board key (protocol v4, Dec 20 2026): a board with a key takes only packets signed with it. Paste it once
            // (from the Mac's tools/finger-key.sh: Universal Clipboard, or scan its QR with the Camera and copy).
            // Kept in the Keychain on this iPhone only; never shown again, never logged.
            HStack {
                SecureField(keySet ? "Key set · paste to replace" : "Paste the board key", text: $keyField)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder).onSubmit { saveKey() }
                Button("Save") { saveKey() }.buttonStyle(.bordered).disabled(keyField.isEmpty)
                if keySet { Button("Forget", role: .destructive) { FingerKey.forget(); keySet = false; keyNote = "Board key forgotten."; settings.boardKeyStamp = Date().timeIntervalSince1970; settings.save() }.buttonStyle(.bordered) }
            }.tint(Look.accent)
            Text(keyNote.isEmpty ? (keySet ? "Set: every command to the board is signed." : "None: fine for a board without a key; a board with one ignores this phone.") : keyNote)
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func saveKey() {
        let ok = FingerKey.save(keyField)
        keyField = ""
        keySet = FingerKey.current != nil
        keyNote = ok ? "Board key saved." : "That isn't a board key (32 letters and digits from finger-key.sh)."
        if ok { settings.boardKeyStamp = Date().timeIntervalSince1970; settings.save() }
    }

    // MARK: tools
    private var toolsPanel: some View {
        Panel(title: "Connection") {
            Picker("Pointer axes", selection: Binding(get: { settings.boardAxes }, set: { settings.boardAxes = $0; settings.save() })) {
                Text("Not checked").tag(""); Text("Left-right").tag("upright"); Text("Up-down").tag("native")
            }
            TextField("Board address", text: $settings.board).textInputAutocapitalization(.never).autocorrectionDisabled()
                .onSubmit { settings.save(); Task { await refresh(find: true) } }.textFieldStyle(.roundedBorder)
            Button("Ping board", systemImage: "dot.radiowaves.left.and.right") { pingBoard() }.buttonStyle(.bordered).tint(Look.accent)
            if !pingText.isEmpty { Text(pingText).font(.caption.monospaced()) }
        }
    }

    private func pingBoard() {
        let name = settings.board
        pingText = "…"
        DispatchQueue.global().async {
            var times: [Double] = []; var reply = ""
            for _ in 0..<5 {
                let t0 = Date()
                if let r = Board.send("P", to: BoardLink.current ?? BoardLink.find(name: name), wait: 1.0) { reply = r; times.append(Date().timeIntervalSince(t0) * 1000) }
            }
            if reply.hasPrefix("ERR auth") { reply += "\nThe board has a key: paste it in Board key above." }
            let text = times.isEmpty ? "No answer. At home: same Wi-Fi. Away: Personal Hotspot on, Maximize Compatibility on."
                : String(format: "%d/5 answered, best %.0f ms, median %.0f ms\n%@", times.count, times.min()!, times.sorted()[times.count / 2], reply)
            DispatchQueue.main.async { pingText = text }
        }
    }

    // MARK: finding the board
    private func refresh(find: Bool) async {
        if find || host == nil {
            looking = true
            let name = settings.board
            host = await Task.detached { BoardLink.find(name: name) }.value
            looking = false
        }
        guard let h = host else { st = nil; return }
        if let s = await BoardAPI.status(h) { st = s } else if find { st = nil } else { host = nil; st = nil }
    }
}

/// Lets one Button switch between .bordered and .borderedProminent.
struct AnyPrimitiveButtonStyle: PrimitiveButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: PrimitiveButtonStyle>(_ s: S) { make = { AnyView(s.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

/// The big title at the top of each tab.
struct TabHeader: View {
    let title: String
    var subtitle: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 32, weight: .heavy, design: .rounded))
            if let subtitle { Text(subtitle).font(.footnote).foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
    }
}
