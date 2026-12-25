import SwiftUI
import Foundation

// Clash Finger board control in Clash Hands (Dec 21 2026, Isidro: "lets make sure clash hands is also being updated with
// all settings, and firmware flasher etc."). Same controls as Clash Pilot's Board tab (iphone-bot/App/BoardControl.swift),
// through the board's JSON API (esp32-finger/src/usb_main.cpp: /api/status, /api/net, /api/wifi, /api/restart), plus the
// Mac's Wi-Fi flash (esp32-finger/flash.sh wifi: builds from source, the script reads the board passwords itself).
// HTTP goes through /usr/bin/curl with the form on stdin (no password in a process list, no ATS exception needed).
// The flash runs only when the board answers and has not tapped for 60 s (no match running), like `./flash.sh wifi`.

struct FingerStatus: Decodable, Equatable {
    struct Net: Decodable, Equatable { var name: String; var on: Bool }
    var board: String; var version: String; var net: String; var own: Bool; var ip: String; var rssi: Int
    var home: Net; var hotspot: Net; var keyed: Bool; var lastTap: Int; var up: Int
}

enum FingerHTTP {
    /// curl: GET when form is nil, else POST x-www-form-urlencoded from stdin. Returns (http code, body).
    static func call(_ url: String, form: [String: String]? = nil, timeout: Int = 4) -> (Int, Data) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        var args = ["-s", "-m", "\(timeout)", "-o", "-", "-w", "\n%{http_code}"]
        let input = Pipe(), out = Pipe()
        if let form {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            let body = form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&")
            args += ["-X", "POST", "-H", "Content-Type: application/x-www-form-urlencoded", "--data-binary", "@-"]
            p.standardInput = input
            DispatchQueue.global().async { input.fileHandleForWriting.write(body.data(using: .utf8)!); try? input.fileHandleForWriting.close() }
        }
        p.arguments = args + [url]; p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (0, Data()) }
        let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        guard let nl = d.lastIndex(of: 10) else { return (0, d) }
        return (Int(String(decoding: d[(nl + 1)...], as: UTF8.self)) ?? 0, d[..<nl])
    }
}

final class FingerModel: ObservableObject {
    @Published var host = UserDefaults.standard.string(forKey: "fingerHost") ?? "clash-finger.local"
    @Published var st: FingerStatus? = nil
    @Published var looking = false
    @Published var note = ""
    @Published var busy = false
    @Published var flashing = false
    @Published var flashLog: [String] = []
    private var timer: Timer?
    private var flashProc: Process?

    /// FW_VERSION in the firmware source: what a Mac flash would install.
    var sourceVersion: String {
        let src = (try? String(contentsOfFile: home + "/esp32-finger/src/usb_main.cpp", encoding: .utf8)) ?? ""
        guard let r = src.range(of: #"#define FW_VERSION "([0-9.]+)""#, options: .regularExpression) else { return "?" }
        return String(src[r]).components(separatedBy: "\"")[1]
    }

    func start() { refresh(); timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.refresh() } }
    func stop() { timer?.invalidate(); timer = nil }

    func refresh() {
        guard !looking else { return }
        looking = st == nil
        let h = host
        DispatchQueue.global().async {
            let (code, d) = FingerHTTP.call("http://\(h)/api/status")
            let s = code == 200 ? try? JSONDecoder().decode(FingerStatus.self, from: d) : nil
            DispatchQueue.main.async { self.st = s; self.looking = false }
        }
    }

    func setHost(_ h: String) { host = h; UserDefaults.standard.set(h, forKey: "fingerHost"); st = nil; refresh() }

    func post(_ path: String, _ form: [String: String], done: String, then: (() -> Void)? = nil) {
        busy = true
        let h = host
        DispatchQueue.global().async {
            let (code, d) = FingerHTTP.call("http://\(h)\(path)", form: form)
            let say = ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["say"] as? String ?? ""
            DispatchQueue.main.async {
                self.busy = false
                self.note = code == 200 ? done : (say.isEmpty ? (code == 404 ? "This board's firmware is too old for that: update it below." : "The board didn't answer.") : say)
                then?(); self.refresh()
            }
        }
    }

