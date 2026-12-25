// Zumbi: life rules and drawing (see zumbi.h). Everything is drawn from shapes and gradients here: no pictures.
#include "zumbi.h"
#include "font_nunito.h"
#include <string.h>
#include <stdio.h>

static const float CX = PET_W * 0.5f, CY = PET_H * 0.5f;
static const float PI = 3.14159265f, TAU = 6.2831853f;
static const float BIRD_X = 206, BIRD_Y = 192;      // home spot of the bird
static const float BTN_Y = 334, BTN_DX = 74, BTN_R = 27;
static const float RING_R = 191, RING_TH = 11;
static const float DEG = PI / 180.0f;
// the three bars around the edge: nectar left, happy bottom, energy right (radians, clockwise on screen)
static const float ARC_N0 = 147 * DEG, ARC_N1 = 236 * DEG;
static const float ARC_H0 = 49 * DEG, ARC_H1 = 131 * DEG;
static const float ARC_E0 = -56 * DEG, ARC_E1 = 33 * DEG;

static const char* const NAMES[] = {"Zumbi", "Chispa", "Kiki", "Lulú", "Pipo", "Coco", "Mango", "Nube", "Tito", "Paz"};
static const int NNAMES = sizeof(NAMES) / sizeof(NAMES[0]);
const char* const* pet_names(int* n) { *n = NNAMES; return NAMES; }
const char* pet_name(const PetSave& s) { return s.customName[0] ? s.customName : NAMES[s.nameIdx % NNAMES]; }
int pet_level(const PetSave& s) { int l = 1; while ((uint32_t)(l * l * 30) <= s.xp && l < 99) l++; return l; }   // 30, 120, 270, 480 ... XP
static float levelProgress(const PetSave& s) { int l = pet_level(s); float a = (l - 1) * (l - 1) * 30.0f, b = l * l * 30.0f; return clampf((s.xp - a) / (b - a), 0, 1); }

static uint32_t rnd(PetWorld& w) { uint32_t x = w.seed; x ^= x << 13; x ^= x >> 17; x ^= x << 5; w.seed = x ? x : 1; return w.seed; }
static float frand(PetWorld& w) { return (rnd(w) & 0xFFFFFF) / 16777216.0f; }
static float easeOut(float t) { t = clampf(t, 0, 1); return 1 - (1 - t) * (1 - t) * (1 - t); }
static float easeInOut(float t) { t = clampf(t, 0, 1); return t < 0.5f ? 4 * t * t * t : 1 - powf(-2 * t + 2, 3) / 2; }
static float easeBack(float t) { t = clampf(t, 0, 1); const float c1 = 1.70158f, c3 = c1 + 1; return 1 + c3 * powf(t - 1, 3) + c1 * powf(t - 1, 2); }

// ------------------------------------------------------------------ words (Spanish, English, or both)
static const char* tr(const PetWorld& w, const char* es, const char* en) {
  static char buf[4][64]; static int k = 0;
  if (w.s.lang == LANG_ES) return es;
  if (w.s.lang == LANG_EN) return en;
  if (!strcmp(es, en)) return es;
  char* b = buf[k++ & 3]; snprintf(b, 64, "%s · %s", es, en); return b;
}
static const char* tr1(const PetWorld& w, const char* es, const char* en) { return w.s.lang == LANG_EN ? en : es; }   // tight spots: one language

// ------------------------------------------------------------------ life
bool pet_isNight(const PetWorld& w) { return w.timeValid && (w.hour >= 22 || w.hour < 7); }
bool pet_asleep(const PetWorld& w) { return w.mode == MODE_SLEEP && w.t > w.peekUntil; }

static void addP(PetWorld& w, uint8_t kind, float x, float y, float vx, float vy, float life, float size, Col c) {
  if (w.np >= 40) { for (int i = 1; i < w.np; i++) w.p[i - 1] = w.p[i]; w.np--; }
  Particle& p = w.p[w.np++]; p.kind = kind; p.x = x; p.y = y; p.vx = vx; p.vy = vy; p.life = life; p.max = life; p.size = size; p.c = c;
}
static void hearts(PetWorld& w, float x, float y, int n) {
  for (int i = 0; i < n; i++) addP(w, 0, x + (frand(w) - 0.5f) * 50, y - frand(w) * 10, (frand(w) - 0.5f) * 30, -50 - frand(w) * 40, 1.3f + frand(w) * 0.5f, 13 + frand(w) * 9, i % 3 == 2 ? rgb(255, 160, 190) : rgb(255, 84, 132));
}
static void sparkles(PetWorld& w, float x, float y, int n, Col c, float spread = 60) {
  for (int i = 0; i < n; i++) { float a = frand(w) * TAU, v = 40 + frand(w) * spread * 2;
    addP(w, 1, x, y, cosf(a) * v, sinf(a) * v, 0.6f + frand(w) * 0.5f, 6 + frand(w) * 7, c); }
}
static void addXp(PetWorld& w, uint32_t n) { w.s.xp += n; }
static void bump(float& v, float d) { v = clampf(v + d, 0, 100); }

void pet_init(PetWorld& w, bool fresh) {
  if (fresh || w.s.magic != PET_MAGIC) {
    memset(&w.s, 0, sizeof(w.s));
    w.s.magic = PET_MAGIC; w.s.stage = STAGE_EGG; w.s.lang = LANG_BOTH; w.s.sound = 1; w.s.brightness = 70;
    w.s.nectar = 80; w.s.happy = 80; w.s.energy = 90;
  }
  w.levelShown = pet_level(w.s);
  w.mode = MODE_SPLASH; w.modeAt = w.t;
}

void pet_offline(PetWorld& w, uint32_t off) {   // gentle: at most 12 h of half-speed fading, age keeps counting
  if (w.s.stage == STAGE_EGG) return;
  if (off > 30u * 86400u) off = 30u * 86400u;
  w.s.ageSec += off;
  float h = fminf(off, 12 * 3600.0f) / 3600.0f;
  bump(w.s.nectar, -h * 100 / 18 * 0.5f); bump(w.s.happy, -h * 100 / 24 * 0.5f);
  bump(w.s.energy, h * 100 / 9);   // it rested
}

static void setMode(PetWorld& w, PetMode m) { w.mode = m; w.modeAt = w.t; w.staticVer++; }

static void hatch(PetWorld& w) {
  w.s.stage = STAGE_CHICK; w.s.ageSec = 0; w.sfx = SFX_HATCH; w.wantSave = true;
  sparkles(w, BIRD_X, BIRD_Y, 14, rgb(255, 236, 160), 80); hearts(w, BIRD_X, BIRD_Y - 40, 4);
  w.heartsAt = w.t; setMode(w, MODE_IDLE);
}

void pet_boardTap(PetWorld& w, bool drag) {
  w.s.tapsHelped++; w.lastBoardTap = w.t;
  if (w.s.tapsHelped % 25 == 0) addXp(w, 1);
  if (w.s.stage == STAGE_EGG || w.mode != MODE_IDLE) return;
  if (w.t - w.zipAt > 0.3f) {
    w.zipAt = w.t; w.zipDir = drag ? (w.zipDir > 0 ? -1.f : 1.f) : ((rnd(w) & 1) ? 1.f : -1.f); w.zipCount++;
    bump(w.s.happy, 0.05f);
    if (w.zipCount % 4 == 1) addP(w, 4, BIRD_X + 40 * w.zipDir, BIRD_Y - 70, 0, -40, 0.8f, 1, rgb(255, 255, 255));
  }
}

static void startFeed(PetWorld& w) { setMode(w, MODE_FEED); w.sfx = SFX_CLICK; }
static void startPlay(PetWorld& w) {
  setMode(w, MODE_PLAY); w.score = 0; w.nextFlowerAt = w.t + 0.6f; w.sfx = SFX_START;
  for (auto& f : w.fl) f.alive = false;
}
static void startNap(PetWorld& w) { w.napping = true; setMode(w, MODE_SLEEP); w.sfx = SFX_SLEEP; w.wantSave = true; }
static void wake(PetWorld& w) { w.napping = false; w.wakeAt = w.t; setMode(w, MODE_IDLE); w.sfx = SFX_WAKE; }

