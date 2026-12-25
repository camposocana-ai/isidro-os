import Foundation
import CryptoKit
#if os(iOS)
import Security
#endif

/// Protocol v4 for the Clash Finger board (esp32-finger/src/finger_auth.h; review A2/D23, Dec 20 2026, Isidro: "Yes, start
/// in that order (Recommended)"). A board with a key only takes packets signed with it:
///     #<counter> <tag> <commands>     tag = first 8 bytes of HMAC-SHA256(key, BE64(counter) || commands), 16 hex
/// The counter is microseconds since 1970, never repeating in this process (max(now, last + 1)): a restarted sender is
/// ahead by itself, so nothing is stored. Without a key every packet goes out as before (an unkeyed board takes both).
/// Board.send (Phone.swift) calls `wire` for every packet, on the Mac (cr-eye) and in Clash Pilot.
enum FingerAuth {
    static func tag(key: Data, counter: UInt64, commands: String) -> String {
        var msg = Data(count: 8)
        for i in 0..<8 { msg[i] = UInt8(truncatingIfNeeded: counter >> (56 - 8 * UInt64(i))) }
        msg.append(Data(commands.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: msg, using: SymmetricKey(data: key))
        return Data(mac).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
    static func packet(key: Data, counter: UInt64, commands: String) -> String {
        let t = tag(key: key, counter: counter, commands: commands)
        return commands.isEmpty ? "#\(counter) \(t)" : "#\(counter) \(t) \(commands)"
    }

    private static let lock = NSLock()
    private static var lastCounter: UInt64 = 0
    private static var lastV3: (id: String, packet: String)?
    /// Microseconds since 1970, strictly rising in this process.
    static func nextCounter() -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        let now = UInt64(max(0, Date().timeIntervalSince1970 * 1_000_000))
        lastCounter = max(now, lastCounter + 1)
        return lastCounter
    }
    /// What goes on the wire for `c`. With a key: a v4 packet. A v3 "#id <commands>" packet keeps its retry meaning: the
    /// same id again (a resend after a lost reply) goes out as the very same v4 packet, which the board answers from its
    /// cache without running it twice.
    static func wire(_ c: String) -> String {
        guard let key = FingerKey.current else { return c }
        var cmds = c, id: String?
        if c.hasPrefix("#") {
            let parts = c.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            id = String(parts[0]); cmds = parts.count > 1 ? String(parts[1]) : ""
        }
        if let id { lock.lock(); let last = lastV3; lock.unlock(); if let last, last.id == id { return last.packet } }
        let p = packet(key: key, counter: nextCounter(), commands: cmds)
        if let id { lock.lock(); lastV3 = (id, p); lock.unlock() }
        return p
    }

    /// The same vectors as esp32-finger/test/auth_vectors.txt (tools/finger_auth_ref.py), for `cr-eye selftest`.
    static func checks() -> [(Bool, String)] {
        let v: [(String, UInt64, String, String)] = [
            ("000102030405060708090a0b0c0d0e0f", 1, "P", "77b9d7da0dbd160e"),
            ("000102030405060708090a0b0c0d0e0f", 1766200000000000, "AT 16384 25000", "5f1495067937e733"),
            ("000102030405060708090a0b0c0d0e0f", 1766200000000001, "TP 8 50;AT 16384 25000;W 100;AT 20000 12000", "b59a9c9631fd31c7"),
            ("ffeeddccbbaa99887766554433221100", 1766200000123456, "AD 1000 30000 16000 9000 150", "a72149df8ed6ece7"),
            ("ffeeddccbbaa99887766554433221100", 9223372036854775807, "", "7b826f59f649cb71"),
            (String(repeating: "5a", count: 16), 1766212345678901, "MODE abs", "f2dbf632bd0ad162"),
        ]
        var out: [(Bool, String)] = v.map { k, c, cmds, want in
            let got = tag(key: FingerKey.parse(k)!, counter: c, commands: cmds)
            return (got == want, "finger v4 tag \(c) \"\(cmds)\": want \(want), got \(got)")
        }
        let a = nextCounter(), b = nextCounter()
        out.append((b > a && a > 1_700_000_000_000_000, "finger v4 counter rises and is microseconds since 1970 (\(a), \(b))"))
        out.append((FingerKey.parse("cr-finger-key:000102030405060708090A0B0C0D0E0F") == FingerKey.parse("00 01 02 03 04 05 06 07 08 09 0a 0b 0c 0d 0e 0f")
                    && FingerKey.parse("0001") == nil && FingerKey.parse(String(repeating: "0", count: 32)) == nil,
                    "finger key: pasted forms read, short or all-zero refused"))
        return out
    }
}

/// The board's key on this machine. Never printed or logged.
///   Mac (cr-eye): ~/.config/cr-finger-keys/<board-id>.key, 32 hex, mode 600 (tools/finger-key.sh writes it). The
///     board id is CR_EYE_BOARD_ID, else the name in CR_EYE_BOARD ("on" = clash-finger, "iosayudante-ab12.local" =
///     iosayudante-ab12), else the only .key file there. A file anyone else can read is not used.
///   iPhone (Clash Pilot): the Keychain, shared by the app and its broadcast extension (keychain-access-groups in
///     iphone-bot/Config/Keychain.entitlements), this device only. Set once in Settings > Board key (paste).
enum FingerKey {
    private static let lock = NSLock()
    private static var cached: Data??
    static var current: Data? {
        lock.lock(); defer { lock.unlock() }
        if let c = cached { return c }
        let k = load(); cached = .some(k); return k
    }
    /// Read it again next time (after "ERR auth", or when Settings changed it).
    static func reload() { lock.lock(); cached = nil; lock.unlock() }

