import CoreGraphics
import Foundation

// >>> auto-deck (whole file; Dec 20 2026)
/// Changes the deck in use with the game's own deck-edit taps, for Clash Pilot: its broadcast extension can't open a
/// copy-deck link (an extension has no openURL), so it swaps card by card on the Cards screen through the board:
///   Cards tab → (the Battle deck view) → for each card to bring in: find it below the deck (scrolling down), tap it,
///   tap its "Use" button, then tap the deck card it replaces. At the end the deck's top 8 cards are read again.
/// Every card is named by its picture (CardPageReader); the only word tapped is "Use"; any buy word or a battle stops it
/// at once; the Shop, Pass and upgrade buttons are never tapped. NOT RUN ON A REAL SCREEN YET (Dec 20 2026): the Cards
/// screen's deck view and its "Use" flow are taken from the game's usual layout, not measured. The Mac switches decks
/// through the copy link (DeckPaste) instead.
enum DeckEdit {
    static func apply(_ dev: ChoreHands, _ sp: Chores.Spots, to deck: [String], from cur: [String], log: (String) -> Void) -> Bool {
        let n = { (c: String) in CardDB.norm(c) }
        let ins = deck.filter { c in !cur.contains { n($0) == n(c) } }
        let outs = cur.filter { c in !deck.contains { n($0) == n(c) } }
        guard deck.count == 8, cur.count == 8, ins.count == outs.count, !ins.isEmpty else { log("DECK EDIT: nothing to swap"); return false }
        guard let reader = Chores.cardReader ?? CardPageReader() else { log("DECK EDIT: no card pictures in the app"); return false }
        Chores.cardReader = Chores.cardReader ?? reader
        let W = Double(dev.size.width), H = Double(dev.size.height)
        func wait(_ s: Double) { Thread.sleep(forTimeInterval: s) }
        func look() -> PerfectDeck.Look? { PerfectDeck.look(dev, reader) }
        func unsafe(_ l: PerfectDeck.Look?) -> String? {
            guard let l else { return "no picture of the screen" }
            if l.shot.battle { return "a battle is on" }
            if let b = l.shot.buyWord { return "a buy word (\"\(b)\")" }
            return nil
        }
        /// A named card on screen, in points (its picture's centre).
        func find(_ c: String, _ l: PerfectDeck.Look) -> CGPoint? {
            l.page.cards.filter { $0.conf >= 0.25 && n($0.name) == n(c) }.first.map { CGPoint(x: Double($0.box.midX / l.shot.k), y: Double($0.box.midY / l.shot.k)) }
        }
        func toTop() { for _ in 0..<2 { dev.scrollDrag(W / 2, H * 0.3, W / 2, H * 0.85, ms: 300, hold: 100); wait(1.2) } }
        // Cards tab, then the deck view (its tab word at the top), never the Collection tab's "Found" list
        dev.press(sp.cardsTab[0], sp.cardsTab[1]); wait(3)
        var l = look()
        if let why = unsafe(l) { log("DECK EDIT: stopped, \(why). Nothing more tapped."); return false }
        if let t = l!.shot.words.first(where: { ["deck", "decks", "battle deck"].contains($0.c) && $0.r.midY < 200 }) {
            dev.press(Double(t.r.midX), Double(t.r.midY)); wait(2.5); l = look() }
        var done = 0
        for (inC, outC) in zip(ins, outs) {
            toTop()
            // 1. the card to bring in, below the deck: up to 8 pages down
            var at: CGPoint? = nil
            for page in 0..<8 {
                l = look()
                if let why = unsafe(l) { log("DECK EDIT: stopped, \(why). Nothing more tapped."); return false }
                // the deck's own 8 cards are the top two rows: a card found there is already in the deck
                if let p = find(inC, l!), page > 0 || p.y > H * 0.45 { at = p; break }
                dev.scrollDrag(W / 2, H * 0.75, W / 2, H * 0.45, ms: 700, hold: 250); wait(1.5)
            }
            guard let at else { log("DECK EDIT: \(inC) not found below the deck"); break }
            dev.press(at.x, at.y); wait(2)
            // 2. its "Use" button (a word), close to the card
            l = look()
            if let why = unsafe(l) { log("DECK EDIT: stopped, \(why). Nothing more tapped."); return false }
            guard let use = l!.shot.words.first(where: { $0.c == "use" && abs(Double($0.r.midX) - at.x) < 110 && abs(Double($0.r.midY) - at.y) < 170 }) else {
                log("DECK EDIT: no \"Use\" button under \(inC)"); dev.press(sp.closeMenuTap[0], sp.closeMenuTap[1]); wait(1); break }
            dev.press(Double(use.r.midX), Double(use.r.midY)); wait(2.5)
            // 3. the deck card it replaces (the deck is shown again at the top)
            l = look()
            if let why = unsafe(l) { log("DECK EDIT: stopped, \(why). Nothing more tapped."); return false }
            guard let out = find(outC, l!) else { log("DECK EDIT: \(outC) not found in the deck"); dev.press(sp.closeMenuTap[0], sp.closeMenuTap[1]); wait(1); break }
            dev.press(out.x, out.y); wait(2.5)
            done += 1
            log("DECK EDIT: \(inC) in for \(outC)")
        }
        // 4. check: the deck's top 8 cards
        toTop()
        let check = look()
        let top = (check?.page.cards ?? []).filter { $0.conf >= 0.25 }.sorted { ($0.box.midY, $0.box.midX) < ($1.box.midY, $1.box.midX) }.prefix(8).map(\.name)
        let ok = done == ins.count && Set(top.map(n)) == Set(deck.map(n))
        log(ok ? "DECK EDIT: the deck reads " + top.joined(separator: ", ") : "DECK EDIT: \(done) of \(ins.count) swaps; the deck reads " + top.joined(separator: ", "))
        Chores.backHome(dev, sp, shot: { Chores.shot(dev) })
        return ok
    }
}
// <<< auto-deck
