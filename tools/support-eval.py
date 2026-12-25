#!/usr/bin/env python3
"""support-eval.py — before/after check of support-troop placement (support-follow, Sources/CREye/SupportSpot.swift).

Isidro, Dec 20 2026: "i feel as the bot keeps placing certain troops in the same place, like the musketeer behind the
tower, etc. even though it might be needed closer to a pekka it just placed to help with oncoming troops."

Input: two folders of replay output (one file per match, named <log>.txt), made with
    CR_EYE_SUPPORT_OFF=1 CR_EYE_SUPPORT_LOG=1 cr-eye replay matches/<log>.jsonl | grep -E "^SUPPLAY|SUPPORT "   (before)
    CR_EYE_SUPPORT_LOG=1 cr-eye replay matches/<log>.jsonl | grep -E "^SUPPLAY|SUPPORT "                        (after)
Each SUPPLAY line is one support card (a shooter backing a fight) that left the hand, at the spot the BRAIN asked for,
with my troops fighting at that moment (both lanes). The match's own frames (matches/<log>.jsonl) give what happened
next. Open-loop: the frames are the real match, so "after" spots are judged against how their troops really moved.

Per run it prints:
  behind-tower-while-my-tank-fights-elsewhere : the spot is behind a tower / by my King (y >= 955) and a troop of mine
                                                is fighting (or just dropped) 4+ tiles away from it
  distance to my tank                          : tiles from the spot to my nearest fighting troop (median, mean)
  exposed within 3 s of landing                : one of their troops that can hit it gets it in range as its nearest
                                                target (or splashes it) between 0.35 and 4.35 s after the ask (proxy for
                                                "killed within 3 s": the log can't show the death of a troop that was
                                                never there)
  fight coverage                               : share of the frames 1.35-6.35 s after the ask with one of their troops
                                                in its range (more = it helps the fight)
  tower HP lost in that lane in the next 10 s  : the real log; the same for before and after in open loop
Usage: tools/support-eval.py <before-dir> <after-dir> [--matches matches] [--examples out.json] [--sheet out.png] [--selftest]
  --sheet: 12 example drops, before (orange X) vs after (green O), on the nearest saved screenshot (my troop = yellow box)
"""
import glob, json, math, os, re, statistics as st, sys

HOME = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TW, TH, FEET = 35.06, 28.38, 60
TOWERS = {"left": (289, 903), "right": (674, 903)}
KING = (482, 1003)


def norm(s):
    return "".join(c for c in (s or "").lower() if c.isalnum())


def mech():
    d = json.load(open(os.path.join(HOME, "data/card-mechanics.json")))
    out = {}
    for name, c in d["cards"].items():
        us = c.get("units") or []
        if not us:
            continue
        u = us[0]
        tg = u.get("targets") or ""
        out[norm(name)] = dict(range=u.get("range") or 1, splash=u.get("splash_radius") or 0, hits_air="air" in tg,
                               bonly=bool(tg) and "troops" not in tg, flying=bool(u.get("flying")), building=not tg)
    return out


M = mech()


def tiles(a, b):
    return math.hypot((a[0] - b[0]) / TW, (a[1] - b[1]) / TH)


def parse(path):
    ev = []
    for l in open(path):
        if not l.startswith("SUPPLAY"):
            continue
        head, rest = l.split(" ", 2)[1:], None
        t = float(l.split()[1])
        parts = l.strip().split(" ", 2)[2].split("|")
        card, rule, x, y, words, anchors = parts[0], parts[1], int(parts[2]), int(parts[3]), parts[4], parts[5]
        info = parts[6] if len(parts) > 6 else ""
        an = []
        if anchors != "-":
            for a in anchors.split(";"):
                m = re.match(r"(.+)@(-?\d+),(-?\d+)(\*?)", a)
                if m:
                    an.append((m.group(1), int(m.group(2)), int(m.group(3)), m.group(4) == "*"))
        ev.append(dict(t=t, card=card, rule=rule, x=x, y=y, words=words, anchors=an, info=info))
    return ev


