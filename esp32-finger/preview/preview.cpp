// iosayudante preview: runs Zumbi's real firmware code (src/pet/gfx.cpp + zumbi.cpp) on the Mac and writes PNGs of
// the round screen, exactly as the RGB565 panel will show them (same dithering), plus a contact sheet.
//   ./build.sh          -> preview/frames/*.png and preview/zumbi-sheet.png            (1.46" round, 412 x 412)
//   ./build.sh amoled18 -> preview/frames-amoled18/*.png and zumbi-sheet-amoled18.png  (1.8" AMOLED, 368 x 448)
// Taps and swipes in the scripts below are in design-space coordinates (zumbi.h); tap() moves them onto the screen.
#include <algorithm>
#include "../src/pet/zumbi.h"
#include "../src/pet/font_nunito.h"
#include "../src/pet/frame.h"
#include <zlib.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <string>
#include <vector>

static void put32(std::vector<uint8_t>& v, uint32_t x) { v.push_back(x >> 24); v.push_back(x >> 16); v.push_back(x >> 8); v.push_back(x); }
static void chunk(FILE* f, const char* type, const std::vector<uint8_t>& data) {
  std::vector<uint8_t> b; put32(b, data.size()); b.insert(b.end(), type, type + 4); b.insert(b.end(), data.begin(), data.end());
  uLong crc = crc32(0, b.data() + 4, b.size() - 4); put32(b, crc); fwrite(b.data(), 1, b.size(), f);
}
static void writePng(const char* path, const uint32_t* px, int w, int h) {
  FILE* f = fopen(path, "wb"); if (!f) { perror(path); exit(1); }
  const uint8_t sig[8] = {137, 80, 78, 71, 13, 10, 26, 10}; fwrite(sig, 1, 8, f);
  std::vector<uint8_t> ih; put32(ih, w); put32(ih, h); ih.push_back(8); ih.push_back(2); ih.push_back(0); ih.push_back(0); ih.push_back(0);
  chunk(f, "IHDR", ih);
  std::vector<uint8_t> raw; raw.reserve((size_t)(w * 3 + 1) * h);
  for (int y = 0; y < h; y++) { raw.push_back(0); for (int x = 0; x < w; x++) { uint32_t p = px[y * w + x]; raw.push_back(p >> 16); raw.push_back(p >> 8); raw.push_back(p); } }
  uLongf n = compressBound(raw.size()); std::vector<uint8_t> z(n); compress2(z.data(), &n, raw.data(), raw.size(), 9); z.resize(n);
  chunk(f, "IDAT", z); chunk(f, "IEND", {}); fclose(f);
}

struct Shot { std::string name, label; std::vector<uint32_t> px; };
static std::vector<Shot> shots;

static void step(PetWorld& w, float secs) { const float dt = 1 / 30.0f; for (float s = 0; s < secs; s += dt) { w.t += dt; pet_update(w, dt); w.shake = 0; } }
#ifndef PET_TAG
#define PET_TAG ""                                        // "" = the round board; else the suffix of the output names
#define PET_TITLE "1.46\" round screen, 412 \xC3\x97 412"
#endif
static const float OX = PET_DX, OY = PET_DY, BY = PET_BTN_Y, HOME_Y = PET_RECT ? 300 : 270;   // HOME_Y: Zumbi on the Home page
static void tap(PetWorld& w, float x, float y) { pet_touch(w, 0, x + OX, y + OY); pet_touch(w, 2, x + OX, y + OY); }
// spots on the settings page (design space), per screen shape: first row, Done, the 1/2 button, a background, + light, a name
#if PET_RECT
static const float ROW1 = 98, DONEY = 390, PGX = 326, PGY = 32, BGDX = 106, BGY = 118, LDX = 112, NDX = 82, NY = 149, PIBTN = 366, PITAP = 308;
#else
static const float ROW1 = 128, DONEY = 350, PGX = 206, PGY = 357, BGDX = 92, BGY = 138, LDX = 100, NDX = 96, NY = 181, PIBTN = 334, PITAP = 282;
#endif
static void vswipe(PetWorld& w, float dy) { pet_touch(w, 0, 206 + OX, 220 + OY); for (int i = 1; i <= 8; i++) pet_touch(w, 1, 208 + OX, 220 + OY + dy * i / 8); pet_touch(w, 2, 208 + OX, 220 + OY + dy); }
static void swipe(PetWorld& w, float dx) { pet_touch(w, 0, 206 + OX, 220 + OY); for (int i = 1; i <= 8; i++) pet_touch(w, 1, 206 + OX + dx * i / 8, 222 + OY); pet_touch(w, 2, 206 + OX + dx, 222 + OY); }
// how much of pixel (x, y) is inside the glass: a circle on the round board, rounded corners on the others
static float glass(int x, int y, float grow = 0) {
#if PET_RECT
  return clampf(0.5f + grow - sdRoundBox(x + 0.5f, y + 0.5f, PET_W * 0.5f, PET_H * 0.5f, PET_W * 0.5f, PET_H * 0.5f, PET_CORNER), 0, 1);
#else
  float dx = x + 0.5f - 206, dy = y + 0.5f - 206; return clampf(206 + grow - sqrtf(dx * dx + dy * dy), 0, 1);
#endif
}

