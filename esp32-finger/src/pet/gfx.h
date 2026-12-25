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
// Square root, min and max for the per-pixel maths. The ESP32-S3 adds and multiplies floats in hardware, but a divide
// or a square root costs about 15 multiplies each (measured on the board, Dec 23 2026), and a bird frame used to ask
// for several hundred thousand of them: 3 frames a second. So the hot shapes below are written without divides, and
// the square root is the classic bit-trick estimate plus two Newton steps (multiplies only, right to 5 parts in a
// million: a thousandth of a pixel). The Mac preview runs the very same code. mnf/mxf are plain compares
// (fminf/fmaxf are library calls on the board).
static inline float rsq(float x) {   // 1 / sqrt(x), x > 0
  union { float f; uint32_t i; } u; u.f = x; u.i = 0x5f375a86u - (u.i >> 1);
  float y = u.f, h = 0.5f * x;
  y = y * (1.5f - h * y * y); y = y * (1.5f - h * y * y);
  return y;
}
static inline float sqf(float x) { return x > 1e-30f ? x * rsq(x) : 0; }
static inline float mnf(float a, float b) { return a < b ? a : b; }
static inline float mxf(float a, float b) { return a > b ? a : b; }
static inline float clampf(float v, float a, float b) { return v < a ? a : (v > b ? b : v); }
static inline float lerpf(float a, float b, float t) { return a + (b - a) * t; }
static inline float smooth01(float t) { t = clampf(t, 0, 1); return t * t * (3 - 2 * t); }
static inline Col mix(Col a, Col b, float t) {
  t = clampf(t, 0, 1);
  return rgb((int)(cr(a) + (cr(b) - cr(a)) * t + 0.5f), (int)(cg(a) + (cg(b) - cg(a)) * t + 0.5f), (int)(cb(a) + (cb(b) - cb(a)) * t + 0.5f));
}

// the same mix in whole numbers (t in 256 steps): for the gradients, which are worked out for every pixel
static inline Col mixq(Col a, Col b, int k) {
  int ar = cr(a), ag = cg(a), ab = cb(a);
  return rgb(ar + (((cr(b) - ar) * k + 128) >> 8), ag + (((cg(b) - ag) * k + 128) >> 8), ab + (((cb(b) - ab) * k + 128) >> 8));
}

// cos and sin of an angle, remembered for the last two angles asked for. A shape is drawn pixel by pixel with the same
// angle, and trig is slow on the board (no hardware for it): this keeps it out of the per-pixel work. Same values.
static inline void rotCS(float a, float& c, float& s) {
  static float la[2] = {0, 0}, lc[2] = {1, 1}, ls[2] = {0, 0}; static int nx = 0;
  int i = a == la[0] ? 0 : a == la[1] ? 1 : -1;
  if (i < 0) { i = nx; nx ^= 1; la[i] = a; lc[i] = cosf(a); ls[i] = sinf(a); }
  c = lc[i]; s = ls[i];
}

struct Box { float x0, y0, x1, y1; };

