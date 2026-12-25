// iosayudante pet screen renderer: the parts that are not templates (see gfx.h).
#include "gfx.h"
#include <stdlib.h>
#include <string.h>
#if defined(ESP_PLATFORM)
#include "esp_heap_caps.h"
static void* bigAlloc(size_t n) { void* p = heap_caps_malloc(n, MALLOC_CAP_SPIRAM); return p ? p : malloc(n); }   // sprites live in the big slow memory
#else
static void* bigAlloc(size_t n) { return malloc(n); }
#endif

void* gfx_bigAlloc(unsigned long n) { return bigAlloc(n); }

// ---- sprites ----
bool Sprite::reserve(int W, int H) {
  ok = false;
  // (a slot that held a big picture gives the surplus back when a small one moves in: Dec 24 2026, the board ran out)
  if (W * H > cap || cap > 2 * W * H + 8192) { free(px); px = (uint32_t*)bigAlloc((size_t)W * H * 4); cap = px ? W * H : 0; }
  if (!px) return false;
  w = W; h = H; memset(px, 0, (size_t)W * H * 4); return true;
}
void Sprite::release() { free(px); px = nullptr; cap = 0; w = h = 0; ok = false; }
void Sprite::bound() {
  bx0 = w; by0 = h; bx1 = by1 = 0;
  for (int y = 0; y < h; y++) { const uint32_t* r = px + y * w; int a = 0, b = w;
    while (a < w && !r[a]) a++;
    if (a == w) continue;
    while (!r[b - 1]) b--;
    if (a < bx0) bx0 = a;
    if (b > bx1) bx1 = b;
    if (y < by0) by0 = y;
    by1 = y + 1; }
  if (bx1 <= bx0) { bx0 = by0 = bx1 = by1 = 0; return; }
  // blit reads one pixel past each side; the picture is made with a margin, this only makes sure of it
  if (bx0 < 1) bx0 = 1;
  if (by0 < 1) by0 = 1;
  if (bx1 > w - 1) bx1 = w - 1;
  if (by1 > h - 1) by1 = h - 1;
}