def frames(log):
    out = []
    for l in open(log):
        try:
            s = json.loads(l)["state"]
        except Exception:
            continue
        if s.get("battle"):
            out.append(s)
    return out


def can_hit(u, card_flies):
    if u is None:
        return not card_flies
    if u["building"] or u["bonly"]:
        return False
    return u["hits_air"] or not card_flies


def judge(e, fr):
    card = M.get(norm(e["card"])) or dict(range=5, flying=False, hits_air=True)
    p = (e["x"], e["y"])
    fl = card["flying"]
    exposed, cov_n, cov_hit = False, 0, 0
    for s in fr:
        dt = s["t"] - e["t"]
        if dt < 0.35 or dt > 6.35:
            continue
        kinds = s.get("enemyKinds") or [None] * len(s["enemies"])
        air = s.get("enemyAir") or [None] * len(s["enemies"])
        mine = [(b["x"], b["y"] + FEET) for b in s.get("mine", []) if tiles((b["x"], b["y"] + FEET), p) > 0.6]
        towers = [TOWERS[l] for l in ("left", "right") if (s.get("myLeft") if l == "left" else s.get("myRight")) is not None]
        hit_any = False
        for b, k, a in zip(s["enemies"], kinds, air):
            u = M.get(norm(k)) if k else None
            if u is None and k is None and a:
                u = dict(range=1.6, splash=0, hits_air=True, bonly=False, flying=True, building=False)
            f = (b["x"], b["y"] + FEET)
            rng = (u or {}).get("range", 1)
            if can_hit(u, fl) and tiles(f, p) <= card["range"] + 0.3:
                hit_any = True
            if dt > 4.35 or not can_hit(u, fl):
                continue
            dp = tiles(f, p)
            others = [tiles(f, m) for m in mine] + [tiles(f, tw) - 1.5 for tw in towers] + [tiles(f, KING) - 2]
            near_other = min(others) if others else 99
            if dp <= rng + 0.5 and dp <= near_other:
                exposed = True
            sp = (u or {}).get("splash", 0)
            if sp and near_other <= rng + 0.5:
                tgt = min(mine + towers, key=lambda m: tiles(f, m), default=None)
                ctr = f if rng < 2 else tgt
                if ctr and tiles(ctr, p) <= sp + 0.5:
                    exposed = True
        if 1.35 <= dt <= 6.35:
            cov_n += 1
            cov_hit += hit_any
    lane = "left" if e["x"] < 482 else "right"
    key = "myLeft" if lane == "left" else "myRight"
    hp0 = next((s.get(key) for s in fr if s["t"] >= e["t"] and s.get(key) is not None), None)
    hp1 = None
    for s in fr:
        if e["t"] + 9 <= s["t"] <= e["t"] + 10.5 and s.get(key) is not None:
            hp1 = s.get(key)
    lost = (hp0 - hp1) if (hp0 is not None and hp1 is not None and hp0 >= hp1) else None
    return exposed, (cov_hit / cov_n if cov_n else None), lost


