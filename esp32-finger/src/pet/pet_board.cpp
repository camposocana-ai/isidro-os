// iosayudante: the board side of the pet. Screen, touch, motion (QMI8658), clock (PCF85063 + NTP), speaker, battery,
// PWR key, and the pet task that ties them to Zumbi. Two boards (src/boards/board.h picks the pin file):
//   round146  1.46" round: SPD2010 screen + touch (QSPI / I2C), PCM5101 speaker, battery on an ADC pin, PWR key on a pin
//   amoled18  1.8" AMOLED: CO5300 screen (QSPI), CST816 touch, ES8311 speaker, AXP2101 power chip (battery + PWR key)
// The finger's command handling (usb_main.cpp, loop() on core 1) is never blocked:
// the pet runs in its own low-priority task on core 0 and only hears about commands through two counters.
#ifdef IOSAYUDANTE
#include <Arduino.h>
#include <Wire.h>
#include <WiFi.h>
#include <Preferences.h>
#include "USB.h"
#include <ESP_I2S.h>
#include <time.h>
#include <sys/time.h>
#include "esp_mac.h"
#include "esp_sntp.h"
#include "esp_heap_caps.h"
#include "driver/spi_master.h"
#include "esp_lcd_panel_io.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "../boards/board.h"
#include "zumbi.h"
#define PET_FRAME_US() micros()
#include "frame.h"
#include "pet_api.h"
#ifndef PET_LCD_CO5300
#include "spd2010_init.h"
#endif
static_assert(PET_W == PET_LCD_W && PET_H == PET_LCD_H, "the pet's screen size (build flags PET_W / PET_H) must match the board's panel");

// ------------------------------------------------------------------ talking to the rest of the firmware
static volatile uint32_t gTaps = 0, gDrags = 0;
static volatile bool gPortal = false;
static char gPortalSsid[32] = "";

void pet_boardTapped(bool drag) { if (drag) gDrags = gDrags + 1; else gTaps = gTaps + 1; }
static char gUpdCode[8] = ""; static volatile int gUpdPct = -1;
static char gBleCode[8] = ""; static volatile bool gBle = false;
void pet_setPairCode(const char* code) { strlcpy(gBleCode, code, sizeof gBleCode); }
void pet_setBle(bool linked) { gBle = linked; }
static volatile uint8_t gBleState = 0, gBlePhones = 0;
void pet_setBleInfo(int state, int phones) { gBleState = (uint8_t)state; gBlePhones = (uint8_t)(phones < 0 ? 0 : phones > 99 ? 99 : phones); }
void pet_setUpdate(const char* code, int pct) { strlcpy(gUpdCode, code, sizeof gUpdCode); gUpdPct = pct; }
static volatile uint32_t gPwrPresses = 0;
uint32_t pet_pwrPresses() { return gPwrPresses; }
void pet_setPortal(const char* ssid) { strlcpy(gPortalSsid, ssid, sizeof gPortalSsid); gPortal = true; }

// ---- settings from outside (CFG) ----
// The pet task owns the pet; another task leaves a change here and the pet task takes it at its next frame.
// Saved as "cfg" next to the pet's "save" (PetSave must stay 64 bytes). Dec 25 2026: pilotAccept and three spare bytes
// were added at the end; a board that saved the first four bytes keeps them (see where "cfg" is read).
struct PetCfg { uint8_t ver, clock24, theme, petOff, pilotAccept, spare[3]; };
static const size_t PETCFG_V1 = 4;   // bytes in the first shape of PetCfg
static PetCfg gCfg = {1, 0, 0, 0, 0, {0, 0, 0}};

// ---- Clash Pilot: may the board tap, and what the app says it is doing ----
// The two switches are read by the command task at every pointer command, so they live here and the pet's world copies them.
static volatile uint8_t gPilotAccept = 0, gPilotStop = 0, gPilotSave = 0, gPilotNudge = 0;
static volatile uint32_t gPilotSeq = 0, gPilotRefusedMs = 0, gTapsAll = 0, gPilotAppMs = 0;
static char gPilotApp[12] = "";
static volatile uint16_t gTapSettle = 3, gTapHold = 18, gTapStep = 1; static volatile bool gTapAbs = true;
int pet_pilotGate() { return !gPilotAccept ? 1 : gPilotStop ? 2 : 0; }
void pet_pilotRefused() { const uint32_t now = millis(); if (!gPilotRefusedMs || now - gPilotRefusedMs > 20000) gPilotNudge = 1; gPilotRefusedMs = now ? now : 1; }
void pet_setTapInfo(int settleMs, int holdMs, int stepMs, bool absMode) { gTapSettle = (uint16_t)settleMs; gTapHold = (uint16_t)holdMs; gTapStep = (uint16_t)stepMs; gTapAbs = absMode; }
struct CfgView { char name[16]; uint8_t lang, sound, bright, clock24, theme, pet; char listName[16]; };   // listName: the board's own name for the pet, used when name is emptied
enum { CFG_NAME = 1, CFG_LANG = 2, CFG_SOUND = 4, CFG_BRIGHT = 8, CFG_CLOCK = 16, CFG_THEME = 32, CFG_PET = 64 };
static portMUX_TYPE cfgMux = portMUX_INITIALIZER_UNLOCKED;
static CfgView cfgNow = {"", 0, 1, 80, 0, 0, 1, ""}, cfgPend; static uint8_t cfgMask = 0;
bool pet_pilot(const char* args, bool fromUsb, char* out, int n) {
  while (*args == ' ') args++;
  if (*args) {
    const char* eq = strchr(args, '='); char key[8] = "", val[16] = "";
    if (eq && eq - args < (int)sizeof key && strlen(eq + 1) < sizeof val) { memcpy(key, args, eq - args); strlcpy(val, eq + 1, sizeof val); }
    for (int i = (int)strlen(val) - 1; i >= 0 && val[i] == ' '; i--) val[i] = 0;
    if (!strcmp(key, "state")) {
      const size_t L = strlen(val); bool ok = L >= 1 && L <= 11; for (size_t i = 0; ok && i < L; i++) ok = val[i] >= 'a' && val[i] <= 'z';
      if (!ok) { snprintf(out, n, "ERR PILOT state=<1 to 11 lowercase letters>"); return false; }
      portENTER_CRITICAL(&cfgMux); strlcpy(gPilotApp, val, sizeof gPilotApp); gPilotAppMs = millis(); portEXIT_CRITICAL(&cfgMux);
    } else if (!strcmp(key, "want") && !strcmp(val, "stop")) { if (!gPilotStop) { gPilotStop = 1; gPilotSeq = gPilotSeq + 1; }
    } else if (!strcmp(key, "want") && !strcmp(val, "run")) {
      if (!fromUsb) { snprintf(out, n, "ERR PILOT want=run: press Start on the board"); return false; }
      if (gPilotStop) { gPilotStop = 0; gPilotSeq = gPilotSeq + 1; }
    } else if (!strcmp(key, "accept") && !strcmp(val, "0")) {
      if (!fromUsb) { snprintf(out, n, "ERR PILOT accept=0: USB serial only"); return false; }
      if (gPilotAccept) { gPilotAccept = 0; gPilotSave = 1; gPilotSeq = gPilotSeq + 1; }
    } else if (!strcmp(key, "accept")) { snprintf(out, n, "ERR PILOT accept: only a finger on the board accepts"); return false;
    } else { snprintf(out, n, "ERR PILOT state=<word> | want=stop | want=run"); return false; }
  }
  char app[12]; uint32_t at; portENTER_CRITICAL(&cfgMux); strlcpy(app, gPilotApp, sizeof app); at = gPilotAppMs; portEXIT_CRITICAL(&cfgMux);
  const int gate = pet_pilotGate();
  snprintf(out, n, "OK PILOT v=1 gate=%s accept=%d want=%s seq=%u taps=%u all=%u tp=%u,%u step=%u mode=%s app=%s age=%u",
           gate == 0 ? "open" : gate == 1 ? "warn" : "stop", gPilotAccept ? 1 : 0, gPilotStop ? "stop" : "run", (unsigned)gPilotSeq, (unsigned)(gTaps + gDrags), (unsigned)gTapsAll,
           (unsigned)gTapSettle, (unsigned)gTapHold, (unsigned)gTapStep, gTapAbs ? "abs" : "rel", app[0] ? app : "none", app[0] ? (unsigned)((millis() - at) / 1000) : 0u);
  return true;
}
static const char* const THEME_NAMES[THEME_N] = {"sky", "black", "ocean", "sunset", "forest", "rose"};
static const char* const LANG_NAMES[3] = {"both", "es", "en"};

