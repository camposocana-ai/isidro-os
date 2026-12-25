import CoreGraphics
import Foundation
import ImageIO

/// Pick deck's hands (Isidro, Dec 19 2026: "clash hands, Pick deck, should read our cards available and pick the best,
/// by pasting the deck onto the game"). The chosen 8 cards become a Clash Royale copy-deck link (card ids from
/// data/royaleapi/cards.json); the mirror server opens it on the device (POST /url), Clash shows the deck, and the
/// Copy button is found by reading the screen (OCR on the device's own picture) and tapped. No card is dragged.
/// Safety: only from the home screen (never in a battle); every tap is a word the OCR read, and a screen with a gem,
/// buy or upgrade word next to it is refused, so a shop or upgrade pop-up is never tapped.
enum DeckPaste {
    /// Card name -> Clash Royale card id (26000000 Knight, ...), folded names.
    static let ids: [String: Int] = {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: CardDB.dir + "/data/royaleapi/cards.json")),
              let a = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return [:] }
        var m: [String: Int] = [:]
        for c in a { if let n = c["name"] as? String, let id = c["id"] as? Int { m[CardDB.norm(n)] = id } }
        return m
    }()

    /// The app link that opens Clash on a copy-deck screen, or nil (with the cards it has no id for).
    static func link(_ deck: [String]) -> (url: String?, missing: [String]) {
        let got = deck.map { (c: $0, id: ids[CardDB.norm($0)]) }
        let missing = got.filter { $0.id == nil }.map(\.c)
        guard missing.isEmpty, deck.count == 8 else { return (nil, missing) }
        return ("clashroyale://copyDeck?deck=" + got.map { String($0.id!) }.joined(separator: ";"), [])
    }

    /// Every word on the device's screen with its box in device points.
    static func words(_ link: PhoneLink) -> [(String, CGRect)] {
        guard let d = link.get("/shot", timeout: 15), let src = CGImageSourceCreateWithData(d as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return [] }
        let f = Frame(img)
        let kx = link.size.width / Layout.refW, ky = link.size.height / Layout.refH   // ocrAll gives reference units
        return Collection.ocrAll(f).map { s, r in (s, CGRect(x: r.minX * kx, y: r.minY * ky, width: r.width * kx, height: r.height * ky)) }
    }

    static let risky = ["gem", "buy", "upgrade", "purchase", "top up", "shop", "$", "€"]

    /// Taps the first word matching one of `targets` (whole word, any case); nil when none is on screen or when a
    /// risky word is close to it. Returns the word tapped.
    static func tapWord(_ link: PhoneLink, _ targets: [String], log: (String) -> Void) -> String? {
        let w = words(link)
        let norm = { (s: String) in s.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
        // "Copy to Deck !" (Dec 19 2026, live on the iPad): compare letters and spaces only, and let a target match
        // the start of the words ("copy" finds "Copy to Deck !"); Clash's font reads as "Capy to Deck I", so any text with
        // "to deck" is the copy button too
        let clean = { (s: String) in norm(s).filter { $0.isLetter || $0 == " " }.trimmingCharacters(in: .whitespaces) }
        guard let hit = w.first(where: { o in let c = clean(o.0); return targets.contains { c == $0 || c.hasPrefix($0 + " ") || ($0 == "copy" && c.contains("to deck")) } }) else { return nil }
        let near = w.filter { abs($0.1.midY - hit.1.midY) < 140 && abs($0.1.midX - hit.1.midX) < 400 }
        if let bad = near.first(where: { s in risky.contains { norm(s.0).contains($0) } }) {
            log("refused: \"\(bad.0)\" is next to \"\(hit.0)\". Nothing tapped."); return nil }
        _ = link.tapDevice(CGPoint(x: hit.1.midX, y: hit.1.midY))
        return hit.0
    }

    /// A mirror server started before POST /url existed: open the link through WebDriverAgent on this Mac directly.
    static func openViaWDA(_ url: String, wda: String = "http://localhost:8100") -> Bool {
        func call(_ path: String, _ body: Any? = nil) -> [String: Any]? {
            var r = URLRequest(url: URL(string: wda + path)!); r.timeoutInterval = 25
            if let body { r.httpMethod = "POST"; r.setValue("application/json", forHTTPHeaderField: "Content-Type"); r.httpBody = try? JSONSerialization.data(withJSONObject: body) }
            let sem = DispatchSemaphore(value: 0); var out: [String: Any]?
            URLSession.shared.dataTask(with: r) { d, resp, _ in
                if (resp as? HTTPURLResponse)?.statusCode == 200, let d { out = try? JSONSerialization.jsonObject(with: d) as? [String: Any] }
                sem.signal() }.resume()
            _ = sem.wait(timeout: .now() + 27); return out
        }
        guard let sid = call("/status")?["sessionId"] as? String else { return false }
        return call("/session/\(sid)/url", ["url": url]) != nil
    }

    /// Opens the deck link and copies the deck in. Clash on an iPad answers taps 2-5 s late: every step waits.
    static func paste(_ deck: [String], link: PhoneLink, log: (String) -> Void) -> Bool {
        let (url, missing) = self.link(deck)
        guard let url else { log("No copy link: no card id for " + missing.joined(separator: ", ") + "."); return false }
        log("Deck link: \(url)")
        if !link.post("/url", ["url": url], timeout: 25) && !openViaWDA(url) {
            log("Could not open the link (is Control on?)."); return false }
        Thread.sleep(forTimeInterval: 6)
        // iOS may ask first: "Open in Clash Royale?"
        if let w = tapWord(link, ["open"], log: log) { log("Tapped \(w) (iOS asked to open Clash Royale)."); Thread.sleep(forTimeInterval: 6) }
        for _ in 0..<3 {
            if let w = tapWord(link, ["copy", "use deck"], log: log) {
                log("Tapped \(w).")
                Thread.sleep(forTimeInterval: 6)
                // a slot picker or a confirm may follow
                if let w2 = tapWord(link, ["ok", "confirm", "yes", "copy"], log: log) { log("Tapped \(w2) to confirm."); Thread.sleep(forTimeInterval: 5) }
                return true
            }
            Thread.sleep(forTimeInterval: 4)
        }
        log("No Copy button found on the screen: the deck was not pasted. Screen words: " + words(link).map(\.0).prefix(20).joined(separator: " | "))
        return false
    }
}