def stats(events, name):
    n = len(events)
    anch = [e for e in events if e["anchors"]]
    def dist(e):
        return min(tiles((e["x"], e["y"]), (a[1], a[2])) for a in e["anchors"])
    def lane(x):
        return "left" if x < 482 else "right"
    # my troop fighting in the same lane as the drop (a troop of mine on another push is not the one to back)
    same = [e for e in anch if any(lane(a[1]) == lane(e["x"]) for a in e["anchors"])]
    def dsame(e):
        return min(tiles((e["x"], e["y"]), (a[1], a[2])) for a in e["anchors"] if lane(a[1]) == lane(e["x"]))
    back_s = [e for e in same if e["y"] >= 955 and dsame(e) > 4]
    back = [e for e in anch if e["y"] >= 955 and dist(e) > 4]
    ds = [dist(e) for e in anch]
    exp = [e for e in events if e["exposed"]]
    exp_a = [e for e in anch if e["exposed"]]
    cov = [e["cov"] for e in events if e["cov"] is not None]
    cov_a = [e["cov"] for e in anch if e["cov"] is not None]
    lost = [e["lost"] for e in anch if e["lost"] is not None]
    pct = lambda a, b: f"{a}/{b} ({100 * a / b:.0f}%)" if b else "0/0"
    print(f"== {name}: {n} support drops, {len(anch)} with a troop of mine fighting")
    print(f"  behind the tower / by my King while my troop fights 4+ tiles away: {pct(len(back), len(anch))}; same lane: {pct(len(back_s), len(same))}")
    if same:
        dss = [dsame(e) for e in same]
        print(f"  same lane: distance to my fighting troop median {st.median(dss):.1f} tiles, within 4 tiles {pct(sum(d <= 4 for d in dss), len(dss))}; exposed {pct(sum(e['exposed'] for e in same), len(same))}")
    if ds:
        print(f"  distance to my fighting troop: median {st.median(ds):.1f} tiles, mean {st.mean(ds):.1f}; within 4 tiles {pct(sum(d <= 4 for d in ds), len(ds))}")
    print(f"  exposed within 3 s of landing: all {pct(len(exp), n)}; with my troop fighting {pct(len(exp_a), len(anch))}")
    if cov:
        print(f"  fight coverage (their troop in its range, 1.35-6.35 s): all {st.mean(cov):.2f}; with my troop fighting {st.mean(cov_a) if cov_a else 0:.2f}")
    if lost:
        print(f"  lane tower HP lost in the next 10 s, troop of mine fighting (real log, open loop): mean {st.mean(lost):.0f}, n {len(lost)}")
    return dict(n=n, anch=len(anch), back=len(back), exp=len(exp), exp_a=len(exp_a))


def selftest():
    e = dict(t=0, card="Musketeer", rule="defend-ranged", x=500, y=880, words="", anchors=[("Knight", 300, 800, False)], info="")
    fr = [dict(t=1.0, enemies=[dict(x=500, y=845 - FEET, size=10)], enemyKinds=["Knight"], mine=[], myLeft=1000, myRight=1000)]
    ex, cov, _ = judge(e, fr)
    assert ex, "a Knight 1.2 tiles away with nothing nearer should expose the Musketeer"
    e2 = dict(e, x=674, y=985)
    fr2 = [dict(t=1.0, enemies=[dict(x=674, y=950 - FEET, size=10)], enemyKinds=["Knight"], mine=[], myLeft=1000, myRight=1000)]
    assert not judge(e2, fr2)[0], "behind my tower: the Knight hits the tower first"
    fr[0]["mine"] = [dict(x=500, y=855 - FEET, size=10)]
    ex2, _, _ = judge(e, fr)
    assert not ex2, "my troop between them shields it"
    print("support-eval selftest: PASS")


def main():
    if "--selftest" in sys.argv:
        selftest(); return
    a = [x for x in sys.argv[1:] if not x.startswith("--")]
    mdir = os.path.join(HOME, "matches")
    if "--matches" in sys.argv:
        mdir = sys.argv[sys.argv.index("--matches") + 1]
    runs = {}
    for name, d in (("before", a[0]), ("after", a[1])):
        evs = []
        for f in sorted(glob.glob(os.path.join(d, "*.txt"))):
            log = os.path.basename(f)[:-4]
            es = parse(f)
            if not es:
                continue
            fr = frames(os.path.join(mdir, log + ".jsonl"))
            for e in es:
                e["log"] = log
                e["exposed"], e["cov"], e["lost"] = judge(e, fr)
            evs += es
        runs[name] = evs
        stats(evs, name)
    # paired: the same card leaving the hand at the same moment in both runs
    idx = {(e["log"], e["card"], round(e["t"], 1)): e for e in runs["after"]}
    pairs = [(b, idx[(b["log"], b["card"], round(b["t"], 1))]) for b in runs["before"] if (b["log"], b["card"], round(b["t"], 1)) in idx]
    moved = [(b, c) for b, c in pairs if (b["x"], b["y"]) != (c["x"], c["y"])]
    print(f"== paired drops: {len(pairs)}; spot changed in {len(moved)}")
    stats([b for b, _ in pairs], "paired, before")
    stats([c for _, c in pairs], "paired, after")
    if "--examples" in sys.argv:
        out = sys.argv[sys.argv.index("--examples") + 1]
        json.dump([dict(before=b, after=c) for b, c in moved], open(out, "w"))
        print("examples:", out)
    if "--sheet" in sys.argv:
        sheet(moved, sys.argv[sys.argv.index("--sheet") + 1], mdir)


