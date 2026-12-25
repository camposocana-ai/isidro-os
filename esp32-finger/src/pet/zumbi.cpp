// Zumbi: life rules and drawing (see zumbi.h). Everything is drawn from shapes and gradients here: no pictures.
#include "zumbi.h"
#include <initializer_list>
#include "font_nunito.h"
#include "font_clock.h"
#include <string.h>
#include <stdio.h>

// Everything below is in design-space coordinates (412 x 412, centre 206,206); Canvas ox/oy move it onto the screen.
static const float CX = PET_DESIGN * 0.5f, CY = PET_DESIGN * 0.5f;
static const float SX0 = -PET_DX, SX1 = PET_W - PET_DX, SY0 = -PET_DY, SY1 = PET_H - PET_DY;   // the screen's edges
static const float PI = 3.14159265f, TAU = 6.2831853f;
static const float BIRD_X = 206, BIRD_Y = 192;      // home spot of the bird
// Isidro OS (Dec 23 2026, Isidro: "super easy to use ... bigger wording and text"): buttons a finger cannot miss,
// text from 22 px up. OS_NAME is what the screens call the firmware; the network and Bluetooth names stay iosayudante-XXXX.
#define OS_NAME "Isidro OS"
static const float BTN_Y = PET_BTN_Y, BTN_DX = 88, BTN_R = 34, BTN_HIT = BTN_R + 10;
#if PET_RECT
// (after the first bigger set Isidro looked at the real screen and tapped "Go bigger": this is the second step up)
static const float SIGN_HW = 152;
static const PetFont& F_LBL = F26; static const PetFont& F_VAL = F44;
static const PetFont& F_CLOCK = F34;
#else
static const float SIGN_HW = 132;
static const PetFont& F_LBL = F18; static const PetFont& F_VAL = F26;   // the round screen narrows where the rows are
static const PetFont& F_CLOCK = F26;
#endif
// the round screen has its bottom bar where a tall sign would end, so its signs sit higher and are a little shorter
static const float SIGN_Y = PET_RECT ? 312 : 290, SIGN_LIFT = 40, SIGN_K = PET_RECT ? 1.0f : 0.9f;
// the biggest of the given sizes that fits in maxw (the last one if none does)
static const PetFont& fitFont(Canvas& c, const char* s, float maxw, std::initializer_list<const PetFont*> fs) {
  const PetFont* last = nullptr;
  for (const PetFont* f : fs) { last = f; if (c.textWidth(*f, s) <= maxw) break; }
  return *last;
}
static const float RING_R = 191, RING_TH = 11;
#if PET_RECT
// a screen with straight edges: nectar up the left side, energy up the right, happy along the bottom
static const float BAR_IN = 15, BAR_Y0 = 112, BAR_Y1 = 320, BAR_HW = 88;
static const float TOP_DY = -22, DOTS_Y = 404, PLAY_R = 170, FEED_X = 300, FEED_Y = 176;
#else
static const float TOP_DY = 0, DOTS_Y = 384, PLAY_R = RING_R, FEED_X = 318, FEED_Y = 176;
#endif
// Home (Isidro, Dec 23 2026: "Big clock + Zumbi"; "Let the board be the HOME away from home"): the time and date big
// enough to read across the room, Zumbi small under them, one line that says whether the phone is connected.
#if PET_RECT
static const PetFont& F_TIME = F120D;
static const float HOME_TOP_Y = 20, HOME_ICON = 1.5f, HOME_ICON_DX = 118, HOME_TIME_Y = 153, HOME_DATE_Y = 195, HOME_DATE2_DY = 31;
static const float HOME_PET_Y = 300, HOME_PET_K = 0.62f, HOME_LINK_Y = 381, HOME_W = 330, HOME_NOPET_DY = 56;
static const PetFont& F_DATE = F34; static const PetFont& F_DATE2 = F26; static const PetFont& F_AMPM = F26;
#else
static const PetFont& F_TIME = F92D;
static const float HOME_TOP_Y = 44, HOME_ICON = 1.2f, HOME_ICON_DX = 92, HOME_TIME_Y = 150, HOME_DATE_Y = 184, HOME_DATE2_DY = 24;
static const float HOME_PET_Y = 270, HOME_PET_K = 0.5f, HOME_LINK_Y = 346, HOME_W = 280, HOME_NOPET_DY = 44;
static const PetFont& F_DATE = F26; static const PetFont& F_DATE2 = F22; static const PetFont& F_AMPM = F22;
#endif
static const float DEG = PI / 180.0f;
// the three bars around the edge: nectar left, happy bottom, energy right (radians, clockwise on screen)
static const float ARC_N0 = 147 * DEG, ARC_N1 = 236 * DEG;
static const float ARC_H0 = 49 * DEG, ARC_H1 = 131 * DEG;
static const float ARC_E0 = -56 * DEG, ARC_E1 = 33 * DEG;

static const char* const NAMES[] = {"Zumbi", "Chispa", "Kiki", "Lulú", "Pipo", "Coco", "Mango", "Nube", "Tito", "Paz"};
static const int NNAMES = sizeof(NAMES) / sizeof(NAMES[0]);
const char* const* pet_names(int* n) { *n = NNAMES; return NAMES; }
const char* pet_name(const PetSave& s) { return s.customName[0] ? s.customName : NAMES[s.nameIdx % NNAMES]; }
// Which pages are in the row (Isidro, Dec 25 2026: "Keep, with a switch"). With Zumbi hidden the row is Home, Clash Pilot, Settings.
// A sign (Wi-Fi setup, update code, Bluetooth code) is held up by Zumbi, so while one is up his page is there anyway.
// w.card and w.cardPos count places in the row; a PetPage says what a page is.
static bool petShown(const PetWorld& w) { return w.petOn || w.portal || w.updCode[0] || w.bleCode[0]; }
static int posIn(bool shown, int kind) {
  if (shown) return kind == PAGE_PILOT ? 3 : kind == PAGE_SET ? 4 : kind;          // Home, Zumbi, Stats, Clash Pilot, Settings
  return kind == PAGE_HOME ? 0 : kind == PAGE_PILOT ? 1 : kind == PAGE_SET ? 2 : -100; }   // Home, Clash Pilot, Settings
static int kindIn(bool shown, int pos) {
  if (shown) return pos == 3 ? PAGE_PILOT : pos == 4 ? PAGE_SET : pos;
  return pos == 0 ? PAGE_HOME : pos == 1 ? PAGE_PILOT : pos == 2 ? PAGE_SET : 255; }
static int posOf(const PetWorld& w, int kind) { return posIn(petShown(w), kind); }
static int kindAt(const PetWorld& w, int pos) { return kindIn(petShown(w), pos); }
int pet_pageCount(const PetWorld& w) { return petShown(w) ? PET_PAGES : 3; }
int pet_pagePos(const PetWorld& w, int kind) { return posOf(w, kind); }
int pet_pageKind(const PetWorld& w) { return kindAt(w, w.card); }
static int setScreens();   // screens of rows in the settings list (further down)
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
  Particle& p = w.p[w.np++]; p.kind = kind; p.x = x; p.y = y; p.vx = vx; p.vy = vy; p.life = life; p.max = life; p.size = size; p.c = c; p.page = w.partPage;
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
  float h = mnf(off, 12 * 3600.0f) / 3600.0f;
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
  w.s.tapsHelped++; w.pilotTaps++; w.lastBoardTap = w.t;
  if (w.s.tapsHelped % 25 == 0) addXp(w, 1);
  if (!w.petOn) return;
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
      if (pet_isNight(w) && s.stage != STAGE_EGG && w.t - w.wakeAt > 25 && kindAt(w, w.card) <= PAGE_PET) { w.napping = false; setMode(w, MODE_SLEEP); w.sfx = SFX_SLEEP; w.wantSave = true; }
      break;
    case MODE_FEED:
      if (m > 2.6f && m - dt <= 2.6f) { bump(s.nectar, 35); bump(s.happy, 4); addXp(w, 8); w.sfx = SFX_HAPPY; w.wantSave = true; }
      if (m > 1.4f && m < 3.8f && rnd(w) % 4 == 0) addP(w, 2, FEED_X - frand(w) * 8, FEED_Y + frand(w) * 6, -60 - frand(w) * 40, 8, 0.45f, 3 + frand(w) * 2, rgb(255, 196, 92));
      if (m > 1.5f && m < 1.5f + dt) w.sfx = SFX_SIP;
      if (m > 5.2f) { setMode(w, MODE_IDLE); hearts(w, BIRD_X, BIRD_Y - 50, 3); }
      break;
    case MODE_PLAY: {
      if (m > 20) { setMode(w, MODE_PLAY_END); w.sfx = SFX_WIN;
        bump(s.happy, mnf(40.f, 10 + w.score * 2.5f)); bump(s.energy, -8); addXp(w, (uint32_t)(w.score < 20 ? w.score : 20) + 2); w.wantSave = true; break; }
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
          f.alive = true; f.hit = false; f.born = w.t; f.life = 1.9f - mnf(0.6f, m * 0.025f); f.hue = rnd(w) % 4; break;
        }
        w.nextFlowerAt = w.t + 0.55f + frand(w) * 0.4f;
      }
      for (auto& f : w.fl) if (f.alive && ((!f.hit && w.t - f.born > f.life) || (f.hit && w.t - f.hitAt > 0.35f))) f.alive = false;
      break; }
    case MODE_PLAY_END: if (m > 3.0f) { setMode(w, MODE_IDLE); hearts(w, BIRD_X, BIRD_Y - 50, 4); } break;
    case MODE_SLEEP:
      if (!w.napping && !pet_isNight(w)) wake(w);
      else if (w.napping && (s.energy >= 99.5f || m > 45 * 60)) wake(w);
      else if (rnd(w) % 90 == 0 && w.t > w.peekUntil) {
        if (w.petOn && w.card == PAGE_HOME) { w.partPage = PAGE_HOME; addP(w, 5, CX + 34 * HOME_PET_K, HOME_PET_Y - 36 * HOME_PET_K, 10, -20, 2.2f, 1, rgb(255, 255, 255)); w.partPage = PAGE_PET; }
        else addP(w, 5, BIRD_X + 34, BIRD_Y - 36, 14, -26, 2.2f, 1, rgb(255, 255, 255)); }
      break;
  }
  // --- senses ---
  if (w.shake > 0.6f) {
    if (w.shake > 1.6f && w.t > w.dizzyUntil && s.stage != STAGE_EGG) { w.dizzyUntil = w.t + 3.0f; w.sfx = SFX_DIZZY; }
    if (w.mode == MODE_SLEEP) { if (w.napping) wake(w); else { w.peekUntil = w.t + 4.0f; } }
  }
  float leanTarget = clampf(w.tiltX * 0.55f, -0.38f, 0.38f);
  w.lean += (leanTarget - w.lean) * mnf(1, dt * 4);
  if (w.t > w.blinkAt) w.blinkAt = w.t + 2.5f + frand(w) * 3.5f;
  if (rnd(w) % 120 == 0) { w.lookX = (frand(w) - 0.5f) * 1.6f; w.lookY = (frand(w) - 0.5f) * 0.8f; }
  { bool sh = petShown(w);   // the row of pages just changed (Zumbi hidden or back, a sign up or gone): stay on the same page if it is still there
    if (sh != w.petShownWas) { int p = posIn(sh, kindIn(w.petShownWas, w.card)); w.petShownWas = sh;
      w.card = p < 0 ? 0 : p; w.cardPos = (float)w.card; w.drag = 0; w.dragging = false; w.pressedBtn = -1; w.staticVer++; }
    if (!w.petOn) { if (w.mode == MODE_PLAY || w.mode == MODE_PLAY_END || w.mode == MODE_FEED) setMode(w, MODE_IDLE);
      if (w.sfx != SFX_CLICK) w.sfx = SFX_NONE; } }   // a hidden pet makes no sounds
  // a sign (Wi-Fi setup, update code, Bluetooth code) is held up on Zumbi's page: go there, whichever page was open
  if ((w.portal || w.updCode[0] || w.bleCode[0]) && w.card != posOf(w, PAGE_PET) && !w.dragging && w.mode != MODE_SPLASH) { w.card = posOf(w, PAGE_PET); w.staticVer++; }
  // a tap from the phone was just refused (the warning is not accepted, or Stop is pressed): show the page that says so
  if (w.pilotNudge) { w.pilotNudge = false;
    if ((pet_canSwipe(w) || w.sheet) && !w.dragging && w.card != posOf(w, PAGE_PILOT)) { w.card = posOf(w, PAGE_PILOT); w.sheet = SHEET_NONE; w.staticVer++; } }
  if (w.sheet && kindAt(w, w.card) != (w.sheet == SHEET_PILOT ? PAGE_PILOT : PAGE_SET)) { w.sheet = SHEET_NONE; w.staticVer++; }   // a sheet belongs to its page
  if (w.setScreen >= setScreens()) w.setScreen = 0;
  // cards follow the finger, then settle
  float target = w.card - w.drag / PET_W;
  if (w.dragging) w.cardPos = target; else w.cardPos += (target - w.cardPos) * mnf(1, dt * 11);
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

static bool buttonsShown(const PetWorld& w) { return !w.portal && !w.updCode[0] && !w.bleCode[0] && w.mode != MODE_PLAY && w.mode != MODE_PLAY_END && w.mode != MODE_SPLASH && w.s.stage != STAGE_EGG; }
static bool buttonsLive(const PetWorld& w) { return buttonsShown(w) && w.mode != MODE_SLEEP && w.mode != MODE_FEED; }

// ------------------------------------------------------------------ settings: where things are, and what a tap does
// (Isidro, Dec 25 2026: "lets add customisation, make it super user friendly UI"): a list of big rows, LIST_PER to a
// screen; a tap on a row opens its sheet, which fills the page and has one big Done button. Everything a finger can
// press is listed by setHits(), so the drawing, the press highlight and the taps cannot disagree about where a thing is.
#if PET_RECT
static const int LIST_PER = 5, NAME_COLS = 2;
static const float LIST_Y0 = 98, LIST_STEP = 64, LIST_HH = 29, LIST_HW = 160, LIST_TITLE_Y = 42;
static const float PAGER_X = CX + 120, PAGER_Y = 32, PAGER_HW = 40, PAGER_HH = 20;
static const float SH_TITLE_Y = 42, SH_TOP = 62, SH_BOT = 356, SH_HW = 160, SH_ROW_HH = 29, SH_ROW_STEP = 68;
static const float DONE_Y = 390, DONE_HW = 120, DONE_HH = 27;
static const float BG_DX = 106, BG_Y0 = 118, BG_DY = 140, BG_R = 44, LIGHT_DX = 112;
static const float NAME_DX = 164, NAME_HW = 76, NAME_HH = 25, NAME_Y0 = 91, NAME_DY = 58;
#else
static const int LIST_PER = 4, NAME_COLS = 3;
static const float LIST_Y0 = 128, LIST_STEP = 60, LIST_HH = 28, LIST_HW = 146, LIST_TITLE_Y = 88;
static const float PAGER_X = CX, PAGER_Y = 357, PAGER_HW = 42, PAGER_HH = 17;
static const float SH_TITLE_Y = 86, SH_TOP = 100, SH_BOT = 318, SH_HW = 140, SH_ROW_HH = 27, SH_ROW_STEP = 60;
static const float DONE_Y = 350, DONE_HW = 96, DONE_HH = 25;
static const float BG_DX = 92, BG_Y0 = 138, BG_DY = 104, BG_R = 34, LIGHT_DX = 100;
static const float NAME_DX = 96, NAME_HW = 45, NAME_HH = 23, NAME_Y0 = 127, NAME_DY = 54;
#endif
static const int SET_ROWS_N = SHEET_N - 1;
static int setScreens() { return (SET_ROWS_N + LIST_PER - 1) / LIST_PER; }
// id: 0.. = a row of the list (row i opens sheet i + 1), HIT_PAGER = the "1/2" button, HIT_DONE, HIT_OPT + k = choice k of the open sheet
struct Hit { float x, y, hw, hh, r; int id; };
enum { HIT_PAGER = 100, HIT_DONE = 200, HIT_OPT = 300, HIT_ACCEPT = 400, HIT_RUN = 401, HIT_TIMING = 402, HIT_MAX = 16 };   // 400..: the Clash Pilot page
static int setHits(const PetWorld& w, Hit* h) {
  int n = 0;
  if (!w.sheet) {
    for (int i = 0; i < LIST_PER; i++) { const int row = w.setScreen * LIST_PER + i; if (row >= SET_ROWS_N) break; h[n++] = Hit{CX, LIST_Y0 + i * LIST_STEP, LIST_HW, LIST_HH, 20, row}; }
    if (setScreens() > 1) h[n++] = Hit{PAGER_X, PAGER_Y, PAGER_HW, PAGER_HH, PAGER_HH, HIT_PAGER};
    return n;
  }
  h[n++] = Hit{CX, DONE_Y, DONE_HW, DONE_HH, DONE_HH, HIT_DONE};
  const float mid = (SH_TOP + SH_BOT) * 0.5f;
  switch (w.sheet) {
    case SHEET_BG: for (int i = 0; i < THEME_N; i++) h[n++] = Hit{CX + (i % 3 - 1) * BG_DX, BG_Y0 + (i / 3) * BG_DY, BG_R, BG_R, BG_R * 0.36f, HIT_OPT + i}; break;
    case SHEET_LIGHT: for (int i = 0; i < 2; i++) h[n++] = Hit{CX + (i ? LIGHT_DX : -LIGHT_DX), mid - 20, 36, 36, 36, HIT_OPT + i}; break;   // 0 darker, 1 brighter
    case SHEET_NAME: for (int i = 0; i < NNAMES; i++) h[n++] = Hit{CX + (i % NAME_COLS - (NAME_COLS - 1) * 0.5f) * NAME_DX, NAME_Y0 + (i / NAME_COLS) * NAME_DY, NAME_HW, NAME_HH, NAME_HH, HIT_OPT + i}; break;
    case SHEET_CLOCK: case SHEET_LANG: case SHEET_SOUND: case SHEET_PET: { const int k = w.sheet == SHEET_LANG ? 3 : 2;
      for (int i = 0; i < k; i++) h[n++] = Hit{CX, mid + (i - (k - 1) * 0.5f) * SH_ROW_STEP - (w.sheet == SHEET_PET ? 22 : 0), SH_HW, SH_ROW_HH, 20, HIT_OPT + i}; break; }
    default: break;   // Wi-Fi, Bluetooth, About: only to read
  }
  return n;
}
static const Hit* hitAt(const Hit* h, int n, float x, float y) {   // the thing under the finger (a little past its edge still counts)
  const Hit* best = nullptr; float bd = 1e9f;
  for (int i = 0; i < n; i++) { const float slop = h[i].id == HIT_PAGER || h[i].id == HIT_DONE || h[i].id == HIT_RUN ? 12 : 4;
    const float dx = fabsf(x - h[i].x) - h[i].hw, dy = fabsf(y - h[i].y) - h[i].hh, d = mxf(dx, dy);
    if (d <= slop && d < bd) { bd = d; best = &h[i]; } }
  return best;
}
static bool rowOff(const PetWorld& w, int id) { return !w.sheet && id == SHEET_NAME - 1 && !w.petOn; }   // no pet, no name to pick
static void setTap(PetWorld& w, float x, float y) {
  PetSave& s = w.s; Hit h[HIT_MAX]; const int n = setHits(w, h); const Hit* t = hitAt(h, n, x, y);
  if (!t || rowOff(w, t->id)) return;
  const int id = t->id, o = id - HIT_OPT;
  if (id == HIT_PAGER) w.setScreen = (uint8_t)((w.setScreen + 1) % setScreens());
  else if (id == HIT_DONE) w.sheet = SHEET_NONE;
  else if (id < HIT_PAGER) w.sheet = (uint8_t)(id + 1);
  else switch (w.sheet) {
    case SHEET_BG: w.theme = (uint8_t)o; w.cfgDirty = true; break;
    case SHEET_CLOCK: w.clock24 = o == 1; w.cfgDirty = true; break;
    case SHEET_LANG: s.lang = (uint8_t)o; break;   // the choices are in PetLang's order: both, Spanish, English
    case SHEET_LIGHT: { const int b = s.brightness + (o ? 10 : -10); s.brightness = (uint8_t)(b < 10 ? 10 : b > 100 ? 100 : b); break; }
    case SHEET_SOUND: s.sound = o == 0; break;
    case SHEET_PET: w.petOn = o == 0; w.cfgDirty = true; break;
    case SHEET_NAME: s.customName[0] = 0; s.nameIdx = (uint8_t)o; break;
    default: return;
  }
  w.sfx = SFX_CLICK; w.wantSave = true; w.staticVer++;
}