static PetWorld fresh(int hour, int minute, uint8_t stage) {
  PetWorld w; memset(&w.s, 0, sizeof w.s);
  pet_init(w, true);
  w.timeValid = true; w.hour = hour; w.minute = minute; w.wifiBars = 3; w.linked = true; w.battery = 0.78f;
  w.s.stage = stage; w.s.hatchTaps = stage == STAGE_EGG ? 0 : 5;
  w.s.nectar = 82; w.s.happy = 74; w.s.energy = 66; w.s.xp = 160; w.s.tapsHelped = 1284; w.s.ageSec = 6 * 86400 + 5 * 3600;
  if (stage == STAGE_CHICK) { w.s.ageSec = 20 * 3600; w.s.xp = 60; }
  w.levelShown = pet_level(w.s);
  w.card = PAGE_PET; w.cardPos = PAGE_PET;   // most pictures are of Zumbi's page; the board itself starts on Home (page 0)
  step(w, 3.8f);     // past the splash
  w.np = 0; w.sfx = SFX_NONE;
  return w;
}

static void snap(PetWorld& w, const char* name, const char* label) {
  std::vector<uint32_t> buf(PET_W * PET_H), out(PET_W * PET_H); std::vector<uint16_t> p565(PET_W * PET_H);
  Canvas c; c.attach(buf.data(), PET_W, PET_H);
  pet_drawStatic(c, w);
  pet_drawLive(c, w);
  to565(buf.data(), p565.data(), PET_W, 0, PET_H, false);
  for (int i = 0; i < PET_W * PET_H; i++) {   // what the panel shows, outside the glass is black
    int x = i % PET_W, y = i / PET_W;
    out[i] = mix(0x000000, from565(p565[i]), glass(x, y));
  }
  std::string path = std::string("preview/frames") + (PET_TAG[0] ? "-" PET_TAG : "") + "/" + name + ".png";
  writePng(path.c_str(), out.data(), PET_W, PET_H);
  shots.push_back({name, label, out});
  printf("  %s\n", path.c_str());
}