static int wordIn(const char* v, const char* const* list, int n) { for (int i = 0; i < n; i++) if (!strcasecmp(v, list[i])) return i; return -1; }
static bool onOff(const char* v, uint8_t& out) {
  if (!strcmp(v, "1") || !strcasecmp(v, "on") || !strcasecmp(v, "yes")) { out = 1; return true; }
  if (!strcmp(v, "0") || !strcasecmp(v, "off") || !strcasecmp(v, "no")) { out = 0; return true; }
  return false;
}
bool pet_cfg(const char* args, char* out, int n) {
  while (*args == ' ') args++;
  CfgView v; uint8_t m;
  portENTER_CRITICAL(&cfgMux); v = cfgNow; CfgView p = cfgPend; m = cfgMask; portEXIT_CRITICAL(&cfgMux);
  auto merge = [&](const CfgView& q, uint8_t k) {   // what the settings will be once the pet task has taken q
    if (k & CFG_NAME) strlcpy(v.name, q.name[0] ? q.name : v.listName, sizeof v.name);
    if (k & CFG_LANG) v.lang = q.lang; if (k & CFG_SOUND) v.sound = q.sound; if (k & CFG_BRIGHT) v.bright = q.bright;
    if (k & CFG_CLOCK) v.clock24 = q.clock24; if (k & CFG_THEME) v.theme = q.theme; if (k & CFG_PET) v.pet = q.pet; };
  merge(p, m);
  if (*args) {
    const char* eq = strchr(args, '=');
    if (!eq) { snprintf(out, n, "ERR CFG key=value (keys: name lang sound bright clock theme pet)"); return false; }
    char key[12]; size_t kl = (size_t)(eq - args); if (kl >= sizeof key) kl = sizeof key - 1;
    memcpy(key, args, kl); key[kl] = 0; while (kl && key[kl - 1] == ' ') key[--kl] = 0;
    char val[48]; { const char* s = eq + 1; while (*s == ' ') s++; strlcpy(val, s, sizeof val); size_t l = strlen(val); while (l && val[l - 1] == ' ') val[--l] = 0; }
    CfgView q = v; uint8_t k = 0; int i;
    if (!strcasecmp(key, "name")) {   // at most 15 bytes, cut between letters (an accent is 2 bytes); "" = a name from the list again
      size_t o = 0; const char* t = val;
      while (*t) { uint8_t b0 = (uint8_t)*t; size_t len = b0 < 0x80 ? 1 : b0 >= 0xF0 ? 4 : b0 >= 0xE0 ? 3 : b0 >= 0xC0 ? 2 : 1;
        if (b0 < 0x20 || (b0 & 0xC0) == 0x80) { t++; continue; }                 // a control byte, or a middle byte on its own
        size_t have = 1; while (have < len && ((uint8_t)t[have] & 0xC0) == 0x80) have++;
        if (have < len) { t += have; continue; }                                 // a broken letter
        if (o + len >= sizeof q.name) break;
        memcpy(q.name + o, t, len); o += len; t += len; }
      q.name[o] = 0; k = CFG_NAME;
    }
    else if (!strcasecmp(key, "lang")) { if ((i = wordIn(val, LANG_NAMES, 3)) < 0) { snprintf(out, n, "ERR CFG lang=both|es|en"); return false; } q.lang = (uint8_t)i; k = CFG_LANG; }
    else if (!strcasecmp(key, "sound")) { if (!onOff(val, q.sound)) { snprintf(out, n, "ERR CFG sound=1|0"); return false; } k = CFG_SOUND; }
    else if (!strcasecmp(key, "bright")) { i = atoi(val); if (i < 10 || i > 100) { snprintf(out, n, "ERR CFG bright=10..100"); return false; } q.bright = (uint8_t)i; k = CFG_BRIGHT; }
    else if (!strcasecmp(key, "clock")) { if (strcmp(val, "12") && strcmp(val, "24")) { snprintf(out, n, "ERR CFG clock=12|24"); return false; } q.clock24 = val[0] == '2'; k = CFG_CLOCK; }
    else if (!strcasecmp(key, "theme")) { if ((i = wordIn(val, THEME_NAMES, THEME_N)) < 0) { snprintf(out, n, "ERR CFG theme=sky|black|ocean|sunset|forest|rose"); return false; } q.theme = (uint8_t)i; k = CFG_THEME; }
    else if (!strcasecmp(key, "pet")) { if (!onOff(val, q.pet)) { snprintf(out, n, "ERR CFG pet=1|0"); return false; } k = CFG_PET; }
    else { snprintf(out, n, "ERR CFG unknown key '%s' (keys: name lang sound bright clock theme pet)", key); return false; }
    portENTER_CRITICAL(&cfgMux);
    if (k & CFG_NAME) strlcpy(cfgPend.name, q.name, sizeof cfgPend.name);
    if (k & CFG_LANG) cfgPend.lang = q.lang; if (k & CFG_SOUND) cfgPend.sound = q.sound; if (k & CFG_BRIGHT) cfgPend.bright = q.bright;
    if (k & CFG_CLOCK) cfgPend.clock24 = q.clock24; if (k & CFG_THEME) cfgPend.theme = q.theme; if (k & CFG_PET) cfgPend.pet = q.pet;
    cfgMask |= k; portEXIT_CRITICAL(&cfgMux);
    merge(q, k);
  }
  char themes[64] = ""; for (int i = 0; i < THEME_N; i++) { if (i) strlcat(themes, ",", sizeof themes); strlcat(themes, THEME_NAMES[i], sizeof themes); }
  snprintf(out, n, "OK CFG lang=%s sound=%d bright=%d clock=%d theme=%s pet=%d themes=%s os=" IOSAYUDANTE_VERSION " name=%s",
           LANG_NAMES[v.lang % 3], v.sound ? 1 : 0, v.bright, v.clock24 ? 24 : 12, THEME_NAMES[v.theme % THEME_N], v.pet ? 1 : 0, themes, v.name);
  return true;
}

void pet_setupSsid(char* out, int n) { uint8_t m[6]; esp_read_mac(m, ESP_MAC_WIFI_STA); snprintf(out, n, "iosayudante-%02X%02X", m[4], m[5]); }
void pet_macString(char* out, int n) { uint8_t m[6]; esp_read_mac(m, ESP_MAC_WIFI_STA); snprintf(out, n, "%02x:%02x:%02x:%02x:%02x:%02x", m[0], m[1], m[2], m[3], m[4], m[5]); }

// what the board sees, for the PET? command (bring-up of a new board: is every chip there, does touch line up)
static struct { char i2c[40]; bool lcd; int tx, ty; bool tdown; uint32_t touches; float ax, ay, az; uint8_t pmu0, pmu1, pmuIrq, pct; bool key; uint32_t frames; uint16_t ms, drawMs, sendMs, rows, cols; bool snd; uint32_t usCopy, usLive, b[4]; } dbg;
// the slowest of the frames drawn since the last PET? (its whole time, and its draw and send parts), the background's
// own time (last one, slowest one, how many were drawn) and the slowest page picture made for the swipes
static struct { uint16_t ms, draw, send; uint32_t bgUs, bgMax, bgN; uint16_t shot; uint8_t page, mode, stage; bool screen; } slow;
static struct { uint32_t n, sum, max; } sl;   // frames drawn while a page swipe was moving: how many, total ms, slowest
static uint32_t snapShots();
void pet_debug(char* out, int n) {
  int k = snprintf(out, n, "OK PET %s %dx%d lcd=%d i2c=%s touch=%d,%d,%d n=%u imu=%.2f,%.2f,%.2f pmu=%02x,%02x irq=%02x bat=%d key=%d snd=%d frames=%u ms=%u draw=%u send=%u rows=%u copy=%uus live=%uus bench=%u,%u,%u,%u",
           PET_BOARD_NAME, PET_LCD_W, PET_LCD_H, dbg.lcd, dbg.i2c, dbg.tx, dbg.ty, dbg.tdown, (unsigned)dbg.touches, dbg.ax, dbg.ay, dbg.az,
           dbg.pmu0, dbg.pmu1, dbg.pmuIrq, dbg.pct, dbg.key, dbg.snd, (unsigned)dbg.frames, dbg.ms, dbg.drawMs, dbg.sendMs, dbg.rows, (unsigned)dbg.usCopy, (unsigned)dbg.usLive, (unsigned)dbg.b[0], (unsigned)dbg.b[1], (unsigned)dbg.b[2], (unsigned)dbg.b[3]);
  uint32_t sd, sf; pet_spriteStats(sd, sf);
  if (k > 0 && k < n) k += snprintf(out + k, n - k, " slide=%u,%u,%u shots=%u cols=%u spr=%u,%u", (unsigned)sl.n, (unsigned)(sl.n ? sl.sum / sl.n : 0), (unsigned)sl.max, (unsigned)snapShots(), dbg.cols, (unsigned)sd, (unsigned)sf);
  // slow=<ms>,<draw>,<send>: the slowest frame since the last PET?; bg=<last>,<slowest>us x<how many>: the background
  // being redrawn (a button press, the minute changing); shot=<ms>: the slowest page picture; then where the pet is
  if (k > 0 && k < n) k += snprintf(out + k, n - k, " slow=%u,%u,%u bg=%u,%uus x%u shot=%u page=%u mode=%u stage=%u screen=%d",
                               slow.ms, slow.draw, slow.send, (unsigned)slow.bgUs, (unsigned)slow.bgMax, (unsigned)slow.bgN, slow.shot, slow.page, slow.mode, slow.stage, slow.screen);
  // big memory (where the pictures live): free, the largest free piece, and how many pictures had to give theirs back
  if (k > 0 && k < n) snprintf(out + k, n - k, " big=%uK,%uK,%u", (unsigned)(heap_caps_get_free_size(MALLOC_CAP_SPIRAM) / 1024),
                               (unsigned)(heap_caps_get_largest_free_block(MALLOC_CAP_SPIRAM) / 1024), (unsigned)pet_spriteFreed());
  slow.ms = slow.draw = slow.send = 0; slow.bgMax = 0; slow.bgN = 0; slow.shot = 0;
}

