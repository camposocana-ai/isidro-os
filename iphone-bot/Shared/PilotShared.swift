import Foundation
import os

/// What the app and the broadcast extension share: settings (app → extension, UDP 127.0.0.1:4298) and live numbers
/// (extension → app, UDP 127.0.0.1:4297; and to the Mac's tools/pilot-listen.py on UDP 4299 when set). Loopback instead
/// of an app group: Dec 19 2026 the App Store Connect keys could not make provisioning profiles ("Your account has
/// roles \"\"") and the wildcard profile has no app groups. Each process keeps its own copy of the settings.
enum Pilot {
    /// Isidro's iPhone Duo (iPhone19,4): foldable, the board aims only on its big screen
    static let isDuo: Bool = { var u = utsname(); uname(&u)
        return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) } == "iPhone19,4" }()
    static let group = "group.com.chenchosapps.clashpilot"
    static var dir: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    static var settingsURL: URL { dir.appendingPathComponent("settings.json") }
    static var statsURL: URL { dir.appendingPathComponent("stats.json") }
    static var framesDir: URL { dir.appendingPathComponent("frames", isDirectory: true) }
    static var logURL: URL { dir.appendingPathComponent("pilot.log") }

    /// Memory the system counts against the extension (the number the 50 MB cap applies to), and what is left.
    static func memoryMB() -> (used: Double, left: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let used = kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
        return (used, Double(os_proc_available_memory()) / 1_048_576)
    }

    static func log(_ s: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(s)\n"
        if let h = try? FileHandle(forWritingTo: logURL) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? Data(line.utf8).write(to: logURL) }
    }

    static func append(_ text: String, to url: URL) {
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { try? Data(text.utf8).write(to: url) }
    }
}

/// Modes, safest first. proof = frames + memory + board ping only. pointer = also moves the board's pointer (no click).
/// watch = Eye + Brain read every frame they can, no touches. play = Brain's plays become drags (Training first).
struct PilotSettings: Codable, Equatable {
    var mode = "proof"
    var board = "clash-finger.local"     // the board's address on the Wi-Fi
    var mac = "192.168.1.50"             // optional (Isidro's Mac on the home Wi-Fi, Dec 19): numbers also go to this Mac (tools/pilot-listen.py, UDP 4299)
    var ocrFast = true                    // Vision fast text model: 44 ms vs 230 ms a read on the test iPhone (Dec 19)
    var boardAxes = ""                    // from the Pointer test: "" not checked (no drags), "upright", "native" (turned)
    var emotes = true                     // send emotes like the Mac bot (hello, cheer, laugh)
    var saveFrames = true                 // a JPEG every 3 s, at most 40, for measuring the iPhone's screen map
    var cardScan = false                  // Perfect deck: read owned cards from the Cards screen while the user scrolls
    // >>> auto-deck (Dec 20 2026): "Auto deck & upgrades": between matches in Play, the bot reads its cards, switches to a
    // clearly better deck, switches back after a clear drop and upgrades cards with gold (never gems or money)
    var autoDeck = true
    var autoAccount = "account-b"              // the account name the app's Perfect deck uses (its saved cards and history)
    // <<< auto-deck
    var boardKeyStamp = 0.0               // when the board key (Keychain, never here) last changed: the extension reads it again

    init() {}
    /// A field this version adds keeps its default; the others keep what was saved (an install never resets Play).
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self), z = PilotSettings()
        mode = (try? c.decode(String.self, forKey: .mode)) ?? z.mode
        board = (try? c.decode(String.self, forKey: .board)) ?? z.board
        mac = (try? c.decode(String.self, forKey: .mac)) ?? z.mac
        ocrFast = (try? c.decode(Bool.self, forKey: .ocrFast)) ?? z.ocrFast
        boardAxes = (try? c.decode(String.self, forKey: .boardAxes)) ?? z.boardAxes
        emotes = (try? c.decode(Bool.self, forKey: .emotes)) ?? z.emotes
        saveFrames = (try? c.decode(Bool.self, forKey: .saveFrames)) ?? z.saveFrames
        cardScan = (try? c.decode(Bool.self, forKey: .cardScan)) ?? z.cardScan
        autoDeck = (try? c.decode(Bool.self, forKey: .autoDeck)) ?? z.autoDeck            // auto-deck
        autoAccount = (try? c.decode(String.self, forKey: .autoAccount)) ?? z.autoAccount  // auto-deck
        boardKeyStamp = (try? c.decode(Double.self, forKey: .boardKeyStamp)) ?? z.boardKeyStamp
    }
    static func load() -> PilotSettings {
        UserDefaults.standard.data(forKey: "pilot.settings").flatMap { try? JSONDecoder().decode(PilotSettings.self, from: $0) } ?? PilotSettings()
    }
    /// Keeps them in this process and, from the app, sends them to the extension.
    func save(send: Bool = true) {
        guard let d = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(d, forKey: "pilot.settings")
        if send { UDP.send(d, host: "127.0.0.1", port: Pilot.settingsPort) }
    }
}