void pet_update(PetWorld& w, float dt) {
  if (dt > 0.5f) dt = 0.5f;
  PetSave& s = w.s;
  bool sleeping = w.mode == MODE_SLEEP;
  // --- slow life ---
  if (s.stage != STAGE_EGG && w.mode != MODE_SPLASH) {
    static float ageFrac = 0; ageFrac += dt; if (ageFrac >= 1) { s.ageSec += (uint32_t)ageFrac; ageFrac -= (uint32_t)ageFrac; }
    float h = dt / 3600.0f;
    if (sleeping) { bump(s.nectar, -h * 100 / 36); bump(s.energy, h * 100 / 6); }
    else { bump(s.nectar, -h * 100 / 18); bump(s.happy, -h * 100 / 24); bump(s.energy, -h * 100 / 16); }
    uint16_t hr = (uint16_t)(s.ageSec / 3600);
    if (hr != s.careHourTick) {                      // hourly care check
      s.careHourTick = hr; s.hoursToday++;
      if (s.nectar >= 40 && s.happy >= 40 && s.energy >= 40) s.goodHoursToday++;
      if (s.hoursToday >= 24) { if (s.goodHoursToday >= 16) s.goodDays++; s.hoursToday = 0; s.goodHoursToday = 0; s.dayNumber++; s.tapXpToday = 0; }
      w.wantSave = true;
    }
    if (s.stage == STAGE_CHICK && s.ageSec >= 2 * 86400u && pet_level(s) >= 3) {
      s.stage = STAGE_ADULT; w.sfx = SFX_LEVEL; sparkles(w, BIRD_X, BIRD_Y, 16, rgb(180, 255, 230), 90); w.wantSave = true; }
    if (s.stage == STAGE_ADULT && s.goodDays >= 14) {
      s.stage = STAGE_GOLDEN; w.sfx = SFX_WIN; sparkles(w, BIRD_X, BIRD_Y, 22, rgb(255, 220, 120), 110); w.wantSave = true; }
  }
  int lv = pet_level(s);
  if (lv > w.levelShown) { w.levelShown = lv; if (w.sfx == SFX_NONE) w.sfx = SFX_LEVEL; sparkles(w, BIRD_X, BIRD_Y - 30, 10, rgb(255, 230, 140)); w.wantSave = true; }

  // --- modes ---
  float m = w.t - w.modeAt;
  switch (w.mode) {
    case MODE_SPLASH: if (m > 3.6f) setMode(w, MODE_IDLE); break;
    case MODE_IDLE:
      if (pet_isNight(w) && s.stage != STAGE_EGG && w.t - w.wakeAt > 25 && w.card == 0) { w.napping = false; setMode(w, MODE_SLEEP); w.sfx = SFX_SLEEP; w.wantSave = true; }
      break;
    case MODE_FEED:
      if (m > 2.6f && m - dt <= 2.6f) { bump(s.nectar, 35); bump(s.happy, 4); addXp(w, 8); w.sfx = SFX_HAPPY; w.wantSave = true; }
      if (m > 1.4f && m < 3.8f && rnd(w) % 4 == 0) addP(w, 2, 318 - frand(w) * 8, 176 + frand(w) * 6, -60 - frand(w) * 40, 8, 0.45f, 3 + frand(w) * 2, rgb(255, 196, 92));
      if (m > 1.5f && m < 1.5f + dt) w.sfx = SFX_SIP;
      if (m > 5.2f) { setMode(w, MODE_IDLE); hearts(w, BIRD_X, BIRD_Y - 50, 3); }
      break;
    case MODE_PLAY: {
      if (m > 20) { setMode(w, MODE_PLAY_END); w.sfx = SFX_WIN;
        bump(s.happy, fminf(40.f, 10 + w.score * 2.5f)); bump(s.energy, -8); addXp(w, (uint32_t)(w.score < 20 ? w.score : 20) + 2); w.wantSave = true; break; }
      if (w.t >= w.nextFlowerAt && m < 19) {
        int alive = 0; for (auto& f : w.fl) if (f.alive && !f.hit) alive++;
        if (alive < 3) for (auto& f : w.fl) if (!f.alive) {
          for (int tries = 0; tries < 12; tries++) {   // somewhere around the bird, not on the score or under a thumb at the edge
            float a = frand(w) * TAU, r = 82 + frand(w) * 72;
            float x = CX + cosf(a) * r, y = 200 + sinf(a) * r * 0.85f;
            if (y < 92 || y > 318) continue;
            bool clash = false; for (auto& o : w.fl) if (o.alive && &o != &f) { float dx = o.x - x, dy = o.y - y; if (dx * dx + dy * dy < 70 * 70) clash = true; }
            if (clash) continue;
            f.x = x; f.y = y; break;
          }
          f.alive = true; f.hit = false; f.born = w.t; f.life = 1.9f - fminf(0.6f, m * 0.025f); f.hue = rnd(w) % 4; break;
        }
        w.nextFlowerAt = w.t + 0.55f + frand(w) * 0.4f;
      }
      for (auto& f : w.fl) if (f.alive && ((!f.hit && w.t - f.born > f.life) || (f.hit && w.t - f.hitAt > 0.35f))) f.alive = false;
      break; }
    case MODE_PLAY_END: if (m > 3.0f) { setMode(w, MODE_IDLE); hearts(w, BIRD_X, BIRD_Y - 50, 4); } break;
    case MODE_SLEEP:
      if (!w.napping && !pet_isNight(w)) wake(w);
      else if (w.napping && (s.energy >= 99.5f || m > 45 * 60)) wake(w);
      else if (rnd(w) % 90 == 0 && w.t > w.peekUntil) addP(w, 5, BIRD_X + 34, BIRD_Y - 36, 14, -26, 2.2f, 1, rgb(255, 255, 255));
      break;
  }
  // --- senses ---
  if (w.shake > 0.6f) {
    if (w.shake > 1.6f && w.t > w.dizzyUntil && s.stage != STAGE_EGG) { w.dizzyUntil = w.t + 3.0f; w.sfx = SFX_DIZZY; }
    if (w.mode == MODE_SLEEP) { if (w.napping) wake(w); else { w.peekUntil = w.t + 4.0f; } }
  }
  float leanTarget = clampf(w.tiltX * 0.55f, -0.38f, 0.38f);
  w.lean += (leanTarget - w.lean) * fminf(1, dt * 4);
  if (w.t > w.blinkAt) w.blinkAt = w.t + 2.5f + frand(w) * 3.5f;
  if (rnd(w) % 120 == 0) { w.lookX = (frand(w) - 0.5f) * 1.6f; w.lookY = (frand(w) - 0.5f) * 0.8f; }
  // cards follow the finger, then settle
  float target = w.card - w.drag / PET_W;
  if (w.dragging) w.cardPos = target; else w.cardPos += (target - w.cardPos) * fminf(1, dt * 11);
  if (!w.dragging && fabsf(w.cardPos - w.card) < 0.002f) w.cardPos = (float)w.card;
  // particles
  for (int i = 0; i < w.np;) {
    Particle& p = w.p[i]; p.life -= dt;
    if (p.life <= 0) { w.p[i] = w.p[--w.np]; continue; }
    p.x += p.vx * dt; p.y += p.vy * dt;
    if (p.kind == 1) { p.vx *= 1 - dt * 3; p.vy *= 1 - dt * 3; }
    if (p.kind == 3) { p.vy += 160 * dt; }
    if (p.kind == 0) { p.x += sinf(p.life * 6 + p.size) * 12 * dt; }
    i++;
  }
}

static bool buttonsShown(const PetWorld& w) { return !w.portal && !w.updCode[0] && w.mode != MODE_PLAY && w.mode != MODE_PLAY_END && w.mode != MODE_SPLASH && w.s.stage != STAGE_EGG; }
static bool buttonsLive(const PetWorld& w) { return buttonsShown(w) && w.mode != MODE_SLEEP && w.mode != MODE_FEED; }

static float tx0, ty0, tt0; static bool moved;
static void tapAt(PetWorld& w, float x, float y);
void pet_touch(PetWorld& w, int phase, float x, float y) {
  if (phase == 0) { tx0 = x; ty0 = y; tt0 = w.t; moved = false; w.dragging = false; w.drag = 0;
    w.pressedBtn = -1;
    if (w.card == 0 && buttonsLive(w)) for (int i = 0; i < 3; i++) { float bx = CX + (i - 1) * BTN_DX; if ((x - bx) * (x - bx) + (y - BTN_Y) * (y - BTN_Y) < 34 * 34) { w.pressedBtn = i; w.pressedBtnAt = w.t; } }
    return; }
  float dx = x - tx0, dy = y - ty0;
  if (fabsf(dx) > 12 || fabsf(dy) > 12) moved = true;
  bool swipeOk = w.mode != MODE_PLAY && w.mode != MODE_PLAY_END && w.mode != MODE_SPLASH && !w.portal && !w.updCode[0];
  if (phase == 1) {
    if (!w.dragging && swipeOk && fabsf(dx) > 18 && fabsf(dx) > fabsf(dy) * 1.2f) { w.dragging = true; w.pressedBtn = -1; }
    if (w.dragging) { float d = dx; if ((w.card == 0 && d > 0) || (w.card == 2 && d < 0)) d *= 0.3f; w.drag = d; }
    return; }
  // up
  if (w.dragging) {
    if (w.drag < -60 && w.card < 2) { w.card++; w.sfx = SFX_CLICK; }
    else if (w.drag > 60 && w.card > 0) { w.card--; w.sfx = SFX_CLICK; }
    w.dragging = false; w.drag = 0; w.staticVer++;
    return; }
  w.pressedBtn = -1;
  if (!moved || (fabsf(dx) < 26 && fabsf(dy) < 26)) tapAt(w, x, y);
}

static void tapAt(PetWorld& w, float x, float y) {
  PetSave& s = w.s;
  if (w.card == 2) {   // settings rows
    float rows[4] = {150, 202, 254, 306};
    int r = -1; for (int i = 0; i < 4; i++) if (fabsf(y - rows[i]) < 24 && fabsf(x - CX) < 150) r = i;
    if (r == 0) { s.customName[0] = 0; s.nameIdx = (s.nameIdx + 1) % NNAMES; }
    else if (r == 1) { int b = s.brightness + (x < 286 ? -10 : 10);   // left of the % = darker, right = brighter
      s.brightness = (uint8_t)(b < 10 ? 10 : b > 100 ? 100 : b); }
    else if (r == 2) s.sound = !s.sound;
    else if (r == 3) s.lang = (uint8_t)((s.lang + 1) % 3);
    if (r >= 0) { w.sfx = SFX_CLICK; w.wantSave = true; w.staticVer++; }
    return;
  }
  if (w.card == 1) { w.chirpAt = w.t; w.sfx = SFX_CHIRP; return; }
  if (w.mode == MODE_SPLASH) return;
  if (w.mode == MODE_PLAY) {
    for (auto& f : w.fl) if (f.alive && !f.hit) {
      float dx = x - f.x, dy = y - f.y;
      if (dx * dx + dy * dy < 40 * 40) {
        f.hit = true; f.hitAt = w.t; w.score++; w.sfx = SFX_POP;
        Col pc[4] = {rgb(255, 255, 255), rgb(255, 150, 190), rgb(200, 170, 255), rgb(255, 214, 90)};
        for (int i = 0; i < 7; i++) { float a = frand(w) * TAU; addP(w, 3, f.x, f.y, cosf(a) * 110, sinf(a) * 110 - 60, 0.7f, 5, pc[f.hue]); }
        sparkles(w, f.x, f.y, 3, rgb(255, 240, 170));
        w.zipAt = w.t; w.zipDir = f.x > CX ? 1.f : -1.f; return;
      }
    }
    return;
  }
  if (w.mode == MODE_PLAY_END) return;
  float bx = BIRD_X, by = BIRD_Y;
  // buttons
  if (buttonsShown(w) && y > BTN_Y - 36) {
    for (int i = 0; i < 3; i++) {
      float cx = CX + (i - 1) * BTN_DX;
      if ((x - cx) * (x - cx) + (y - BTN_Y) * (y - BTN_Y) < 34 * 34) {
        if (w.mode == MODE_SLEEP) { if (i == 2 && w.napping) wake(w); else { w.peekUntil = w.t + 2.5f; } return; }
        if (w.mode != MODE_IDLE) return;
        if (i == 0) startFeed(w); else if (i == 1) startPlay(w); else startNap(w);
        return;
      }
    }
  }
  float dx = x - bx, dy = y - by;
  if (dx * dx + dy * dy < 80 * 80) {
    if (s.stage == STAGE_EGG) {
      s.hatchTaps++; w.chirpAt = w.t; w.sfx = SFX_CLICK; w.wantSave = true;
      sparkles(w, bx, by, 3, rgb(255, 245, 210), 30);
      if (s.hatchTaps >= 5) hatch(w);
      return;
    }
    if (w.mode == MODE_SLEEP) { if (w.napping) wake(w); else w.peekUntil = w.t + 2.5f; return; }
    w.heartsAt = w.t; w.chirpAt = w.t; w.sfx = SFX_CHIRP; hearts(w, bx + 10, by - 50, 3);
    bump(s.happy, 3);
    if (s.tapXpToday < 30) { s.tapXpToday++; addXp(w, 1); }
    return;
  }
  w.lookX = clampf(dx / 120, -1, 1); w.lookY = clampf(dy / 120, -1, 1);
}

// ------------------------------------------------------------------ colours of the day
struct Sky { Col c0, c1; float night; Col ink, inkSoft; };
static Sky skyFor(const PetWorld& w) {
  struct K { float h; uint32_t a, b; };
  static const K ks[] = {{0, 0x26356A, 0x0B1130}, {5.5f, 0x26356A, 0x0B1130}, {7.2f, 0xFFE3CF, 0xF19C8F}, {10, 0xE3F4FF, 0x86C2EA},
                         {16.5f, 0xE3F4FF, 0x86C2EA}, {18.6f, 0xF7DCEF, 0x9D87D8}, {20.6f, 0x37407E, 0x141A44}, {22, 0x26356A, 0x0B1130}, {24, 0x26356A, 0x0B1130}};
  float h = w.timeValid ? w.hour + w.minute / 60.0f : 12.0f;
  int i = 0; while (i < 7 && h > ks[i + 1].h) i++;
  float u = (h - ks[i].h) / fmaxf(0.01f, ks[i + 1].h - ks[i].h);
  Sky s; s.c0 = mix(ks[i].a, ks[i + 1].a, u); s.c1 = mix(ks[i].b, ks[i + 1].b, u);
  float lum = (cr(s.c0) * 0.3f + cg(s.c0) * 0.59f + cb(s.c0) * 0.11f) / 255.0f;
  s.night = clampf((0.62f - lum) / 0.3f, 0, 1);
  s.ink = mix(rgb(30, 40, 66), rgb(236, 241, 255), s.night);
  s.inkSoft = mix(rgb(30, 40, 66), rgb(200, 210, 245), s.night);
  return s;
}