// ------------------------------------------------------------------ I2C helpers (the pet task and the touch task use the bus)
static SemaphoreHandle_t i2cMux = nullptr;
struct I2cHold { I2cHold() { if (!i2cMux) i2cMux = xSemaphoreCreateRecursiveMutex(); xSemaphoreTakeRecursive(i2cMux, portMAX_DELAY); } ~I2cHold() { xSemaphoreGiveRecursive(i2cMux); } };
static bool i2cWrite(uint8_t addr, uint8_t reg, const uint8_t* d, int n) { I2cHold hold;
  Wire.beginTransmission(addr); Wire.write(reg); for (int i = 0; i < n; i++) Wire.write(d[i]); return Wire.endTransmission() == 0; }
static bool i2cRead(uint8_t addr, uint8_t reg, uint8_t* d, int n) { I2cHold hold;
  Wire.beginTransmission(addr); Wire.write(reg); if (Wire.endTransmission(false) != 0) return false;
  if (Wire.requestFrom((int)addr, n) != n) return false;
  for (int i = 0; i < n; i++) d[i] = Wire.read();
  return true; }
#ifndef PET_TP_CST816
static bool i2cWrite16(uint8_t addr, uint16_t reg, const uint8_t* d, int n) { I2cHold hold;   // touch controller: 16-bit registers
  Wire.beginTransmission(addr); Wire.write(reg >> 8); Wire.write(reg & 255); for (int i = 0; i < n; i++) Wire.write(d[i]); return Wire.endTransmission() == 0; }
static bool i2cRead16(uint8_t addr, uint16_t reg, uint8_t* d, int n) { I2cHold hold;
  Wire.beginTransmission(addr); Wire.write(reg >> 8); Wire.write(reg & 255); if (Wire.endTransmission() != 0) return false;
  int got = Wire.requestFrom((int)addr, n); for (int i = 0; i < got; i++) d[i] = Wire.read(); return got == n; }
#endif

// TCA9554 expander: only the reset lines (and on the AMOLED board the panel power and SD select) are outputs
static uint8_t exioOut = 0xFF;
static void exioInit() { uint8_t cfg = 0xFF & ~PET_EXIO_OUTPUTS; i2cWrite(PET_EXIO_ADDR, 0x01, &exioOut, 1); i2cWrite(PET_EXIO_ADDR, 0x03, &cfg, 1); }
static void exioSet(int pin, bool hi) { if (hi) exioOut |= 1 << (pin - 1); else exioOut &= ~(1 << (pin - 1)); i2cWrite(PET_EXIO_ADDR, 0x01, &exioOut, 1); }

// ------------------------------------------------------------------ screen
static esp_lcd_panel_io_handle_t lcdIo = nullptr;
static const int STRIP_ROWS = 16;
static uint16_t* strip[2] = {nullptr, nullptr};
static SemaphoreHandle_t stripDone = nullptr, teSem = nullptr;
static uint32_t stripsSent = 0, stripsDone = 0;
static bool lcdOk = false;

static bool IRAM_ATTR onColorDone(esp_lcd_panel_io_handle_t, esp_lcd_panel_io_event_data_t*, void*) {
  BaseType_t hp = pdFALSE; xSemaphoreGiveFromISR(stripDone, &hp); return hp == pdTRUE; }
static void IRAM_ATTR onTe() { BaseType_t hp = pdFALSE; xSemaphoreGiveFromISR(teSem, &hp); if (hp) portYIELD_FROM_ISR(); }

static void lcdCmd(uint8_t cmd, const uint8_t* d, int n) { esp_lcd_panel_io_tx_param(lcdIo, (0x02 << 24) | (cmd << 8), d, n); }

static bool lcdInit() {
#ifdef PET_LCD_CO5300
  exioSet(PET_LCD_RST_EXIO, false); delay(30); exioSet(PET_LCD_RST_EXIO, true); delay(150);
#else
  exioSet(PET_LCD_RST_EXIO, false); delay(30); exioSet(PET_LCD_RST_EXIO, true); delay(60);
#endif
  spi_bus_config_t bus = {};
  bus.data0_io_num = (gpio_num_t)PET_LCD_D0; bus.data1_io_num = (gpio_num_t)PET_LCD_D1; bus.sclk_io_num = (gpio_num_t)PET_LCD_SCK;
  bus.data2_io_num = (gpio_num_t)PET_LCD_D2; bus.data3_io_num = (gpio_num_t)PET_LCD_D3;
  bus.data4_io_num = (gpio_num_t)-1; bus.data5_io_num = (gpio_num_t)-1; bus.data6_io_num = (gpio_num_t)-1; bus.data7_io_num = (gpio_num_t)-1;
  bus.max_transfer_sz = PET_LCD_W * STRIP_ROWS * 2 + 64; bus.flags = SPICOMMON_BUSFLAG_MASTER;
  if (spi_bus_initialize(SPI2_HOST, &bus, SPI_DMA_CH_AUTO) != ESP_OK) return false;
  esp_lcd_panel_io_spi_config_t io = {};
  io.cs_gpio_num = (gpio_num_t)PET_LCD_CS; io.dc_gpio_num = (gpio_num_t)-1; io.spi_mode = PET_LCD_SPI_MODE; io.pclk_hz = PET_LCD_SPI_HZ; io.trans_queue_depth = 4;
  io.on_color_trans_done = onColorDone; io.user_ctx = nullptr; io.lcd_cmd_bits = 32; io.lcd_param_bits = 8; io.flags.quad_mode = 1;
  if (esp_lcd_new_panel_io_spi((esp_lcd_spi_bus_handle_t)SPI2_HOST, &io, &lcdIo) != ESP_OK) return false;
#ifdef PET_LCD_CO5300
  // start-up values from Waveshare's example for this panel (esp-idf 13_display_colorbar), brightness held at 0
  { uint8_t d = 0x00; lcdCmd(0xFE, &d, 1); }                            // user command page
  { uint8_t d = 0x80; lcdCmd(0xC4, &d, 1); }                            // pixel writes over 4 data lines
  { uint8_t d = 0x55; lcdCmd(0x3A, &d, 1); }                            // 16-bit pixels
  { uint8_t d = 0x00; lcdCmd(0x35, &d, 1); }                            // tearing-effect signal on (no pin for it here)
  { uint8_t d = 0x20; lcdCmd(0x53, &d, 1); }                            // brightness control on
  { uint8_t d = 0x00; lcdCmd(0x51, &d, 1); }                            // dark until the first frame is in
  { uint8_t d = 0xFF; lcdCmd(0x63, &d, 1); }                            // high-brightness mode value (not switched on)
  lcdCmd(0x11, nullptr, 0); delay(120);                                 // sleep out
  return true;
#else
  lcdCmd(0x01, nullptr, 0); delay(20);                                  // software reset
  { uint8_t d[3] = {0x20, 0x10, 0x00}; lcdCmd(0xFF, d, 3); }            // user command page
  { uint8_t d = 0x00; lcdCmd(0x36, &d, 1); }                            // MADCTL: RGB, no mirror
  { uint8_t d = 0x55; lcdCmd(0x3A, &d, 1); }                            // 16-bit pixels
  for (size_t i = 0; i < sizeof(SPD2010_INIT);) {                       // vendor sequence (ends with sleep-out)
    uint8_t cmd = SPD2010_INIT[i], n = SPD2010_INIT[i + 1], dl = SPD2010_INIT[i + 2];
    lcdCmd(cmd, n ? &SPD2010_INIT[i + 3] : nullptr, n); if (dl) delay(dl); i += 3 + n;
  }
  { uint8_t d = 0x00; lcdCmd(0x35, &d, 1); }                            // tearing-effect line on (v-blank)
  return true;
#endif
}
static void lcdOn(bool on) { lcdCmd(on ? 0x29 : 0x28, nullptr, 0); }