/// Live numbers from the extension.
struct PilotStats: Codable {
    var running = false
    var started = 0.0                     // seconds since 1970
    var updated = 0.0
    var mode = ""
    var frames = 0                        // video frames ReplayKit gave us
    var fps = 0.0                         // over the last ~2 s
    var frameW = 0, frameH = 0
    var pixelFormat = ""
    var memMB = 0.0, memPeakMB = 0.0, memLeftMB = 0.0, memAtStartMB = 0.0, memAfterEyeMB = 0.0
    var boardRTTms = -1.0                 // last ping round trip; -1 = no answer
    var boardOK = 0, boardFail = 0
    var commands = 0                      // pointer moves / drags sent
    var reads = 0                         // Eye reads done
    var readsPerSec = 0.0
    var readMs = 0.0                      // last whole read: convert + map + Eye + Brain
    var convertMs = 0.0, eyeMs = 0.0, brainMs = 0.0
    var readMsAvg = 0.0
    var eyeInitMs = 0.0
    var battle = false
    var elixir = -1
    var hand: [String] = []
    var timer = ""
    var suggestion = ""
    var lastPlay = ""
    var lastEmote = ""
    var boardNet = ""                     // the Wi-Fi the board is on (v3 boards)
    var boardRSSI = 0                     // its signal, dBm (v3), 0 = unknown
    var boardHost = ""                    // where the board answered (home Wi-Fi or 172.20.10.x on the hotspot)
    var towers: [Int] = []                // their left, king, right, my left, king, right (-1 = not read)
    var profile = ""
    var savedFrames = 0
    var note = ""
    // Perfect deck's card scan (settings.cardScan): the owned cards read so far, at their level
    var scanOn = false
    var scanCards: [String: Int] = [:]
    var scanReads = 0                     // pictures of the Cards screen read
    var scanFound = ""                    // "121/124" as the game shows it
    var scanLastNew = 0.0                 // seconds since 1970 of the last new card
    var scanNote = ""
    // >>> auto-deck: what the bot changed by itself (newest last, plain words), its state now, a deck it couldn't switch to
    var autoLog: [String] = []
    var autoNote = ""
    var autoLink = ""                     // clashroyale://copyDeck?... when the deck-edit taps failed: one tap in the app
    // <<< auto-deck
}

extension Pilot {
    static let statsPort: UInt16 = 4297, settingsPort: UInt16 = 4298, macPort: UInt16 = 4299
}

/// One UDP packet to a numeric IPv4 address (loopback or the Mac).
enum UDP {
    static func send(_ data: Data, host: String, port: UInt16) {
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &a.sin_addr) == 1 else { return }
        let fd = socket(AF_INET, SOCK_DGRAM, 0); guard fd >= 0 else { return }
        defer { close(fd) }
        _ = data.withUnsafeBytes { b in
            withUnsafePointer(to: &a) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, b.baseAddress, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }
    }
}

/// Packets waiting on a loopback port; `drain()` never blocks.
final class UDPInbox {
    private let fd: Int32
    init?(port: UInt16) {
        fd = socket(AF_INET, SOCK_DGRAM, 0); guard fd >= 0 else { return nil }
        var on: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard ok == 0 else { close(fd); return nil }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var big: Int32 = 2 << 20; setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &big, socklen_t(MemoryLayout<Int32>.size))
    }
    deinit { close(fd) }
    func drain() -> [Data] {
        var out: [Data] = [], buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = recv(fd, &buf, buf.count, 0)
            if n <= 0 { return out }
            out.append(Data(buf[0..<n]))
        }
    }
}

