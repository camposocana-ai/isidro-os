#!/usr/bin/env python3
"""replay-watch.py : exact troop labels and top-player play logs from Clash Royale replays (Dec 20 2026).

Isidro: "wait, we cant only train with our own data, their are other enemies we havent encountered" and
"lets try and watch high level players, so we learn their techniques etc.". Replays (TV Royale, Battle Log) show BOTH
hands. When a card leaves a hand, the units of that card appear on the arena a moment later: the hand change names the
new units exactly, red (top player) and blue (bottom player). WATCHING ONLY: it taps the side menu, TV Royale, Battle
Log, the arena arrows, green "Watch" buttons, the replay's "OK" and the panels' red X. Never Battle, Practice, chests,
shop, deck or settings. Anything unexpected: it stops (and goes home when it knows how).

  replay-watch.py run [--device iphone12] [--count N] [--until 08:00] [--plan top|labels|mixed] [--battlelog N]
        drive the phone: watch replays back to back, record ~6 fps, process each one (in the background), stop on
        ~/Desktop/cr-eye/.replays-stop, at --until, at free disk < 6 GB, or on an unknown screen.
  replay-watch.py process DIR       label + log one recorded replay (DIR from `record`/`run`, frames f<sec>.jpg + meta.json)
  replay-watch.py sheet             contact sheets: 20 random crops per card with the label (data/troops/replay-sheets)
  replay-watch.py report            counts per card, cards never seen in our own matches, timing
  replay-watch.py --selftest        hand reading + pairing on saved replay frames (tests/replay/)

Geometry (iPhone 12 Pro Max, 428 x 926 pt; measured Dec 20 on a TV Royale replay): the replay arena is smaller than in a
battle: 0.6 pt per reference px. Reference frame = the EYE's 964 x 1448 frame. Two maps:
  EYE map (crops, badges; lined up with the bot's own composed frames, so crops look like data/troops/crops):
      x_pt = 0.6 X - 85.8, y_pt = 0.597 Y + 125.1
  NOMINAL map (play spots, Layout / arena-tactics coordinates: lanes x 286 / 676, river y 640):
      x_pt = 0.5996 X - 75.2, y_pt = 0.597 Y + 126.9
Hands (full-resolution px of 1284 x 2778): cards x 172/341/510/679 (157 wide), top y 245, bottom y 2420 (197 tall);
the selected card moves 36 px toward the arena. Elixir bars: row y 205 (top) / 2660 (bottom), fill end x = 135 + 109 e.
Card pictures: data/card-art window (21, 22, 108, 110.4) = the card's inner box (10..147, 10..150).
"""
import sys, os, json, math, time, glob, re, random, subprocess, threading, shutil, hashlib, argparse, urllib.request
from PIL import Image, ImageDraw

CR = os.path.expanduser("~/Desktop/cr-eye")
ART = CR + "/data/card-art/"
ART_X = CR + "/data/card-art-extra/"
ART_API = CR + "/data/card-art-api/"   # Supercell API pictures (285 x 420) of cards and forms the other two lack (Dec 20)   # RoyaleAPI evolutions (-ev1), heroes (-hero, -hero-ev1) and newer cards (Dec 20)
TROOPS = CR + "/data/troops"
LABELS = TROOPS + "/replay-labels.json"
SPELLS = TROOPS + "/replay-spells.json"
CROPS = TROOPS + "/replay-crops"
SEEN = TROOPS + "/replay-seen.json"
UNKNOWN = TROOPS + "/replay-unknown-cards"
REPLAYS = CR + "/matches/replays"
OCR = CR + "/tools/ocr-words"
PAUSE = CR + "/.replays-pause"
STOP = CR + "/.replays-stop"
if os.environ.get("REPLAY_TEST_OUT"):   # tests: write labels, crops and play logs somewhere else
    _o = os.environ["REPLAY_TEST_OUT"]; LABELS, SPELLS, CROPS, REPLAYS = _o + "/labels.json", _o + "/spells.json", _o + "/crops", _o + "/replays"
TMP = os.environ.get("REPLAY_TMP", "/private/tmp/claude-501/s/519588487485/scratchpad/replay-frames")
DEVICES = {"iphone12": {"base": "http://localhost:8792", "size": (428, 926), "udid": "00000000-0000000000000000",
                        "wda": "http://192.168.1.50:8100"}}

# ---------------------------------------------------------------- geometry (full-res px of 1284 x 2778 = 3 px/pt)
FRW = 1284
CARD_X = [172, 341, 510, 679]
CARD_W, CARD_H = 157, 197
HAND_Y = {"top": 245, "bottom": 2420}
NEXT_BOX = {"top": (40, 308, 80, 97), "bottom": (40, 2440, 78, 98)}
BAR_Y = {"top": 205, "bottom": 2660}
SEL_SHIFT = {"top": 1, "bottom": -1}        # the selected card moves toward the arena
FIT = (21, 22, 108, 110.365)                 # card-art window matching the hand card's inner box
LIST_FIT = (29, 21, 106, 93.77)              # card-art window matching a TV / Battle Log deck cell's top part
VW, VH = 24, 26
OCR_BOX = {"timer": (1050, 430, 230, 130), "topKing": (540, 490, 220, 100), "bottomKing": (540, 2280, 220, 100),
           "topLeft": (160, 780, 230, 90), "topRight": (880, 780, 230, 90),
           "bottomLeft": (160, 1950, 230, 90), "bottomRight": (880, 1950, 230, 90)}

def eye_pt(X, Y): return 0.6 * X - 85.8, 0.597 * Y + 125.1
def nominal(xpt, ypt): return (xpt + 75.2) / 0.5996, (ypt - 126.9) / 0.597
def eye_to_nominal(X, Y): return nominal(*eye_pt(X, Y))

ARENA = (150, 180, 660, 880)                 # reference px (Layout.arena)
BLOB_MASK = [(225, 230, 130, 40), (615, 230, 130, 40), (225, 880, 130, 45), (615, 880, 130, 45), (400, 60, 170, 60),
             (400, 1020, 170, 60), (405, 120, 155, 205), (235, 270, 115, 120), (625, 270, 115, 120),
             (235, 805, 115, 80), (625, 805, 115, 80), (415, 895, 135, 125)]
CROP_BOX, BODY_BOX, BODY_SIZE = (-60, -30, 60, 110), (-60, -80, 60, 60), 40

# ---------------------------------------------------------------- cards
DB = {c["key"]: c for c in json.load(open(CR + "/data/cards-db.json"))}
BYNAME = {c["name"]: c for c in DB.values()}
FLIERS = {"minions", "minion-horde", "mega-minion", "bats", "balloon", "baby-dragon", "inferno-dragon", "electro-dragon",
          "skeleton-dragons", "lava-hound", "super-lava-hound", "phoenix", "flying-machine"}
def base_key(key):
    """'knight-hero-ev1' -> 'knight' (evolutions and heroes play like their base card)."""
    return re.sub(r"(-hero)?(-ev1)?$", "", key or "")
X_TYPES = {"void": "Spell", "goblin-curse": "Spell", "vines": "Spell", "heal": "Spell", "warmth": "Spell",
           "goblin-machine": "Troop", "goblinstein": "Troop", "rune-giant": "Troop", "boss-bandit": "Troop", "little-prince": "Troop",
           "berserker": "Troop", "spirit-empress": "Troop", "suspicious-bush": "Troop", "goblin-demolisher": "Troop",
           "royal-chef": "Troop", "dagger-duchess": "Troop", "cannoneer": "Troop", "tower-princess": "Troop",
           "barbarian-launcher": "Building", "rocket-silo": "Building", "wizard-trio": "Troop", "super-hog-rider": "Troop",
           "super-knight": "Troop", "baby-goblins": "Troop", "fire-spirits": "Troop", "goblin-giant": "Troop",
           "ronin": "Troop", "minion-giant": "Troop", "barbarian-king": "Troop"}
NAME_KEY = {}   # card name -> key, for named unknown cards
def db(key):
    if key and key.startswith("?"):
        try:
            u = json.load(open(f"{UNKNOWN}/{key[1:]}.json"))
            if u.get("key"): return db(u["key"])
        except Exception: pass
        return {}
    d = DB.get(key) or DB.get(base_key(key))
    if d: return d
    t = X_TYPES.get(key) or X_TYPES.get(base_key(key))
    return {"type": t, "name": card_name(key)} if t else {}
def flies(key): return bool(db(key).get("air")) or key in FLIERS or base_key(key) in FLIERS

def vec(img):
    d = img.convert("RGB").resize((VW, VH), Image.BILINEAR).getdata()
    v = [c for p in d for c in p]; m = sum(v) / len(v)
    sd = max(math.sqrt(sum((x - m) ** 2 for x in v) / len(v)), 1)
    return [(x - m) / sd for x in v]
def gvec(img):
    """Grey card (not enough elixir): Clash washes part of it lighter, in vertical bands, as the elixir fills; each column
    is normalised on its own so the wash does not matter."""
    d = list(img.convert("L").resize((VW, VH), Image.BILINEAR).getdata()); out = [0.0] * len(d)
    for x in range(VW):
        col = d[x::VW]; m = sum(col) / VH; sd = max(math.sqrt(sum((v - m) ** 2 for v in col) / VH), 4)
        for y in range(VH): out[y * VW + x] = (col[y] - m) / sd
    return out
def dist(a, b): return sum((x - y) * (x - y) for x, y in zip(a, b)) / len(a)
def grey(img): return img.convert("L").convert("RGB")
def sat(img): d = img.resize((16, 16)).getdata(); return sum(max(p) - min(p) for p in d) / 256

_T = {}
def templates(fit=FIT):
    if fit in _T: return _T[fit]
    col, gr = {}, {}
    files = [(d_, f) for d_ in (ART, ART_X, ART_API) if os.path.isdir(d_) for f in sorted(os.listdir(d_))]
    seen_k = set()
    for folder, f in files:
        if not f.endswith(".png"): continue
        k = f[:-4]
        if k in seen_k: continue
        seen_k.add(k); a = Image.open(folder + f).convert("RGBA"); bg = Image.new("RGBA", a.size, (46, 84, 158, 255)); bg.alpha_composite(a)
        W_, H_ = a.size; special = k.endswith("-ev1") or k.endswith("-hero")
        if fit == FIT and (folder != ART or special):
            # the hand shows evolutions and heroes zoomed in; RoyaleAPI and Supercell API pictures have other frames.
            # Windows fitted Dec 20 on named hand pictures (dist 0.01-0.15) and on our 120 base cards (API base 0.26).
            fx, fy, fw = ((0.195, 0.2, 0.6) if folder == ART_X and special else (0.145, 0.23, 0.69) if special else
                          (0.115, 0.205, 0.77) if folder == ART_API else (fit[0] / 150, fit[1] / 180, fit[2] / 150))
            ww = fw * W_; w = bg.convert("RGB").crop((round(fx * W_), round(fy * H_), round(fx * W_ + ww), round(fy * H_ + ww * 110.365 / 108)))
        else:
            w = bg.convert("RGB").crop((fit[0], fit[1], fit[0] + fit[2], fit[1] + fit[3]))
        col[k] = vec(w); gr[k] = gvec(w)
    # cards our 120 pictures lack (new cards, evolutions): learned from replays, named "?u<n>" until someone names them
    for p in glob.glob(UNKNOWN + "/*.json"):
        try: u = json.load(open(p)); col["?" + u["id"]] = u["vec"]; gr["?" + u["id"]] = u["gvec"]
        except Exception: pass   # being written by another worker
    _T[fit] = (col, gr); return _T[fit]