def pick12(moved):
    """12 varied examples: 6 where the old spot was behind the tower while my troop fought 4+ tiles away, 4 plain
    defences (the attacker's path), 2 others; one per match where possible."""
    def far(e):
        return e["anchors"] and e["y"] >= 955 and min(tiles((e["x"], e["y"]), (a[1], a[2])) for a in e["anchors"]) > 4
    groups = [([m for m in moved if far(m[0]) and "behind my" in m[1]["words"] and not m[1]["exposed"]], 6),
              ([m for m in moved if "both hit" in m[1]["words"] and not m[1]["exposed"]], 4),
              ([m for m in moved if "nearest safe" in m[1]["words"] or (far(m[0]) and m not in moved[:0])], 2)]
    # examples with a saved screenshot near the moment first
    def shot(m):
        ps = glob.glob(os.path.join(HOME, "matches", m[0]["log"], "full_t*.png"))
        return any(abs(float(re.search(r"full_t([\d.]+)\.png", q).group(1)) - m[0]["t"]) <= 1.5 for q in ps)
    groups = [(sorted(g, key=lambda m: not shot(m)), n) for g, n in groups]
    out, logs = [], set()
    for g, n in groups:
        got = 0
        for m in g:
            if got >= n:
                break
            if m[0]["log"] in logs or m in out:
                continue
            out.append(m); logs.add(m[0]["log"]); got += 1
    for m in moved:          # top up
        if len(out) >= 12:
            break
        if m not in out:
            out.append(m)
    return out[:12]