/// One finished match, as the extension sends it to the app ("kind": "match"); the app adds the result Isidro taps.
struct MatchRecord: Codable, Identifiable, Equatable {
    var started: String
    var seconds: Int
    var plays: Int
    var playList: [String]
    var readMsAvg: Int
    var memPeakMB: Int
    var result: String = ""          // "win" | "loss" | "draw" | "" (not marked)
    var crowns: String = ""          // e.g. "2-0"
    var id: String { started }
    enum CodingKeys: String, CodingKey { case started, seconds, plays, playList, readMsAvg, memPeakMB, result, crowns }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        started = try c.decode(String.self, forKey: .started); seconds = try c.decode(Int.self, forKey: .seconds)
        plays = try c.decode(Int.self, forKey: .plays); playList = (try? c.decode([String].self, forKey: .playList)) ?? []
        readMsAvg = (try? c.decode(Int.self, forKey: .readMsAvg)) ?? 0; memPeakMB = (try? c.decode(Int.self, forKey: .memPeakMB)) ?? 0
        result = (try? c.decode(String.self, forKey: .result)).flatMap { ["win", "loss", "draw"].contains($0) ? $0 : nil } ?? ""; crowns = (try? c.decode(String.self, forKey: .crowns)) ?? ""
    }
    static func loadAll() -> [MatchRecord] {
        guard let d = UserDefaults.standard.data(forKey: "pilot.matches") else { return [] }
        return (try? JSONDecoder().decode([MatchRecord].self, from: d)) ?? []
    }
    static func saveAll(_ m: [MatchRecord]) { if let d = try? JSONEncoder().encode(m) { UserDefaults.standard.set(d, forKey: "pilot.matches") } }
}

/// Where the board is right now. At home it answers as clash-finger.local; on the iPhone's Personal Hotspot it gets an
/// address in 172.20.10.2-14 (the hotspot's own range), where mDNS names may not work, so those 13 are pinged at once.
/// (Dec 19 2026, Isidro: "Personal hotspot way".)
enum BoardLink {
    private static let lock = NSLock()
    private static var _host: String?
    /// The board answered "OK finger 3" (or 4, a board with a key): it takes "#id" (run once) packets. Set from each ping reply.
    static var v3 = false
    /// "net=<wifi> rssi=<dBm>" from the last v3 ping reply, for the dashboard.
    static func note(_ reply: String) {
        v3 = reply.hasPrefix("OK finger 3") || reply.hasPrefix("OK finger 4")   // v4 (a keyed board) still takes "#id" (signed)
    }
    static var current: String? { lock.lock(); defer { lock.unlock() }; return _host }
    static func set(_ h: String?) { lock.lock(); _host = h; lock.unlock() }

    /// Look for the board: the hotspot range first (0.4 s), then its name. Saves and returns its address.
    @discardableResult static func find(name: String) -> String? {
        if let h = sweepHotspot() { set(h); return h }
        if let ip = Board.numeric(name), Board.send("P", to: ip, wait: 0.6)?.hasPrefix("OK finger") == true { set(ip); return ip }
        set(nil); return nil
    }

    static func sweepHotspot() -> String? {
        let fd = socket(AF_INET, SOCK_DGRAM, 0); guard fd >= 0 else { return nil }
        defer { close(fd) }
        var tv = timeval(tv_sec: 0, tv_usec: 150_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let p = Array(FingerAuth.wire("P").utf8)   // a keyed board answers only a signed ping
        // the board's own Wi-Fi ("Clash Finger", firmware v3.1) is 192.168.4.1; the iPhone hotspot range is 172.20.10.2-14
        for ip in ["192.168.4.1"] + (2...14).map({ "172.20.10.\($0)" }) {
            var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = UInt16(4210).bigEndian
            a.sin_addr.s_addr = inet_addr(ip)
            _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, p, p.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        }
        let t0 = Date()
        var buf = [UInt8](repeating: 0, count: 256), from = sockaddr_in(), len = socklen_t(MemoryLayout<sockaddr_in>.size)
        while Date().timeIntervalSince(t0) < 0.4 {
            let n = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) } }
            if n > 0, String(decoding: buf[0..<n], as: UTF8.self).hasPrefix("OK finger") { return String(cString: inet_ntoa(from.sin_addr)) }
        }
        return nil
    }
}
