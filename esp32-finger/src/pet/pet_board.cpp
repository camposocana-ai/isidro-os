// iosayudante: the board side of the pet. Screen (SPD2010, QSPI), touch (SPD2010 over I2C), motion (QMI8658),
// clock (PCF85063 + NTP), speaker (PCM5101 over I2S), battery, PWR key, and the pet task that ties them to Zumbi.
// Pins: src/boards/round146.h. The finger's command handling (usb_main.cpp, loop() on core 1) is never blocked:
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
#include "../boards/round146.h"
#include "zumbi.h"
#include "frame.h"
#include "pet_api.h"
#include "spd2010_init.h"

// ------------------------------------------------------------------ talking to the rest of the firmware
static volatile uint32_t gTaps = 0, gDrags = 0;
static volatile bool gPortal = false;
static char gPortalSsid[32] = "";

void pet_boardTapped(bool drag) { if (drag) gDrags = gDrags + 1; else gTaps = gTaps + 1; }
static char gUpdCode[8] = ""; static volatile int gUpdPct = -1;
void pet_setUpdate(const char* code, int pct) { strlcpy(gUpdCode, code, sizeof gUpdCode); gUpdPct = pct; }
static volatile uint32_t gPwrPresses = 0;
uint32_t pet_pwrPresses() { return gPwrPresses; }
void pet_setPortal(const char* ssid) { strlcpy(gPortalSsid, ssid, sizeof gPortalSsid); gPortal = true; }
void pet_setupSsid(char* out, int n) { uint8_t m[6]; esp_read_mac(m, ESP_MAC_WIFI_STA); snprintf(out, n, "iosayudante-%02X%02X", m[4], m[5]); }
void pet_macString(char* out, int n) { uint8_t m[6]; esp_read_mac(m, ESP_MAC_WIFI_STA); snprintf(out, n, "%02x:%02x:%02x:%02x:%02x:%02x", m[0], m[1], m[2], m[3], m[4], m[5]); }

// ------------------------------------------------------------------ I2C helpers (only the pet task uses the bus)
static bool i2cWrite(uint8_t addr, uint8_t reg, const uint8_t* d, int n) {
  Wire.beginTransmission(addr); Wire.write(reg); for (int i = 0; i < n; i++) Wire.write(d[i]); return Wire.endTransmission() == 0; }
static bool i2cRead(uint8_t addr, uint8_t reg, uint8_t* d, int n) {
  Wire.beginTransmission(addr); Wire.write(reg); if (Wire.endTransmission(false) != 0) return false;
  if (Wire.requestFrom((int)addr, n) != n) return false;
  for (int i = 0; i < n; i++) d[i] = Wire.read();
  return true; }
static bool i2cWrite16(uint8_t addr, uint16_t reg, const uint8_t* d, int n) {   // touch controller: 16-bit registers
  Wire.beginTransmission(addr); Wire.write(reg >> 8); Wire.write(reg & 255); for (int i = 0; i < n; i++) Wire.write(d[i]); return Wire.endTransmission() == 0; }
static bool i2cRead16(uint8_t addr, uint16_t reg, uint8_t* d, int n) {
  Wire.beginTransmission(addr); Wire.write(reg >> 8); Wire.write(reg & 255); if (Wire.endTransmission() != 0) return false;
  int got = Wire.requestFrom((int)addr, n); for (int i = 0; i < got; i++) d[i] = Wire.read(); return got == n; }