// send the box [x0, x1) x [y0, y1) of a 32-bit frame to the panel, converting to dithered RGB565 strip by strip while
// the previous strip is still on the wire (two internal DMA strips). A narrow box goes in taller strips.
static void slideStrip(uint16_t* dst, int y, int rows);
// fb null: a page-swipe frame, whose rows come ready-made from the page pictures (frame.h slideRows)
static void lcdFlush(const uint32_t* fb, int x0, int y0, int x1, int y1) {
  if (!lcdOk || y1 <= y0 || x1 <= x0) return;
#ifdef PET_LCD_CO5300
  y0 &= ~1; y1 = (y1 + 1) & ~1; if (y1 > PET_LCD_H) y1 = PET_LCD_H;   // this panel takes windows that start and end on even rows
  x0 &= ~3; x1 = (x1 + 3) & ~3; if (x1 > PET_LCD_W) x1 = PET_LCD_W;   // and even columns; fours keep the dither pattern in step
  if (!fb) { x0 = 0; x1 = PET_LCD_W; }
#else
  x0 = 0; x1 = PET_LCD_W;   // the round panel has only been driven with full-width windows
#endif
  const int wd = x1 - x0;
  int step = fb ? (PET_LCD_W * STRIP_ROWS / wd) & ~1 : STRIP_ROWS; if (step > 64) step = 64;
  for (int y = y0; y < y1; y += step) {
    int rows = min(step, y1 - y);
    uint32_t k = stripsSent;
    while (stripsDone + 1 < k) { if (xSemaphoreTake(stripDone, pdMS_TO_TICKS(100)) == pdTRUE) stripsDone++; else stripsDone = k - 1; }   // the strip used 2 ago is done
    uint16_t* s = strip[k & 1];
    if (fb) to565s(fb + y * PET_LCD_W + x0, PET_LCD_W, s, wd, y, rows, true); else slideStrip(s, y, rows);
    const int cx0 = PET_LCD_X_GAP + x0, cx1 = PET_LCD_X_GAP + x1 - 1;
    uint8_t ca[4] = {(uint8_t)(cx0 >> 8), (uint8_t)(cx0 & 255), (uint8_t)(cx1 >> 8), (uint8_t)(cx1 & 255)};
    uint8_t ra[4] = {(uint8_t)(y >> 8), (uint8_t)(y & 255), (uint8_t)((y + rows - 1) >> 8), (uint8_t)((y + rows - 1) & 255)};
    lcdCmd(0x2A, ca, 4); lcdCmd(0x2B, ra, 4);
    esp_lcd_panel_io_tx_color(lcdIo, (0x32 << 24) | (0x2C << 8), s, wd * rows * 2);
    stripsSent++;
  }
}

static uint8_t blNow = 0;
#ifdef PET_LCD_CO5300
// AMOLED: no backlight. Brightness is a panel command, and at 0 the panel is switched off (truly black, no power).
static bool panelOn = false, panelReady = false;   // ready = the first frame is in the panel's memory
static void backlight(float pct) {   // 0..100, perceptual curve
  pct = clampf(pct, 0, 100); uint8_t v = (uint8_t)(pct * pct / 10000.0f * 255.0f + 0.5f);
  if (pct > 0 && v < 3) v = 3;
  if (lcdIo) { lcdCmd(0x51, &v, 1); bool want = v > 0 && panelReady; if (want != panelOn) { lcdOn(want); panelOn = want; } }
  blNow = (uint8_t)pct;
}
#else
static void backlight(float pct) {   // 0..100, perceptual curve
  pct = clampf(pct, 0, 100); uint32_t duty = (uint32_t)(pct * pct / 10000.0f * 1023.0f + 0.5f);
  if (pct > 0 && duty < 3) duty = 3;
  ledcWrite(PET_LCD_BL, duty); blNow = (uint8_t)pct;
}
#endif

// ------------------------------------------------------------------ touch
#ifdef PET_TP_CST816
// CST816: one finger. Registers 0x01..0x06 = gesture, fingers, x high (low 4 bits), x low, y high, y low.
static void tpStart() { uint8_t one = 1; for (int i = 0; i < 5 && !i2cWrite(PET_TP_ADDR, 0xFE, &one, 1); i++) delay(20); }   // stay awake: it stops answering when it sleeps
static bool tpRead(int& x, int& y) {   // true while a finger is on the glass
  uint8_t d[6]; if (!i2cRead(PET_TP_ADDR, 0x01, d, 6)) return false;
  if ((d[1] & 0x0F) == 0) return false;
  x = ((d[2] & 0x0F) << 8) | d[3]; y = ((d[4] & 0x0F) << 8) | d[5];
  return x < PET_LCD_W && y < PET_LCD_H;
}
#else
// SPD2010 touch protocol, per Waveshare's demo
static void tpStart() {}
static void tpCmd(uint16_t reg, uint8_t a, uint8_t b) { uint8_t d[2] = {a, b}; i2cWrite16(PET_TP_ADDR, reg, d, 2); delayMicroseconds(200); }
static bool tpRead(int& x, int& y) {   // true while a finger is on the glass
  uint8_t st[4] = {0};
  if (!i2cRead16(PET_TP_ADDR, 0x2000, st, 4)) return false;
  bool ptExist = st[0] & 1, gesture = st[0] & 2, aux = st[0] & 8;
  bool inBios = st[1] & 0x40, inCpu = st[1] & 0x20, cpuRun = st[1] & 0x08; uint16_t len = st[3] << 8 | st[2];
  if (inBios) { tpCmd(0x0200, 0x01, 0x00); tpCmd(0x0400, 0x01, 0x00); return false; }
  if (inCpu) { tpCmd(0x5000, 0x00, 0x00); tpCmd(0x4600, 0x00, 0x00); tpCmd(0x0200, 0x01, 0x00); return false; }
  if (cpuRun && len == 0) { tpCmd(0x0200, 0x01, 0x00); return false; }
  bool got = false;
  if (ptExist || gesture) {
    uint8_t d[64] = {0}; if (len > sizeof d) len = sizeof d;
    if (len >= 10 && i2cRead16(PET_TP_ADDR, 0x0003, d, len) && d[4] <= 0x0A && ptExist) {
      x = ((d[7] & 0xF0) << 4) | d[5]; y = ((d[7] & 0x0F) << 8) | d[6]; got = d[8] != 0;
    }
    for (int guard = 0; guard < 4; guard++) {   // finish the packet
      uint8_t h[8] = {0}; if (!i2cRead16(PET_TP_ADDR, 0xFC02, h, 8)) break;
      if (h[5] == 0x82) { tpCmd(0x0200, 0x01, 0x00); break; }
      if (h[5] == 0x00) { uint16_t nl = h[2] | h[3] << 8; uint8_t r[32]; if (nl > sizeof r) nl = sizeof r; if (nl) i2cRead16(PET_TP_ADDR, 0x0003, r, nl); continue; }
      break;
    }
  } else if (cpuRun && aux) tpCmd(0x0200, 0x01, 0x00);
  return got;
}
#endif

// ------------------------------------------------------------------ motion sensor (QMI8658)
static bool imuOk = false; static float lpX = 0, lpY = 0, lpZ = 1, shakeLvl = 0;
static void imuInit() {
  uint8_t who = 0; if (!i2cRead(PET_IMU_ADDR, 0x00, &who, 1) || who != 0x05) return;
  uint8_t c1 = 0x40, c2 = 0x15, c7 = 0x01;          // auto-increment; accel +-4 g ~235 Hz; accel only
  i2cWrite(PET_IMU_ADDR, 0x02, &c1, 1); i2cWrite(PET_IMU_ADDR, 0x03, &c2, 1); i2cWrite(PET_IMU_ADDR, 0x08, &c7, 1);
  imuOk = true;
}
static void imuRead(float& sx, float& sy, float& shake) {
  sx = sy = 0; shake = 0; if (!imuOk) return;
  uint8_t d[6]; if (!i2cRead(PET_IMU_ADDR, 0x35, d, 6)) return;
  float ax = (int16_t)(d[0] | d[1] << 8) / 8192.0f, ay = (int16_t)(d[2] | d[3] << 8) / 8192.0f, az = (int16_t)(d[4] | d[5] << 8) / 8192.0f;
  float dev = sqrtf((ax - lpX) * (ax - lpX) + (ay - lpY) * (ay - lpY) + (az - lpZ) * (az - lpZ));
  lpX += (ax - lpX) * 0.12f; lpY += (ay - lpY) * 0.12f; lpZ += (az - lpZ) * 0.12f;
  dbg.ax = lpX; dbg.ay = lpY; dbg.az = lpZ;
  shakeLvl = fmaxf(dev, shakeLvl * 0.85f); shake = shakeLvl;
#if PET_IMU_SWAP_XY
  sx = PET_IMU_X_SIGN * lpY; sy = PET_IMU_Y_SIGN * lpX;
#else
  sx = PET_IMU_X_SIGN * lpX; sy = PET_IMU_Y_SIGN * lpY;
#endif
}