    func setNet(_ i: Int, _ on: Bool) {
        let leaving = !on && st.map { !$0.own && $0.net == (i == 0 ? $0.home.name : $0.hotspot.name) } == true
        post("/api/net", ["i": "\(i)", "on": on ? "1" : "0"], done: leaving ? "The board is leaving that network now." : "Saved.")
    }

    /// Flash from source over Wi-Fi: only when the board answers and hasn't tapped for 60 s (no match running).
    func flash() {
        guard !flashing else { return }
        guard let s = st else { note = "The board isn't answering: it must be on the Mac's Wi-Fi to flash."; return }
        guard s.lastTap < 0 || s.lastTap >= 60 else { note = "The board tapped \(s.lastTap) s ago: a match may be running. Flash between matches."; return }
        guard !s.own else { note = "The board is on its own Wi-Fi: put it back on the home Wi-Fi first."; return }
        flashing = true; flashLog = []; note = "Building and sending the firmware (about 1-2 minutes)…"
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [home + "/esp32-finger/flash.sh", "wifi"]
        p.currentDirectoryURL = URL(fileURLWithPath: home + "/esp32-finger")
        let out = Pipe(); p.standardOutput = out; p.standardError = out
        out.fileHandleForReading.readabilityHandler = { [weak self] fh in
            let lines = String(decoding: fh.availableData, as: UTF8.self).split(whereSeparator: \.isNewline)
                .map(String.init).filter { !$0.contains("Chunk response") && !$0.hasPrefix("Uploading:") }
            if !lines.isEmpty { DispatchQueue.main.async { self?.flashLog = Array(((self?.flashLog ?? []) + lines).suffix(200)) } }
        }
        p.terminationHandler = { [weak self] proc in
            out.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                guard let self else { return }
                self.flashing = false; self.flashProc = nil
                self.note = proc.terminationStatus == 0 ? "Flashed. The board restarts and is back in about 10 s." : "The flash didn't finish: open the log."
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self.refresh() }
            }
        }
        do { try p.run(); flashProc = p } catch { flashing = false; note = "Couldn't start flash.sh." }
    }
}