    /// 16 bytes from 32 hex digits; spaces and a "cr-finger-key:" prefix (the QR / clipboard form) are fine.
    static func parse(_ s: String) -> Data? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.lowercased().hasPrefix("cr-finger-key:") { t = String(t.dropFirst(14)) }
        t = t.filter { !$0.isWhitespace }
        guard t.count == 32 else { return nil }
        var d = Data(capacity: 16), i = t.startIndex
        while i < t.endIndex { let j = t.index(i, offsetBy: 2); guard let b = UInt8(t[i..<j], radix: 16) else { return nil }; d.append(b); i = j }
        return d.contains { $0 != 0 } ? d : nil
    }

    #if os(iOS)
    private static let service = "cr-finger-key", account = "board"
    private static func load() -> Data? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var r: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data, d.count == 16 else { return nil }
        return d
    }
    /// Saves the key (from the Settings field). False when it isn't 32 hex or the Keychain refused.
    @discardableResult static func save(_ text: String) -> Bool {
        guard let k = parse(text) else { return false }
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = k
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let ok = SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        reload(); return ok
    }
    static func forget() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account] as CFDictionary)
        reload()
    }
    #else
    static let dir = NSHomeDirectory() + "/.config/cr-finger-keys"
    static var boardID: String? {
        let env = ProcessInfo.processInfo.environment
        if let id = env["CR_EYE_BOARD_ID"], !id.isEmpty { return id }
        if let b = env["CR_EYE_BOARD"], !b.isEmpty, b != "off" {
            if b == "on" { return "clash-finger" }
            if b.allSatisfy({ $0.isNumber || $0 == "." }) == false { return b.hasSuffix(".local") ? String(b.dropLast(6)) : b }
        }
        let keys = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".key") }
        return keys.count == 1 ? String(keys[0].dropLast(4)) : nil
    }
    private static func load() -> Data? {
        guard let id = boardID, !id.contains("/") else { return nil }
        let path = dir + "/" + id + ".key"
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        if let p = attrs[.posixPermissions] as? Int, p & 0o077 != 0 {
            FileHandle.standardError.write(Data("finger key \(path) can be read by others (chmod 600 it): not used\n".utf8)); return nil
        }
        return (try? String(contentsOfFile: path, encoding: .utf8)).flatMap(parse)
    }
    #endif
}