static void sheet(const char* path) {
  const int cols = 4, tile = PET_W, tileH = PET_H, pad = 44, labelH = 56, top = 150;
  int rows = (shots.size() + cols - 1) / cols;
  int W = pad + cols * (tile + pad), H = top + rows * (tileH + labelH + pad) + 40;
  std::vector<uint32_t> px(W * H);
  Canvas c; c.attach(px.data(), W, H);
  // warm charcoal paper
  for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) px[y * W + x] = mix(rgb(24, 25, 31), rgb(15, 16, 20), (float)y / H);
  c.text(F48, pad, 92, "Isidro OS", rgb(244, 244, 248));
  c.text(F24, pad + c.textWidth(F48, "Isidro OS") + 18, 92, "Zumbi  \xC2\xB7  " PET_TITLE, rgb(150, 156, 170));
  c.text(F14, pad, 122, "Rendered by the firmware's own drawing code (src/pet), RGB565 + dither as on the panel. Original art, drawn from shapes.", rgb(110, 114, 128));
  for (size_t i = 0; i < shots.size(); i++) {
    int gx = pad + (i % cols) * (tile + pad), gy = top + (i / cols) * (tileH + labelH + pad);
    float cx = gx + tile / 2.0f, cy = gy + tileH / 2.0f;
#if PET_RECT
    const float hw = tile / 2.0f, hh = tileH / 2.0f, cr = PET_CORNER;
    c.roundBox(cx, cy + 10, hw + 14, hh + 14, cr + 14, rgb(0, 0, 0), 0.55f, 30);  // soft shadow
    c.draw(Box{cx - hw - 10, cy - hh - 10, cx + hw + 10, cy + hh + 10}, [=](float x, float y) { return sdRoundBox(x, y, cx, cy, hw + 8, hh + 8, cr + 8); },
           Linear(cx - 150, cy - 200, cx + 150, cy + 200, grad3(rgb(92, 94, 104), rgb(38, 39, 46), rgb(70, 72, 82), 0.5f)));   // bezel
    c.roundBox(cx, cy, hw + 2, hh + 2, cr + 2, rgb(4, 4, 6));
#else
    c.circle(cx, cy + 10, 222, rgb(0, 0, 0), 0.55f, 30);                         // soft shadow
    c.draw(boxc(cx, cy, 216), [=](float x, float y) { return sdCircle(x, y, cx, cy, 214); },
           Linear(cx - 150, cy - 200, cx + 150, cy + 200, grad3(rgb(92, 94, 104), rgb(38, 39, 46), rgb(70, 72, 82), 0.5f)));   // bezel
    c.circle(cx, cy, 208, rgb(4, 4, 6));
#endif
    for (int y = 0; y < tileH; y++) for (int x = 0; x < tile; x++) {
      float a = glass(x, y, 0.5f);
      if (a <= 0) continue;
      c.blend(gx + x, gy + y, shots[i].px[y * tile + x], (int)(a * 256));
    }
#if PET_RECT
    c.fill(Box{cx - hw - 2, cy - hh - 2, cx + hw + 2, cy + hh + 2}, [=](float x, float y) { return fabsf(sdRoundBox(x, y, cx, cy, hw + 0.5f, hh + 0.5f, cr)) - 0.6f; }, rgb(255, 255, 255), 0.10f);   // glass edge
#else
    c.fill(boxc(cx, cy, 208), [=](float x, float y) { return fabsf(sdCircle(x, y, cx, cy, 206.5f)) - 0.6f; }, rgb(255, 255, 255), 0.10f);   // glass edge
#endif
    c.text(F18, cx, gy + tileH + 40, shots[i].label.c_str(), rgb(226, 228, 236), CENTER);
  }
  writePng(path, px.data(), W, H);
  printf("sheet: %s (%dx%d)\n", path, W, H);
}