// TCA9554 expander: only the two reset lines are outputs
static uint8_t exioOut = 0xFF;
static void exioInit() { uint8_t cfg = 0xFF & ~((1 << (PET_LCD_RST_EXIO - 1)) | (1 << (PET_TP_RST_EXIO - 1))); i2cWrite(PET_EXIO_ADDR, 0x01, &exioOut, 1); i2cWrite(PET_EXIO_ADDR, 0x03, &cfg, 1); }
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
  exioSet(PET_LCD_RST_EXIO, false); delay(30); exioSet(PET_LCD_RST_EXIO, true); delay(60);
  spi_bus_config_t bus = {};
  bus.data0_io_num = (gpio_num_t)PET_LCD_D0; bus.data1_io_num = (gpio_num_t)PET_LCD_D1; bus.sclk_io_num = (gpio_num_t)PET_LCD_SCK;
  bus.data2_io_num = (gpio_num_t)PET_LCD_D2; bus.data3_io_num = (gpio_num_t)PET_LCD_D3;
  bus.data4_io_num = (gpio_num_t)-1; bus.data5_io_num = (gpio_num_t)-1; bus.data6_io_num = (gpio_num_t)-1; bus.data7_io_num = (gpio_num_t)-1;
  bus.max_transfer_sz = PET_LCD_W * STRIP_ROWS * 2 + 64; bus.flags = SPICOMMON_BUSFLAG_MASTER;
  if (spi_bus_initialize(SPI2_HOST, &bus, SPI_DMA_CH_AUTO) != ESP_OK) return false;
  esp_lcd_panel_io_spi_config_t io = {};
  io.cs_gpio_num = (gpio_num_t)PET_LCD_CS; io.dc_gpio_num = (gpio_num_t)-1; io.spi_mode = 3; io.pclk_hz = PET_LCD_SPI_HZ; io.trans_queue_depth = 4;
  io.on_color_trans_done = onColorDone; io.user_ctx = nullptr; io.lcd_cmd_bits = 32; io.lcd_param_bits = 8; io.flags.quad_mode = 1;
  if (esp_lcd_new_panel_io_spi((esp_lcd_spi_bus_handle_t)SPI2_HOST, &io, &lcdIo) != ESP_OK) return false;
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
}
static void lcdOn(bool on) { lcdCmd(on ? 0x29 : 0x28, nullptr, 0); }

// send rows [y0, y1) of a 32-bit frame to the panel, converting to dithered RGB565 strip by strip while the
// previous strip is still on the wire (two internal DMA strips)
static void lcdFlush(const uint32_t* fb, int y0, int y1) {
  if (!lcdOk || y1 <= y0) return;
  for (int y = y0; y < y1; y += STRIP_ROWS) {
    int rows = min(STRIP_ROWS, y1 - y);
    uint32_t k = stripsSent;
    while (stripsDone + 1 < k) { if (xSemaphoreTake(stripDone, pdMS_TO_TICKS(100)) == pdTRUE) stripsDone++; else stripsDone = k - 1; }   // the strip used 2 ago is done
    uint16_t* s = strip[k & 1];
    to565(fb + y * PET_LCD_W, s, PET_LCD_W, y, rows, true);
    uint8_t ca[4] = {0, 0, (PET_LCD_W - 1) >> 8, (PET_LCD_W - 1) & 255};
    uint8_t ra[4] = {(uint8_t)(y >> 8), (uint8_t)(y & 255), (uint8_t)((y + rows - 1) >> 8), (uint8_t)((y + rows - 1) & 255)};
    lcdCmd(0x2A, ca, 4); lcdCmd(0x2B, ra, 4);
    esp_lcd_panel_io_tx_color(lcdIo, (0x32 << 24) | (0x2C << 8), s, PET_LCD_W * rows * 2);
    stripsSent++;
  }
}

static uint8_t blNow = 0;
static void backlight(float pct) {   // 0..100, perceptual curve
  pct = clampf(pct, 0, 100); uint32_t duty = (uint32_t)(pct * pct / 10000.0f * 1023.0f + 0.5f);
  if (pct > 0 && duty < 3) duty = 3;
  ledcWrite(PET_LCD_BL, duty); blNow = (uint8_t)pct;
}

// ------------------------------------------------------------------ touch (SPD2010 touch protocol, per Waveshare's demo)
static bool tpDown = false; static int tpX = 0, tpY = 0, tpMiss = 0;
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

// ------------------------------------------------------------------ sound: short synthesized chirps, no samples
static QueueHandle_t sfxQ = nullptr; static I2SClass i2s; static volatile bool soundOn = true;
struct Tone { uint16_t f0, f1, ms; uint8_t vol; };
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
      i2s.write((uint8_t*)buf, m * 2);
    }
  }
  memset(buf, 0, sizeof buf); for (int i = 0; i < 6; i++) i2s.write((uint8_t*)buf, sizeof buf);   // quiet tail
}
static void audioTask(void*) {
  for (;;) {
    uint8_t id; if (xQueueReceive(sfxQ, &id, portMAX_DELAY) != pdTRUE || !soundOn) continue;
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
  }
}

