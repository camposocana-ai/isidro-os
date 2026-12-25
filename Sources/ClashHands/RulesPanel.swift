import SwiftUI

/// The Rules panel (Isidro, Dec 19 2026: "install a direct plugin to clash hands to edit and update rules"): every BRAIN
/// rule with an on/off switch, plus the elixir reserve and the gap between drags. Saved to data/rules.json; BRAIN reads
/// it at the start of each match (Sources/CREye/Rules.swift), so a change applies from the next match on.
struct RuleInfo: Identifiable { let id: String; let group: String; let words: String }

enum RuleCatalog {
    static let all: [RuleInfo] = [
        RuleInfo(id: "defend-counter", group: "Defend", words: "Play the best counter from the counter table against a troop it recognises"),
        RuleInfo(id: "defend-king-bait", group: "Defend", words: "Pull a ground troop onto my King with a cheap troop, to wake my King up"),
        RuleInfo(id: "arrows-locked", group: "Defend", words: "Spell on a pack of troops parked in a lane"),
        RuleInfo(id: "arrows-lead", group: "Defend", words: "Spell 2 rows ahead of a pack walking down a lane"),
        RuleInfo(id: "defend-swarm", group: "Defend", words: "Splash troop behind my tower against a swarm"),
        RuleInfo(id: "defend-air", group: "Defend", words: "Air hitter against flying troops"),
        RuleInfo(id: "defend-tank-inferno", group: "Defend", words: "Inferno Tower in the middle against a big unknown tank"),
        RuleInfo(id: "defend-tank", group: "Defend", words: "High-damage troop in a tank's path"),
        RuleInfo(id: "defend-building", group: "Defend", words: "Building in the middle to pull a building-only attacker"),
        RuleInfo(id: "defend-knight", group: "Defend", words: "Mini tank in an attacker's path"),
        RuleInfo(id: "kite-centre", group: "Defend", words: "Cheap troop beside the attacker to drag it to the middle"),
        RuleInfo(id: "defend-ranged", group: "Defend", words: "Ranged troop behind my tower against an attacker"),
        RuleInfo(id: "x2-defend-all", group: "Defend", words: "Double elixir and overtime: answer every push from the bridge; a push counts as answered only by more defenders than attackers"),
        RuleInfo(id: "arrows-finish", group: "Spells", words: "Spell to finish a low enemy tower"),
        RuleInfo(id: "barrel-with-push", group: "Spells", words: "Goblin Barrel on a tower while my push is there"),
        RuleInfo(id: "barrel-tower", group: "Spells", words: "Goblin Barrel on a tower when nothing else is happening"),
        RuleInfo(id: "air-behind-giant", group: "Attack", words: "Air troop right behind my slow win condition"),
        RuleInfo(id: "pocket-push", group: "Attack", words: "Troop deep in the pocket of a fallen enemy tower"),
        RuleInfo(id: "pocket-support", group: "Attack", words: "Support troop behind my troop in the pocket"),
        RuleInfo(id: "counter-push", group: "Attack", words: "Push with the troops that survived my defence"),
        RuleInfo(id: "punish-low", group: "Attack", words: "Attack when the opponent is low on elixir"),
        RuleInfo(id: "no-cap-giant", group: "Attack", words: "Win condition at the back or the bridge when nothing is happening"),
        RuleInfo(id: "guard-open-lane", group: "Attack", words: "Guard the lane of my fallen tower beside my King"),
        RuleInfo(id: "no-cap-cycle", group: "Attack", words: "Cheap card beside my King at full elixir, so no elixir is wasted"),
        RuleInfo(id: "guard-their-lane", group: "Attack", words: "The spare cycle card goes home on the side they attack most this match"),
        RuleInfo(id: "push-open-lane", group: "Attack", words: "After a defence, push the lane their placement leaves open (no defender, or right after they spent)"),
        RuleInfo(id: "giant-push", group: "Attack", words: "Use the Giant: from the back at 8+ elixir when nothing of theirs is on my side, or in front of a defender that survived"),
        RuleInfo(id: "x2-counter-push", group: "Attack", words: "Double elixir: a push behind every defender that survives, keeping only 1-2 elixir back"),
        RuleInfo(id: "elixir-reserve", group: "Attack", words: "Every play that is not a defence keeps the elixir for the cheapest answer to what they can play next (2-4); below that only when they are low (~3 or less), as a counter-push off a defence that just held, or at 9+ elixir"),
        RuleInfo(id: "x2-comeback-early", group: "Attack", words: "Overtime and behind: start the comeback push at 6 elixir when they have ~5 or less"),
        RuleInfo(id: "their-king-safe", group: "Safety", words: "Never let a spell hit their King while both their towers stand"),
        RuleInfo(id: "protect-ranged", group: "Safety", words: "Never drop a fragile ranged troop where an enemy can reach it at once"),
        // support-follow (SupportSpot.swift; Isidro, Dec 20 2026: the Musketeer kept going behind the tower while my PEKKA fought elsewhere)
        RuleInfo(id: "support-follow", group: "Defend", words: "Support troops (Musketeer, Archers, Minions...) follow the fight: 2-3 tiles behind my tank or melee troop that is fighting, on the side away from their troops, close enough to hit what it fights but out of reach of splash and fast troops. With no troop of mine there: where it and my tower both hit the attacker on its way in. Behind the tower only when nothing else is safe"),
        RuleInfo(id: "tank-cycle", group: "Safety", words: "Read their card cycle: no tank reserve for the 2 plays after their tank, once it is off the field"),
        RuleInfo(id: "known-decks", group: "Safety", words: "Use decks met in earlier matches to expect their tank and hold its counter before it shows"),
        RuleInfo(id: "x2-ahead-defend", group: "Safety", words: "Ahead on crowns in overtime: defend only, no attacks or tower spells"),
        RuleInfo(id: "bait-king-centre", group: "Defend", words: "Bait a troop-hitting attacker with a cheap troop or building low by my King (or in front of my tower, toward the middle), so both towers and the King fire on it; a defending troop never stands in the top middle"),
        RuleInfo(id: "no-top-middle", group: "Safety", words: "Never drop a troop in the top middle between the lanes (above my King's row): it goes back into its lane; a bait only goes to the low spots by my King (a defensive building keeps its pull spot)"),
        RuleInfo(id: "vary-spots", group: "Defend", words: "Don't drop a card where it went the last 3 times: pick another spot as good, still in the lane"),
        RuleInfo(id: "value-engine", group: "Math", words: "Score every rule's move and waiting in elixir (trade, tower damage prevented or dealt, their chance to answer, their play style); my towers' HP counts most. Off: the first rule that fires, as before"),
        RuleInfo(id: "bait-budget", group: "Defend", words: "A bait leaves 3 elixir for one real defender, and a bait that just went down is that lane's answer for 5 s (unless my tower there is hit or a tank comes): no bait + defender + defender on one push"),
        RuleInfo(id: "defence-budget", group: "Defend", words: "One defender per push: no 2nd troop in a lane within 6 s of my last defence there, unless my defender died, my tower there is being hit, a tank needs its answer and one support, they clearly outnumber or out-spend my defence there, or one spell clears a pack my defender can't"),
        RuleInfo(id: "tank-lane-first", group: "Defend", words: "A lane with their tank is answered first, and my 4+ elixir tank answers (Mini PEKKA) are not spent on cheap troops in the other lane while it walks"),
        RuleInfo(id: "finish-sanity", group: "Spells", words: "No finishing spell on a tower number that came right after a big drop (rubble read as HP), and only one try per tower that didn't fall"),
        RuleInfo(id: "fireball-use", group: "Spells", words: "Fireball on 2+ troops it hits for its cost (Musketeer + Archers, Wizard, Barbarians, a hut and its goblins), on a tower it finishes, or cycled at 9+ elixir after 25 s in hand"),
        RuleInfo(id: "vary-spot-any", group: "Defend", words: "Don't drop a troop where ANY troop of mine went in the last 45 s (within ~1 tile), and never repeat a play whose card just went down"),
        RuleInfo(id: "tank-in-front", group: "Defend", words: "Against a real push of troop-hitters (2+ units worth 3+ elixir, or 5+ elixir) my highest-HP card worth the push (Giant, Knight, Mini PEKKA) goes in front in the lane so they lock onto it, then one shooter behind my tower kills them; the tank that lives walks on as the counter-push. No Giant on a 2-elixir push"),
        RuleInfo(id: "tank-wait", group: "Defend", words: "tank-in-front may wait for its tank when it is under 1 elixir away and their push is still at the bridge (my tower not hit, other lane quiet), instead of one more cheap card"),
        RuleInfo(id: "cheap-push", group: "Defend", words: "No defence card for a push that takes ~no HP off my tower in 10 s, and no card worth more than a push of 2 elixir + 1 that my tower handles (below 9 elixir; never while that tower is down or being hit)"),
        RuleInfo(id: "answer-at-tower", group: "Defend", words: "No defence card yet while their push is still 2.5+ s from my tower: answer it at the tower, where the tower helps, not at the bridge (not a Hog/Ram; tank-in-front's tank still goes; part of cheap-push)"),
        RuleInfo(id: "hurt-sanity", group: "Safety", words: "My tower counts as hit only when its number reaches a new low twice in a row (a misread 750 or 4330 is no hit that opens the lane for more defenders)"),
        RuleInfo(id: "deploy-lead", group: "Defend", words: "Drop a defender where their front troop needs longer than my troop's load (1 s) + the phone's lag (0.35 s) + 0.3 s to reach it: further along their path, else beside the lane low toward the middle, else behind my tower; answer-at-tower lets go when their front troop is 5 s from the tower at its true walking speed (6 s for fast or flying troops: Hog, Bats, Minions, Balloon, a Prince) so the defender is loaded before they arrive"),
        RuleInfo(id: "tank-support", group: "Attack", words: "Back my push tank (Giant, Mega Knight, Golem... by HP and role): an air-hitter for flyers, Arrows or splash for a swarm, a damage card for a tank killer, behind it as it crosses or right after they show the counter; a tank push starts only with one support affordable within 3 s; a swarm that killed my tank this match makes the next push wait for Arrows and throws them as it lands; when their counter is on my tank and I can't answer it, no more cards after it for 6 s"),
        RuleInfo(id: "punish", group: "Attack", words: "Follow through: back a push of mine that is at their tower, one card at a time behind it. While they are low (~3 or less, or they just spent 6+), spend: back it, clear their defenders with Arrows, or start one at the bridge opposite their last big play; not while my towers are hit or when they can afford a cheap hard counter"),
        RuleInfo(id: "escort-first", group: "Defend", words: "Their tank walking with a cheap swarm (Goblins, Skeletons, Bats, Minions): Arrows on the swarm first, so my Mini PEKKA can go onto the tank instead of being kept away by the swarm"),
        RuleInfo(id: "race-push", group: "Math", words: "Race math: when my push takes their King (or the first tower in overtime) clearly before their push takes mine, add to my push or delay theirs cheaply instead of a full defence"),
    ]
    static var groups: [String] { ["Defend", "Spells", "Attack", "Safety", "Math"] }
}

