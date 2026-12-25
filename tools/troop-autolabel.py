#!/usr/bin/env python3
"""troop-autolabel.py [--logs GLOB,GLOB] [--matches DIR] [--out data/troops/auto] [--every 0.9] [--sheet N] [--only BATTLE]

Auto-labels troop pictures from OUR OWN plays (Dec 20 2026, Isidro: "Yes, train it"): the HANDS log says which card we
dropped where and when ("HANDS played <card> slot N -> (x,y)" in /tmp/cr-iphone12*.log, times = the match log's t),
and the match log (matches/<battle>.jsonl, state.mine = blue level badges) shows our units. Each NEW blue badge that
shows up near the drop spot 0.3-3.2 s after the drop starts a track labelled with that card (a blue badge already near
the spot before the drop is an older unit and is skipped); the track follows the nearest blue badge (45 px per log line,
gaps up to 0.8 s) for up to 9 s. Two of our drops near one badge with different cards = ambiguous, skipped; two tracks
of different cards meeting (30 px) are cut there. Multi-unit cards (Archers x2, Minions x3, Spear Goblins x3) simply
get one track per badge.

For every saved frame (t*.jpg at 0.6 scale, full_t*.png full size) on a track from 1.6 s after it starts (before that the
deploy clock and the card-name banner cover the unit), the unit is cut the way TroopID frames a unit around its body
(TroopID.bodyBox: x-60..x+60, y-80..y+60, reference px; saved 120 x 140): our units show a badge only when hurt, so the
blue blob is mostly the unit's own blue (Archers' capes, Knight's sash, Minions), and this puts the body where an enemy
crop has it under its badge. Skipped when:
  - a deploy clock (state.clocks) is within 30 px
  - another badge (red, or blue of another card) is inside the box  -> overlapping units, rejected
  - the badge is on a tower body / HP bar / King (Layout.blobMask, grown 15 px) -> rejected
  - the box leaves the arena
  - a crop of the same track was saved less than --every seconds ago
Badges that stand still in the first 3 s of a battle (arena pieces read as blue) never start tracks.

Writes OUT/crops/*.png and OUT/labels.json ([{file, card, battle, t, x, y, size, side: "mine", scale}]), adding to what
is there (never deletes), and OUT/sheets/<card>.png (--sheet N crops per card, for checking by eye).
"""
import re, glob, json, os, argparse, collections
from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SPELLS = {"Arrows", "Fireball", "Zap", "The Log", "Rocket", "Poison", "Lightning", "Freeze", "Giant Snowball", "Barbarian Barrel",
          "Earthquake", "Tornado", "Rage", "Clone", "Mirror", "Goblin Barrel", "Graveyard", "Royal Delivery", "Void"}
BOX = (-60, -80, 60, 60)   # TroopID.bodyBox: a blue blob on OUR unit is its body (cape, sash, wings), not a badge
# Layout.blobMask (tower bodies, HP bars, crowns), grown 15 px
MASK = [(225, 230, 130, 40), (615, 230, 130, 40), (225, 880, 130, 45), (615, 880, 130, 45), (400, 60, 170, 60), (400, 1020, 170, 60),
        (405, 120, 155, 205), (235, 270, 115, 120), (625, 270, 115, 120), (235, 805, 115, 80), (625, 805, 115, 80), (415, 895, 135, 125)]


def masked(x, y):
    return any(mx - 15 <= x <= mx + mw + 15 and my - 15 <= y <= my + mh + 15 for mx, my, mw, mh in MASK)


def our_plays(logs):
    out = collections.defaultdict(list)
    for lf in sorted(f for g in logs.split(",") for f in glob.glob(g)):
        cur = None
        for line in open(lf, errors="ignore"):
            m = re.search(r"=== battle started, logging (\S+) ===", line)
            if m: cur = m.group(1); continue
            m = re.match(r"\s*([\d.]+)s\s+>> HANDS played (.+?) slot (\d) -> \((\d+),(\d+)\)", line)
            if m and cur:
                out[cur].append(dict(t=float(m.group(1)), card=m.group(2), x=int(m.group(4)), y=int(m.group(5))))
    return out


