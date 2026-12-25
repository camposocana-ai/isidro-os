// iosayudante pet screen renderer: the parts that are not templates (see gfx.h).
#include "gfx.h"

float sdPoly(float x, float y, const float* xs, const float* ys, int n) {
  float d = (x - xs[0]) * (x - xs[0]) + (y - ys[0]) * (y - ys[0]);
  float s = 1.0f;
  for (int i = 0, j = n - 1; i < n; j = i, i++) {
    float ex = xs[j] - xs[i], ey = ys[j] - ys[i];
    float wx = x - xs[i], wy = y - ys[i];
    float t = clampf((wx * ex + wy * ey) / (ex * ex + ey * ey), 0, 1);
    float bx = wx - ex * t, by = wy - ey * t;
    float dd = bx * bx + by * by; if (dd < d) d = dd;
    bool c1 = y >= ys[i], c2 = y < ys[j], c3 = ex * wy > ey * wx;
    if ((c1 && c2 && c3) || (!c1 && !c2 && !c3)) s = -s;
  }
  return s * sqrtf(d);
}

void Canvas::poly(const float* xs, const float* ys, int n, Col c, float op, float f) {
  Box b{xs[0], ys[0], xs[0], ys[0]};
  for (int i = 1; i < n; i++) { b.x0 = fminf(b.x0, xs[i]); b.y0 = fminf(b.y0, ys[i]); b.x1 = fmaxf(b.x1, xs[i]); b.y1 = fmaxf(b.y1, ys[i]); }
  float X[16], Y[16]; if (n > 16) n = 16;
  for (int i = 0; i < n; i++) { X[i] = xs[i]; Y[i] = ys[i]; }
  fill(b, [&](float x, float y) { return sdPoly(x, y, X, Y, n); }, c, op, f);
}

void Canvas::curve(float ax, float ay, float qx, float qy, float bx, float by, float r0, float r1, Col c, float op, int steps) {
  // one distance function for the whole stroke, so overlapping pieces do not double up at the joins
  float X[33], Y[33], R[33]; if (steps > 32) steps = 32;
  Box b{ax, ay, ax, ay};
  for (int i = 0; i <= steps; i++) {
    float t = (float)i / steps, u = 1 - t;
    X[i] = u * u * ax + 2 * u * t * qx + t * t * bx; Y[i] = u * u * ay + 2 * u * t * qy + t * t * by; R[i] = r0 + (r1 - r0) * t;
    b.x0 = fminf(b.x0, X[i]); b.y0 = fminf(b.y0, Y[i]); b.x1 = fmaxf(b.x1, X[i]); b.y1 = fmaxf(b.y1, Y[i]);
  }
  float pad = fmaxf(r0, r1); b.x0 -= pad; b.y0 -= pad; b.x1 += pad; b.y1 += pad;
  int n = steps;
  fill(b, [&](float x, float y) {
    float d = 1e9f;
    for (int i = 0; i < n; i++) { float e = sdTaper(x, y, X[i], Y[i], X[i + 1], Y[i + 1], R[i], R[i + 1]); if (e < d) d = e; }
    return d; }, c, op);
}

void Canvas::sparkle(float cx, float cy, float r, Col c, float op, float rot) {
  float X[8], Y[8];
  for (int i = 0; i < 8; i++) {
    float a = rot + i * 0.78539816f - 1.5707963f, rr = (i & 1) ? r * 0.26f : r;
    X[i] = cx + cosf(a) * rr; Y[i] = cy + sinf(a) * rr;
  }
  circle(cx, cy, r * 0.9f, c, op * 0.25f, r * 0.9f);
  poly(X, Y, 8, c, op);
}

static inline float sdHeartUnit(float px, float py) {   // tip at (0,0), lobes up to y ~ 1.1 (y up)
  px = fabsf(px);
  if (py + px > 1.0f) { float dx = px - 0.25f, dy = py - 0.75f; return sqrtf(dx * dx + dy * dy) - 0.35355339f; }
  float ax = px, ay = py - 1.0f; float m = 0.5f * fmaxf(px + py, 0.0f); float bx = px - m, by = py - m;
  float d = fminf(ax * ax + ay * ay, bx * bx + by * by);
  return sqrtf(d) * (px - py > 0 ? 1.0f : -1.0f);
}
void Canvas::heart(float cx, float cy, float s, Col c, float op) {   // s = height in pixels, centred on (cx,cy)
  float tipY = cy + s * 0.5f;
  fill(Box{cx - s * 0.62f, cy - s * 0.62f, cx + s * 0.62f, cy + s * 0.55f},
       [=](float x, float y) { return sdHeartUnit((x - cx) / s * 1.1f, (tipY - y) / s * 1.1f) * s / 1.1f; }, c, op);
}