// ------------------------------------------------------------------ clock (PCF85063 keeps UTC; NTP sets it)
static uint8_t bcd(uint8_t v) { return (v / 10) << 4 | (v % 10); }
static uint8_t unbcd(uint8_t v) { return (v >> 4) * 10 + (v & 15); }
static bool rtcLoad() {
  uint8_t d[7]; if (!i2cRead(PET_RTC_ADDR, 0x04, d, 7)) return false;
  if (d[0] & 0x80) return false;                        // oscillator stopped: time not kept
  struct tm t = {}; t.tm_sec = unbcd(d[0] & 0x7F); t.tm_min = unbcd(d[1] & 0x7F); t.tm_hour = unbcd(d[2] & 0x3F);
  t.tm_mday = unbcd(d[3] & 0x3F); t.tm_mon = unbcd(d[5] & 0x1F) - 1; t.tm_year = unbcd(d[6]) + 100;
  if (t.tm_year < 125) return false;                   // before 2025: never set
  setenv("TZ", "UTC0", 1); tzset(); time_t s = mktime(&t); setenv("TZ", PET_TZ, 1); tzset();
  struct timeval tv = {s, 0}; settimeofday(&tv, nullptr); return true;
}
static void rtcSave() {
  time_t now = time(nullptr); struct tm t; gmtime_r(&now, &t);
  uint8_t d[7] = {bcd(t.tm_sec), bcd(t.tm_min), bcd(t.tm_hour), bcd(t.tm_mday), (uint8_t)t.tm_wday, bcd(t.tm_mon + 1), bcd(t.tm_year % 100)};
  i2cWrite(PET_RTC_ADDR, 0x04, d, 7);
}
static bool clockValid() { return time(nullptr) > 1735689600; }   // after 2025-01-01

// ------------------------------------------------------------------ power chip (AXP2101): battery, charger, PWR key
#ifdef PET_PMU_AXP2101
static bool pmuOk = false, pmuVbus = true, pmuKeyDown = false, pmuPendingUp = false;
static void pmuInit() {
  uint8_t id = 0; if (!i2cRead(PET_PMU_ADDR, 0x03, &id, 1)) return;
  uint8_t en = 0; i2cRead(PET_PMU_ADDR, 0x41, &en, 1); en |= 0x03; i2cWrite(PET_PMU_ADDR, 0x41, &en, 1);   // flag the PWR key going down and up
  uint8_t clr = 0xFF; i2cWrite(PET_PMU_ADDR, 0x49, &clr, 1);
  pmuOk = true;
}
// true while the PWR key is held. The chip latches "went down" (bit 1) and "came up" (bit 0) until they are cleared.
static bool pmuKey() {
  if (!pmuOk) return false;
  if (pmuPendingUp) { pmuPendingUp = false; pmuKeyDown = false; return false; }
  uint8_t st = 0; if (!i2cRead(PET_PMU_ADDR, 0x49, &st, 1)) return pmuKeyDown;
  if (st) { i2cWrite(PET_PMU_ADDR, 0x49, &st, 1); dbg.pmuIrq |= st; }   // writing a 1 clears that flag
  bool down = st & 0x02, up = st & 0x01;
  if (down && up) { if (pmuKeyDown) pmuKeyDown = false; else { pmuKeyDown = true; pmuPendingUp = true; } }   // a press shorter than one frame
  else if (down) pmuKeyDown = true;
  else if (up) pmuKeyDown = false;
  return pmuKeyDown;
}
static void pmuBattery(float& level, bool& charging, bool linked) {   // level 0..1, or -1 with no battery
  uint8_t s[2] = {0, 0}, pct = 0;
  if (!pmuOk || !i2cRead(PET_PMU_ADDR, 0x00, s, 2)) { level = -1; charging = linked; return; }
  dbg.pmu0 = s[0]; dbg.pmu1 = s[1];
  pmuVbus = s[0] & 0x20;
  if ((s[0] & 0x08) && i2cRead(PET_PMU_ADDR, 0xA4, &pct, 1) && pct <= 100) { level = pct / 100.0f; charging = ((s[1] >> 5) & 3) == 1; dbg.pct = pct; }
  else { level = -1; charging = linked; dbg.pct = 255; }
}
static void pmuPowerOff() { uint8_t v = 0; if (i2cRead(PET_PMU_ADDR, 0x10, &v, 1)) { v |= 0x01; i2cWrite(PET_PMU_ADDR, 0x10, &v, 1); } }
#endif

// ------------------------------------------------------------------ sound: short synthesized chirps, no samples
static QueueHandle_t sfxQ = nullptr; static I2SClass i2s; static volatile bool soundOn = true;
struct Tone { uint16_t f0, f1, ms; uint8_t vol; };
#ifdef PET_AUDIO_ES8311
// The codec wants both channels: the same sample twice. Its start-up is the 16 kHz / 4.096 MHz row of Espressif's
// es8311 driver (clock from the MCLK pin, 16-bit, slave), written as plain register values.
static void sndWrite(const int16_t* mono, int n) { static int16_t st[512]; for (int i = 0; i < n; i++) st[2 * i] = st[2 * i + 1] = mono[i]; i2s.write((uint8_t*)st, n * 4); }
static bool es8311Init() {
  static const uint8_t seq[][2] = {{0x00, 0x1F}, {0x00, 0x00}, {0x00, 0x80}, {0x01, 0x3F}, {0x02, 0x00}, {0x03, 0x10}, {0x04, 0x10}, {0x05, 0x00},
    {0x06, 0x03}, {0x07, 0x00}, {0x08, 0xFF}, {0x09, 0x0C}, {0x0A, 0x0C}, {0x0D, 0x01}, {0x0E, 0x02}, {0x12, 0x00}, {0x13, 0x10}, {0x1C, 0x6A},
    {0x37, 0x08}, {0x32, PET_ES8311_VOL}};
  for (auto& r : seq) { if (!i2cWrite(PET_ES8311_ADDR, r[0], &r[1], 1)) return false; if (r[0] == 0x00) delay(20); }
  return true;
}
#else
static void sndWrite(const int16_t* mono, int n) { i2s.write((uint8_t*)mono, n * 2); }
#endif
static void playTones(const Tone* t, int n) {
  static int16_t buf[256]; float ph = 0;
  for (int i = 0; i < n; i++) {
    int total = PET_AUDIO_RATE * t[i].ms / 1000; int k = 0;
    while (k < total) {
      int m = min(256, total - k);
      for (int j = 0; j < m; j++, k++) {
        float u = (float)k / total, f = t[i].f0 + (t[i].f1 - t[i].f0) * u;
        float env = fminf(1, k / (PET_AUDIO_RATE * 0.004f)) * fminf(1, (total - k) / (PET_AUDIO_RATE * 0.012f));
        ph += f / PET_AUDIO_RATE; if (ph > 1) ph -= 1;
        float s = sinf(ph * 6.2831853f) + 0.18f * sinf(ph * 12.566371f);   // a soft, bird-like tone
        buf[j] = (int16_t)(s * env * t[i].vol * 40);
      }
      sndWrite(buf, m);
    }
  }
  memset(buf, 0, sizeof buf); for (int i = 0; i < 6; i++) sndWrite(buf, 256);   // quiet tail
}
static void audioTask(void*) {
  for (;;) {
    uint8_t id; if (xQueueReceive(sfxQ, &id, portMAX_DELAY) != pdTRUE || !soundOn) continue;
#ifdef PET_AMP_EN
    digitalWrite(PET_AMP_EN, HIGH); vTaskDelay(pdMS_TO_TICKS(12));   // the amplifier is on only while a sound plays
#endif
    switch (id) {
      case SFX_CHIRP: { Tone t[] = {{2300, 3400, 55, 120}, {0, 0, 30, 0}, {2600, 3900, 70, 140}}; playTones(t, 3); break; }
      case SFX_HAPPY: { Tone t[] = {{1800, 1900, 70, 110}, {2300, 2400, 70, 120}, {2900, 3300, 110, 130}}; playTones(t, 3); break; }
      case SFX_SIP:   { Tone t[] = {{1400, 1800, 30, 70}, {0, 0, 50, 0}, {1400, 1800, 30, 70}, {0, 0, 50, 0}, {1500, 1900, 30, 70}}; playTones(t, 5); break; }
      case SFX_POP:   { Tone t[] = {{900, 1700, 35, 140}}; playTones(t, 1); break; }
      case SFX_START: { Tone t[] = {{1300, 1300, 80, 110}, {1700, 1700, 80, 110}, {2200, 2600, 140, 130}}; playTones(t, 3); break; }
      case SFX_WIN:   { Tone t[] = {{1500, 1500, 90, 120}, {1900, 1900, 90, 120}, {2250, 2250, 90, 120}, {3000, 3300, 220, 140}}; playTones(t, 4); break; }
      case SFX_SLEEP: { Tone t[] = {{1500, 1100, 200, 70}, {1200, 800, 260, 50}}; playTones(t, 2); break; }
      case SFX_WAKE:  { Tone t[] = {{1000, 1500, 150, 70}, {1600, 2400, 160, 100}}; playTones(t, 2); break; }
      case SFX_HATCH: { Tone t[] = {{1200, 1200, 60, 100}, {1600, 1600, 60, 110}, {2000, 2000, 60, 120}, {2600, 2600, 60, 130}, {3200, 3800, 200, 140}}; playTones(t, 5); break; }
      case SFX_LEVEL: { Tone t[] = {{1600, 1600, 100, 120}, {2000, 2000, 100, 120}, {2400, 2400, 100, 120}, {3200, 3200, 260, 130}}; playTones(t, 4); break; }
      case SFX_CLICK: { Tone t[] = {{2600, 2400, 12, 80}}; playTones(t, 1); break; }
      case SFX_DIZZY: { Tone t[] = {{1400, 900, 120, 90}, {1300, 1800, 120, 90}, {1400, 900, 120, 90}}; playTones(t, 3); break; }
      default: break;
    }
#ifdef PET_AMP_EN
    if (!uxQueueMessagesWaiting(sfxQ)) { vTaskDelay(pdMS_TO_TICKS(60)); digitalWrite(PET_AMP_EN, LOW); }
#endif
  }
}

