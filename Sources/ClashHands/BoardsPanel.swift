import AppKit
import CryptoKit
import IOKit
import IOKit.serial
import SwiftUI

// Boards (Isidro, Dec 20 2026: "add a firmware flasher to our clash hands app, something it could detect a board and
// flash it with our custom firmware"): finds an ESP32-S3 "iosayudante" gift board on a USB cable and writes our pet
// firmware to it with esptool. The image is built by esp32-finger (dist/iosayudante.bin, a merged image for 0x0, with
// dist/iosayudante.json {version, chip, sha256, builtAt}). One board at a time. The Mac never types or keeps anyone's
// Wi-Fi password: the board's own setup page asks for it on the phone.
// Self-check: `ClashHands --boards-selftest`. Picture: `ClashHands --boards-render <out.png> [done]`.

// MARK: - The esptool wrapper (no UI, testable)

/// One board seen on USB.
struct EspBoard: Identifiable, Equatable {
    enum Mode: Equatable { case flashable, mouseOnly, notForFlashing }
    var id: String               // the serial port, else the USB location
    var title: String            // "ESP32-S3 · USB-JTAG/serial"
    var detail: String           // "/dev/cu.usbmodem1101 · ready to flash"
    var port: String?
    var mode: Mode
    var vid: Int
    var pid: Int
}

/// The firmware waiting in esp32-finger/dist, checked against its sha256.
struct Firmware: Equatable {
    var bin: String
    var version: String
    var chip: String
    var builtAt: String
    var size: Int
    var sha256: String
}
enum FirmwareCheck: Equatable {
    case missing                 // "No firmware built yet"
    case bad(String)             // the json or the hash is wrong: plain words
    case ok(Firmware)
}

struct EspTool {
    enum Flavor: Equatable { case binary, python }   // binary = PlatformIO's esptool v5 (hyphen commands); python = esptool.py
    let exe: String
    let pre: [String]
    let flavor: Flavor
    var label: String { flavor == .binary ? "esptool (PlatformIO)" : "esptool.py" }

    static let espressifVID = 0x303A
    static let iosayudantePID = 0x81F4
    static let clashFingerPID = 0x81F3

    /// PlatformIO's esptool binary, then its esptool.py with PlatformIO's Python, then `python3 -m esptool`.
    static func find(home: String = NSHomeDirectory(), fm: FileManager = .default, tryPython: Bool = true) -> EspTool? {
        let bin = home + "/.platformio/packages/tool-esptool/esptool"
        if fm.isExecutableFile(atPath: bin) { return EspTool(exe: bin, pre: [], flavor: .binary) }
        let py = home + "/.platformio/packages/tool-esptoolpy/esptool.py", penv = home + "/.platformio/penv/bin/python"
        if fm.fileExists(atPath: py) {
            return EspTool(exe: fm.isExecutableFile(atPath: penv) ? penv : "/usr/bin/python3", pre: [py], flavor: .python)
        }
        guard tryPython else { return nil }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); p.arguments = ["-c", "import esptool"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        return p.terminationStatus == 0 ? EspTool(exe: "/usr/bin/python3", pre: ["-m", "esptool"], flavor: .python) : nil
    }

    /// `--chip esp32s3 --port <port> --baud 921600 write-flash [--erase-all] 0x0 <bin>`, hard reset after.
    /// Erase first = `--erase-all` on the same run: the whole chip is erased (saved pet and Wi-Fi gone), then written.
    func flashArgs(chip: String, port: String, bin: String, erase: Bool, baud: Int = 921600) -> [String] {
        let dash = { (s: String) in self.flavor == .binary ? s.replacingOccurrences(of: "_", with: "-") : s }
        return pre + ["--chip", chip, "--port", port, "--baud", String(baud),
                      "--before", dash("default_reset"), "--after", dash("hard_reset"),
                      dash("write_flash")] + (erase ? ["--erase-all"] : []) + ["0x0", bin]
    }

