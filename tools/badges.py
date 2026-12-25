#!/usr/bin/env python3
"""badges.py — look at troop level badges in a composed 964 x 1448 Clash Royale frame (the reference frame that
`cr-eye phonemap` writes, or a 2x iPhone Mirroring capture). Made Dec 19 2026 to label account-c's level 14-15 badges.

  badges.py candidates FRAME.png [--json]        colour blobs in the arena (4 px lattice): class, centre, box, cells,
                                                 mean colour, and whether a tower mask covers it
  badges.py zoom FRAME.png X Y OUT.png [--r 48] [--k 6]
                                                 enlarged crop around (X, Y) with a cross there and ticks every 10 px
  badges.py grid FRAME.png OUT.png               the frame with a labelled 50 px grid, to read positions off it
  badges.py px FRAME.png X Y [--r 3]             the colours around one point

Colour classes (per pixel, RGB 0-255): gold = level-15 shield; pink = enemy health bar (and old red badges);
red = the old enemy-badge rule (Eye.blobs); darkred = candidate level-14 shield; ltblue = my health bar;
blue = the old my-badge rule; purple = candidate other shields.
"""
import sys, json
from PIL import Image, ImageDraw

ARENA = (150, 180, 810, 1060)          # Layout.arena: x0, y0, x1, y1 in reference px
MASK = [(225, 230, 130, 40), (615, 230, 130, 40), (225, 880, 130, 45), (615, 880, 130, 45), (400, 60, 170, 60),
        (400, 1020, 170, 60), (405, 120, 155, 205), (235, 270, 115, 120), (625, 270, 115, 120), (235, 805, 115, 80),
        (625, 805, 115, 80), (415, 895, 135, 125)]   # Layout.blobMask (x, y, w, h)


def masked(x, y):
    return any(a <= x < a + w and b <= y < b + h for a, b, w, h in MASK)


def cls(c):
    r, g, b = c[:3]
    out = []
    if r > 190 and g > 150 and b < 110 and r - b > 110: out.append("gold")
    if r > 200 and g < 110 and 60 < b < 160: out.append("pink")
    if r > 170 and g < 75 and 55 < b < 140: out.append("red")
    if 100 < r <= 200 and g < 60 and b < 90: out.append("darkred")
    if b > 220 and r < 150 and 170 < g < 235: out.append("ltblue")
    if b > 180 and b > r + 80 and 40 < r < 135 and 110 < g < 195: out.append("blue")
    if 110 < r < 230 and b > 150 and g < 100: out.append("purple")
    return out


def candidates(path, step=4):
    im = Image.open(path).convert("RGB"); px = im.load()
    x0, y0, x1, y1 = ARENA
    cols, rows = (x1 - x0) // step, (y1 - y0) // step
    grids = {}
    for j in range(rows):
        for i in range(cols):
            x, y = x0 + i * step, y0 + j * step
            for k in cls(px[x, y]):
                grids.setdefault(k, set()).add((i, j))
    out = []
    for k, cells in grids.items():
        seen = set()
        for c in cells:
            if c in seen: continue
            stack, comp = [c], []; seen.add(c)
            while stack:
                q = stack.pop(); comp.append(q)
                for di, dj in ((1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (-1, -1), (1, -1), (-1, 1), (2, 0), (-2, 0)):
                    n = (q[0] + di, q[1] + dj)
                    if n in cells and n not in seen: seen.add(n); stack.append(n)
            if len(comp) < 2: continue
            xs = [x0 + i * step for i, _ in comp]; ys = [y0 + j * step for _, j in comp]
            cx, cy = sum(xs) // len(xs), sum(ys) // len(ys)
            rgb = [sum(px[x, y][t] for x, y in zip(xs, ys)) // len(xs) for t in range(3)]
            out.append({"class": k, "x": cx, "y": cy, "box": [min(xs), min(ys), max(xs) + step, max(ys) + step],
                        "cells": len(comp), "rgb": "%02x%02x%02x" % tuple(rgb), "masked": masked(cx, cy)})
    out.sort(key=lambda d: (d["y"], d["x"]))
    return out


def zoom(path, x, y, outp, r=48, k=6):
    im = Image.open(path).convert("RGB")
    c = im.crop((x - r, y - r, x + r, y + r)).resize((2 * r * k, 2 * r * k), Image.NEAREST)
    d = ImageDraw.Draw(c); m = r * k
    d.line((m - 12, m, m + 12, m), fill=(255, 0, 255)); d.line((m, m - 12, m, m + 12), fill=(255, 0, 255))
    for t in range(-r, r + 1, 10):
        p = (t + r) * k
        d.line((p, 0, p, 8), fill=(0, 0, 0)); d.line((0, p, 8, p), fill=(0, 0, 0))
        d.text((p + 2, 10), str(x + t), fill=(0, 0, 0)); d.text((10, p + 2), str(y + t), fill=(0, 0, 0))
    c.save(outp)


def grid(path, outp):
    im = Image.open(path).convert("RGB"); d = ImageDraw.Draw(im)
    for x in range(0, im.width, 50):
        d.line((x, 0, x, im.height), fill=(0, 0, 0) if x % 100 else (255, 0, 255))
        d.text((x + 2, 2), str(x), fill=(255, 255, 255))
    for y in range(0, im.height, 50):
        d.line((0, y, im.width, y), fill=(0, 0, 0) if y % 100 else (255, 0, 255))
        d.text((2, y + 2), str(y), fill=(255, 255, 255))
    im.save(outp)


if __name__ == "__main__":
    a = sys.argv[1:]
    if not a or a[0] in ("-h", "--help"): print(__doc__); sys.exit(0)
    opt = lambda n, d: int(a[a.index(n) + 1]) if n in a else d
    if a[0] == "candidates":
        cs = candidates(a[1])
        if "--json" in a: print(json.dumps(cs))
        else:
            for c in cs: print(f'{c["class"]:8} ({c["x"]:3},{c["y"]:4}) box {c["box"]} cells {c["cells"]:3} #{c["rgb"]}{"  masked" if c["masked"] else ""}')
    elif a[0] == "zoom": zoom(a[1], int(a[2]), int(a[3]), a[4], opt("--r", 48), opt("--k", 6)); print("saved", a[4])
    elif a[0] == "grid": grid(a[1], a[2]); print("saved", a[2])
    elif a[0] == "px":
        im = Image.open(a[1]).convert("RGB"); x, y, r = int(a[2]), int(a[3]), opt("--r", 3)
        for yy in range(y - r, y + r + 1):
            print(yy, " ".join("%02x%02x%02x" % im.getpixel((xx, yy)) for xx in range(x - r, x + r + 1)))
    else: print(__doc__); sys.exit(1)