// ------------------------------------------------------------------ the bird
struct Xf {
  float cx, cy, s, ca, sa;
  Xf(float x, float y, float sc, float rot) : cx(x), cy(y), s(sc), ca(cosf(rot)), sa(sinf(rot)) {}
  inline void loc(float x, float y, float& lx, float& ly) const { float dx = x - cx, dy = y - cy; lx = (dx * ca + dy * sa) / s; ly = (-dx * sa + dy * ca) / s; }
  inline void scr(float lx, float ly, float& x, float& y) const { x = cx + (lx * ca - ly * sa) * s; y = cy + (lx * sa + ly * ca) * s; }
  Box box(float x0, float y0, float x1, float y1) const {
    float xs[4], ys[4]; scr(x0, y0, xs[0], ys[0]); scr(x1, y0, xs[1], ys[1]); scr(x0, y1, xs[2], ys[2]); scr(x1, y1, xs[3], ys[3]);
    Box b{xs[0], ys[0], xs[0], ys[0]};
    for (int i = 1; i < 4; i++) { b.x0 = fminf(b.x0, xs[i]); b.y0 = fminf(b.y0, ys[i]); b.x1 = fmaxf(b.x1, xs[i]); b.y1 = fmaxf(b.y1, ys[i]); }
    return b;
  }
};
// draw a shape given in the bird's own coordinates
template <class SDF, class PAINT>
static void L(Canvas& c, const Xf& X, float x0, float y0, float x1, float y1, SDF f, PAINT p, float op = 1, float feather = 1) {
  c.draw(X.box(x0 - feather, y0 - feather, x1 + feather, y1 + feather),
         [&](float x, float y) { float lx, ly; X.loc(x, y, lx, ly); return f(lx, ly) * X.s; },
         [&](float x, float y) { float lx, ly; X.loc(x, y, lx, ly); return p(lx, ly); }, op, fmaxf(1.0f, feather * X.s));
}
template <class SDF>
static void Ls(Canvas& c, const Xf& X, float x0, float y0, float x1, float y1, SDF f, Col col, float op = 1, float feather = 1) { L(c, X, x0, y0, x1, y1, f, Solid{col}, op, feather); }

struct Pose {
  uint8_t stage = STAGE_ADULT;
  float wingOpen = 1;      // 1 = hovering blur, 0 = folded
  float flap = 1;          // blur width (zips make it wider, sadness narrower)
  float eyeOpen = 1, sadTilt = 0;
  bool happyEyes = false, closedEyes = false, dizzy = false;
  float lookX = 0, lookY = 0, beakOpen = 0, droop = 0;
};
struct Palette { Col body0, body1, body2, body3, crest, crestTip, wing0, wing1, tail0, tail1, sheen; };
static Palette paletteFor(uint8_t st) {
  if (st == STAGE_CHICK) return {0xEFFFE2, 0xB6F0C4, 0x77D4A6, 0x4FB58E, 0x7AD7A9, 0xE8FFF1, 0xFFFFFF, 0xB4E8F4, 0x5DBE97, 0xD9FBEA, 0x9FC8FF};
  if (st == STAGE_GOLDEN) return {0xFFF8D2, 0xFAD563, 0xDE9F22, 0xA8680C, 0xF0BE36, 0xFFF4C8, 0xFFFDF0, 0xFFE9A8, 0xC88516, 0xFFF1C2, 0xFFB36B};
  return {0x9BF7D6, 0x2CC7A2, 0x12887F, 0x0A5F66, 0x19A98C, 0xBFF5E4, 0xFFFFFF, 0x9ADBEE, 0x0E6C6A, 0xD3F7EE, 0x6E8BFF};
}

static void drawWingFan(Canvas& c, const Xf& X, float px, float py, float len, float wid, float a0, float a1, Col w0, Col w1, float op) {
  const int K = 6;
  for (int k = 0; k < K; k++) {
    float u = (float)k / (K - 1), a = a0 + (a1 - a0) * u;
    float wgt = 0.16f + 0.34f * (1 - sinf(PI * u));       // a fast wing is seen most at the ends of its stroke
    float dx = cosf(a), dy = sinf(a), mx = px + dx * len * 0.5f, my = py + dy * len * 0.5f;
    float tipx = px + dx * len, tipy = py + dy * len;
    L(c, X, fminf(px, tipx) - wid, fminf(py, tipy) - wid, fmaxf(px, tipx) + wid, fmaxf(py, tipy) + wid,
      [=](float x, float y) { return sdEllipse(x, y, mx, my, len * 0.5f, wid * 0.5f, a); },
      Linear(px, py, tipx, tipy, grad2(w1, w0)), op * wgt, 1.2f);
    L(c, X, fminf(px, tipx) - wid, fminf(py, tipy) - wid, fmaxf(px, tipx) + wid, fmaxf(py, tipy) + wid,
      [=](float x, float y) { return fabsf(sdEllipse(x, y, mx, my, len * 0.5f, wid * 0.5f, a)) - 0.7f; }, Solid{mix(w1, rgb(40, 90, 120), 0.35f)}, op * wgt * 0.5f);
  }
  // soft sweep glow between the two ends
  L(c, X, px - len, py - len, px + len, py + len,
    [=](float x, float y) { return sdArc(x, y, px, py, len * 0.62f, len * 0.55f, a0, a1); }, Solid{w1}, op * 0.16f, 10);
}

static void drawEye(Canvas& c, const Xf& X, float ex, float ey, float rx, float ry, const Pose& p, bool blink, const Palette& pal, float near) {
  Col dark = rgb(27, 22, 46);
  if (p.dizzy) {   // spiral eyes
    float xs[24], ys[24]; float th = 0;
    for (int i = 0; i < 24; i++) { th = i * 0.55f; float r = 1.2f + i * (fminf(rx, ry) * 0.9f / 24);
      xs[i] = ex + cosf(th) * r; ys[i] = ey + sinf(th) * r; }
    for (int i = 0; i + 1 < 24; i++) { float ax = xs[i], ay = ys[i], bx = xs[i + 1], by = ys[i + 1];
      Ls(c, X, fminf(ax, bx) - 3, fminf(ay, by) - 3, fmaxf(ax, bx) + 3, fmaxf(ay, by) + 3, [=](float x, float y) { return sdSeg(x, y, ax, ay, bx, by, 1.5f); }, dark); }
    return;
  }
  if (p.happyEyes || p.closedEyes || blink) {
    bool up = p.happyEyes && !blink && !p.closedEyes;   // ^ for happy, a soft u for closed
    float w = rx * 0.95f, hgt = up ? -ry * 0.55f : ry * 0.32f, base = ey + (up ? ry * 0.15f : 0);
    float r0 = fmaxf(1.6f, rx * 0.2f);
    float ax = ex - w, bx = ex + w, qx = ex, qy = base + hgt * 2;
    L(c, X, ex - w - 4, ey - ry, ex + w + 4, ey + ry, [=](float x, float y) {
      float d = 1e9f; float px0 = ax, py0 = base;
      for (int i = 1; i <= 10; i++) { float t = i / 10.0f, u = 1 - t; float px1 = u * u * ax + 2 * u * t * qx + t * t * bx, py1 = u * u * base + 2 * u * t * qy + t * t * base;
        d = fminf(d, sdSeg(x, y, px0, py0, px1, py1, r0)); px0 = px1; py0 = py1; }
      return d; }, Solid{dark});
    return;
  }
  float sx = p.lookX * rx * 0.16f, sy = p.lookY * ry * 0.12f;
  float cx = ex + sx, cy = ey + sy;
  // the eye: deep navy glass
  L(c, X, cx - rx, cy - ry, cx + rx, cy + ry, [=](float x, float y) { return sdEllipse(x, y, cx, cy, rx, ry); },
    Linear(cx, cy - ry, cx, cy + ry, grad3(rgb(18, 15, 36), rgb(30, 30, 66), rgb(52, 70, 140), 0.55f)));
  // warm glow low in the eye
  L(c, X, cx - rx, cy, cx + rx, cy + ry, [=](float x, float y) { return fmaxf(sdEllipse(x, y, cx, cy + ry * 0.5f, rx * 0.62f, ry * 0.36f), sdEllipse(x, y, cx, cy, rx, ry)); },
    Solid{rgb(110, 150, 255)}, 0.42f, 2.5f);
  // highlights
  float hx = cx - rx * 0.28f + p.lookX * rx * 0.1f, hy = cy - ry * 0.36f;
  Ls(c, X, hx - rx, hy - rx, hx + rx, hy + rx, [=](float x, float y) { return sdCircle(x, y, hx, hy, rx * 0.36f); }, rgb(255, 255, 255));
  float h2x = cx + rx * 0.34f, h2y = cy + ry * 0.34f;
  Ls(c, X, h2x - rx, h2y - rx, h2x + rx, h2y + rx, [=](float x, float y) { return sdCircle(x, y, h2x, h2y, rx * 0.15f); }, rgb(255, 255, 255), 0.9f);
  // lid: body-coloured, slanting down at the outer side when sad
  float open = p.eyeOpen;
  if (open < 0.98f) {
    float lidY = cy - ry + 2 * ry * (1 - open), tilt = p.sadTilt * (near > 0 ? -1.0f : 1.0f);
    float nx = sinf(tilt), ny = -cosf(tilt);   // normal pointing up out of the lid line
    L(c, X, cx - rx - 2, cy - ry - 2, cx + rx + 2, cy + ry + 2, [=](float x, float y) {
      float dl = (x - cx) * nx + (y - lidY) * ny; return fmaxf(sdEllipse(x, y, cx, cy, rx + 0.8f, ry + 0.8f), -dl); },
      Radial(-18, -26, 100, grad4(pal.body0, 0, pal.body1, 0.45f, pal.body2, 0.8f, pal.body3, 1)));
    L(c, X, cx - rx - 2, cy - ry - 2, cx + rx + 2, cy + ry + 2, [=](float x, float y) {
      float dl = (x - cx) * nx + (y - lidY) * ny; return fmaxf(sdEllipse(x, y, cx, cy, rx + 0.8f, ry + 0.8f), fabsf(dl) - 0.9f); }, Solid{dark}, 0.55f);
  }
}