def tracks_for(states, drops):
    """[(card, [(t, x, y, size)])] for our units, from the blue badges of the log lines."""
    t0 = states[0]["t"] if states else 0
    early = [(b["x"], b["y"]) for s in states if s["t"] - t0 < 3 for b in s.get("mine", [])]
    still = {p for p in early if sum(abs(p[0] - q[0]) <= 6 and abs(p[1] - q[1]) <= 6 for q in early) >= 5}
    def ghost(b): return any(abs(b["x"] - p[0]) <= 10 and abs(b["y"] - p[1]) <= 18 for p in still)
    active, done = [], []
    troop_drops = [d for d in drops if d["card"] not in SPELLS]
    for i, s in enumerate(states):
        t = s["t"]
        blobs = [b for b in s.get("mine", []) if not ghost(b)]
        for tr in list(active):
            if t - tr["last"] > 0.8 or t - tr["pts"][0][0] > 9: active.remove(tr); done.append(tr)
        used, took = set(), set()
        pairs = sorted((abs(b["x"] - tr["pts"][-1][1]) + abs(b["y"] - tr["pts"][-1][2]), k, j)
                       for k, tr in enumerate(active) for j, b in enumerate(blobs))
        for d, k, j in pairs:
            if k in took or j in used or d > 45 * (1 + (t - active[k]["last"]) / 0.4) ** 0.5: continue
            b = blobs[j]; active[k]["pts"].append((t, b["x"], b["y"], b["size"])); active[k]["last"] = t; took.add(k); used.add(j)
        for j, b in enumerate(blobs):
            if j in used: continue
            near = [d for d in troop_drops if 0.3 <= t - d["t"] <= 3.2 and abs(b["x"] - d["x"]) < 80 and abs(b["y"] - d["y"]) < 100]
            if len({d["card"] for d in near}) != 1: continue
            d = near[0]
            before = any(d["t"] - 1.5 <= q["t"] <= d["t"] + 0.2 and any(abs(c["x"] - b["x"]) < 35 and abs(c["y"] - b["y"]) < 35 for c in q.get("mine", []))
                         for q in states[max(0, i - 40):i])
            if before: continue
            active.append(dict(card=d["card"], pts=[(t, b["x"], b["y"], b["size"])], last=t))
    done += active
    out = []
    for tr in done:
        bad = set()
        for o in done:
            if o is tr or o["card"] == tr["card"]: continue
            ot = {round(p[0], 2): p for p in o["pts"]}
            for p in tr["pts"]:
                q = ot.get(round(p[0], 2))
                if q and abs(q[1] - p[1]) < 30 and abs(q[2] - p[2]) < 30: bad.add(round(p[0], 2))
        pts = []
        for p in tr["pts"]:
            if round(p[0], 2) in bad: break
            pts.append(p)
        if len(pts) >= 2: out.append((tr["card"], pts))
    return out


def clock_at(im, sc, x, y):
    """A deploy clock's gold rim around (x, y): 6%+ gold pixels in the ring 14-30 px out (reference px)."""
    px = im.load(); n = g = 0
    for dy in range(-30, 31, 3):
        for dx in range(-30, 31, 3):
            r2 = dx * dx + dy * dy
            if not (196 <= r2 <= 900): continue
            X, Y = int((x + dx) * sc), int((y + dy) * sc)
            if not (0 <= X < im.width and 0 <= Y < im.height): continue
            c = px[X, Y]; n += 1
            if c[0] > 190 and c[1] > 140 and c[2] < 90 and c[0] - c[2] > 120: g += 1
    return n > 0 and g / n >= 0.06