// Each canvas pixel looks up where it falls in the sprite (16.16 fixed point, worked out afresh for every row so a
// row's pixels do not depend on which rows are drawn) and mixes the four sprite pixels around that spot.
void Canvas::blit(const Sprite& s, const Aff& m, float op) {
  if (!s.ok || !s.px || s.bx1 <= s.bx0) return;
  float A = op * alpha; if (A <= 0.003f) return;
  const int opq = A >= 0.998f ? 256 : (int)(A * 256.0f + 0.5f);
  const float k = 1.0f / s.rs, a = m.a * k, b = m.b * k, cc = m.c * k, d = m.d * k;       // canvas pixels per sprite pixel
  const float tx = m.tx + ox - (a * s.ax + cc * s.ay), ty = m.ty + oy - (b * s.ax + d * s.ay);   // where sprite (0,0) lands
  // A picture that is neither stretched nor turned and lands on whole pixels (the frosted panel, a button, a sign):
  // each pixel on the screen is one pixel of the picture, so there are no four neighbours to mix. Same result, far less
  // work (Dec 25 2026: the panel behind the settings page was about 150 ms of a 200 ms redraw on the board).
  if (opq == 256 && a == 1.0f && d == 1.0f && b == 0.0f && cc == 0.0f && tx == floorf(tx) && ty == floorf(ty)) {
    const int ix = (int)tx, iy = (int)ty;
    int fx0 = s.bx0 + ix, fx1 = s.bx1 + ix, fy0 = s.by0 + iy, fy1 = s.by1 + iy;
    if (fx0 < clipX0) fx0 = clipX0;
    if (fy0 < clipY0) fy0 = clipY0;
    if (fx1 > clipX1) fx1 = clipX1;
    if (fy1 > clipY1) fy1 = clipY1;
    if (fx0 >= fx1 || fy0 >= fy1) return;
    const uint32_t M = 0x00FF00FFu;
    for (int y = fy0; y < fy1; y++) {
      const uint32_t* t = s.px + (y - iy) * s.w + (fx0 - ix); uint32_t* drow = px + y * w;
      for (int x = fx0; x < fx1; x++) {
        const uint32_t p = *t++, al = p >> 24; if (!al) continue;
        const uint32_t inv = 256 - al - (al >> 7), dp = drow[x];
        drow[x] = ((p & M) + ((((dp & M) * inv) >> 8) & M)) | (((p >> 8 & 0xFF) + ((((dp >> 8) & 0xFF) * inv) >> 8)) << 8);
      }
    }
    markBox(fx0, fy0, fx1, fy1);
    return;
  }
  const float det = a * d - b * cc; if (fabsf(det) < 1e-5f) return;
  const float idet = 1.0f / det, ia = d * idet, ib = -b * idet, ic = -cc * idet, id = a * idet;
  float X0 = 1e9f, Y0 = 1e9f, X1 = -1e9f, Y1 = -1e9f;
  for (int i = 0; i < 4; i++) { float u = (i & 1) ? s.bx1 + 1 : s.bx0 - 1, v = (i & 2) ? s.by1 + 1 : s.by0 - 1;
    float x = a * u + cc * v + tx, y = b * u + d * v + ty; X0 = mnf(X0, x); X1 = mxf(X1, x); Y0 = mnf(Y0, y); Y1 = mxf(Y1, y); }
  int x0 = (int)floorf(X0), y0 = (int)floorf(Y0), x1 = (int)ceilf(X1) + 1, y1 = (int)ceilf(Y1) + 1;
  if (x0 < clipX0) x0 = clipX0;
  if (y0 < clipY0) y0 = clipY0;
  if (x1 > clipX1) x1 = clipX1;
  if (y1 > clipY1) y1 = clipY1;
  if (x0 >= x1 || y0 >= y1) return;
  const int32_t dux = (int32_t)lroundf(ia * 65536.0f), dvx = (int32_t)lroundf(ib * 65536.0f);
  const uint32_t ulo = (uint32_t)(s.bx0 - 1), urange = (uint32_t)(s.bx1 - s.bx0 + 1), vlo = (uint32_t)(s.by0 - 1), vrange = (uint32_t)(s.by1 - s.by0 + 1);
  const uint32_t M = 0x00FF00FFu; const int sw = s.w;
  for (int y = y0; y < y1; y++) {
    const float fx = x0 + 0.5f - tx, fy = y + 0.5f - ty;
    const float su = ia * fx + ic * fy - 0.5f, sv = ib * fx + id * fy - 0.5f;   // sprite spot of this row's first pixel
    // the stretch of this row that can fall inside the sprite's box
    int xa = x0, xb = x1;
    { float lo = 0, hi = (float)(x1 - x0);
      const float us[2] = {su, sv}, ds[2] = {ia, ib}, mn[2] = {(float)s.bx0 - 1.5f, (float)s.by0 - 1.5f}, mx[2] = {(float)s.bx1 + 0.5f, (float)s.by1 + 0.5f};
      for (int i = 0; i < 2 && lo < hi; i++) {
        if (fabsf(ds[i]) < 1e-6f) { if (us[i] < mn[i] || us[i] > mx[i]) hi = lo; continue; }
        float inv = 1.0f / ds[i], t0 = (mn[i] - us[i]) * inv, t1 = (mx[i] - us[i]) * inv; if (t0 > t1) { float t = t0; t0 = t1; t1 = t; }
        if (t0 > lo) lo = t0;
        if (t1 < hi) hi = t1;
      }
      if (lo >= hi) continue;
      xa = x0 + (int)floorf(lo); xb = x0 + (int)ceilf(hi) + 1; if (xb > x1) xb = x1; }
    int32_t u = (int32_t)lroundf((su + (xa - x0) * ia) * 65536.0f), v = (int32_t)lroundf((sv + (xa - x0) * ib) * 65536.0f);
    uint32_t* drow = px + y * w;
    for (int x = xa; x < xb; x++, u += dux, v += dvx) {
      const int iu = u >> 16, iv = v >> 16;
      if ((uint32_t)iu - ulo >= urange || (uint32_t)iv - vlo >= vrange) continue;
      const uint32_t* t = s.px + iv * sw + iu;
      const uint32_t p00 = t[0], p10 = t[1], p01 = t[sw], p11 = t[sw + 1];
      if (!(p00 | p10 | p01 | p11)) continue;
      const uint32_t fu = (u >> 8) & 255, fv = (v >> 8) & 255, w11 = fu * fv >> 8, w10 = fu - w11, w01 = fv - w11, w00 = 256 - fu - fv + w11;
      uint32_t rb = (((p00 & M) * w00 + (p10 & M) * w10 + (p01 & M) * w01 + (p11 & M) * w11) >> 8) & M;
      uint32_t ag = ((((p00 >> 8) & M) * w00 + ((p10 >> 8) & M) * w10 + ((p01 >> 8) & M) * w01 + ((p11 >> 8) & M) * w11) >> 8) & M;
      if (opq < 256) { rb = ((rb * opq) >> 8) & M; ag = ((ag * opq) >> 8) & M; }
      const uint32_t al = ag >> 16; if (!al) continue;
      const uint32_t inv = 256 - al - (al >> 7), dp = drow[x];
      drow[x] = (rb + ((((dp & M) * inv) >> 8) & M)) | (((ag & 0xFF) + ((((dp >> 8) & 0xFF) * inv) >> 8)) << 8);
    }
  }
  markBox(x0, y0, x1, y1);
}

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
  return s * sqf(d);
}