    /// Percent from esptool's progress: v4 "Writing at 0x00010000... (23 %)", v5 "Writing at 0x00010000 [==>  ] 23.4% …".
    static func progress(_ line: String) -> Double? {
        guard line.contains("Writing at") else { return nil }
        guard let r = line.range(of: #"(\d{1,3}(?:\.\d+)?)\s*%"#, options: .regularExpression) else { return nil }
        let n = Double(line[r].filter { $0.isNumber || $0 == "." }) ?? 0
        return min(100, max(0, n))
    }

    /// The step a log line starts, in plain words.
    static func phase(_ line: String) -> String? {
        let l = line.lowercased()
        if l.hasPrefix("connecting") { return "Connecting to the board…" }
        if l.contains("erasing flash") || l.contains("erasing the whole") || l.contains("chip erase") { return "Erasing the whole board (fresh pet)…" }
        if l.contains("writing at") { return "Writing the pet firmware…" }
        if l.contains("hash of data verified") { return "Written and checked." }
        if l.contains("hard resetting") || l.contains("hard-resetting") { return "Restarting the board…" }
        return nil
    }

    /// The chip esptool found: v4 "Chip is ESP32-S3 (QFN56) (revision v0.2)", v5 "Connected to ESP32-S3 on /dev/…".
    static func chipName(_ line: String) -> String? {
        for pat in [#"Chip is (ESP32[-\w]*)"#, #"Connected to (ESP32[-\w]*)"#, #"Chip type:\s+(ESP32[-\w]*)"#] {
            if let r = line.range(of: pat, options: .regularExpression) {
                return String(line[r]).components(separatedBy: CharacterSet(charactersIn: " :")).last { !$0.isEmpty }
            }
        }
        return nil
    }

    /// A failed run's log in plain words.
    static func explain(_ log: String) -> String {
        let l = log.lowercased()
        if l.contains("wrong --chip") || l.contains("is not an esp32-s3") || l.contains("not esp32-s3") || (l.contains("this chip is") && l.contains("not")) {
            return "This board isn't an ESP32-S3, so the iosayudante firmware can't go on it."
        }
        if l.contains("no such file or directory") || l.contains("device not configured") {
            return "The board went away during the flash. Check the cable (it must be a data cable), plug it back in and try again."
        }
        if l.contains("resource busy") || l.contains("errno 16") || l.contains("could not exclusively lock") {
            return "Another program is using the board's port (a serial monitor or Arduino?). Close it and try again."
        }
        if l.contains("failed to connect") || l.contains("no serial data received") || l.contains("wrong boot mode") {
            return "The board didn't answer. Put it in flash mode: hold BOOT, tap RESET (or PWR), let go of BOOT, then Flash again."
        }
        if l.contains("could not open") {
            return "The board went away during the flash. Check the cable (it must be a data cable), plug it back in and try again."
        }
        if l.contains("md5 of file does not match") || l.contains("hash of data does not match") || l.contains("checksum") {
            return "The board wrote the firmware wrong. Try again; if it keeps failing, tick Erase first or use another cable."
        }
        if l.contains("too big") || l.contains("exceeds") { return "The firmware is bigger than this board's flash." }
        return "The flash didn't finish. Open the log below for esptool's own words."
    }

    /// USB serial ports a board can be on (`/dev/cu.usbmodem*`, plus the common USB-to-serial chips).
    static func listPorts(dir: String = "/dev") -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return names.filter { n in ["cu.usbmodem", "cu.usbserial", "cu.wchusbserial", "cu.SLAB_USBtoUART"].contains { n.hasPrefix($0) } }
            .sorted().map { dir + "/" + $0 }
    }

    /// What a USB device is, from its vendor and product id (and the port, when it has one). nil = not a board of ours.
    static func classify(vid: Int, pid: Int, product: String, port: String?) -> EspBoard? {
        let at = port ?? ""
        func b(_ t: String, _ d: String, _ m: EspBoard.Mode) -> EspBoard {
            EspBoard(id: port ?? "\(vid):\(pid):\(product)", title: t, detail: d, port: port, mode: m, vid: vid, pid: pid)
        }
        if vid == espressifVID {
            switch pid {
            case iosayudantePID:
                return port == nil ? b("iosayudante · running", "Shows only as a mouse: put it in flash mode to update it", .mouseOnly)
                                   : b("iosayudante · running", "\(at) · ready to flash", .flashable)
            case clashFingerPID:
                return b("Clash Finger" + (product.isEmpty ? "" : " (\(product))"), "The iPad's finger (ESP32-S2): not an iosayudante board, leave it", .notForFlashing)
            case 0x1001:
                return port == nil ? nil : b("ESP32-S3 · USB-JTAG/serial", "\(at) · ready to flash", .flashable)
            case 0x0002:
                return b("ESP32-S2 · download mode", "Not an ESP32-S3: the iosayudante firmware won't fit this chip", .notForFlashing)
            default:
                return port == nil ? b("Espressif board · mouse only", "Put it in flash mode to update it", .mouseOnly)
                                   : b("Espressif board", "\(at) · ready to flash (esptool checks the chip)", .flashable)
            }
        }
        // a board with a USB-to-serial chip instead of native USB: esptool resets it into flash mode by itself
        let bridges = [0x1A86: "CH34x", 0x10C4: "CP210x", 0x0403: "FTDI"]
        if let chip = bridges[vid], let port { return b("USB-serial board (\(chip))", "\(port) · maybe an ESP32: esptool checks the chip", .flashable) }
        return nil
    }