// cx, cy: centre of the body on screen; sc: size (1 = adult at 54 px radius)
static void drawBird(Canvas& c, float cx, float cy, float sc, float lean, const Pose& p, float t, float blink01) {
  Palette pal = paletteFor(p.stage);
  bool chick = p.stage == STAGE_CHICK, golden = p.stage == STAGE_GOLDEN;
  Xf X(cx, cy, sc, lean);
  const float R = chick ? 46 : 54;
  Radial body(-18, -26, R * 1.85f, grad4(pal.body0, 0, pal.body1, 0.42f, pal.body2, 0.78f, pal.body3, 1));
  float droop = p.droop;

  if (golden) {   // warm halo and slow orbiting sparkles
    c.circle(cx, cy, 96 * sc, rgb(255, 214, 110), 0.30f, 70 * sc);
    for (int i = 0; i < 3; i++) { float a = t * 0.8f + i * TAU / 3; float sx = cx + cosf(a) * 86 * sc, sy = cy + sinf(a) * 66 * sc;
      c.sparkle(sx, sy, (7 + 3 * sinf(t * 3 + i)) * sc, rgb(255, 244, 200), 0.9f, a); }
  }
  // far wing (behind the body)
  float fan = 0.32f * p.flap;
  if (p.wingOpen > 0.5f) {
    float ph = sinf(t * 9.0f) * 0.06f;
    drawWingFan(c, X, 2, -R * 0.42f, chick ? 40 : 66, chick ? 13 : 15, (-150 * DEG) - fan + ph, (-72 * DEG) + fan * 0.6f + ph, pal.wing0, mix(pal.wing1, pal.sheen, 0.25f), 0.85f);
  }
  // tail
  if (chick) {
    Ls(c, X, -60, 10, -10, 60, [=](float x, float y) { return sdEllipse(x, y, -34, 36, 13, 6.5f, 0.8f); }, pal.tail0);
  } else {
    L(c, X, -80, 10, -10, 80, [=](float x, float y) { return sdEllipse(x, y, -36, 50, 22, 6.5f, 1.08f); },
      Linear(-26, 32, -48, 70, grad3(pal.tail0, mix(pal.tail0, pal.body3, 0.5f), pal.tail1, 0.62f)));
    L(c, X, -80, 10, -10, 80, [=](float x, float y) { return sdEllipse(x, y, -48, 38, 25, 7, 0.6f); },
      Linear(-30, 26, -70, 52, grad3(pal.tail0, pal.tail0, pal.tail1, 0.66f)));
  }
  // feet (tucked while hovering)
  Col foot = rgb(58, 48, 66);
  Ls(c, X, -16, R - 10, 16, R + 12, [=](float x, float y) { return fminf(sdSeg(x, y, -6, R - 6, -9, R + 5, 2.6f), sdSeg(x, y, 7, R - 5, 6, R + 6, 2.6f)); }, foot);
  // crest (behind the head)
  {
    float d = droop * 10;
    if (chick) {
      float ax = 2, ay = -R + 4; float qx = 10, qy = -R - 16 + d, bx = -4, by = -R - 14 + d * 1.2f;
      L(c, X, -20, -R - 26, 24, -R + 10, [=](float x, float y) {
        float dd = 1e9f, px0 = ax, py0 = ay; for (int i = 1; i <= 10; i++) { float tt = i / 10.f, u = 1 - tt;
          float px1 = u * u * ax + 2 * u * tt * qx + tt * tt * bx, py1 = u * u * ay + 2 * u * tt * qy + tt * tt * by;
          dd = fminf(dd, sdTaper(x, y, px0, py0, px1, py1, 3.6f - 2.2f * (i - 1) / 10, 3.6f - 2.2f * i / 10)); px0 = px1; py0 = py1; }
        return dd; }, Linear(ax, ay, bx, by, grad2(pal.crest, pal.crestTip)));
    } else {
      struct F { float ax, ay, qx, qy, bx, by, r0; };
      F fs[3] = {{4, -R + 6, 2, -R - 13, -10, -R - 21 + d, 4.6f}, {-4, -R + 6, -14, -R - 10, -28, -R - 14 + d * 1.3f, 4.2f}, {-10, -R + 8, -24, -R - 2, -38, -R - 2 + d * 1.5f, 3.6f}};
      for (int k = 2; k >= 0; k--) {
        F f = fs[k];
        L(c, X, f.bx - 8, f.by - 8, f.ax + 10, f.ay + 8, [=](float x, float y) {
          float dd = 1e9f, px0 = f.ax, py0 = f.ay; for (int i = 1; i <= 10; i++) { float tt = i / 10.f, u = 1 - tt;
            float px1 = u * u * f.ax + 2 * u * tt * f.qx + tt * tt * f.bx, py1 = u * u * f.ay + 2 * u * tt * f.qy + tt * tt * f.by;
            dd = fminf(dd, sdTaper(x, y, px0, py0, px1, py1, f.r0 * (1 - 0.7f * (i - 1) / 10), f.r0 * (1 - 0.7f * i / 10))); px0 = px1; py0 = py1; }
          return dd; }, Linear(f.ax, f.ay, f.bx, f.by, grad3(pal.body2, pal.crest, pal.crestTip, 0.45f)));
      }
    }
  }
  // body (the chick is fluffy on top)
  auto bodySd = [=](float x, float y) {
    float d = sdCircle(x, y, 0, 0, R);
    if (chick) for (int i = 0; i < 9; i++) { float a = (-160 + i * 17.5f) * DEG; d = fminf(d, sdCircle(x, y, cosf(a) * (R - 2), sinf(a) * (R - 2), 6.5f)); }
    return d; };
  L(c, X, -R - 8, -R - 8, R + 8, R + 8, bodySd, body);
  // iridescent sheen on the back, and a soft top light
  L(c, X, -R, -R, R, R, [=](float x, float y) { return fmaxf(sdEllipse(x, y, -R * 0.36f, -R * 0.5f, R * 0.66f, R * 0.4f, -0.6f), bodySd(x, y)); }, Solid{pal.sheen}, golden ? 0.18f : 0.24f, 9);
  L(c, X, -R, -R, R, R, [=](float x, float y) { return sdEllipse(x, y, -R * 0.42f, -R * 0.56f, R * 0.30f, R * 0.15f, -0.62f); }, Solid{rgb(255, 255, 255)}, 0.42f, 5);
  // throat: a ruby gorget band under the eyes (the belly covers its lower half), rosy cheeks on the chick
  if (!chick) {
    L(c, X, -10, -R * 0.4f, R, R * 0.6f, [=](float x, float y) { return fmaxf(sdEllipse(x, y, R * 0.5f, R * 0.06f, R * 0.52f, R * 0.33f, -0.2f), bodySd(x, y) + 0.6f); },
      Radial(R * 0.7f, -R * 0.1f, R * 0.75f, grad3(rgb(255, 120, 186), rgb(226, 34, 110), rgb(140, 20, 84), 0.55f)));
    for (int k = 0; k < 4; k++) { float gx = R * (0.32f + k * 0.14f), gy = -R * (0.12f - k * 0.015f);   // tiny glints like feather scales
      Ls(c, X, gx - 5, gy - 5, gx + 5, gy + 5, [=](float x, float y) { return sdEllipse(x, y, gx, gy, 3.2f, 1.4f, -0.3f); }, rgb(255, 214, 236), 0.55f, 1.2f); }
  }
  // belly
  L(c, X, -R, -R * 0.3f, R, R, [=](float x, float y) { return fmaxf(sdEllipse(x, y, R * 0.2f, R * 0.5f, R * 0.74f, R * 0.56f, -0.15f), bodySd(x, y) + 0.6f); },
    Linear(0, R * 0.05f, 0, R, grad2(golden ? rgb(255, 249, 226) : rgb(255, 248, 234), golden ? rgb(247, 214, 150) : rgb(244, 212, 178))), 1, 1.6f);
  if (chick) Ls(c, X, -10, -10, R, R * 0.5f, [=](float x, float y) { return sdEllipse(x, y, R * 0.18f, R * 0.08f, R * 0.17f, R * 0.1f); }, rgb(255, 128, 150), 0.5f, 3);
  // eyes (near one bigger, far one turned away)
  bool blink = blink01 > 0;
  if (chick) { drawEye(c, X, R * 0.27f, -R * 0.2f, 14.5f, 16.5f, p, blink, pal, 1); drawEye(c, X, R * 0.79f, -R * 0.22f, 9.5f, 14.5f, p, blink, pal, -1); }
  else { drawEye(c, X, R * 0.26f, -R * 0.3f, 13, 15, p, blink, pal, 1); drawEye(c, X, R * 0.75f, -R * 0.31f, 9, 13.5f, p, blink, pal, -1); }
  // beak: long, thin, slightly curved; opens to chirp
  {
    float bx0 = chick ? R * 0.9f : R * 0.88f, by0 = chick ? -R * 0.04f : -R * 0.08f;
    float len = chick ? 30 : 64, r0 = chick ? 5.5f : 5;
    float open = p.beakOpen;
    float aU = -0.04f - open * 0.16f + droop * 0.18f, aL = 0.10f + open * 0.2f + droop * 0.18f;
    auto beak = [&](float ang, float L0, float rr0, float rr1, Col col0, Col col1) {
      float ex = bx0 + cosf(ang) * L0, ey = by0 + sinf(ang) * L0, qx = bx0 + cosf(ang - 0.08f) * L0 * 0.55f, qy = by0 + sinf(ang - 0.08f) * L0 * 0.55f;
      L(c, X, fminf(bx0, ex) - 8, fminf(by0, ey) - 8, fmaxf(bx0, ex) + 8, fmaxf(by0, ey) + 8, [=](float x, float y) {
        float dd = 1e9f, px0 = bx0, py0 = by0; for (int i = 1; i <= 8; i++) { float tt = i / 8.f, u = 1 - tt;
          float px1 = u * u * bx0 + 2 * u * tt * qx + tt * tt * ex, py1 = u * u * by0 + 2 * u * tt * qy + tt * tt * ey;
          dd = fminf(dd, sdTaper(x, y, px0, py0, px1, py1, rr0 + (rr1 - rr0) * (i - 1) / 8, rr0 + (rr1 - rr0) * i / 8)); px0 = px1; py0 = py1; }
        return dd; }, Linear(bx0, by0 - rr0, bx0, by0 + rr0, grad2(col0, col1)));
    };
    if (open > 0.05f) beak(aL, len * 0.82f, r0 * 0.75f, 1.0f, rgb(80, 64, 88), rgb(46, 36, 54));
    beak(aU, len, r0, chick ? 2.0f : 1.2f, rgb(88, 76, 102), rgb(34, 28, 42));
  }
  // near wing
  if (p.wingOpen > 0.5f) {
    float ph = sinf(t * 9.0f + 1.3f) * 0.07f;
    drawWingFan(c, X, -R * 0.16f, -R * 0.28f, chick ? 42 : 72, chick ? 14 : 16, (-178 * DEG) - fan + ph, (-100 * DEG) + fan * 0.7f + ph, pal.wing0, pal.wing1, 1.0f);
  } else {   // folded along the side
    L(c, X, -R, -10, R * 0.4f, R, [=](float x, float y) { return sdEllipse(x, y, -R * 0.25f, R * 0.18f, R * 0.68f, R * 0.27f, 0.42f); },
      Linear(R * 0.2f, 0, -R * 0.8f, R * 0.5f, grad3(pal.body1, pal.body2, pal.body3, 0.5f)));
    for (int k = 0; k < 3; k++) { float o = k * 6.0f;
      Ls(c, X, -R, 0, R * 0.2f, R * 0.8f, [=](float x, float y) { return sdTaper(x, y, -R * 0.05f - o, R * 0.06f + o * 0.6f, -R * 0.78f - o * 0.3f, R * 0.4f + o * 0.6f, 1.1f, 0.5f); }, pal.body0, 0.35f); }
  }
}

