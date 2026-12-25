// iosayudante preview: runs Zumbi's real firmware code (src/pet/gfx.cpp + zumbi.cpp) on the Mac and writes PNGs of
// the round screen, exactly as the RGB565 panel will show them (same dithering), plus a contact sheet.
//   ./build.sh          -> preview/frames/*.png and preview/zumbi-sheet.png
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
static void tap(PetWorld& w, float x, float y) { pet_touch(w, 0, x, y); pet_touch(w, 2, x, y); }
static void swipe(PetWorld& w, float dx) { pet_touch(w, 0, 206, 220); for (int i = 1; i <= 8; i++) pet_touch(w, 1, 206 + dx * i / 8, 222); pet_touch(w, 2, 206 + dx, 222); }

static PetWorld fresh(int hour, int minute, uint8_t stage) {
  PetWorld w; memset(&w.s, 0, sizeof w.s);
  pet_init(w, true);
  w.timeValid = true; w.hour = hour; w.minute = minute; w.wifiBars = 3; w.linked = true; w.battery = 0.78f;
  w.s.stage = stage; w.s.hatchTaps = stage == STAGE_EGG ? 0 : 5;
  w.s.nectar = 82; w.s.happy = 74; w.s.energy = 66; w.s.xp = 160; w.s.tapsHelped = 1284; w.s.ageSec = 6 * 86400 + 5 * 3600;
  if (stage == STAGE_CHICK) { w.s.ageSec = 20 * 3600; w.s.xp = 60; }
  w.levelShown = pet_level(w.s);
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
    int x = i % PET_W, y = i / PET_W; float dx = x + 0.5f - 206, dy = y + 0.5f - 206, d = sqrtf(dx * dx + dy * dy);
    float a = clampf(206 - d, 0, 1);
    out[i] = mix(0x000000, from565(p565[i]), a);
  }
  std::string path = std::string("preview/frames/") + name + ".png";
  writePng(path.c_str(), out.data(), PET_W, PET_H);
  shots.push_back({name, label, out});
  printf("  %s\n", path.c_str());
}

static void sheet(const char* path) {
  const int cols = 4, tile = 412, pad = 44, labelH = 56, top = 150;
  int rows = (shots.size() + cols - 1) / cols;
  int W = pad + cols * (tile + pad), H = top + rows * (tile + labelH + pad) + 40;
  std::vector<uint32_t> px(W * H);
  Canvas c; c.attach(px.data(), W, H);
  // warm charcoal paper
  for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) px[y * W + x] = mix(rgb(24, 25, 31), rgb(15, 16, 20), (float)y / H);
  c.text(F48, pad, 92, "iosayudante", rgb(244, 244, 248));
  c.text(F24, pad + c.textWidth(F48, "iosayudante") + 18, 92, "Zumbi  ·  1.46\" round screen, 412 × 412", rgb(150, 156, 170));
  c.text(F14, pad, 122, "Rendered by the firmware's own drawing code (src/pet), RGB565 + dither as on the panel. Original art, drawn from shapes.", rgb(110, 114, 128));
  for (size_t i = 0; i < shots.size(); i++) {
    int gx = pad + (i % cols) * (tile + pad), gy = top + (i / cols) * (tile + labelH + pad);
    float cx = gx + tile / 2.0f, cy = gy + tile / 2.0f;
    c.circle(cx, cy + 10, 222, rgb(0, 0, 0), 0.55f, 30);                         // soft shadow
    c.draw(boxc(cx, cy, 216), [=](float x, float y) { return sdCircle(x, y, cx, cy, 214); },
           Linear(cx - 150, cy - 200, cx + 150, cy + 200, grad3(rgb(92, 94, 104), rgb(38, 39, 46), rgb(70, 72, 82), 0.5f)));   // bezel
    c.circle(cx, cy, 208, rgb(4, 4, 6));
    for (int y = 0; y < tile; y++) for (int x = 0; x < tile; x++) {
      float dx = x + 0.5f - 206, dy = y + 0.5f - 206; float a = clampf(206.5f - sqrtf(dx * dx + dy * dy), 0, 1);
      if (a <= 0) continue;
      c.blend(gx + x, gy + y, shots[i].px[y * tile + x], (int)(a * 256));
    }
    c.fill(boxc(cx, cy, 208), [=](float x, float y) { return fabsf(sdCircle(x, y, cx, cy, 206.5f)) - 0.6f; }, rgb(255, 255, 255), 0.10f);   // glass edge
    c.text(F18, cx, gy + tile + 40, shots[i].label.c_str(), rgb(226, 228, 236), CENTER);
  }
  writePng(path, px.data(), W, H);
  printf("sheet: %s (%dx%d)\n", path, W, H);
}