    /// dist/iosayudante.bin against dist/iosayudante.json's sha256.
    static func checkFirmware(dir: String) -> FirmwareCheck {
        let bin = dir + "/iosayudante.bin", json = dir + "/iosayudante.json"
        let fm = FileManager.default
        guard fm.fileExists(atPath: bin) else { return .missing }
        guard let jd = fm.contents(atPath: json), let j = (try? JSONSerialization.jsonObject(with: jd)) as? [String: Any] else {
            return .bad("The firmware has no iosayudante.json beside it, so it can't be checked. Build it again.")
        }
        guard let want = (j["sha256"] as? String)?.lowercased(), want.count == 64 else { return .bad("iosayudante.json has no sha256. Build it again.") }
        guard let data = fm.contents(atPath: bin), !data.isEmpty else { return .bad("iosayudante.bin is empty. Build it again.") }
        let got = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard got == want else { return .bad("iosayudante.bin doesn't match its checksum (it may still be building). Wait, or build it again.") }
        let chip = ((j["chip"] as? String) ?? "esp32s3").lowercased().replacingOccurrences(of: "-", with: "")
        return .ok(Firmware(bin: bin, version: "\(j["version"] ?? "?")", chip: chip, builtAt: (j["builtAt"] as? String) ?? "",
                            size: data.count, sha256: got))
    }

    /// Another esptool already running on this Mac (a `pio upload`, another app)?
    static func otherFlashRunning() -> Bool {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep"); p.arguments = ["-f", "esptool"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit(); return p.terminationStatus == 0
    }
}

// MARK: - USB reading (IOKit)

enum UsbScan {
    private static func prop(_ s: io_object_t, _ key: String, parents: Bool) -> Any? {
        let opts = parents ? IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents) : IOOptionBits(0)
        return IORegistryEntrySearchCFProperty(s, kIOServicePlane, key as CFString, kCFAllocatorDefault, opts)
    }
    private static func each(_ match: CFDictionary, _ body: (io_object_t) -> Void) {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, match, &it) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(it) }
        while case let s = IOIteratorNext(it), s != 0 { body(s); IOObjectRelease(s) }
    }

    /// Every board: serial ports first (by their USB parent's ids), then Espressif devices with no port (mouse only).
    static func boards() -> [EspBoard] {
        let ports = Set(EspTool.listPorts())
        var out: [EspBoard] = [], portLocations = Set<Int>()
        each(IOServiceMatching(kIOSerialBSDServiceValue)) { s in
            guard let path = prop(s, kIOCalloutDeviceKey, parents: false) as? String, ports.contains(path) else { return }
            let vid = prop(s, "idVendor", parents: true) as? Int ?? 0, pid = prop(s, "idProduct", parents: true) as? Int ?? 0
            let name = prop(s, "USB Product Name", parents: true) as? String ?? ""
            if let loc = prop(s, "locationID", parents: true) as? Int { portLocations.insert(loc) }
            if let b = EspTool.classify(vid: vid, pid: pid, product: name, port: path) { out.append(b) }
        }
        each(IOServiceMatching("IOUSBHostDevice")) { s in
            guard prop(s, "idVendor", parents: false) as? Int == EspTool.espressifVID else { return }
            if let loc = prop(s, "locationID", parents: false) as? Int, portLocations.contains(loc) { return }
            let pid = prop(s, "idProduct", parents: false) as? Int ?? 0, name = prop(s, "USB Product Name", parents: false) as? String ?? ""
            if var b = EspTool.classify(vid: EspTool.espressifVID, pid: pid, product: name, port: nil) {
                if let loc = prop(s, "locationID", parents: false) as? Int { b.id = "usb-\(loc)" }
                out.append(b)
            }
        }
        return out
    }
}

// MARK: - The panel's model