// ------------------------------------------------------------------ props
static void drawEgg(Canvas& c, float cx, float cy, float sc, float wob, int cracks, float t) {
  Xf X(cx, cy, sc, wob);
  auto eggSd = [](float x, float y) { float k = 1 + 0.16f * clampf(-y / 50, -1, 1); return sdEllipse(x * k, y, 0, 0, 39, 50) / fmaxf(k, 1.0f); };
  L(c, X, -46, -56, 46, 56, eggSd, Radial(-14, -22, 78, grad3(rgb(255, 253, 246), rgb(246, 232, 208), rgb(214, 190, 158), 0.55f)));
  struct S { float x, y, r; } sp[] = {{-14, -20, 4.5f}, {10, -30, 3}, {18, -6, 5}, {-22, 8, 3.5f}, {4, 14, 4}, {-6, -38, 2.6f}, {24, 18, 2.8f}, {-14, 30, 3.2f}, {12, 34, 2.4f}};
  for (auto& s : sp) Ls(c, X, s.x - 6, s.y - 6, s.x + 6, s.y + 6, [=](float x, float y) { return fmaxf(sdEllipse(x, y, s.x, s.y, s.r * 1.2f, s.r, 0.5f), eggSd(x, y)); }, rgb(88, 170, 150), 0.42f, 1.2f);
  L(c, X, -30, -46, 0, -10, [=](float x, float y) { return sdEllipse(x, y, -15, -28, 9, 15, 0.4f); }, Solid{rgb(255, 255, 255)}, 0.55f, 4);
  if (cracks > 0) {
    float xs[7] = {-26, -15, -8, 2, 9, 18, 27}, ys[7] = {-6, -14, -4, -15, -5, -13, -3};
    int n = 1 + cracks * 6 / 5; if (n > 7) n = 7;
    for (int i = 0; i + 1 < n; i++) { float ax = xs[i], ay = ys[i], bx = xs[i + 1], by = ys[i + 1];
      Ls(c, X, fminf(ax, bx) - 3, fminf(ay, by) - 3, fmaxf(ax, bx) + 3, fmaxf(ay, by) + 3, [=](float x, float y) { return sdSeg(x, y, ax, ay, bx, by, 1.3f); }, rgb(110, 80, 58), 0.9f); }
  }
}
static void drawNest(Canvas& c, float cx, float cy, bool front) {
  Col twig = rgb(150, 104, 66), twigL = rgb(196, 150, 104), dark = rgb(84, 56, 36);
  if (!front) {
    c.draw(boxe(cx, cy, 74, 30), [=](float x, float y) { return sdEllipse(x, y, cx, cy, 72, 26); }, Linear(cx, cy - 26, cx, cy + 26, grad2(rgb(120, 82, 52), rgb(78, 52, 33))));
    c.draw(boxe(cx, cy - 6, 58, 14), [=](float x, float y) { return sdEllipse(x, y, cx, cy - 6, 56, 13); }, Linear(cx, cy - 18, cx, cy + 6, grad2(rgb(60, 40, 26), rgb(92, 64, 40))));
    return;
  }
  // front half of the bowl with woven twigs and a little moss
  c.draw(Box{cx - 76, cy - 4, cx + 76, cy + 30}, [=](float x, float y) { return fmaxf(sdEllipse(x, y, cx, cy + 2, 72, 24), cy - 2 - y); },
         Linear(cx, cy - 2, cx, cy + 26, grad3(twigL, twig, rgb(96, 64, 40), 0.4f)));
  for (int i = 0; i < 6; i++) {
    float y0 = cy + 1 + i * 4.0f, wv = 64 - i * 7.0f;
    c.curve(cx - wv, y0 + 2, cx, y0 + 9 + (i & 1) * 3, cx + wv, y0 - 1, 1.6f, 1.6f, i & 1 ? twigL : dark, 0.55f);
  }
  c.seg(cx + 52, cy - 2, cx + 82, cy - 12, 1.8f, twig); c.seg(cx - 58, cy + 2, cx - 84, cy - 6, 1.6f, twigL);
  c.ellipse(cx - 34, cy + 2, 12, 5, 0.1f, rgb(118, 180, 104), 0.85f); c.ellipse(cx + 26, cy + 4, 10, 4, -0.15f, rgb(140, 196, 118), 0.85f);
}
static void drawBranch(Canvas& c, float cx, float cy) {   // the sleeping perch, coming in from the left edge
  c.draw(Box{cx - 230, cy - 14, cx + 70, cy + 14}, [=](float x, float y) { return sdTaper(x, y, cx - 230, cy + 6, cx + 62, cy - 2, 9, 4.5f); },
         Linear(cx, cy - 8, cx, cy + 8, grad3(rgb(150, 106, 72), rgb(112, 76, 50), rgb(76, 50, 34), 0.5f)));
  c.seg(cx - 60, cy + 3, cx - 98, cy - 26, 3.2f, rgb(112, 76, 50));
  Col l0 = rgb(92, 190, 132), l1 = rgb(58, 148, 104);
  c.draw(boxc(cx - 104, cy - 36, 20), [=](float x, float y) { return sdEllipse(x, y, cx - 104, cy - 36, 18, 8, -0.9f); }, Linear(cx - 112, cy - 44, cx - 96, cy - 28, grad2(l0, l1)));
  c.draw(boxc(cx - 140, cy + 14, 20), [=](float x, float y) { return sdEllipse(x, y, cx - 140, cy + 14, 17, 7.5f, 0.6f); }, Linear(cx - 150, cy + 8, cx - 130, cy + 20, grad2(l0, l1)));
  c.draw(boxc(cx + 40, cy + 10, 16), [=](float x, float y) { return sdEllipse(x, y, cx + 40, cy + 10, 14, 6, 0.7f); }, Linear(cx + 32, cy + 4, cx + 48, cy + 16, grad2(l0, l1)));
}
// fuchsia-like trumpet flower hanging from a stem; (mx,my) is its mouth, where the beak goes
static void drawFuchsia(Canvas& c, float mx, float my, float g, float t) {
  if (g <= 0.01f) return;
  const float k = 1.45f * (0.55f + 0.45f * g), ux = -0.45f, uy = 0.893f;     // flower axis points down-left at the bird
  float sway = sinf(t * 1.6f) * 1.5f;
  mx += sway;
  float jx = mx - ux * 26 * k, jy = my - uy * 26 * k;                         // where sepals, bell and tube meet
  float tx = jx + 12 * k, ty = jy - 30 * k;                                    // top of the tube
  c.curve(mx + 104, my - 190, mx + 66, my - 112, tx, ty - 4, 3.0f, 2.2f, rgb(70, 150, 98), g);
  c.draw(boxc(mx + 74, my - 120, 22), [=](float x, float y) { return sdEllipse(x, y, mx + 74, my - 122, 17, 7, -0.7f); }, Linear(mx + 60, my - 128, mx + 88, my - 114, grad2(rgb(110, 200, 130), rgb(64, 150, 100))), g);
  c.draw(Box{tx - 12, ty - 8, jx + 12, jy + 8}, [=](float x, float y) { return sdTaper(x, y, tx, ty, jx, jy, 3.6f * k, 5.4f * k); },
         Linear(tx, ty, jx, jy, grad2(rgb(255, 120, 160), rgb(232, 40, 104))), g);
  // four sepals flaring back
  const float sa[4] = {2.05f, 0.55f, 3.35f, -0.55f}, sl[4] = {30, 30, 24, 24};
  for (int i = 0; i < 4; i++) {
    float base = atan2f(uy, ux) + sa[i] * (i < 2 ? 1 : 1);
    float L0 = sl[i] * k * g, ex = jx + cosf(base) * L0, ey = jy + sinf(base) * L0;
    float qx = jx + cosf(base - 0.35f) * L0 * 0.6f, qy = jy + sinf(base - 0.35f) * L0 * 0.6f;
    c.curve(jx, jy, qx, qy, ex, ey, 5.2f * k, 0.9f * k, i < 2 ? rgb(255, 72, 124) : rgb(236, 52, 108), g);
  }
  // the purple bell, three petals
  for (int i = -1; i <= 1; i++) {
    float a = atan2f(uy, ux) + i * 0.32f, cx = jx + cosf(a) * 14 * k, cy = jy + sinf(a) * 14 * k;
    c.draw(boxc(cx, cy, 18 * k), [=](float x, float y) { return sdEllipse(x, y, cx, cy, 14 * k, 8.5f * k, a); },
           Radial(jx, jy, 30 * k, grad3(rgb(214, 150, 255), rgb(156, 76, 214), rgb(104, 40, 164), 0.6f)), g);
  }
  // stamens past the mouth
  for (int i = -1; i <= 1; i++) {
    float a = atan2f(uy, ux) + i * 0.12f, L0 = (34 + (i == 0 ? 8 : 0)) * k * g;
    float ex = jx + cosf(a) * L0, ey = jy + sinf(a) * L0;
    c.seg(jx + ux * 18 * k, jy + uy * 18 * k, ex, ey, 0.8f, rgb(255, 196, 222), g);
    c.circle(ex, ey, 2.1f * k * 0.8f, rgb(255, 214, 80), g);
  }
}
static void drawDaisy(Canvas& c, float x, float y, float s, uint8_t hue, float op, float droop) {
  Col pet[4] = {rgb(255, 255, 255), rgb(255, 154, 196), rgb(196, 170, 255), rgb(255, 220, 110)};
  Col pet2[4] = {rgb(230, 236, 255), rgb(255, 110, 160), rgb(150, 120, 240), rgb(255, 180, 60)};
  c.circle(x, y + 3, 26 * s, rgb(40, 40, 80), 0.10f * op, 10 * s);
  for (int i = 0; i < 8; i++) {
    float a = i * TAU / 8 + 0.2f, px = x + cosf(a) * 12 * s, py = y + sinf(a) * 12 * s + droop * 6 * s * (sinf(a) + 1);
    c.draw(boxc(px, py, 12 * s), [=](float xx, float yy) { return sdEllipse(xx, yy, px, py, 10 * s, 5 * s, a); }, Linear(x, y, x + cosf(a) * 22 * s, y + sinf(a) * 22 * s, grad2(pet2[hue], pet[hue])), op);
  }
  c.draw(boxc(x, y, 8 * s), [=](float xx, float yy) { return sdCircle(xx, yy, x, y, 6.5f * s); }, Radial(x - 2 * s, y - 2 * s, 8 * s, grad2(rgb(255, 222, 110), rgb(236, 150, 30))), op);
}