// ---- distance functions (pixels) ----
static inline float sdCircle(float x, float y, float cx, float cy, float r) { float dx = x - cx, dy = y - cy; return sqf(dx * dx + dy * dy) - r; }
// ellipse rotated by `a` radians (approximation that is exact enough for anti-aliasing): k0 * (k0 - 1) / k1 with
// k0 = |(dx/rx, dy/ry)| and k1 = |(dx/rx^2, dy/ry^2)|, multiplied through by rx*ry so that no divide is left
static inline float sdEllipse(float x, float y, float cx, float cy, float rx, float ry, float a = 0) {
  float dx = x - cx, dy = y - cy;
  if (a != 0) { float c, s; rotCS(a, c, s); float tx = dx * c + dy * s; dy = -dx * s + dy * c; dx = tx; }
  float px = dx * ry, py = dy * rx, P = px * px + py * py;   // (k0 * rx * ry)^2
  float qx = px * ry, qy = py * rx, Q = qx * qx + qy * qy;   // (k1 * rx^2 * ry^2)^2
  float m = rx * ry, deep = -mnf(rx, ry);
  if (Q < 1e-12f * m * m * m * m) return deep;
  float d = (P - m * sqf(P)) * rsq(Q);
  return d < deep ? deep : d;   // never "deeper inside" than the ellipse is thick (Canvas::draw steps by the distance)
}
static inline float sdRoundBox(float x, float y, float cx, float cy, float hw, float hh, float r, float a = 0) {
  float dx = x - cx, dy = y - cy;
  if (a != 0) { float c, s; rotCS(a, c, s); float tx = dx * c + dy * s; dy = -dx * s + dy * c; dx = tx; }
  float qx = fabsf(dx) - hw + r, qy = fabsf(dy) - hh + r;
  float ox = mxf(qx, 0), oy = mxf(qy, 0);
  return sqf(ox * ox + oy * oy) + mnf(mxf(qx, qy), 0.0f) - r;
}
// segment a->b with radius ra at a and rb at b (tapered capsule). The per-shape maths (one divide) is done once
// when the Taper is made, not for every pixel.
struct Taper {
  float ax, ay, vx, vy, ivv, ra, dr;
  Taper() : ax(0), ay(0), vx(0), vy(0), ivv(0), ra(0), dr(0) {}
  Taper(float ax_, float ay_, float bx, float by, float ra_, float rb) : ax(ax_), ay(ay_), vx(bx - ax_), vy(by - ay_), ra(ra_), dr(rb - ra_) {
    float vv = vx * vx + vy * vy; ivv = vv > 0 ? 1.0f / vv : 0; }
  inline float qq(float x, float y, float& t) const {   // squared distance to the centre line, and where along it
    float px = x - ax, py = y - ay; t = clampf((px * vx + py * vy) * ivv, 0, 1);
    float qx = px - vx * t, qy = py - vy * t; return qx * qx + qy * qy; }
  inline float operator()(float x, float y) const { float t, q = qq(x, y, t); return sqf(q) - (ra + dr * t); }
};
static inline float sdTaper(float x, float y, float ax, float ay, float bx, float by, float ra, float rb) { return Taper(ax, ay, bx, by, ra, rb)(x, y); }
// a smooth curve a -> b with control point q, radius r0 at the start and r1 at the end, as up to 32 tapered pieces.
// Built once per shape; per pixel a piece that cannot be the nearest one is skipped before its square root.
struct Stroke {
  Taper s[32]; int n; float rmax;
  Stroke(float ax, float ay, float qx, float qy, float bx, float by, float r0, float r1, int steps) {
    n = steps > 32 ? 32 : steps; rmax = mxf(r0, r1);
    float px0 = ax, py0 = ay;
    for (int i = 1; i <= n; i++) { float t = (float)i / n, u = 1 - t;
      float px1 = u * u * ax + 2 * u * t * qx + t * t * bx, py1 = u * u * ay + 2 * u * t * qy + t * t * by;
      s[i - 1] = Taper(px0, py0, px1, py1, r0 + (r1 - r0) * (i - 1) / n, r0 + (r1 - r0) * i / n); px0 = px1; py0 = py1; }
  }
  inline float operator()(float x, float y) const {
    float best = 1e9f, lim = 1e30f;
    for (int i = 0; i < n; i++) {
      float t, q = s[i].qq(x, y, t); if (q >= lim) continue;
      float d = sqf(q) - (s[i].ra + s[i].dr * t);
      if (d < best) { best = d; float u = best + rmax; lim = u > 0 ? u * u : 0; }
    }
    return best;
  }
  Box box() const { Box b{s[0].ax, s[0].ay, s[0].ax, s[0].ay};
    for (int i = 0; i < n; i++) { float ex = s[i].ax + s[i].vx, ey = s[i].ay + s[i].vy; b.x0 = mnf(b.x0, mnf(s[i].ax, ex)); b.y0 = mnf(b.y0, mnf(s[i].ay, ey)); b.x1 = mxf(b.x1, mxf(s[i].ax, ex)); b.y1 = mxf(b.y1, mxf(s[i].ay, ey)); }
    b.x0 -= rmax; b.y0 -= rmax; b.x1 += rmax; b.y1 += rmax; return b; }
};
static inline float sdSeg(float x, float y, float ax, float ay, float bx, float by, float r) { return sdTaper(x, y, ax, ay, bx, by, r, r); }
// ring arc around (cx,cy), radius R, thickness th, from angle a0 to a1 (radians, clockwise on screen, a1 > a0), round caps
// No trig per pixel: a point is inside the arc's wedge when it is within half the span of the middle direction
// (a dot product), and outside it the nearer end is on the side the cross product says.
struct ArcTrig { float a0, a1, cm, sm, ch, c0, s0, c1, s1; bool full; };
static inline const ArcTrig& arcTrig(float a0, float a1) {
  static ArcTrig t = {0, 0, 1, 0, 1, 1, 0, 1, 0, false};
  if (a0 != t.a0 || a1 != t.a1) { float m = a0 + (a1 - a0) * 0.5f, h = (a1 - a0) * 0.5f;
    t.a0 = a0; t.a1 = a1; t.cm = cosf(m); t.sm = sinf(m); t.ch = cosf(h); t.full = h >= 3.14159265f;
    t.c0 = cosf(a0); t.s0 = sinf(a0); t.c1 = cosf(a1); t.s1 = sinf(a1); }
  return t;
}
static inline float sdArc(float x, float y, float cx, float cy, float R, float th, float a0, float a1) {
  const ArcTrig& t = arcTrig(a0, a1);
  float dx = x - cx, dy = y - cy, r = sqf(dx * dx + dy * dy);
  if (t.full || dx * t.cm + dy * t.sm >= r * t.ch) return fabsf(r - R) - th * 0.5f;
  bool first = t.cm * dy - t.sm * dx < 0;          // which end is nearer
  return sdCircle(x, y, cx + (first ? t.c0 : t.c1) * R, cy + (first ? t.s0 : t.s1) * R, th * 0.5f);
}
// convex or concave polygon (n <= 16 points, xs/ys)
float sdPoly(float x, float y, const float* xs, const float* ys, int n);
// the same with 1 / (edge length squared) handed in (inv[i] belongs to the edge that ends at point i)
float sdPolyI(float x, float y, const float* xs, const float* ys, const float* inv, int n);