struct FingerPanel: View {
    @StateObject private var m = FingerModel()
    let accent: Color
    @State private var homeName = ""; @State private var homePass = ""
    @State private var hotName = ""; @State private var hotPass = ""
    @State private var hostField = ""
    @State private var confirmRestart = false
    @State private var showLog = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                status
                if let s = m.st { networks(s); wifi; firmware(s) } else { connection }
                if !m.note.isEmpty { Text(m.note).font(.callout).foregroundStyle(accent).fixedSize(horizontal: false, vertical: true) }
            }.padding(.vertical, 4)
        }
        .onAppear { hostField = m.host; m.start() }
        .onDisappear { m.stop() }
        .alert("Restart the board?", isPresented: $confirmRestart) {
            Button("Restart") { m.post("/api/restart", [:], done: "Restarting: back in about 10 s.") }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Not in the middle of a match: the board lets go of the screen while it starts up.") }
    }

    private var status: some View {
        GroupBox {
            if let s = m.st {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Circle().fill(s.own ? accent : .green).frame(width: 10, height: 10)
                        Text(s.own ? "On its own Wi-Fi (Clash Finger)" : "Ready on \(s.net)").font(.headline)
                        Spacer()
                        Text("firmware \(s.version)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Text("\(s.ip) · signal \(s.rssi) dBm · last tap \(s.lastTap < 0 ? "not yet" : "\(s.lastTap) s ago") · up \(s.up / 3600)h \(s.up / 60 % 60)m · \(s.keyed ? "commands signed" : "commands open (no key)")")
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(m.looking ? "Looking for the board at \(m.host)…" : "No answer from \(m.host). It must be on the Mac's Wi-Fi with firmware 3.4 or newer (older firmware: flash it below by address).")
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        } label: { Text("Clash Finger").font(.headline) }
    }

    private var connection: some View {
        GroupBox {
            HStack {
                TextField("Board address", text: $hostField).textFieldStyle(.roundedBorder).frame(width: 260)
                Button("Use") { m.setHost(hostField) }
                Button("Look again", systemImage: "arrow.clockwise") { m.refresh() }
                Spacer()
                Button("Flash from the Mac", systemImage: "bolt.horizontal") { m.flash() }.disabled(m.flashing)
                    .help("Old firmware without the API: flash.sh wifi (the board must be on this Wi-Fi)")
            }
        } label: { Text("Connection").font(.headline) }
    }

    private func networks(_ s: FingerStatus) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                netRow(0, "Home Wi-Fi", s.home, current: !s.own && s.net == s.home.name)
                netRow(1, "Hotspot", s.hotspot, current: !s.own && s.net == s.hotspot.name)
                Text("A network switched off is never joined. Switch home off to test the hotspot; switch both off and the board makes its own Wi-Fi.")
                    .font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        } label: { Text("Networks").font(.headline) }
    }

    private func netRow(_ i: Int, _ label: String, _ n: FingerStatus.Net, current: Bool) -> some View {
        HStack {
            Text(label).frame(width: 90, alignment: .leading)
            Text(n.name.isEmpty ? "none saved" : n.name + (current ? " · connected" : "")).foregroundStyle(current ? .green : .secondary)
            Spacer()
            Toggle("", isOn: Binding(get: { n.on }, set: { m.setNet(i, $0) })).toggleStyle(.switch).labelsHidden().disabled(n.name.isEmpty || m.busy)
        }
    }

    private var wifi: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                wifiRow("Home Wi-Fi", $homeName, $homePass) { m.post("/api/wifi", ["slot": "home", "s": homeName, "p": homePass], done: "Saved \(homeName) as the home Wi-Fi."); homePass = "" }
                wifiRow("Hotspot", $hotName, $hotPass) { m.post("/api/wifi", ["slot": "hotspot", "s": hotName, "p": hotPass], done: "Saved \(hotName) as the hotspot."); hotPass = "" }
                Text("Passwords go to the board and are cleared here; the board never sends one back. Hotspot: the iPhone's name, Maximize Compatibility on.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } label: { Text("Wi-Fi").font(.headline) }
    }

    private func wifiRow(_ label: String, _ name: Binding<String>, _ pass: Binding<String>, save: @escaping () -> Void) -> some View {
        HStack {
            Text(label).frame(width: 90, alignment: .leading)
            TextField("Wi-Fi name", text: name).textFieldStyle(.roundedBorder).frame(width: 200)
            SecureField("Password", text: pass).textFieldStyle(.roundedBorder).frame(width: 180)
            Button("Save to board", action: save).disabled(name.wrappedValue.isEmpty || m.busy)
        }
    }

    private func firmware(_ s: FingerStatus) -> some View {
        let src = m.sourceVersion
        return GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Board runs \(s.version) · this Mac would install \(src)").font(.callout.monospacedDigit())
                    Spacer()
                    Button(m.flashing ? "Flashing…" : "Update over Wi-Fi", systemImage: "arrow.down.circle") { m.flash() }
                        .buttonStyle(.borderedProminent).tint(accent).disabled(m.flashing || m.busy)
                    Button("Restart", systemImage: "power") { confirmRestart = true }.disabled(m.flashing || m.busy)
                }
                Text("Builds the firmware from esp32-finger and sends it with flash.sh wifi. Only between matches: it refuses while the board has tapped in the last 60 s. The phone app's update uses the signed copy it carries (esp32-finger/flash.sh app).")
                    .font(.caption).foregroundStyle(.secondary)
                if !m.flashLog.isEmpty {
                    DisclosureGroup("Flash log", isExpanded: $showLog) {
                        ScrollView { Text(m.flashLog.joined(separator: "\n")).font(.system(size: 10, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading) }
                            .frame(height: 140)
                    }
                }
            }
        } label: { Text("Firmware").font(.headline) }
    }
}

/// The Boards sheet: the Clash Finger (Wi-Fi control + flash) and the iosayudante USB flasher, side by side as tabs.
struct BoardsHub: View {
    @Environment(\.dismiss) private var dismiss
    let accent: Color
    @State private var tab = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Boards").font(.system(size: 22, weight: .bold, design: .rounded))
                Picker("", selection: $tab) { Text("Clash Finger").tag(0); Text("iosayudante (USB)").tag(1) }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 300)
                Spacer()
                if tab == 0 { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
            if tab == 0 { FingerPanel(accent: accent) } else { BoardsPanel(accent: accent) }
        }
        .padding(tab == 0 ? 20 : 0).frame(minWidth: 760, minHeight: 560)
    }
}