// ------------------------------------------------------------------ Clash Pilot: where things are, and what a tap does
// (Isidro, Dec 25 2026: "lets add our clash pilot app/options to the board itself"). The board is the phone's finger:
// it cannot see the phone's screen, so this page shows what the board knows (its links, the taps it has done, what the
// app last said it is doing, the tap timing) and has the one control that is the board's own: Start and Stop.
// Until a finger on THIS screen accepts the warning the page is the warning, and the board taps nothing.
#if PET_RECT
static const float PI_HW = 160, PI_TITLE_Y = 42, PI_LINK_Y = 96, PI_ROW_HH = 27, PI_LBL_Y = 150, PI_NUM_Y = 204;
static const float PI_GAME_Y = 246, PI_TAP_Y = 308, PI_BTN_Y = 366, PI_BTN_HW = 130, PI_BTN_HH = 25, PI_OK_HW = 140, PI_WARN_HW = 154;
static const PetFont& PI_NUMF = F60;
#else
static const float PI_HW = 138, PI_TITLE_Y = 86, PI_LINK_Y = 118, PI_ROW_HH = 23, PI_LBL_Y = 156, PI_NUM_Y = 204;
static const float PI_GAME_Y = 232, PI_TAP_Y = 282, PI_BTN_Y = 334, PI_BTN_HW = 100, PI_BTN_HH = 22, PI_OK_HW = 100, PI_WARN_HW = 132;
static const PetFont& PI_NUMF = F48;
#endif
static int pilotHits(const PetWorld& w, Hit* h) {
  if (w.sheet) return setHits(w, h);   // its sheet (the tap timing, only to read): Done
  int n = 0;
  if (!w.pilotAccept) { h[n++] = Hit{CX, PI_BTN_Y, PI_OK_HW, PI_BTN_HH, PI_BTN_HH, HIT_ACCEPT}; return n; }
  h[n++] = Hit{CX, PI_TAP_Y, PI_HW, PI_ROW_HH, 20, HIT_TIMING};
  h[n++] = Hit{CX, PI_BTN_Y, PI_BTN_HW, PI_BTN_HH, PI_BTN_HH, HIT_RUN};
  return n;
}
static void pilotTap(PetWorld& w, float x, float y) {
  if (w.sheet) { setTap(w, x, y); return; }
  Hit h[HIT_MAX]; const Hit* t = hitAt(h, pilotHits(w, h), x, y);
  if (!t) return;
  if (t->id == HIT_ACCEPT) { w.pilotAccept = true; w.pilotAsk = 1; }
  else if (t->id == HIT_RUN) { w.pilotStop = !w.pilotStop; w.pilotAsk = w.pilotStop ? 2 : 3; }
  else w.sheet = SHEET_PILOT;
  w.sfx = SFX_CLICK; w.staticVer++;
}
// everything a finger can press on the page that is open (none on Home, Zumbi's page and Stats: they have their own taps)
static int pageHits(const PetWorld& w, Hit* h) { const int k = kindAt(w, w.card); return k == PAGE_SET ? setHits(w, h) : k == PAGE_PILOT ? pilotHits(w, h) : 0; }

bool pet_canSwipe(const PetWorld& w) { return w.mode != MODE_PLAY && w.mode != MODE_PLAY_END && w.mode != MODE_SPLASH && !w.portal && !w.updCode[0] && !w.bleCode[0] && !w.sheet; }
bool pet_sliding(const PetWorld& w) { return w.dragging || fabsf(w.cardPos - w.card) > 0.001f; }
PetWorld& pet_pageWorld(const PetWorld& w, int page) {
  static PetWorld t; t = w; t.card = page; t.cardPos = (float)page; t.dragging = false; t.drag = 0; t.pressedBtn = -1; t.pressOn = false; return t; }
static float tx0, ty0, tt0; static bool moved;
static void tapAt(PetWorld& w, float x, float y);
void pet_touch(PetWorld& w, int phase, float x, float y) {
  x -= PET_DX; y -= PET_DY;   // screen pixels -> design space
  if (phase == 0) { tx0 = x; ty0 = y; tt0 = w.t; moved = false; w.dragging = false; w.drag = 0;
    w.pressedBtn = -1;
    if (kindAt(w, w.card) == PAGE_PET && buttonsLive(w)) for (int i = 0; i < 3; i++) { float bx = CX + (i - 1) * BTN_DX; if ((x - bx) * (x - bx) + (y - BTN_Y) * (y - BTN_Y) < BTN_HIT * BTN_HIT) { w.pressedBtn = i; w.pressedBtnAt = w.t; } }
    w.pressOn = false;
    if (w.mode != MODE_SPLASH) { Hit h[HIT_MAX]; const Hit* t = hitAt(h, pageHits(w, h), x, y);   // the row or button under the finger lights up
      if (t && !rowOff(w, t->id)) { w.pressOn = true; w.pressX = t->x; w.pressY = t->y; w.pressHW = t->hw; w.pressHH = t->hh; w.pressR = t->r; } }
    return; }
  float dx = x - tx0, dy = y - ty0;
  if (fabsf(dx) > 12 || fabsf(dy) > 12) { moved = true; w.pressOn = false; }
  bool swipeOk = pet_canSwipe(w);
  if (phase == 1) {
    if (!w.dragging && swipeOk && fabsf(dx) > 18 && fabsf(dx) > fabsf(dy) * 1.2f) { w.dragging = true; w.pressedBtn = -1; }
    if (w.dragging) { float d = dx; if ((w.card == 0 && d > 0) || (w.card == pet_pageCount(w) - 1 && d < 0)) d *= 0.3f; w.drag = d; }
    return; }
  // up
  if (w.dragging) {
    if (w.drag < -60 && w.card < pet_pageCount(w) - 1) { w.card++; w.sfx = SFX_CLICK; }
    else if (w.drag > 60 && w.card > 0) { w.card--; w.sfx = SFX_CLICK; }
    w.dragging = false; w.drag = 0; w.staticVer++;
    return; }
  w.pressedBtn = -1; w.pressOn = false;
  // the settings list: a flick up or down shows the next or the previous screen of rows
  if (kindAt(w, w.card) == PAGE_SET && !w.sheet && fabsf(dy) > 44 && fabsf(dy) > fabsf(dx) * 1.5f) {
    const int sc = w.setScreen + (dy < 0 ? 1 : -1);
    if (sc >= 0 && sc < setScreens()) { w.setScreen = (uint8_t)sc; w.sfx = SFX_CLICK; w.staticVer++; }
    return; }
  if (!moved || (fabsf(dx) < 26 && fabsf(dy) < 26)) tapAt(w, x, y);
}

// a finger on Zumbi: hearts (from hx, hy), a chirp, a little happier
static void petIt(PetWorld& w, float hx, float hy) {
  PetSave& s = w.s;
  w.heartsAt = w.t; w.chirpAt = w.t; w.sfx = SFX_CHIRP; hearts(w, hx, hy, 3);
  bump(s.happy, 3);
  if (s.tapXpToday < 30) { s.tapXpToday++; addXp(w, 1); }
}
static void tapAt(PetWorld& w, float x, float y) {
  PetSave& s = w.s; const int kind = kindAt(w, w.card);
  if (kind == PAGE_HOME) {   // Home: Zumbi can be petted here too; the egg is hatched on its own page
    if (w.mode == MODE_SPLASH || !petShown(w)) return;
    const float dx = x - CX, dy = y - HOME_PET_Y, r = 80 * HOME_PET_K + 26;
    if (dx * dx + dy * dy > r * r) return;
    if (s.stage == STAGE_EGG) { w.card = posOf(w, PAGE_PET); w.staticVer++; w.sfx = SFX_CLICK; return; }
    if (w.mode == MODE_SLEEP) { if (w.napping) wake(w); else w.peekUntil = w.t + 2.5f; return; }
    w.partPage = PAGE_HOME; petIt(w, CX + 6, HOME_PET_Y - 46 * HOME_PET_K - 8); w.partPage = PAGE_PET;
    return;
  }
  if (kind == PAGE_SET) { setTap(w, x, y); return; }
  if (kind == PAGE_PILOT) { pilotTap(w, x, y); return; }
  if (kind == PAGE_STATS) { w.chirpAt = w.t; w.sfx = SFX_CHIRP; return; }
  if (kind != PAGE_PET) return;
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
  if (buttonsShown(w) && y > BTN_Y - BTN_HIT) {
    for (int i = 0; i < 3; i++) {
      float cx = CX + (i - 1) * BTN_DX;
      if ((x - cx) * (x - cx) + (y - BTN_Y) * (y - BTN_Y) < BTN_HIT * BTN_HIT) {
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
    petIt(w, bx + 10, by - 50);
    return;
  }
  w.lookX = clampf(dx / 120, -1, 1); w.lookY = clampf(dy / 120, -1, 1);
}

// ------------------------------------------------------------------ colours of the day
struct Sky { Col c0, c1; float night; Col ink, inkSoft; bool stars = true, discs = true; };
static Sky skyTheme(const PetWorld& w, uint8_t theme) {
  if (theme != THEME_SKY && theme < THEME_N) {   // a picked background: clearly dark or clearly light, so the words always read
    static const uint32_t T[THEME_N][2] = {{0, 0}, {0x000000, 0x000000}, {0x174E92, 0x06163A}, {0xFFE1C4, 0xF08C7A}, {0x1F6B4A, 0x06231A}, {0xFFE4EC, 0xF3A0BC}};
    Sky s; s.c0 = T[theme][0]; s.c1 = T[theme][1];
    float lum = (cr(s.c0) * 0.3f + cg(s.c0) * 0.59f + cb(s.c0) * 0.11f) / 255.0f;
    s.night = lum < 0.5f ? 1.0f : 0.0f; s.stars = false; s.discs = theme != THEME_BLACK;
    s.ink = s.night > 0.5f ? rgb(236, 241, 255) : rgb(30, 40, 66); s.inkSoft = s.night > 0.5f ? rgb(200, 210, 245) : rgb(30, 40, 66);
    return s;
  }
  struct K { float h; uint32_t a, b; };
  static const K ks[] = {{0, 0x26356A, 0x0B1130}, {5.5f, 0x26356A, 0x0B1130}, {7.2f, 0xFFE3CF, 0xF19C8F}, {10, 0xE3F4FF, 0x86C2EA},
                         {16.5f, 0xE3F4FF, 0x86C2EA}, {18.6f, 0xF7DCEF, 0x9D87D8}, {20.6f, 0x37407E, 0x141A44}, {22, 0x26356A, 0x0B1130}, {24, 0x26356A, 0x0B1130}};
  float h = w.timeValid ? w.hour + (w.minute / 5 * 5) / 60.0f : 12.0f;   // in 5-minute steps: the sky's picture rests between them
  int i = 0; while (i < 7 && h > ks[i + 1].h) i++;
  float u = (h - ks[i].h) / mxf(0.01f, ks[i + 1].h - ks[i].h);
  Sky s; s.c0 = mix(ks[i].a, ks[i + 1].a, u); s.c1 = mix(ks[i].b, ks[i + 1].b, u);
  float lum = (cr(s.c0) * 0.3f + cg(s.c0) * 0.59f + cb(s.c0) * 0.11f) / 255.0f;
  s.night = clampf((0.62f - lum) / 0.3f, 0, 1);
  s.ink = mix(rgb(30, 40, 66), rgb(236, 241, 255), s.night);
  s.inkSoft = mix(rgb(30, 40, 66), rgb(200, 210, 245), s.night);
  return s;
}
static Sky skyFor(const PetWorld& w) { return skyTheme(w, w.theme); }

// ------------------------------------------------------------------ the bird
struct Xf {
  float cx, cy, s, ca, sa, is;
  Xf(float x, float y, float sc, float rot) : cx(x), cy(y), s(sc), ca(cosf(rot)), sa(sinf(rot)), is(sc > 0 ? 1.0f / sc : 0) {}
  inline void loc(float x, float y, float& lx, float& ly) const { float dx = x - cx, dy = y - cy; lx = (dx * ca + dy * sa) * is; ly = (-dx * sa + dy * ca) * is; }
  inline void scr(float lx, float ly, float& x, float& y) const { x = cx + (lx * ca - ly * sa) * s; y = cy + (lx * sa + ly * ca) * s; }
  Box box(float x0, float y0, float x1, float y1) const {
    float xs[4], ys[4]; scr(x0, y0, xs[0], ys[0]); scr(x1, y0, xs[1], ys[1]); scr(x0, y1, xs[2], ys[2]); scr(x1, y1, xs[3], ys[3]);
    Box b{xs[0], ys[0], xs[0], ys[0]};
    for (int i = 1; i < 4; i++) { b.x0 = mnf(b.x0, xs[i]); b.y0 = mnf(b.y0, ys[i]); b.x1 = mxf(b.x1, xs[i]); b.y1 = mxf(b.y1, ys[i]); }
    return b;
  }
};
// draw a shape given in the bird's own coordinates
template <class SDF, class PAINT>
static void L(Canvas& c, const Xf& X, float x0, float y0, float x1, float y1, SDF f, PAINT p, float op = 1, float feather = 1) {
  c.draw(X.box(x0 - feather, y0 - feather, x1 + feather, y1 + feather),
         [&](float x, float y) { float lx, ly; X.loc(x, y, lx, ly); return f(lx, ly) * X.s; },
         [&](float x, float y) { float lx, ly; X.loc(x, y, lx, ly); return p(lx, ly); }, op, mxf(1.0f, feather * X.s));
}
// the same with an outline of half-width `sw` (bird units) over the fill, in one pass (see Canvas::drawStroked)
template <class SDF, class PAINT>
static void Lst(Canvas& c, const Xf& X, float x0, float y0, float x1, float y1, SDF f, PAINT p, float op, float feather, float sw, Col sc, float sop) {
  c.drawStroked(X.box(x0 - feather, y0 - feather, x1 + feather, y1 + feather),
                [&](float x, float y) { float lx, ly; X.loc(x, y, lx, ly); return f(lx, ly) * X.s; },
                [&](float x, float y) { float lx, ly; X.loc(x, y, lx, ly); return p(lx, ly); }, op, mxf(1.0f, feather * X.s), sw * X.s, sc, sop, mxf(1.0f, X.s));
}
template <class SDF>
static void Ls(Canvas& c, const Xf& X, float x0, float y0, float x1, float y1, SDF f, Col col, float op = 1, float feather = 1) { L(c, X, x0, y0, x1, y1, f, Solid{col}, op, feather); }

// ------------------------------------------------------------------ sprites (see gfx.h)
// A few pictures of things that keep their shape, the least recently used one making room for a new one. What a
// picture shows depends only on its key, so a frame comes out the same whether a picture was already there or not.
static Sprite gSpr[28]; static uint32_t gSprTick = 0, gSprDrawn = 0, gSprFail = 0, gSprFreed = 0;
void pet_spriteStats(uint32_t& drawn, uint32_t& failed) { drawn = gSprDrawn; failed = gSprFail; }
uint32_t pet_spriteFreed() { return gSprFreed; }   // pictures that had to give their memory to a new one
static uint32_t fkey(uint32_t k, std::initializer_list<float> v) { for (float f : v) { uint32_t u; memcpy(&u, &f, 4); k = (k ^ u) * 16777619u; k ^= k >> 15; } return k; }
static uint32_t skey(uint32_t k, const char* t) { for (; *t; t++) k = (k ^ (uint8_t)*t) * 16777619u; return k ^ (k >> 15); }
// draws the picture for `key` into sp (ok stays false when there is no memory for it)
template <class DRAW>
static void spriteFill(Sprite& sp, uint32_t key, float x0, float y0, float x1, float y1, float rs, DRAW draw) {
  sp.key = key; sp.rs = rs; sp.used = ++gSprTick;
  const int W = (int)ceilf((x1 - x0) * rs) + 4, H = (int)ceilf((y1 - y0) * rs) + 4;
  bool got = sp.reserve(W, H);
  for (int tries = 0; !got && tries < 28; tries++) {   // no memory: the pictures used longest ago give theirs back
    Sprite* old = nullptr; for (Sprite& o : gSpr) if (&o != &sp && o.px && (!old || o.used < old->used)) old = &o;
    if (!old) break;
    old->release(); gSprFreed++; got = sp.reserve(W, H);
  }
  if (!got) { gSprFail++; return; }
  sp.ax = 2 - x0 * rs; sp.ay = 2 - y0 * rs;
  Canvas sc; sc.attach(sp.px, sp.w, sp.h); sc.keepAlpha = true; sc.ox = sp.ax; sc.oy = sp.ay;
  draw(sc); sp.bound(); sp.ok = true; gSprDrawn++;
}
// the picture for `key`: found, or drawn now by draw(canvas) inside the box (x0,y0)-(x1,y1) at rs pixels per unit
template <class DRAW>
static const Sprite& sprite(uint32_t key, float x0, float y0, float x1, float y1, float rs, DRAW draw) {
  Sprite* pick = &gSpr[0];
  for (Sprite& sp : gSpr) { if (sp.ok && sp.key == key) { sp.used = ++gSprTick; return sp; } if ((sp.ok ? sp.used : 0) < (pick->ok ? pick->used : 0)) pick = &sp; }
  spriteFill(*pick, key, x0, y0, x1, y1, rs, draw);
  return *pick;
}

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
    Lst(c, X, mnf(px, tipx) - wid, mnf(py, tipy) - wid, mxf(px, tipx) + wid, mxf(py, tipy) + wid,   // blade + its thin outline
        [=](float x, float y) { return sdEllipse(x, y, mx, my, len * 0.5f, wid * 0.5f, a); },
        Linear(px, py, tipx, tipy, grad2(w1, w0)), op * wgt, 1.2f, 0.7f, mix(w1, rgb(40, 90, 120), 0.35f), op * wgt * 0.5f);
  }
  // soft sweep glow between the two ends
  L(c, X, px - len, py - len, px + len, py + len,
    [=](float x, float y) { return sdArc(x, y, px, py, len * 0.62f, len * 0.55f, a0, a1); }, Solid{w1}, op * 0.16f, 10);
}