def sheet(moved, path, mdir):
    from PIL import Image, ImageDraw, ImageFont
    ex = pick12(moved)
    W, H, S = 330, 440, 0.5          # arena 150..810 x 180..1060 at half size
    cap = 92
    top = 30
    img = Image.new("RGB", (4 * W, top + 3 * (H + cap)), (18, 18, 22))
    try:
        font = ImageFont.truetype("/System/Library/Fonts/Supplemental/Arial.ttf", 12)
        bold = ImageFont.truetype("/System/Library/Fonts/Supplemental/Arial Bold.ttf", 13)
    except Exception:
        font = bold = ImageFont.load_default()
    def P(x, y):
        return ((x - 150) * S, (y - 180) * S)
    for i, (b, a) in enumerate(ex):
        ox, oy = (i % 4) * W, top + (i // 4) * (H + cap)
        fr = frames(os.path.join(mdir, b["log"] + ".jsonl"))
        s0 = min(fr, key=lambda s: abs(s["t"] - b["t"]))
        pngs = glob.glob(os.path.join(mdir, b["log"], "full_t*.png"))
        bg, note = None, "no saved frame"
        if pngs:
            best = min(pngs, key=lambda q: abs(float(re.search(r"full_t([\d.]+)\.png", q).group(1)) - b["t"]))
            dt = float(re.search(r"full_t([\d.]+)\.png", best).group(1)) - b["t"]
            if abs(dt) <= 3:
                bg = Image.open(best).convert("RGB").crop((150, 180, 810, 1060)).resize((W, H))
                bg = Image.blend(bg, Image.new("RGB", (W, H), (0, 0, 0)), 0.45)
                note = f"screenshot {dt:+.1f} s"
        tile = bg or Image.new("RGB", (W, H), (34, 40, 34))
        d = ImageDraw.Draw(tile)
        if bg is None:
            d.rectangle([0, (640 - 180) * S - 8, W, (640 - 180) * S + 8], fill=(40, 70, 110))
            for tx, ty in ((289, 903), (674, 903), (289, 330), (674, 330)):
                x, y = P(tx, ty); d.rectangle([x - 26, y - 21, x + 26, y + 21], outline=(150, 150, 150))
        kinds = s0.get("enemyKinds") or [None] * len(s0["enemies"])
        for e, k in zip(s0["enemies"], kinds):
            x, y = P(e["x"], e["y"] + FEET); d.ellipse([x - 5, y - 5, x + 5, y + 5], fill=(230, 60, 60))
            if k: d.text((x + 6, y - 7), k[:10], fill=(255, 150, 150), font=font)
        for m in s0.get("mine", []):
            x, y = P(m["x"], m["y"] + FEET); d.ellipse([x - 4, y - 4, x + 4, y + 4], fill=(70, 140, 255))
        for an in a["anchors"]:
            x, y = P(an[1], an[2]); d.rectangle([x - 7, y - 7, x + 7, y + 7], outline=(255, 220, 60), width=3)
            d.text((x + 9, y - 6), "my " + an[0], fill=(255, 230, 120), font=font)
        bx, by = P(b["x"], b["y"]); ax, ay = P(a["x"], a["y"])
        d.line([bx, by, ax, ay], fill=(200, 200, 200), width=1)
        d.line([bx - 8, by - 8, bx + 8, by + 8], fill=(255, 140, 0), width=4); d.line([bx - 8, by + 8, bx + 8, by - 8], fill=(255, 140, 0), width=4)
        d.ellipse([ax - 9, ay - 9, ax + 9, ay + 9], outline=(60, 230, 110), width=4)
        img.paste(tile, (ox, oy))
        c = ImageDraw.Draw(img)
        mm = b["log"][5:].replace("_", " ")
        import textwrap
        c.text((ox + 6, oy + H + 3), f"{mm}  t {b['t']:.1f}  {b['card']} [{b['rule']}]", fill=(240, 240, 240), font=bold)
        wb = textwrap.wrap("X before: " + b["words"], 50)[:1]
        wa = textwrap.wrap("O after: " + a["words"].replace(" (not the spot of my last drops)", ""), 50)[:2]
        c.text((ox + 6, oy + H + 21), wb[0], fill=(255, 170, 60), font=font)
        for j, w in enumerate(wa):
            c.text((ox + 6, oy + H + 36 + 14 * j), w, fill=(110, 240, 150), font=font)
        db = min((tiles((b["x"], b["y"]), (q[1], q[2])) for q in a["anchors"]), default=None)
        da = min((tiles((a["x"], a["y"]), (q[1], q[2])) for q in a["anchors"]), default=None)
        dist = f"to my troop {db:.1f} -> {da:.1f} tiles   " if db is not None else ""
        c.text((ox + 6, oy + H + 68), dist + f"exposed {'yes' if b['exposed'] else 'no'} -> {'yes' if a['exposed'] else 'no'}", fill=(190, 190, 190), font=font)
        c.text((ox + W - 6 - c.textlength(note, font=font), oy + H - 16), note, fill=(220, 220, 220), font=font)
        c.line([ox + W - 1, oy, ox + W - 1, oy + H + cap], fill=(60, 60, 66))
    ImageDraw.Draw(img).text((8, 7), "support-follow: support drops before (orange X) vs after (green O). Yellow box = my fighting troop (live), red = their troops, blue = my badges. Open-loop replay of the saved matches.", fill=(235, 235, 235), font=bold)
    img.save(path)
    print("sheet:", path)


if __name__ == "__main__":
    main()