// ------------------------------------------------------------------ the pet task
static PetWorld W; static Preferences petPrefs;
static FramePipe framePipe;
static void slideStrip(uint16_t* dst, int y, int rows) { framePipe.slideRows(dst, y, rows); }

static void saveNow() {
#ifdef PET_BENCH
  return;
#endif
  if (clockValid()) W.s.lastEpoch = (uint32_t)time(nullptr);
  petPrefs.putBytes("save", &W.s, sizeof W.s);
}

// Touch has its own small task: read about 120 times a second and queued (Isidro OS, Dec 23 2026, Isidro: "smooth
// touch"). Before, the pet task read it once per drawn frame; a frame can take 150 ms, so a quick tap could fall
// between two reads and a swipe had a handful of points. The pet task empties the queue before each frame.
struct TouchEv { uint8_t phase; int16_t x, y; };   // 0 down, 1 move, 2 up
static QueueHandle_t touchQ = nullptr;
static volatile uint32_t demoAt = 0;               // PETSW: a scripted swipe there and back, to time swipe frames
void pet_demoSwipe() { sl.n = sl.sum = sl.max = 0; demoAt = millis() | 1; }
// PETTAP / PETDRAG: a finger that is not there, in screen pixels. It goes through the same queue as the glass, so a
// page or a button can be driven and timed from the Mac (the chat that writes this firmware cannot see the screen).
static volatile uint32_t scrAt = 0; static volatile int16_t scrP[4]; static volatile uint16_t scrMs = 0;
void pet_demoTouch(int x1, int y1, int x2, int y2, int ms) {
  auto cl = [](int v, int hi) { return (int16_t)(v < 0 ? 0 : v >= hi ? hi - 1 : v); };
  scrP[0] = cl(x1, PET_LCD_W); scrP[1] = cl(y1, PET_LCD_H); scrP[2] = cl(x2, PET_LCD_W); scrP[3] = cl(y2, PET_LCD_H);
  scrMs = (uint16_t)(ms < 40 ? 40 : ms > 3000 ? 3000 : ms); scrAt = millis() | 1;
}
static uint32_t snapShots() { return framePipe.shots; }
static void touchTask(void*) {
  bool downNow = false; int lx = 0, ly = 0, miss = 0;
  for (;;) {
    int x = 0, y = 0; bool down = tpRead(x, y);
    uint32_t d = demoAt;
    if (!down && d) {   // 0 to 0.6 s: drag left; 1.5 to 2.1 s: drag back
      uint32_t e = millis() - d;
      if (e < 600) { down = true; x = (int)(PET_LCD_W * 0.8f - PET_LCD_W * 0.6f * e / 600); y = PET_LCD_H / 2; }
      else if (e >= 1500 && e < 2100) { down = true; x = (int)(PET_LCD_W * 0.2f + PET_LCD_W * 0.6f * (e - 1500) / 600); y = PET_LCD_H / 2; }
      else if (e > 3500) demoAt = 0;
    }
    if (!down && scrAt) {   // the last 30 ms rest on the end point, so the finger lifts exactly there
      uint32_t e = millis() - scrAt; const int run = scrMs > 60 ? scrMs - 30 : scrMs;
      if (e < scrMs) { float u = e >= (uint32_t)run ? 1.0f : (float)e / run; down = true;
        x = scrP[0] + (int)lroundf((scrP[2] - scrP[0]) * u); y = scrP[1] + (int)lroundf((scrP[3] - scrP[1]) * u); }
      else scrAt = 0;
    }
    if (down) {
      miss = 0;
      if (!downNow || x != lx || y != ly) { TouchEv ev{(uint8_t)(downNow ? 1 : 0), (int16_t)x, (int16_t)y}; xQueueSend(touchQ, &ev, downNow ? 0 : pdMS_TO_TICKS(200)); }
      downNow = true; lx = x; ly = y;
    } else if (downNow && ++miss >= 2) { downNow = false; TouchEv ev{2, (int16_t)lx, (int16_t)ly}; xQueueSend(touchQ, &ev, pdMS_TO_TICKS(200)); }
    vTaskDelay(pdMS_TO_TICKS(8));
  }
}