// Self-test of the board's frame pipeline (src/pet/frame.h): a long scripted session through the same code the board
// runs (cached background, two buffers, only changed rows sent). The simulated panel must match a full redraw every frame.
// With `slides` the pipeline also gets a picture per page (smooth swipes): then a frame during a swipe is not a redraw,
// so it is checked another way: the page that is leaving must be exactly the picture that was on the panel, moved over.
static int selftest(bool slides) {
  std::vector<uint32_t> layer(PET_W * PET_H), f0(PET_W * PET_H), f1(PET_W * PET_H), screen(PET_W * PET_H, 0), ref(PET_W * PET_H);
  std::vector<uint16_t> snaps[PET_PAGES], rest(PET_W * PET_H), panel(PET_W * PET_H); std::vector<uint32_t> scratch(PET_W * PET_H);
  int restCard = 0; long slideFrames = 0, slideChecked = 0;
  FramePipe pipe; pipe.layer = layer.data(); pipe.fb[0] = f0.data(); pipe.fb[1] = f1.data();
  if (slides) { for (int p = 0; p < PET_PAGES; p++) { snaps[p].assign(PET_W * PET_H, 0); pipe.snap[p] = snaps[p].data(); } pipe.scratch = scratch.data(); }
  PetWorld w; memset(&w.s, 0, sizeof w.s); pet_init(w, true);
  w.timeValid = true; w.hour = 21; w.minute = 58; w.wifiBars = 3; w.linked = true; w.battery = 0.6f;
  const float dt = 1 / 30.0f; long rowsSent = 0, pxSent = 0, frames = 0, bad = 0;
  for (int i = 0; i < 3600; i++) {   // two minutes of life at 30 frames a second
    float sec = i * dt;
    // the script
    if (i == 112) tap(w, 206, HOME_Y);                                      // Home: a tap on the egg opens Zumbi's page
    if (i == 150) for (int k = 0; k < 5; k++) tap(w, 206, 192);            // hatch
    if (i > 300 && i < 900 && i % 7 == 0) pet_boardTap(w, i % 14 == 0);   // the board is busy tapping the phone
    if (i == 400) tap(w, 206, 192);                                         // pet it
    if (i == 500) tap(w, 132, BY);                                         // feed
    if (i == 800) tap(w, 206, BY);                                         // play
    if (i > 820 && i < 1400 && i % 20 == 0) for (auto& f : w.fl) if (f.alive && !f.hit) { tap(w, f.x, f.y); break; }
    if (i == 1500) swipe(w, -150);
    if (i == 1530) swipe(w, -150);                                          // Clash Pilot: nobody has accepted, so it is the warning
    if (i == 1560) swipe(w, -150);                                          // Settings: the list
    if (i == 1600) { pet_touch(w, 0, 206 + OX, ROW1 + OY); }               // a finger rests on the first row (it lights up)...
    if (i == 1612) { pet_touch(w, 2, 206 + OX, ROW1 + OY); }               // ...and lifts: the background sheet
    if (i == 1630) tap(w, 206 + BGDX, BGY);                                 // pick another background
    if (i == 1650) swipe(w, -150);                                          // a sheet is open: pages must not move
    if (i == 1660) tap(w, 206, DONEY);                                      // Done
    if (i == 1675) vswipe(w, -120);                                         // flick up: the second screen of rows
    if (i == 1690) tap(w, 206, ROW1);                                       // its first row
    if (i == 1700) tap(w, 206, DONEY);
    if (i == 1710) vswipe(w, 120);                                          // back to the first screen
    if (i == 1720) tap(w, PGX, PGY);                                        // the 1/2 button
    if (i == 1730) tap(w, PGX, PGY);
    if (i == 1740) { w.sheet = SHEET_LIGHT; w.staticVer++; }
    if (i == 1745) tap(w, 206 + LDX, 189);                                  // brighter
    if (i == 1750) tap(w, 206, DONEY);
    if (i == 1755) { w.sheet = SHEET_SOUND; w.staticVer++; }
    if (i == 1760) tap(w, 206, 243);                                        // silent
    if (i == 1765) { w.sheet = SHEET_NAME; w.staticVer++; }
    if (i == 1770) tap(w, 206 + NDX, NY);                                   // another name
    if (i == 1775) { w.sheet = SHEET_ABOUT; w.staticVer++; }
    if (i == 1785) { w.sheet = SHEET_NONE; w.theme = THEME_SKY; w.staticVer++; }
    if (i == 1790) w.pilotNudge = true;                                     // the phone asked for a tap and was refused: the warning comes up
    if (i == 1805 && (pet_pageKind(w) != PAGE_PILOT || w.pilotAccept)) { printf("  the refused tap did not bring the warning up\n"); return 1; }
    if (i == 1806) tap(w, 206, PITAP);                                      // a tap that is not on the button accepts nothing
    if (i == 1808 && w.pilotAccept) { printf("  the warning was accepted by a tap off its button\n"); return 1; }
    if (i == 1812) { pet_touch(w, 0, 206 + OX, PIBTN + OY); }               // a finger on "I accept" (it lights up)...
    if (i == 1818) { pet_touch(w, 2, 206 + OX, PIBTN + OY); }               // ...and lifts
    if (i == 1820 && (!w.pilotAccept || w.pilotAsk != 1)) { printf("  the warning was not accepted by its button\n"); return 1; }
    if (i > 1820 && i < 1860 && i % 5 == 0) pet_boardTap(w, false);         // the board taps: the number counts
    if (i == 1826) { snprintf(w.pilotApp, sizeof w.pilotApp, "battle"); w.pilotAppAt = w.t; w.usbHost = true; }
    if (i == 1832) tap(w, 206, PITAP);                                      // the tap timing sheet
    if (i == 1838) swipe(w, 150);                                           // a sheet is open: pages must not move
    if (i == 1842) tap(w, 206, DONEY);
    if (i == 1848) tap(w, 206, PIBTN);                                      // Stop
    if (i == 1850 && (!w.pilotStop || w.pilotAsk != 2 || w.sheet)) { printf("  Stop did not stop\n"); return 1; }
    if (i == 1856) tap(w, 206, PIBTN);                                      // Start
    if (i == 1858 && (w.pilotStop || w.pilotAsk != 3)) { printf("  Start did not start\n"); return 1; }
    if (i == 1866) { swipe(w, 150); }
    if (i == 1896) { swipe(w, 150); }
    if (i == 1926) { swipe(w, 150); }                                       // back to Home
    if (i == 1950 && w.card != 0) { printf("  not back on Home (page %d)\n", w.card); return 1; }
    if (i == 1960) tap(w, 206, HOME_Y);                                     // pet Zumbi on Home
    if (i == 2000) { w.minute = 59; }
    if (i == 2100) { w.hour = 22; w.minute = 0; }                           // bedtime
    if (i == 2400) w.shake = 2.0f;
    if (i == 2500) { swipe(w, -150); }                                      // Zumbi's page, asleep
    if (i == 2560) { strcpy(w.bleCode, "482915"); }                          // a phone pairs: the code
    if (i == 2640) { w.bleCode[0] = 0; }
    if (i == 2660) { swipe(w, 150); }
    if (i == 2720) { strcpy(w.updCode, "4821"); w.updPct = -1; }             // on Home: the sign pulls Zumbi's page in
    if (i == 2790) { w.updCode[0] = 0; swipe(w, 150); }
    if (i == 2700) w.linked = false;
    if (i == 3000) { w.hour = 7; w.minute = 5; }                            // morning
    if (i == 3200) w.s.nectar = 10;
    if (i == 3300) w.theme = THEME_BLACK;                                   // CFG theme=black, then other settings from the app
    if (i == 3360) { w.clock24 = true; strcpy(w.s.customName, "Lulú"); w.staticVer++; }
    if (i == 3420) w.theme = THEME_SUNSET;
    if (i == 3480) { swipe(w, -150); }
    if (i == 3520) w.theme = THEME_SKY;
    if (i == 3540) w.petOn = false;                                         // CFG pet=0 while on Zumbi's page: Home, Clash Pilot, Settings are left
    if (i == 3555) { swipe(w, -150); }
    if (i == 3570) { strcpy(w.bleCode, "482915"); }                          // a sign still brings Zumbi out to hold it
    if (i == 3582) { w.bleCode[0] = 0; }
    if (i == 3590) w.petOn = true;
    w.tiltX = 0.3f * sinf(sec * 0.7f);
    w.t += dt; pet_update(w, dt); w.shake = 0; w.sfx = SFX_NONE;
    int x0, y0, x1, y1; uint32_t* f = pipe.compose(w, x0, y0, x1, y1);
    if (f && y1 > y0) { for (int y = y0; y < y1; y++) memcpy(screen.data() + y * PET_W + x0, f + y * PET_W + x0, (size_t)(x1 - x0) * 4); rowsSent += y1 - y0; pxSent += (long)(y1 - y0) * (x1 - x0); }
    if (!f) for (int y = 0; y < PET_H; y += 16) pipe.slideRows(panel.data() + y * PET_W, y, std::min(16, PET_H - y));   // in strips, as the board does
    long diff = 0;
    if (slides && pet_sliding(w)) {
      slideFrames++;
      int px = (int)lroundf(w.cardPos * PET_W) - restCard * PET_W;   // how far the page that was at rest has moved
      if (px > -PET_W && px < PET_W) {
        slideChecked++;
        if (f) diff = PET_W * PET_H;   // a swipe frame must come from the pictures, not from a redraw
        else for (int y = 0; y < PET_H; y++) for (int x = 0; x < PET_W; x++) { int sx = x + px; if (sx >= 0 && sx < PET_W && panel[y * PET_W + x] != rest[y * PET_W + sx]) diff++; }
      }
    } else {
      Canvas c; c.attach(ref.data(), PET_W, PET_H); pet_drawStatic(c, w); pet_drawLive(c, w);
      for (int k = 0; k < PET_W * PET_H; k++) if (screen[k] != ref[k]) diff++;
      to565(screen.data(), rest.data(), PET_W, 0, PET_H, false); restCard = w.card;   // what the panel shows at rest
      if (slides && i % 30 == 0) pipe.refreshOne(w);   // the board does this when it has a moment
    }
    if (diff) { if (bad < 5) printf("  frame %d: %ld pixels differ (mode %d card %.2f)\n", i, diff, w.mode, w.cardPos); bad++; }
    frames++;
  }
  if (slides) printf("self-test with sliding pictures: %ld frames, %ld wrong (%ld swipe frames, %ld checked against the panel), %u pictures drawn\n", frames, bad, slideFrames, slideChecked, (unsigned)pipe.shots);
  else printf("self-test: %ld frames, %ld wrong, panel rows sent %.0f%% of full frames, pixels %.0f%%\n", frames, bad, 100.0 * rowsSent / (frames * (double)PET_H), 100.0 * pxSent / (frames * (double)PET_H * PET_W));
  return bad ? 1 : 0;
}