// ------------------------------------------------------------------ icons
static void iconWifi(Canvas& c, float x, float y, int bars, Col ink) {
  for (int i = 0; i < 3; i++) { float r = 4.5f + i * 4.5f; bool on = bars >= i + 2;
    c.arc(x, y, r, 2.4f, -135 * DEG, -45 * DEG, ink, on ? 0.9f : 0.22f); }
  c.circle(x, y, 2.0f, ink, bars >= 1 ? 0.9f : 0.22f);
  if (bars < 0) c.seg(x - 9, y - 13, x + 8, y + 2, 1.3f, ink, 0.7f);
}
static void iconBattery(Canvas& c, float x, float y, float lvl, bool chg, Col ink) {
  c.fill(Box{x - 12, y - 6.5f, x + 12, y + 6.5f}, [=](float xx, float yy) { return fabsf(sdRoundBox(xx, yy, x - 1, y, 10, 5.5f, 3)) - 0.9f; }, ink, 0.85f);
  c.roundBox(x + 10.5f, y, 1.5f, 2.5f, 1.2f, ink, 0.85f);
  if (lvl >= 0) {
    Col f = lvl < 0.15f ? rgb(255, 92, 92) : lvl < 0.35f ? rgb(255, 190, 70) : rgb(64, 214, 150);
    float wdt = 16.4f * clampf(lvl, 0.06f, 1);
    c.roundBox(x - 9.2f + wdt * 0.5f, y, wdt * 0.5f, 3.4f, 1.6f, f);
  }
  if (chg) { float xs[6] = {x + 1, x - 4, x - 0.5f, x - 2, x + 3.5f, x}, ys[6] = {y - 8, y + 1, y + 1, y + 8, y - 1.5f, y - 1.5f}; c.poly(xs, ys, 6, rgb(255, 214, 70)); }
}
static void iconDrop(Canvas& c, float x, float y, float s, Col col) {
  c.fill(boxc(x, y, 8 * s), [=](float xx, float yy) { float d = sdCircle(xx, yy, x, y + 1.5f * s, 4.2f * s); float xs2[3] = {x - 3.6f * s, x + 3.6f * s, x}, ys2[3] = {y, y, y - 6.5f * s}; return fminf(d, sdPoly(xx, yy, xs2, ys2, 3)); }, col);
}
static void iconBolt(Canvas& c, float x, float y, float s, Col col) {
  float xs[6] = {x + 1.5f * s, x - 4 * s, x - 0.3f * s, x - 1.8f * s, x + 4 * s, x + 0.3f * s}, ys[6] = {y - 7 * s, y + 1 * s, y + 1 * s, y + 7 * s, y - 1.2f * s, y - 1.2f * s};
  c.poly(xs, ys, 6, col);
}
static void iconFlower(Canvas& c, float x, float y, float s, float op) {
  for (int i = 0; i < 5; i++) { float a = i * TAU / 5 - PI / 2, px = x + cosf(a) * 7 * s, py = y + sinf(a) * 7 * s;
    c.draw(boxc(px, py, 8 * s), [=](float xx, float yy) { return sdEllipse(xx, yy, px, py, 7 * s, 5 * s, a); }, Radial(x, y, 13 * s, grad2(rgb(255, 120, 168), rgb(255, 72, 128))), op); }
  c.circle(x, y, 4.6f * s, rgb(255, 196, 60), op);
}
static void iconBall(Canvas& c, float x, float y, float s, float op) {
  float r = 11.5f * s;
  c.draw(boxc(x, y, r), [=](float xx, float yy) { return sdCircle(xx, yy, x, y, r); }, Radial(x - 4 * s, y - 5 * s, r * 1.9f, grad3(rgb(140, 220, 255), rgb(64, 150, 255), rgb(40, 96, 210), 0.5f)), op);
  c.draw(boxc(x, y, r), [=](float xx, float yy) { return fmaxf(fabsf(sdCircle(xx, yy, x - 15 * s, y + 9 * s, 17 * s)) - 2.6f * s, sdCircle(xx, yy, x, y, r - 0.5f)); }, Solid{rgb(255, 214, 80)}, op);
  c.draw(boxc(x, y, r), [=](float xx, float yy) { return fmaxf(fabsf(sdCircle(xx, yy, x + 17 * s, y - 11 * s, 17 * s)) - 2.6f * s, sdCircle(xx, yy, x, y, r - 0.5f)); }, Solid{rgb(255, 104, 120)}, op);
  c.ellipse(x - 4 * s, y - 5.5f * s, 3.6f * s, 2.2f * s, -0.6f, rgb(255, 255, 255), 0.7f * op);
}
static void iconMoon(Canvas& c, float x, float y, float s, float op) {
  float r = 11.5f * s;
  c.draw(boxc(x, y, r), [=](float xx, float yy) { return fmaxf(sdCircle(xx, yy, x, y, r), -sdCircle(xx, yy, x + 6 * s, y - 4.5f * s, r * 0.86f)); },
         Radial(x - 5 * s, y + 3 * s, r * 1.6f, grad2(rgb(255, 240, 186), rgb(246, 196, 92))), op);
  c.sparkle(x + 8 * s, y + 4 * s, 3.6f * s, rgb(255, 236, 170), op);
}

// ------------------------------------------------------------------ static layer
uint32_t pet_staticKey(const PetWorld& w) {
  uint32_t k = 2166136261u;
  auto mixk = [&](uint32_t v) { k = (k ^ v) * 16777619u; };
  const PetSave& s = w.s;
  mixk((uint32_t)lroundf(w.cardPos * PET_W)); mixk(w.mode == MODE_PLAY || w.mode == MODE_PLAY_END || w.mode == MODE_SPLASH);
  mixk(w.timeValid ? w.hour * 60 + w.minute : 9999); mixk(w.wifiBars + 8); mixk(w.linked); mixk(w.portal); mixk(w.updCode[0]);
  mixk(w.battery < 0 ? 999 : (uint32_t)(w.battery * 20)); mixk(w.charging);
  mixk((uint32_t)s.nectar); mixk((uint32_t)s.happy); mixk((uint32_t)s.energy); mixk(s.stage); mixk(s.lang); mixk(s.sound); mixk(s.brightness);
  mixk(s.nameIdx); mixk(s.customName[0]); mixk(w.mode == MODE_SLEEP); mixk(w.mode == MODE_FEED);
  if (w.cardPos > 0.01f) { mixk(pet_level(s)); mixk((uint32_t)(levelProgress(s) * 100)); mixk(s.tapsHelped); mixk(s.ageSec / 3600); }
  return k;
}

static void drawSky(Canvas& c, const PetWorld& w, const Sky& sk) {
  // radial sky, straight into the buffer (the biggest fill of all, so no per-pixel coverage work)
  for (int y = c.clipY0; y < c.clipY1; y++) {
    uint32_t* row = c.px + y * c.w; float dy = y + 0.5f - 130;
    for (int x = c.clipX0; x < c.clipX1; x++) { float dx = x + 0.5f - CX; float u = sqrtf(dx * dx + dy * dy) * (1.0f / 330); u = u * u * (3 - 2 * u); row[x] = mix(sk.c0, sk.c1, u); }
  }
  c.markRows(c.clipY0, c.clipY1);
  c.circle(118, 92, 120, rgb(255, 255, 255), 0.30f * (1 - sk.night), 120);   // soft daylight from the top left
  struct B { float x, y, r, a; } bk[] = {{86, 150, 34, 0.10f}, {336, 118, 22, 0.12f}, {318, 262, 44, 0.07f}, {120, 268, 18, 0.10f}, {262, 74, 12, 0.14f}};
  for (auto& b : bk) c.circle(b.x, b.y, b.r, rgb(255, 255, 255), b.a * (1 - sk.night * 0.4f), 3);
  if (sk.night > 0.05f) {   // stars
    uint32_t sd = 777;
    for (int i = 0; i < 46; i++) {
      sd = sd * 1664525u + 1013904223u; float x = 20 + (sd >> 8) % 372; sd = sd * 1664525u + 1013904223u; float y = 20 + (sd >> 8) % 300;
      sd = sd * 1664525u + 1013904223u; float r = 0.7f + ((sd >> 8) % 100) / 100.0f;
      if ((x - CX) * (x - CX) + (y - CY) * (y - CY) > 186 * 186) continue;
      if (r > 1.5f) c.sparkle(x, y, r * 2.6f, rgb(255, 250, 225), 0.8f * sk.night); else c.circle(x, y, r, rgb(255, 255, 255), 0.75f * sk.night);
    }
  }
}

static void drawRing(Canvas& c, const PetWorld& w, const Sky& sk) {
  const PetSave& s = w.s;
  struct A { float a0, a1, v; Col c0, c1; int dir; } arcs[3] = {
    {ARC_N0, ARC_N1, floorf(s.nectar) / 100, rgb(255, 96, 138), rgb(255, 160, 96), 1},     // whole percents, as in pet_staticKey
    {ARC_H0, ARC_H1, floorf(s.happy) / 100, rgb(255, 186, 40), rgb(255, 222, 92), 0},
    {ARC_E0, ARC_E1, floorf(s.energy) / 100, rgb(70, 220, 186), rgb(84, 164, 255), -1}};
  for (auto& a : arcs) {
    c.arc(CX, CY, RING_R, RING_TH, a.a0, a.a1, sk.ink, 0.13f);
    float v = clampf(a.v, 0, 1); if (v < 0.015f) continue;
    float b0, b1, span = (a.a1 - a.a0) * v;
    if (a.dir > 0) { b0 = a.a0; b1 = a.a0 + span; } else if (a.dir < 0) { b0 = a.a1 - span; b1 = a.a1; } else { float m = (a.a0 + a.a1) * 0.5f; b0 = m - span * 0.5f; b1 = m + span * 0.5f; }
    float ex0 = CX + cosf(b0) * RING_R, ey0 = CY + sinf(b0) * RING_R, ex1 = CX + cosf(b1) * RING_R, ey1 = CY + sinf(b1) * RING_R;
    Grad g = grad2(a.dir < 0 ? a.c1 : a.c0, a.dir < 0 ? a.c0 : a.c1);
    c.draw(boxc(CX, CY, RING_R + RING_TH), [=](float x, float y) { return sdArc(x, y, CX, CY, RING_R, RING_TH, b0, b1); }, Linear(ex0, ey0, ex1, ey1, g));
    c.draw(boxc(CX, CY, RING_R + RING_TH), [=](float x, float y) { return sdArc(x, y, CX, CY, RING_R - 2.2f, 2.6f, b0 + 0.02f, b1 - 0.02f); }, Solid{rgb(255, 255, 255)}, 0.32f);
  }
  // little marks just inside each bar
  float r = RING_R - 22;
  iconDrop(c, CX + cosf(191 * DEG) * r, CY + sinf(191 * DEG) * r, 1.1f, rgb(255, 110, 140));
  c.heart(CX, CY + r + 1, 11, rgb(255, 176, 40));
  iconBolt(c, CX + cosf(-11 * DEG) * r, CY + sinf(-11 * DEG) * r, 1.05f, rgb(60, 196, 200));
}

static void drawTopRow(Canvas& c, const PetWorld& w, const Sky& sk) {
  char tbuf[8]; if (w.timeValid) snprintf(tbuf, sizeof tbuf, "%d:%02d", w.hour, w.minute); else snprintf(tbuf, sizeof tbuf, "--:--");
  c.text(F18, CX, 50, tbuf, sk.ink, CENTER, 0.92f);
  iconWifi(c, CX - 52, 49, w.portal ? 0 : w.wifiBars, sk.ink);
  // phone link: a filled green dot when the phone has the board, a hollow one when not
  if (w.linked) { c.circle(CX + 44, 44, 4.2f, rgb(64, 214, 150)); c.circle(CX + 44, 44, 8, rgb(64, 214, 150), 0.25f, 5); }
  else c.fill(boxc(CX + 44, 44, 6), [=](float x, float y) { return fabsf(sdCircle(x, y, CX + 44, 44, 3.6f)) - 1.1f; }, sk.ink, 0.6f);
  iconBattery(c, CX + 70, 44, w.battery < 0 ? -1.0f : floorf(w.battery * 20) / 20, w.charging, sk.ink);
}

static void drawButtons(Canvas& c, const PetWorld& w, const Sky& sk) {
  bool live = buttonsLive(w);
  for (int i = 0; i < 3; i++) {
    float x = CX + (i - 1) * BTN_DX, y = BTN_Y;
    c.circle(x, y + 4, BTN_R + 2, mix(rgb(20, 30, 70), sk.c1, 0.3f), 0.22f, 10);
    c.draw(boxc(x, y, BTN_R), [=](float xx, float yy) { return sdCircle(xx, yy, x, y, BTN_R); },
           Linear(x, y - BTN_R, x, y + BTN_R, grad2(mix(rgb(255, 255, 255), sk.c0, sk.night * 0.7f), mix(rgb(244, 246, 255), sk.c1, 0.25f + sk.night * 0.5f))), sk.night > 0.5f ? 0.32f : 0.86f);
    c.fill(boxc(x, y, BTN_R + 1), [=](float xx, float yy) { return fabsf(sdCircle(xx, yy, x, y, BTN_R - 0.8f)) - 0.8f; }, rgb(255, 255, 255), 0.55f);
    float op = live ? 1.0f : 0.38f;
    if (i == 0) iconFlower(c, x, y, 1.0f, op); else if (i == 1) iconBall(c, x, y, 1.0f, op); else iconMoon(c, x, y, 1.0f, op);
  }
}