def same_card(trs, card, t, b):
    return any(c == card and abs(p[0] - t) < 0.05 and abs(p[1] - b["x"]) <= 4 and abs(p[2] - b["y"]) <= 4 for c, pts in trs for p in pts)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--logs", default="/tmp/cr-iphone12*.log,/tmp/cr-night-*.log")
    ap.add_argument("--matches", default=os.path.join(ROOT, "matches"))
    ap.add_argument("--out", default=os.path.join(ROOT, "data", "troops", "auto"))
    ap.add_argument("--every", type=float, default=0.9)
    ap.add_argument("--sheet", type=int, default=48)
    ap.add_argument("--only", default="")
    a = ap.parse_args()
    os.makedirs(f"{a.out}/crops", exist_ok=True); os.makedirs(f"{a.out}/sheets", exist_ok=True)
    lp = f"{a.out}/labels.json"
    labels = json.load(open(lp)) if os.path.exists(lp) else []
    have = {l["file"] for l in labels}
    plays = our_plays(a.logs)
    stats, rej = collections.Counter(), collections.Counter()
    for battle in sorted(plays):
        if a.only and a.only not in battle: continue
        bdir, logp = f"{a.matches}/{battle}", f"{a.matches}/{battle}.jsonl"
        if not (os.path.isdir(bdir) and os.path.exists(logp)): continue
        states = []
        for line in open(logp):
            try:
                s = json.loads(line)["state"]
                if s.get("battle"): states.append(s)
            except Exception: pass
        if not states: continue
        frames = {}
        for f in os.listdir(bdir):
            m = re.match(r"(full_)?t(\d+\.\d)\.(png|jpg)$", f)
            if m:
                t = float(m.group(2))
                if t not in frames or m.group(1): frames[t] = (f, 1.0 if m.group(1) else 0.6)
        st_at = {round(s["t"], 1): s for s in states if round(s["t"], 1) in frames}
        trs = tracks_for(states, plays[battle])
        for card, pts in trs:
            last = -99
            for (t, x, y, size) in pts:
                k = round(t, 1)
                if k not in st_at or t - last < a.every: continue
                if t - pts[0][0] < 1.6: rej["deploy"] += 1; continue   # deploy clock, then the card-name banner over the unit
                if any(abs(c["x"] - x) < 30 and abs(c["y"] - y) < 30 for c in st_at[k].get("clocks") or []): rej["clock"] += 1; continue
                s = st_at[k]
                x0, y0, x1, y1 = x + BOX[0], y + BOX[1], x + BOX[2], y + BOX[3]
                if masked(x, y): rej["tower"] += 1; continue
                if x0 < 140 or x1 > 840 or y0 < 60 or y1 > 1140: rej["edge"] += 1; continue
                others = [b for b in s.get("enemies", []) if x0 - 10 <= b["x"] <= x1 + 10 and y0 - 30 <= b["y"] <= y1]
                others += [b for b in s.get("mine", []) if (abs(b["x"] - x) > 4 or abs(b["y"] - y) > 4)
                           and x0 + 15 <= b["x"] <= x1 - 15 and y0 - 10 <= b["y"] <= y1 - 20 and not same_card(trs, card, t, b)]
                if others: rej["overlap"] += 1; continue
                f, sc = frames[k]
                name = f"{battle}_t{t:06.1f}_x{x}_y{y}_m.png"
                if name in have: continue
                try: im = Image.open(f"{bdir}/{f}").convert("RGB")
                except Exception: continue
                if clock_at(im, sc, x, y): rej["clock"] += 1; continue
                im.crop([int(v * sc) for v in (x0, y0, x1, y1)]).resize((120, 140), Image.BILINEAR).save(f"{a.out}/crops/{name}")
                labels.append(dict(file=name, card=card, battle=battle, t=round(t, 1), x=x, y=y, size=size, side="mine", scale=sc))
                have.add(name); stats[card] += 1; last = t
    json.dump(labels, open(lp, "w"), indent=0)
    allc = collections.Counter(l["card"] for l in labels)
    print("new crops:", dict(stats)); print("rejected:", dict(rej)); print("all auto labels:", dict(allc), sum(allc.values()))
    by = collections.defaultdict(list)
    for l in labels: by[l["card"]].append(l)
    for card, ls in by.items():
        step = max(1, len(ls) // a.sheet); pick = ls[::step][:a.sheet]
        cols = 8; rows = (len(pick) + cols - 1) // cols
        sh = Image.new("RGB", (cols * 122, rows * 142 + 16), (20, 20, 20)); d = ImageDraw.Draw(sh)
        d.text((4, 2), f"{card}: {len(ls)} auto crops (our units)", fill=(255, 255, 0))
        for i, l in enumerate(pick):
            sh.paste(Image.open(f"{a.out}/crops/{l['file']}"), ((i % cols) * 122, 16 + (i // cols) * 142))
        sh.save(f"{a.out}/sheets/{card.replace(' ', '_').replace('.', '')}.png")


if __name__ == "__main__":
    main()