// Self-test of the board's frame pipeline (src/pet/frame.h): a long scripted session through the same code the board
// runs (cached background, two buffers, only changed rows sent). The simulated panel must match a full redraw every frame.
static int selftest() {
  std::vector<uint32_t> layer(PET_W * PET_H), f0(PET_W * PET_H), f1(PET_W * PET_H), screen(PET_W * PET_H, 0), ref(PET_W * PET_H);
  FramePipe pipe; pipe.layer = layer.data(); pipe.fb[0] = f0.data(); pipe.fb[1] = f1.data();
  PetWorld w; memset(&w.s, 0, sizeof w.s); pet_init(w, true);
  w.timeValid = true; w.hour = 21; w.minute = 58; w.wifiBars = 3; w.linked = true; w.battery = 0.6f;
  const float dt = 1 / 30.0f; long rowsSent = 0, frames = 0, bad = 0;
  for (int i = 0; i < 3600; i++) {   // two minutes of life at 30 frames a second
    float sec = i * dt;
    // the script
    if (i == 150) for (int k = 0; k < 5; k++) tap(w, 206, 192);            // hatch
    if (i > 300 && i < 900 && i % 7 == 0) pet_boardTap(w, i % 14 == 0);   // the board is busy tapping the phone
    if (i == 400) tap(w, 206, 192);                                         // pet it
    if (i == 500) tap(w, 132, 334);                                         // feed
    if (i == 800) tap(w, 206, 334);                                         // play
    if (i > 820 && i < 1400 && i % 20 == 0) for (auto& f : w.fl) if (f.alive && !f.hit) { tap(w, f.x, f.y); break; }
    if (i == 1500) swipe(w, -150);
    if (i == 1600) tap(w, 300, 202);                                        // brightness +
    if (i == 1650) swipe(w, -150);
    if (i == 1700) tap(w, 206, 254);                                        // sound off
    if (i == 1800) { swipe(w, 150); }
    if (i == 1830) { swipe(w, 150); }
    if (i == 2000) { w.minute = 59; }
    if (i == 2100) { w.hour = 22; w.minute = 0; }                           // bedtime
    if (i == 2400) w.shake = 2.0f;
    if (i == 2700) w.linked = false;
    if (i == 3000) { w.hour = 7; w.minute = 5; }                            // morning
    if (i == 3200) w.s.nectar = 10;
    w.tiltX = 0.3f * sinf(sec * 0.7f);
    w.t += dt; pet_update(w, dt); w.shake = 0; w.sfx = SFX_NONE;
    int y0, y1; uint32_t* f = pipe.compose(w, y0, y1);
    if (y1 > y0) { memcpy(screen.data() + y0 * PET_W, f + y0 * PET_W, (size_t)(y1 - y0) * PET_W * 4); rowsSent += y1 - y0; }
    Canvas c; c.attach(ref.data(), PET_W, PET_H); pet_drawStatic(c, w); pet_drawLive(c, w);
    long diff = 0; for (int k = 0; k < PET_W * PET_H; k++) if (screen[k] != ref[k]) diff++;
    if (diff) { if (bad < 5) printf("  frame %d: %ld pixels differ (mode %d card %.2f)\n", i, diff, w.mode, w.cardPos); bad++; }
    frames++;
  }
  printf("self-test: %ld frames, %ld wrong, panel rows sent %.0f%% of full frames\n", frames, bad, 100.0 * rowsSent / (frames * (double)PET_H));
  return bad ? 1 : 0;
}

int main(int argc, char** argv) {
  if (argc > 1 && !strcmp(argv[1], "--self-test")) return selftest();
  system("mkdir -p preview/frames");
  { PetWorld w; memset(&w.s, 0, sizeof w.s); pet_init(w, true); w.s.stage = STAGE_ADULT; w.s.hatchTaps = 5; w.timeValid = true; w.hour = 8; w.minute = 30; w.wifiBars = 2; w.linked = true; w.battery = 0.9f;
    step(w, 2.5f); snap(w, "01-splash", "Boot: iosayudante"); }
  { PetWorld w = fresh(10, 24, STAGE_EGG); w.s.hatchTaps = 0; tap(w, 206, 192); tap(w, 206, 192); tap(w, 206, 192); step(w, 0.25f); snap(w, "02-egg", "Day 1: tap the egg to hatch"); }
  { PetWorld w = fresh(8, 10, STAGE_CHICK); step(w, 1.0f); snap(w, "03-chick", "Chick (morning)"); }
  { PetWorld w = fresh(13, 20, STAGE_ADULT); w.lookX = 0.3f; step(w, 0.4f); snap(w, "04-idle", "Adult, hovering (day)"); }
  { PetWorld w = fresh(13, 22, STAGE_ADULT); tap(w, 206, 192); step(w, 0.45f); snap(w, "05-hearts", "Tap Zumbi: hearts + chirp"); }
  { PetWorld w = fresh(15, 5, STAGE_ADULT); w.s.nectar = 30; tap(w, 132, 334); step(w, 2.2f); snap(w, "06-feed", "Flower = feed: it sips nectar"); }
  { PetWorld w = fresh(16, 40, STAGE_ADULT); tap(w, 206, 334); step(w, 4.0f);
    for (int k = 0; k < 6; k++) { for (auto& f : w.fl) if (f.alive && !f.hit && w.t - f.born > 0.4f) { tap(w, f.x, f.y); break; } step(w, 0.5f); }
    step(w, 0.25f); snap(w, "07-play", "Ball = play: tap the flowers (20 s)"); }
  { PetWorld w = fresh(17, 2, STAGE_ADULT); tap(w, 206, 334); w.score = 0; step(w, 20.6f); w.score = 12; step(w, 0.5f); snap(w, "08-play-end", "Game over: score + stars"); }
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
  { PetWorld w = fresh(13, 20, STAGE_ADULT); swipe(w, -150); step(w, 1.2f); snap(w, "15-stats", "Swipe: stats card"); }
  { PetWorld w = fresh(20, 15, STAGE_ADULT); swipe(w, -150); step(w, 1.0f); swipe(w, -150); step(w, 1.2f); snap(w, "16-settings", "Swipe again: settings"); }
  sheet("preview/zumbi-sheet.png");
  return 0;
}