static void glassPanel(Canvas& c, const Sky& sk) {
  c.circle(CX, CY, 178, mix(rgb(255, 255, 255), rgb(30, 36, 80), sk.night), 0.55f, 2);
  c.fill(boxc(CX, CY, 180), [=](float x, float y) { return fabsf(sdCircle(x, y, CX, CY, 178)) - 0.8f; }, rgb(255, 255, 255), 0.5f);
}
static void pageDots(Canvas& c, int page, const Sky& sk) {
  for (int i = 0; i < 3; i++) c.circle(CX + (i - 1) * 16, 384, i == page ? 4.2f : 3.2f, sk.ink, i == page ? 0.85f : 0.3f);
}
static void fmtThousands(uint32_t v, char* out) {
  char tmp[16]; snprintf(tmp, sizeof tmp, "%u", (unsigned)v); int n = strlen(tmp), o = 0;
  for (int i = 0; i < n; i++) { out[o++] = tmp[i]; if ((n - i - 1) % 3 == 0 && i < n - 1) out[o++] = ','; }
  out[o] = 0;
}
static const char* stageName(const PetWorld& w) {
  switch (w.s.stage) { case STAGE_EGG: return tr(w, "Huevo", "Egg"); case STAGE_CHICK: return tr(w, "Pollito", "Chick"); case STAGE_GOLDEN: return tr(w, "Dorado", "Golden"); default: return tr(w, "Adulto", "Adult"); }
}
static void drawStatsCard(Canvas& c, const PetWorld& w, const Sky& sk) {
  const PetSave& s = w.s;
  glassPanel(c, sk);
  c.text(F34, CX, 172, pet_name(s), sk.ink, CENTER);
  const char* st = stageName(w); int tw = c.textWidth(F14, st);
  Col chip = s.stage == STAGE_GOLDEN ? rgb(240, 180, 40) : rgb(32, 178, 148);
  c.roundBox(CX, 192, tw * 0.5f + 12, 11, 11, chip, 0.95f);
  c.text(F14, CX, 197, st, rgb(255, 255, 255), CENTER);
  char v[32];
  float y = 238;
  auto row = [&](const char* label, const char* val) {
    c.text(F14, 104, y, label, sk.inkSoft, LEFT, 0.75f); c.text(F24, 308, y + 2, val, sk.ink, RIGHT);
    c.fill(Box{104, y + 12, 308, y + 14}, [=](float x, float yy) { return sdRoundBox(x, yy, CX, y + 13, 102, 0.5f, 0.5f); }, sk.ink, 0.08f);
    y += 40; };
  uint32_t days = s.ageSec / 86400, hrs = (s.ageSec / 3600) % 24;
  if (s.stage == STAGE_EGG) snprintf(v, sizeof v, "0 d"); else if (days == 0) snprintf(v, sizeof v, "%u h", (unsigned)hrs); else snprintf(v, sizeof v, "%u d", (unsigned)days);
  row(tr(w, "Edad", "Age"), v);
  snprintf(v, sizeof v, "%d", pet_level(s)); row(tr(w, "Nivel", "Level"), v);
  float pr = floorf(levelProgress(s) * 100) / 100;   // XP bar under the level (whole percents, as in the key)
  c.roundBox(CX, y - 24, 102, 3, 3, sk.ink, 0.10f);
  if (pr > 0.02f) c.draw(Box{104, y - 27, 104 + 204 * pr, y - 21}, [=](float x, float yy) { return sdRoundBox(x, yy, 104 + 102 * pr, y - 24, 102 * pr, 3, 3); }, Linear(104, 0, 308, 0, grad2(rgb(70, 220, 186), rgb(84, 164, 255))));
  y += 6;
  fmtThousands(s.tapsHelped, v); row(tr(w, "Ayudas", "Helps"), v);
  pageDots(c, 1, sk);
}
static void toggle(Canvas& c, float x, float y, bool on, const Sky& sk) {
  Col bg = on ? rgb(52, 199, 140) : mix(sk.ink, sk.c0, 0.6f);
  c.roundBox(x, y, 20, 12, 12, bg);
  c.circle(x + (on ? 8 : -8), y, 9.5f, rgb(255, 255, 255));
}
static void drawSettingsCard(Canvas& c, const PetWorld& w, const Sky& sk) {
  const PetSave& s = w.s;
  glassPanel(c, sk);
  c.text(F24, CX, 100, tr(w, "Ajustes", "Settings"), sk.ink, CENTER);
  float rows[4] = {150, 202, 254, 306};
  for (int i = 0; i < 4; i++) c.roundBox(CX, rows[i], 142, 21, 21, mix(rgb(255, 255, 255), rgb(60, 70, 130), sk.night), 0.55f);
  auto label = [&](int i, const char* t) { c.text(F14, 82, rows[i] + 5, t, sk.ink, LEFT, 0.72f); };
  label(0, tr1(w, "Nombre", "Name")); c.text(F18, 330, rows[0] + 6, pet_name(s), sk.ink, RIGHT);
  label(1, tr1(w, "Brillo", "Light"));
  { char b[8]; snprintf(b, sizeof b, "%d%%", s.brightness); c.text(F18, 286, rows[1] + 6, b, sk.ink, CENTER);
    c.circle(242, rows[1], 13, sk.ink, 0.10f); c.seg(237, rows[1], 247, rows[1], 1.6f, sk.ink);
    c.circle(330, rows[1], 13, sk.ink, 0.10f); c.seg(325, rows[1], 335, rows[1], 1.6f, sk.ink); c.seg(330, rows[1] - 5, 330, rows[1] + 5, 1.6f, sk.ink); }
  label(2, tr1(w, "Sonido", "Sound")); toggle(c, 312, rows[2], s.sound, sk);
  label(3, tr1(w, "Idioma", "Lang"));
  c.text(F18, 330, rows[3] + 6, s.lang == LANG_BOTH ? "ES · EN" : s.lang == LANG_ES ? "ES" : "EN", sk.ink, RIGHT);
  char ver[24]; snprintf(ver, sizeof ver, "iosayudante %s", PET_VERSION);
  c.text(F14, CX, 352, ver, sk.inkSoft, CENTER, 0.45f);
  pageDots(c, 2, sk);
}

void pet_drawStatic(Canvas& c, const PetWorld& w) {
  Sky sk = skyFor(w);
  c.noClip(); float saveOx = c.ox; c.ox = 0;
  drawSky(c, w, sk);
  float base = -lroundf(w.cardPos * PET_W);
  bool play = w.mode == MODE_PLAY || w.mode == MODE_PLAY_END || w.mode == MODE_SPLASH;
  for (int page = 0; page < 3; page++) {
    float off = base + page * PET_W; if (off <= -PET_W || off >= PET_W) continue;
    c.ox = off;
    if (page == 0) { if (!play) { drawRing(c, w, sk); drawTopRow(c, w, sk); if (buttonsShown(w)) drawButtons(c, w, sk); } }
    else if (page == 1) drawStatsCard(c, w, sk);
    else drawSettingsCard(c, w, sk);
  }
  c.ox = saveOx;
}

bool pet_fullFrame(const PetWorld& w) {
  return w.mode == MODE_SPLASH || w.mode == MODE_PLAY || w.mode == MODE_PLAY_END || w.dragging || fabsf(w.cardPos - w.card) > 0.001f;
}

// ------------------------------------------------------------------ live layer
static void drawParticles(Canvas& c, PetWorld& w, const Sky& sk) {
  for (int i = 0; i < w.np; i++) {
    Particle& p = w.p[i]; float u = p.life / p.max, op = fminf(1, u * 2.2f);
    switch (p.kind) {
      case 0: c.heart(p.x, p.y, p.size * (0.8f + 0.2f * (1 - u)), p.c, op); break;
      case 1: c.sparkle(p.x, p.y, p.size * (0.4f + 0.6f * u), p.c, op, u * 2); break;
      case 2: c.circle(p.x, p.y, p.size, p.c, op); break;
      case 3: c.ellipse(p.x, p.y, p.size * 1.4f, p.size * 0.7f, p.life * 8, p.c, op); break;
      case 4: c.text(F18, p.x, p.y, "+1", mix(sk.ink, rgb(255, 255, 255), 0.5f), CENTER, op); break;
      case 5: c.text(p.size > 1.5f ? F24 : F18, p.x, p.y, "z", sk.ink, CENTER, op * 0.8f); break;
    }
  }
}

static void drawShadow(Canvas& c, float x, float y, float rx, float op) { c.ellipse(x, y, rx, rx * 0.17f, 0, rgb(20, 24, 60), op, 9); }

static void drawSign(Canvas& c, const PetWorld& w, const Sky& sk, float bx, float by) {   // the setup sign the bird carries
  float y = 292, hw = 132, hh = 40;
  c.seg(bx - 6, by + 56, CX - 96, y - hh + 4, 1.2f, sk.ink, 0.5f); c.seg(bx + 8, by + 56, CX + 96, y - hh + 4, 1.2f, sk.ink, 0.5f);
  c.roundBox(CX, y + 5, hw, hh, 20, rgb(20, 24, 60), 0.18f, 10);
  c.roundBox(CX, y, hw, hh, 20, rgb(255, 255, 255), 0.95f);
  iconWifi(c, CX - hw + 30, y + 4, 4, rgb(32, 178, 148));
  c.text(F14, CX + 12, y - 12, tr1(w, "Wi-Fi: únete a", "Wi-Fi: join"), rgb(90, 98, 120), CENTER);
  c.text(F18, CX + 12, y + 12, w.portalSsid[0] ? w.portalSsid : "iosayudante", rgb(30, 40, 66), CENTER);
  c.text(F14, CX + 12, y + 30, "192.168.4.1", rgb(32, 178, 148), CENTER);
}

static void drawUpdateSign(Canvas& c, const PetWorld& w, const Sky& sk, float bx, float by) {   // Wi-Fi update: the code to type
  float y = 292, hw = 132, hh = 40;
  c.seg(bx - 6, by + 56, CX - 96, y - hh + 4, 1.2f, sk.ink, 0.5f); c.seg(bx + 8, by + 56, CX + 96, y - hh + 4, 1.2f, sk.ink, 0.5f);
  c.roundBox(CX, y + 5, hw, hh, 20, rgb(20, 24, 60), 0.18f, 10);
  c.roundBox(CX, y, hw, hh, 20, rgb(255, 255, 255), 0.95f);
  char line[24];
  if (w.updPct == -2) {
    c.text(F14, CX, y - 12, tr1(w, "Actualización", "Update"), rgb(90, 98, 120), CENTER);
    c.text(F18, CX, y + 12, tr1(w, "no funcionó", "didn't work"), rgb(214, 70, 70), CENTER);
  } else if (w.updPct >= 0) {
    c.text(F14, CX, y - 12, tr1(w, w.updPct > 100 ? "Listo, reiniciando" : "Actualizando...", w.updPct > 100 ? "Done, restarting" : "Updating..."), rgb(90, 98, 120), CENTER);
    float bw = 2 * hw - 60, p = fminf(100, (float)w.updPct) / 100.0f;
    c.roundBox(CX, y + 12, bw / 2, 7, 7, rgb(220, 226, 236), 1.0f);
    if (p > 0.02f) c.roundBox(CX - bw / 2 + bw * p / 2, y + 12, bw * p / 2, 7, 7, rgb(32, 178, 148), 1.0f);
    snprintf(line, sizeof line, "%d%%", w.updPct > 100 ? 100 : w.updPct);
    c.text(F14, CX, y + 32, line, rgb(32, 178, 148), CENTER);
  } else if (w.updPct == -3 || w.updPct == -4) {   // the update page is open: the code comes only after a PWR press
    bool locked = w.updPct == -4;
    c.text(F14, CX, y - 12, locked ? tr1(w, "Bloqueado: muchos errores", "Locked: too many tries") : tr1(w, "Para actualizar", "To update"),
           locked ? rgb(214, 70, 70) : rgb(90, 98, 120), CENTER);
    c.text(F18, CX, y + 12, tr1(w, "pulsa el botón PWR", "press the PWR button"), rgb(30, 40, 66), CENTER);
  } else {
    c.text(F14, CX, y - 14, tr1(w, "Código de actualización", "Update code"), rgb(90, 98, 120), CENTER);
    c.text(F24, CX, y + 14, w.updCode, rgb(30, 40, 66), CENTER);
  }
}