@MainActor final class BoardsModel: ObservableObject {
    enum State: Equatable { case idle, running, done, failed }
    @Published var boards: [EspBoard] = []
    @Published var firmware: FirmwareCheck = .missing
    @Published var state: State = .idle
    @Published var step = ""
    @Published var percent: Double = 0
    @Published var result = ""
    @Published var log: [String] = []
    @Published var flashingPort = ""
    @Published var heads = ""           // "It's in flash mode now." when a mouse-only board comes back as flashable
    @Published var erase = false
    let distDir: String
    private var timer: Timer?
    private var proc: Process?
    private var hadMouseOnly = false

    init(distDir: String = home + "/esp32-finger/dist", demo: Bool = false) {
        self.distDir = distDir
        if demo { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in Task { @MainActor in self?.refresh() } }
    }
    func stop() { timer?.invalidate(); timer = nil }

    func refresh() {
        let dir = distDir
        DispatchQueue.global().async {
            let found = UsbScan.boards(), fw = EspTool.checkFirmware(dir: dir)
            Task { @MainActor in
                let mouse = found.contains { $0.mode == .mouseOnly }, ready = found.contains { $0.mode == .flashable }
                if self.hadMouseOnly && !mouse && ready { self.heads = "It's in flash mode now: press Flash." }
                if mouse { self.heads = "" }
                self.hadMouseOnly = mouse
                if self.boards != found { self.boards = found }
                if self.firmware != fw { self.firmware = fw }
            }
        }
    }

    var busy: Bool { state == .running }

    func flash(_ b: EspBoard) {
        guard !busy else { result = "A flash is already running: one board at a time."; return }
        guard b.mode == .flashable, let port = b.port else { return }
        let fwCheck = EspTool.checkFirmware(dir: distDir)          // check again right before writing
        firmware = fwCheck
        guard case .ok(let fw) = fwCheck else { state = .failed; result = "No good firmware to write: see the Firmware line."; return }
        guard let tool = EspTool.find() else {
            state = .failed; result = "esptool isn't on this Mac. Install PlatformIO (it brings esptool), then try again."; return
        }
        guard !EspTool.otherFlashRunning() else { state = .failed; result = "Another flash is running on this Mac. Wait for it to finish."; return }
        // flash a copy, so a rebuild in dist/ can't change the file under esptool
        let copy = NSTemporaryDirectory() + "iosayudante-\(fw.sha256.prefix(12)).bin"
        try? FileManager.default.removeItem(atPath: copy)
        guard (try? FileManager.default.copyItem(atPath: fw.bin, toPath: copy)) != nil else {
            state = .failed; result = "Couldn't copy the firmware to flash it."; return
        }
        let args = tool.flashArgs(chip: fw.chip, port: port, bin: copy, erase: erase)
        state = .running; percent = 0; result = ""; heads = ""; log = ["$ \(tool.label) " + args.joined(separator: " ")]
        step = erase ? "Erasing the whole board (fresh pet)…" : "Connecting to the board…"; flashingPort = port

        let p = Process(); p.executableURL = URL(fileURLWithPath: tool.exe); p.arguments = args
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        let carry = CRLines()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil }
            let lines = carry.feed(d)
            guard !lines.isEmpty else { return }
            Task { @MainActor in self?.take(lines) }
        }
        p.terminationHandler = { [weak self] q in
            let code = q.terminationStatus
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 300_000_000)      // let the last lines arrive
                self?.finish(code)
                try? FileManager.default.removeItem(atPath: copy)
            }
        }
        do { try p.run(); proc = p } catch { state = .failed; result = "Couldn't start esptool: \(error.localizedDescription)" }
    }

    private func take(_ lines: [String]) {
        for l in lines {
            if let v = EspTool.progress(l) { percent = v; step = "Writing the pet firmware… \(Int(v)) %"; continue }   // progress lines stay out of the log
            if let s = EspTool.phase(l) { step = s }
            log.append(l); if log.count > 600 { log.removeFirst(log.count - 600) }
        }
    }

    private func finish(_ code: Int32) {
        proc = nil; flashingPort = ""
        if code == 0 {
            percent = 100; state = .done; step = "Done"
            result = "The pet firmware is on the board and it restarted. Unplug it: it's ready to give."
        } else {
            state = .failed; step = "Stopped"
            result = EspTool.explain(log.joined(separator: "\n"))
        }
    }
}