struct RuleFile: Codable, Equatable {
    var off: [String] = []
    var reserve: Int = 3
    var minGap: Double = 0.9
    static var path: String { home + "/data/rules.json" }
    static func load() -> RuleFile {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)), let r = try? JSONDecoder().decode(RuleFile.self, from: d) else { return RuleFile() }
        return r
    }
    func save() {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? e.encode(self).write(to: URL(fileURLWithPath: RuleFile.path), options: .atomic)
    }
}

struct RulesPanel: View {
    @Environment(\.dismiss) private var dismiss
    @State private var r = RuleFile.load()
    @State private var saved = RuleFile.load()
    var running: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Rules").font(.system(size: 22, weight: .bold, design: .rounded))
                Text("\(RuleCatalog.all.count - r.off.count) of \(RuleCatalog.all.count) on").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("All on") { r.off = [] }
            }
            Text(running ? "Changes apply from the next match." : "Changes apply when the next match starts.")
                .font(.caption).foregroundStyle(.secondary)
            GroupBox {
                HStack(spacing: 24) {
                    Stepper("Keep \(r.reserve) elixir back after an attack", value: $r.reserve, in: 0...8)
                    Stepper(String(format: "%.1f s between drags", r.minGap), value: $r.minGap, in: 0.3...5, step: 0.1)
                }.padding(4)
            } label: { Text("Settings").font(.headline) }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(RuleCatalog.groups, id: \.self) { g in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(g).font(.headline)
                            ForEach(RuleCatalog.all.filter { $0.group == g }) { rule in
                                Toggle(isOn: Binding(get: { !r.off.contains(rule.id) },
                                                     set: { on in r.off.removeAll { $0 == rule.id }; if !on { r.off.append(rule.id) } })) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(rule.words)
                                        Text(rule.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                                    }
                                }.toggleStyle(.switch)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 8)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { r.off.sort(); r.save(); saved = r; dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(r == saved)
            }
        }
        .padding(20).frame(width: 640, height: 640)
    }
}