// ---- text ----
static uint32_t nextCp(const char*& s) {
  uint8_t c = (uint8_t)*s++;
  if (c < 0x80) return c;
  if ((c & 0xE0) == 0xC0 && *s) { uint32_t v = ((c & 0x1F) << 6) | ((uint8_t)*s++ & 0x3F); return v; }
  if ((c & 0xF0) == 0xE0 && s[0] && s[1]) { uint32_t v = ((c & 0x0F) << 12) | (((uint8_t)s[0] & 0x3F) << 6) | ((uint8_t)s[1] & 0x3F); s += 2; return v; }
  return '?';
}
static const PetGlyph* findGlyph(const PetFont& f, uint32_t cp) {
  int lo = 0, hi = f.n - 1;
  while (lo <= hi) { int m = (lo + hi) >> 1; if (f.g[m].cp == cp) return &f.g[m]; if (f.g[m].cp < cp) lo = m + 1; else hi = m - 1; }
  return nullptr;
}
int Canvas::textWidth(const PetFont& f, const char* s) const {
  int wsum = 0;
  while (*s) { const PetGlyph* g = findGlyph(f, nextCp(s)); if (!g) g = findGlyph(f, '?'); if (g) wsum += g->adv; }
  return wsum;
}
void Canvas::text(const PetFont& f, float x, float y, const char* s, Col c, Align al, float op) {
  float A = op * alpha; if (A <= 0.003f) return;
  if (al != LEFT) { int tw = textWidth(f, s); x -= al == CENTER ? tw * 0.5f : tw; }
  int bx = (int)lroundf(x + ox), by = (int)lroundf(y + oy);
  int a16 = (int)(A * 256.0f / 15.0f * 16.0f + 0.5f);   // alpha per nibble step, x16
  while (*s) {
    const PetGlyph* g = findGlyph(f, nextCp(s)); if (!g) g = findGlyph(f, '?'); if (!g) continue;
    const uint8_t* bits = f.bits + g->off; int stride = (g->w + 1) / 2;
    int gx = bx + g->xo, gy = by + g->yo;
    for (int yy = 0; yy < g->h; yy++) {
      int py = gy + yy; if (py < clipY0 || py >= clipY1) continue;
      for (int xx = 0; xx < g->w; xx++) {
        int pxl = gx + xx; if (pxl < clipX0 || pxl >= clipX1) continue;
        uint8_t v = bits[yy * stride + (xx >> 1)]; v = (xx & 1) ? (v & 15) : (v >> 4);
        if (!v) continue;
        blend(pxl, py, c, (v * a16) >> 4);
      }
    }
    markRows(gy, gy + g->h);
    bx += g->adv;
  }
}

// ---- output ----
static const uint8_t BAYER[4][4] = {{0, 8, 2, 10}, {12, 4, 14, 6}, {3, 11, 1, 9}, {15, 7, 13, 5}};
void to565(const uint32_t* src, uint16_t* dst, int width, int y, int rows, bool swapBytes) {
  for (int r = 0; r < rows; r++) {
    const uint8_t* row = BAYER[(y + r) & 3];
    const uint32_t* s = src + r * width; uint16_t* d = dst + r * width;
    for (int x = 0; x < width; x++) {
      uint32_t p = s[x]; int t = row[x & 3];
      int R = ((p >> 16) & 255) + (t >> 1), G = ((p >> 8) & 255) + (t >> 2), B = (p & 255) + (t >> 1);
      if (R > 255) R = 255;
      if (G > 255) G = 255;
      if (B > 255) B = 255;
      uint16_t v = (uint16_t)(((R >> 3) << 11) | ((G >> 2) << 5) | (B >> 3));
      d[x] = swapBytes ? (uint16_t)((v >> 8) | (v << 8)) : v;
    }
  }
}