def classify(img, fit=FIT, cands=None):
    """(key, dist, second, grey). A greyed card (not enough elixir) is matched in grey."""
    col, gr = templates(fit)
    g = sat(img) < 35
    v = gvec(img) if g else vec(img); T = gr if g else col
    ks = cands or T.keys()
    r = sorted((dist(v, T[k]), k) for k in ks if k in T)
    classify.second = r[1][0] if len(r) > 1 else 9.0
    return r[0][1], r[0][0], (r[1][1] if len(r) > 1 else None), g

def texture(img):
    """Std of brightness: real card art is busy (> 40), a flat panel is not."""
    g = list(img.convert("L").resize((24, 26)).getdata()); m = sum(g) / len(g)
    return (sum((x - m) ** 2 for x in g) / len(g)) ** 0.5

def learn_unknown(v, img):
    """Store (or find) an unknown card template; returns its key '?u<id>'."""
    os.makedirs(UNKNOWN, exist_ok=True)
    for p in glob.glob(UNKNOWN + "/*.json"):
        try: u = json.load(open(p))
        except Exception: continue
        if dist(v, u["vec"]) < 0.2: return "?" + u["id"]
    uid = "u" + hashlib.sha1(bytes(int(abs(x) * 50) % 256 for x in v)).hexdigest()[:6]
    img.save(f"{UNKNOWN}/{uid}.png")
    tmp = f"{UNKNOWN}/.{uid}.tmp"
    json.dump({"id": uid, "vec": v, "gvec": gvec(img), "name": None,
               "note": "a hand card none of the 120 card pictures match; put its name in 'name'"}, open(tmp, "w"))
    os.replace(tmp, f"{UNKNOWN}/{uid}.json")
    _T.clear(); return "?" + uid

_CANON = {}
def canon(key):
    """A named unknown hand picture -> its card key (tools/replay-name-cards.py), so one card seen under two pictures
    (a zoomed-in hand picture and its usual one) is not read as one card leaving the slot for another (Dec 20)."""
    if not key or not key.startswith("?"): return key
    if key not in _CANON:
        try: k = json.load(open(f"{UNKNOWN}/{key[1:]}.json")).get("key")
        except Exception: k = None
        if not k: return key          # not named yet: ask again next time
        _CANON[key] = k
    return _CANON[key]

def card_name(key):
    if key and key.startswith("?"):
        try:
            n = json.load(open(f"{UNKNOWN}/{key[1:]}.json")).get("name")
            if n: return n
        except Exception: pass
    if key and key in DB: return DB[key]["name"]
    if key and not key.startswith("?"):
        b = base_key(key); n = DB[b]["name"] if b in DB else b.replace("-", " ").title()
        hero, evo = "-hero" in key, key.endswith("-ev1")
        return n + (" (hero evo)" if hero and evo else " (hero)" if hero else " (evo)" if evo else "")
    return key

# ---------------------------------------------------------------- frames
class F:
    """One device frame (any resolution of the 428 x 926 pt screen)."""
    def __init__(self, path=None, img=None, t=0.0):
        self.im = (img or Image.open(path)).convert("RGB"); self.W, self.H = self.im.size; self.k = self.W / FRW
        self.px = self.im.load(); self.t = t; self.path = path
    def crop_fr(self, x, y, w, h):
        k = self.k; return self.im.crop((int(x * k), int(y * k), int((x + w) * k), int((y + h) * k)))
    def rgb_ref(self, X, Y):
        xp, yp = eye_pt(X, Y); s = self.W / 428.0
        xi, yi = int(xp * s), int(yp * s)
        if 0 <= xi < self.W and 0 <= yi < self.H: return self.px[xi, yi]
        return (0, 0, 0)
    def crop_ref(self, x0, y0, x1, y1, out=(120, 140)):
        s = self.W / 428.0; a = eye_pt(x0, y0); b = eye_pt(x1, y1)
        return self.im.crop((int(a[0] * s), int(a[1] * s), int(b[0] * s), int(b[1] * s))).resize(out, Image.BILINEAR)

def slot_img(f, side, i, shift=0):
    x, y = CARD_X[i], HAND_Y[side] + shift
    return f.crop_fr(x + 10, y + 10, 137, 140)

def next_img(f, side):
    x, y, w, h = NEXT_BOX[side]
    return f.crop_fr(x + 5, y + 5, w - 10, h * 0.62)

def elixir(f, side):
    y = BAR_Y[side] * f.k; last = None
    for x in range(int(125 * f.k), int(1245 * f.k), 2):
        c = f.px[x, int(y)]
        if c[0] > 150 and c[2] > 150 and c[1] < 110: last = x
    if last is None: return 0.0
    return round(max(0.0, min(10.0, (last / f.k - 135) / 109)), 1)

class HandReader:
    """Reads 4 cards + the next card per side. A slot is matched again only when its picture changed. With `decks`
    (cards per side, found by a first pass), a slot is matched against that side's 8 cards first (a greyed card, with
    the elixir wash, is far from its picture but still nearest within the deck); unknown cards fall back to all 120."""
    def __init__(self, decks=None): self.last = {}; self.decks = decks or {}
    def match(self, f, side, i):
        deck = self.decks.get(side) or []
        def one(img):
            if deck:
                k, d, _, g = classify(img, cands=deck); sec = classify.second if len(deck) > 1 else 9.0
                if d < (0.9 if g else 0.6) and sec - d >= 0.2: return k, d
                if len(deck) >= 8: return None, d
            k, d, _, _ = classify(img); return (k, d) if d < 0.35 or classify.second - d >= 0.5 and d < 0.6 else (None, d)
        img = slot_img(f, side, i) if i != "next" else next_img(f, side)
        k, d = one(img)
        if (k is None or d > 0.3) and i != "next":   # the selected card sits closer to the arena
            for sh in (12, 24, 36, 48):
                k2, d2 = one(slot_img(f, side, i, SEL_SHIFT[side] * sh))
                if k2 and (k is None or d2 < d): k, d = k2, d2
                if k and d < 0.2: break
        return (k, round(d, 3))
    def read(self, f):
        out = {}
        for side in ("top", "bottom"):
            row = []
            for i in list(range(4)) + ["next"]:
                img = slot_img(f, side, i) if i != "next" else next_img(f, side)
                v = vec(img); key = (side, i)
                lv, ll = self.last.get(key, (None, None))
                if lv is None or dist(v, lv) >= 0.04:
                    ll = self.match(f, side, i); self.last[key] = (v, ll)
                if i == "next": out[side + "Next"] = ll[0]
                else: row.append(ll)
            out[side] = row
        return out

# ---------------------------------------------------------------- troop badges (port of Eye.blobs, red = top, blue = bottom)
def is_red(c): return (c[0] > 170 and c[1] < 75 and 55 < c[2] < 140) or (c[0] > 85 and c[1] < 50 and c[0] > c[2] + 45 and c[0] > 3 * c[1] and c[2] < 110)
def is_blue(c): return c[2] > 180 and c[2] > c[0] + 80 and 40 < c[0] < 135 and 110 < c[1] < 215

STEP = 4
COLS, ROWS = ARENA[2] // STEP, ARENA[3] // STEP
_MASK = None
def lattice_mask():
    global _MASK
    if _MASK is None:
        _MASK = [any(mx <= ARENA[0] + i * STEP < mx + mw and my <= ARENA[1] + j * STEP < my + mh for mx, my, mw, mh in BLOB_MASK)
                 for j in range(ROWS) for i in range(COLS)]
    return _MASK

def blobs(f):
    mask = lattice_mask(); red = [False] * (COLS * ROWS); blu = [False] * (COLS * ROWS)
    s = f.W / 428.0; px = f.px; W, H = f.W, f.H
    xs = [int((0.6 * (ARENA[0] + i * STEP) - 85.8) * s) for i in range(COLS)]
    for j in range(ROWS):
        yi = int((0.597 * (ARENA[1] + j * STEP) + 125.1) * s)
        if not 0 <= yi < H: continue
        base = j * COLS
        for i in range(COLS):
            if mask[base + i]: continue
            xi = xs[i]
            if not 0 <= xi < W: continue
            c = px[xi, yi]
            if is_red(c): red[base + i] = True
            elif is_blue(c): blu[base + i] = True
    return comps(red), comps(blu)

