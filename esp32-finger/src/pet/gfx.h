// iosayudante pet screen: a tiny anti-aliased 2D renderer (no libraries, no images).
// Shapes are signed-distance functions (distance in pixels, negative inside); a pixel's coverage is
// clamp(0.5 - d / feather, 0, 1), so feather 1 = a crisp anti-aliased edge and feather 20 = a soft glow.
// Pixels are 0x00RRGGBB in a 32-bit buffer; to565() turns rows into the panel's RGB565 with ordered dithering,
// so gradients stay smooth on a 16-bit screen. The same code builds on the ESP32-S3 and on the Mac (preview/).
#pragma once
#include <stdint.h>
#include <math.h>

struct PetGlyph { uint16_t cp; uint8_t w, h; int8_t xo, yo; uint8_t adv; uint32_t off; };
struct PetFont { const PetGlyph* g; uint16_t n; const uint8_t* bits; uint8_t ascent, descent, size; };

typedef uint32_t Col;   // 0x00RRGGBB
static inline Col rgb(int r, int g, int b) { return ((uint32_t)r << 16) | ((uint32_t)g << 8) | (uint32_t)b; }
static inline int cr(Col c) { return (c >> 16) & 255; }
static inline int cg(Col c) { return (c >> 8) & 255; }
static inline int cb(Col c) { return c & 255; }
static inline float clampf(float v, float a, float b) { return v < a ? a : (v > b ? b : v); }
static inline float lerpf(float a, float b, float t) { return a + (b - a) * t; }
static inline float smooth01(float t) { t = clampf(t, 0, 1); return t * t * (3 - 2 * t); }
static inline Col mix(Col a, Col b, float t) {
  t = clampf(t, 0, 1);
  return rgb((int)(cr(a) + (cr(b) - cr(a)) * t + 0.5f), (int)(cg(a) + (cg(b) - cg(a)) * t + 0.5f), (int)(cb(a) + (cb(b) - cb(a)) * t + 0.5f));
}

// ---- distance functions (pixels) ----
static inline float sdCircle(float x, float y, float cx, float cy, float r) { float dx = x - cx, dy = y - cy; return sqrtf(dx * dx + dy * dy) - r; }
// ellipse rotated by `a` radians (approximation that is exact enough for anti-aliasing)
static inline float sdEllipse(float x, float y, float cx, float cy, float rx, float ry, float a = 0) {
  float dx = x - cx, dy = y - cy;
  if (a != 0) { float c = cosf(a), s = sinf(a); float tx = dx * c + dy * s; dy = -dx * s + dy * c; dx = tx; }
  float k0 = sqrtf((dx / rx) * (dx / rx) + (dy / ry) * (dy / ry));
  float k1 = sqrtf((dx / (rx * rx)) * (dx / (rx * rx)) + (dy / (ry * ry)) * (dy / (ry * ry)));
  if (k1 < 1e-6f) return -fminf(rx, ry);
  return k0 * (k0 - 1.0f) / k1;
}
static inline float sdRoundBox(float x, float y, float cx, float cy, float hw, float hh, float r, float a = 0) {
  float dx = x - cx, dy = y - cy;
  if (a != 0) { float c = cosf(a), s = sinf(a); float tx = dx * c + dy * s; dy = -dx * s + dy * c; dx = tx; }
  float qx = fabsf(dx) - hw + r, qy = fabsf(dy) - hh + r;
  float ox = fmaxf(qx, 0), oy = fmaxf(qy, 0);
  return sqrtf(ox * ox + oy * oy) + fminf(fmaxf(qx, qy), 0.0f) - r;
}
// segment a->b with radius ra at a and rb at b (tapered capsule)
static inline float sdTaper(float x, float y, float ax, float ay, float bx, float by, float ra, float rb) {
  float px = x - ax, py = y - ay, vx = bx - ax, vy = by - ay;
  float vv = vx * vx + vy * vy; float t = vv > 0 ? clampf((px * vx + py * vy) / vv, 0, 1) : 0;
  float qx = px - vx * t, qy = py - vy * t;
  return sqrtf(qx * qx + qy * qy) - (ra + (rb - ra) * t);
}
static inline float sdSeg(float x, float y, float ax, float ay, float bx, float by, float r) { return sdTaper(x, y, ax, ay, bx, by, r, r); }
// ring arc around (cx,cy), radius R, thickness th, from angle a0 to a1 (radians, clockwise on screen, a1 > a0), round caps
static inline float sdArc(float x, float y, float cx, float cy, float R, float th, float a0, float a1) {
  float dx = x - cx, dy = y - cy;
  float ang = atan2f(dy, dx);
  const float TAU = 6.2831853f;
  float m = a0 + (a1 - a0) * 0.5f;                 // put ang within (m - pi, m + pi]
  while (ang < m - 3.14159265f) ang += TAU;
  while (ang > m + 3.14159265f) ang -= TAU;
  if (ang >= a0 && ang <= a1) return fabsf(sqrtf(dx * dx + dy * dy) - R) - th * 0.5f;
  float e = ang < a0 ? a0 : a1;
  return sdCircle(x, y, cx + cosf(e) * R, cy + sinf(e) * R, th * 0.5f);
}
// convex or concave polygon (n <= 16 points, xs/ys)
float sdPoly(float x, float y, const float* xs, const float* ys, int n);