// ---- paints ----
struct Grad {   // up to 4 colour stops along t in [0,1]
  Col c[4]; float t[4]; int n; float it[4];   // it[i] = 256 / (t[i] - t[i-1]), set by done()
  Col at(float v) const {
    if (v <= t[0]) return c[0];
    for (int i = 1; i < n; i++) if (v <= t[i]) return mixq(c[i - 1], c[i], (int)((v - t[i - 1]) * it[i] + 0.5f));
    return c[n - 1];
  }
  Grad& done() { it[0] = 0; for (int i = 1; i < n; i++) it[i] = 256.0f / mxf(1e-5f, t[i] - t[i - 1]); return *this; }
};
static inline Grad grad2(Col a, Col b) { Grad g; g.n = 2; g.c[0] = a; g.c[1] = b; g.t[0] = 0; g.t[1] = 1; return g.done(); }
static inline Grad grad3(Col a, Col b, Col c, float mid = 0.5f) { Grad g; g.n = 3; g.c[0] = a; g.c[1] = b; g.c[2] = c; g.t[0] = 0; g.t[1] = mid; g.t[2] = 1; return g.done(); }
static inline Grad grad4(Col a, float ta, Col b, float tb, Col c, float tc, Col d, float td) { Grad g; g.n = 4; g.c[0] = a; g.c[1] = b; g.c[2] = c; g.c[3] = d; g.t[0] = ta; g.t[1] = tb; g.t[2] = tc; g.t[3] = td; return g.done(); }

struct Solid { Col c; Col operator()(float, float) const { return c; } };
struct Linear {
  float x0, y0, dx, dy, inv; Grad g;
  Linear(float ax, float ay, float bx, float by, const Grad& gr) : x0(ax), y0(ay), dx(bx - ax), dy(by - ay), g(gr) { float l = dx * dx + dy * dy; inv = l > 0 ? 1.0f / l : 0; }
  Col operator()(float x, float y) const { return g.at(((x - x0) * dx + (y - y0) * dy) * inv); }
};
struct Radial {
  float cx, cy, ir; Grad g;
  Radial(float x, float y, float r, const Grad& gr) : cx(x), cy(y), ir(1.0f / r), g(gr) {}
  Col operator()(float x, float y) const { float dx = x - cx, dy = y - cy; return g.at(sqf(dx * dx + dy * dy) * ir); }
};