float sdPolyI(float x, float y, const float* xs, const float* ys, const float* inv, int n) {
  float d = (x - xs[0]) * (x - xs[0]) + (y - ys[0]) * (y - ys[0]);
  float s = 1.0f;
  for (int i = 0, j = n - 1; i < n; j = i, i++) {
    float ex = xs[j] - xs[i], ey = ys[j] - ys[i];
    float wx = x - xs[i], wy = y - ys[i];
    float t = clampf((wx * ex + wy * ey) * inv[i], 0, 1);
    float bx = wx - ex * t, by = wy - ey * t;
    float dd = bx * bx + by * by; if (dd < d) d = dd;
    bool c1 = y >= ys[i], c2 = y < ys[j], c3 = ex * wy > ey * wx;
    if ((c1 && c2 && c3) || (!c1 && !c2 && !c3)) s = -s;
  }
  return s * sqf(d);
}

void Canvas::poly(const float* xs, const float* ys, int n, Col c, float op, float f) {
  Box b{xs[0], ys[0], xs[0], ys[0]};
  for (int i = 1; i < n; i++) { b.x0 = mnf(b.x0, xs[i]); b.y0 = mnf(b.y0, ys[i]); b.x1 = mxf(b.x1, xs[i]); b.y1 = mxf(b.y1, ys[i]); }
  float X[16], Y[16], I[16]; if (n > 16) n = 16;
  for (int i = 0; i < n; i++) { X[i] = xs[i]; Y[i] = ys[i]; }
  for (int i = 0, j = n - 1; i < n; j = i, i++) { float ex = X[j] - X[i], ey = Y[j] - Y[i]; I[i] = 1.0f / (ex * ex + ey * ey); }
  fill(b, [&](float x, float y) { return sdPolyI(x, y, X, Y, I, n); }, c, op, f);
}

void Canvas::curve(float ax, float ay, float qx, float qy, float bx, float by, float r0, float r1, Col c, float op, int steps) {
  // one distance function for the whole stroke, so overlapping pieces do not double up at the joins
  Stroke st(ax, ay, qx, qy, bx, by, r0, r1, steps);
  fill(st.box(), [&](float x, float y) { return st(x, y); }, c, op);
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
  if (py + px > 1.0f) { float dx = px - 0.25f, dy = py - 0.75f; return sqf(dx * dx + dy * dy) - 0.35355339f; }
  float ax = px, ay = py - 1.0f; float m = 0.5f * mxf(px + py, 0.0f); float bx = px - m, by = py - m;
  float d = mnf(ax * ax + ay * ay, bx * bx + by * by);
  return sqf(d) * (px - py > 0 ? 1.0f : -1.0f);
}
void Canvas::heart(float cx, float cy, float s, Col c, float op) {   // s = height in pixels, centred on (cx,cy)
  float tipY = cy + s * 0.5f, k = 1.1f / s, ik = s / 1.1f;
  fill(Box{cx - s * 0.62f, cy - s * 0.62f, cx + s * 0.62f, cy + s * 0.55f},
       [=](float x, float y) { return sdHeartUnit((x - cx) * k, (tipY - y) * k) * ik; }, c, op);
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
    markBox(gx, gy, gx + g->w, gy + g->h);
    bx += g->adv;
  }
}

// ---- output ----
static const uint8_t BAYER[4][4] = {{0, 8, 2, 10}, {12, 4, 14, 6}, {3, 11, 1, 9}, {15, 7, 13, 5}};
void to565(const uint32_t* src, uint16_t* dst, int width, int y, int rows, bool swapBytes) { to565s(src, width, dst, width, y, rows, swapBytes); }
void to565s(const uint32_t* src, int stride, uint16_t* dst, int width, int y, int rows, bool swapBytes) {
  for (int r = 0; r < rows; r++) {
    const uint8_t* row = BAYER[(y + r) & 3];
    const uint32_t* s = src + r * stride; uint16_t* d = dst + r * width;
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