def comps(m):
    seen = [False] * len(m); out = []
    for k in range(len(m)):
        if not m[k] or seen[k]: continue
        stack = [k]; seen[k] = True; cells = []
        i0 = j0 = 10 ** 9; i1 = j1 = 0
        while stack:
            q = stack.pop(); cells.append(q); qi, qj = q % COLS, q // COLS
            i0 = min(i0, qi); i1 = max(i1, qi); j0 = min(j0, qj); j1 = max(j1, qj)
            for di, dj in ((1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (-1, -1), (2, 0), (-2, 0)):
                ni, nj = qi + di, qj + dj
                if 0 <= ni < COLS and 0 <= nj < ROWS:
                    nk = nj * COLS + ni
                    if m[nk] and not seen[nk]: seen[nk] = True; stack.append(nk)
        n, bw, bh = len(cells), i1 - i0 + 1, j1 - j0 + 1
        def centre(cs): return (int(ARENA[0] + sum(c % COLS for c in cs) / len(cs) * STEP), int(ARENA[1] + sum(c // COLS for c in cs) / len(cs) * STEP))
        if n >= 3 and bh >= 3 and bw >= 2 and bh / bw >= 0.5:
            x, y = centre(cells); out.append((x, y, n))
        elif 4 <= bw <= 32 and bh <= 8:
            tail = [c // COLS for c in cells if c % COLS > i0 + 5]
            if not tail or max(tail) - min(tail) <= 2:
                x, y = centre([c for c in cells if c % COLS <= i0 + 5]); out.append((x, y, min(n, 19)))
    return out

def crop_unit(f, x, y, size):
    b = BODY_BOX if size >= BODY_SIZE else CROP_BOX
    return f.crop_ref(x + b[0], y + b[1], x + b[2], y + b[3])

# ---------------------------------------------------------------- OCR
def ocr(path, box=None):
    a = [OCR, path] + ([str(int(v)) for v in box] if box else [])
    try: out = subprocess.run(a, capture_output=True, text=True, timeout=30).stdout
    except Exception: return []
    res = []
    for l in out.splitlines():
        try: res.append(json.loads(l))
        except Exception: pass
    return res

def hp(s, mx=8000):
    t = s.replace("O", "0").replace("o", "0").replace("l", "1").replace("I", "1").replace("S", "5")
    if len([ch for ch in t if not ch.isdigit() and not ch.isspace()]) >= 3: return None
    runs = [int(r) for r in re.findall(r"\d{2,4}(?!\d)", t)]
    if not runs: return None
    v = max(runs, key=lambda r: len(str(r)))
    return v if 20 <= v <= mx else None

def read_numbers(path, W):
    """Tower HP and match clock from one frame (OCR; boxes in full-res px)."""
    k = W / FRW; words = ocr(path); out = {}
    for name, (x, y, w, h) in OCR_BOX.items():
        inside = [wd for wd in words if x * k <= wd[1] + wd[3] / 2 <= (x + w) * k and y * k <= wd[2] + wd[4] / 2 <= (y + h) * k]
        txt = " ".join(wd[0] for wd in inside)
        if name == "timer":
            m = re.search(r"(\d)[:.](\d\d)", txt)
            out["clock"] = f"{m.group(1)}:{m.group(2)}" if m else None
            out["overtime"] = any("over" in wd[0].lower() for wd in words) or None
        else:
            out[name] = hp(txt) if txt else None
    return out

# ---------------------------------------------------------------- processing one replay
def load_frames(d):
    fs = []
    for p in glob.glob(d + "/f*.jpg"):
        m = re.search(r"f(\d+\.\d+)\.jpg$", p)
        if m: fs.append((float(m.group(1)), p))
    return sorted(fs)

def stable_changes(times, labels, need=2):
    """labels: per frame a card key or None. Returns [(t_left, old, new, i_new)]: a stable card replaced by another."""
    out = []; cur = None; cur_last_i = None; i = 0; n = len(labels)
    while i < n:
        k = labels[i]
        if k is not None and all(j < n and labels[j] == k for j in range(i, i + need)):
            if cur is None: cur, cur_last_i = k, i
            elif k != cur:
                out.append((times[cur_last_i + 1] if cur_last_i + 1 < n else times[cur_last_i], cur, k, i)); cur = k
            cur_last_i = i
            while i + 1 < n and labels[i + 1] == k: i += 1; cur_last_i = i
        i += 1
    return out

def clock_near(f, x, y, side):
    """A deploy clock (white face, gold rim, red fill for the top player / light blue for the bottom) under a badge."""
    white = fill = 0
    for Y in range(y - 10, y + 150, 4):
        for X in range(x - 70, x + 71, 4):
            c = f.rgb_ref(X, Y)
            if min(c) > 185 and max(c) - min(c) < 45: white += 1
            elif side == "top" and c[0] > 165 and c[1] < 90 and c[2] < 100 and c[0] - c[1] > 110: fill += 1
            elif side == "bottom" and c[2] > 215 and 165 < c[1] < 235 and c[0] < 160 and c[2] - c[0] > 90: fill += 1
    return white >= 6 and fill >= 3

def find_units(frames, blobcache, side, t0, claimed):
    """New badges of `side` that appear in t0-0.2 .. t0+1.8: [(x, y, size, t, frame_index)] of the first cluster."""
    col = 0 if side == "top" else 1
    before = [b for t, p, i in frames if t0 - 0.8 <= t < t0 - 0.05 for b in blobcache(i)[col]]
    def near(b, pool, r): return any(abs(b[0] - q[0]) < r and abs(b[1] - q[1]) < r for q in pool)
    first = None; units = []
    for t, p, i in frames:
        if t < t0 - 0.2: continue
        if t > t0 + 1.8 or (first is not None and t > first + 0.5): break
        new = [b for b in blobcache(i)[col] if not near(b, before, 45) and not near(b, claimed, 45)]
        if first is not None:
            new = [b for b in new if near(b, units, 130)]
        elif new:
            first = t; anchor = new[0]
            new = [b for b in new if abs(b[0] - anchor[0]) < 150 and abs(b[1] - anchor[1]) < 150]
        for b in new:
            if not any(abs(b[0] - u[0]) < 30 and abs(b[1] - u[1]) < 30 for u in units): units.append((b[0], b[1], b[2], t, i))
        before = before + [b for b in blobcache(i)[col] if b not in new]
    return units

def process(d, quiet=False):
    t_start = time.time()
    meta = json.load(open(d + "/meta.json")) if os.path.exists(d + "/meta.json") else {}
    rid = meta.get("id") or os.path.basename(d.rstrip("/"))
    speed = float(meta.get("speed", 1))
    fr = load_frames(d)
    if len(fr) < 30: return {"id": rid, "error": "too few frames"}
    # game time = wall time x speed
    frames = []; t0w = fr[0][0]
    sat_ = meta.get("speedAt")   # wall s (recording clock) when the x2 button took effect; before it the replay ran at x1
    if sat_ is None: sat_ = t0w if speed != 1 else 0
    for i, (tw, p) in enumerate(fr):
        g = (tw - t0w) if tw < sat_ else (sat_ - t0w) + (tw - sat_) * speed
        frames.append((g, p, i))
    imgs = {}
    def frame(i):
        if i not in imgs:
            if len(imgs) > 60: imgs.pop(next(iter(imgs)))
            imgs[i] = F(frames[i][1], t=frames[i][0])
        return imgs[i]
    bc = {}
    def blobcache(i):
        if i not in bc: bc[i] = blobs(frame(i))
        return bc[i]
    # 1. decks from a first pass over every 3rd frame (sure reads only), then hands + elixir on every frame
    hr0 = HandReader(); cnt = {"top": {}, "bottom": {}}
    for t, p, i in frames[::6]:
        h = hr0.read(frame(i))
        f0 = frame(i)
        for side in ("top", "bottom"):
            for s_, (k, d) in enumerate(h[side]):   # sure, coloured reads only (a greyed hero card can pass for another card)
                if k and d < 0.3 and sat(slot_img(f0, side, s_)) >= 35: cnt[side][k] = cnt[side].get(k, 0) + 1
    # a deck card is read many times (25-180 in a replay); 1-2 sure reads are a passing look-alike (a raised Fireball as Heal Spirit)
    deck0 = {s_: [k for k, n in sorted(c.items(), key=lambda x: -x[1]) if n >= max(4, 0.08 * max(c.values() or [1]))][:8]
             for s_, c in cnt.items()}
    # cards our 120 pictures lack (new cards, evolutions, heroes): a coloured slot picture that nothing matches, seen
    # 4+ times alike, becomes an unknown card "?u<id>" (picture kept in data/troops/replay-unknown-cards to be named)
    for side in ("top", "bottom"):
        if len(deck0[side]) >= 8: continue
        groups = []
        for t, p, i in frames[::6]:
            f = frame(i)
            for s_ in range(4):
                img = slot_img(f, side, s_)
                if sat(img) < 35 or texture(img) < 28: continue   # grey, or a flat colour (card back, slot in motion)
                k, d, _, _ = classify(img, cands=deck0[side] or None)
                if d < 0.5: continue
                k2, d2, _, _ = classify(img)
                if d2 < 0.5: continue
                v = vec(img)
                g = next((g for g in groups if dist(v, g[0]) < 0.3), None)
                if g: g[2] += 1
                else: groups.append([v, img, 1])
        for v, img, n in sorted(groups, key=lambda g: -g[2]):
            if n < 4 or len(deck0[side]) >= 8: continue
            uid = learn_unknown(v, img)
            if uid not in deck0[side]: deck0[side].append(uid)
    hr = HandReader(deck0); hands = []; elix = []; nxt = {"top": [], "bottom": []}
    for t, p, i in frames:
        f = frame(i)
        hands.append(hr.read(f))
        elix.append((elixir(f, "top"), elixir(f, "bottom")))
        for side in ("top", "bottom"): nxt[side].append(hands[-1][side + "Next"])
    # replay screen check: at least half the frames have readable hands
    readable = sum(1 for h in hands if sum(1 for s in ("top", "bottom") for k, _ in h[s] if k) >= 6)
    if readable < len(frames) * 0.3:
        return {"id": rid, "error": f"hands readable on only {readable} of {len(frames)} frames"}
    times = [t for t, _, _ in frames]
    # 2. plays
    plays = []
    for side in ("top", "bottom"):
        for s in range(4):
            labs = [canon(h[side][s][0]) for h in hands]
            for tl, old, new, inew in stable_changes(times, labs):
                plays.append({"t": round(tl, 2), "side": side, "slot": s, "key": old, "next": new})
    plays.sort(key=lambda p: p["t"])
    # deck: every card seen in a hand or as next
    decks = {}
    for side in ("top", "bottom"):
        seen = {}
        for h in hands:
            for k, _ in h[side]:
                k = canon(k)
                if k: seen[k] = seen.get(k, 0) + 1
        for k in nxt[side]:
            k = canon(k)
            if k: seen[k] = seen.get(k, 0) + 1
        decks[side] = sorted([k for k, n in seen.items() if n >= 3], key=lambda k: -seen[k])[:8]
    # 3. pair each play with its units
    labels, spells, logs = [], [], []
    claimed = {"top": [], "bottom": []}
    tracks = []   # {"card","side","x","y","t"} for naming units on the field
    os.makedirs(CROPS, exist_ok=True)
    outd = f"{REPLAYS}/{rid}"; os.makedirs(outd, exist_ok=True)
    tl_ = {}
    def fi_at(t):
        best = min(range(len(times)), key=lambda i: abs(times[i] - t)); return best
    for n, p in enumerate(plays):
        key = p["key"]; side = p["side"]; t = p["t"]; card = db(key)
        kind = (card.get("type") or "Unknown").lower()
        claimed[side] = [c for c in claimed[side] if c[3] > t - 2.5]
        close = [q for q in plays if q is not p and q["side"] == side and abs(q["t"] - t) < 1.0]
        rec = {"t": round(t, 2), "side": side, "card": card_name(key), "key": key, "kind": kind}
        fi = fi_at(t - 0.15); f0 = frame(fi)
        rec["elixirBefore"] = {"top": elix[fi][0], "bottom": elix[fi][1]}
        units = [] if kind == "spell" else find_units(frames, blobcache, side, t, claimed[side])
        spot = None
        if units:
            ux = sum(u[0] for u in units) / len(units); uy = sum(u[1] for u in units) / len(units) + 45   # badge -> feet
            spot = eye_to_nominal(ux, uy)
        rec["units"] = len(units); rec["expected"] = card.get("count") or (1 if kind in ("troop", "building") else 0)
        rec["ambiguous"] = bool(close)
        if spot:
            rec["spot"] = [round(spot[0]), round(spot[1])]
            rec["spotMine"] = [round(962 - spot[0]), round(1280 - spot[1])] if side == "top" else rec["spot"]
        # crops: each unit at first sight, +1.0 s, +2.0 s, following it while nothing else of its colour is close
        if not card.get("type"): rec["expected"] = None; kind = "unknown"
        good = units and not close and key and len(units) <= max(2, (rec["expected"] or 1) * 2 + 1)
        col = 0 if side == "top" else 1
        if units:
            claimed[side] += [(u[0], u[1], u[2], u[3]) for u in units]
        if good and units:
            # the play's own deploy clock must be there: no clock = the new badges may belong to something else
            iu0 = units[0][4]; ux0 = int(sum(u[0] for u in units) / len(units)); uy0 = int(sum(u[1] for u in units) / len(units))
            good = any(clock_near(frame(ii), ux0, uy0, side) for tt, pp, ii in frames if units[0][3] - 0.2 <= tt <= units[0][3] + 0.8)
            rec["clockSeen"] = good
        if good:
            for u in units:
                x, y, size, tu, iu = u; sched = [tu + 0.2, tu + 1.2, tu + 2.4]; got = 0; tt = tu
                for tt, pp, ii in frames:
                    if tt < tu: continue
                    if tt > tu + 2.8 or not sched: break
                    bl = blobcache(ii)[col]
                    if tt > tu:
                        cand = sorted((abs(b[0] - x) + abs(b[1] - y), b) for b in bl if abs(b[0] - x) < 40 and abs(b[1] - y) < 40)
                        if not cand: break
                        x, y, size = cand[0][1]
                    if tt >= sched[0]:
                        sched.pop(0)
                        others = [b for b in bl if (abs(b[0] - x) > 6 or abs(b[1] - y) > 6) and abs(b[0] - x) < 70 and abs(b[1] - y) < 70]
                        mine = [b for b in others if any(abs(b[0] - v[0]) < 60 and abs(b[1] - v[1]) < 60 for v in units)]
                        if len(others) == len(mine) or (rec["expected"] or 1) > 1:
                            name = f"{rid}_{side[0]}_t{tt:06.1f}_x{x}_y{y}.png"
                            crop_unit(frame(ii), x, y, size).save(f"{CROPS}/{name}")
                            labels.append({"file": name, "card": card_name(key), "air": flies(key), "team": "red" if side == "top" else "blue",
                                           "side": side, "count": len(units), "expected": rec["expected"], "replay": rid,
                                           "t": round(tt, 2), "dt": round(tt - t, 2), "x": x, "y": y, "size": size,
                                           "source": meta.get("source"), "arena": meta.get("arena")})
                            got += 1
                tracks.append({"card": card_name(key), "side": side, "x": x, "y": y, "t": tt})
            rec["labelled"] = True
        if kind == "spell" and key:
            sp = spell_spot(frames, frame, side, t)
            if sp:
                X, Y, tt, ii = sp; nm = f"{rid}_{side[0]}_spell_t{tt:06.1f}_x{X}_y{Y}.png"
                frame(ii).crop_ref(X - 80, Y - 80, X + 80, Y + 80, out=(140, 140)).save(f"{CROPS}/{nm}")
                spells.append({"file": nm, "card": card_name(key), "kind": "spell", "side": side, "team": "red" if side == "top" else "blue",
                               "replay": rid, "t": round(tt, 2), "dt": round(tt - t, 2), "x": X, "y": Y, "guess": True,
                               "source": meta.get("source"), "arena": meta.get("arena")})
                s2 = eye_to_nominal(X, Y); rec["spot"] = [round(s2[0]), round(s2[1])]; rec["spotGuess"] = True
                rec["spotMine"] = [round(962 - s2[0]), round(1280 - s2[1])] if side == "top" else rec["spot"]
        # field: the other side's units now (nominal px, mirrored for a top player), named when a labelled unit is near
        other = 1 - (0 if side == "top" else 1); field = []
        for b in blobcache(fi)[other]:
            nm = None
            for tr in tracks:
                if tr["side"] != side and t - tr["t"] < 6 and abs(tr["x"] - b[0]) < 120 and abs(tr["y"] - b[1]) < 160: nm = tr["card"]
            x2, y2 = eye_to_nominal(b[0], b[1] + 45)
            if side == "top": x2, y2 = 962 - x2, 1280 - y2
            field.append({"x": round(x2), "y": round(y2), "size": b[2], "card": nm})
        rec["enemyField"] = field
        logs.append(rec)
    # 4. tower HP + clock at each play (OCR, one frame per play)
    for rec in logs:
        fi = fi_at(rec["t"] - 0.15); nums = read_numbers(frames[fi][1], frame(fi).W)
        rec["clock"] = nums.pop("clock"); rec["overtime"] = nums.pop("overtime")
        top = {"king": nums["topKing"], "left": nums["topLeft"], "right": nums["topRight"]}
        bot = {"king": nums["bottomKing"], "left": nums["bottomLeft"], "right": nums["bottomRight"]}
        rec["towers"] = {"top": top, "bottom": bot}
        # "mine" = the player who made the play, seen from their own side (a top player's left tower is our right)
        if rec["side"] == "top": rec["towersMine"] = {"mine": {"king": top["king"], "left": top["right"], "right": top["left"]},
                                                      "theirs": {"king": bot["king"], "left": bot["right"], "right": bot["left"]}}
        else: rec["towersMine"] = {"mine": bot, "theirs": top}
    with open(outd + "/plays.jsonl", "w") as fh:
        for r in logs: fh.write(json.dumps(r) + "\n")
    # keep up to 3 sample frames for checking
    for j, idx in enumerate([len(frames) // 4, len(frames) // 2, 3 * len(frames) // 4]):
        frame(idx).im.resize((428, 926)).save(f"{outd}/sample-{j + 1}.jpg", quality=70)
    summ = dict(meta)
    summ.update({"id": rid, "frames": len(frames), "seconds": round(times[-1], 1), "plays": len(logs),
                 "playsTop": sum(1 for r in logs if r["side"] == "top"), "playsBottom": sum(1 for r in logs if r["side"] == "bottom"),
                 "decksSeen": {s: [card_name(k) for k in v] for s, v in decks.items()},
                 "labels": len(labels), "spellCrops": len(spells), "processSeconds": round(time.time() - t_start, 1),
                 "unitsFound": sum(1 for r in logs if r.get("units")), "labelledPlays": sum(1 for r in logs if r.get("labelled"))})
    json.dump(summ, open(outd + "/summary.json", "w"), indent=1)
    append_labels(LABELS, labels); append_labels(SPELLS, spells)
    if not quiet: print(f"{rid}: {len(logs)} plays, {len(labels)} crops, {len(spells)} spell crops, {summ['processSeconds']} s")
    return summ

def spell_spot(frames, frame, side, t):
    """Where a spell lands: the lattice cells that change most between just before and 0.4-1.4 s after (guess)."""
    def grid(f):
        g = []
        for Y in range(200, 1040, 16):
            for X in range(170, 800, 16):
                c = f.rgb_ref(X, Y); g.append(c[0] + c[1] + c[2])
        return g
    b = [i for tt, p, i in frames if t - 0.4 <= tt < t - 0.05]
    if not b: return None
    g0 = grid(frame(b[-1])); best = None
    nx = len(range(170, 800, 16))
    for tt, p, i in frames:
        if tt < t + 0.4: continue
        if tt > t + 1.4: break
        g1 = grid(frame(i)); ch = [abs(a - c) > 150 for a, c in zip(g0, g1)]
        # densest 5 x 5 window
        for j0 in range(0, len(ch) // nx - 5, 2):
            for i0 in range(0, nx - 5, 2):
                s = sum(ch[(j0 + dj) * nx + i0 + di] for dj in range(5) for di in range(5))
                if best is None or s > best[0]: best = (s, 170 + (i0 + 2) * 16, 200 + (j0 + 2) * 16, tt, i)
    if not best or best[0] < 10: return None
    return best[1], best[2], best[3], best[4]

def append_labels(path, rows):
    if not rows: return
    lock = path + ".lock"
    for _ in range(50):
        try: os.mkdir(lock); break
        except FileExistsError: time.sleep(0.2)
    try:
        old = json.load(open(path)) if os.path.exists(path) else []
        have = {r["file"] for r in old}
        old += [r for r in rows if r["file"] not in have]
        tmp = path + ".tmp"; json.dump(old, open(tmp, "w"), indent=0); os.replace(tmp, path)
    finally:
        try: os.rmdir(lock)
        except Exception: pass

# ---------------------------------------------------------------- phone
ROUTE_DIR = CR + "/data/replay-route"
ROUTE = json.load(open(ROUTE_DIR + "/route.json"))
_TPL = {n: Image.open(f"{ROUTE_DIR}/{n}.png").convert("RGB") for n in ROUTE["checks"]}

CLASH = "com.supercell.scroll"
class Phone:
    """Taps through the phone server (WDA); screens come from the live MJPEG stream (Stream), never the 2 s /shot."""
    def __init__(self, dev):
        self.d = DEVICES[dev]; self.base = self.d["base"]; self.name = dev
        self.W, self.H = self.d["size"]
        self.stream = Stream(self.mjpeg()); self.stream.start()
        for _ in range(50):
            if self.stream.jpg: break
            time.sleep(0.1)
    def post(self, path, body):
        r = urllib.request.Request(self.base + path, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(r, timeout=15) as fh: return fh.read()
    def get(self, path, timeout=20):
        with urllib.request.urlopen(self.base + path, timeout=timeout) as fh: return fh.read()
    def tap(self, x, y, why=""):
        self.post("/tap", {"x": round(x), "y": round(y)})
    def tapr(self, name, y=None):
        fx, fy = ROUTE["taps"][name]; self.tap(fx * self.W, (y if y is not None else fy * self.H), name)
    def swipe(self, x1, y1, x2, y2, ms=500): self.post("/swipe", {"x1": x1, "y1": y1, "x2": x2, "y2": y2, "ms": ms})
    def drag_hold(self, x, y1, y2, ms=400, hold=250):
        """Drag and hold still before lifting: the list stops where the finger stops (no fling)."""
        self.post("/touch", {"fingers": [[[x, y1, 0], [x, (y1 + y2) / 2, ms / 2], [x, y2, ms], [x, y2, ms + hold]]]})
    def mjpeg(self): return json.loads(self.get("/mjpeg"))["url"]
    def wda(self, m, path, body=None):
        r = urllib.request.Request(self.d["wda"] + path, data=json.dumps(body).encode() if body is not None else None, method=m,
                                   headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(r, timeout=30) as fh: return json.load(fh)
    def clash_front(self):
        """True when Clash Royale is the app in front (WDA activeAppInfo)."""
        try: return self.wda("GET", "/wda/activeAppInfo").get("value", {}).get("bundleId") == CLASH
        except Exception: return True
    def reopen_clash(self):
        """Clash quit (Dec 20 20:40 it closed itself during a replay): bring it back. Opening the app only."""
        sid = self.wda("GET", "/status").get("sessionId")
        self.wda("POST", f"/session/{sid}/wda/apps/activate", {"bundleId": CLASH}); log("Clash was not in front: reopened it")
    def frame(self):
        """The newest stream frame as a PIL image (decoded once per frame)."""
        return self.stream.image()

class Stream(threading.Thread):
    """Reads WDA's MJPEG stream all the time: the newest frame for screen checks; while `rec` is a folder, every frame
    at least `every` s apart is written there as f<seconds>.jpg."""
    def __init__(self, url, every=0.15):
        super().__init__(daemon=True); self.url, self.every = url, every
        self.jpg = None; self.seq = 0; self.rec = None; self.n = 0; self.t0 = 0; self.last = 0; self._img = (None, -1); self.err = None
    def run(self):
        while True:
            try:
                s = urllib.request.urlopen(self.url, timeout=15); buf = b""
                while True:
                    ch = s.read(32768)
                    if not ch: break
                    buf += ch
                    while True:
                        a = buf.find(b"\xff\xd8"); b = buf.find(b"\xff\xd9", a + 2)
                        if a < 0 or b < 0: break
                        jpg, buf = buf[a:b + 2], buf[b + 2:]; now = time.time()
                        self.jpg = jpg; self.seq += 1
                        if self.rec and now - self.last >= self.every:
                            self.last = now; self.n += 1
                            open(os.path.join(self.rec, "f%07.2f.jpg" % (now - self.t0)), "wb").write(jpg)
                    if len(buf) > 4_000_000: buf = buf[-1_000_000:]
            except Exception as ex:
                self.err = str(ex); time.sleep(1)
    def record(self, d):
        os.makedirs(d, exist_ok=True); self.n = 0; self.t0 = time.time(); self.last = 0; self.rec = d
    def stop_record(self): self.rec = None
    def image(self):
        if self._img[1] != self.seq and self.jpg:
            import io
            self._img = (Image.open(io.BytesIO(self.jpg)).convert("RGB"), self.seq)
        return self._img[0]

def check(im, name):
    """Mean abs difference between the live frame's box and the learned template (lower = more alike)."""
    c = ROUTE["checks"][name]; bx = c["box"]; W, H = im.size; t = _TPL[name]
    crop = im.crop((int(bx[0] * W), int(bx[1] * H), int((bx[0] + bx[2]) * W), int((bx[1] + bx[3]) * H))).resize(t.size, Image.BILINEAR)
    a = crop.getdata(); b = t.getdata(); n = 0; s = 0
    for p, q in zip(a, b): s += abs(p[0] - q[0]) + abs(p[1] - q[1]) + abs(p[2] - q[2]); n += 3
    return s / n

def kind_of(im):
    """Which screen: home, menu, tv, battlelog, end, replay or unknown (tiny templates, ~5 ms)."""
    for name in ("end", "tv", "battlelog", "menu", "home", "home2"):   # home2: Battle button with an event bar (Dec 21)
        if name in ROUTE["checks"] and check(im, name) < ROUTE["checks"][name]["max"]: return "home" if name == "home2" else name
    if check(im, "replayTop") < 40 and check(im, "replayBottom") < 40: return "replay"
    return "unknown"

def wait_kind(ph, kinds, timeout=8.0):
    """Poll every new stream frame (~6 a second) until the screen is one of `kinds`. Returns (kind, seconds)."""
    t0 = time.time(); seq = -1; k = "unknown"
    while time.time() - t0 < timeout:
        if ph.stream.seq != seq:
            seq = ph.stream.seq; im = ph.frame()
            if im is not None:
                k = kind_of(im)
                if k in kinds: return k, time.time() - t0
        time.sleep(0.03)
    return k, time.time() - t0

LOGF = None
def log(s):
    line = time.strftime("%H:%M:%S ") + s
    print(line, flush=True)
    if LOGF: open(LOGF, "a").write(line + "\n")

STEPS = []   # (step, seconds from tap to the next screen)
def step(ph, tapname, want, why, y=None, timeout=8.0):
    """One measured route step: tap from the route file, then wait for the next screen. Two tries."""
    for attempt in range(2):
        t0 = time.time(); ph.tapr(tapname, y)
        k, dt = wait_kind(ph, want, timeout)
        STEPS.append((why, round(time.time() - t0, 2), k))
        if k in want: return k
        log(f"step {why}: screen is {k}, not {want} (try {attempt + 1})")
    return None

def snap(ph, path):
    """The newest stream frame saved for OCR (the stream is half the shot's size: 1.5 px per point)."""
    im = ph.frame(); im.save(path, quality=92); return path

def words_live(ph, tag="w"):
    p = snap(ph, f"{TMP}/{ph.name}-{tag}.jpg"); k = ph.frame().size[0] / ph.W
    return [(w[0], w[1] / k, w[2] / k, w[3] / k, w[4] / k) for w in ocr(p)], p

def has(ws, word, y0=0, y1=9999, x0=0, x1=9999):
    w = word.lower()
    return next((x for x in ws if w in x[0].lower().replace(" ", "") and y0 <= x[2] + x[4] / 2 <= y1 and x0 <= x[1] + x[3] / 2 <= x1), None)

def green_buttons(im, W):
    """Green 'Watch' buttons (points): rows of green at x 312-398 inside the list."""
    k = im.size[0] / W; px = im.load(); out = []; run = []
    for ypt in range(270, 790):
        y = int(ypt * k)
        g = sum(1 for xpt in range(312, 398, 4) if (lambda c: c[1] > 120 and c[1] > c[0] + 50 and c[1] > c[2] + 50)(px[int(xpt * k), y]))
        if g >= 8: run.append(ypt)
        elif run:
            if len(run) >= 12: out.append((run[0] + run[-1]) / 2)
            run = []
    return out

def list_entry(im, W, ws, by):
    """One TV / Battle Log entry above a Watch button at y = by (points): names, decks, watched?"""
    ent = [w for w in ws if by - 180 <= w[2] <= by + 25]
    left = [w for w in ent if w[1] + w[3] / 2 < 214 and by - 175 <= w[2] <= by - 150]
    right = [w for w in ent if w[1] + w[3] / 2 > 214 and by - 175 <= w[2] <= by - 150]
    k = im.size[0] / W / 3   # deck cells were measured in px of the 1284-wide shot
    decks = {"left": [], "right": []}
    for side, x0, pitch in ((("left", 88, 136), ("right", 667, 135.5)) if READ_LIST_DECKS else ()):
        cards = []
        for r in range(2):
            for i in range(4):
                X = x0 + pitch * i; Y = by * 3 - 368 + r * 160
                c, d, _, _ = classify(im.crop((int((X + 8) * k), int((Y + 8) * k), int((X + 112) * k), int((Y + 100) * k))), LIST_FIT)
                cards.append(card_name(c) if d < 0.5 else "?")
        decks[side] = cards
    txt = " ".join(w[0] for w in ent).lower()
    score = " ".join(w[0] for w in ent if by - 200 <= w[2] <= by - 175 and 150 < w[1] + w[3] / 2 < 280)
    return {"left": " ".join(w[0] for w in left), "right": " ".join(w[0] for w in right), "decks": decks, "score": score,
            "watched": "watched" in txt, "ago": next((w[0] for w in ent if "ago" in w[0].lower()), None)}

READ_LIST_DECKS = os.environ.get("REPLAY_LIST_DECKS") == "1"   # ~1 s a list: off; the decks come from the replay's own hands
def seen_key(e):
    """Same replay = same two names (OCR case and spacing ignored)."""
    n = lambda x: re.sub(r"[^a-z0-9]", "", (x or "").lower())
    return hashlib.sha1((n(e["left"]) + "|" + n(e["right"]) + "|").encode()).hexdigest()[:12]
def load_seen():
    try: return json.load(open(SEEN))
    except Exception: return {}
def mark_seen(key, info):
    s = load_seen(); s[key] = info; tmp = SEEN + ".tmp"; json.dump(s, open(tmp, "w"), indent=0); os.replace(tmp, SEEN)

def free_gb():
    st = os.statvfs(os.path.expanduser("~")); return st.f_bavail * st.f_frsize / 1e9

def close_x(im, W):
    """A Clash pop-up's red close button (red square, white X in the middle) in the upper right: centre in points, or None."""
    if im is None: return None   # no picture yet (the phone's stream dropped, Dec 21 07:25)
    k = im.size[0] / W; px = im.load(); best = None
    P = lambda x, y: px[int(min(W - 1, max(0, x)) * k), int(y * k)]
    for y in range(90, 560, 3):
        for x in range(330, 422, 3):
            if min(P(x, y)) < 200: continue   # the white X at the centre
            # an X has white arms on its diagonals; a notification badge's "1" (the Pass Royale "1" at (354,183) on the
            # home screen, Dec 21 2026: tapped as a close X, it opened Pass Royale and its Upgrade! buy button) has none
            if sum(1 for dx, dy in ((-5, -5), (5, -5), (-5, 5), (5, 5)) if min(P(x + dx, y + dy)) >= 200) < 3: continue
            red = sum(1 for dx in range(-12, 13, 3) for dy in range(-12, 13, 3)
                      if (lambda q: q[0] > 190 and q[1] < 110 and q[2] < 110 and q[0] - q[1] > 100)(P(x + dx, y + dy)))
            if red >= 18 and (best is None or red > best[0]): best = (red, x, y)
    return (best[1], best[2]) if best else None

def go_home(ph):
    """Recovery: back to the home screen through known buttons only (OK, red X, outside the menu)."""
    for _ in range(5):
        k, _ = wait_kind(ph, ("home", "menu", "tv", "battlelog", "end"), 3)
        if k == "home": return True
        if k in ("tv", "battlelog"): step(ph, "closePanel", ("home",), "close panel")
        elif k == "menu": ph.tap(60, 500, "close menu"); wait_kind(ph, ("home",), 3)
        elif k == "end": step(ph, "endOK", ("home", "tv", "battlelog"), "end OK")
        elif k == "replay": log("go home: a replay is playing, waiting for its end"); wait_kind(ph, ("end",), 300)
        else:
            if not ph.clash_front(): ph.reopen_clash(); wait_kind(ph, ("home",), 40); continue
            im = ph.frame()
            if im is None:   # Dec 21 07:25: the stream stopped, close_x crashed on it and every restart died in 14 s
                log("go home: no picture from the phone's stream, waiting 3 s"); time.sleep(3); continue
            x = close_x(im, ph.W)
            if x: log(f"go home: closing a pop-up with its red X at {x}"); ph.tap(*x, "close pop-up"); time.sleep(1.2); continue
            log(f"go home: unknown screen"); return False
    return False

def open_panel(ph, which):
    """Home -> side menu -> TV Royale / Battle Log (route taps, each confirmed by its template)."""
    k, _ = wait_kind(ph, ("home", "menu", "tv", "battlelog", "end"), 2)
    if k == which: return True
    if k != "home" and k != "menu" and not go_home(ph): return False
    if k != "menu" and not step(ph, "menu", ("menu",), "side menu"): return False
    return bool(step(ph, "menuTV" if which == "tv" else "menuBattleLog", (which,), which))

def arena_title(ws):
    """The TV Royale tab, normalised: 'arena4' for an arena (second line 'Arena 4'), 'masteri' for a league (first line)."""
    l1 = " ".join(w[0] for w in ws if 212 <= w[2] + w[4] / 2 <= 236 and 60 < w[1] + w[3] / 2 < 370)
    l2 = " ".join(w[0] for w in ws if 236 < w[2] + w[4] / 2 <= 256 and 60 < w[1] + w[3] / 2 < 370)
    n = lambda x: re.sub(r"[^a-z0-9]", "", x.lower())
    return n(l2) if n(l2).startswith("arena") else n(l1)

TABS = [f"Arena {i}" for i in range(1, 33)] + ["Master I", "Master II", "Master III", "Champion", "Grand Champion",
                                                "Royal Champion", "Ultimate Champion"]
def norm_tab(x): return re.sub(r"[^a-z0-9]", "", x.lower())

TAB_DIR = CR + "/data/replay-route/tabs"   # banner pictures of each TV tab, learned once by OCR, then matched in ~5 ms
_BAN = {}
def banner(im, W):
    """The tab title banner as a white-text mask (124 x 26): titles differ only in their words."""
    k = im.size[0] / W
    c = im.crop((int(90 * k), int(205 * k), int(338 * k), int(256 * k))).convert("RGB").resize((124, 26), Image.BILINEAR)
    m = Image.new("L", c.size); m.putdata([255 if min(p) > 190 else 0 for p in c.getdata()]); return m
def bdiff(a, b): return sum(1 for x, y in zip(a.getdata(), b.getdata()) if x != y) / (124 * 26)
def banner_tab(im, W):
    """The tab whose stored banner matches (< 4% of pixels differ, and clearly better than the next), else None."""
    if not _BAN and os.path.isdir(TAB_DIR):
        for f in glob.glob(TAB_DIR + "/*.png"): _BAN[os.path.basename(f)[:-4]] = Image.open(f).convert("L")
    b = banner(im, W); r = sorted((bdiff(b, t), k) for k, t in _BAN.items())
    if not r or r[0][0] > 0.04 or (len(r) > 1 and r[1][0] - r[0][0] < 0.03): return None
    return r[0][1]

def tab_now(ph):
    """The current tab: stored banner first (no OCR); OCR of the banner only when it is new, then stored."""
    im = ph.frame(); t0 = time.time()
    while time.time() - t0 < 2.5:   # the banner must hold still (the panel slides and tabs swipe in)
        time.sleep(0.2); im2 = ph.frame()
        if bdiff(banner(im, ph.W), banner(im2, ph.W)) < 0.01: break
        im = im2
    t1 = time.time()
    while time.time() - t1 < 5 and sum(1 for x in banner(im, ph.W).getdata() if x) < 30:   # tab still loading: no title yet
        time.sleep(0.2); im = ph.frame()
    t = banner_tab(im, ph.W)
    if t: return t
    p = f"{TMP}/{ph.name}-tab.jpg"; im.save(p, quality=92); k = im.size[0] / ph.W
    t = arena_title([(w[0], w[1] / k, w[2] / k, w[3] / k, w[4] / k) for w in ocr(p, (0, int(200 * k), im.size[0], int(65 * k)))])
    if t in [norm_tab(n) for n in TABS]:
        os.makedirs(TAB_DIR, exist_ok=True); b = banner(im, ph.W); b.save(f"{TAB_DIR}/{t}.png"); _BAN[t] = b
    return t

def goto_tab(ph, target):
    """Arrow taps the shorter way round the 39 tabs, straight from the route spots; checked by the stored banner."""
    t = norm_tab(target); keys = [norm_tab(n) for n in TABS]
    cur = tab_now(ph)
    for _ in range(8):
        if cur == t: return True
        ci = keys.index(cur) if cur in keys else None; ti = keys.index(t)
        right = True if ci is None else (ti - ci) % len(keys) <= len(keys) // 2
        n = 1 if ci is None else min((ti - ci) % len(keys), (ci - ti) % len(keys))
        for i in range(n):
            ph.tapr("arrowRight" if right else "arrowLeft"); time.sleep(0.3)
        want = keys[(ci + (n if right else -n)) % len(keys)] if ci is not None else None
        t0 = time.time()
        while time.time() - t0 < 1.5:   # wait for the banner to show the expected tab (stream frames, no OCR)
            time.sleep(0.1); cur = banner_tab(ph.frame(), ph.W)
            if cur == want and want: break
        if cur != want: time.sleep(0.3); cur = tab_now(ph)
    return cur == t

def settle(ph, t_max=1.5):
    """Wait until the list stops moving: the Watch buttons sit at the same rows in two frames ~0.1 s apart
    (whole-picture differences never settle: evolution cards shimmer all the time)."""
    t0 = time.time(); a = green_buttons(ph.frame(), ph.W); same = 0
    while time.time() - t0 < t_max:
        time.sleep(0.1); b = green_buttons(ph.frame(), ph.W)
        same = same + 1 if (len(a) == len(b) and all(abs(x - y) < 0.6 for x, y in zip(a, b))) else 0
        if same >= 2: return time.time() - t0   # 3 frames over ~0.2 s with the buttons on the same rows
        a = b
    return t_max

def watched_px(im, W, by):
    """Green 'Watched' text above the score of an entry (pixels; 0 on an unwatched 'VS' entry, ~90 when watched)."""
    k = im.size[0] / W; px = im.load(); n = 0
    for ypt in range(int(by - 172), int(by - 148)):
        for xpt in range(175, 255, 2):
            c = px[int(xpt * k), int(ypt * k)]
            if c[1] > 140 and c[1] > c[0] + 40 and c[1] > c[2] + 40: n += 1
    return n

ENTRY_CACHE = []   # (thumbnail of an entry's name rows, seen key): entries already judged are skipped without OCR
def entry_thumb(im, W, by):
    k = im.size[0] / W
    return im.crop((int(20 * k), int((by - 200) * k), int(408 * k), int((by - 140) * k))).convert("RGB").resize((64, 10), Image.BILINEAR)
def tdiff(a, b): return sum(abs(x - y) for p, q in zip(a.getdata(), b.getdata()) for x, y in zip(p, q)) / (64 * 10 * 3)

PICK_T = []
PICK_SCREENS = 5   # up to 5 screens (~2.4 s each): TV lists hold only ~10 entries a tab, so deeper entries matter
def pick_entry(ph, src):
    """The first unwatched entry on the list (scrolls down up to 6 times). (by, entry, key) or None.
    No OCR for entries the game marks Watched (green text) or that were judged before; one small OCR for a new one."""
    why = []
    global PICK_T
    PICK_T = []; tp0 = time.time()
    for sc in range(PICK_SCREENS):
        k, _ = wait_kind(ph, (src,), 3); PICK_T.append(f"s{sc} kind {time.time() - tp0:.1f}")
        if k != src: why.append(f"screen {k}"); break
        if sc == 0: settle(ph)   # the list slides in after OK (after a swipe, settle already ran)
        im = ph.frame(); path = None; PICK_T.append(f"still {time.time() - tp0:.1f}")
        for by in green_buttons(im, ph.W):
            if by - 175 < 268 or by > 770: why.append(f"{by:.0f}:off"); continue
            if watched_px(im, ph.W, by) > 20: why.append(f"{by:.0f}:watched"); continue
            th = entry_thumb(im, ph.W, by)
            hit = next((key for t, key in ENTRY_CACHE if tdiff(th, t) < 6), None)
            if hit and hit in load_seen(): why.append(f"{by:.0f}:cached"); continue
            time.sleep(0.12)   # the button must still be there (a moving list sent a tap onto a card on Dec 20)
            if not any(abs(b2 - by) < 0.6 for b2 in green_buttons(ph.frame(), ph.W)): why.append(f"{by:.0f}:moved"); settle(ph); break
            # new entry: tap Watch now; its names are read (OCR) from this picture while the replay plays
            path = f"{TMP}/{ph.name}-pick-{int(time.time() * 1000)}.jpg"; im.save(path, quality=92)
            return by, {"lazy": path, "by": by, "thumb": th}, None
        why.append("|")
        if sc < PICK_SCREENS - 1:
            g0 = im.convert("L").resize((60, 130)); ts = time.time(); ph.drag_hold(214, 700, 380); tw = time.time() - ts
            st = settle(ph); STEPS.append(("list swipe", round(tw + st, 2), "tv"))
            PICK_T.append(f"swipe {tw:.1f}+{st:.1f}")
            if sum(abs(x - y) for x, y in zip(g0.getdata(), ph.frame().convert("L").resize((60, 130)).getdata())) / 7800 < 2:
                why.append("end"); break   # the list did not move: its end
    try: ph.frame().save(f"{TMP}/{ph.name}-nolist.jpg")
    except Exception: pass
    log(f"no entry: {' '.join(why)[:300]}")
    return None

SPEEDS = [0.5, 1.0, 2.0, 4.0]   # the button steps x2 -> x4 -> x0.5 -> x1 -> x2 (seen Dec 20); the game keeps the last one
def speed_now(ph):
    """The replay's speed button (x0.5 / x1 / x2 / x4) by OCR of the button, enlarged; None while the controls are hidden."""
    im = ph.frame(); k = im.size[0] / ph.W
    c = im.crop((int(2 * k), int(508 * k), int(52 * k), int(552 * k))).resize((200, 176), Image.BICUBIC)
    p = f"{TMP}/{ph.name}-speed.png"; c.save(p)
    for w in ocr(p):
        t = w[0].strip().lower().replace(" ", "").replace(",", ".").replace("×", "x")
        m = re.match(r"x?(0\.5|[124])$", t)
        if m: return float(m.group(1))
    return None

def set_speed(ph, want, t0):
    """Playback speed only (the button left of the arena: x1 -> x2 -> ...). The controls show for ~3 s after the replay
    starts; a tap while hidden only shows them. Returns (speed read, recording-clock seconds when it took effect)."""
    sp = None; misses = 0
    for _ in range(8):
        sp = speed_now(ph)
        if sp == want: return sp, round(time.time() - t0, 2)
        if sp is None:
            misses += 1
            if misses % 3 != 1: time.sleep(0.3); continue   # one tap shows hidden controls; give it time to appear
        ph.tapr("speed"); time.sleep(0.5)
    log(f"speed: could not set x{want:g} (button reads {sp})"); return sp, round(time.time() - t0, 2)

def watch_one(ph, by, entry, source, arena, devtag, speed=1.0, max_s=480):
    rid = time.strftime("%Y-%m-%d_%H-%M-%S") + f"_{devtag}"
    d = f"{TMP}/{rid}"
    meta = {"id": rid, "source": source, "arena": arena, "device": devtag, "speed": speed, "entry": entry,
            "startedAt": time.strftime("%Y-%m-%d %H:%M:%S")}
    ph.stream.record(d); t0 = time.time()
    fx = ROUTE["taps"]["watchX"][0]; ph.tap(fx * ph.W, by, "Watch")
    k, dt = wait_kind(ph, ("replay",), 20); meta["loadSeconds"] = round(dt, 2); started = k == "replay"
    if started and speed != 1:
        meta["speedSet"], meta["speedAt"] = set_speed(ph, speed, t0)
        if meta["speedSet"] != speed: meta["speed"] = meta["speedSet"] or 1.0
    if entry.get("lazy"):   # the list entry's names, read now that the replay is loading/playing (no OCR on the way in)
        lp = entry["lazy"]; li = Image.open(lp).convert("RGB"); kk = li.size[0] / ph.W; lby = entry["by"]
        ws = [(w[0], w[1] / kk, w[2] / kk, w[3] / kk, w[4] / kk) for w in ocr(lp, (0, int((lby - 205) * kk), li.size[0], int(235 * kk)))]
        th = entry["thumb"]; entry = list_entry(li, ph.W, ws, lby); key = seen_key(entry)
        ENTRY_CACHE.append((th, key)); meta["entry"] = entry; meta["seenKey"] = key
        if key in load_seen(): log(f"note: {entry['left']} vs {entry['right']} was watched before (watching again)")
        mark_seen(key, {"tab": arena, "device": devtag, "at": time.strftime("%Y-%m-%d %H:%M")})
        try: os.remove(lp)
        except OSError: pass
    if started:
        ws, p = words_live(ph, "names")
        meta["names"] = {"top": " ".join(w[0] for w in ws if w[2] < 110 and w[1] > 300),
                         "bottom": " ".join(w[0] for w in ws if 815 < w[2] < 860 and w[1] > 300)}
        t1 = time.time(); seen = time.time()
        while time.time() - t1 < max_s:   # until the end screen; stop when neither replay nor end shows for 15 s
            k, _ = wait_kind(ph, ("end", "replay"), 2)
            if k == "end": break
            if k == "replay": seen = time.time()
            elif time.time() - seen > 15: log(f"replay screen gone for 15 s (screen {k}): stopping this replay"); break
            time.sleep(0.2 if k == "replay" else 0)
    ended = k == "end"
    ph.stream.stop_record()
    meta.update({"wallSeconds": round(time.time() - t0, 1), "ended": ended, "started": started, "frames": ph.stream.n})
    if ended:
        im = ph.frame(); px = im.load(); s = im.size[0] / ph.W
        def crowns(ypt):
            n = 0
            for x in (113, 213, 315):
                if any((lambda c: c[0] > 170 and c[1] > 100 and c[2] < 80)(px[int(x * s), int((ypt + dy) * s)]) for dy in (-12, -6, 0, 6, 12)): n += 1
            return n
        meta["crowns"] = {"top": crowns(245), "bottom": crowns(465)}
        c = meta["crowns"]; meta["winner"] = "top" if c["top"] > c["bottom"] else "bottom" if c["bottom"] > c["top"] else "draw"
    # TV and Battle Log lists show the replay's bottom (blue) player on the left
    meta["players"] = {"bottom": entry.get("left"), "top": entry.get("right")}
    meta["decks"] = {"bottom": entry.get("decks", {}).get("left"), "top": entry.get("decks", {}).get("right")}
    json.dump(meta, open(d + "/meta.json", "w"), indent=1)
    return d, meta

def until_ts(s, extra=0):
    if not s: return None
    hh, mm = map(int, s.split(":")); now = time.localtime()
    u = time.mktime((now.tm_year, now.tm_mon, now.tm_mday, hh, mm, 0, 0, 0, -1))
    return (u + 86400 if u < time.time() else u) + extra

def run(a):
    """The phone loop: capture only. Each finished replay's frames + meta.json get a `ready` mark; `worker` analyses them."""
    global LOGF
    LOGF = a.log
    os.makedirs(TMP, exist_ok=True); os.makedirs(REPLAYS, exist_ok=True)
    ph = Phone(a.device); devtag = a.device; until = until_ts(a.until)
    # the plan (Isidro: "watch high level players"): top leagues 3 in a row each, every 4th near our ~1100 trophies (labels).
    # A tab with nothing new rests 15 min. When every top and near tab rests: other arenas, then the account's Battle Log
    # (at most 1 replay in 10), else wait a minute.
    top = ["Ultimate Champion", "Royal Champion", "Grand Champion", "Champion", "Master III", "Master II", "Master I"]
    near = ["Arena 4", "Arena 5", "Arena 6", "Arena 7"]
    other = [f"Arena {i}" for i in range(8, 33)]
    cycle = []
    for c in range(28):   # 3 top leagues x3, then one near arena x3 (1 replay in 4 near; fewer tab trips)
        cycle += [("tv", top[(3 * c + j) % len(top)]) for j in range(3) for _ in range(3)] + [("tv", near[c % len(near)])] * 3
    rest = {}; ci = 0; n_bl = 0; bl_rest = 0
    done = 0; fails = 0; t_run = time.time(); gaps = []; watch_s = 0.0; end_t = None
    def resting(tab): return time.time() < rest.get(tab, 0)
    def next_source():
        nonlocal ci
        if a.battlelog and n_bl < a.battlelog and done < a.battlelog: return ("battlelog", "Battle Log")
        if time.time() < rest.get("_tv", 0) and (n_bl + 1) * 10 <= done + 10 and time.time() > bl_rest: return ("battlelog", "Battle Log")
        for i in range(len(cycle)):
            src, tab = cycle[(ci + i) % len(cycle)]
            if not resting(tab): ci = (ci + i + 1) % len(cycle); return (src, tab)
        for tab in other:
            if not resting(tab): return ("tv", tab)
        if (n_bl + 1) * 10 <= done + 10 and time.time() > bl_rest: return ("battlelog", "Battle Log")
        return None
    while done < a.count:
        if os.path.exists(STOP): log("stop flag .replays-stop: stopping"); break
        if os.path.exists(PAUSE):   # someone else drives the phone for a moment (tests): wait, don't stop
            log("pause flag .replays-pause: waiting")
            while os.path.exists(PAUSE): time.sleep(2)
            log("pause over"); continue
        if until and time.time() > until: log("time is up"); break
        if done % 20 == 0 and free_gb() < 6: log(f"STOP: free disk {free_gb():.1f} GB < 6 GB"); break
        backlog = glob.glob(TMP + "/*/ready")
        if len(backlog) >= 4: log(f"{len(backlog)} replays wait for the worker (~300 MB of frames each): pausing 30 s"); time.sleep(30); continue
        nxt = next_source()
        if not nxt: log("every tab rests and the Battle Log share is used: waiting 60 s"); time.sleep(60); continue
        src, tab = nxt
        k, _ = wait_kind(ph, ("end", "tv", "battlelog", "home", "menu"), 3)
        if k == "end": k = step(ph, "endOK", ("tv", "battlelog", "home"), "end OK") or "unknown"   # OK goes back to the list
        if k in ("tv", "battlelog") and k != src: k = step(ph, "closePanel", ("home",), "close panel") or "unknown"
        tn = time.time(); ok = k == src or open_panel(ph, src); tp = time.time()
        ok = ok and (src == "battlelog" or goto_tab(ph, tab)); tt = time.time()
        if not ok:
            fails += 1; log(f"could not reach {src} / {tab} (fails in a row {fails})")
            rest[tab] = time.time() + 300
            if fails >= 3 and src == "tv" and (n_bl + 1) * 10 <= done + 10:
                log("TV unreachable 3 times: trying the Battle Log (fallback)"); rest["_tv"] = time.time() + 600
            if fails >= 5: log("STUCK: 5 failures in a row, stopping"); break
            if not go_home(ph): log("STUCK: cannot get home, stopping"); break
            continue
        picked = pick_entry(ph, src); tk = time.time()
        log(f"nav: start screen {k}, panel {tp - tn:.1f} s, tab {tt - tp:.1f} s, pick {tk - tt:.1f} s ({', '.join(PICK_T)})")
        if not picked:
            if src == "battlelog": bl_rest = time.time() + 900
            else: rest[tab] = time.time() + 900
            log(f"no new replay in {tab} (rests 15 min)"); continue
        by, e, key = picked
        if key: mark_seen(key, {"tab": tab, "device": devtag, "at": time.strftime("%Y-%m-%d %H:%M")})
        gap_nav = time.time() - end_t if end_t else None
        # Isidro, Dec 21 2026, "Slow some to x2 (Recommended)": every Nth replay plays at x2 so each troop moves half as far
        # a frame and the unit-follow crops hold on longer; the rest stay at x4 for volume (--slow-every 0 = all at --speed)
        slow = a.slow_every > 0 and a.speed > 2 and done % a.slow_every == a.slow_every - 1
        d, meta = watch_one(ph, by, e, src, tab, devtag, speed=2.0 if slow else a.speed)
        end_t = time.time(); e = meta["entry"]; key = meta.get("seenKey") or key
        gap = (gap_nav + meta.get("loadSeconds", 0)) if gap_nav is not None else None
        meta.update({"seenKey": key, "navSeconds": round(gap_nav, 2) if gap_nav is not None else None,
                     "gapSeconds": round(gap, 2) if gap is not None else None})
        json.dump(meta, open(d + "/meta.json", "w"), indent=1)
        log(f"[{done + 1}] {tab}: {e['left']} vs {e['right']}: {meta['wallSeconds']} s at x{meta.get('speed', 1):g}, {meta['frames']} frames, "
            f"ended {meta['ended']}, crowns {meta.get('crowns')}, nav {meta['navSeconds']} s + load {meta.get('loadSeconds')} s")
        if not meta["started"]:
            fails += 1; log("the replay did not start")
            if fails >= 3 or not go_home(ph): log("STUCK after Watch: stopping"); break
            continue
        fails = 0; done += 1; watch_s += meta["wallSeconds"] - meta.get("loadSeconds", 0)
        if src == "battlelog": n_bl += 1
        if gap is not None: gaps.append(gap)
        open(d + "/ready", "w").write("1")
    tot = time.time() - t_run
    if gaps:
        g = sorted(gaps); log(f"gaps end -> next start: median {g[len(g) // 2]:.1f} s, worst {g[-1]:.1f} s")
    if STEPS:
        from collections import defaultdict
        by = defaultdict(list)
        for w, s_, k in STEPS: by[w].append(s_)
        log("tap -> screen: " + ", ".join(f"{w} median {sorted(v)[len(v) // 2]:.2f} s (n {len(v)})" for w, v in by.items()))
    log(f"run over: {done} replays in {tot / 60:.0f} min; watching {watch_s / max(tot, 1):.0%} of the time")
    return done

def worker(a):
    """Analyses finished replays (oldest first) one at a time, nice; frames deleted after their crops + plays are written."""
    global LOGF
    LOGF = a.log; until = until_ts(a.until, 3 * 3600)   # 3 h past the watcher's end to finish the backlog
    for w in glob.glob(TMP + "/*/working"):   # a worker that was stopped mid-replay: hand its replay back
        try: os.kill(int(open(w).read() or 0), 0)
        except Exception: os.rename(w, os.path.dirname(w) + "/ready")
    while True:
        ready = sorted(glob.glob(TMP + "/*/ready"))
        if not ready:
            if glob.glob(TMP + "/*.watcher-done") and not glob.glob(TMP + "/*/ready") and a.exit_when_done: break
            if until and time.time() > until: break
            time.sleep(10); continue
        d = os.path.dirname(ready[0])
        try: os.rename(ready[0], d + "/working")   # claim it (several workers may run side by side)
        except OSError: continue
        open(d + "/working", "w").write(str(os.getpid()))
        try:
            s = process(d, quiet=True)
            log(f"worker {os.path.basename(d)}: " + (s.get("error") or f"{s['plays']} plays, {s['labels']} crops, {s['spellCrops']} spell crops, {s['processSeconds']} s"))
            kept = getattr(worker, "kept", 0)
            try:
                n = write_md()
                if n % 10 == 0: sheet()
            except Exception as ex: log(f"worker: doc/sheet failed: {ex}")
            if not s.get("error") and kept >= a.keep_first:
                for p in glob.glob(d + "/f*.jpg"): os.remove(p)   # our own temporary frames (3 samples kept in matches/replays)
            elif not s.get("error"): worker.kept = kept + 1; log(f"  frames kept for checking: {d}")
            else: open(d + "/failed", "w").write(s["error"])
        except Exception as ex:
            import traceback; log(f"worker {d}: CRASH {ex}"); open(d + "/failed", "w").write(traceback.format_exc())
        try: os.remove(d + "/working")
        except OSError: pass

# ---------------------------------------------------------------- reports
def our_cards():
    """Cards named in our own matches (enemy decks in results.jsonl + labels.json)."""
    s = set()
    try:
        for l in open(CR + "/matches/results.jsonl"):
            try: r = json.loads(l)
            except Exception: continue
            s |= set((r.get("enemyCards") or {}).keys()); s |= set(r.get("deck") or [])
    except Exception: pass
    try: s |= {x["card"] for x in json.load(open(TROOPS + "/labels.json"))}
    except Exception: pass
    return s

def report(write=None):
    L = json.load(open(LABELS)) if os.path.exists(LABELS) else []
    S = json.load(open(SPELLS)) if os.path.exists(SPELLS) else []
    from collections import Counter
    c = Counter(x["card"] for x in L); cr = Counter(x["card"] for x in L if x["team"] == "red")
    reps = sorted(glob.glob(REPLAYS + "/*/summary.json")); sums = [json.load(open(p)) for p in reps]
    ours = our_cards(); new = sorted(k for k in c if k not in ours)
    lines = [f"# Replay labels ({time.strftime('%Y-%m-%d %H:%M')})", "",
             f"- replays processed: {len(sums)} ({sum(1 for s in sums if s.get('source') == 'battlelog')} Battle Log, "
             f"{sum(1 for s in sums if s.get('arena') and 'arena' in str(s.get('arena')).lower())} TV arenas, "
             f"{sum(1 for s in sums if s.get('arena') and 'arena' not in str(s.get('arena')).lower() and s.get('source') == 'tv')} TV ranked)",
             f"- plays logged: {sum(s.get('plays', 0) for s in sums)}; labelled plays: {sum(s.get('labelledPlays', 0) for s in sums)}",
             f"- troop crops: {len(L)} ({sum(cr.values())} red / {len(L) - sum(cr.values())} blue); spell crops: {len(S)}",
             f"- cards with crops: {len(c)}; never seen in our own matches: {len(new)}",
             f"- replay length (game s): median {sorted(s.get('seconds', 0) for s in sums)[len(sums) // 2] if sums else 0}; "
             f"wall per replay (s): median {sorted(s.get('wallSeconds', 0) for s in sums)[len(sums) // 2] if sums else 0}",
             "", "| card | crops | red | blue | new to us |", "|---|---:|---:|---:|---|"]
    for k, n in c.most_common(): lines.append(f"| {k} | {n} | {cr[k]} | {n - cr[k]} | {'yes' if k in new else ''} |")
    txt = "\n".join(lines)
    if write: open(write, "w").write(txt + "\n")
    return txt, c, new, sums

def sheet():
    L = json.load(open(LABELS)); out = TROOPS + "/replay-sheets"; os.makedirs(out, exist_ok=True)
    by = {}
    for x in L: by.setdefault(x["card"], []).append(x)
    paths = []
    for card, xs in sorted(by.items()):
        random.seed(card); pick = random.sample(xs, min(20, len(xs)))
        sh = Image.new("RGB", (5 * 124, 4 * 160), (20, 20, 20)); d = ImageDraw.Draw(sh)
        for k, x in enumerate(pick):
            try: c = Image.open(f"{CROPS}/{x['file']}")
            except Exception: continue
            X, Y = (k % 5) * 124 + 2, (k // 5) * 160 + 16
            sh.paste(c, (X, Y)); d.text((X + 2, Y - 14), f"{card[:14]} {x['team'][0]}{x['dt']:.1f}", fill=(255, 255, 0))
        p = f"{out}/{re.sub(r'[^A-Za-z0-9]+', '-', card)}.png"; sh.save(p); paths.append(p)
    return paths

MD = TROOPS + "/REPLAY-LABELS.md"
DOC = """
## For the troop-model agent

- `data/troops/replay-labels.json`: one entry per crop, same keys as labels.json (`file`, `card`, `air`) plus `team`
  (red = top player = how the bot sees enemies; blue = bottom player, seen from behind), `side`, `count` (badges found
  for the play), `expected` (units the card makes), `replay`, `t`, `dt` (seconds after the card left the hand: ~0.2 = at
  sight, with the deploy clock, like the bot's own first look; ~1.2 / ~2.4 = walking), `x`, `y` (badge, EYE reference px),
  `size`, `source` (tv / battlelog), `arena` (TV tab: 'Arena 4' near our trophies, a league name = top players).
- Crops: `data/troops/replay-crops/<file>`, 120 x 140, cut exactly like TroopID / troop-crops.py (badge box
  x-60..x+60, y-30..y+110; body box for big blobs) from frames mapped to the EYE's 964 x 1448 reference frame.
- A crop is written only when the play's own deploy clock is seen under the new badges, no other card of that side was
  played within 1 s, and (single-unit cards) no other badge of that colour is within 70 px.
- Cards none of our 120 card pictures match (new cards, evolutions, heroes) are `?u<id>`; their hand picture is
  `data/troops/replay-unknown-cards/<id>.png`. Write the name into `<id>.json` (`name`) and every label/log reads it.
- Spells: `data/troops/replay-spells.json` (crop 160 x 160 ref px around the guessed landing spot, `guess: true`).
- Contact sheets (20 random crops per card, label on each): `data/troops/replay-sheets/<card>.png`.

## Play logs (technique mining)

`matches/replays/<id>/plays.jsonl`, one line per card played:
`t` (game s from the replay start), `clock` (match clock read on screen, `overtime`), `side` (top/bottom), `card`, `key`,
`kind` (troop/spell/building/unknown), `spot` [x, y] in Layout / arena-tactics px (lanes x 286/676, river y 640;
from the new badges, +45 px to the feet; spells: guessed), `spotMine` (the same, turned 180 degrees for a top player so
every spot reads as 'my side at the bottom'), `elixirBefore` {top, bottom} (both bars read on screen), `enemyField`
(the other player's badges: x, y in the player's own view, size, card when a labelled unit is near), `towers` {top,
bottom: king/left/right HP read on screen; null = not read or full}, `towersMine` {mine, theirs} (left/right from the
player's own view), `units`, `expected`, `ambiguous`, `clockSeen`, `labelled`.
`summary.json`: `source`, `arena`, `players` {top, bottom}, `names`, `decksSeen` {top, bottom} (cards seen in hands),
`crowns`, `winner`, `seconds`, `plays`, `wallSeconds`, `loadSeconds`, `navSeconds`, `gapSeconds`, `speed` (replay
playback x1 / x2 / x4; the night runs x4 since Dec 20 21:04: ~1.4 frames per game second instead of 5.3 at x1),
`speedAt` (recording seconds when that speed took effect; game time = recording time x speed after it).
Top-player technique logs: filter `source == 'tv'` and `arena` a league (Master I .. Ultimate Champion).
"""

def write_md():
    txt, c, new, sums = report()
    n = len(sums)
    head = (f"# BATCH 1 READY ({n} replays)\n\n" if n >= 50 else f"# Replay labels: {n} replays so far (batch 1 at 50)\n\n")
    open(MD, "w").write(head + txt.split("\n", 1)[1] + "\n" + DOC)
    return n

# ---------------------------------------------------------------- self-test
def selftest():
    td = CR + "/tests/replay"; ok = True
    exp = json.load(open(td + "/expected.json"))
    for name, want in exp["hands"].items():
        f = F(td + "/" + name); h = HandReader(None if want.get("nodeck") else exp["decks"]).read(f)
        got = {s: [card_name(k) for k, _ in h[s]] for s in ("top", "bottom")}
        good = all(got[s][i] == want[s][i] for s in ("top", "bottom") for i in range(4) if want[s][i])
        print(("ok  " if good else "BAD ") + f"hands {name}: {got}"); ok &= good
        for s in ("top", "bottom"):
            if s + "Elixir" in want:
                e = elixir(f, s); g = abs(e - want[s + "Elixir"]) <= 0.6
                print(("ok  " if g else "BAD ") + f"elixir {name} {s}: {e} (want ~{want[s + 'Elixir']})"); ok &= g
    # pairing: a stable change in a slot is one play
    t = [i * 0.2 for i in range(10)]
    ch = stable_changes(t, ["giant", "giant", "giant", None, None, "arrows", "arrows", "arrows", "arrows", "arrows"])
    g = len(ch) == 1 and ch[0][1:3] == ("giant", "arrows") and abs(ch[0][0] - 0.6) < 1e-6
    print(("ok  " if g else "BAD ") + f"stable change: {ch}"); ok &= g
    ch = stable_changes(t, ["giant", "giant", "knight", "giant", "giant", "giant", "giant", "giant", "giant", "giant"])
    g = ch == []; print(("ok  " if g else "BAD ") + f"one-frame flicker is not a play: {ch}"); ok &= g
    # units: frames saved around a known play
    if "units" in exp:
        u = exp["units"]; fs = [(float(re.search(r"f(\d+\.\d+)", p).group(1)), p) for p in sorted(glob.glob(td + "/" + u["glob"]))]
        frames = [(tw - fs[0][0], p, i) for i, (tw, p) in enumerate(fs)]
        cache = {}
        def bc(i):
            if i not in cache: cache[i] = blobs(F(frames[i][1]))
            return cache[i]
        units = find_units(frames, bc, u["side"], u["t"], [])
        g = len(units) >= u["min"] and all(abs(x[0] - u["near"][0]) < 160 and abs(x[1] - u["near"][1]) < 200 for x in units)
        print(("ok  " if g else "BAD ") + f"units for {u['card']} ({u['side']}): {[(x[0], x[1], x[2], round(x[3], 2)) for x in units]}"); ok &= g
    # close_x: a red square with a white X is a close button; a red round badge with a white "1" is not
    from PIL import ImageDraw
    for shape, want in (("x", True), ("1", False)):
        im = Image.new("RGB", (428, 926), (40, 60, 90)); d = ImageDraw.Draw(im)
        if shape == "x":
            d.rectangle((354, 168, 384, 198), fill=(220, 40, 40)); d.line((361, 175, 377, 191), fill=(255, 255, 255), width=4); d.line((377, 175, 361, 191), fill=(255, 255, 255), width=4)
        else:
            d.ellipse((342, 171, 366, 195), fill=(220, 40, 40)); d.line((354, 176, 354, 190), fill=(255, 255, 255), width=4)
        got = close_x(im, 428); g = (got is not None) == want
        print(("ok  " if g else "BAD ") + f"close_x on a {'close X' if want else 'badge 1'}: {got}"); ok &= g
    g = close_x(None, 428) is None   # no picture (the stream dropped): no crash, no button
    print(("ok  " if g else "BAD ") + "close_x with no picture: None"); ok &= g
    print("replay-watch self-test", "OK" if ok else "FAILED"); return ok

if __name__ == "__main__":
    if "--selftest" in sys.argv: sys.exit(0 if selftest() else 1)
    ap = argparse.ArgumentParser(); ap.add_argument("cmd"); ap.add_argument("dir", nargs="?")
    ap.add_argument("--device", default="iphone12"); ap.add_argument("--count", type=int, default=30)
    ap.add_argument("--until"); ap.add_argument("--battlelog", type=int, default=0); ap.add_argument("--speed", type=float, default=1.0)
    ap.add_argument("--slow-every", dest="slow_every", type=int, default=int(os.environ.get("SLOW_EVERY", "4")))
    ap.add_argument("--log"); ap.add_argument("--cleanup", action="store_true"); ap.add_argument("--write"); ap.add_argument("--exit-when-done", dest="exit_when_done", action="store_true")
    ap.add_argument("--keep-first", dest="keep_first", type=int, default=0)
    a = ap.parse_args()
    if a.cmd == "process":
        s = process(a.dir)
        if a.cleanup and not s.get("error"):
            for p in glob.glob(a.dir + "/f*.jpg"): os.remove(p)   # our own temporary frames (samples are kept in matches/replays)
    elif a.cmd == "run": run(a)
    elif a.cmd == "worker": worker(a)
    elif a.cmd == "sheet": print("\n".join(sheet()))
    elif a.cmd == "report": print(report(a.write)[0])
    else: print(__doc__)