// ------------------------------------------------------------------ the pet task
static PetWorld W; static Preferences petPrefs;
static FramePipe framePipe;

static void saveNow() {
  if (clockValid()) W.s.lastEpoch = (uint32_t)time(nullptr);
  petPrefs.putBytes("save", &W.s, sizeof W.s);
}

static void petTask(void*) {
  Wire.begin(PET_I2C_SDA, PET_I2C_SCL, PET_I2C_HZ);
  exioInit();
  exioSet(PET_TP_RST_EXIO, false); delay(20); exioSet(PET_TP_RST_EXIO, true); delay(50);
  ledcAttach(PET_LCD_BL, 20000, 10); backlight(0);
  stripDone = xSemaphoreCreateCounting(64, 0); teSem = xSemaphoreCreateBinary();
  for (int i = 0; i < 2; i++) strip[i] = (uint16_t*)heap_caps_malloc(PET_LCD_W * STRIP_ROWS * 2, MALLOC_CAP_DMA | MALLOC_CAP_INTERNAL);
  for (int i = 0; i < 2; i++) framePipe.fb[i] = (uint32_t*)heap_caps_malloc(PET_LCD_W * PET_LCD_H * 4, MALLOC_CAP_SPIRAM);
  framePipe.layer = (uint32_t*)heap_caps_malloc(PET_LCD_W * PET_LCD_H * 4, MALLOC_CAP_SPIRAM);
  lcdOk = strip[0] && strip[1] && framePipe.fb[0] && framePipe.fb[1] && framePipe.layer && lcdInit();
  pinMode(PET_LCD_TE, INPUT); attachInterrupt(PET_LCD_TE, onTe, RISING);
  pinMode(PET_TP_INT, INPUT_PULLUP);
  imuInit();
  setenv("TZ", PET_TZ, 1); tzset();
  bool rtcOk = rtcLoad();

  // the pet's memory
  petPrefs.begin("zumbi", false);
  bool fresh = petPrefs.getBytesLength("save") != sizeof(PetSave);
  if (!fresh) petPrefs.getBytes("save", &W.s, sizeof W.s);
  W.seed = esp_random() | 1;
  pet_init(W, fresh);
  if (!fresh && rtcOk && W.s.lastEpoch && time(nullptr) > (time_t)W.s.lastEpoch) pet_offline(W, (uint32_t)(time(nullptr) - W.s.lastEpoch));
  soundOn = W.s.sound;

  // speaker
  sfxQ = xQueueCreate(4, 1);
  i2s.setPins(PET_I2S_BCK, PET_I2S_WS, PET_I2S_DOUT);
  if (i2s.begin(I2S_MODE_STD, PET_AUDIO_RATE, I2S_DATA_BIT_WIDTH_16BIT, I2S_SLOT_MODE_MONO)) xTaskCreatePinnedToCore(audioTask, "petsnd", 4096, nullptr, 1, nullptr, 0);

  // first frame, then the light
  uint32_t lastTaps = gTaps, lastDrags = gDrags;
  unsigned long lastMs = millis(), lastTouchMs = millis(), lastSave = millis(), lastWantSave = 0, lastBat = 0, pwrDownAt = 0;
  bool screenOn = true, ntpStarted = false, rtcWritten = false; float bl = 0;
  float batV = -1;
  pinMode(PET_PWR_KEY, INPUT);
  bool pwrWas = digitalRead(PET_PWR_KEY) == LOW;

  for (;;) {
    unsigned long frameStart = millis();
    float dt = (frameStart - lastMs) / 1000.0f; lastMs = frameStart;
    W.t += dt;

    // ---- the world outside ----
    wl_status_t ws = WiFi.status();
    W.portal = gPortal; if (gPortal) strlcpy(W.portalSsid, gPortalSsid, sizeof W.portalSsid);
    strlcpy(W.updCode, gUpdCode, sizeof W.updCode); W.updPct = gUpdPct;
    if (ws == WL_CONNECTED) { int r = WiFi.RSSI(); W.wifiBars = r > -55 ? 4 : r > -65 ? 3 : r > -75 ? 2 : 1;
      if (!ntpStarted) { configTzTime(PET_TZ, "pool.ntp.org", "time.google.com"); ntpStarted = true; } }
    else W.wifiBars = -1;
    W.linked = (bool)USB;
    if (clockValid()) {
      time_t now = time(nullptr); struct tm lt; localtime_r(&now, &lt);
      W.timeValid = true; W.hour = lt.tm_hour; W.minute = lt.tm_min; W.wday = lt.tm_wday;
      if (ntpStarted && !rtcWritten && sntp_get_sync_status() == SNTP_SYNC_STATUS_COMPLETED) { rtcSave(); rtcWritten = true; }
    }
    if (frameStart - lastBat > 2000 || !lastBat) {
      lastBat = frameStart; float v = analogReadMilliVolts(PET_BAT_ADC) * PET_BAT_SCALE / 1000.0f;
      batV = batV < 0 ? v : batV * 0.8f + v * 0.2f;
      if (batV < 2.5f) { W.battery = -1; W.charging = W.linked; } else { W.battery = clampf((batV - 3.3f) / (4.12f - 3.3f), 0, 1); W.charging = batV > 4.18f && W.linked; }
    }
    float sx, sy, shake; imuRead(sx, sy, shake); W.tiltX = sx; W.tiltY = sy; W.shake = shake;
    bool woke = false;
    if (shake > 0.6f) woke = true;
    // commands from the phone side
    uint32_t t1 = gTaps, d1 = gDrags;
    while (lastTaps != t1) { lastTaps++; pet_boardTap(W, false); }
    while (lastDrags != d1) { lastDrags++; pet_boardTap(W, true); }
    // touch
    int x, y; bool down = tpRead(x, y);
    if (down) { tpMiss = 0; woke = true;
      if (screenOn) { if (!tpDown) pet_touch(W, 0, x, y); else pet_touch(W, 1, x, y); }
      tpDown = true; tpX = x; tpY = y; }
    else if (tpDown && ++tpMiss >= 2) { tpDown = false; if (screenOn) pet_touch(W, 2, tpX, tpY); }
    // PWR key: short press = screen on/off, hold 3 s = power off (on battery). While an update sign is up the short
    // press belongs to the update page (opens the code, unlocks): it only wakes the screen, never turns it off.
    bool pwr = digitalRead(PET_PWR_KEY) == LOW;
    if (pwr && !pwrWas) pwrDownAt = frameStart;
    if (!pwr && pwrWas && pwrDownAt && frameStart - pwrDownAt < 1500) {
      gPwrPresses = gPwrPresses + 1;
      if (gUpdCode[0] || !screenOn) woke = true; else screenOn = false; }
    if (!pwr) pwrDownAt = 0;
    if (pwr && pwrDownAt && frameStart - pwrDownAt > 3000) {   // power off; on USB power the board keeps working, screen dark
      saveNow(); backlight(0); bl = 0; digitalWrite(PET_PWR_LATCH, LOW); delay(1500);
      screenOn = false; pwrDownAt = 0; digitalWrite(PET_PWR_LATCH, HIGH); }
    pwrWas = pwr;

    if (woke) { lastTouchMs = frameStart; if (!screenOn) { screenOn = true; } }
    bool busy = W.t - W.lastBoardTap < 30;                    // a game is running: keep the screen on
    if (busy) lastTouchMs = frameStart;
    if (screenOn && frameStart - lastTouchMs > 120000) screenOn = false;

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
      int y0, y1; uint32_t* f = framePipe.compose(W, y0, y1);
      xSemaphoreTake(teSem, 0); xSemaphoreTake(teSem, pdMS_TO_TICKS(20));   // start right after the panel's refresh passes
      lcdFlush(f, y0, y1);
      static bool shown = false; if (!shown) { shown = true; lcdOn(true); }
    }
    // ~30 frames a second while on; slow and cheap while the screen is dark
    unsigned long spent = millis() - frameStart;
    int budget = screenOn ? 33 : 100;
    vTaskDelay(pdMS_TO_TICKS(spent < (unsigned long)budget ? budget - spent : 1));
  }
}

void pet_begin() {
  pinMode(PET_PWR_LATCH, OUTPUT); digitalWrite(PET_PWR_LATCH, HIGH);   // stay on when running from the battery
  xTaskCreatePinnedToCore(petTask, "pet", 12288, nullptr, 1, nullptr, 0);
}
#endif