static void drawEye(Canvas& c, const Xf& X, float ex, float ey, float rx, float ry, const Pose& p, bool blink, const Palette& pal, float near) {
  Col dark = rgb(27, 22, 46);
  if (p.dizzy) {   // spiral eyes
    float xs[24], ys[24]; float th = 0;
    for (int i = 0; i < 24; i++) { th = i * 0.55f; float r = 1.2f + i * (mnf(rx, ry) * 0.9f / 24);
      xs[i] = ex + cosf(th) * r; ys[i] = ey + sinf(th) * r; }
    for (int i = 0; i + 1 < 24; i++) { float ax = xs[i], ay = ys[i], bx = xs[i + 1], by = ys[i + 1];
      Ls(c, X, mnf(ax, bx) - 3, mnf(ay, by) - 3, mxf(ax, bx) + 3, mxf(ay, by) + 3, [=](float x, float y) { return sdSeg(x, y, ax, ay, bx, by, 1.5f); }, dark); }
    return;
  }
  if (p.happyEyes || p.closedEyes || blink) {
    bool up = p.happyEyes && !blink && !p.closedEyes;   // ^ for happy, a soft u for closed
    float w = rx * 0.95f, hgt = up ? -ry * 0.55f : ry * 0.32f, base = ey + (up ? ry * 0.15f : 0);
    float r0 = mxf(1.6f, rx * 0.2f);
    Stroke st(ex - w, base, ex, base + hgt * 2, ex + w, base, r0, r0, 10);
    L(c, X, ex - w - 4, ey - ry, ex + w + 4, ey + ry, [&](float x, float y) { return st(x, y); }, Solid{dark});
    return;
  }
  float sx = p.lookX * rx * 0.16f, sy = p.lookY * ry * 0.12f;
  float cx = ex + sx, cy = ey + sy;
  // the eye: deep navy glass
  L(c, X, cx - rx, cy - ry, cx + rx, cy + ry, [=](float x, float y) { return sdEllipse(x, y, cx, cy, rx, ry); },
    Linear(cx, cy - ry, cx, cy + ry, grad3(rgb(18, 15, 36), rgb(30, 30, 66), rgb(52, 70, 140), 0.55f)));
  // warm glow low in the eye
  L(c, X, cx - rx, cy, cx + rx, cy + ry, [=](float x, float y) { return mxf(sdEllipse(x, y, cx, cy + ry * 0.5f, rx * 0.62f, ry * 0.36f), sdEllipse(x, y, cx, cy, rx, ry)); },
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
      float dl = (x - cx) * nx + (y - lidY) * ny; return mxf(sdEllipse(x, y, cx, cy, rx + 0.8f, ry + 0.8f), -dl); },
      Radial(-18, -26, 100, grad4(pal.body0, 0, pal.body1, 0.45f, pal.body2, 0.8f, pal.body3, 1)));
    L(c, X, cx - rx - 2, cy - ry - 2, cx + rx + 2, cy + ry + 2, [=](float x, float y) {
      float dl = (x - cx) * nx + (y - lidY) * ny; return mxf(sdEllipse(x, y, cx, cy, rx + 0.8f, ry + 0.8f), fabsf(dl) - 0.9f); }, Solid{dark}, 0.55f);
  }
}

// The bird is four pictures (see the sprites above): far wing, body, face, near wing. Each is drawn in the bird's own
// units around its middle, and drawBird() only places them: bobbing, leaning and the wings' little swing cost a copy.
static void birdBody(Canvas& c, const Xf& X, const Pose& p, const Palette& pal) {
  bool chick = p.stage == STAGE_CHICK, golden = p.stage == STAGE_GOLDEN;
  const float R = chick ? 46 : 54;
  Radial body(-18, -26, R * 1.85f, grad4(pal.body0, 0, pal.body1, 0.42f, pal.body2, 0.78f, pal.body3, 1));
  float droop = p.droop;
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
  Ls(c, X, -16, R - 10, 16, R + 12, [=](float x, float y) { return mnf(sdSeg(x, y, -6, R - 6, -9, R + 5, 2.6f), sdSeg(x, y, 7, R - 5, 6, R + 6, 2.6f)); }, foot);
  // crest (behind the head)
  {
    float d = droop * 10;
    if (chick) {
      float ax = 2, ay = -R + 4; float qx = 10, qy = -R - 16 + d, bx = -4, by = -R - 14 + d * 1.2f;
      Stroke st(ax, ay, qx, qy, bx, by, 3.6f, 1.4f, 10);
      L(c, X, -20, -R - 26, 24, -R + 10, [&](float x, float y) { return st(x, y); }, Linear(ax, ay, bx, by, grad2(pal.crest, pal.crestTip)));
    } else {
      struct F { float ax, ay, qx, qy, bx, by, r0; };
      F fs[3] = {{4, -R + 6, 2, -R - 13, -10, -R - 21 + d, 4.6f}, {-4, -R + 6, -14, -R - 10, -28, -R - 14 + d * 1.3f, 4.2f}, {-10, -R + 8, -24, -R - 2, -38, -R - 2 + d * 1.5f, 3.6f}};
      for (int k = 2; k >= 0; k--) {
        F f = fs[k];
        Stroke st(f.ax, f.ay, f.qx, f.qy, f.bx, f.by, f.r0, f.r0 * 0.3f, 10);
        L(c, X, f.bx - 8, f.by - 8, f.ax + 10, f.ay + 8, [&](float x, float y) { return st(x, y); }, Linear(f.ax, f.ay, f.bx, f.by, grad3(pal.body2, pal.crest, pal.crestTip, 0.45f)));
      }
    }
  }
  // body (the chick is fluffy on top)
  float fx[9], fy[9];   // the chick's fluff: nine little bumps along the top (worked out once, not per pixel)
  for (int i = 0; i < 9; i++) { float a = (-160 + i * 17.5f) * DEG; fx[i] = cosf(a) * (R - 2); fy[i] = sinf(a) * (R - 2); }
  auto bodySd = [=](float x, float y) {
    float d = sdCircle(x, y, 0, 0, R);
    if (chick) for (int i = 0; i < 9; i++) d = mnf(d, sdCircle(x, y, fx[i], fy[i], 6.5f));
    return d; };
  L(c, X, -R - 8, -R - 8, R + 8, R + 8, bodySd, body);
  // iridescent sheen on the back, and a soft top light
  L(c, X, -R, -R, R, R, [=](float x, float y) { return mxf(sdEllipse(x, y, -R * 0.36f, -R * 0.5f, R * 0.66f, R * 0.4f, -0.6f), bodySd(x, y)); }, Solid{pal.sheen}, golden ? 0.18f : 0.24f, 9);
  L(c, X, -R, -R, R, R, [=](float x, float y) { return sdEllipse(x, y, -R * 0.42f, -R * 0.56f, R * 0.30f, R * 0.15f, -0.62f); }, Solid{rgb(255, 255, 255)}, 0.42f, 5);
  // throat: a ruby gorget band under the eyes (the belly covers its lower half), rosy cheeks on the chick
  if (!chick) {
    L(c, X, -10, -R * 0.4f, R, R * 0.6f, [=](float x, float y) { return mxf(sdEllipse(x, y, R * 0.5f, R * 0.06f, R * 0.52f, R * 0.33f, -0.2f), bodySd(x, y) + 0.6f); },
      Radial(R * 0.7f, -R * 0.1f, R * 0.75f, grad3(rgb(255, 120, 186), rgb(226, 34, 110), rgb(140, 20, 84), 0.55f)));
    for (int k = 0; k < 4; k++) { float gx = R * (0.32f + k * 0.14f), gy = -R * (0.12f - k * 0.015f);   // tiny glints like feather scales
      Ls(c, X, gx - 5, gy - 5, gx + 5, gy + 5, [=](float x, float y) { return sdEllipse(x, y, gx, gy, 3.2f, 1.4f, -0.3f); }, rgb(255, 214, 236), 0.55f, 1.2f); }
  }
  // belly
  L(c, X, -R, -R * 0.3f, R, R, [=](float x, float y) { return mxf(sdEllipse(x, y, R * 0.2f, R * 0.5f, R * 0.74f, R * 0.56f, -0.15f), bodySd(x, y) + 0.6f); },
    Linear(0, R * 0.05f, 0, R, grad2(golden ? rgb(255, 249, 226) : rgb(255, 248, 234), golden ? rgb(247, 214, 150) : rgb(244, 212, 178))), 1, 1.6f);
  if (chick) Ls(c, X, -10, -10, R, R * 0.5f, [=](float x, float y) { return sdEllipse(x, y, R * 0.18f, R * 0.08f, R * 0.17f, R * 0.1f); }, rgb(255, 128, 150), 0.5f, 3);
}
static void birdFace(Canvas& c, const Xf& X, const Pose& p, const Palette& pal, bool blink) {
  bool chick = p.stage == STAGE_CHICK;
  const float R = chick ? 46 : 54;
  float droop = p.droop;
  // eyes (near one bigger, far one turned away)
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
      Stroke st(bx0, by0, qx, qy, ex, ey, rr0, rr1, 8);
      L(c, X, mnf(bx0, ex) - 8, mnf(by0, ey) - 8, mxf(bx0, ex) + 8, mxf(by0, ey) + 8, [&](float x, float y) { return st(x, y); }, Linear(bx0, by0 - rr0, bx0, by0 + rr0, grad2(col0, col1)));
    };
    if (open > 0.05f) beak(aL, len * 0.82f, r0 * 0.75f, 1.0f, rgb(80, 64, 88), rgb(46, 36, 54));
    beak(aU, len, r0, chick ? 2.0f : 1.2f, rgb(88, 76, 102), rgb(34, 28, 42));
  }
}
static void birdWing(Canvas& c, const Xf& X, const Pose& p, const Palette& pal, bool nearWing) {
  bool chick = p.stage == STAGE_CHICK;
  const float R = chick ? 46 : 54, fan = 0.32f * p.flap;
  if (!nearWing) drawWingFan(c, X, 2, -R * 0.42f, chick ? 40 : 66, chick ? 13 : 15, (-150 * DEG) - fan, (-72 * DEG) + fan * 0.6f, pal.wing0, mix(pal.wing1, pal.sheen, 0.25f), 0.85f);
  else if (p.wingOpen > 0.5f) drawWingFan(c, X, -R * 0.16f, -R * 0.28f, chick ? 42 : 72, chick ? 14 : 16, (-178 * DEG) - fan, (-100 * DEG) + fan * 0.7f, pal.wing0, pal.wing1, 1.0f);
  else {   // folded along the side
    L(c, X, -R, -10, R * 0.4f, R, [=](float x, float y) { return sdEllipse(x, y, -R * 0.25f, R * 0.18f, R * 0.68f, R * 0.27f, 0.42f); },
      Linear(R * 0.2f, 0, -R * 0.8f, R * 0.5f, grad3(pal.body1, pal.body2, pal.body3, 0.5f)));
    for (int k = 0; k < 3; k++) { float o = k * 6.0f;
      Ls(c, X, -R, 0, R * 0.2f, R * 0.8f, [=](float x, float y) { return sdTaper(x, y, -R * 0.05f - o, R * 0.06f + o * 0.6f, -R * 0.78f - o * 0.3f, R * 0.4f + o * 0.6f, 1.1f, 0.5f); }, pal.body0, 0.35f); }
  }
}
// cx, cy: centre of the body on screen; sc: size (1 = adult at 54 px radius); rs: the size its pictures are made at
// (the size it usually has there, so the copy is one to one and stays crisp)
static void drawBird(Canvas& c, float cx, float cy, float sc, float lean, const Pose& p, float t, float blink01, float rs) {
  Palette pal = paletteFor(p.stage);
  bool chick = p.stage == STAGE_CHICK, golden = p.stage == STAGE_GOLDEN, blink = blink01 > 0, open = p.wingOpen > 0.5f;
  const float R = chick ? 46 : 54, fan = 0.32f * p.flap;
  if (golden) {   // warm halo and slow orbiting sparkles
    c.circle(cx, cy, 96 * sc, rgb(255, 214, 110), 0.30f, 70 * sc);
    for (int i = 0; i < 3; i++) { float a = t * 0.8f + i * TAU / 3; float sx = cx + cosf(a) * 86 * sc, sy = cy + sinf(a) * 66 * sc;
      c.sparkle(sx, sy, (7 + 3 * sinf(t * 3 + i)) * sc, rgb(255, 244, 200), 0.9f, a); }
  }
  const Aff M = Aff::trs(cx, cy, lean, sc);
  const uint32_t kb = fkey(0xB12Du, {(float)p.stage, rs});
  const Xf X(0, 0, rs, 0);
  if (open) {   // far wing (behind the body)
    const float px = 2, py = -R * 0.42f, e = (chick ? 40 : 66) + 28;
    c.blit(sprite(fkey(kb ^ 1, {fan}), px - e, py - e, px + e, py + e, rs, [&](Canvas& sc_) { birdWing(sc_, X, p, pal, false); }),
           M * Aff::about(px, py, sinf(t * 9.0f) * 0.06f));
  }
  c.blit(sprite(fkey(kb ^ 2, {p.droop}), -92, -R - 34, R + 12, 84, rs, [&](Canvas& sc_) { birdBody(sc_, X, p, pal); }), M);
  c.blit(sprite(fkey(kb ^ 3, {p.eyeOpen, p.sadTilt, p.lookX, p.lookY, p.beakOpen, p.droop, (float)(p.happyEyes | p.closedEyes << 1 | p.dizzy << 2 | blink << 3)}),
                -12, -52, 130, 40, rs, [&](Canvas& sc_) { birdFace(sc_, X, p, pal, blink); }), M);
  { const float px = -R * 0.16f, py = -R * 0.28f, e = (chick ? 42 : 72) + 30;   // near wing: a fan, or folded while asleep
    c.blit(sprite(fkey(kb ^ 4, {fan, open ? 1.0f : 0.0f}), px - e, py - e, px + e, py + e, rs, [&](Canvas& sc_) { birdWing(sc_, X, p, pal, true); }),
           open ? M * Aff::about(px, py, sinf(t * 9.0f + 1.3f) * 0.07f) : M); }
}