#ifdef PET_PROF   // Mac-only counters (how much work a frame is)
extern long g_ev, g_pt, g_calls;
void prof_rec(int x0, int y0, int x1, int y1, float feather, long ev, long pt);
#define PROF(x) (x)++
#else
#define PROF(x) ((void)0)
#endif
static inline Box boxc(float cx, float cy, float r) { return Box{cx - r, cy - r, cx + r, cy + r}; }
static inline Box boxe(float cx, float cy, float rx, float ry) { return Box{cx - rx, cy - ry, cx + rx, cy + ry}; }
static inline Box boxpts(float ax, float ay, float bx, float by, float pad) { return Box{mnf(ax, bx) - pad, mnf(ay, by) - pad, mxf(ax, bx) + pad, mxf(ay, by) + pad}; }

enum Align { LEFT, CENTER, RIGHT };

// ---- sprites (Dec 23 2026: faster ordinary frames) ----
// A shape costs the chip about 2 microseconds a pixel to work out, a copy about a tenth of that. So whatever keeps
// its shape from frame to frame (the bird's body, a wing fan, the nest, a sign) is drawn ONCE into a small picture
// with see-through edges (0xAARRGGBB, colour already multiplied by the alpha) and after that only copied onto the
// frame: moved, turned and scaled (Canvas::blit, smooth to a fraction of a pixel). `key` says what was drawn.
struct Sprite {
  uint32_t* px = nullptr; int w = 0, h = 0, cap = 0;
  float ax = 0, ay = 0, rs = 1;              // where the drawing's own (0,0) sits in the picture, and pixels per unit
  int bx0 = 0, by0 = 0, bx1 = 0, by1 = 0;    // the box that holds every pixel that is not empty
  uint32_t key = 0, used = 0; bool ok = false;
  bool reserve(int W, int H);                // room for W x H pixels, cleared (false: no memory)
  void release();                            // gives its memory back
  void bound();                              // works out bx0..by1 after drawing
};
// a move + turn + scale: x' = a x + c y + tx, y' = b x + d y + ty
void* gfx_bigAlloc(unsigned long n);       // memory for a big picture (the board: its large, slower memory)
struct Aff {
  float a, b, c, d, tx, ty;
  static Aff trs(float x, float y, float rot, float sx, float sy) {   // scale, then turn, then move to (x, y)
    float cs = 1, sn = 0; if (rot != 0) { cs = cosf(rot); sn = sinf(rot); }
    return Aff{cs * sx, sn * sx, -sn * sy, cs * sy, x, y}; }
  static Aff trs(float x, float y, float rot = 0, float s = 1) { return trs(x, y, rot, s, s); }
  static Aff about(float px, float py, float rot) {                   // a turn around the point (px, py)
    float cs = cosf(rot), sn = sinf(rot); return Aff{cs, sn, -sn, cs, px - (cs * px - sn * py), py - (sn * px + cs * py)}; }
  Aff operator*(const Aff& o) const {                                 // first o, then this
    return Aff{a * o.a + c * o.b, b * o.a + d * o.b, a * o.c + c * o.d, b * o.c + d * o.d, a * o.tx + c * o.ty + tx, b * o.tx + d * o.ty + ty}; }
};

class Canvas {
public:
  uint32_t* px = nullptr; int w = 0, h = 0;
  float ox = 0, oy = 0;          // everything drawn is moved by this (card slides)
  float alpha = 1.0f;            // global opacity for what is drawn next
  int clipX0 = 0, clipY0 = 0, clipX1 = 0, clipY1 = 0;   // drawing is kept inside [x0,x1) x [y0,y1)
  int dirtyY0 = 1 << 30, dirtyY1 = -1;                  // rows touched since resetDirty()
  int dirtyX0 = 1 << 30, dirtyX1 = -1;                  // and columns
  bool keepAlpha = false;                               // drawing into a Sprite: the top byte collects the coverage