// ---- paints ----
struct Grad {   // up to 4 colour stops along t in [0,1]
  Col c[4]; float t[4]; int n;
  Col at(float v) const {
    if (v <= t[0]) return c[0];
    for (int i = 1; i < n; i++) if (v <= t[i]) return mix(c[i - 1], c[i], (v - t[i - 1]) / fmaxf(1e-5f, t[i] - t[i - 1]));
    return c[n - 1];
  }
};
static inline Grad grad2(Col a, Col b) { Grad g; g.n = 2; g.c[0] = a; g.c[1] = b; g.t[0] = 0; g.t[1] = 1; return g; }
static inline Grad grad3(Col a, Col b, Col c, float mid = 0.5f) { Grad g; g.n = 3; g.c[0] = a; g.c[1] = b; g.c[2] = c; g.t[0] = 0; g.t[1] = mid; g.t[2] = 1; return g; }
static inline Grad grad4(Col a, float ta, Col b, float tb, Col c, float tc, Col d, float td) { Grad g; g.n = 4; g.c[0] = a; g.c[1] = b; g.c[2] = c; g.c[3] = d; g.t[0] = ta; g.t[1] = tb; g.t[2] = tc; g.t[3] = td; return g; }

struct Solid { Col c; Col operator()(float, float) const { return c; } };
struct Linear {
  float x0, y0, dx, dy, inv; Grad g;
  Linear(float ax, float ay, float bx, float by, const Grad& gr) : x0(ax), y0(ay), dx(bx - ax), dy(by - ay), g(gr) { float l = dx * dx + dy * dy; inv = l > 0 ? 1.0f / l : 0; }
  Col operator()(float x, float y) const { return g.at(((x - x0) * dx + (y - y0) * dy) * inv); }
};
struct Radial {
  float cx, cy, ir; Grad g;
  Radial(float x, float y, float r, const Grad& gr) : cx(x), cy(y), ir(1.0f / r), g(gr) {}
  Col operator()(float x, float y) const { float dx = x - cx, dy = y - cy; return g.at(sqrtf(dx * dx + dy * dy) * ir); }
};

struct Box { float x0, y0, x1, y1; };
static inline Box boxc(float cx, float cy, float r) { return Box{cx - r, cy - r, cx + r, cy + r}; }
static inline Box boxe(float cx, float cy, float rx, float ry) { return Box{cx - rx, cy - ry, cx + rx, cy + ry}; }
static inline Box boxpts(float ax, float ay, float bx, float by, float pad) { return Box{fminf(ax, bx) - pad, fminf(ay, by) - pad, fmaxf(ax, bx) + pad, fmaxf(ay, by) + pad}; }

enum Align { LEFT, CENTER, RIGHT };

class Canvas {
public:
  uint32_t* px = nullptr; int w = 0, h = 0;
  float ox = 0, oy = 0;          // everything drawn is moved by this (card slides)
  float alpha = 1.0f;            // global opacity for what is drawn next
  int clipX0 = 0, clipY0 = 0, clipX1 = 0, clipY1 = 0;   // drawing is kept inside [x0,x1) x [y0,y1)
  int dirtyY0 = 1 << 30, dirtyY1 = -1;                  // rows touched since resetDirty()

  void attach(uint32_t* buf, int W, int H) { px = buf; w = W; h = H; noClip(); }
  void noClip() { clipX0 = 0; clipY0 = 0; clipX1 = w; clipY1 = h; }
  void clip(int x0, int y0, int x1, int y1) { clipX0 = x0 < 0 ? 0 : x0; clipY0 = y0 < 0 ? 0 : y0; clipX1 = x1 > w ? w : x1; clipY1 = y1 > h ? h : y1; }
  void resetDirty() { dirtyY0 = 1 << 30; dirtyY1 = -1; }
  void markRows(int y0, int y1) { if (y0 < dirtyY0) dirtyY0 = y0; if (y1 > dirtyY1) dirtyY1 = y1; }

  inline void blend(int x, int y, Col c, int a) {   // a: 0..256
    uint32_t& d = px[y * w + x];
    if (a >= 256) { d = c; return; }
    int dr = (d >> 16) & 255, dg = (d >> 8) & 255, db = d & 255;
    dr += ((int)cr(c) - dr) * a >> 8; dg += ((int)cg(c) - dg) * a >> 8; db += ((int)cb(c) - db) * a >> 8;
    d = ((uint32_t)dr << 16) | ((uint32_t)dg << 8) | (uint32_t)db;
  }