static void drawQuestion(Canvas& c, float x, float y, const Sky& sk, float t) {
  float b = sinf(t * 2.4f) * 2;
  c.circle(x - 20, y + 22 + b, 3.2f, rgb(255, 255, 255), 0.9f); c.circle(x - 12, y + 14 + b, 5, rgb(255, 255, 255), 0.92f);
  c.circle(x + 2, y + b + 3, 19, rgb(20, 24, 60), 0.12f, 6);
  c.circle(x, y + b, 17, rgb(255, 255, 255), 0.96f);
  c.text(F24, x, y + b + 9, "?", rgb(30, 40, 66), CENTER);
}

static Pose poseFor(PetWorld& w, float& blink) {
  Pose p; p.stage = w.s.stage;
  float m = w.t - w.modeAt;
  float minStat = fminf(w.s.nectar, fminf(w.s.happy, w.s.energy));
  float sad = clampf((30 - minStat) / 25, 0, 1);
  p.droop = sad; p.eyeOpen = 1 - 0.42f * sad; p.sadTilt = 0.35f * sad; p.flap = 1 - 0.35f * sad;
  p.lookX = w.lookX; p.lookY = w.lookY;
  blink = (w.blinkAt - w.t) < 0.13f ? 1.0f : 0.0f;
  float tired = clampf((25 - w.s.energy) / 25, 0, 1); if (tired > 0) p.eyeOpen = fminf(p.eyeOpen, 1 - 0.5f * tired);
  if (w.t - w.heartsAt < 1.1f || (w.mode == MODE_FEED && m > 2.6f && m < 3.6f) || w.mode == MODE_PLAY_END) { p.happyEyes = true; p.droop = 0; }
  if (w.t - w.chirpAt < 0.35f) p.beakOpen = sinf(clampf((w.t - w.chirpAt) / 0.35f, 0, 1) * PI);
  if (w.t - w.zipAt < 0.3f) p.flap = 1.7f;
  if (w.t < w.dizzyUntil) { p.dizzy = true; p.happyEyes = false; }
  if (w.mode == MODE_SLEEP) {
    p.wingOpen = 0; p.droop = 0; p.sadTilt = 0;
    if (w.t < w.peekUntil) { p.eyeOpen = 0.45f; p.closedEyes = false; } else p.closedEyes = true;
    p.happyEyes = false;
  }
  return p;
}

void pet_drawLive(Canvas& c, PetWorld& w) {
  Sky sk = skyFor(w);
  float m = w.t - w.modeAt, t = w.t;
  c.noClip();
  float pageOff = -lroundf(w.cardPos * PET_W);
  // splash: egg pops, the bird appears, then the name
  if (w.mode == MODE_SPLASH) {
    bool egg = w.s.stage == STAGE_EGG;
    float popT = 1.35f;
    float eggIn = easeBack(m / 0.5f);
    if (egg || m < popT) {
      float wob = sinf(m * 14) * 0.12f * clampf((m - 0.4f) / 0.4f, 0, 1);
      drawShadow(c, CX, 262, 46 * eggIn, 0.16f);
      drawNest(c, CX, 236, false);
      drawEgg(c, CX, 188, eggIn, wob, egg ? 0 : (int)clampf((m - 0.4f) / 0.18f, 0, 5), t);
      drawNest(c, CX, 236, true);
    }
    if (!egg && m >= popT) {
      float u = m - popT;
      if (u < 0.5f) { c.circle(CX, 188, 40 + u * 260, rgb(255, 255, 255), 0.8f * (1 - u / 0.5f), 30); }
      float sc = easeBack(u / 0.55f);
      Pose p; p.stage = w.s.stage; p.happyEyes = u < 1.2f; float bob = sinf(t * 2.2f) * 4;
      drawShadow(c, CX, 290, 50 * sc, 0.14f);
      drawBird(c, CX, 178 + bob, (p.stage == STAGE_CHICK ? 1.05f : 1.0f) * sc, 0, p, t, 0);
    }
    float wm = clampf((m - 1.6f) / 0.6f, 0, 1);
    if (wm > 0) {
      float e = easeOut(wm);
      c.text(F48, CX, 340 + 14 * (1 - e), "iosayudante", sk.ink, CENTER, e);
      c.text(F14, CX, 368 + 10 * (1 - e), tr(w, "hola", "hello"), sk.inkSoft, CENTER, e * 0.7f);
    }
    drawParticles(c, w, sk);
    return;
  }

  c.ox = pageOff;
  if (pageOff > -PET_W) {
    float bob = sinf(t * 2.2f) * 5, bx = BIRD_X, by = BIRD_Y + bob;
    float sc = w.s.stage == STAGE_CHICK ? 0.92f : 1.0f;
    float minStat = fminf(w.s.nectar, fminf(w.s.happy, w.s.energy));
    float sad = clampf((30 - minStat) / 25, 0, 1);
    by += sad * 9;
    bx += w.tiltX * 22;
    if (w.s.stage == STAGE_EGG) {
      float since = t - w.chirpAt, wob = sinf(t * 1.3f) * 0.03f + (since < 0.8f ? sinf(since * 26) * 0.16f * (1 - since / 0.8f) : 0);
      drawShadow(c, CX, 266, 50, 0.14f);
      drawNest(c, CX, 240, false);
      drawEgg(c, CX, 192, 1.0f, wob, w.s.hatchTaps, t);
      drawNest(c, CX, 240, true);
      c.text(F14, CX, 300, tr(w, "¡Tócame!", "Tap me!"), sk.ink, CENTER, 0.55f + 0.25f * sinf(t * 3));
    } else if (w.mode == MODE_SLEEP) {
      float breathe = sinf(t * 1.1f) * 0.015f;
      drawBranch(c, CX + 10, 262);
      float nb; Pose sp = poseFor(w, nb);
      drawBird(c, CX + 6, 212, sc * (1 + breathe), -0.06f, sp, t, 0);
    } else {
      float blink; Pose p = poseFor(w, blink);
      float fx = 0, fy = 0;
      if (w.mode == MODE_FEED) {   // fly to the flower, sip, fly home
        float grow = clampf(m / 0.5f, 0, 1) * (1 - clampf((m - 4.6f) / 0.6f, 0, 1));
        drawFuchsia(c, 318, 176, easeOut(grow), t);
        float go = easeInOut((m - 0.5f) / 0.9f) * (1 - easeInOut((m - 3.8f) / 0.8f));
        float tipX = 318, tipY = 176, homeTipX = BIRD_X + (54 * 0.88f + 64) * sc, homeTipY = BIRD_Y + 0;
        fx = (tipX - homeTipX) * go - 4 * go; fy = (tipY - homeTipY) * go - bob * go;
        if (m > 1.4f && m < 3.8f) fy += sinf(t * 7) * 1.2f;
        p.lookX = 1; p.lookY = 0.2f;
      }
      if (w.mode == MODE_PLAY || w.mode == MODE_PLAY_END) { p.lookX = 0; }
      float zu = (t - w.zipAt) / 0.28f;
      if (zu >= 0 && zu < 1) {   // a quick dart sideways when the board taps the phone
        float d = sinf(zu * PI) * 26 * w.zipDir;
        fx += d;
        for (int k = 0; k < 3; k++) { float yy = by - 18 + k * 18, len = 30 + k * 8;
          c.seg(bx + fx - w.zipDir * (60 + k * 6), yy, bx + fx - w.zipDir * (60 + len), yy, 2, sk.ink, 0.25f * (1 - zu)); }
      }
      drawShadow(c, bx + fx, 300, 52 * sc * (1 - bob * 0.01f), 0.13f);
      if (w.portal || w.updCode[0]) by -= 26;
      drawBird(c, bx + fx, by + fy, sc, w.lean + p.droop * 0.05f, p, t, blink);
      if (w.updCode[0]) drawUpdateSign(c, w, sk, bx + fx, by + fy);
      else if (w.portal) drawSign(c, w, sk, bx + fx, by + fy);
      else if (!w.linked && w.mode == MODE_IDLE) drawQuestion(c, bx + 74, by - 74, sk, t);
    }
    // the button the finger is on
    if (w.pressedBtn >= 0 && w.card == 0) { float x = CX + (w.pressedBtn - 1) * BTN_DX; c.circle(x, BTN_Y, BTN_R + 6, rgb(255, 255, 255), 0.35f, 6); }
    // play: flowers to tap, the score and a ring that runs down
    if (w.mode == MODE_PLAY || w.mode == MODE_PLAY_END) {
      for (auto& f : w.fl) if (f.alive) {
        float age = t - f.born, s = easeBack(age / 0.3f), op = 1, dro = 0;
        if (f.hit) { float u = (t - f.hitAt) / 0.35f; s *= 1 + u * 0.5f; op = 1 - u; }
        else if (age > f.life * 0.7f) { float u = (age - f.life * 0.7f) / (f.life * 0.3f); dro = u; op = 1 - u * 0.6f; s *= 1 - u * 0.25f; }
        drawDaisy(c, f.x, f.y, s, f.hue, op, dro);
      }
      float left = w.mode == MODE_PLAY ? clampf(1 - m / 20, 0, 1) : 0;
      c.arc(CX, CY, RING_R, 8, -PI / 2, PI * 1.5f, sk.ink, 0.12f);
      if (left > 0.005f) c.draw(boxc(CX, CY, RING_R + 8), [=](float x, float y) { return sdArc(x, y, CX, CY, RING_R, 8, -PI / 2, -PI / 2 + TAU * left); },
                                Linear(CX, 0, CX, PET_H, grad2(rgb(255, 196, 60), rgb(255, 96, 138))));
      char sbuf[8]; snprintf(sbuf, sizeof sbuf, "%d", w.score);
      if (w.mode == MODE_PLAY) c.text(F34, CX, 72, sbuf, sk.ink, CENTER);
      else {
        float e = easeBack(m / 0.5f);
        c.circle(CX, 212, 118 * e, rgb(255, 255, 255), 0.94f);
        c.text(F34, CX, 168, tr1(w, "¡Bien!", "Nice!"), rgb(30, 40, 66), CENTER, e);
        c.text(F48, CX, 232, sbuf, rgb(255, 96, 138), CENTER, e);
        c.text(F14, CX, 256, tr(w, "flores", "flowers"), rgb(90, 98, 120), CENTER, e);
        int stars = w.score >= 15 ? 3 : w.score >= 9 ? 2 : w.score >= 3 ? 1 : 0;
        for (int i = 0; i < 3; i++) c.sparkle(CX + (i - 1) * 34, 292, 13 * e, i < stars ? rgb(255, 196, 40) : rgb(210, 214, 230), e, 0);
      }
    }
  }
  // stats card: a little live portrait of the bird
  float off1 = pageOff + PET_W;
  if (off1 > -PET_W && off1 < PET_W && w.s.stage != STAGE_EGG) {
    c.ox = off1; float blink; Pose p = poseFor(w, blink);
    if (w.mode == MODE_SLEEP) { p.wingOpen = 1; p.closedEyes = w.t > w.peekUntil; }
    drawBird(c, CX - 6, 96 + sinf(t * 2.2f) * 3, 0.5f, 0, p, t, blink);
  } else if (off1 > -PET_W && off1 < PET_W) { c.ox = off1; drawEgg(c, CX, 100, 0.55f, sinf(t * 1.3f) * 0.05f, w.s.hatchTaps, t); }
  c.ox = pageOff;
  drawParticles(c, w, sk);
  c.ox = 0;
}