// ------------------------------------------------------------------ props
static void eggShape(Canvas& c, const Xf& X, int cracks) {
  auto eggSd = [](float x, float y) { float k = 1 + 0.16f * clampf(-y * 0.02f, -1, 1); return sdEllipse(x * k, y, 0, 0, 39, 50) / mxf(k, 1.0f); };
  L(c, X, -46, -56, 46, 56, eggSd, Radial(-14, -22, 78, grad3(rgb(255, 253, 246), rgb(246, 232, 208), rgb(214, 190, 158), 0.55f)));
  struct S { float x, y, r; } sp[] = {{-14, -20, 4.5f}, {10, -30, 3}, {18, -6, 5}, {-22, 8, 3.5f}, {4, 14, 4}, {-6, -38, 2.6f}, {24, 18, 2.8f}, {-14, 30, 3.2f}, {12, 34, 2.4f}};
  for (auto& s : sp) Ls(c, X, s.x - 6, s.y - 6, s.x + 6, s.y + 6, [=](float x, float y) { return mxf(sdEllipse(x, y, s.x, s.y, s.r * 1.2f, s.r, 0.5f), eggSd(x, y)); }, rgb(88, 170, 150), 0.42f, 1.2f);
  L(c, X, -30, -46, 0, -10, [=](float x, float y) { return sdEllipse(x, y, -15, -28, 9, 15, 0.4f); }, Solid{rgb(255, 255, 255)}, 0.55f, 4);
  if (cracks > 0) {
    float xs[7] = {-26, -15, -8, 2, 9, 18, 27}, ys[7] = {-6, -14, -4, -15, -5, -13, -3};
    int n = 1 + cracks * 6 / 5; if (n > 7) n = 7;
    for (int i = 0; i + 1 < n; i++) { float ax = xs[i], ay = ys[i], bx = xs[i + 1], by = ys[i + 1];
      Ls(c, X, mnf(ax, bx) - 3, mnf(ay, by) - 3, mxf(ax, bx) + 3, mxf(ay, by) + 3, [=](float x, float y) { return sdSeg(x, y, ax, ay, bx, by, 1.3f); }, rgb(110, 80, 58), 0.9f); }
  }
}
// rs: the size the egg's picture is made at (its usual size there)
static void drawEgg(Canvas& c, float cx, float cy, float sc, float wob, int cracks, float t, float rs = 1) {
  c.blit(sprite(fkey(0xE66u, {(float)cracks, rs}), -50, -60, 50, 60, rs, [&](Canvas& sc_) { eggShape(sc_, Xf(0, 0, rs, 0), cracks); }), Aff::trs(cx, cy, wob, sc));
}
static void nestShape(Canvas& c, float cx, float cy, bool front);
static void drawNest(Canvas& c, float cx, float cy, bool front, float s = 1) {
  c.blit(sprite(fkey(0x9E57u, {front ? 1.0f : 0.0f}), -90, -34, 90, 40, 1, [&](Canvas& sc_) { nestShape(sc_, 0, 0, front); }), Aff::trs(cx, cy, 0, s));
}
static void nestShape(Canvas& c, float cx, float cy, bool front) {
  Col twig = rgb(150, 104, 66), twigL = rgb(196, 150, 104), dark = rgb(84, 56, 36);
  if (!front) {
    c.draw(boxe(cx, cy, 74, 30), [=](float x, float y) { return sdEllipse(x, y, cx, cy, 72, 26); }, Linear(cx, cy - 26, cx, cy + 26, grad2(rgb(120, 82, 52), rgb(78, 52, 33))));
    c.draw(boxe(cx, cy - 6, 58, 14), [=](float x, float y) { return sdEllipse(x, y, cx, cy - 6, 56, 13); }, Linear(cx, cy - 18, cx, cy + 6, grad2(rgb(60, 40, 26), rgb(92, 64, 40))));
    return;
  }
  // front half of the bowl with woven twigs and a little moss
  c.draw(Box{cx - 76, cy - 4, cx + 76, cy + 30}, [=](float x, float y) { return mxf(sdEllipse(x, y, cx, cy + 2, 72, 24), cy - 2 - y); },
         Linear(cx, cy - 2, cx, cy + 26, grad3(twigL, twig, rgb(96, 64, 40), 0.4f)));
  for (int i = 0; i < 6; i++) {
    float y0 = cy + 1 + i * 4.0f, wv = 64 - i * 7.0f;
    c.curve(cx - wv, y0 + 2, cx, y0 + 9 + (i & 1) * 3, cx + wv, y0 - 1, 1.6f, 1.6f, i & 1 ? twigL : dark, 0.55f);
  }
  c.seg(cx + 52, cy - 2, cx + 82, cy - 12, 1.8f, twig); c.seg(cx - 58, cy + 2, cx - 84, cy - 6, 1.6f, twigL);
  c.ellipse(cx - 34, cy + 2, 12, 5, 0.1f, rgb(118, 180, 104), 0.85f); c.ellipse(cx + 26, cy + 4, 10, 4, -0.15f, rgb(140, 196, 118), 0.85f);
}
static void branchShape(Canvas& c, float cx, float cy);
static void drawBranch(Canvas& c, float cx, float cy, float sx = 1, float sy = 1) {
  c.blit(sprite(0xB4A9C4u, -242, -62, 76, 40, 1, [&](Canvas& sc_) { branchShape(sc_, 0, 0); }), Aff::trs(cx, cy, 0, sx, sy));
}
static void branchShape(Canvas& c, float cx, float cy) {   // the sleeping perch, coming in from the left edge
  c.draw(Box{cx - 230, cy - 14, cx + 70, cy + 14}, [=](float x, float y) { return sdTaper(x, y, cx - 230, cy + 6, cx + 62, cy - 2, 9, 4.5f); },
         Linear(cx, cy - 8, cx, cy + 8, grad3(rgb(150, 106, 72), rgb(112, 76, 50), rgb(76, 50, 34), 0.5f)));
  c.seg(cx - 60, cy + 3, cx - 98, cy - 26, 3.2f, rgb(112, 76, 50));
  Col l0 = rgb(92, 190, 132), l1 = rgb(58, 148, 104);
  c.draw(boxc(cx - 104, cy - 36, 20), [=](float x, float y) { return sdEllipse(x, y, cx - 104, cy - 36, 18, 8, -0.9f); }, Linear(cx - 112, cy - 44, cx - 96, cy - 28, grad2(l0, l1)));
  c.draw(boxc(cx - 140, cy + 14, 20), [=](float x, float y) { return sdEllipse(x, y, cx - 140, cy + 14, 17, 7.5f, 0.6f); }, Linear(cx - 150, cy + 8, cx - 130, cy + 20, grad2(l0, l1)));
  c.draw(boxc(cx + 40, cy + 10, 16), [=](float x, float y) { return sdEllipse(x, y, cx + 40, cy + 10, 14, 6, 0.7f); }, Linear(cx + 32, cy + 4, cx + 48, cy + 16, grad2(l0, l1)));
}
// fuchsia-like trumpet flower hanging from a stem; (mx,my) is its mouth, where the beak goes
static void fuchsiaShape(Canvas& c, float mx, float my, float g);
static void drawFuchsia(Canvas& c, float mx, float my, float g, float t) {
  if (g <= 0.01f) return;
  c.blit(sprite(fkey(0xF5C4u, {g}), -74, -200, 120, 60, 1, [&](Canvas& sc_) { fuchsiaShape(sc_, 0, 0, g); }), Aff::trs(mx + sinf(t * 1.6f) * 1.5f, my));   // it sways
}
static void fuchsiaShape(Canvas& c, float mx, float my, float g) {
  const float k = 1.45f * (0.55f + 0.45f * g), ux = -0.45f, uy = 0.893f;     // flower axis points down-left at the bird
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
static void daisyShape(Canvas& c, float x, float y, float s, uint8_t hue, float op, float droop);
static void drawDaisy(Canvas& c, float x, float y, float s, uint8_t hue, float op, float droop) {
  if (droop > 0) { daisyShape(c, x, y, s, hue, op, droop); return; }   // wilting changes its shape: drawn afresh
  c.blit(sprite(fkey(0xDA15u, {(float)hue}), -38, -38, 38, 42, 1, [&](Canvas& sc_) { daisyShape(sc_, 0, 0, 1, hue, 1, 0); }), Aff::trs(x, y, 0, s), op);
}
static void daisyShape(Canvas& c, float x, float y, float s, uint8_t hue, float op, float droop) {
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
static void iconWifi(Canvas& c, float x, float y, int bars, Col ink, float s = 1) {
  for (int i = 0; i < 3; i++) { float r = (4.5f + i * 4.5f) * s; bool on = bars >= i + 2;
    c.arc(x, y, r, 2.4f * s, -135 * DEG, -45 * DEG, ink, on ? 0.9f : 0.22f); }
  c.circle(x, y, 2.0f * s, ink, bars >= 1 ? 0.9f : 0.22f);
  if (bars < 0) c.seg(x - 9 * s, y - 13 * s, x + 8 * s, y + 2 * s, 1.3f * s, ink, 0.7f);
}
static void iconBattery(Canvas& c, float x, float y, float lvl, bool chg, Col ink, float s = 1) {
  c.fill(Box{x - 12 * s, y - 6.5f * s, x + 12 * s, y + 6.5f * s}, [=](float xx, float yy) { return fabsf(sdRoundBox(xx, yy, x - 1 * s, y, 10 * s, 5.5f * s, 3 * s)) - 0.9f * s; }, ink, 0.85f);
  c.roundBox(x + 10.5f * s, y, 1.5f * s, 2.5f * s, 1.2f * s, ink, 0.85f);
  if (lvl >= 0) {
    Col f = lvl < 0.15f ? rgb(255, 92, 92) : lvl < 0.35f ? rgb(255, 190, 70) : rgb(64, 214, 150);
    float wdt = 16.4f * s * clampf(lvl, 0.06f, 1);
    c.roundBox(x - 9.2f * s + wdt * 0.5f, y, wdt * 0.5f, 3.4f * s, 1.6f * s, f);
  }
  if (chg) { float xs[6] = {x + 1 * s, x - 4 * s, x - 0.5f * s, x - 2 * s, x + 3.5f * s, x}, ys[6] = {y - 8 * s, y + 1 * s, y + 1 * s, y + 8 * s, y - 1.5f * s, y - 1.5f * s}; c.poly(xs, ys, 6, rgb(255, 214, 70)); }
}
static void iconDrop(Canvas& c, float x, float y, float s, Col col) {
  c.fill(boxc(x, y, 8 * s), [=](float xx, float yy) { float d = sdCircle(xx, yy, x, y + 1.5f * s, 4.2f * s); float xs2[3] = {x - 3.6f * s, x + 3.6f * s, x}, ys2[3] = {y, y, y - 6.5f * s}; return mnf(d, sdPoly(xx, yy, xs2, ys2, 3)); }, col);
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
  c.draw(boxc(x, y, r), [=](float xx, float yy) { return mxf(fabsf(sdCircle(xx, yy, x - 15 * s, y + 9 * s, 17 * s)) - 2.6f * s, sdCircle(xx, yy, x, y, r - 0.5f)); }, Solid{rgb(255, 214, 80)}, op);
  c.draw(boxc(x, y, r), [=](float xx, float yy) { return mxf(fabsf(sdCircle(xx, yy, x + 17 * s, y - 11 * s, 17 * s)) - 2.6f * s, sdCircle(xx, yy, x, y, r - 0.5f)); }, Solid{rgb(255, 104, 120)}, op);
  c.ellipse(x - 4 * s, y - 5.5f * s, 3.6f * s, 2.2f * s, -0.6f, rgb(255, 255, 255), 0.7f * op);
}
static void iconMoon(Canvas& c, float x, float y, float s, float op) {
  float r = 11.5f * s;
  c.draw(boxc(x, y, r), [=](float xx, float yy) { return mxf(sdCircle(xx, yy, x, y, r), -sdCircle(xx, yy, x + 6 * s, y - 4.5f * s, r * 0.86f)); },
         Radial(x - 5 * s, y + 3 * s, r * 1.6f, grad2(rgb(255, 240, 186), rgb(246, 196, 92))), op);
  c.sparkle(x + 8 * s, y + 4 * s, 3.6f * s, rgb(255, 236, 170), op);
}

// ------------------------------------------------------------------ static layer
// Is this page on the screen (at rest or part-way through a swipe)? off: how far right of the screen's left edge it starts.
static bool pageOn(const PetWorld& w, int page, float* off = nullptr) {
  float o = -lroundf(w.cardPos * PET_W) + posOf(w, page) * PET_W; if (off) *off = o; return o > -PET_W && o < PET_W; }
// Each page adds only what it shows itself, so a page's picture rests while something changes on another page
// (before Dec 24 2026 the minute was in every page's key and every picture was redrawn every minute).
uint32_t pet_staticKey(const PetWorld& w) {
  uint32_t k = 2166136261u;
  auto mixk = [&](uint32_t v) { k = (k ^ v) * 16777619u; };
  const PetSave& s = w.s;
  mixk((uint32_t)lroundf(w.cardPos * PET_W)); mixk(w.mode == MODE_PLAY || w.mode == MODE_PLAY_END || w.mode == MODE_SPLASH);
  mixk(w.timeValid ? (uint32_t)(w.hour * 60 + w.minute) / 5 : 9999u); mixk(s.lang); mixk(w.theme); mixk(pet_pageCount(w));   // the sky moves in 5-minute steps (skyFor)
  auto status = [&] { mixk(w.timeValid ? w.hour * 60 + w.minute : 9999); mixk(w.wifiBars + 8); mixk(w.linked); mixk(w.portal);
                      mixk(w.battery < 0 ? 999 : (uint32_t)(w.battery * 20)); mixk(w.charging); };
  auto name = [&] { mixk(s.nameIdx); mixk(skey(7, s.customName)); };
  if (pageOn(w, PAGE_HOME)) { status(); mixk((uint32_t)(w.wday | w.mday << 3 | w.month << 8)); mixk(w.clock24); }
  if (pageOn(w, PAGE_PET)) { status(); mixk((uint32_t)s.nectar); mixk((uint32_t)s.happy); mixk((uint32_t)s.energy); mixk(buttonsShown(w)); mixk(buttonsLive(w)); }
  if (pageOn(w, PAGE_STATS)) { name(); mixk(s.stage); mixk(pet_level(s)); mixk((uint32_t)(levelProgress(s) * 100)); mixk(s.tapsHelped); mixk(s.ageSec / 3600); }
  if (pageOn(w, PAGE_SET)) { name(); mixk(s.sound); mixk(s.brightness); mixk((uint32_t)(w.sheet | w.setScreen << 4 | w.clock24 << 8 | w.petOn << 9));
    mixk(w.wifiBars + 8); mixk((uint32_t)(w.bleState | w.blePhones << 4));
    if (w.sheet >= SHEET_WIFI) { mixk(skey(1, w.netName)); mixk(skey(2, w.netIp)); mixk(skey(3, w.hostName)); } }
  if (pageOn(w, PAGE_PILOT)) { mixk((uint32_t)(w.pilotAccept | w.pilotStop << 1 | w.usbHost << 2 | (w.wifiBars >= 0) << 3 | (w.bleState == 4) << 4 | w.tapAbs << 5 | w.sheet << 8));
    mixk((uint32_t)(w.tapSettle | w.tapStep << 8 | w.tapHold << 16)); mixk(w.pilotApp[0] && w.t - w.pilotAppAt < 90 ? skey(5, w.pilotApp) : 0u); }   // not the taps: they are in the live layer
  return k;
}

static void skyPixels(Canvas& c, const PetWorld& w, const Sky& sk);
// The sky (with its daylight, soft discs and stars) is the same on every page and only changes with the time of day,
// so it is kept as one finished picture and copied (Dec 23 2026: redrawing it was most of a 290 ms pause whenever the
// background changed, e.g. at a button press).
static uint32_t* gSkyPx = nullptr; static uint32_t gSkyKey = 0; static bool gSkyOk = false;
static void drawSky(Canvas& c, const PetWorld& w, const Sky& sk) {
  if (c.w != PET_W || c.h != PET_H || c.keepAlpha) { skyPixels(c, w, sk); return; }
  if (!gSkyPx) gSkyPx = (uint32_t*)gfx_bigAlloc((size_t)PET_W * PET_H * 4);
  if (!gSkyPx) { skyPixels(c, w, sk); return; }
  uint32_t key = fkey(0x5C1Eu, {(float)sk.c0, (float)sk.c1, sk.night, (float)(sk.stars | sk.discs << 1)});
  if (!gSkyOk || key != gSkyKey) { Canvas b; b.attach(gSkyPx, PET_W, PET_H); b.ox = c.ox; b.oy = c.oy; skyPixels(b, w, sk); gSkyKey = key; gSkyOk = true; }
  memcpy(c.px, gSkyPx, (size_t)PET_W * PET_H * 4); c.markRows(0, PET_H);
}
static void skyPixels(Canvas& c, const PetWorld& w, const Sky& sk) {
  // radial sky, straight into the buffer (the biggest fill of all, so no per-pixel coverage work), and in the same
  // pass the soft daylight from the top left: a white disc of radius 120 at (118, 92) that fades out over 120 more
  const float lightA = 0.30f * (1 - sk.night); const int aFull = (int)(lightA * 256.0f + 0.5f); const bool light = lightA > 0.003f;
  for (int y = c.clipY0; y < c.clipY1; y++) {
    uint32_t* row = c.px + y * c.w; float dy = y + 0.5f - (130 + PET_DY), ly = y + 0.5f - c.oy - 92;
    for (int x = c.clipX0; x < c.clipX1; x++) { float dx = x + 0.5f - (CX + PET_DX); float u = mnf(1.0f, sqf(dx * dx + dy * dy) * (1.0f / 330)); u = u * u * (3 - 2 * u);
      Col p = mix(sk.c0, sk.c1, u);
      if (light) { float lx = x + 0.5f - c.ox - 118, cov = 1.5f - sqf(lx * lx + ly * ly) * (1.0f / 120);
        if (cov > 0) { int a = cov >= 1 ? aFull : (int)(cov * lightA * 256.0f + 0.5f), r = cr(p), g = cg(p), b = cb(p);
          r += (255 - r) * a >> 8; g += (255 - g) * a >> 8; b += (255 - b) * a >> 8; p = rgb(r, g, b); } }
      row[x] = p; }
  }
  c.markRows(c.clipY0, c.clipY1);
  struct B { float x, y, r, a; } bk[] = {{86, 150, 34, 0.10f}, {336, 118, 22, 0.12f}, {318, 262, 44, 0.07f}, {120, 268, 18, 0.10f}, {262, 74, 12, 0.14f}};
  if (sk.discs) for (auto& b : bk) c.circle(b.x, b.y, b.r, rgb(255, 255, 255), b.a * (1 - sk.night * 0.4f), 3);
  if (sk.stars && sk.night > 0.05f) {   // stars
    uint32_t sd = 777;
    for (int i = 0; i < 46; i++) {
      sd = sd * 1664525u + 1013904223u; float x = 20 + (sd >> 8) % 372; sd = sd * 1664525u + 1013904223u; float y = 20 + (sd >> 8) % 300;
      sd = sd * 1664525u + 1013904223u; float r = 0.7f + ((sd >> 8) % 100) / 100.0f;
#if PET_RECT
      x = SX0 + 14 + (x - 20) * (PET_W - 28) / 372.0f; y = SY0 + 16 + (y - 20) * 1.12f;   // spread over the whole sky
#else
      if ((x - CX) * (x - CX) + (y - CY) * (y - CY) > 186 * 186) continue;
#endif
      if (r > 1.5f) c.sparkle(x, y, r * 2.6f, rgb(255, 250, 225), 0.8f * sk.night); else c.circle(x, y, r, rgb(255, 255, 255), 0.75f * sk.night);
    }
  }
}

// One care bar (0 nectar, 1 happy, 2 energy): its track, its fill and the shine on the fill.
struct BarLook { float a0, a1; Col c0, c1; int dir; };
static const BarLook BARS[3] = {{ARC_N0, ARC_N1, rgb(255, 96, 138), rgb(255, 160, 96), 1}, {ARC_H0, ARC_H1, rgb(255, 186, 40), rgb(255, 222, 92), 0}, {ARC_E0, ARC_E1, rgb(70, 220, 186), rgb(84, 164, 255), -1}};
#if PET_RECT
struct BarLine { float ax, ay, bx, by, nx, ny; };   // a = empty end; n points into the screen
static BarLine barLine(int i) {
  const float xl = SX0 + BAR_IN, xr = SX1 - BAR_IN, yb = SY1 - BAR_IN;
  if (i == 0) return {xl, BAR_Y1, xl, BAR_Y0, 1, 0};
  if (i == 1) return {CX - BAR_HW, yb, CX + BAR_HW, yb, 0, -1};
  return {xr, BAR_Y1, xr, BAR_Y0, -1, 0};
}
static Box barBox(int i) { BarLine b = barLine(i); return boxpts(b.ax, b.ay, b.bx, b.by, RING_TH * 0.5f + 4); }
static void ringBar(Canvas& c, const Sky& sk, int i, float v) {
  const BarLook& a = BARS[i]; const BarLine b = barLine(i); const float hr = RING_TH * 0.5f;
  c.seg(b.ax, b.ay, b.bx, b.by, hr, sk.ink, 0.13f);
  if (v < 0.015f) return;
  float fx0 = b.ax, fy0 = b.ay, fx1 = b.ax + (b.bx - b.ax) * v, fy1 = b.ay + (b.by - b.ay) * v;
  if (a.dir == 0) { float mx = (b.ax + b.bx) * 0.5f, hx = (b.bx - b.ax) * 0.5f * v; fx0 = mx + hx; fx1 = mx - hx; }   // happy grows from the middle
  c.draw(boxpts(fx0, fy0, fx1, fy1, hr), [=](float x, float y) { return sdSeg(x, y, fx0, fy0, fx1, fy1, hr); }, Linear(fx0, fy0, fx1, fy1, grad2(a.c0, a.c1)));
  float len = fabsf(fx1 - fx0) + fabsf(fy1 - fy0);
  if (len > 9) { float ux = (fx1 - fx0) / len, uy = (fy1 - fy0) / len, ox = b.nx * 2.2f, oy = b.ny * 2.2f;
    c.seg(fx0 + ux * 4 + ox, fy0 + uy * 4 + oy, fx1 - ux * 4 + ox, fy1 - uy * 4 + oy, 1.3f, rgb(255, 255, 255), 0.32f); }
}
#else
static Box barBox(int i) {   // the box around a piece of the ring
  const BarLook& a = BARS[i]; Box b{1e9f, 1e9f, -1e9f, -1e9f};
  for (int k = 0; k <= 24; k++) { float t = a.a0 + (a.a1 - a.a0) * k / 24, x = CX + cosf(t) * RING_R, y = CY + sinf(t) * RING_R;
    b.x0 = mnf(b.x0, x); b.y0 = mnf(b.y0, y); b.x1 = mxf(b.x1, x); b.y1 = mxf(b.y1, y); }
  b.x0 -= RING_TH + 4; b.y0 -= RING_TH + 4; b.x1 += RING_TH + 4; b.y1 += RING_TH + 4; return b;
}
static void ringBar(Canvas& c, const Sky& sk, int i, float v) {
  const BarLook& a = BARS[i];
  c.arc(CX, CY, RING_R, RING_TH, a.a0, a.a1, sk.ink, 0.13f);
  if (v < 0.015f) return;
  float b0, b1, span = (a.a1 - a.a0) * v;
  if (a.dir > 0) { b0 = a.a0; b1 = a.a0 + span; } else if (a.dir < 0) { b0 = a.a1 - span; b1 = a.a1; } else { float m = (a.a0 + a.a1) * 0.5f; b0 = m - span * 0.5f; b1 = m + span * 0.5f; }
  float ex0 = CX + cosf(b0) * RING_R, ey0 = CY + sinf(b0) * RING_R, ex1 = CX + cosf(b1) * RING_R, ey1 = CY + sinf(b1) * RING_R;
  Grad g = grad2(a.dir < 0 ? a.c1 : a.c0, a.dir < 0 ? a.c0 : a.c1);
  c.draw(boxc(CX, CY, RING_R + RING_TH), [=](float x, float y) { return sdArc(x, y, CX, CY, RING_R, RING_TH, b0, b1); }, Linear(ex0, ey0, ex1, ey1, g));
  c.draw(boxc(CX, CY, RING_R + RING_TH), [=](float x, float y) { return sdArc(x, y, CX, CY, RING_R - 2.2f, 2.6f, b0 + 0.02f, b1 - 0.02f); }, Solid{rgb(255, 255, 255)}, 0.32f);
}
#endif
static void drawRing(Canvas& c, const PetWorld& w, const Sky& sk) {
  const PetSave& s = w.s;
  const float vals[3] = {floorf(s.nectar) / 100, floorf(s.happy) / 100, floorf(s.energy) / 100};   // whole percents, as in pet_staticKey
  for (int i = 0; i < 3; i++) {   // each bar is a picture: it changes every few minutes, the background far more often
    const float v = clampf(vals[i], 0, 1); const Box b = barBox(i);
    c.blit(sprite(fkey(0x8A25u, {(float)i, v, (float)sk.ink}), b.x0, b.y0, b.x1, b.y1, 1, [&](Canvas& sc_) { ringBar(sc_, sk, i, v); }), Aff::trs(0, 0));
  }
  // little marks just inside each bar
#if PET_RECT
  const float xl = SX0 + BAR_IN, xr = SX1 - BAR_IN, yb = SY1 - BAR_IN;
  iconDrop(c, xl + 21, 172, 1.1f, rgb(255, 110, 140));
  c.heart(CX, yb - 21, 11, rgb(255, 176, 40));
  iconBolt(c, xr - 21, 172, 1.05f, rgb(60, 196, 200));
#else
  float r = RING_R - 22;
  iconDrop(c, CX + cosf(191 * DEG) * r, CY + sinf(191 * DEG) * r, 1.1f, rgb(255, 110, 140));
  c.heart(CX, CY + r + 1, 11, rgb(255, 176, 40));
  iconBolt(c, CX + cosf(-11 * DEG) * r, CY + sinf(-11 * DEG) * r, 1.05f, rgb(60, 196, 200));
#endif
}

static void drawTopRow(Canvas& c, const PetWorld& w, const Sky& sk) {
  char tbuf[8]; if (w.timeValid) snprintf(tbuf, sizeof tbuf, "%d:%02d", w.hour, w.minute); else snprintf(tbuf, sizeof tbuf, "--:--");
  const float ty = 44 + TOP_DY;
  const float cw = PET_RECT ? 12 : 0;   // the bigger clock pushes the marks out
  c.text(F_CLOCK, CX, ty + (PET_RECT ? 12 : 9), tbuf, sk.ink, CENTER, 0.92f);
  iconWifi(c, CX - 64 - cw, ty + 5, w.portal ? 0 : w.wifiBars, sk.ink);
  // phone link: a filled green dot when the phone has the board, a hollow one when not
  if (w.linked) { c.circle(CX + 54 + cw, ty, 5, rgb(64, 214, 150)); c.circle(CX + 54 + cw, ty, 9, rgb(64, 214, 150), 0.25f, 5); }
  else c.fill(boxc(CX + 54 + cw, ty, 7), [=](float x, float y) { return fabsf(sdCircle(x, y, CX + 54 + cw, ty, 4.2f)) - 1.2f; }, sk.ink, 0.6f);
  iconBattery(c, CX + 80 + cw, ty, w.battery < 0 ? -1.0f : floorf(w.battery * 20) / 20, w.charging, sk.ink);
}

static void buttonShape(Canvas& c, const Sky& sk, int i, bool live, float x, float y);
static void drawButtons(Canvas& c, const PetWorld& w, const Sky& sk) {
  bool live = buttonsLive(w);
  for (int i = 0; i < 3; i++)
    c.blit(sprite(fkey(0xB077u, {(float)i, live ? 1.0f : 0.0f, (float)sk.c0, (float)sk.c1, sk.night}), -BTN_R - 16, -BTN_R - 14, BTN_R + 16, BTN_R + 22, 1,
                  [&](Canvas& sc_) { buttonShape(sc_, sk, i, live, 0, 0); }), Aff::trs(CX + (i - 1) * BTN_DX, BTN_Y));
}
static void buttonShape(Canvas& c, const Sky& sk, int i, bool live, float x, float y) {
  {
    c.circle(x, y + 4, BTN_R + 2, mix(rgb(20, 30, 70), sk.c1, 0.3f), 0.22f, 10);
    c.draw(boxc(x, y, BTN_R), [=](float xx, float yy) { return sdCircle(xx, yy, x, y, BTN_R); },
           Linear(x, y - BTN_R, x, y + BTN_R, grad2(mix(rgb(255, 255, 255), sk.c0, sk.night * 0.7f), mix(rgb(244, 246, 255), sk.c1, 0.25f + sk.night * 0.5f))), sk.night > 0.5f ? 0.32f : 0.86f);
    c.fill(boxc(x, y, BTN_R + 1), [=](float xx, float yy) { return fabsf(sdCircle(xx, yy, x, y, BTN_R - 0.8f)) - 0.8f; }, rgb(255, 255, 255), 0.55f);
    float op = live ? 1.0f : 0.38f;
    if (i == 0) iconFlower(c, x, y, 1.26f, op); else if (i == 1) iconBall(c, x, y, 1.26f, op); else iconMoon(c, x, y, 1.26f, op);
  }
}

static void glassShape(Canvas& c, const Sky& sk);
// The frosted panel behind the stats and settings pages covers nearly the whole screen, so the sky WITH the panel on it
// is kept as one finished picture and copied (Dec 25 2026: mixing the panel into the sky pixel by pixel was most of a
// 160 to 200 ms redraw at every tap on a settings row). It takes the place of the panel's own kept picture.
static uint32_t* gGlassPx = nullptr; static uint32_t gGlassKey = 0; static bool gGlassOk = false;
static bool glassWhole(const Canvas& c) {   // this canvas is the screen and the page is at rest on it: the kept picture fits
  if (c.w != PET_W || c.h != PET_H || c.keepAlpha || c.ox != PET_DX || c.oy != PET_DY) return false;
  if (!gGlassPx) gGlassPx = (uint32_t*)gfx_bigAlloc((size_t)PET_W * PET_H * 4);
  return gGlassPx != nullptr;
}
static void glassPanel(Canvas& c, const PetWorld& w, const Sky& sk) {
  if (!glassWhole(c)) { glassShape(c, sk); return; }   // sliding without page pictures, or no memory: onto the sky that is there
  const uint32_t key = fkey(0x61A5u, {(float)sk.c0, (float)sk.c1, sk.night, (float)(sk.stars | sk.discs << 1)});
  if (!gGlassOk || key != gGlassKey) { Canvas b; b.attach(gGlassPx, PET_W, PET_H); b.ox = c.ox; b.oy = c.oy; drawSky(b, w, sk); glassShape(b, sk); gGlassKey = key; gGlassOk = true; }
  memcpy(c.px, gGlassPx, (size_t)PET_W * PET_H * 4); c.markRows(0, PET_H);
}
static void glassShape(Canvas& c, const Sky& sk) {
#if PET_RECT
  const float hw = PET_W * 0.5f - 12, hh = PET_H * 0.5f - 12, rr = 44;
  c.roundBox(CX, CY, hw, hh, rr, mix(rgb(255, 255, 255), rgb(30, 36, 80), sk.night), 0.55f, 2);
  c.fill(Box{CX - hw - 2, CY - hh - 2, CX + hw + 2, CY + hh + 2}, [=](float x, float y) { return fabsf(sdRoundBox(x, y, CX, CY, hw, hh, rr)) - 0.8f; }, rgb(255, 255, 255), 0.5f);
  return;
#endif
  c.circle(CX, CY, 178, mix(rgb(255, 255, 255), rgb(30, 36, 80), sk.night), 0.55f, 2);
  c.fill(boxc(CX, CY, 180), [=](float x, float y) { return fabsf(sdCircle(x, y, CX, CY, 178)) - 0.8f; }, rgb(255, 255, 255), 0.5f);
}
static void pageDots(Canvas& c, const PetWorld& w, int kind, const Sky& sk) {
  const int n = pet_pageCount(w), page = posOf(w, kind);
  for (int i = 0; i < n; i++) c.circle(CX + (i - (n - 1) * 0.5f) * 18, DOTS_Y, i == page ? 4.6f : 3.4f, sk.ink, i == page ? 0.85f : 0.3f);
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
  glassPanel(c, w, sk);
  c.text(F44, CX, 176, pet_name(s), sk.ink, CENTER);
  const char* st = stageName(w); const PetFont& sf = PET_RECT ? F22 : F18; int tw = c.textWidth(sf, st);
  Col chip = s.stage == STAGE_GOLDEN ? rgb(240, 180, 40) : rgb(32, 178, 148);
  c.roundBox(CX, 202, tw * 0.5f + 14, 14, 14, chip, 0.95f);
  c.text(sf, CX, PET_RECT ? 210 : 208, st, rgb(255, 255, 255), CENTER);
  char v[32];
  const float L = PET_RECT ? 56 : 104, R = PET_RECT ? 356 : 308, STEP = PET_RECT ? 58 : 44, hw = (R - L) * 0.5f;
  float y = PET_RECT ? 256 : 246;
  auto row = [&](const char* label, const char* val) {
    c.text(F_LBL, L, y, label, sk.inkSoft, LEFT, 0.8f);
    c.text(PET_RECT ? fitFont(c, val, R - L - c.textWidth(F_LBL, label) - 16, {&F44, &F34, &F26}) : F_VAL, R, y + 3, val, sk.ink, RIGHT);
    c.fill(Box{L, y + 13, R, y + 15}, [=](float x, float yy) { return sdRoundBox(x, yy, CX, y + 14, hw, 0.5f, 0.5f); }, sk.ink, 0.08f);
    y += STEP; };
  uint32_t days = s.ageSec / 86400, hrs = (s.ageSec / 3600) % 24;
  if (s.stage == STAGE_EGG) snprintf(v, sizeof v, "0 d"); else if (days == 0) snprintf(v, sizeof v, "%u h", (unsigned)hrs); else snprintf(v, sizeof v, "%u d", (unsigned)days);
  row(PET_RECT ? tr(w, "Edad", "Age") : tr1(w, "Edad", "Age"), v);
  snprintf(v, sizeof v, "%d", pet_level(s)); row(PET_RECT ? tr(w, "Nivel", "Level") : tr1(w, "Nivel", "Level"), v);
  float pr = floorf(levelProgress(s) * 100) / 100;   // XP bar under the level (whole percents, as in the key)
  const float by = y - STEP + 18;
  c.roundBox(CX, by, hw, 3, 3, sk.ink, 0.10f);
  if (pr > 0.02f) c.draw(Box{L, by - 3, L + 2 * hw * pr, by + 3}, [=](float x, float yy) { return sdRoundBox(x, yy, L + hw * pr, by, hw * pr, 3, 3); }, Linear(L, 0, R, 0, grad2(rgb(70, 220, 186), rgb(84, 164, 255))));
  y += 6;
  fmtThousands(s.tapsHelped, v); row(PET_RECT ? tr(w, "Ayudas", "Helps") : tr1(w, "Ayudas", "Helps"), v);
  pageDots(c, w, PAGE_STATS, sk);
}
// ------------------------------------------------------------------ settings: the list and its sheets (drawing)
static Col rowCol(const Sky& sk) { return mix(rgb(255, 255, 255), rgb(60, 70, 130), sk.night); }
static Col onInk(const Sky& sk) { return cr(sk.ink) * 0.3f + cg(sk.ink) * 0.59f + cb(sk.ink) * 0.11f > 140 ? rgb(30, 40, 66) : rgb(255, 255, 255); }   // words on an ink-coloured button
static const Col SET_GREEN = rgb(34, 178, 124);
// a small arrow head: dir 0 points right, 1 down, 2 up
static void chevron(Canvas& c, float x, float y, float s, Col col, float op, int dir) {
  if (dir == 0) { c.seg(x - s * 0.5f, y - s, x + s * 0.5f, y, 1.6f, col, op); c.seg(x + s * 0.5f, y, x - s * 0.5f, y + s, 1.6f, col, op); }
  else { const float k = dir == 1 ? 1.0f : -1.0f; c.seg(x - s, y - s * 0.5f * k, x, y + s * 0.5f * k, 1.6f, col, op); c.seg(x, y + s * 0.5f * k, x + s, y - s * 0.5f * k, 1.6f, col, op); }
}
static void checkDot(Canvas& c, float x, float y, bool on, const Sky& sk) {   // the picked choice: a green dot with a tick; the others: a ring
  if (!on) { c.fill(boxc(x, y, 15), [=](float xx, float yy) { return fabsf(sdCircle(xx, yy, x, y, 12)) - 1.2f; }, sk.ink, 0.35f); return; }
  c.circle(x, y, 13, SET_GREEN); c.seg(x - 6, y, x - 2, y + 5, 1.8f, rgb(255, 255, 255)); c.seg(x - 2, y + 5, x + 6, y - 5, 1.8f, rgb(255, 255, 255));
}
// words that must fit in maxw: the biggest of the sizes that does; when none does the end is cut and "..." added
static void fitText(Canvas& c, float x, float y, const char* s, float maxw, std::initializer_list<const PetFont*> fs, Col col, Align al, float op = 1) {
  const PetFont& f = fitFont(c, s, maxw, fs);
  if (c.textWidth(f, s) <= maxw) { c.text(f, x, y, s, col, al, op); return; }
  char b[72]; snprintf(b, sizeof b, "%.64s", s); size_t n = strlen(b);
  while (n > 1) { n--; while (n > 0 && ((uint8_t)b[n] & 0xC0) == 0x80) n--;   // one whole letter less
    snprintf(b + n, sizeof b - n, "..."); if (c.textWidth(f, b) <= maxw) break; }
  c.text(f, x, y, b, col, al, op);
}
static float capY(const PetFont& f) { return f.size * 0.35f; }   // baseline below the middle of a row, so the words sit centred
static const char* const ROW_ES[SET_ROWS_N] = {"Fondo", "Reloj", "Idioma", "Brillo", "Sonido", "Mascota", "Nombre", "Wi-Fi", "Bluetooth", "Acerca de"};
static const char* const ROW_EN[SET_ROWS_N] = {"Background", "Clock", "Language", "Light", "Sound", "Pet", "Name", "Wi-Fi", "Bluetooth", "About"};
static const char* themeName(const PetWorld& w, int i) {
  static const char* const ES[THEME_N] = {"Cielo", "Negro", "Mar", "Atardecer", "Bosque", "Rosa"};
  static const char* const EN[THEME_N] = {"Sky", "Black", "Ocean", "Sunset", "Forest", "Rose"};
  return w.s.lang == LANG_EN ? EN[i] : ES[i];
}

static void drawSetRow(Canvas& c, const PetWorld& w, const Sky& sk, const Hit& r) {
  const PetSave& s = w.s; const float y = r.y, xl = CX - r.hw + 18, xc = CX + r.hw - 20, xr = xc - 18;
  const bool off = rowOff(w, r.id); const float op = off ? 0.35f : 1.0f;
  c.roundBox(CX, y, r.hw, r.hh, r.r, rowCol(sk), off ? 0.28f : 0.55f);
  // what it is set to, at the right; then its name in the room that is left
  float vw = 0; char v[24] = "";
  switch (r.id + 1) {
    case SHEET_BG: { const Sky t = skyTheme(w, w.theme); const float sx = xr - 15;
      c.draw(boxc(sx, y, 15), [=](float xx, float yy) { return sdCircle(xx, yy, sx, y, 15); }, Linear(sx, y - 15, sx, y + 15, grad2(t.c0, t.c1)));
      c.fill(boxc(sx, y, 19), [=](float xx, float yy) { return fabsf(sdCircle(xx, yy, sx, y, 15.5f)) - 1.1f; }, sk.ink, 0.5f); vw = 32; break; }
    case SHEET_CLOCK: snprintf(v, sizeof v, "%s", w.clock24 ? "24 h" : "12 h"); break;
    case SHEET_LANG: snprintf(v, sizeof v, "%s", s.lang == LANG_BOTH ? "" : s.lang == LANG_ES ? "ES" : "EN"); break;   // both: the row's own two words say it
    case SHEET_LIGHT: snprintf(v, sizeof v, "%d%%", s.brightness); break;
    case SHEET_SOUND: snprintf(v, sizeof v, "%s", s.sound ? tr1(w, "Sí", "On") : tr1(w, "No", "Off")); break;
    case SHEET_PET: snprintf(v, sizeof v, "%s", w.petOn ? tr1(w, "Sí", "On") : tr1(w, "No", "Off")); break;
    case SHEET_NAME: snprintf(v, sizeof v, "%s", pet_name(s)); break;
    case SHEET_WIFI: iconWifi(c, xr - 15, y + 7, w.wifiBars, sk.ink, 1.25f); vw = 32; break;
    case SHEET_BLE: { const float dx = xr - 10;
      if (w.bleState == 4) { c.circle(dx, y, 6, rgb(64, 214, 150)); c.circle(dx, y, 11, rgb(64, 214, 150), 0.25f, 6); }
      else c.fill(boxc(dx, y, 9), [=](float xx, float yy) { return fabsf(sdCircle(xx, yy, dx, y, 5.2f)) - 1.4f; }, sk.ink, 0.6f);
      vw = 22; break; }
    case SHEET_ABOUT: snprintf(v, sizeof v, "%s", PET_VERSION); break;
  }
  if (v[0]) { const float vmax = r.hw * 0.75f; const PetFont& vf = fitFont(c, v, vmax, {&F26, &F22});
    vw = mnf(vmax, (float)c.textWidth(vf, v)); fitText(c, xr, y + capY(vf), v, vmax, {&F26, &F22}, sk.ink, RIGHT, op); }
  const float room = xr - vw - 12 - xl;
  const PetFont& lf = s.lang == LANG_BOTH ? F22 : F26;   // one size for every row of the list: two languages need the smaller one
  const char* lb = tr(w, ROW_ES[r.id], ROW_EN[r.id]); if (c.textWidth(lf, lb) > room) lb = tr1(w, ROW_ES[r.id], ROW_EN[r.id]);
  c.text(lf, xl, y + capY(lf), lb, sk.ink, LEFT, op * 0.9f);
  chevron(c, xc, y, 6, sk.ink, 0.45f * op, 0);
}

static void drawSetList(Canvas& c, const PetWorld& w, const Sky& sk) {
  Hit h[HIT_MAX]; const int n = setHits(w, h);
  const char* title = tr(w, "Ajustes", "Settings");
#if PET_RECT
  { const float x = CX - LIST_HW + 6; c.text(fitFont(c, title, PAGER_X - PAGER_HW - 12 - x, {&F34, &F26, &F22}), x, LIST_TITLE_Y, title, sk.ink, LEFT); }
#else
  c.text(F26, CX, LIST_TITLE_Y, title, sk.ink, CENTER);
#endif
  for (int i = 0; i < n; i++) {
    const Hit& r = h[i];
    if (r.id != HIT_PAGER) { drawSetRow(c, w, sk, r); continue; }
    char b[8]; snprintf(b, sizeof b, "%d/%d", w.setScreen + 1, setScreens());   // which screen of rows, and the way to the next one
    c.roundBox(r.x, r.y, r.hw, r.hh, r.r, sk.ink, 0.13f);
    c.text(F22, r.x - 9, r.y + capY(F22), b, sk.ink, CENTER);
    chevron(c, r.x + r.hw - 17, r.y + 1, 5, sk.ink, 0.8f, w.setScreen + 1 < setScreens() ? 1 : 2);
  }
  pageDots(c, w, PAGE_SET, sk);
}

// the three sheets that are only read: pairs of a soft label and a value, stacked in the middle
struct InfoLine { char label[64]; char val[40]; char val2[24]; };
static void drawInfo(Canvas& c, const Sky& sk, const InfoLine* L, int n) {
  const float bh = PET_RECT ? 60 : 54, gap = PET_RECT ? 16 : 6, v2 = PET_RECT ? 30 : 28;   // a pair's height, the space between pairs, a second value line
  float total = (n - 1) * gap; for (int i = 0; i < n; i++) total += bh + (L[i].val2[0] ? v2 : 0);
  float y = (SH_TOP + SH_BOT) * 0.5f - total * 0.5f + (PET_RECT ? 0 : 6);
  for (int i = 0; i < n; i++) {
    fitText(c, CX, y + 20, L[i].label, 2 * SH_HW - 8, {&F22, &F18}, sk.inkSoft, CENTER, 0.75f);
    fitText(c, CX, y + bh - 8, L[i].val, 2 * SH_HW - 8, {&F26, &F22}, sk.ink, CENTER);
    if (L[i].val2[0]) { fitText(c, CX, y + bh - 8 + v2, L[i].val2, 2 * SH_HW - 8, {&F26, &F22}, sk.ink, CENTER); y += v2; }
    y += bh + gap;
  }
}

static void drawPilotLines(Canvas& c, const PetWorld& w, const Sky& sk);
static void drawSetSheet(Canvas& c, const PetWorld& w, const Sky& sk) {
  const PetSave& s = w.s; Hit h[HIT_MAX]; const int n = setHits(w, h); const int row = w.sheet - 1;
  const char* title = w.sheet == SHEET_PILOT ? tr(w, "Toque", "Tap") : w.sheet == SHEET_NAME && s.customName[0] ? s.customName : tr(w, ROW_ES[row], ROW_EN[row]);
  fitText(c, CX, SH_TITLE_Y, title, 2 * SH_HW - 16, {&F34, &F26, &F22}, sk.ink, CENTER);
  for (int i = 0; i < n; i++) {
    const Hit& r = h[i]; const int o = r.id - HIT_OPT; const float x = r.x, y = r.y;
    if (r.id == HIT_DONE) { const char* d = tr(w, "Listo", "Done"); const PetFont& f = fitFont(c, d, 2 * r.hw - 24, {&F26, &F22});
      c.roundBox(x, y, r.hw, r.hh, r.r, sk.ink, 0.92f); c.text(f, x, y + capY(f), d, onInk(sk), CENTER); continue; }
    switch (w.sheet) {
      case SHEET_BG: { const Sky t = skyTheme(w, (uint8_t)o); const bool on = w.theme == o; const float R = r.hw, rr = r.r, g = on ? 5.0f : 0.0f;
        c.draw(Box{x - R, y - R, x + R, y + R}, [=](float xx, float yy) { return sdRoundBox(xx, yy, x, y, R, R, rr); }, Linear(x, y - R, x, y + R, grad2(t.c0, t.c1)));
        if (o == THEME_SKY) c.circle(x + R * 0.36f, y - R * 0.34f, R * 0.2f, rgb(255, 255, 255), 0.9f);   // the sky follows the day: a sun
        c.fill(Box{x - R - 8, y - R - 8, x + R + 8, y + R + 8}, [=](float xx, float yy) { return fabsf(sdRoundBox(xx, yy, x, y, R + g, R + g, rr + g)) - (on ? 1.7f : 0.7f); }, on ? SET_GREEN : sk.ink, on ? 1.0f : 0.4f);
        if (on) checkDot(c, x + R - 16, y + R - 16, true, sk);
        const char* nm = themeName(w, o); const PetFont& f = fitFont(c, nm, BG_DX + 4, {&F22, &F18});
        c.text(f, x, y + R + 27, nm, sk.ink, CENTER, on ? 1.0f : 0.8f); break; }
      case SHEET_LIGHT: { const bool can = o ? s.brightness < 100 : s.brightness > 10; const float op = can ? 1.0f : 0.3f;
        c.circle(x, y, r.hw - 2, rowCol(sk), 0.6f * op); c.seg(x - 11, y, x + 11, y, 2.6f, sk.ink, op); if (o) c.seg(x, y - 11, x, y + 11, 2.6f, sk.ink, op);
        if (o == 0) { char b[8]; snprintf(b, sizeof b, "%d%%", s.brightness);   // between the two buttons: the number, and a bar under all three
          const PetFont& f = fitFont(c, b, 2 * LIGHT_DX - 2 * r.hw - 12, {&F60, &F44, &F34}); c.text(f, CX, y + capY(f), b, sk.ink, CENTER);
          const float by = y + 74, hw = LIGHT_DX + r.hw - 6, p = s.brightness / 100.0f;
          c.roundBox(CX, by, hw, 6, 6, sk.ink, 0.14f); c.roundBox(CX - hw + hw * p, by, hw * p, 6, 6, SET_GREEN); }
        break; }
      case SHEET_NAME: { const bool on = !s.customName[0] && s.nameIdx % NNAMES == o;
        c.roundBox(x, y, r.hw, r.hh, r.r, on ? sk.ink : rowCol(sk), on ? 0.92f : 0.55f);
        const PetFont* f = &F26; for (const char* nm : NAMES) { const PetFont& g = fitFont(c, nm, 2 * r.hw - 12, {&F26, &F22, &F18}); if (g.size < f->size) f = &g; }   // one size for every name
        c.text(*f, x, y + capY(*f), NAMES[o], on ? onInk(sk) : sk.ink, CENTER); break; }
      default: { bool on = false; const char* lb = "";
        if (w.sheet == SHEET_CLOCK) { on = w.clock24 == (o == 1); lb = o ? "24 h  ·  15:05" : "12 h  ·  3:05 PM"; }
        else if (w.sheet == SHEET_LANG) { on = s.lang == o; lb = o == 0 ? "Español · English" : o == 1 ? "Español" : "English"; }
        else if (w.sheet == SHEET_SOUND) { on = (s.sound != 0) == (o == 0); lb = o ? tr(w, "Silencio", "Silent") : tr(w, "Con sonido", "Sound on"); }
        else { on = w.petOn == (o == 0); lb = o ? tr(w, "Ocultar", "Hide") : tr(w, "Mostrar", "Show"); }
        const float hw = r.hw, hh = r.hh, rr = r.r;
        c.roundBox(x, y, hw, hh, rr, rowCol(sk), 0.55f);
        if (on) c.fill(Box{x - hw - 3, y - hh - 3, x + hw + 3, y + hh + 3}, [=](float xx, float yy) { return fabsf(sdRoundBox(xx, yy, x, y, hw, hh, rr)) - 1.4f; }, SET_GREEN);
        fitText(c, x - hw + 20, y + capY(F26), lb, 2 * hw - 74, {&F26, &F22}, sk.ink, LEFT);
        checkDot(c, x + hw - 28, y, on, sk); break; }
    }
  }
  const float mid = (SH_TOP + SH_BOT) * 0.5f;
  if (w.sheet == SHEET_PET) {   // hiding is not deleting: say so
    const float y = mid - 22 + SH_ROW_STEP * 0.5f + SH_ROW_HH + (PET_RECT ? 40 : 30);
    if (w.s.lang == LANG_BOTH) { c.text(F22, CX, y, "No se borra nada", sk.inkSoft, CENTER, 0.85f); c.text(F22, CX, y + 28, "Nothing is erased", sk.inkSoft, CENTER, 0.7f); }
    else c.text(F22, CX, y + 10, tr1(w, "No se borra nada", "Nothing is erased"), sk.inkSoft, CENTER, 0.85f);
  }
  InfoLine L[3]; int k = 0;
  auto add = [&](const char* lb, const char* v, const char* v2 = "") { if (k >= 3) return;
    snprintf(L[k].label, sizeof L[k].label, "%s", lb); snprintf(L[k].val, sizeof L[k].val, "%s", v); snprintf(L[k].val2, sizeof L[k].val2, "%s", v2); k++; };
  const char* board = w.hostName[0] ? w.hostName : "iosayudante";
  if (w.sheet == SHEET_WIFI) {
    if (w.wifiBars < 0) add(tr(w, "Red", "Network"), tr(w, "Sin conexión", "Not connected"));
    else { add(tr(w, "Red", "Network"), w.netName[0] ? w.netName : "Wi-Fi");
      add(tr(w, "Señal", "Signal"), w.wifiBars >= 4 ? tr(w, "Excelente", "Excellent") : w.wifiBars == 3 ? tr(w, "Buena", "Good") : w.wifiBars == 2 ? tr(w, "Regular", "Fair") : tr(w, "Débil", "Weak"));
      add(tr(w, "Dirección", "Address"), w.netIp[0] ? w.netIp : "-"); }
  } else if (w.sheet == SHEET_BLE) {
    add(tr(w, "Estado", "State"), w.bleState == 4 ? tr(w, "Conectado", "Connected") : w.bleState == 3 ? tr(w, "Conectando", "Connecting") : w.bleState == 2 ? tr(w, "Emparejando", "Pairing")
                                  : w.bleState == 1 ? tr(w, "Esperando", "Waiting") : tr(w, "Apagado", "Off"));
    add(tr(w, "Nombre", "Name"), board);
    char num[8]; snprintf(num, sizeof num, "%d", w.blePhones); add(tr(w, "Teléfonos", "Phones"), num);
  } else if (w.sheet == SHEET_ABOUT) {
    char ver[32]; snprintf(ver, sizeof ver, OS_NAME " %s", PET_VERSION); add(tr(w, "Versión", "Version"), ver);
    add(tr(w, "Placa", "Board"), board);
    char host[32]; snprintf(host, sizeof host, "%.22s.local", board); for (char* q = host; *q; q++) if (*q >= 'A' && *q <= 'Z') *q += 32;
    add(tr(w, "Para actualizar", "To update"), host, "/update");   // the update page, on the home Wi-Fi
  }
  if (k) drawInfo(c, sk, L, k);
  if (w.sheet == SHEET_PILOT) drawPilotLines(c, w, sk);
}

static void drawSettingsCard(Canvas& c, const PetWorld& w, const Sky& sk) {
  glassPanel(c, w, sk);
  if (w.sheet) drawSetSheet(c, w, sk); else drawSetList(c, w, sk);
}

// ------------------------------------------------------------------ Clash Pilot: the page (drawing)
static bool pilotAppLive(const PetWorld& w) { return w.pilotApp[0] && w.t - w.pilotAppAt < 90; }   // the app said what it is doing, and not long ago
// words broken into lines no wider than maxw (each line at most 47 bytes); returns how many lines
static int wrapLines(Canvas& c, const PetFont& f, const char* s, float maxw, char out[][48], int maxLines) {
  int n = 0; char cur[48] = "";
  while (*s && n < maxLines) {
    while (*s == ' ') s++;
    const char* e = s; while (*e && *e != ' ') e++;
    if (e == s) break;
    char t[48]; snprintf(t, sizeof t, "%s%s%.*s", cur, cur[0] ? " " : "", (int)(e - s), s);
    if (cur[0] && c.textWidth(f, t) > maxw) { snprintf(out[n++], 48, "%s", cur); snprintf(cur, sizeof cur, "%.*s", (int)(e - s), s); }
    else snprintf(cur, sizeof cur, "%s", t);
    s = e;
  }
  if (cur[0] && n < maxLines) snprintf(out[n++], 48, "%s", cur);
  return n;
}
static void linkDot(Canvas& c, float x, float y, bool on, const Sky& sk) {   // a link that is up: a green dot; one that is not: a ring
  if (on) { c.circle(x, y, 6, rgb(64, 214, 150)); c.circle(x, y, 11, rgb(64, 214, 150), 0.25f, 6); }
  else c.fill(boxc(x, y, 9), [=](float xx, float yy) { return fabsf(sdCircle(xx, yy, x, y, 5.2f)) - 1.4f; }, sk.ink, 0.6f);
}
static const Col PI_RED = rgb(222, 78, 78), PI_AMBER = rgb(240, 168, 36);

// The warning (Spanish and English, in plain words). Only a finger on this button accepts it: PETTAP is taken from the
// cable alone, and no command accepts it.
static void drawPilotWarn(Canvas& c, const PetWorld& w, const Sky& sk, const Hit& b) {
#if PET_RECT
  static const char ES[] = "Algunos juegos prohíben el juego automático. Podrías perder tu cuenta para siempre.";
  static const char EN[] = "Some games ban automated play. You could lose your account for good.";
  const float ty = PI_TITLE_Y;
#else   // the round screen has room for fewer words: the same two things, said shorter
  static const char ES[] = "Algunos juegos prohíben el juego automático. Podrías perder tu cuenta.";
  static const char EN[] = "Some games ban automated play. You could lose your account.";
  const float ty = PI_TITLE_Y - 6;
#endif
  const char* title = tr(w, "Aviso", "Warning"); const PetFont& tf = fitFont(c, title, 2 * PI_WARN_HW - 70, {&F34, &F26, &F22});
  const float tw = c.textWidth(tf, title), ix = CX - tw * 0.5f - 6, iy = ty - tf.size * 0.34f;
  c.seg(ix, iy - 14, ix - 15, iy + 11, 2.4f, PI_AMBER); c.seg(ix - 15, iy + 11, ix + 15, iy + 11, 2.4f, PI_AMBER); c.seg(ix + 15, iy + 11, ix, iy - 14, 2.4f, PI_AMBER);
  c.seg(ix, iy - 4, ix, iy + 3, 2.2f, PI_AMBER); c.circle(ix, iy + 7.5f, 1.7f, PI_AMBER);
  c.text(tf, CX + 20, ty, title, sk.ink, CENTER);
  const bool both = w.s.lang == LANG_BOTH; const float top = ty + 14, bot = b.y - b.hh - 10, gap = both ? 10 : 0;
  static char L[2][6][48]; int n[2] = {0, 0}; const PetFont* f = &F22; float lh = 28;
  struct { const PetFont* f; float lh; } tries[3] = {{&F26, 32}, {&F22, 28}, {&F22, 25}};
  for (auto& tr3 : tries) { const PetFont* t = tr3.f; f = t; lh = tr3.lh;   // the biggest size (then the loosest lines) that fits the room
    n[0] = both || w.s.lang == LANG_ES ? wrapLines(c, *t, ES, 2 * PI_WARN_HW, L[0], 6) : 0;
    n[1] = both || w.s.lang == LANG_EN ? wrapLines(c, *t, EN, 2 * PI_WARN_HW, L[1], 6) : 0;
    if ((n[0] + n[1]) * lh + gap <= bot - top) break; }
  float y = (top + bot) * 0.5f - ((n[0] + n[1]) * lh + gap) * 0.5f + f->size * 0.82f;
  for (int k = 0; k < 2; k++) { const bool soft = both && k == 1;
    for (int i = 0; i < n[k]; i++) { c.text(*f, CX, y, L[k][i], soft ? sk.inkSoft : sk.ink, CENTER, soft ? 0.85f : 1.0f); y += lh; }
    if (n[k]) y += gap; }
  const char* ok = tr(w, "Acepto", "I accept"); const PetFont& bf = fitFont(c, ok, 2 * b.hw - 24, {&F26, &F22});
  c.roundBox(b.x, b.y, b.hw, b.hh, b.r, sk.ink, 0.92f); c.text(bf, b.x, b.y + capY(bf), ok, onInk(sk), CENTER);
}

static const char* pilotAppWord(const PetWorld& w) {
  if (!pilotAppLive(w)) return tr1(w, "Sin app", "No app");
  const char* a = w.pilotApp;
  return !strcmp(a, "battle") ? tr1(w, "Batalla", "Battle") : !strcmp(a, "menu") ? tr1(w, "Menú", "Menu") : !strcmp(a, "idle") ? tr1(w, "En espera", "Idle")
       : !strcmp(a, "paused") ? tr1(w, "Pausa", "Paused") : !strcmp(a, "off") ? tr1(w, "Apagada", "Off") : a;
}
static void drawPilotMain(Canvas& c, const PetWorld& w, const Sky& sk, const Hit* h, int n) {
#if PET_RECT
  { c.text(F34, CX - PI_HW + 6, PI_TITLE_Y, "Clash Pilot", sk.ink, LEFT);   // and at its right: is the board allowed to tap
    const char* st = w.pilotStop ? tr1(w, "Parado", "Stopped") : tr1(w, "Activo", "Ready"); const float sw = c.textWidth(F22, st), x = CX + PI_HW - sw * 0.5f - 16, y = PI_TITLE_Y - 11;
    c.roundBox(x, y, sw * 0.5f + 14, 16, 16, w.pilotStop ? PI_RED : SET_GREEN, 0.95f); c.text(F22, x, y + capY(F22), st, rgb(255, 255, 255), CENTER); }
#else
  c.text(F26, CX, PI_TITLE_Y, "Clash Pilot", sk.ink, CENTER);
#endif
  { const char* nm[3] = {"Cable", "Wi-Fi", PET_RECT ? "Bluetooth" : "BT"}; const bool on[3] = {w.usbHost, w.wifiBars >= 0, w.bleState == 4};   // the ways to the phone
    c.roundBox(CX, PI_LINK_Y, PI_HW, PI_ROW_HH, 20, rowCol(sk), 0.55f);
    float tot = 0; for (int i = 0; i < 3; i++) tot += 16 + c.textWidth(F22, nm[i]);
    const float pad = PET_RECT ? 12 : 16, gapx = (2 * PI_HW - 2 * pad - tot) * 0.5f; float x = CX - PI_HW + pad;
    for (int i = 0; i < 3; i++) { linkDot(c, x + 6, PI_LINK_Y, on[i], sk); c.text(F22, x + 16, PI_LINK_Y + capY(F22), nm[i], sk.ink, LEFT, on[i] ? 1.0f : 0.6f); x += 16 + c.textWidth(F22, nm[i]) + gapx; } }
  c.text(F22, CX, PI_LBL_Y, tr(w, "Toques", "Taps"), sk.inkSoft, CENTER, 0.8f);   // the number itself is in the live layer: it counts as the board taps
  auto row = [&](float y, const char* es, const char* en, const char* v, bool chev) {
    c.roundBox(CX, y, PI_HW, PI_ROW_HH, 20, rowCol(sk), 0.55f);
    const float xl = CX - PI_HW + 18, xr = CX + PI_HW - (chev ? 40 : 18);
    const PetFont& vf = fitFont(c, v, PI_HW * 1.1f, {&F26, &F22}); fitText(c, xr, y + capY(vf), v, PI_HW * 1.1f, {&F26, &F22}, sk.ink, RIGHT);
    const float room = xr - mnf(PI_HW * 1.1f, (float)c.textWidth(vf, v)) - (PET_RECT ? 12 : 24) - xl;
    const char* lb = tr(w, es, en); if (c.textWidth(F22, lb) > room) lb = tr1(w, es, en);
    c.text(F22, xl, y + capY(F22), lb, sk.ink, LEFT, 0.9f);
    if (chev) chevron(c, CX + PI_HW - 20, y, 6, sk.ink, 0.45f, 0); };
  row(PI_GAME_Y, "Juego", "Game", pilotAppWord(w), false);
  char v[24]; snprintf(v, sizeof v, "%d + %d ms", w.tapSettle, w.tapHold); row(PI_TAP_Y, "Toque", "Tap", v, true);
  for (int i = 0; i < n; i++) if (h[i].id == HIT_RUN) { const Hit& b = h[i];   // the big button: Stop while it may tap, Start while it is stopped
    const char* s = w.pilotStop ? tr(w, "Iniciar", "Start") : tr(w, "Parar", "Stop"); const PetFont& f = fitFont(c, s, 2 * b.hw - 56, {&F26, &F22});
    const float tw = c.textWidth(f, s), ix = b.x - tw * 0.5f - 8, tx = ix + 20; const Col wh = rgb(255, 255, 255);
    c.roundBox(b.x, b.y, b.hw, b.hh, b.r, w.pilotStop ? SET_GREEN : PI_RED, 0.96f);
    if (w.pilotStop) { c.seg(ix - 5, b.y - 7, ix - 5, b.y + 7, 2.0f, wh); c.seg(ix - 5, b.y - 7, ix + 7, b.y, 2.0f, wh); c.seg(ix - 5, b.y + 7, ix + 7, b.y, 2.0f, wh); }
    else c.roundBox(ix, b.y, 7, 7, 2, wh);
    c.text(f, tx, b.y + capY(f), s, wh, LEFT); }
  pageDots(c, w, PAGE_PILOT, sk);
}
// its sheet: the tap timing the app has set, only to read (the app sets it at the start of a run with TP)
static void drawPilotLines(Canvas& c, const PetWorld& w, const Sky& sk) {
  struct { const char* es; const char* en; char v[24]; } L[4] = {{"Pulso", "Hold", ""}, {"Espera", "Settle", ""}, {"Paso", "Step", ""}, {"Modo", "Mode", ""}};
  snprintf(L[0].v, 24, "%d ms", w.tapHold); snprintf(L[1].v, 24, "%d ms", w.tapSettle); snprintf(L[2].v, 24, "%d ms", w.tapStep);
  snprintf(L[3].v, 24, "%s", w.tapAbs ? tr1(w, "Directo", "Direct") : tr1(w, "Relativo", "Relative"));
  const float step = PET_RECT ? 54 : 42, x0 = CX - SH_HW + 10, x1 = CX + SH_HW - 10; float y = SH_TOP + (PET_RECT ? 44 : 34);
  for (int i = 0; i < 4; i++, y += step) {
    c.text(F22, x0, y, tr(w, L[i].es, L[i].en), sk.inkSoft, LEFT, 0.85f); c.text(F26, x1, y, L[i].v, sk.ink, RIGHT);
    c.fill(Box{x0, y + 13, x1, y + 15}, [=](float xx, float yy) { return sdRoundBox(xx, yy, CX, y + 14, (x1 - x0) * 0.5f, 0.5f, 0.5f); }, sk.ink, 0.08f); }
  y += PET_RECT ? -6 : -2;
  if (w.s.lang == LANG_BOTH && PET_RECT) { c.text(F22, CX, y, "La app los ajusta", sk.inkSoft, CENTER, 0.85f); c.text(F22, CX, y + 28, "Set by the app", sk.inkSoft, CENTER, 0.7f); }
  else c.text(F22, CX, y + (PET_RECT ? 12 : 0), tr1(w, "La app los ajusta", "Set by the app"), sk.inkSoft, CENTER, 0.85f);
}
static void drawPilotCard(Canvas& c, const PetWorld& w, const Sky& sk) {
  glassPanel(c, w, sk);
  if (w.sheet) { drawSetSheet(c, w, sk); return; }
  Hit h[HIT_MAX]; const int n = pilotHits(w, h);
  if (!w.pilotAccept) { drawPilotWarn(c, w, sk, h[0]); pageDots(c, w, PAGE_PILOT, sk); }
  else drawPilotMain(c, w, sk, h, n);
}

// Home, the part that rests: the status row, the time, the date, the line about the phone.
static const char* const DAY_ES[7] = {"Domingo", "Lunes", "Martes", "Miércoles", "Jueves", "Viernes", "Sábado"};
static const char* const DAY_EN[7] = {"Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"};
static const char* const MON_ES[12] = {"ene", "feb", "mar", "abr", "may", "jun", "jul", "ago", "sep", "oct", "nov", "dic"};
static const char* const MON_EN[12] = {"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"};
static void drawHomeCard(Canvas& c, const PetWorld& w, const Sky& sk) {
  const float ty = HOME_TOP_Y, is = HOME_ICON, lx = CX + HOME_ICON_DX - 40 * is;
  const float nd = petShown(w) ? 0 : HOME_NOPET_DY;   // without Zumbi the time and the date sit lower, in the middle
  iconWifi(c, CX - HOME_ICON_DX, ty + 7 * is, w.portal ? 0 : w.wifiBars, sk.ink, is);
  if (w.linked) { c.circle(lx, ty, 5 * is, rgb(64, 214, 150)); c.circle(lx, ty, 9 * is, rgb(64, 214, 150), 0.25f, 5 * is); }
  else c.fill(boxc(lx, ty, 7 * is), [=](float x, float y) { return fabsf(sdCircle(x, y, lx, ty, 4.2f * is)) - 1.2f * is; }, sk.ink, 0.6f);
  iconBattery(c, CX + HOME_ICON_DX, ty, w.battery < 0 ? -1.0f : floorf(w.battery * 20) / 20, w.charging, sk.ink, is);
  char tbuf[8];
  if (!w.timeValid) snprintf(tbuf, sizeof tbuf, "--:--");
  else if (w.clock24) snprintf(tbuf, sizeof tbuf, "%d:%02d", w.hour, w.minute);
  else { snprintf(tbuf, sizeof tbuf, "%d:%02d", w.hour % 12 ? w.hour % 12 : 12, w.minute);
         c.text(F_AMPM, CX, ty + F_AMPM.size * 0.36f, w.hour < 12 ? "AM" : "PM", sk.ink, CENTER, 0.8f); }
  c.text(F_TIME, CX, HOME_TIME_Y + nd, tbuf, sk.ink, CENTER);
  char es[40], en[40]; const int wd = ((w.wday % 7) + 7) % 7, mo = ((w.month % 12) + 12) % 12;
  if (w.timeValid) { snprintf(es, sizeof es, "%s %d %s", DAY_ES[wd], w.mday, MON_ES[mo]); snprintf(en, sizeof en, "%s, %s %d", DAY_EN[wd], MON_EN[mo], w.mday); }
  else { snprintf(es, sizeof es, "La hora llega por Wi-Fi"); snprintf(en, sizeof en, "Wi-Fi sets the time"); }
  if (w.s.lang == LANG_BOTH) {
    c.text(fitFont(c, es, HOME_W, {&F_DATE, &F_DATE2, &F22}), CX, HOME_DATE_Y + nd, es, sk.ink, CENTER, 0.92f);
    c.text(fitFont(c, en, HOME_W, {&F_DATE2, &F22}), CX, HOME_DATE_Y + nd + HOME_DATE2_DY, en, sk.inkSoft, CENTER, 0.75f);
  } else { const char* d = w.s.lang == LANG_EN ? en : es;
    c.text(fitFont(c, d, HOME_W, {&F_DATE, &F_DATE2, &F22}), CX, HOME_DATE_Y + nd + HOME_DATE2_DY * 0.3f, d, sk.ink, CENTER, 0.92f); }
  // the phone: a green dot and "Connected", or a hollow dot and "No phone"
  const char* ls = w.linked ? tr(w, "Conectado", "Connected") : tr(w, "Sin teléfono", "No phone");
  const PetFont& lf = fitFont(c, ls, HOME_W - 26, {&F26, &F22});
  const float tw = c.textWidth(lf, ls), x0 = CX - (tw + 22) * 0.5f, dy = HOME_LINK_Y - lf.size * 0.30f;
  if (w.linked) { c.circle(x0 + 6, dy, 6, rgb(64, 214, 150)); c.circle(x0 + 6, dy, 11, rgb(64, 214, 150), 0.25f, 6); }
  else c.fill(boxc(x0 + 6, dy, 9), [=](float x, float y) { return fabsf(sdCircle(x, y, x0 + 6, dy, 5.2f)) - 1.4f; }, sk.ink, 0.6f);
  c.text(lf, x0 + 22, HOME_LINK_Y, ls, sk.ink, LEFT, 0.85f);
  pageDots(c, w, PAGE_HOME, sk);
}

void pet_drawStatic(Canvas& c, const PetWorld& w) {
  Sky sk = skyFor(w);
  c.noClip(); float saveOx = c.ox, saveOy = c.oy; c.ox = PET_DX; c.oy = PET_DY;
  { bool glassRest = false;   // a page with the frosted panel, at rest: its kept picture already holds the sky
    for (int pos = 0; pos < pet_pageCount(w); pos++) { const int k = kindAt(w, pos); float off; if ((k == PAGE_STATS || k == PAGE_SET || k == PAGE_PILOT) && pageOn(w, k, &off) && off == 0) glassRest = true; }
    if (!(glassRest && glassWhole(c))) drawSky(c, w, sk); }
  bool play = w.mode == MODE_PLAY || w.mode == MODE_PLAY_END || w.mode == MODE_SPLASH;
  for (int pos = 0; pos < pet_pageCount(w); pos++) {
    const int page = kindAt(w, pos); float off; if (!pageOn(w, page, &off)) continue;
    c.ox = off + PET_DX;
    if (page == PAGE_HOME) { if (!play) drawHomeCard(c, w, sk); }
    else if (page == PAGE_PET) { if (!play) { drawRing(c, w, sk); drawTopRow(c, w, sk); if (buttonsShown(w)) drawButtons(c, w, sk); } }
    else if (page == PAGE_STATS) drawStatsCard(c, w, sk);
    else if (page == PAGE_PILOT) drawPilotCard(c, w, sk);
    else drawSettingsCard(c, w, sk);
  }
  c.ox = saveOx; c.oy = saveOy;
}

bool pet_fullFrame(const PetWorld& w) {
  return w.mode == MODE_SPLASH || w.mode == MODE_PLAY || w.mode == MODE_PLAY_END || w.dragging || fabsf(w.cardPos - w.card) > 0.001f;
}

// ------------------------------------------------------------------ live layer
static void drawParticles(Canvas& c, PetWorld& w, const Sky& sk, bool pages = true) {
  for (int i = 0; i < w.np; i++) {
    Particle& p = w.p[i]; float u = p.life / p.max, op = mnf(1, u * 2.2f);
    if (pages) { float off; if (!pageOn(w, p.page, &off)) continue; c.ox = off + PET_DX; }
    switch (p.kind) {
      case 0: c.heart(p.x, p.y, p.size * (0.8f + 0.2f * (1 - u)), p.c, op); break;
      case 1: c.sparkle(p.x, p.y, p.size * (0.4f + 0.6f * u), p.c, op, u * 2); break;
      case 2: c.circle(p.x, p.y, p.size, p.c, op); break;
      case 3: c.ellipse(p.x, p.y, p.size * 1.4f, p.size * 0.7f, p.life * 8, p.c, op); break;
      case 4: c.text(F26, p.x, p.y, "+1", mix(sk.ink, rgb(255, 255, 255), 0.5f), CENTER, op); break;
      case 5: c.text(p.size > 1.5f ? F34 : F26, p.x, p.y, "z", sk.ink, CENTER, op * 0.8f); break;
    }
  }
}

static void drawShadow(Canvas& c, float x, float y, float rx, float op) {   // one soft picture, stretched to size
  if (rx < 1) return;
  c.blit(sprite(0x5AD0u, -66, -24, 66, 24, 1, [](Canvas& sc_) { sc_.ellipse(0, 0, 52, 52 * 0.17f, 0, rgb(20, 24, 60), 1, 9); }), Aff::trs(x, y, 0, rx / 52), op);
}

// The white sign Zumbi holds (Wi-Fi setup, update, Bluetooth code): one card, big words.
// The card and its words are one picture; only the two strings from the bird move.
static void signStrings(Canvas& c, const Sky& sk, float bx, float by, float hh) {
  const float y = SIGN_Y, hw = SIGN_HW;
  c.seg(bx - 6, by + 56, CX - hw + 36, y - hh + 4, 1.4f, sk.ink, 0.5f); c.seg(bx + 8, by + 56, CX + hw - 36, y - hh + 4, 1.4f, sk.ink, 0.5f);
}
static void signCard(Canvas& c, float hh) {
  const float y = SIGN_Y, hw = SIGN_HW;
  c.roundBox(CX, y + 5, hw, hh, 24, rgb(20, 24, 60), 0.18f, 10);
  c.roundBox(CX, y, hw, hh, 24, rgb(255, 255, 255), 0.96f);
}
static const Col SIGN_SOFT = rgb(90, 98, 120), SIGN_INK = rgb(30, 40, 66), SIGN_GREEN = rgb(24, 150, 124), SIGN_RED = rgb(214, 70, 70);
static void signLabel(Canvas& c, float y, const char* s, Col col) { c.text(fitFont(c, s, 2 * SIGN_HW - 30, {&F26, &F22, &F18}), CX, y, s, col, CENTER); }
static void signValue(Canvas& c, float y, const char* s, Col col, float maxw = 2 * SIGN_HW - 30) {
  c.text(fitFont(c, s, maxw, {&F60, &F44, &F34, &F26, &F22, &F18}), CX, y, s, col, CENTER); }

static void drawSign(Canvas& c, const PetWorld& w) {   // the setup sign the bird carries
  const float y = SIGN_Y;
  signCard(c, 60 * SIGN_K);
  signLabel(c, y - 28 * SIGN_K, tr1(w, "Wi-Fi: únete a", "Wi-Fi: join"), SIGN_SOFT);
  const char* name = w.portalSsid[0] ? w.portalSsid : "iosayudante";
  c.text(fitFont(c, name, 2 * SIGN_HW - 24, {&F34, &F26, &F22, &F18}), CX, y + 9, name, SIGN_INK, CENTER);
  signLabel(c, y + 40 * SIGN_K, "192.168.4.1", SIGN_GREEN);
}

static void drawUpdateSign(Canvas& c, const PetWorld& w) {   // Wi-Fi update: the code to type
  const float y = SIGN_Y;
  signCard(c, 58 * SIGN_K);
  char line[24];
  if (w.updPct == -2) {
    signLabel(c, y - 24 * SIGN_K, tr1(w, "Actualización", "Update"), SIGN_SOFT);
    signValue(c, y + 30 * SIGN_K, tr1(w, "no funcionó", "didn't work"), SIGN_RED);
  } else if (w.updPct >= 0) {
    signLabel(c, y - 24 * SIGN_K, tr1(w, w.updPct > 100 ? "Listo, reiniciando" : "Actualizando...", w.updPct > 100 ? "Done, restarting" : "Updating..."), SIGN_SOFT);
    float bw = 2 * SIGN_HW - 60, p = mnf(100, (float)w.updPct) / 100.0f;
    c.roundBox(CX, y + 4, bw / 2, 8, 8, rgb(220, 226, 236), 1.0f);
    if (p > 0.02f) c.roundBox(CX - bw / 2 + bw * p / 2, y + 4, bw * p / 2, 8, 8, rgb(32, 178, 148), 1.0f);
    snprintf(line, sizeof line, "%d%%", w.updPct > 100 ? 100 : w.updPct);
    signLabel(c, y + 44 * SIGN_K, line, SIGN_GREEN);
  } else if (w.updPct == -3 || w.updPct == -4) {   // the update page is open: the code comes only after a PWR press
    bool locked = w.updPct == -4;
    signLabel(c, y - 22 * SIGN_K, locked ? tr1(w, "Demasiados errores", "Too many tries") : tr1(w, "Para actualizar", "To update"), locked ? SIGN_RED : SIGN_SOFT);
    signValue(c, y + 26 * SIGN_K, tr1(w, "pulsa el botón PWR", "press the PWR button"), SIGN_INK);
  } else {
    signLabel(c, y - 26 * SIGN_K, tr1(w, "Código de actualización", "Update code"), SIGN_SOFT);
    signValue(c, y + 38 * SIGN_K, w.updCode, SIGN_INK);
  }
}

static void drawPairSign(Canvas& c, const PetWorld& w) {   // Bluetooth pairing: the code the phone asks for
  const float y = SIGN_Y;
  signCard(c, 58 * SIGN_K);
  char s[12]; snprintf(s, sizeof s, "%.3s %.3s", w.bleCode, w.bleCode[0] && w.bleCode[1] && w.bleCode[2] ? w.bleCode + 3 : "");
  signLabel(c, y - 26 * SIGN_K, tr1(w, "Código Bluetooth", "Bluetooth code"), SIGN_SOFT);
  signValue(c, y + 38 * SIGN_K, s, SIGN_INK);
}

static bool signUp(const PetWorld& w) { return w.updCode[0] || w.bleCode[0] || w.portal; }
static float signHalf(const PetWorld& w) { return (w.updCode[0] || w.bleCode[0] ? 58 : 60) * SIGN_K; }
static void blitSign(Canvas& c, const PetWorld& w) {   // the card with its words: one picture
  const int kind = w.updCode[0] ? 0 : w.bleCode[0] ? 1 : 2; const float hh = signHalf(w);
  uint32_t key = fkey(0x516Eu, {(float)kind, (float)w.s.lang, (float)w.updPct});
  key = skey(skey(skey(key, w.updCode), w.bleCode), w.portalSsid);
  c.blit(sprite(key, CX - SIGN_HW - 16, SIGN_Y - hh - 16, CX + SIGN_HW + 16, SIGN_Y + hh + 26, 1, [&](Canvas& sc_) {
    if (kind == 0) drawUpdateSign(sc_, w); else if (kind == 1) drawPairSign(sc_, w); else drawSign(sc_, w); }), Aff::trs(0, 0));
}

static void questionShape(Canvas& c, float x, float y, float b);
static void drawQuestion(Canvas& c, float x, float y, const Sky& sk, float t) {
  c.blit(sprite(0x0BEEu, -30, -30, 34, 34, 1, [](Canvas& sc_) { questionShape(sc_, 0, 0, 0); }), Aff::trs(x, y + sinf(t * 2.4f) * 2));
}
static void questionShape(Canvas& c, float x, float y, float b) {
  c.circle(x - 20, y + 22 + b, 3.2f, rgb(255, 255, 255), 0.9f); c.circle(x - 12, y + 14 + b, 5, rgb(255, 255, 255), 0.92f);
  c.circle(x + 2, y + b + 3, 25, rgb(20, 24, 60), 0.12f, 6);
  c.circle(x, y + b, 23, rgb(255, 255, 255), 0.96f);
  c.text(F34, x, y + b + 12, "?", rgb(30, 40, 66), CENTER);
}

static Pose poseFor(PetWorld& w, float& blink) {
  Pose p; p.stage = w.s.stage;
  float m = w.t - w.modeAt;
  float minStat = mnf(w.s.nectar, mnf(w.s.happy, w.s.energy));
  float sad = floorf(clampf((30 - minStat) / 25, 0, 1) * 24 + 0.5f) / 24;   // in steps: the pictures made from it can rest
  p.droop = sad; p.eyeOpen = 1 - 0.42f * sad; p.sadTilt = 0.35f * sad; p.flap = 1 - 0.35f * sad;
  p.lookX = w.lookX; p.lookY = w.lookY;
  blink = (w.blinkAt - w.t) < 0.13f ? 1.0f : 0.0f;
  float tired = floorf(clampf((25 - w.s.energy) / 25, 0, 1) * 24 + 0.5f) / 24; if (tired > 0) p.eyeOpen = mnf(p.eyeOpen, 1 - 0.5f * tired);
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

// Home, the part that moves: Zumbi, small, under the clock (the egg in its nest; asleep on the branch at night)
static void drawHomePet(Canvas& c, PetWorld& w, const Sky& sk) {
  const float k = HOME_PET_K, x = CX, y = HOME_PET_Y, t = w.t;
  if (w.s.stage == STAGE_EGG) {
    float since = t - w.chirpAt, wob = sinf(t * 1.3f) * 0.03f + (since < 0.8f ? sinf(since * 26) * 0.16f * (1 - since / 0.8f) : 0);
    drawShadow(c, x, y + 62 * k, 50 * k, 0.14f);
    drawNest(c, x, y + 36 * k, false, k);
    drawEgg(c, x, y - 12 * k, k, wob, w.s.hatchTaps, t, k);
    drawNest(c, x, y + 36 * k, true, k);
  } else if (w.mode == MODE_SLEEP) {   // the branch keeps its length so that it still comes in from the edge
    float nb; Pose sp = poseFor(w, nb); const float sc = (w.s.stage == STAGE_CHICK ? 0.92f : 1.0f) * k;
    drawBranch(c, x + 10, y + 50 * k, 0.86f, k);
    drawBird(c, x + 6, y, sc * (1 + sinf(t * 1.1f) * 0.015f), -0.06f, sp, t, 0, sc);
  } else {
    float blink; Pose p = poseFor(w, blink); const float sc = (w.s.stage == STAGE_CHICK ? 0.92f : 1.0f) * k;
    const float bob = sinf(t * 2.2f) * 5 * k;
    drawShadow(c, x, y + 92 * k, 52 * sc * (1 - bob * 0.01f), 0.13f);
    drawBird(c, x, y + bob, sc, w.lean + p.droop * 0.05f, p, t, blink, sc);
  }
}

void pet_drawLive(Canvas& c, PetWorld& w) {
  Sky sk = skyFor(w);
  float m = w.t - w.modeAt, t = w.t;
  c.noClip(); c.ox = PET_DX; c.oy = PET_DY;
  float pageOff = -lroundf(w.cardPos * PET_W) + posOf(w, PAGE_PET) * PET_W + PET_DX;   // where Zumbi's page starts (far off the screen while he is hidden)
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
      drawBird(c, CX, 178 + bob, (p.stage == STAGE_CHICK ? 1.05f : 1.0f) * sc, 0, p, t, 0, 1);
    }
    float wm = clampf((m - 1.6f) / 0.6f, 0, 1);
    if (wm > 0) {
      float e = easeOut(wm);
      c.text(F60, CX, 342 + 14 * (1 - e), OS_NAME, sk.ink, CENTER, e);
      c.text(F22, CX, 376 + 10 * (1 - e), tr(w, "hola", "hello"), sk.inkSoft, CENTER, e * 0.8f);
    }
    drawParticles(c, w, sk, false);
    c.ox = 0; c.oy = 0;
    return;
  }

  if (petShown(w) && pageOn(w, PAGE_HOME)) { c.ox = pageOff - PET_W; drawHomePet(c, w, sk); }
  c.ox = pageOff;
  if (pageOn(w, PAGE_PET)) {
    float bob = sinf(t * 2.2f) * 5, bx = BIRD_X, by = BIRD_Y + bob;
    float sc = w.s.stage == STAGE_CHICK ? 0.92f : 1.0f;
    float minStat = mnf(w.s.nectar, mnf(w.s.happy, w.s.energy));
    float sad = clampf((30 - minStat) / 25, 0, 1);
    by += sad * 9;
    bx += w.tiltX * 22;
    if (w.s.stage == STAGE_EGG) {
      float since = t - w.chirpAt, wob = sinf(t * 1.3f) * 0.03f + (since < 0.8f ? sinf(since * 26) * 0.16f * (1 - since / 0.8f) : 0);
      const bool sign = signUp(w); const float up = sign ? SIGN_LIFT : 0;   // a sign needs the room under the nest
      drawShadow(c, CX, 266 - up, 50, 0.14f);
      drawNest(c, CX, 240 - up, false);
      drawEgg(c, CX, 192 - up, 1.0f, wob, w.s.hatchTaps, t);
      drawNest(c, CX, 240 - up, true);
      if (sign) blitSign(c, w);   // an egg holds nothing: the sign sits under the nest (before Dec 24 2026 an egg showed no sign at all)
      else { float op = 0.6f + 0.25f * sinf(t * 3);   // both languages: two lines, so each can be big
        if (PET_RECT && w.s.lang == LANG_BOTH) { c.text(F34, CX, 306, "¡Tócame!", sk.ink, CENTER, op); c.text(F26, CX, 338, "Tap me!", sk.ink, CENTER, op * 0.85f); }
        else c.text(PET_RECT ? F34 : F26, CX, 312, tr(w, "¡Tócame!", "Tap me!"), sk.ink, CENTER, op); }
    } else if (w.mode == MODE_SLEEP) {
      float breathe = sinf(t * 1.1f) * 0.015f;
      drawBranch(c, CX + 10, 262);
      float nb; Pose sp = poseFor(w, nb);
      drawBird(c, CX + 6, 212, sc * (1 + breathe), -0.06f, sp, t, 0, sc);
    } else {
      float blink; Pose p = poseFor(w, blink);
      float fx = 0, fy = 0;
      if (w.mode == MODE_FEED) {   // fly to the flower, sip, fly home
        float grow = clampf(m / 0.5f, 0, 1) * (1 - clampf((m - 4.6f) / 0.6f, 0, 1));
        drawFuchsia(c, FEED_X, FEED_Y, easeOut(grow), t);
        float go = easeInOut((m - 0.5f) / 0.9f) * (1 - easeInOut((m - 3.8f) / 0.8f));
        float tipX = FEED_X, tipY = FEED_Y, homeTipX = BIRD_X + (54 * 0.88f + 64) * sc, homeTipY = BIRD_Y + 0;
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
      if (w.portal || w.updCode[0] || w.bleCode[0]) by -= SIGN_LIFT;
      drawBird(c, bx + fx, by + fy, sc, w.lean + p.droop * 0.05f, p, t, blink, sc);
      if (signUp(w)) { signStrings(c, sk, bx + fx, by + fy, signHalf(w)); blitSign(c, w); }
      else if (!w.linked && w.mode == MODE_IDLE) drawQuestion(c, bx + 74, by - 74, sk, t);
    }
    // the button the finger is on
    if (w.pressedBtn >= 0 && w.card == PAGE_PET) { float x = CX + (w.pressedBtn - 1) * BTN_DX; c.circle(x, BTN_Y, BTN_R + 6, rgb(255, 255, 255), 0.35f, 6); }
    // play: flowers to tap, the score and a ring that runs down
    if (w.mode == MODE_PLAY || w.mode == MODE_PLAY_END) {
      for (auto& f : w.fl) if (f.alive) {
        float age = t - f.born, s = easeBack(age / 0.3f), op = 1, dro = 0;
        if (f.hit) { float u = (t - f.hitAt) / 0.35f; s *= 1 + u * 0.5f; op = 1 - u; }
        else if (age > f.life * 0.7f) { float u = (age - f.life * 0.7f) / (f.life * 0.3f); dro = u; op = 1 - u * 0.6f; s *= 1 - u * 0.25f; }
        drawDaisy(c, f.x, f.y, s, f.hue, op, dro);
      }
      float left = w.mode == MODE_PLAY ? clampf(1 - m / 20, 0, 1) : 0;
      c.arc(CX, CY, PLAY_R, 8, -PI / 2, PI * 1.5f, sk.ink, 0.12f);
      if (left > 0.005f) c.draw(boxc(CX, CY, PLAY_R + 8), [=](float x, float y) { return sdArc(x, y, CX, CY, PLAY_R, 8, -PI / 2, -PI / 2 + TAU * left); },
                                Linear(CX, 0, CX, PET_DESIGN, grad2(rgb(255, 196, 60), rgb(255, 96, 138))));
      char sbuf[8]; snprintf(sbuf, sizeof sbuf, "%d", w.score);
      if (w.mode == MODE_PLAY) c.text(F60, CX, 88, sbuf, sk.ink, CENTER);
      else {
        float e = easeBack(m / 0.5f);
        c.circle(CX, 212, 132 * e, rgb(255, 255, 255), 0.94f);
        c.text(F44, CX, 158, tr1(w, "¡Bien!", "Nice!"), rgb(30, 40, 66), CENTER, e);
        c.text(F60, CX, 226, sbuf, rgb(255, 96, 138), CENTER, e);
        c.text(F22, CX, 258, tr(w, "flores", "flowers"), rgb(90, 98, 120), CENTER, e);
        int stars = w.score >= 15 ? 3 : w.score >= 9 ? 2 : w.score >= 3 ? 1 : 0;
        for (int i = 0; i < 3; i++) c.sparkle(CX + (i - 1) * 40, 298, 15 * e, i < stars ? rgb(255, 196, 40) : rgb(210, 214, 230), e, 0);
      }
    }
  }
  // stats card: a little live portrait of the bird
  float off1 = -lroundf(w.cardPos * PET_W) + posOf(w, PAGE_STATS) * PET_W + PET_DX, vis1 = off1 - PET_DX;   // vis1: where the stats page is, in screen pixels
  if (vis1 > -PET_W && vis1 < PET_W && w.s.stage != STAGE_EGG) {
    c.ox = off1; float blink; Pose p = poseFor(w, blink);
    if (w.mode == MODE_SLEEP) { p.wingOpen = 1; p.closedEyes = w.t > w.peekUntil; }
    drawBird(c, CX - 6, 96 + sinf(t * 2.2f) * 3, 0.5f, 0, p, t, blink, 0.5f);
  } else if (vis1 > -PET_W && vis1 < PET_W) { c.ox = off1; drawEgg(c, CX, 100, 0.55f, sinf(t * 1.3f) * 0.05f, w.s.hatchTaps, t, 0.55f); }
  { float off;   // Clash Pilot: the taps done, counted as they happen (and a green blink at each one)
    if (pageOn(w, PAGE_PILOT, &off) && w.pilotAccept && w.sheet != SHEET_PILOT) { c.ox = off + PET_DX; char b[16]; fmtThousands(w.pilotTaps, b);
      c.text(PI_NUMF, CX, PI_NUM_Y, b, sk.ink, CENTER, w.pilotStop ? 0.4f : 1.0f);
      const float u = (w.t - w.lastBoardTap) / 0.4f;
      if (w.pilotTaps && u >= 0 && u < 1) c.circle(CX + c.textWidth(PI_NUMF, b) * 0.5f + 18, PI_NUM_Y - PI_NUMF.size * 0.34f, 5 + 5 * u, SET_GREEN, 1 - u); } }
  { float off; const int k = kindAt(w, w.card);   // settings and Clash Pilot: the row or button under the finger
    if (w.pressOn && (k == PAGE_SET || k == PAGE_PILOT) && pageOn(w, k, &off)) { c.ox = off + PET_DX; c.roundBox(w.pressX, w.pressY, w.pressHW, w.pressHH, w.pressR, sk.ink, 0.16f); } }
  drawParticles(c, w, sk);
  c.ox = 0; c.oy = 0;
}