  // The one drawing primitive: for every pixel in `b`, coverage from the distance function, colour from the paint.
  template <class SDF, class PAINT>
  void draw(const Box& b, SDF sdf, PAINT paint, float op = 1.0f, float feather = 1.0f) {
    float A = op * alpha; if (A <= 0.003f) return;
    int x0 = (int)floorf(b.x0 + ox - feather), y0 = (int)floorf(b.y0 + oy - feather);
    int x1 = (int)ceilf(b.x1 + ox + feather) + 1, y1 = (int)ceilf(b.y1 + oy + feather) + 1;
    if (x0 < clipX0) x0 = clipX0;
    if (y0 < clipY0) y0 = clipY0;
    if (x1 > clipX1) x1 = clipX1;
    if (y1 > clipY1) y1 = clipY1;
    if (x0 >= x1 || y0 >= y1) return;
    float inv = 1.0f / feather; bool any = false;
    for (int y = y0; y < y1; y++) {
      float fy = y + 0.5f - oy;
      for (int x = x0; x < x1; x++) {
        float fx = x + 0.5f - ox;
        float d = sdf(fx, fy);
        float cov = 0.5f - d * inv;
        if (cov <= 0) continue;
        if (cov > 1) cov = 1;
        int a = (int)(cov * A * 256.0f + 0.5f);
        if (a <= 0) continue;
        blend(x, y, paint(fx, fy), a);
        any = true;
      }
    }
    if (any) markRows(y0, y1);
  }
  template <class SDF> void fill(const Box& b, SDF sdf, Col c, float op = 1.0f, float feather = 1.0f) { draw(b, sdf, Solid{c}, op, feather); }

  // handy wrappers
  void circle(float cx, float cy, float r, Col c, float op = 1, float f = 1) { fill(boxc(cx, cy, r), [=](float x, float y) { return sdCircle(x, y, cx, cy, r); }, c, op, f); }
  void ellipse(float cx, float cy, float rx, float ry, float a, Col c, float op = 1, float f = 1) {
    float m = fmaxf(rx, ry); fill(boxc(cx, cy, m), [=](float x, float y) { return sdEllipse(x, y, cx, cy, rx, ry, a); }, c, op, f); }
  void seg(float ax, float ay, float bx, float by, float r, Col c, float op = 1, float f = 1) {
    fill(boxpts(ax, ay, bx, by, r), [=](float x, float y) { return sdSeg(x, y, ax, ay, bx, by, r); }, c, op, f); }
  void taper(float ax, float ay, float bx, float by, float ra, float rb, Col c, float op = 1, float f = 1) {
    fill(boxpts(ax, ay, bx, by, fmaxf(ra, rb)), [=](float x, float y) { return sdTaper(x, y, ax, ay, bx, by, ra, rb); }, c, op, f); }
  void roundBox(float cx, float cy, float hw, float hh, float r, Col c, float op = 1, float f = 1) {
    fill(Box{cx - hw, cy - hh, cx + hw, cy + hh}, [=](float x, float y) { return sdRoundBox(x, y, cx, cy, hw, hh, r); }, c, op, f); }
  void arc(float cx, float cy, float R, float th, float a0, float a1, Col c, float op = 1, float f = 1) {
    fill(boxc(cx, cy, R + th), [=](float x, float y) { return sdArc(x, y, cx, cy, R, th, a0, a1); }, c, op, f); }
  void poly(const float* xs, const float* ys, int n, Col c, float op = 1, float f = 1);
  // polyline of round segments (strokes like cracks, curls)
  void polyline(const float* xs, const float* ys, int n, float r, Col c, float op = 1) { for (int i = 0; i + 1 < n; i++) seg(xs[i], ys[i], xs[i + 1], ys[i + 1], r, c, op); }
  // smooth quadratic curve a -> b with control q, as a stroke of radius r0 at the start and r1 at the end
  void curve(float ax, float ay, float qx, float qy, float bx, float by, float r0, float r1, Col c, float op = 1, int steps = 12);
  // 4-point sparkle star
  void sparkle(float cx, float cy, float r, Col c, float op = 1, float rot = 0);
  void heart(float cx, float cy, float s, Col c, float op = 1);

  // text: UTF-8, y is the baseline
  int textWidth(const PetFont& f, const char* s) const;
  void text(const PetFont& f, float x, float y, const char* s, Col c, Align al = LEFT, float op = 1);

  void clear(Col c) { for (int i = 0, n = w * h; i < n; i++) px[i] = c; markRows(0, h); }
};

// RGB888 rows -> RGB565 with 4x4 ordered dither. swapBytes: the panel wants big-endian pixels.
void to565(const uint32_t* src, uint16_t* dst, int width, int y, int rows, bool swapBytes);
// One RGB565 pixel back to RGB888 (the preview shows exactly what the panel will show).
static inline Col from565(uint16_t p) { int r = (p >> 11) & 31, g = (p >> 5) & 63, b = p & 31; return rgb((r * 527 + 23) >> 6, (g * 259 + 33) >> 6, (b * 527 + 23) >> 6); }