/// esptool's output in whole lines; a carriage return (a progress bar redrawn in place) ends a line too.
final class CRLines: @unchecked Sendable {
    private var buf = Data(); private let lock = NSLock()
    func feed(_ d: Data) -> [String] {
        lock.lock(); defer { lock.unlock() }
        if d.isEmpty { defer { buf.removeAll() }; return buf.isEmpty ? [] : [String(decoding: buf, as: UTF8.self)] }
        buf.append(d)
        guard let last = buf.lastIndex(where: { $0 == 0x0A || $0 == 0x0D }) else { return [] }
        let whole = buf[buf.startIndex..<last]; buf = Data(buf[buf.index(after: last)...])
        return String(decoding: whole, as: UTF8.self).split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

// MARK: - The panel

struct BoardsPanel: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var m: BoardsModel
    @State private var showLog = false
    let accent: Color
    init(accent: Color, model: BoardsModel? = nil, showLog: Bool = false) {
        self.accent = accent
        _m = StateObject(wrappedValue: model ?? BoardsModel())
        _showLog = State(initialValue: showLog)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Boards").font(.system(size: 22, weight: .bold, design: .rounded))
                Text("iosayudante flasher").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { m.stop(); dismiss() }.keyboardShortcut(.cancelAction).disabled(m.busy)
            }
            firmwareRow
            boardsBox
            HStack(spacing: 8) {
                Toggle("Erase first (fresh pet)", isOn: $m.erase).toggleStyle(.checkbox).disabled(m.busy)
                Text("Wipes the saved pet and Wi-Fi on the board").font(.caption).foregroundStyle(.secondary)
            }
            if m.state != .idle || !m.result.isEmpty { progressBox }
            if m.state == .done { giftBox }
            DisclosureGroup(isExpanded: $showLog) {
                ScrollViewReader { sv in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 1) {
                            ForEach(Array(m.log.enumerated()), id: \.offset) { i, l in
                                Text(l).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled).id(i)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    }.frame(height: 130).background(.black.opacity(0.35)).clipShape(RoundedRectangle(cornerRadius: 8))
                    .onChange(of: m.log.count) { _, n in sv.scrollTo(n - 1, anchor: .bottom) }
                }
            } label: { Text("Log").font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
        }
        .padding(20).frame(width: 600).frame(minHeight: 470)
        .onDisappear { m.stop() }
    }

    private var firmwareRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "shippingbox.fill").foregroundStyle(accent)
            switch m.firmware {
            case .missing:
                Text("No firmware built yet").font(.callout.weight(.semibold))
                Text("waiting for esp32-finger/dist/iosayudante.bin").font(.caption).foregroundStyle(.secondary)
            case .bad(let why):
                Text(why).font(.callout).foregroundStyle(.orange)
            case .ok(let f):
                Text("iosayudante \(f.version)").font(.callout.weight(.semibold))
                Text("\(f.chip.uppercased().replacingOccurrences(of: "ESP32S", with: "ESP32-S").replacingOccurrences(of: "ESP32C", with: "ESP32-C")) · \(ByteCountFormatter.string(fromByteCount: Int64(f.size), countStyle: .file))" + (f.builtAt.isEmpty ? "" : " · built \(f.builtAt)"))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Label("checksum ok", systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(.green).help("sha256 \(f.sha256)")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.05)))
    }

    private var fwReady: Bool { if case .ok = m.firmware { return true }; return false }

    private var boardsBox: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 0) {
                if m.boards.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "cable.connector").foregroundStyle(.secondary)
                        Text("No board plugged in. Plug one into this Mac with a USB-C data cable.").font(.callout).foregroundStyle(.secondary)
                    }.padding(.vertical, 8)
                }
                ForEach(Array(m.boards.enumerated()), id: \.element.id) { i, b in
                    if i > 0 { Divider().opacity(0.5) }
                    boardRow(b)
                }
                if !m.heads.isEmpty { Text(m.heads).font(.caption.weight(.semibold)).foregroundStyle(accent).padding(.top, 6) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack { Text("Plugged in").font(.headline); Text("checks USB every 2 s").font(.caption).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private func boardRow(_ b: EspBoard) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Circle().fill(b.mode == .flashable ? Color.green : b.mode == .mouseOnly ? accent : Color.secondary.opacity(0.5)).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(b.title).font(.callout.weight(.semibold))
                    Text(b.detail).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if b.mode == .flashable {
                    Button { m.flash(b) } label: {
                        Label(m.flashingPort == b.port ? "Flashing…" : "Flash", systemImage: "bolt.fill").frame(width: 92)
                    }
                    .buttonStyle(.borderedProminent).tint(accent).controlSize(.regular)
                    .disabled(m.busy || !fwReady)
                    .help(fwReady ? "Write iosayudante to this board" : "Build the firmware first")
                }
            }
            if b.mode == .mouseOnly {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "hand.point.up.left.fill").foregroundStyle(accent).font(.caption)
                    Text("It runs our firmware, which has no serial port. To flash it: hold **BOOT**, tap **RESET** (or **PWR**), let go of **BOOT**. It shows up here as ready to flash.")
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                }
                .padding(8).background(RoundedRectangle(cornerRadius: 6).fill(accent.opacity(0.10)))
            }
        }.padding(.vertical, 7)
    }

    private var progressBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(m.step).font(.callout.weight(.semibold).monospacedDigit())
                Spacer()
                Text("\(Int(m.percent)) %").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            ProgressView(value: m.percent, total: 100).tint(m.state == .failed ? .red : m.state == .done ? .green : accent)
            if !m.result.isEmpty {
                Label(m.result, systemImage: m.state == .done ? "checkmark.circle.fill" : m.state == .failed ? "exclamationmark.triangle.fill" : "info.circle")
                    .font(.callout).foregroundStyle(m.state == .done ? .green : m.state == .failed ? .red : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12).background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.05)))
    }

    private var giftBox: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(BoardsPanel.giftSteps(log: m.log).enumerated()), id: \.offset) { i, s in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(i + 1)").font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(accent).frame(width: 14)
                        Text(s).font(.callout).textSelection(.enabled)
                    }
                }
                Text("The Mac never types or keeps anyone's Wi-Fi password: they pick their Wi-Fi on their own phone.")
                    .font(.caption).foregroundStyle(.secondary).padding(.top, 2)
            }.frame(maxWidth: .infinity, alignment: .leading)
        } label: { Text("Gift setup").font(.headline) }
    }

    /// The board's setup network: "iosayudante-" + the last 4 hex digits of its Wi-Fi MAC, which esptool prints ("MAC: aa:bb:..").
    static func setupNetwork(log: [String]) -> String {
        for l in log.reversed() {
            guard let r = l.range(of: "MAC:") else { continue }
            let hex = l[r.upperBound...].filter { $0.isHexDigit }
            if hex.count >= 12 { return "iosayudante-" + String(hex.prefix(12).suffix(4)).uppercased() }
        }
        return "iosayudante-XXXX"
    }
    static func giftSteps(log: [String]) -> [String] {
        ["Plug into the phone.",
         "Join Wi-Fi '\(setupNetwork(log: log))', open http://192.168.4.1/wifi",
         "Pick your home Wi-Fi."]
    }
}