int main(int argc, char** argv) {
  if (argc > 1 && !strcmp(argv[1], "--self-test")) { int r = selftest(false); return selftest(true) | r; }
  system(PET_TAG[0] ? "mkdir -p preview/frames-" PET_TAG : "mkdir -p preview/frames");
  { PetWorld w; memset(&w.s, 0, sizeof w.s); pet_init(w, true); w.s.stage = STAGE_ADULT; w.s.hatchTaps = 5; w.timeValid = true; w.hour = 8; w.minute = 30; w.wifiBars = 2; w.linked = true; w.battery = 0.9f;
    step(w, 2.5f); snap(w, "01-splash", "Boot: Isidro OS"); }
  auto home = [](PetWorld& w) { w.card = PAGE_HOME; w.cardPos = PAGE_HOME; };
  { PetWorld w = fresh(15, 5, STAGE_ADULT); home(w); w.lookX = 0.2f; step(w, 0.4f); snap(w, "23-home", "Home: big clock, date, Zumbi, the phone"); }
  { PetWorld w = fresh(23, 40, STAGE_ADULT); home(w); w.linked = false; w.wifiBars = 2; step(w, 4.0f); snap(w, "24-home-night", "Home at night: asleep, no phone"); }
  { PetWorld w = fresh(9, 7, STAGE_EGG); home(w); w.s.hatchTaps = 0; w.s.lang = LANG_EN; w.wday = 0; w.mday = 6; w.month = 8; step(w, 0.3f); snap(w, "25-home-egg", "Home on day 1 (English only)"); }
  { PetWorld w = fresh(12, 0, STAGE_CHICK); home(w); w.s.lang = LANG_ES; w.wday = 3; w.mday = 30; w.month = 8; w.charging = true; tap(w, 206, HOME_Y); step(w, 0.45f); snap(w, "26-home-pet", "Home: tap Zumbi (Spanish only)"); }
  { PetWorld w = fresh(10, 30, STAGE_EGG); w.s.hatchTaps = 0; w.portal = true; w.wifiBars = -1; w.timeValid = false; strcpy(w.portalSsid, "iosayudante-3F9A"); step(w, 0.3f); snap(w, "27-egg-wifi-setup", "A new board: the egg and the Wi-Fi sign"); }
  { PetWorld w = fresh(15, 5, STAGE_ADULT); home(w); w.theme = THEME_BLACK; w.clock24 = true; step(w, 0.4f); snap(w, "28-home-black", "Background: black (24 h clock)"); }
  { PetWorld w = fresh(15, 5, STAGE_ADULT); home(w); w.theme = THEME_OCEAN; step(w, 0.4f); snap(w, "29-home-ocean", "Background: ocean"); }
  { PetWorld w = fresh(15, 5, STAGE_ADULT); home(w); w.theme = THEME_SUNSET; step(w, 0.4f); snap(w, "30-home-sunset", "Background: sunset"); }
  { PetWorld w = fresh(15, 5, STAGE_ADULT); home(w); w.theme = THEME_FOREST; w.linked = false; step(w, 0.4f); snap(w, "31-home-forest", "Background: forest"); }
  { PetWorld w = fresh(15, 5, STAGE_ADULT); home(w); w.theme = THEME_ROSE; step(w, 0.4f); snap(w, "32-home-rose", "Background: rose"); }
  { PetWorld w = fresh(15, 5, STAGE_ADULT); w.theme = THEME_BLACK; step(w, 0.4f); snap(w, "33-zumbi-black", "Zumbi's page on black"); }
  { PetWorld w = fresh(15, 5, STAGE_ADULT); home(w); w.petOn = false; step(w, 0.4f); snap(w, "34-home-no-pet", "Zumbi hidden: Home"); }
  { PetWorld w = fresh(21, 5, STAGE_ADULT); home(w); w.petOn = false; w.theme = THEME_BLACK; w.clock24 = true; w.s.lang = LANG_ES; step(w, 0.4f); snap(w, "35-home-no-pet-black", "Zumbi hidden: Home on black"); }
  { PetWorld w = fresh(15, 5, STAGE_ADULT); w.petOn = false; step(w, 0.2f); w.card = 2; w.cardPos = 2; step(w, 0.3f); snap(w, "36-settings-no-pet", "Zumbi hidden: Settings is the third page"); }
  { PetWorld w = fresh(10, 24, STAGE_EGG); w.s.hatchTaps = 0; tap(w, 206, 192); tap(w, 206, 192); tap(w, 206, 192); step(w, 0.25f); snap(w, "02-egg", "Day 1: tap the egg to hatch"); }
  { PetWorld w = fresh(8, 10, STAGE_CHICK); step(w, 1.0f); snap(w, "03-chick", "Chick (morning)"); }
  { PetWorld w = fresh(13, 20, STAGE_ADULT); w.lookX = 0.3f; step(w, 0.4f); snap(w, "04-idle", "Adult, hovering (day)"); }
  { PetWorld w = fresh(13, 22, STAGE_ADULT); tap(w, 206, 192); step(w, 0.45f); snap(w, "05-hearts", "Tap Zumbi: hearts + chirp"); }
  { PetWorld w = fresh(15, 5, STAGE_ADULT); w.s.nectar = 30; tap(w, 132, BY); step(w, 2.2f); snap(w, "06-feed", "Flower = feed: it sips nectar"); }
  { PetWorld w = fresh(16, 40, STAGE_ADULT); tap(w, 206, BY); step(w, 4.0f);
    for (int k = 0; k < 6; k++) { for (auto& f : w.fl) if (f.alive && !f.hit && w.t - f.born > 0.4f) { tap(w, f.x, f.y); break; } step(w, 0.5f); }
    step(w, 0.25f); snap(w, "07-play", "Ball = play: tap the flowers (20 s)"); }
  { PetWorld w = fresh(17, 2, STAGE_ADULT); tap(w, 206, BY); w.score = 0; step(w, 20.6f); w.score = 12; step(w, 0.5f); snap(w, "08-play-end", "Game over: score + stars"); }
  { PetWorld w = fresh(23, 40, STAGE_ADULT); step(w, 1.0f); step(w, 3.0f); snap(w, "09-sleep", "Night (22:00-07:00): asleep, dimmed"); }
  { PetWorld w = fresh(18, 45, STAGE_GOLDEN); w.s.goodDays = 15; step(w, 0.7f); snap(w, "10-golden", "Golden, after ~2 weeks of care"); }
  { PetWorld w = fresh(11, 50, STAGE_ADULT); w.s.nectar = 8; w.s.happy = 14; w.s.energy = 30; step(w, 0.6f); snap(w, "11-sad", "Hungry + sad: droopy, never dies"); }
  { PetWorld w = fresh(14, 12, STAGE_ADULT); w.zipAt = -10; pet_boardTap(w, false); step(w, 0.12f); snap(w, "12-zip", "Board taps the phone: Zumbi zips"); }
  { PetWorld w = fresh(12, 30, STAGE_ADULT); w.linked = false; w.wifiBars = 4; step(w, 0.3f); snap(w, "13-unplugged", "Not plugged in: \"?\""); }
  { PetWorld w = fresh(9, 41, STAGE_ADULT); w.portal = true; w.wifiBars = -1; w.timeValid = false; strcpy(w.portalSsid, "iosayudante-3F9A"); step(w, 0.3f); snap(w, "14-wifi-setup", "Wi-Fi setup: holds the sign"); }
  { PetWorld w = fresh(15, 5, STAGE_ADULT); w.wifiBars = 3; strcpy(w.updCode, "4821"); w.updPct = -1; step(w, 0.3f); snap(w, "17-update-code", "Wi-Fi update: the code to type"); }
  { PetWorld w = fresh(15, 6, STAGE_ADULT); w.wifiBars = 3; strcpy(w.updCode, "4821"); w.updPct = 62; step(w, 0.3f); snap(w, "18-updating", "Wi-Fi update: installing"); }
  { PetWorld w = fresh(15, 7, STAGE_ADULT); w.wifiBars = 3; strcpy(w.updCode, "PWR"); w.updPct = -3; step(w, 0.3f); snap(w, "19-update-press-pwr", "Wi-Fi update: page open, press PWR for the code"); }
  { PetWorld w = fresh(15, 8, STAGE_ADULT); w.wifiBars = 3; strcpy(w.updCode, "PWR"); w.updPct = -4; step(w, 0.3f); snap(w, "20-update-locked", "Wi-Fi update: locked after 6 wrong codes, press PWR"); }
  { PetWorld w = fresh(15, 9, STAGE_ADULT); w.wifiBars = 3; strcpy(w.updCode, "x"); w.updPct = -2; step(w, 0.3f); snap(w, "21-update-failed", "Wi-Fi update: refused (unsigned or damaged file)"); }
  { PetWorld w = fresh(15, 10, STAGE_ADULT); strcpy(w.bleCode, "482915"); step(w, 0.3f); snap(w, "22-bluetooth-code", "Bluetooth pairing: the code the phone asks for"); }
  { PetWorld w = fresh(13, 20, STAGE_ADULT); swipe(w, -150); step(w, 1.2f); snap(w, "15-stats", "Swipe: stats card"); }
  auto settings = [](int hour, uint8_t sheet) { PetWorld w = fresh(hour, 15, STAGE_ADULT); w.card = pet_pagePos(w, PAGE_SET); w.cardPos = w.card; w.sheet = sheet;
    snprintf(w.netName, sizeof w.netName, "HomeWiFi"); snprintf(w.netIp, sizeof w.netIp, "192.168.1.50"); snprintf(w.hostName, sizeof w.hostName, "iosayudante-0000"); w.bleState = 1; w.blePhones = 1; return w; };
  { PetWorld w = settings(14, 0); step(w, 0.3f); snap(w, "16-settings", "Settings: big rows, 1 of 2"); }
  { PetWorld w = settings(14, 0); w.setScreen = 1; step(w, 0.3f); snap(w, "37-settings-2", "Settings: the second screen of rows"); }
  { PetWorld w = settings(21, 0); w.s.lang = LANG_EN; w.petOn = false; w.setScreen = 1; step(w, 0.2f); pet_touch(w, 0, 206 + OX, ROW1 + OY); step(w, 0.1f); snap(w, "38-settings-night", "Night, English, Zumbi hidden, a row pressed"); }
  { PetWorld w = settings(14, SHEET_BG); w.theme = THEME_OCEAN; step(w, 0.3f); snap(w, "39-sheet-background", "Sheet: background"); }
  { PetWorld w = settings(14, SHEET_CLOCK); step(w, 0.3f); snap(w, "40-sheet-clock", "Sheet: clock"); }
  { PetWorld w = settings(14, SHEET_LANG); step(w, 0.3f); snap(w, "41-sheet-language", "Sheet: language"); }
  { PetWorld w = settings(14, SHEET_LIGHT); w.s.brightness = 80; step(w, 0.3f); snap(w, "42-sheet-light", "Sheet: screen light"); }
  { PetWorld w = settings(14, SHEET_SOUND); w.s.lang = LANG_ES; step(w, 0.3f); snap(w, "43-sheet-sound", "Sheet: sound (Spanish only)"); }
  { PetWorld w = settings(14, SHEET_PET); step(w, 0.3f); snap(w, "44-sheet-pet", "Sheet: show or hide the pet"); }
  { PetWorld w = settings(14, SHEET_NAME); w.s.nameIdx = 3; step(w, 0.3f); snap(w, "45-sheet-name", "Sheet: the pet's name"); }
  { PetWorld w = settings(14, SHEET_WIFI); step(w, 0.3f); snap(w, "46-sheet-wifi", "Sheet: Wi-Fi (to read)"); }
  { PetWorld w = settings(14, SHEET_BLE); step(w, 0.3f); snap(w, "47-sheet-bluetooth", "Sheet: Bluetooth (to read)"); }
  { PetWorld w = settings(14, SHEET_ABOUT); w.theme = THEME_BLACK; step(w, 0.3f); snap(w, "48-sheet-about", "Sheet: about (black background)"); }
  auto pilot = [](int hour, bool accept) { PetWorld w = fresh(hour, 15, STAGE_ADULT); w.card = pet_pagePos(w, PAGE_PILOT); w.cardPos = w.card; w.pilotAccept = accept;
    w.usbHost = false; w.bleState = 4; w.blePhones = 1; w.pilotTaps = 312; w.tapSettle = 8; w.tapHold = 18; return w; };
  { PetWorld w = pilot(14, false); step(w, 0.3f); snap(w, "49-pilot-warning", "Clash Pilot: the warning, until a finger accepts it"); }
  { PetWorld w = pilot(21, false); w.s.lang = LANG_ES; step(w, 0.2f); pet_touch(w, 0, 206 + OX, PIBTN + OY); step(w, 0.1f); snap(w, "50-pilot-warning-es", "The warning at night, Spanish only, the button pressed"); }
  { PetWorld w = pilot(14, true); snprintf(w.pilotApp, sizeof w.pilotApp, "battle"); w.pilotAppAt = w.t; step(w, 0.3f); pet_boardTap(w, false); step(w, 0.12f); snap(w, "51-pilot", "Clash Pilot: links, taps, the game, Stop"); }
  { PetWorld w = pilot(21, true); w.pilotStop = true; w.bleState = 1; w.usbHost = true; w.pilotTaps = 1596; step(w, 0.3f); snap(w, "52-pilot-stopped", "Stopped (night): Start"); }
  { PetWorld w = pilot(14, true); w.sheet = SHEET_PILOT; step(w, 0.3f); snap(w, "53-pilot-timing", "Sheet: the tap timing (to read)"); }
  { PetWorld w = pilot(14, true); w.petOn = false; w.theme = THEME_BLACK; w.s.lang = LANG_EN; step(w, 0.2f); w.card = 1; w.cardPos = 1; step(w, 0.3f); snap(w, "54-pilot-no-pet", "Zumbi hidden: Clash Pilot is the second page (black, English)"); }
  sheet(PET_TAG[0] ? "preview/zumbi-sheet-" PET_TAG ".png" : "preview/zumbi-sheet.png");
  return 0;
}