static void petTask(void*) {
  Wire.begin(PET_I2C_SDA, PET_I2C_SCL, PET_I2C_HZ);
  exioInit();
  exioSet(PET_TP_RST_EXIO, false); delay(20); exioSet(PET_TP_RST_EXIO, true); delay(50);
  tpStart();
  { static const uint8_t known[] = {0x15, 0x18, 0x20, 0x34, 0x38, 0x51, 0x53, 0x6A, 0x6B}; int o = 0;   // who is on the bus (PET?)
    for (uint8_t a : known) { Wire.beginTransmission(a); if (Wire.endTransmission() == 0 && o < (int)sizeof(dbg.i2c) - 4) o += snprintf(dbg.i2c + o, sizeof(dbg.i2c) - o, "%s%02x", o ? "," : "", a); } }
#ifdef PET_PMU_AXP2101
  pmuInit();
#endif
#ifndef PET_LCD_CO5300
  ledcAttach(PET_LCD_BL, 20000, 10);
#endif
  backlight(0);
  stripDone = xSemaphoreCreateCounting(64, 0); teSem = xSemaphoreCreateBinary();
  for (int i = 0; i < 2; i++) strip[i] = (uint16_t*)heap_caps_malloc(PET_LCD_W * STRIP_ROWS * 2, MALLOC_CAP_DMA | MALLOC_CAP_INTERNAL);
  for (int i = 0; i < 2; i++) framePipe.fb[i] = (uint32_t*)heap_caps_malloc(PET_LCD_W * PET_LCD_H * 4, MALLOC_CAP_SPIRAM);
  framePipe.layer = (uint32_t*)heap_caps_malloc(PET_LCD_W * PET_LCD_H * 4, MALLOC_CAP_SPIRAM);
  // a finished picture per page, for smooth swipes (frame.h). If the memory is not there, swipes draw every frame as before.
  for (int p = 0; p < PET_PAGES; p++) framePipe.snap[p] = (uint16_t*)heap_caps_malloc(PET_LCD_W * PET_LCD_H * 2, MALLOC_CAP_SPIRAM);
  framePipe.scratch = (uint32_t*)heap_caps_malloc(PET_LCD_W * PET_LCD_H * 4, MALLOC_CAP_SPIRAM); framePipe.swapBytes = true;
  if (!framePipe.canSlide()) { for (int p = 0; p < PET_PAGES; p++) { if (framePipe.snap[p]) heap_caps_free(framePipe.snap[p]); framePipe.snap[p] = nullptr; } }
  lcdOk = strip[0] && strip[1] && framePipe.fb[0] && framePipe.fb[1] && framePipe.layer && lcdInit();
  dbg.lcd = lcdOk;
#if PET_LCD_TE >= 0
  pinMode(PET_LCD_TE, INPUT); attachInterrupt(PET_LCD_TE, onTe, RISING);
#endif
  pinMode(PET_TP_INT, INPUT_PULLUP);
  imuInit();
  setenv("TZ", PET_TZ, 1); tzset();
  bool rtcOk = rtcLoad();

  // the pet's memory
  petPrefs.begin("zumbi", false);
  bool fresh = petPrefs.getBytesLength("save") != sizeof(PetSave);
  if (!fresh) petPrefs.getBytes("save", &W.s, sizeof W.s);
  { const size_t n = petPrefs.getBytesLength("cfg");   // the first shape (4 bytes) is the start of the one saved now
    if (n == sizeof(PetCfg) || n == PETCFG_V1) petPrefs.getBytes("cfg", &gCfg, n); }
  if (gCfg.ver != 1 || gCfg.theme >= THEME_N) gCfg = {1, 0, 0, 0, 0, {0, 0, 0}};
  gPilotAccept = gCfg.pilotAccept == 1; gTapsAll = W.s.tapsHelped;
  W.seed = esp_random() | 1;
#ifdef PET_BENCH   // what the chip's basic steps cost: microseconds for 100,000 of each
  {                // (empty loop, divide, library square root, our sqf, one tapered-line distance)
    volatile float vx = 3.7f, vy = 1.3f, acc = 0; uint32_t t0;
    t0 = micros(); for (int i = 0; i < 100000; i++) { float a = vx + i; acc = a * vy; } dbg.b[0] = micros() - t0;
    t0 = micros(); for (int i = 0; i < 100000; i++) { float a = vx + i; acc = a / vy; } dbg.b[1] = micros() - t0;
    t0 = micros(); for (int i = 0; i < 100000; i++) { float a = vx + i; acc = sqrtf(a); } dbg.b[2] = micros() - t0;
    t0 = micros(); for (int i = 0; i < 100000; i++) { float a = vx + i; acc = sqf(a); } dbg.b[3] = micros() - t0;
  }
#endif
  pet_init(W, fresh);
#ifdef PET_BENCH   // speed-test build only: start as a grown bird (nothing is saved, see saveNow)
  W.s.stage = STAGE_ADULT; W.s.hatchTaps = 5;
#endif
  if (!fresh && rtcOk && W.s.lastEpoch && time(nullptr) > (time_t)W.s.lastEpoch) pet_offline(W, (uint32_t)(time(nullptr) - W.s.lastEpoch));
  soundOn = W.s.sound;

  // speaker
  sfxQ = xQueueCreate(4, 1);
#ifdef PET_AUDIO_ES8311
  pinMode(PET_AMP_EN, OUTPUT); digitalWrite(PET_AMP_EN, LOW);
  i2s.setPins(PET_I2S_BCK, PET_I2S_WS, PET_I2S_DOUT, -1, PET_I2S_MCLK);
  dbg.snd = i2s.begin(I2S_MODE_STD, PET_AUDIO_RATE, I2S_DATA_BIT_WIDTH_16BIT, I2S_SLOT_MODE_STEREO, I2S_STD_SLOT_BOTH) && es8311Init();   // the codec starts once its clock runs
#else
  i2s.setPins(PET_I2S_BCK, PET_I2S_WS, PET_I2S_DOUT);
  dbg.snd = i2s.begin(I2S_MODE_STD, PET_AUDIO_RATE, I2S_DATA_BIT_WIDTH_16BIT, I2S_SLOT_MODE_MONO);
#endif
  if (dbg.snd) xTaskCreatePinnedToCore(audioTask, "petsnd", 4096, nullptr, 1, nullptr, 0);

  // first frame, then the light
  uint32_t lastTaps = gTaps, lastDrags = gDrags;
  unsigned long lastMs = millis(), lastTouchMs = millis(), lastSave = millis(), lastWantSave = 0, lastBat = 0, pwrDownAt = 0;
  bool screenOn = true, ntpStarted = false, rtcWritten = false; float bl = 0;
  float batV = -1;
#ifdef PET_PMU_AXP2101
  bool pwrWas = false;
#else
  pinMode(PET_PWR_KEY, INPUT);
  bool pwrWas = digitalRead(PET_PWR_KEY) == LOW;
#endif

  for (;;) {
    unsigned long frameStart = millis();
    float dt = (frameStart - lastMs) / 1000.0f; lastMs = frameStart;
    W.t += dt;

    // ---- the world outside ----
    wl_status_t ws = WiFi.status();
    W.portal = gPortal; if (gPortal) strlcpy(W.portalSsid, gPortalSsid, sizeof W.portalSsid);
    strlcpy(W.updCode, gUpdCode, sizeof W.updCode); W.updPct = gUpdPct;
    strlcpy(W.bleCode, gBleCode, sizeof W.bleCode);
    { CfgView q; uint8_t k;                                    // settings changed from outside (CFG), and what they are now
      if (W.cfgDirty) {                                        // ...or on the board's own Settings page (clock, background, pet)
        W.cfgDirty = false; gCfg.clock24 = W.clock24; gCfg.theme = W.theme < THEME_N ? W.theme : 0; gCfg.petOff = !W.petOn;
        petPrefs.putBytes("cfg", &gCfg, sizeof gCfg); }
      portENTER_CRITICAL(&cfgMux); q = cfgPend; k = cfgMask; cfgMask = 0; portEXIT_CRITICAL(&cfgMux);
      if (k) {
        if (k & CFG_NAME) strlcpy(W.s.customName, q.name, sizeof W.s.customName);
        if (k & CFG_LANG) W.s.lang = q.lang; if (k & CFG_SOUND) W.s.sound = q.sound; if (k & CFG_BRIGHT) W.s.brightness = q.bright;
        if (k & CFG_CLOCK) gCfg.clock24 = q.clock24; if (k & CFG_THEME) gCfg.theme = q.theme; if (k & CFG_PET) gCfg.petOff = !q.pet;
        if (k & (CFG_CLOCK | CFG_THEME | CFG_PET)) petPrefs.putBytes("cfg", &gCfg, sizeof gCfg);
        W.staticVer++; W.wantSave = true;
      }
      W.clock24 = gCfg.clock24; W.theme = gCfg.theme; W.petOn = !gCfg.petOff;
      CfgView v; strlcpy(v.name, pet_name(W.s), sizeof v.name); v.lang = W.s.lang; v.sound = W.s.sound; v.bright = W.s.brightness; v.clock24 = gCfg.clock24; v.theme = gCfg.theme; v.pet = !gCfg.petOff;
      { int nn; const char* const* names = pet_names(&nn); strlcpy(v.listName, names[W.s.nameIdx % nn], sizeof v.listName); }
      portENTER_CRITICAL(&cfgMux); cfgNow = v; portEXIT_CRITICAL(&cfgMux); }
    if (ws == WL_CONNECTED) { int r = WiFi.RSSI(); W.wifiBars = r > -55 ? 4 : r > -65 ? 3 : r > -75 ? 2 : 1;
      if (!ntpStarted) { configTzTime(PET_TZ, "pool.ntp.org", "time.google.com"); ntpStarted = true; } }
    else W.wifiBars = -1;
    W.usbHost = (bool)USB; W.linked = W.usbHost || gBle; W.bleState = gBleState; W.blePhones = gBlePhones;
    if (clockValid()) {
      time_t now = time(nullptr); struct tm lt; localtime_r(&now, &lt);
      W.timeValid = true; W.hour = lt.tm_hour; W.minute = lt.tm_min; W.wday = lt.tm_wday; W.mday = lt.tm_mday; W.month = lt.tm_mon;
      if (ntpStarted && !rtcWritten && sntp_get_sync_status() == SNTP_SYNC_STATUS_COMPLETED) { rtcSave(); rtcWritten = true; }
    }
    if (frameStart - lastBat > 2000 || !lastBat) {
      lastBat = frameStart;
      if (ws == WL_CONNECTED) { strlcpy(W.netName, WiFi.SSID().c_str(), sizeof W.netName); strlcpy(W.netIp, WiFi.localIP().toString().c_str(), sizeof W.netIp); }   // for the Wi-Fi sheet
      else { W.netName[0] = 0; W.netIp[0] = 0; }
      if (!W.hostName[0]) pet_setupSsid(W.hostName, sizeof W.hostName);
#ifdef PET_PMU_AXP2101
      pmuBattery(W.battery, W.charging, W.linked); (void)batV;
#else
      float v = analogReadMilliVolts(PET_BAT_ADC) * PET_BAT_SCALE / 1000.0f;
      batV = batV < 0 ? v : batV * 0.8f + v * 0.2f;
      if (batV < 2.5f) { W.battery = -1; W.charging = W.linked; } else { W.battery = clampf((batV - 3.3f) / (4.12f - 3.3f), 0, 1); W.charging = batV > 4.18f && W.linked; }
#endif
    }
    float sx, sy, shake; imuRead(sx, sy, shake); W.tiltX = sx; W.tiltY = sy; W.shake = shake;
    bool woke = false;
    if (shake > 0.6f) woke = true;
    // commands from the phone side
    uint32_t t1 = gTaps, d1 = gDrags;
    while (lastTaps != t1) { lastTaps++; pet_boardTap(W, false); }
    while (lastDrags != d1) { lastDrags++; pet_boardTap(W, true); }
    // touch
    if (!touchQ) { touchQ = xQueueCreate(64, sizeof(TouchEv)); xTaskCreatePinnedToCore(touchTask, "pettp", 3072, nullptr, 2, nullptr, 1); }
    { TouchEv ev; static bool gesture = false;   // a touch that wakes a dark screen only wakes it
      while (xQueueReceive(touchQ, &ev, 0) == pdTRUE) {
        dbg.tx = ev.x; dbg.ty = ev.y; dbg.tdown = ev.phase != 2; if (ev.phase == 0) dbg.touches++;
        if (ev.phase != 2) woke = true;
        if (ev.phase == 0) { gesture = screenOn; if (gesture) pet_touch(W, 0, ev.x, ev.y); }
        else if (gesture) { pet_touch(W, ev.phase, ev.x, ev.y); if (ev.phase == 2) gesture = false; }
      } }
    // PWR key: short press = screen on/off, hold 3 s = power off (on battery). While an update sign is up the short
    // press belongs to the update page (opens the code, unlocks): it only wakes the screen, never turns it off.
#ifdef PET_PMU_AXP2101
    bool pwr = pmuKey();
#else
    bool pwr = digitalRead(PET_PWR_KEY) == LOW;
#endif
    dbg.key = pwr;
    if (pwr && !pwrWas) pwrDownAt = frameStart;
    if (!pwr && pwrWas && pwrDownAt && frameStart - pwrDownAt < 1500) {
      gPwrPresses = gPwrPresses + 1;
      if (gUpdCode[0] || gBleCode[0] || !screenOn) woke = true; else screenOn = false; }
    if (!pwr) pwrDownAt = 0;
    if (pwr && pwrDownAt && frameStart - pwrDownAt > 3000) {   // power off; on USB power the board keeps working, screen dark
#ifdef PET_PMU_AXP2101
      saveNow(); backlight(0); bl = 0; if (!pmuVbus) { delay(200); pmuPowerOff(); delay(1500); }
      screenOn = false; pwrDownAt = 0; }
#else
      saveNow(); backlight(0); bl = 0; digitalWrite(PET_PWR_LATCH, LOW); delay(1500);
      screenOn = false; pwrDownAt = 0; digitalWrite(PET_PWR_LATCH, HIGH); }
#endif
    pwrWas = pwr;

    if (woke) { lastTouchMs = frameStart; if (!screenOn) { screenOn = true; } }
    bool busy = W.t - W.lastBoardTap < 30;                    // a game is running: keep the screen on
    if (busy) lastTouchMs = frameStart;
    if (screenOn && frameStart - lastTouchMs > 120000) screenOn = false;

    // ---- Clash Pilot: what a finger just did on its page, then what the page shows ----
    if (W.pilotAsk) { const uint8_t a = W.pilotAsk; W.pilotAsk = 0;
      if (a == 1) { gPilotAccept = 1; gPilotSave = 1; } else gPilotStop = a == 2;
      gPilotSeq = gPilotSeq + 1; }
    if (gPilotSave) { gPilotSave = 0; gCfg.pilotAccept = gPilotAccept ? 1 : 0; petPrefs.putBytes("cfg", &gCfg, sizeof gCfg); }
    W.pilotAccept = gPilotAccept; W.pilotStop = gPilotStop; gTapsAll = W.s.tapsHelped;
    W.tapSettle = (uint8_t)gTapSettle; W.tapHold = gTapHold; W.tapStep = (uint8_t)gTapStep; W.tapAbs = gTapAbs;
    { char app[12]; uint32_t at; portENTER_CRITICAL(&cfgMux); strlcpy(app, gPilotApp, sizeof app); at = gPilotAppMs; portEXIT_CRITICAL(&cfgMux);
      if (strcmp(app, W.pilotApp)) strlcpy(W.pilotApp, app, sizeof W.pilotApp);
      if (app[0]) W.pilotAppAt = W.t - (millis() - at) / 1000.0f; }
    if (gPilotNudge) { gPilotNudge = 0; W.pilotNudge = true; lastTouchMs = frameStart; screenOn = true; }   // a refused tap lights the screen and shows why
    pet_update(W, dt);
    if (W.sfx != SFX_NONE) { uint8_t id = W.sfx; W.sfx = SFX_NONE; soundOn = W.s.sound; if (screenOn && sfxQ) xQueueSend(sfxQ, &id, 0); }
    if (W.mode == MODE_SLEEP && W.t - W.modeAt < 0.05f) W.wantSave = true;
    if ((W.wantSave && frameStart - lastWantSave > 5000) || frameStart - lastSave > 60000) { W.wantSave = false; lastWantSave = lastSave = frameStart; saveNow(); }

    // ---- light ----
    float want = !screenOn ? 0 : (pet_asleep(W) && pet_isNight(W)) ? fminf(8.0f, W.s.brightness) : W.s.brightness;
    bl += (want - bl) * fminf(1, dt * (want > bl ? 8 : 3));
    if (fabsf(bl - want) < 0.5f) bl = want;
    if ((uint8_t)bl != blNow) backlight(bl);

    // ---- draw ----
    if (lcdOk && (screenOn || bl > 0.5f)) {
      unsigned long d0 = millis();
      int x0, y0, x1, y1; uint32_t* f = framePipe.compose(W, x0, y0, x1, y1);
      unsigned long d1 = millis();
#if PET_LCD_TE >= 0
      xSemaphoreTake(teSem, 0); xSemaphoreTake(teSem, pdMS_TO_TICKS(20));   // start right after the panel's refresh passes
#endif
      lcdFlush(f, x0, y0, x1, y1);
#ifdef PET_LCD_CO5300
      if (!panelReady) { panelReady = true; backlight(fmaxf(bl, 1)); }
#else
      static bool shown = false; if (!shown) { shown = true; lcdOn(true); }
#endif
      dbg.usCopy = framePipe.usCopy; dbg.usLive = framePipe.usLive; dbg.frames++; dbg.drawMs = (uint16_t)(d1 - d0); dbg.sendMs = (uint16_t)(millis() - d1); dbg.rows = (uint16_t)(y1 > y0 ? y1 - y0 : 0); dbg.cols = (uint16_t)(x1 > x0 ? x1 - x0 : 0);
      { static unsigned long lastShot = 0; static uint32_t bgSeen = 0;   // swipe timing for PET?, and one page picture brought up to date when idle
        if (framePipe.sliding) { uint32_t ms = millis() - d0; sl.n++; sl.sum += ms; if (ms > sl.max) sl.max = ms; }
        else {
          uint32_t ms = millis() - d0; if (ms > slow.ms) { slow.ms = (uint16_t)ms; slow.draw = dbg.drawMs; slow.send = dbg.sendMs; }
          if (framePipe.statics != bgSeen) { slow.bgN += framePipe.statics - bgSeen; bgSeen = framePipe.statics; slow.bgUs = framePipe.usStatic; if (framePipe.usStatic > slow.bgMax) slow.bgMax = framePipe.usStatic; }
          if (millis() - lastShot > 3000) { unsigned long s0 = millis(); if (framePipe.refreshOne(W)) { lastShot = millis(); if (lastShot - s0 > slow.shot) slow.shot = (uint16_t)(lastShot - s0); } }
        } }
    }
    slow.page = (uint8_t)W.card; slow.mode = (uint8_t)W.mode; slow.stage = W.s.stage; slow.screen = screenOn;
    // ~30 frames a second while on; slow and cheap while the screen is dark
    unsigned long spent = millis() - frameStart; dbg.ms = (uint16_t)spent;
    int budget = screenOn ? 33 : 100;
    vTaskDelay(pdMS_TO_TICKS(spent < (unsigned long)budget ? budget - spent : 1));
  }
}

void pet_begin() {
#ifdef PET_PWR_LATCH
  pinMode(PET_PWR_LATCH, OUTPUT); digitalWrite(PET_PWR_LATCH, HIGH);   // stay on when running from the battery
#endif
  xTaskCreatePinnedToCore(petTask, "pet", 12288, nullptr, 1, nullptr, 0);
}
#endif