  void attach(uint32_t* buf, int W, int H) { px = buf; w = W; h = H; noClip(); }
  void noClip() { clipX0 = 0; clipY0 = 0; clipX1 = w; clipY1 = h; }
  void clip(int x0, int y0, int x1, int y1) { clipX0 = x0 < 0 ? 0 : x0; clipY0 = y0 < 0 ? 0 : y0; clipX1 = x1 > w ? w : x1; clipY1 = y1 > h ? h : y1; }
  void resetDirty() { dirtyY0 = dirtyX0 = 1 << 30; dirtyY1 = dirtyX1 = -1; }
  void markBox(int x0, int y0, int x1, int y1) {
    if (y0 < dirtyY0) dirtyY0 = y0;
    if (y1 > dirtyY1) dirtyY1 = y1;
    if (x0 < dirtyX0) dirtyX0 = x0;
    if (x1 > dirtyX1) dirtyX1 = x1;
  }
  void markRows(int y0, int y1) { markBox(0, y0, w, y1); }

  inline void blend(int x, int y, Col c, int a) {   // a: 0..256
    uint32_t& d = px[y * w + x];
    if (a >= 256) { d = keepAlpha ? c | 0xFF000000u : c; return; }
    int dr = (d >> 16) & 255, dg = (d >> 8) & 255, db = d & 255;
    dr += ((int)cr(c) - dr) * a >> 8; dg += ((int)cg(c) - dg) * a >> 8; db += ((int)cb(c) - db) * a >> 8;
    uint32_t o = ((uint32_t)dr << 16) | ((uint32_t)dg << 8) | (uint32_t)db;
    if (keepAlpha) { int da = d >> 24; da += (255 - da) * a >> 8; o |= (uint32_t)da << 24; }
    d = o;
  }
  // copies a sprite onto the canvas through `m` (the sprite's own units -> canvas units), at opacity op
  void blit(const Sprite& s, const Aff& m, float op = 1.0f);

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
    // The distance tells how far the edge is, so pixels that are surely outside are stepped over and pixels that
    // are surely fully inside skip the distance work (at half the distance, to be safe with the approximate ones).
    float inv = 1.0f / feather, half = 0.5f * feather; bool any = false;
    const int aFull = (int)(A * 256.0f + 0.5f);
    PROF(g_calls);
#ifdef PET_PROF
    long ev0 = g_ev, pt0 = g_pt;
#endif
    for (int y = y0; y < y1; y++) {
      float fy = y + 0.5f - oy;
      for (int x = x0; x < x1; x++) {
        float fx = x + 0.5f - ox;
        float d = sdf(fx, fy); PROF(g_ev);
        float cov = 0.5f - d * inv;
        if (cov <= 0) { float far = (d - half) * 0.5f; if (far >= 2.0f) x += (int)far - 1; continue; }
        if (cov >= 1) {
          blend(x, y, paint(fx, fy), aFull); any = true; PROF(g_pt);
          for (int run = (int)((-d - half) * 0.5f); run > 1 && x + 1 < x1; run--) { x++; blend(x, y, paint(x + 0.5f - ox, fy), aFull); PROF(g_pt); }
          continue;
        }
        int a = (int)(cov * A * 256.0f + 0.5f);
        if (a <= 0) continue;
        blend(x, y, paint(fx, fy), a); PROF(g_pt);
        any = true;
      }
    }
#ifdef PET_PROF
    prof_rec(x0, y0, x1, y1, feather, g_ev - ev0, g_pt - pt0);
#endif
    if (any) markBox(x0, y0, x1, y1);
  }
  template <class SDF> void fill(const Box& b, SDF sdf, Col c, float op = 1.0f, float feather = 1.0f) { draw(b, sdf, Solid{c}, op, feather); }

  // A filled shape with an outline of half-width `sw` over it, in one pass: the distance is worked out once per pixel
  // and gives both. The same pixels as draw() followed by a second draw() of fabsf(distance) - sw in colour `sc`.
  template <class SDF, class PAINT>
  void drawStroked(const Box& b, SDF sdf, PAINT paint, float op, float feather, float sw, Col sc, float sop, float sfeather = 1.0f) {
    float A = op * alpha, SA = sop * alpha;
    if (SA <= 0.003f) { draw(b, sdf, paint, op, feather); return; }
    if (A <= 0.003f) { fill(b, [&](float x, float y) { return fabsf(sdf(x, y)) - sw; }, sc, sop, sfeather); return; }
    float pad = mxf(feather, sfeather);
    int x0 = (int)floorf(b.x0 + ox - pad), y0 = (int)floorf(b.y0 + oy - pad);
    int x1 = (int)ceilf(b.x1 + ox + pad) + 1, y1 = (int)ceilf(b.y1 + oy + pad) + 1;
    if (x0 < clipX0) x0 = clipX0;
    if (y0 < clipY0) y0 = clipY0;
    if (x1 > clipX1) x1 = clipX1;
    if (y1 > clipY1) y1 = clipY1;
    if (x0 >= x1 || y0 >= y1) return;
    float inv = 1.0f / feather, half = 0.5f * feather, sinv = 1.0f / sfeather, shalf = 0.5f * sfeather; bool any = false;
    const int aFull = (int)(A * 256.0f + 0.5f);
    PROF(g_calls);
#ifdef PET_PROF
    long ev0 = g_ev, pt0 = g_pt;
#endif
    for (int y = y0; y < y1; y++) {
      float fy = y + 0.5f - oy;
      for (int x = x0; x < x1; x++) {
        float fx = x + 0.5f - ox;
        float d = sdf(fx, fy); PROF(g_ev);
        float cov = 0.5f - d * inv, e = fabsf(d) - sw, scov = 0.5f - e * sinv;
        if (cov <= 0 && scov <= 0) { float far = mnf(d - half, e - shalf) * 0.5f; if (far >= 2.0f) x += (int)far - 1; continue; }
        any = true;
        if (cov >= 1 && scov <= 0) {   // well inside: only the fill, and so are the next few pixels
          blend(x, y, paint(fx, fy), aFull); PROF(g_pt);
          for (int run = (int)(mnf(-d - half, e - shalf) * 0.5f); run > 1 && x + 1 < x1; run--) { x++; blend(x, y, paint(x + 0.5f - ox, fy), aFull); PROF(g_pt); }
          continue;
        }
        if (cov > 0) { int a = cov >= 1 ? aFull : (int)(cov * A * 256.0f + 0.5f); if (a > 0) { blend(x, y, paint(fx, fy), a); PROF(g_pt); } }
        if (scov > 0) { int a = (int)((scov < 1 ? scov : 1.0f) * SA * 256.0f + 0.5f); if (a > 0) blend(x, y, sc, a); }
      }
    }
#ifdef PET_PROF
    prof_rec(x0, y0, x1, y1, feather, g_ev - ev0, g_pt - pt0);
#endif
    if (any) markBox(x0, y0, x1, y1);
  }

  // handy wrappers
  void circle(float cx, float cy, float r, Col c, float op = 1, float f = 1) { fill(boxc(cx, cy, r), [=](float x, float y) { return sdCircle(x, y, cx, cy, r); }, c, op, f); }
  void ellipse(float cx, float cy, float rx, float ry, float a, Col c, float op = 1, float f = 1) {
    float m = mxf(rx, ry); fill(boxc(cx, cy, m), [=](float x, float y) { return sdEllipse(x, y, cx, cy, rx, ry, a); }, c, op, f); }
  void seg(float ax, float ay, float bx, float by, float r, Col c, float op = 1, float f = 1) {
    Taper t(ax, ay, bx, by, r, r); fill(boxpts(ax, ay, bx, by, r), [=](float x, float y) { return t(x, y); }, c, op, f); }
  void taper(float ax, float ay, float bx, float by, float ra, float rb, Col c, float op = 1, float f = 1) {
    Taper t(ax, ay, bx, by, ra, rb); fill(boxpts(ax, ay, bx, by, mxf(ra, rb)), [=](float x, float y) { return t(x, y); }, c, op, f); }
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
// the same for a part of the width: `src` rows are `stride` pixels apart. Start on a column that is a multiple of 4
// and the dither pattern lines up with a full-width picture.
void to565s(const uint32_t* src, int stride, uint16_t* dst, int width, int y, int rows, bool swapBytes);
// One RGB565 pixel back to RGB888 (the preview shows exactly what the panel will show).
static inline Col from565(uint16_t p) { int r = (p >> 11) & 31, g = (p >> 5) & 63, b = p & 31; return rgb((r * 527 + 23) >> 6, (g * 259 + 33) >> 6, (b * 527 + 23) >> 6); }