// MARK: - Command line: self-check and a picture of the panel

enum BoardsCLI {
    /// Called first thing in ClashHandsApp.init(): handles the Boards flags, else returns and the app starts as usual.
    static func runIfAsked() {
        let a = CommandLine.arguments
        if a.contains("--boards-selftest") { exit(selfTest() ? 0 : 1) }
        if let i = a.firstIndex(of: "--boards-render"), i + 1 < a.count {
            MainActor.assumeIsolated { render(to: a[i + 1], done: a.dropFirst(i + 2).contains("done")) }
            exit(0)
        }
    }

    static func selfTest() -> Bool {
        var fails = 0, n = 0
        func check(_ ok: Bool, _ what: String) { n += 1; if !ok { fails += 1 }; print((ok ? "PASS " : "FAIL ") + what) }

        // progress parser
        check(EspTool.progress("Writing at 0x00010000... (23 %)") == 23, "progress: esptool v4 line → 23")
        check(EspTool.progress("Writing at 0x0001a000 [=========>          ]  41.2% 131072/318096 bytes...") == 41.2, "progress: esptool v5 bar → 41.2")
        check(EspTool.progress("Writing at 0x000f0000... (100 %)") == 100, "progress: 100 %")
        check(EspTool.progress("Wrote 1310720 bytes (812345 compressed) at 0x00000000 in 9.1 seconds") == nil, "progress: summary line is not progress")
        check(EspTool.progress("Compressed 100% of nothing") == nil, "progress: only Writing lines count")
        check(EspTool.phase("Connecting....") != nil && EspTool.phase("Hash of data verified.") == "Written and checked.", "phase: connecting / verified")
        check(EspTool.phase("Erasing flash (this may take a while)...")?.contains("Erasing") == true, "phase: erase")
        check(EspTool.chipName("Chip is ESP32-S3 (QFN56) (revision v0.2)") == "ESP32-S3", "chip: v4 line")
        check(EspTool.chipName("Connected to ESP32-S3 on /dev/cu.usbmodem1101:") == "ESP32-S3", "chip: v5 line")

        // carriage-return splitter
        let cr = CRLines()
        let got = cr.feed(Data("Writing at 0x0 (10 %)\rWriting at 0x1 (20 %)\rpart".utf8)) + cr.feed(Data("ial\n".utf8))
        check(got == ["Writing at 0x0 (10 %)", "Writing at 0x1 (20 %)", "partial"], "lines: \\r and \\n both end a line, pieces join")

        // command builder
        let v5 = EspTool(exe: "/x/esptool", pre: [], flavor: .binary)
        check(v5.flashArgs(chip: "esp32s3", port: "/dev/cu.usbmodem1101", bin: "/f.bin", erase: false)
              == ["--chip", "esp32s3", "--port", "/dev/cu.usbmodem1101", "--baud", "921600", "--before", "default-reset", "--after", "hard-reset", "write-flash", "0x0", "/f.bin"],
              "command: v5 binary, hyphen commands, 921600, hard reset, 0x0")
        check(v5.flashArgs(chip: "esp32s3", port: "/p", bin: "/f.bin", erase: true).contains("--erase-all"), "command: Erase first adds --erase-all")
        let py = EspTool(exe: "/py", pre: ["/x/esptool.py"], flavor: .python)
        let pa = py.flashArgs(chip: "esp32s3", port: "/p", bin: "/f.bin", erase: false)
        check(pa.first == "/x/esptool.py" && pa.contains("write_flash") && pa.contains("hard_reset") && !pa.contains("--erase-all"), "command: esptool.py, underscore commands")

        // board classifier
        check(EspTool.classify(vid: 0x303A, pid: 0x1001, product: "USB JTAG/serial debug unit", port: "/dev/cu.usbmodem1101")?.mode == .flashable, "board: ESP32-S3 USB-JTAG/serial is flashable")
        check(EspTool.classify(vid: 0x303A, pid: 0x81F4, product: "iosayudante", port: nil)?.mode == .mouseOnly, "board: iosayudante with no port is mouse only")
        check(EspTool.classify(vid: 0x303A, pid: 0x81F3, product: "Clash Finger 2", port: nil)?.mode == .notForFlashing, "board: Clash Finger is left alone")
        check(EspTool.classify(vid: 0x303A, pid: 0x0002, product: "ESP32-S2", port: "/dev/cu.usbmodem01")?.mode == .notForFlashing, "board: ESP32-S2 not offered")
        check(EspTool.classify(vid: 0x05AC, pid: 0x12A8, product: "iPhone", port: nil) == nil, "board: an iPhone is not a board")
        check(EspTool.classify(vid: 0x1A86, pid: 0x55D3, product: "USB Single Serial", port: "/dev/cu.wchusbserial1")?.mode == .flashable, "board: CH34x serial board is flashable")

        // error words
        check(EspTool.explain("A fatal error occurred: Failed to connect to ESP32-S3: No serial data received.").contains("BOOT"), "explain: no answer → flash-mode steps")
        check(EspTool.explain("could not open port /dev/cu.usbmodem1: [Errno 16] Resource busy").contains("Another program"), "explain: port busy")
        check(EspTool.explain("ERROR: A fatal error occurred: Could not open /dev/cu.usbmodem1, the port is busy or doesn't exist.\n([Errno 2] could not open port /dev/cu.usbmodem1: [Errno 2] No such file or directory)").contains("went away"), "explain: port gone (esptool v5 words)")
        check(EspTool.explain("A fatal error occurred: This chip is ESP32-S2, not ESP32-S3. Wrong --chip argument?").contains("isn't an ESP32-S3"), "explain: wrong chip")

        // port listing and firmware check, in a temp folder
        let tmp = NSTemporaryDirectory() + "boards-selftest-\(getpid())"
        let fm = FileManager.default
        try? fm.removeItem(atPath: tmp); try? fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        for f in ["cu.usbmodem1101", "cu.Bluetooth-Incoming-Port", "tty.usbmodem1101", "cu.wchusbserial410"] { fm.createFile(atPath: tmp + "/" + f, contents: nil) }
        check(EspTool.listPorts(dir: tmp) == [tmp + "/cu.usbmodem1101", tmp + "/cu.wchusbserial410"], "ports: only cu.usbmodem* / USB-serial callout ports")
        check(EspTool.checkFirmware(dir: tmp) == .missing, "firmware: no bin → No firmware built yet")
        let bin = Data((0..<4096).map { UInt8($0 % 251) })
        fm.createFile(atPath: tmp + "/iosayudante.bin", contents: bin)
        let sha = SHA256.hash(data: bin).map { String(format: "%02x", $0) }.joined()
        fm.createFile(atPath: tmp + "/iosayudante.json", contents: Data(#"{"version":"1.0.0","chip":"esp32s3","sha256":"\#(sha)","builtAt":"2026-12-20T16:00:00Z"}"#.utf8))
        if case .ok(let f) = EspTool.checkFirmware(dir: tmp) { check(f.size == 4096 && f.chip == "esp32s3" && f.version == "1.0.0", "firmware: good sha256 → ok") }
        else { check(false, "firmware: good sha256 → ok") }
        fm.createFile(atPath: tmp + "/iosayudante.json", contents: Data(#"{"version":"1.0.0","sha256":"\#(String(repeating: "0", count: 64))"}"#.utf8))
        if case .bad = EspTool.checkFirmware(dir: tmp) { check(true, "firmware: wrong sha256 → refused") } else { check(false, "firmware: wrong sha256 → refused") }
        try? fm.removeItem(atPath: tmp)

        // this Mac (information only, never a failure)
        let t = EspTool.find(tryPython: false)
        print("INFO esptool: " + (t.map { "\($0.label) at \($0.exe)" } ?? "not found (install PlatformIO)"))
        print("INFO ports now: " + (EspTool.listPorts().isEmpty ? "none" : EspTool.listPorts().joined(separator: ", ")))
        let real = EspTool.checkFirmware(dir: home + "/esp32-finger/dist")
        print("INFO firmware: " + { switch real { case .missing: return "No firmware built yet"; case .bad(let w): return w; case .ok(let f): return "iosayudante \(f.version), \(f.size) bytes, checksum ok" } }())
        print("\(n - fails)/\(n) passed")
        return fails == 0
    }

    /// The panel drawn off screen with sample boards, for a look without plugging anything in.
    @MainActor static func render(to path: String, done: Bool) {
        let app = NSApplication.shared; app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .darkAqua)
        let m = BoardsModel(distDir: "/nonexistent", demo: true)
        m.firmware = .ok(Firmware(bin: "", version: "1.0.0", chip: "esp32s3", builtAt: "2026-12-20 16:40", size: 1_874_432, sha256: String(repeating: "a", count: 64)))
        m.boards = [
            EspBoard(id: "/dev/cu.usbmodem1101", title: "ESP32-S3 · USB-JTAG/serial", detail: "/dev/cu.usbmodem1101 · ready to flash", port: "/dev/cu.usbmodem1101", mode: .flashable, vid: 0x303A, pid: 0x1001),
            EspBoard(id: "usb-1", title: "iosayudante · running", detail: "Shows only as a mouse: put it in flash mode to update it", port: nil, mode: .mouseOnly, vid: 0x303A, pid: 0x81F4),
        ]
        if done {
            m.state = .done; m.percent = 100; m.step = "Done"
            m.result = "The pet firmware is on the board and it restarted. Unplug it: it's ready to give."
            m.boards.removeLast()
        } else {
            m.state = .running; m.percent = 62; m.step = "Writing the pet firmware… 62 %"; m.flashingPort = "/dev/cu.usbmodem1101"
        }
        m.log = ["$ esptool (PlatformIO) --chip esp32s3 --port /dev/cu.usbmodem1101 --baud 921600 --before default-reset --after hard-reset write-flash 0x0 iosayudante.bin",
                 "esptool v5.4.0", "Connected to ESP32-S3 on /dev/cu.usbmodem1101:", "Chip type:          ESP32-S3 (QFN56) (revision v0.2)",
                 "Features:           Wi-Fi, BT 5 (LE), Dual Core + LP Core, 240MHz, Embedded PSRAM 8MB", "Uploading stub flasher...", "Changing baud rate to 921600..."]
        let accent = Color(red: 0.98, green: 0.74, blue: 0.20)
        let view = BoardsPanel(accent: accent, model: m, showLog: true).preferredColorScheme(.dark)
            .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua); win.contentView = host
        host.frame = NSRect(origin: .zero, size: size); host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { print("render: no bitmap"); return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        print("render: wrote \(path) (\(Int(size.width))×\(Int(size.height)))")
    }
}
