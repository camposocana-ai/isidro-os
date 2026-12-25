// Clash Finger, wired-USB version for the Flipper Zero Wi-Fi Dev Board (ESP32-S2, no Bluetooth).
// Plugged into an iPad/iPhone it is a USB mouse (iPad shows the pointer; iPhone needs AssistiveTouch on).
// USB reports go out at 1000 Hz (1 ms polling), like a gaming mouse.
//
// Two modes (saved on the board, switch with "MODE abs" / "MODE rel"; the board restarts):
//   abs  - absolute pointer: every spot is an exact screen position, 0..32767 across and down.
//          No drift, no acceleration, no need to know where the pointer was.  (default)
//   rel  - ordinary relative mouse (moves "this much"), for hosts that ignore absolute pointers.
//
// Commands (one per line over USB serial, or one UDP packet to port 4210 over Wi-Fi;
// several in one packet split by ';', e.g.  A 16000 30000;W 50;C ):
//   P                       ping: mode, Wi-Fi address
//   A x y                   abs: put the pointer at x,y (0..32767)
//   AT x y                  abs: tap at x,y
//   AD x1 y1 x2 y2 ms       abs: press at x1,y1, slide to x2,y2 over ms (1 ms steps), release
//   M dx dy                 rel: move by dx,dy counts (sent in K-sized steps, 1 ms apart)
//   K n                     rel: step size per report (1..127, default 4: small steps avoid acceleration)
//   T x y / G x1 y1 x2 y2 ms  rel: tap / drag after pushing to the top-left (old style; edges can trigger iPad gestures)
//   D / U / C               press / release / click (40 ms)
//   W ms                    wait (0..2000)
//   TP settle hold          tap timing in ms (default 3 18)
//   R                       restart the board
//   #id <commands>          (v3) run once per id: the same id again (a resent packet) gets the first reply and is
//                           not run twice, so a sender can safely retry when a reply was lost (hotspot Wi-Fi loses some)
//   #<counter> <tag> <cmds> (v4, Dec 20 2026, review A2) a packet signed with the board's key: src/finger_auth.h.
//                           A board with a key takes ONLY these over Wi-Fi; a board without one works as before.
//   KEY <32 hex> / KEY? / KEY off / KEY bench   USB serial only: set the board's key (never sent back), say set/unset
//                           and the board's id, remove it, time the check. tools/finger-key.sh does this from the Mac.
// P answers "OK finger 3 usb abs <ip> net=<wifi> rssi=<dBm> up=<s> n=<commands> host=yes|no" (v3 adds the fields after the ip;
// host = the phone/computer has accepted the board as a USB device, Dec 20 2026); "OK finger 4 ..." once it has a key.
// There is no HTTP command route any more (the old GET /cmd could be fired by any web page; review A2).
// A press left down (D with no U) is let go after 3 s, so a lost packet can't leave the finger stuck on the screen.
// LED (v3): green = on Wi-Fi, red blinking = looking for home Wi-Fi or the hotspot, blue blink = a command ran.
// Fast path: UDP port 4210 takes the same commands (one packet, ';' to split) and answers with the reply. It is the
// only network command path.
//   MODE abs|rel            save the mode and restart
// Wi-Fi updates: env flipper_s2_ota in platformio.ini (password from ~/.config/clash-finger/ota-pass).
// Wi-Fi setup: with no saved network (or it can't connect in 15 s) the board opens an open network
// "Clash Finger Setup"; join it from a phone and open http://192.168.4.1 to type the home Wi-Fi name and password.
// The password is kept only on the board. To forget it: hold BOOT while plugging in for 3 s.
// Second network (Dec 19 2026, Isidro: "Personal hotspot way"): the iPhone's Personal Hotspot, so the board works away
// from home. Type its name and password at http://clash-finger.local/wifi (on the home Wi-Fi). The board joins
// whichever saved network it finds, and switches by itself when one goes away (home <-> hotspot). The hotspot needs
// "Maximize Compatibility" on (this board only does 2.4 GHz).
// Own network (v3.1, Isidro: "can we do a pretend hotspot ... so we dont depend on home wifi?"): when neither saved
// network is found for 20 s, the board makes its own Wi-Fi "Clash Finger" (WPA2, password from AP_PASS, shown on
// /wifi) at 192.168.4.1 and stays on it until restarted. The phone joins it once (iOS remembers it); the phone's own
// internet then goes over cellular.
#include <Arduino.h>
#include <FS.h>
#include <Network.h>
#include "USB.h"
#include "USBHIDMouse.h"
#include <WiFi.h>
#include <WebServer.h>
#include <ESPmDNS.h>
#include <Preferences.h>
#include <ArduinoOTA.h>
#include <WiFiUdp.h>
#include <psa/crypto.h>
#include "esp_timer.h"
#include "finger_auth.h"
#ifdef IOSAYUDANTE
// iosayudante (Dec 20 2026): the gift build on the 1.46" round ESP32-S3 touch board. Same commands and replies; the
// Flipper's RGB LED is gone (GPIO 4/5/6 are touch, backlight and the PWR key there) and Zumbi the pet hummingbird
// shows the state on the round screen instead (src/pet/). Setup network: "iosayudante-XXXX" (end of the Wi-Fi MAC).
#include "pet/pet_api.h"
// each gift board has its own name on the home Wi-Fi (two boards in one house must not clash): iosayudante-xxxx.local
static String ayuHost() { char n[32]; pet_setupSsid(n, sizeof n); String h(n); h.toLowerCase(); return h; }
#define HOST_NAME ayuHost().c_str()
#define BOARD_TITLE "iosayudante"
#define FW_VERSION IOSAYUDANTE_VERSION
#else
#define HOST_NAME "clash-finger"
#define BOARD_TITLE "Clash Finger"
// Clash Finger firmware version: the Clash Pilot app compares it with the update it carries (Isidro, Dec 21 2026: "give
// full control of the board through our app, maybe even firmware updates, passwords etc..").
#define FW_VERSION "3.4.0"
#endif

// USB serial is started by hand (ARDUINO_USB_CDC_ON_BOOT=0): the mouse has to be added before USB starts,
// or the host never sees it. Flashing over the cable then needs download mode (hold BOOT, tap RESET);
// normal updates go over Wi-Fi.
// Bluetooth (Dec 23 2026, the ESP32-S3 boards): when a paired phone is connected the pointer goes to it over Bluetooth,
// otherwise over the cable as before. Commands can also come over Bluetooth (src/ble/ble_link.h); a board with a key
// takes only signed ones there too, like over Wi-Fi.
//   BLE?         state (off | wait | pair | link | yes), name, how often the phone listens, phones remembered
//   BLE forget   USB serial only: forget every paired phone
//   PET?         what the pet's board sees: chips, touch, power key, frame times (README "Dec 23 2026" names each field)
//   PETSW        a scripted page swipe there and back (PET? then shows slide=frames,average ms,slowest ms)
//   PETTAP x y [ms]            USB serial only: a finger on the board's own screen at x,y (screen pixels) for ms (70)
//   PETDRAG x1 y1 x2 y2 ms     USB serial only: a finger dragged across the board's own screen
#ifdef FINGER_BLE
#include "ble/ble_link.h"
static inline bool bleOn() { return blelink::ready(); }
static const char* bleWord() { static const char* w[] = {"off", "wait", "pair", "link", "yes"}; return w[blelink::state()]; }
#else
static inline bool bleOn() { return false; }
namespace blelink { inline void abs(int16_t, int16_t) {} inline void rel(uint8_t, int8_t, int8_t) {} inline void flush() {} }
#endif

#if !ARDUINO_USB_CDC_ON_BOOT
static USBCDC USBSerial;
#define Serial USBSerial
#endif

#ifndef AP_PASS
#define AP_PASS ""
#endif
#ifndef OTA_PASS
#define OTA_PASS ""
#endif


// Combo pointer for "abs" mode: one USB HID device with two reports.
//   report 1: absolute pointer (puts the pointer at an exact spot; iPadOS ignores its buttons)
//   report 2: ordinary relative mouse (its button press is what the iPad takes as a click)
class ComboMouse : public USBHIDDevice {
public:
  ComboMouse() { static bool added = false; if (!added) { added = true; hid.addDevice(this, sizeof(desc)); } }
  void begin() { hid.begin(); }
  uint16_t _onGetDescriptor(uint8_t* dst) override { memcpy(dst, desc, sizeof(desc)); return sizeof(desc); }
  void at(int16_t x, int16_t y) { uint8_t r[5] = {0, (uint8_t)(x & 0xff), (uint8_t)(x >> 8), (uint8_t)(y & 0xff), (uint8_t)(y >> 8)}; hid.SendReport(1, r, 5); }
  void rel(uint8_t b, int8_t dx, int8_t dy) { uint8_t r[4] = {b, (uint8_t)dx, (uint8_t)dy, 0}; hid.SendReport(2, r, 4); }
private:
  USBHID hid;
  static constexpr uint8_t desc[] = {
    0x05, 0x01, 0x09, 0x02, 0xA1, 0x01, 0x85, 0x01, 0x09, 0x01, 0xA1, 0x00,
      0x05, 0x09, 0x19, 0x01, 0x29, 0x03, 0x15, 0x00, 0x25, 0x01, 0x95, 0x03, 0x75, 0x01, 0x81, 0x02,
      0x95, 0x01, 0x75, 0x05, 0x81, 0x03,
      0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x16, 0x00, 0x00, 0x26, 0xFF, 0x7F, 0x75, 0x10, 0x95, 0x02, 0x81, 0x02,
    0xC0, 0xC0,
    0x05, 0x01, 0x09, 0x02, 0xA1, 0x01, 0x85, 0x02, 0x09, 0x01, 0xA1, 0x00,
      0x05, 0x09, 0x19, 0x01, 0x29, 0x03, 0x15, 0x00, 0x25, 0x01, 0x95, 0x03, 0x75, 0x01, 0x81, 0x02,
      0x95, 0x01, 0x75, 0x05, 0x81, 0x03,
      0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x09, 0x38, 0x15, 0x81, 0x25, 0x7F, 0x75, 0x08, 0x95, 0x03, 0x81, 0x06,
    0xC0, 0xC0};
};

static USBHIDRelativeMouse* Rel = nullptr;   // only one is created: the USB library registers the first mouse made
static ComboMouse* Abs = nullptr;
static WebServer web(80);
static Preferences prefs;
static const int BTN_PIN = 0;
static int stepMs = 1, chunk = 4;
static int16_t ax = 16384, ay = 16384;      // last absolute spot
static String lastReply;
static WiFiUDP udp;                          // fast path: UDP port 4210, one packet = commands, reply goes back
static int settleMs = 3, holdMs = 18;        // tap timing (TP settle hold)
static unsigned long pressedAt = 0, nCmds = 0;   // stuck-press guard; commands run since start
static String lastId, lastIdReply;           // "#id" de-duplication
// Flipper Wi-Fi Dev Board RGB LED, active low (red GPIO 6, green 5, blue 4).
static const int LED_R = 6, LED_G = 5, LED_B = 4;
static bool ledOn = true;   // "LED 0" turns the light off, "LED 1" on; saved (Isidro, Dec 19 2026: "turn off the light")
#ifndef IOSAYUDANTE
static void ledRaw(bool r, bool g, bool b) { digitalWrite(LED_R, !r); digitalWrite(LED_G, !g); digitalWrite(LED_B, !b); }
#else
static void ledRaw(bool, bool, bool) {}   // no LED on the round board: the pet screen shows the state
#endif
static void led(bool r, bool g, bool b) { if (!ledOn) { r = g = b = false; } ledRaw(r, g, b); }
// a game is running while taps keep coming (Isidro, Dec 19 2026: "When game runs make it flash"): the light flashes
// green for 30 s after the last tap or drag, even with "LED 0"; pings (P) don't count
static unsigned long lastTouch = 0;
static unsigned long blueUntil = 0;

static void reply(const String& s) { lastReply = s; Serial.println(s); }

// ---- protocol v4 (src/finger_auth.h): the board's key, the last counter, the stored floor
static fa::State auth;
static String v4Reply;              // the reply to the last v4 packet (a resend of it gets this, nothing runs again)
static bool fromUsb = false;        // the command came over USB serial (KEY is taken only from there)
bool fa_hmac_sha256(const uint8_t key[16], const uint8_t* msg, size_t n, uint8_t out[32]) {
  static bool psaOk = false; static psa_key_id_t kid = 0; static uint8_t kidKey[16];
  if (!psaOk) { if (psa_crypto_init() != PSA_SUCCESS) return false; psaOk = true; }
  if (!kid || memcmp(kidKey, key, 16) != 0) {      // import the key once (again only when it changes)
    if (kid) { psa_destroy_key(kid); kid = 0; }
    psa_key_attributes_t a = PSA_KEY_ATTRIBUTES_INIT;
    psa_set_key_type(&a, PSA_KEY_TYPE_HMAC); psa_set_key_bits(&a, 128);
    psa_set_key_usage_flags(&a, PSA_KEY_USAGE_SIGN_MESSAGE); psa_set_key_algorithm(&a, PSA_ALG_HMAC(PSA_ALG_SHA_256));
    if (psa_import_key(&a, key, 16, &kid) != PSA_SUCCESS) { kid = 0; return false; }
    memcpy(kidKey, key, 16);
  }
  size_t len = 0;
  return psa_mac_compute(kid, PSA_ALG_HMAC(PSA_ALG_SHA_256), msg, n, out, 32, &len) == PSA_SUCCESS && len == 32;
}
static void storeFloor(uint64_t f) { prefs.putULong64("hfloor", f); auth.stored(f); }
static void storeExactFloor() { if (auth.keyed && auth.last > 0) prefs.putULong64("hfloor", auth.last); }   // before a restart we chose
static void authBegin() {
  uint8_t k[16]; bool has = prefs.getBytesLength("hkey") == 16 && prefs.getBytes("hkey", k, 16) == 16;
  auth.begin(has, k, has ? prefs.getULong64("hfloor", 0) : 0); memset(k, 0, sizeof k);
  if (auth.keyed) { uint8_t m[8] = {0}, o[32]; fa_hmac_sha256(auth.key, m, sizeof m, o); }   // start PSA + load the key now, not on the first tap
}
static void keyBench() {   // KEY bench: what the check costs per packet on this board (HMAC + parse + compare)
  fa::State st; uint8_t k[16]; for (int i = 0; i < 16; i++) k[i] = (uint8_t)(i * 17 + 3);
  st.begin(true, k, 0);
  const char* cmds = "TP 8 50;AT 16384 25000;W 100;AT 20000 12000";
  uint8_t t[8]; char hex[17]; fa::tagFor(k, 1766200000000000ULL, cmds, strlen(cmds), t); fa::hex16(t, hex);
  char pkt[128]; int n = snprintf(pkt, sizeof pkt, "#1766200000000000 %s %s", hex, cmds);
  const int N = 1000; int ok = 0; fa::Parsed p; bool first;
  int64_t t0 = esp_timer_get_time();
  for (int i = 0; i < N; i++) { st.last = 0; st.haveLast = false; if (st.check(pkt, n, p, first) == fa::RUN) ok++; }
  int64_t us = esp_timer_get_time() - t0;
  reply("OK KEY bench " + String((double)us / N, 1) + " us/packet (" + String(ok) + "/" + String(N) + " ok, " + String(n) + " bytes)");
}
static void keyCmd(const String& v, String rest) {
  rest.trim(); String low = rest; low.toLowerCase();
  if (!fromUsb) { reply("ERR KEY only over USB"); return; }
  if (v == "KEY?" || low == "?") { reply(String("OK KEY ") + (auth.keyed ? "set" : "unset") + " id=" + HOST_NAME); return; }
  if (low == "off") { prefs.remove("hkey"); prefs.remove("hfloor"); auth.begin(false, nullptr, 0); reply("OK KEY off"); return; }
  if (low == "bench") { keyBench(); return; }
  uint8_t k[16]; bool good = rest.length() == 32, any = false;
  for (int i = 0; good && i < 16; i++) { int a = fa::hexv(rest[2 * i]), b = fa::hexv(rest[2 * i + 1]); if (a < 0 || b < 0) good = false; else { k[i] = (uint8_t)(a << 4 | b); any |= k[i] != 0; } }
  if (!good || !any) { reply("ERR KEY <32 hex>"); return; }   // never repeats what was typed
  prefs.putBytes("hkey", k, 16); prefs.putULong64("hfloor", 0);
  auth.begin(true, k, 0); memset(k, 0, sizeof k);
  { uint8_t m[8] = {0}, o[32]; fa_hmac_sha256(auth.key, m, sizeof m, o); }
  reply("OK KEY set");
}
static void absAt(long x, long y) { ax = constrain(x, 0, 32767); ay = constrain(y, 0, 32767); if (bleOn()) blelink::abs(ax, ay); else Abs->at(ax, ay); delay(1); }
static uint8_t btnNow = 0;                    // the button as we last set it
static void press(bool d) {
  pressedAt = d ? max(1UL, millis()) : 0; btnNow = d ? 1 : 0;
  bool ble = bleOn();
  if (ble) blelink::rel(btnNow, 0, 0);
  if (!ble || !d) {                           // a press goes to one link; a release goes to both, so neither can stay down
    if (Abs) { Abs->rel(d ? 1 : 0, 0, 0); }
    else { if (d) Rel->press(MOUSE_LEFT); else Rel->release(MOUSE_LEFT); }
  }
  delay(2);
}
static void relStep(int8_t x, int8_t y) { if (bleOn()) blelink::rel(btnNow, x, y); else Rel->move(x, y, 0); delay(stepMs); }
static void moveBy(long dx, long dy) {
  while (dx != 0 || dy != 0) {
    int8_t sx = (int8_t)constrain(dx, -chunk, chunk), sy = (int8_t)constrain(dy, -chunk, chunk);
    relStep(sx, sy); dx -= sx; dy -= sy;
  }
}
static void moveOver(long dx, long dy, long ms) {
  long steps = max(1L, ms / max(1, stepMs)), mx = 0, my = 0;
  for (long i = 1; i <= steps; i++) {
    long sx = dx * i / steps - mx, sy = dy * i / steps - my;
    if (sx == 0 && sy == 0) { delay(stepMs); continue; }
    while (sx != 0 || sy != 0) {
      int8_t a = (int8_t)constrain(sx, -127, 127), b = (int8_t)constrain(sy, -127, 127);
      relStep(a, b); sx -= a; sy -= b; mx += a; my += b;
    }
  }
}
static void home() { press(false); for (int i = 0; i < 40; i++) relStep(-127, -127); delay(20); }
static void absDrag(long x1, long y1, long x2, long y2, long ms) {
  absAt(x1, y1); delay(settleMs); press(true); delay(holdMs);
  long steps = max(1L, ms);
  for (long i = 1; i <= steps; i++) absAt(x1 + (x2 - x1) * i / steps, y1 + (y2 - y1) * i / steps);
  delay(holdMs); press(false);
}

static bool needAbs() { if (!Abs) { reply("ERR needs MODE abs"); return false; } return true; }
static bool needRel() { if (!Rel) { reply("ERR needs MODE rel"); return false; } return true; }

static void runOne(String l) {
  l.trim(); if (l.length() == 0) return;
  int sp = l.indexOf(' ');
  String v = (sp < 0 ? l : l.substring(0, sp)); v.toUpperCase();
  String rest = (sp < 0 ? String("") : l.substring(sp + 1)); rest.trim();
  if (v == "KEY" || v == "KEY?") { keyCmd(v, rest); return; }
#ifdef FINGER_BLE
  if (v == "BLE?" || v == "BLE") {
    rest.toLowerCase();
    if (rest == "forget") {
      if (!fromUsb) { reply("ERR BLE forget: USB serial only"); return; }
      blelink::forget(); reply("OK BLE forgot every phone"); return;
    }
    if (rest.length()) { reply("ERR BLE? | BLE forget"); return; }
    char n[32]; pet_setupSsid(n, sizeof n);
    reply(String("OK BLE ") + bleWord() + " name=" + n + " every=" + String(blelink::intervalMs()) + "ms phones=" + String(blelink::bonds()) + " heap=" + String(ESP.getFreeHeap())); return;
  }
#endif
  if (v == "LED") {
    ledOn = rest != "0" && rest != "off"; prefs.putBool("led", ledOn);
    reply(ledOn ? "OK LED on" : "OK LED off"); return;
  }
  if (v == "MODE") {
    rest.toLowerCase();
    if (rest != "abs" && rest != "rel") { reply("ERR MODE abs|rel"); return; }
    prefs.putString("mode", rest); storeExactFloor(); reply("OK MODE " + rest + " (restarting)");
    Serial.flush(); delay(300); ESP.restart(); return;
  }
  long a[5] = {0, 0, 0, 0, 0}; int n = 0, i = 0;
  while (n < 5 && i < (int)rest.length()) {
    while (i < (int)rest.length() && rest[i] == ' ') i++;
    if (i >= (int)rest.length()) break;
    int j = i; while (j < (int)rest.length() && rest[j] != ' ') j++;
    a[n++] = rest.substring(i, j).toInt(); i = j;
  }
#ifdef IOSAYUDANTE
  // Clash Pilot: what the board's own page says (PILOT?), what the app tells it (PILOT state=...), and the gate: until
  // a finger accepts the warning on the board's screen, and while Stop is pressed there, nothing that moves or presses
  // the phone's pointer runs. U (release) always runs, so a press can never be left down.
  if (v == "PILOT" || v == "PILOT?") { char b[220]; pet_setTapInfo(settleMs, holdMs, stepMs, Abs != nullptr); pet_pilot(v == "PILOT?" ? "" : rest.c_str(), fromUsb, b, sizeof b); reply(b); return; }
  if (v == "A" || v == "AT" || v == "AD" || v == "RM" || v == "M" || v == "H" || v == "T" || v == "G" || v == "D" || v == "C") {
    const int gate = pet_pilotGate();
    if (gate) { pet_pilotRefused(); reply(gate == 1 ? "ERR ban-warning: accept on the board" : "ERR stopped: press Start on the board"); return; } }
#endif
  if (v == "P") {
    String w = WiFi.isConnected() ? WiFi.localIP().toString() + " net=" + WiFi.SSID() + " rssi=" + String(WiFi.RSSI()) : String("no-wifi");
    reply(String(auth.keyed ? "OK finger 4 usb " : "OK finger 3 usb ") + (Abs ? "abs " : "rel ") + w + " up=" + String(millis() / 1000) + " n=" + String(nCmds) + (USB ? " host=yes" : " host=no")
#ifdef FINGER_BLE
          + " ble=" + bleWord()
#endif
          ); return; }
  else if (v == "R")  { storeExactFloor(); reply("OK R (restarting)"); Serial.flush(); delay(300); ESP.restart(); return; }
  else if (v == "A")  { if (!needAbs()) return; if (n < 2) { reply("ERR A x y"); return; } absAt(a[0], a[1]); }
  else if (v == "AT") { if (!needAbs()) return; if (n < 2) { reply("ERR AT x y"); return; } absAt(a[0], a[1]); delay(settleMs); press(true); delay(holdMs); press(false); }
  else if (v == "TP") { if (n < 2) { reply("ERR TP settle hold"); return; } settleMs = constrain(a[0], 0, 100); holdMs = constrain(a[1], 1, 500); }
  else if (v == "AD") { if (!needAbs()) return; if (n < 5) { reply("ERR AD x1 y1 x2 y2 ms"); return; } absDrag(a[0], a[1], a[2], a[3], a[4]); }
  // RM dx dy: a plain relative nudge through the absolute board's second report (Dec 20 2026 test: does iOS still move
  // the pointer for ordinary mouse motion when it ignores the absolute reports?)
  else if (v == "RM" && Abs) { if (n < 2) { reply("ERR RM dx dy"); return; }
    long dx = a[0], dy = a[1]; while (dx || dy) { int8_t sx = (int8_t)constrain(dx, -8, 8), sy = (int8_t)constrain(dy, -8, 8); if (bleOn()) blelink::rel(btnNow, sx, sy); else Abs->rel(0, sx, sy); dx -= sx; dy -= sy; delay(4); } }
  else if (v == "M")  { if (!needRel()) return; if (n < 2) { reply("ERR M dx dy"); return; } moveBy(a[0], a[1]); }
  else if (v == "K")  { if (n < 1) { reply("ERR K n"); return; } chunk = constrain(a[0], 1, 127); }
  else if (v == "S")  { if (n < 1) { reply("ERR S stepms"); return; } stepMs = constrain(a[0], 1, 50); }
  else if (v == "H")  { if (!needRel()) return; home(); }
  else if (v == "T")  { if (!needRel()) return; if (n < 2) { reply("ERR T x y"); return; } home(); moveBy(a[0], a[1]); delay(30); press(true); delay(40); press(false); }
  else if (v == "G")  { if (!needRel()) return; if (n < 5) { reply("ERR G x1 y1 x2 y2 ms"); return; }
    home(); moveBy(a[0], a[1]); delay(30); press(true); delay(60); moveOver(a[2] - a[0], a[3] - a[1], a[4]); delay(40); press(false); }
  else if (v == "D")  press(true);
  else if (v == "U")  press(false);
  else if (v == "C")  { press(true); delay(40); press(false); }
  else if (v == "W")  delay(constrain(a[0], 0, 2000));
#ifdef IOSAYUDANTE
  else if (v == "PET?") { char b[640]; pet_debug(b, sizeof b); reply(b); return; }
  // the settings a person may change (name, language, sound, light, 12/24 h clock, background): from the app over
  // Wi-Fi or Bluetooth, or the cable. "CFG?" reads them, "CFG key=value" changes one.
  else if (v == "CFG" || v == "CFG?") { char b[260]; pet_cfg(v == "CFG?" ? "" : rest.c_str(), b, sizeof b); reply(b); return; }
  // a finger that is not there, for driving and timing the screens from the Mac. USB serial only: what the screen asks
  // a person to accept must not be answerable from the phone or the network.
  else if (v == "PETTAP" || v == "PETDRAG") {
    if (!fromUsb) { reply("ERR " + v + ": USB serial only"); return; }
    if (v == "PETTAP") { if (n < 2) { reply("ERR PETTAP x y [ms]"); return; } pet_demoTouch(a[0], a[1], a[0], a[1], n > 2 ? a[2] : 70); }
    else { if (n < 5) { reply("ERR PETDRAG x1 y1 x2 y2 ms"); return; } pet_demoTouch(a[0], a[1], a[2], a[3], a[4]); }
    reply("OK " + l); return; }
  else if (v == "PETSW") { pet_demoSwipe(); reply("OK"); return; }   // a scripted page swipe, to time swipe frames without a finger   // what the pet's board sees (chips, touch, power key)
#endif
  else { reply("ERR unknown " + l); return; }
  if (bleOn()) blelink::flush();               // the last position of this command is on its way before we say OK
  nCmds++; blueUntil = millis() + 60;
  if (v == "AT" || v == "AD" || v == "T" || v == "G" || v == "C" || v == "D") lastTouch = millis();
#ifdef IOSAYUDANTE
  if (v == "AT" || v == "T") pet_boardTapped(false); else if (v == "AD" || v == "G") pet_boardTapped(true);
#endif
  reply("OK " + l);
}

static void runAll(const String& all);
static void run(const String& in) {    // "#id " first: run once per id (a resent packet gets the same reply)
  if (in.startsWith("#")) {
    int sp = in.indexOf(' '); String id = sp < 0 ? in : in.substring(0, sp);
    if (id == lastId) { lastReply = lastIdReply; return; }
    runAll(sp < 0 ? String("") : in.substring(sp + 1));
    lastId = id; lastIdReply = lastReply; return;
  }
  runAll(in);
}
static void runAll(const String& all) {   // several commands split by ';'
  int s = 0; String last;
  while (s <= (int)all.length()) {
    int e = all.indexOf(';', s); if (e < 0) e = all.length();
    runOne(all.substring(s, e));
    if (lastReply.startsWith("ERR")) return;
    s = e + 1;
  }
}

// One packet from the network (UDP 4210). A board with a key runs only v4 packets with a good tag and a new counter.
static void runNet(const char* buf, size_t n) {
  fa::Parsed p; bool first = false;
  switch (auth.check(buf, n, p, first)) {
    case fa::PLAIN:     run(String(buf)); return;
    case fa::NEED_TAG:  lastReply = "ERR auth: this board takes signed packets only (v4)"; return;
    case fa::BAD_TAG:   lastReply = "ERR auth"; return;
    case fa::OLD:       lastReply = "ERR old"; return;
    case fa::DUPLICATE: lastReply = v4Reply; return;
    case fa::RUN:
      if (first) storeFloor(auth.floorFor());     // first packet after a quiet spell: store the floor before acting
      lastReply = "OK"; runAll(String(p.cmds)); v4Reply = lastReply; return;
  }
}

static String esc(const String& s) { String o; for (char ch : s) { if (ch == '<') o += "&lt;"; else if (ch == '&') o += "&amp;"; else o += ch; } return o; }

#ifdef IOSAYUDANTE
#include <Update.h>
#include "update_sig.h"
#if __has_include("pet/update_pubkey.h")
#include "pet/update_pubkey.h"   // UPDATE_PUBKEY[65]: written by make-iosayudante.sh from ~/.config/iosayudante-sign
#define HAVE_UPDATE_KEY 1
#endif
// Wi-Fi update page (Dec 20 2026, Isidro: "add the wifi update page"): /update on the home Wi-Fi
// (http://iosayudante-xxxx.local/update) or on the setup network (http://192.168.4.1/update). The gift has no password,
// so whoever updates must HOLD the board (review A3, Dec 20 2026):
//   - opening the page only asks for the PWR button (Zumbi holds up "press PWR"); a short PWR press then puts a new
//     4-digit code on Zumbi's sign for 3 minutes, one use, 3 wrong tries and it is gone;
//   - wrong codes count across codes: 6 wrong in 10 minutes lock /update until PWR is pressed (kept over a restart);
//   - the file must be signed: the app image + a 72-byte trailer (src/update_sig.h), ECDSA P-256 over its SHA-256,
//     checked as it streams in, before Update.end(). Unsigned, wrong-key, cut-off or broken uploads are thrown away
//     and the old firmware keeps running. Only an ESP32 app image is taken (never the merged flasher image).
static char updCode[8] = ""; static unsigned long updCodeAt = 0, updFailAt = 0, updArmAt = 0; static int updTries = 0;
static unsigned long updWrongAt[6] = {0}; static int updWrongN = 0;   // the last 6 wrong codes (any code)
static bool updLocked = false; static uint32_t updPwrSeen = 0;
static bool updGo = false, updOk = false; static String updErr; static size_t updTotal = 0;
static upsig::SigSplitter updSplit; static psa_hash_operation_t updHash;
static const char* PAGE_HEAD = "<meta name=viewport content='width=device-width'><body style='font-family:-apple-system,sans-serif;"
  "padding:20px;background:#0e0f13;color:#eee;max-width:520px;margin:auto'>";
static bool updCodeLive() { return updCode[0] && millis() - updCodeAt < 180000; }
static bool updArmed() { return updArmAt && millis() - updArmAt < 180000; }
static void updSign() {   // what Zumbi holds up: the code, "press PWR", "locked: press PWR", or nothing
  if (updCodeLive()) pet_setUpdate(updCode, -1);
  else if (updArmed()) pet_setUpdate("PWR", updLocked ? -4 : -3);
  else pet_setUpdate("", -1);
}
static void updHide() { updCode[0] = 0; updSign(); }
static void updFail(const String& why) {
  if (updGo) { Update.abort(); psa_hash_abort(&updHash); }
  updGo = false; updErr = why; pet_setUpdate("x", -2); updFailAt = max(1UL, millis()); }
static void updWrong() {   // one more wrong code; 6 within 10 minutes lock the page until PWR
  updWrongAt[updWrongN % 6] = max(1UL, millis()); updWrongN++;
  if (updWrongN >= 6 && millis() - updWrongAt[updWrongN % 6] < 600000) { updLocked = true; prefs.putBool("updLock", true); updCode[0] = 0; }
}
static bool updSigOk(const uint8_t hash[32], const uint8_t sig[64]) {
#ifdef HAVE_UPDATE_KEY
  static psa_key_id_t kid = 0;
  if (!kid) {
    if (psa_crypto_init() != PSA_SUCCESS) return false;
    psa_key_attributes_t a = PSA_KEY_ATTRIBUTES_INIT;
    psa_set_key_type(&a, PSA_KEY_TYPE_ECC_PUBLIC_KEY(PSA_ECC_FAMILY_SECP_R1)); psa_set_key_bits(&a, 256);
    psa_set_key_usage_flags(&a, PSA_KEY_USAGE_VERIFY_HASH); psa_set_key_algorithm(&a, PSA_ALG_ECDSA(PSA_ALG_SHA_256));
    if (psa_import_key(&a, UPDATE_PUBKEY, sizeof UPDATE_PUBKEY, &kid) != PSA_SUCCESS) { kid = 0; return false; }
  }
  return psa_verify_hash(kid, PSA_ALG_ECDSA(PSA_ALG_SHA_256), hash, 32, sig, 64) == PSA_SUCCESS;
#else
  (void)hash; (void)sig; return false;    // built without the public key: no update can be checked, so none is taken
#endif
}
static void updTick() {   // from loop()
  uint32_t pc = pet_pwrPresses();
  if (pc != updPwrSeen) {          // PWR pressed: unlock, and if the page asked for it, a new code
    updPwrSeen = pc;
    if (updLocked) { updLocked = false; updWrongN = 0; prefs.putBool("updLock", false); }
    if (updArmed() && !updGo) {
      snprintf(updCode, sizeof updCode, "%04u", (unsigned)(esp_random() % 10000)); updCodeAt = millis(); updTries = 0; updFailAt = 0;
    }
    if (!updGo && !updFailAt) updSign();
  }
  if (updCode[0] && !updGo && millis() - updCodeAt >= 180000) updHide();   // an unused code runs out after 3 min
  if (updArmAt && !updArmed()) { updArmAt = 0; if (!updGo && !updFailAt) updSign(); }
  if (updFailAt && millis() - updFailAt > 8000) { updFailAt = 0; updSign(); }   // the "didn't work" sign goes after 8 s
}
static bool updWrite(const uint8_t* b, size_t n) {
  if (psa_hash_update(&updHash, b, n) != PSA_SUCCESS) return false;
  return Update.write((uint8_t*)b, n) == n;
}
static void addUpdatePage() {
  static bool once = false; if (once) return; once = true;
  updLocked = prefs.getBool("updLock", false); updPwrSeen = pet_pwrPresses();
  web.on("/update", HTTP_GET, []() {
    if (updGo) { web.send(409, "text/plain", "An update is installing right now."); return; }
    updArmAt = max(1UL, millis()); if (!updFailAt) updSign();   // never makes a code: only the PWR button does
    String state = updLocked
      ? "<p style='color:#f88'><b>Updates are locked</b> after too many wrong codes. Press the <b>PWR</b> button on the board once to unlock.</p>"
      : String("");
    web.send(200, "text/html", String(PAGE_HEAD) +
      "<h2>iosayudante update</h2><p>This board runs version <b>" IOSAYUDANTE_VERSION "</b>.</p>" + state +
      "<p style='color:#aaa'>1. Press the board's <b>PWR</b> button once: Zumbi holds up a 4-digit code (it works once, for 3 "
      "minutes).<br>2. Pick the update file (iosayudante-update-x.y.z.bin) and type the code. Only signed iosayudante "
      "updates are taken. Keep the board plugged in until it restarts.</p>"
      "<p>Update file<br><input id=f type=file accept='.bin' style='font-size:16px;margin:8px 0'></p>"
      "<p>Code on the screen<br><input id=c inputmode=numeric maxlength=4 autocomplete=off style='font-size:28px;width:140px;letter-spacing:6px'></p>"
      "<button id=b style='font-size:18px;padding:10px 22px'>Update</button><p id=m></p>"
      "<script>b.onclick=function(){var x=f.files[0];if(!x){m.textContent='Pick the update file first.';return}"
      "if(!/^[0-9]{4}$/.test(c.value)){m.textContent='Press PWR on the board, then type the 4 digits on the screen.';return}"
      "var r=new XMLHttpRequest(),d=new FormData();d.append('fw',x);b.disabled=true;m.textContent='Sending...';"
      "r.upload.onprogress=function(e){if(e.lengthComputable)m.textContent='Sending '+Math.round(e.loaded*100/e.total)+'%'};"
      "r.onload=function(){m.textContent=r.responseText;b.disabled=r.status==200};"
      "r.onerror=function(){m.textContent='The board dropped off. If Zumbi says Done, it worked; otherwise reload and try again.';b.disabled=false};"
      "r.open('POST','/update?code='+c.value+'&size='+x.size);r.send(d)}</script>");
  });
  web.on("/update", HTTP_POST, []() {
    if (updOk) {
      web.send(200, "text/plain", "Updated. The board restarts now; Zumbi is back in about 10 seconds.");
      pet_setUpdate("x", 101); storeExactFloor(); delay(1500); ESP.restart();
    }
    web.send(400, "text/plain", updErr.length() ? updErr : String("Nothing was installed. Reload the page and try again."));
  }, []() {
    HTTPUpload& u = web.upload();
    if (u.status == UPLOAD_FILE_START) {
      updOk = false; updGo = false; updErr = "";
      if (updLocked) { updErr = "Updates are locked after too many wrong codes. Press the PWR button on the board, then reload this page."; return; }
      if (!updCodeLive()) { updErr = "No code yet (or it ran out). Press the PWR button on the board once, then type the code Zumbi holds up."; return; }
      if (web.arg("code") != String(updCode)) {
        updWrong();
        if (updLocked) { updSign(); updErr = "Too many wrong codes: updates are locked. Press the PWR button on the board to unlock."; }
        else if (++updTries >= 3) { updHide(); updErr = "Wrong code 3 times. Press PWR on the board for a new one."; }
        else updErr = "Wrong code: type the 4 digits Zumbi is holding up.";
        return;
      }
      updHide();                                  // one use only
#ifndef HAVE_UPDATE_KEY
      updFail("This board was built without the update key, so it can't check an update. Use the flasher."); return;
#endif
      updTotal = (size_t)web.arg("size").toInt();
      updSplit.reset(); updHash = psa_hash_operation_init();
      if (psa_crypto_init() != PSA_SUCCESS || psa_hash_setup(&updHash, PSA_ALG_SHA_256) != PSA_SUCCESS) { updFail("Can't start the update (hash)."); return; }
      if (!Update.begin(UPDATE_SIZE_UNKNOWN, U_FLASH)) { psa_hash_abort(&updHash); updFail(String("Can't start the update: ") + Update.errorString()); return; }
      updGo = true; pet_setUpdate("x", 0);
    } else if (u.status == UPLOAD_FILE_WRITE && updGo) {
      if (u.totalSize == 0) {                     // the first piece: an ESP32 app image (0xE9) with an app description
        const uint8_t* b = u.buf;                 // (magic 0xABCD5432 at byte 32): the merged flasher image is refused
        if (u.currentSize < 48 || b[0] != 0xE9 || b[32] != 0x32 || b[33] != 0x54 || b[34] != 0xCD || b[35] != 0xAB) {
          updFail("That isn't an iosayudante update file. Use iosayudante-update-x.y.z.bin (not the flasher file)."); return; }
      }
      if (!updSplit.feed(u.buf, u.currentSize, updWrite)) { updFail(String("Writing failed: ") + Update.errorString()); return; }
      if (updTotal) pet_setUpdate("x", (int)min((size_t)99, (u.totalSize + u.currentSize) * 100 / updTotal));
    } else if (u.status == UPLOAD_FILE_END && updGo) {
      uint8_t h[32]; size_t hl = 0;
      bool signedOk = updSplit.haveTrailer() && psa_hash_finish(&updHash, h, sizeof h, &hl) == PSA_SUCCESS && hl == 32
                      && updSigOk(h, updSplit.signature());
      if (!signedOk) { updFail("That file isn't a signed iosayudante update (or it was damaged). Nothing changed."); return; }
      updGo = false;
      if (Update.end(true)) updOk = true; else updFail(String("The file was damaged, nothing changed: ") + Update.errorString());
    } else if (u.status == UPLOAD_FILE_ABORTED && updGo) {
      updFail("The upload was cut off. Nothing changed; try again.");
    }
  });
}
#endif

#ifndef IOSAYUDANTE
// App updates (Dec 21 2026): Clash Pilot carries a signed update and sends it to POST /api/update. The board takes it
// only (1) within 3 minutes of a press of its BOOT button after the app asked (POST /api/update/ask: the LED blinks
// blue while it waits, steady blue once pressed), and (2) when the ECDSA P-256 signature over the app image checks out
// against the same public key as the iosayudante gifts (make-iosayudante.sh key; the private key never leaves the Mac).
#include <Update.h>
#include "update_sig.h"
#if __has_include("pet/update_pubkey.h")
#include "pet/update_pubkey.h"
#define HAVE_UPDATE_KEY 1
#endif
static unsigned long fuAskAt = 0, fuBootAt = 0;
static bool fuGo = false, fuOk = false; static String fuErr; static upsig::SigSplitter fuSplit; static psa_hash_operation_t fuHash;
static bool fuAsking() { return fuAskAt && millis() - fuAskAt < 120000; }
static bool fuArmed() { return fuBootAt && millis() - fuBootAt < 180000; }
static bool fuSigOk(const uint8_t hash[32], const uint8_t sig[64]) {
#ifdef HAVE_UPDATE_KEY
  static psa_key_id_t kid = 0;
  if (!kid) {
    if (psa_crypto_init() != PSA_SUCCESS) return false;
    psa_key_attributes_t a = PSA_KEY_ATTRIBUTES_INIT;
    psa_set_key_type(&a, PSA_KEY_TYPE_ECC_PUBLIC_KEY(PSA_ECC_FAMILY_SECP_R1)); psa_set_key_bits(&a, 256);
    psa_set_key_usage_flags(&a, PSA_KEY_USAGE_VERIFY_HASH); psa_set_key_algorithm(&a, PSA_ALG_ECDSA(PSA_ALG_SHA_256));
    if (psa_import_key(&a, UPDATE_PUBKEY, sizeof UPDATE_PUBKEY, &kid) != PSA_SUCCESS) { kid = 0; return false; }
  }
  return psa_verify_hash(kid, PSA_ALG_ECDSA(PSA_ALG_SHA_256), hash, 32, sig, 64) == PSA_SUCCESS;
#else
  (void)hash; (void)sig; return false;
#endif
}
static void fuFail(const String& why) { if (fuGo) { Update.abort(); psa_hash_abort(&fuHash); } fuGo = false; fuErr = why; }
static bool fuWrite(const uint8_t* b, size_t n) {
  if (psa_hash_update(&fuHash, b, n) != PSA_SUCCESS) return false;
  return Update.write((uint8_t*)b, n) == n;
}
static void addAppUpdate() {
  web.on("/api/update/ask", HTTP_POST, []() {
    fuAskAt = max(1UL, millis()); fuBootAt = 0;
    web.send(200, "application/json", "{\"ok\":true,\"say\":\"Press the board's BOOT button once (the light blinks blue).\"}");
  });
  web.on("/api/update", HTTP_POST, []() {
    if (fuOk) { web.send(200, "application/json", "{\"ok\":true,\"say\":\"Updated. The board restarts now.\"}"); storeExactFloor(); delay(1200); ESP.restart(); }
    String e = fuErr.length() ? fuErr : String("Nothing was installed.");
    e.replace("\"", "'"); web.send(400, "application/json", "{\"ok\":false,\"say\":\"" + e + "\"}");
  }, []() {
    HTTPUpload& u = web.upload();
    if (u.status == UPLOAD_FILE_START) {
      fuOk = false; fuGo = false; fuErr = "";
      if (!fuArmed()) { fuErr = "Press the board's BOOT button first (ask again from the app, then press it within 2 minutes)."; return; }
#ifndef HAVE_UPDATE_KEY
      fuFail("This board was built without the update key. Update it from the Mac."); return;
#endif
      fuSplit.reset(); fuHash = psa_hash_operation_init();
      if (psa_crypto_init() != PSA_SUCCESS || psa_hash_setup(&fuHash, PSA_ALG_SHA_256) != PSA_SUCCESS) { fuFail("Can't start the update (hash)."); return; }
      if (!Update.begin(UPDATE_SIZE_UNKNOWN, U_FLASH)) { psa_hash_abort(&fuHash); fuFail(String("Can't start the update: ") + Update.errorString()); return; }
      fuGo = true;
    } else if (u.status == UPLOAD_FILE_WRITE && fuGo) {
      if (u.totalSize == 0) {
        const uint8_t* b = u.buf;
        if (u.currentSize < 48 || b[0] != 0xE9 || b[32] != 0x32 || b[33] != 0x54 || b[34] != 0xCD || b[35] != 0xAB) { fuFail("That isn't a board update file."); return; }
      }
      if (!fuSplit.feed(u.buf, u.currentSize, fuWrite)) { fuFail(String("Writing failed: ") + Update.errorString()); return; }
    } else if (u.status == UPLOAD_FILE_END && fuGo) {
      uint8_t h[32]; size_t hl = 0;
      bool ok = fuSplit.haveTrailer() && psa_hash_finish(&fuHash, h, sizeof h, &hl) == PSA_SUCCESS && hl == 32 && fuSigOk(h, fuSplit.signature());
      if (!ok) { fuFail("That update isn't signed by us (or it was damaged). Nothing changed."); return; }
      fuGo = false; fuBootAt = 0;
      if (Update.end(true)) fuOk = true; else fuFail(String("The file was damaged, nothing changed: ") + Update.errorString());
    } else if (u.status == UPLOAD_FILE_ABORTED && fuGo) fuFail("The upload was cut off. Nothing changed; try again.");
  });
}
#endif

static String jesc(const String& s) {   // a string inside JSON quotes
  String o; for (char ch : s) { if (ch == '"' || ch == '\\') { o += '\\'; o += ch; } else if ((uint8_t)ch < 0x20) o += ' '; else o += ch; } return o;
}
static void setupPortal() {
  WiFi.mode(WIFI_AP);
#ifdef IOSAYUDANTE
  char apName[32]; pet_setupSsid(apName, sizeof apName);
  WiFi.softAP(apName); pet_setPortal(apName);
#else
  WiFi.softAP("Clash Finger Setup");
#endif
  web.on("/", []() {
    web.send(200, "text/html",
      "<meta name=viewport content='width=device-width'><body style='font-family:sans-serif;padding:20px'>"
#ifdef IOSAYUDANTE
      "<h2>iosayudante Wi-Fi</h2><form action=/save method=post>"
#else
      "<h2>Clash Finger Wi-Fi</h2><form action=/save method=post>"
#endif
      "Wi-Fi name<br><input name=s style='width:100%;font-size:18px'><br><br>"
      "Password<br><input name=p type=password style='width:100%;font-size:18px'><br><br>"
      "<button style='font-size:18px'>Save</button></form>"
#ifdef IOSAYUDANTE
      "<p style='margin-top:28px'><a href=/update>Update Zumbi's firmware</a></p>"
#endif
      );
  });
  web.on("/save", HTTP_POST, []() {
    prefs.putString("ssid", web.arg("s")); prefs.putString("pass", web.arg("p"));
    web.send(200, "text/html", "<body style='font-family:sans-serif;padding:20px'>Saved. Restarting and joining " + esc(web.arg("s")) + "...");
    delay(800); ESP.restart();
  });
#ifdef IOSAYUDANTE
  addUpdatePage();
#endif
  web.begin();
#ifdef IOSAYUDANTE
  Serial.println("Setup network '" + WiFi.softAPSSID() + "' open: join it and go to http://192.168.4.1");
#else
  Serial.println("Setup network 'Clash Finger Setup' open: join it and go to http://192.168.4.1");
#endif
}

static bool haveNets = false;      // a network is saved (read once at start; /wifi sets it too)
static String netName(int i) { return prefs.getString(i == 0 ? "ssid" : "ssid2", ""); }
static String netPass(int i) { return prefs.getString(i == 0 ? "pass" : "pass2", ""); }
// On/off switch per saved network (Isidro, Dec 21 2026: "can you flash a new firmware with on/off buttons to our
// networks?"): a network switched off is never joined, so the hotspot can be tested at home without touching the router.
static bool netOn(int i) { return prefs.getBool(i == 0 ? "on0" : "on1", true); }
// Try each saved network in turn, `ms` each; true once one is joined.
static bool joinSaved(unsigned long ms) {
  for (int i = 0; i < 2; i++) {
    String s = netName(i); if (!s.length() || !netOn(i)) continue;
    WiFi.disconnect(); WiFi.begin(s.c_str(), netPass(i).c_str());
    unsigned long t0 = millis(); while (!WiFi.isConnected() && millis() - t0 < ms) delay(100);
    if (WiFi.isConnected()) { Serial.println("Joined " + s + " as " + WiFi.localIP().toString()); return true; }
  }
  return false;
}

static String netSwitch(int i, const char* label) {
  String n = netName(i); bool on = netOn(i);
  if (!n.length()) return String("<p>") + label + ": <b>none yet</b></p>";
  return String("<form action=/net method=post style='margin:10px 0'>") + label + ": <b>" + esc(n) + "</b> &nbsp;"
    "<input type=hidden name=i value=" + i + "><input type=hidden name=on value=" + (on ? "0" : "1") + ">"
    "<button style='font-size:16px;padding:6px 14px;border-radius:8px;border:0;color:#fff;background:" + (on ? "#1f8f4e'>On" : "#8a2a2a'>Off") +
    "</button> <span style='color:#888'>(tap to switch " + (on ? "off" : "on") + ")</span></form>";
}

#ifdef IOSAYUDANTE
// The Clash Pilot app looks for a board called "clash-finger.local" and for nothing else, so it never found a board
// that only answers as "iosayudante-xxxx.local" (found Dec 25 2026, Isidro: "board still doesnt work with clash
// pilot?"). So this board answers to that name too, unless another board on the network already has it.
#include <mdns.h>
static void aliasName() {
  mdns_delegate_hostname_remove("clash-finger");
  if (WiFi.getMode() != WIFI_STA || !WiFi.isConnected()) return;
  esp_ip4_addr_t other;
  if (mdns_query_a("clash-finger", 700, &other) == ESP_OK && other.addr != (uint32_t)WiFi.localIP()) return;
  mdns_ip_addr_t a; memset(&a, 0, sizeof a);
  a.addr.type = ESP_IPADDR_TYPE_V4; a.addr.u_addr.ip4.addr = (uint32_t)WiFi.localIP();
  mdns_delegate_hostname_add("clash-finger", &a);
}
#else
static void aliasName() {}
#endif

static void startCommands() {
  MDNS.begin(HOST_NAME); aliasName();
  web.on("/wifi", HTTP_GET, []() {
    web.send(200, "text/html",
      "<meta name=viewport content='width=device-width'><body style='font-family:-apple-system,sans-serif;padding:20px;background:#0e0f13;color:#eee'>"
      "<h2>" BOARD_TITLE ": networks</h2>" + netSwitch(0, "Home Wi-Fi") + netSwitch(1, "Hotspot") +
      "<p style='color:#aaa'>Now on: <b>" + esc(WiFi.isConnected() ? WiFi.SSID() : String("its own network")) + "</b>. A network switched off is never joined; switch both off and the board makes its own.</p><h3>Phone hotspot</h3>"
      + String(strlen(AP_PASS) >= 8 ? "<p>Board's own Wi-Fi (when it finds neither): <b>Clash Finger</b>, password <b>" + String(AP_PASS) + "</b></p>" : String("")) +
      "<p style='color:#aaa'>Type your iPhone's Personal Hotspot name (Settings &gt; General &gt; About &gt; Name) and its Wi-Fi password. "
      "Turn on Maximize Compatibility in Personal Hotspot.</p><form action=/wifi method=post>"
      "Hotspot name<br><input name=s style='width:100%;font-size:18px' autocapitalize=off><br><br>"
      "Hotspot password<br><input name=p type=password style='width:100%;font-size:18px'><br><br>"
      "<button style='font-size:18px;padding:8px 18px'>Save hotspot</button></form>"
      "<h3 style='margin-top:30px'>Home Wi-Fi</h3><p style='color:#aaa'>New router or new Wi-Fi password? Type it here; no button reset needed.</p>"
      "<form action=/home method=post>Home Wi-Fi name<br><input name=s style='width:100%;font-size:18px' autocapitalize=off><br><br>"
      "Home Wi-Fi password<br><input name=p type=password style='width:100%;font-size:18px'><br><br>"
      "<button style='font-size:18px;padding:8px 18px'>Save home Wi-Fi</button></form>");
  });
  // JSON API for the Clash Pilot app (Dec 21 2026): everything the pages do, for the app's Board tab. Passwords go in,
  // never out: no route returns a saved password.
  web.on("/api/status", HTTP_GET, []() {
    bool sta = WiFi.isConnected();
    String j = String("{\"board\":\"") + BOARD_TITLE + "\",\"version\":\"" FW_VERSION "\",\"net\":\"" + jesc(sta ? WiFi.SSID() : String("")) +
      "\",\"own\":" + (sta ? "false" : "true") + ",\"ip\":\"" + (sta ? WiFi.localIP().toString() : WiFi.softAPIP().toString()) +
      "\",\"rssi\":" + String(sta ? WiFi.RSSI() : 0) +
      ",\"home\":{\"name\":\"" + jesc(netName(0)) + "\",\"on\":" + (netOn(0) ? "true" : "false") + "}" +
      ",\"hotspot\":{\"name\":\"" + jesc(netName(1)) + "\",\"on\":" + (netOn(1) ? "true" : "false") + "}" +
      ",\"keyed\":" + (auth.keyed ? "true" : "false") + ",\"lastTap\":" + String(lastTouch ? (long)((millis() - lastTouch) / 1000) : -1L) +
      ",\"up\":" + String(millis() / 1000) +
#ifndef IOSAYUDANTE
      ",\"update\":{\"asking\":" + (fuAsking() ? "true" : "false") + ",\"armed\":" + (fuArmed() ? "true" : "false") + "}" +
#endif
      "}";
    web.send(200, "application/json", j);
  });
  web.on("/api/net", HTTP_POST, []() {
    int i = web.arg("i").toInt(); bool on = web.arg("on") == "1";
    if (i < 0 || i > 1) { web.send(400, "application/json", "{\"ok\":false,\"say\":\"bad network\"}"); return; }
    prefs.putBool(i == 0 ? "on0" : "on1", on);
    bool leaving = !on && WiFi.isConnected() && WiFi.SSID() == netName(i);
    web.send(200, "application/json", String("{\"ok\":true,\"leaving\":") + (leaving ? "true" : "false") + "}");
    if (leaving) { delay(400); WiFi.disconnect(); }
  });
  web.on("/api/wifi", HTTP_POST, []() {   // slot=home|hotspot, s=name, p=password
    String slot = web.arg("slot"); if (!web.arg("s").length() || (slot != "home" && slot != "hotspot")) { web.send(400, "application/json", "{\"ok\":false,\"say\":\"name and slot needed\"}"); return; }
    bool h = slot == "home";
    prefs.putString(h ? "ssid" : "ssid2", web.arg("s")); prefs.putString(h ? "pass" : "pass2", web.arg("p")); prefs.putBool(h ? "on0" : "on1", true); haveNets = true;
    web.send(200, "application/json", "{\"ok\":true}");
  });
  web.on("/api/restart", HTTP_POST, []() { web.send(200, "application/json", "{\"ok\":true}"); storeExactFloor(); delay(500); ESP.restart(); });
#ifndef IOSAYUDANTE
  addAppUpdate();
#endif
  web.on("/home", HTTP_POST, []() {   // Isidro, Dec 21 2026: "had to reset my network so i might have to update my home network settings"
    if (!web.arg("s").length()) { web.send(400, "text/plain", "no name"); return; }
    prefs.putString("ssid", web.arg("s")); prefs.putString("pass", web.arg("p")); prefs.putBool("on0", true); haveNets = true;
    web.send(200, "text/html", "<meta name=viewport content='width=device-width'><body style='font-family:-apple-system,sans-serif;padding:20px;background:#0e0f13;color:#eee'>"
      "Saved home Wi-Fi <b>" + esc(web.arg("s")) + "</b>. The board joins it when it is not on the hotspot (restart the board to join now).");
  });
  web.on("/net", HTTP_POST, []() {
    int i = web.arg("i").toInt(); bool on = web.arg("on") == "1";
    if (i < 0 || i > 1) { web.send(400, "text/plain", "bad network"); return; }
    prefs.putBool(i == 0 ? "on0" : "on1", on);
    bool leaving = !on && WiFi.isConnected() && WiFi.SSID() == netName(i);
    web.send(200, "text/html", "<meta name=viewport content='width=device-width'><body style='font-family:-apple-system,sans-serif;padding:20px;background:#0e0f13;color:#eee'>"
      "<b>" + esc(netName(i)) + "</b> is " + (on ? "on" : "off") + "." +
      (leaving ? String(" The board leaves it now and joins the other network (or makes its own in 20 s). This page will stop answering here.") : String("")) +
      "<p><a style='color:#7cf' href=/wifi>Back</a></p>");
    if (leaving) { delay(400); WiFi.disconnect(); }
  });
  web.on("/wifi", HTTP_POST, []() {
    prefs.putString("ssid2", web.arg("s")); prefs.putString("pass2", web.arg("p")); haveNets = true;
    web.send(200, "text/html", "<meta name=viewport content='width=device-width'><body style='font-family:-apple-system,sans-serif;padding:20px;background:#0e0f13;color:#eee'>"
      "Saved <b>" + esc(web.arg("s")) + "</b>. The board stays on this Wi-Fi now and joins the hotspot when home Wi-Fi is gone.");
  });
#ifdef IOSAYUDANTE
  addUpdatePage();
  web.on("/", []() { web.send(200, "text/html", String(PAGE_HEAD) + "<h2>iosayudante</h2><p>Version <b>" IOSAYUDANTE_VERSION
    "</b></p><p><a href=/update>Update Zumbi's firmware</a></p><p><a href=/wifi>Phone hotspot</a></p>"); });
#else
  web.on("/", []() {   // front page (Isidro, Dec 21 2026: "can we give it a better home?"): state at a glance + the Wi-Fi page
    bool sta = WiFi.isConnected(); unsigned long up = millis() / 1000;
    String row = "<div style='display:flex;justify-content:space-between;padding:10px 0;border-bottom:1px solid #23252d'><span style='color:#9aa'>";
    String mid = "</span><b>", end = "</b></div>";
    String ago = lastTouch ? String((millis() - lastTouch) / 1000) + " s ago" : String("not yet");
    web.send(200, "text/html", String("<meta name=viewport content='width=device-width'><body style='font-family:-apple-system,sans-serif;"
      "padding:20px;background:#0e0f13;color:#eee;max-width:520px;margin:auto'>") +
      "<meta http-equiv=refresh content=10><div style='display:flex;align-items:center;gap:12px'>"
      "<div style='width:14px;height:14px;border-radius:50%;background:" + (sta ? "#2ecc71" : "#f1c40f") + "'></div>"
      "<h2 style='margin:0'>" BOARD_TITLE "</h2></div>"
      "<p style='color:#9aa;margin-top:6px'>" + (sta ? "Ready: Clash Pilot can reach it." : "On its own network: join 'Clash Finger' to reach it.") + "</p>"
      "<div style='background:#16181e;border-radius:14px;padding:4px 16px;margin:18px 0'>" +
      row + "Network" + mid + esc(sta ? WiFi.SSID() : String("Clash Finger (its own)")) + end +
      row + "Address" + mid + (sta ? WiFi.localIP().toString() : WiFi.softAPIP().toString()) + end +
      (sta ? row + "Signal" + mid + String(WiFi.RSSI()) + " dBm" + end : String("")) +
      row + "Last tap" + mid + ago + end +
      row + "Commands" + mid + (auth.keyed ? "signed (key set)" : "open (no key)") + end +
      row + "Up for" + mid + String(up / 3600) + " h " + String(up / 60 % 60) + " min" + end +
      "</div><a href=/wifi style='display:block;text-align:center;background:#2f6fed;color:#fff;text-decoration:none;"
      "padding:14px;border-radius:12px;font-size:18px'>Networks &amp; Wi-Fi</a>"
      "<p style='color:#556;font-size:13px;margin-top:22px'>Commands go to UDP port 4210.</p>");
  });
#endif
  web.begin();
  MDNS.addService("http", "tcp", 80);
  udp.begin(4210);
  if (strlen(OTA_PASS) > 0) {   // Wi-Fi firmware updates only when built with a password
    ArduinoOTA.setHostname(HOST_NAME);
    ArduinoOTA.setPassword(OTA_PASS);
    ArduinoOTA.setMdnsEnabled(false);
    ArduinoOTA.onEnd([]() { storeExactFloor(); });
    ArduinoOTA.begin();
  }
  Serial.println(String("Commands on UDP 4210 at ") + WiFi.localIP().toString() + (auth.keyed ? " (key set: v4 packets only)" : " (no key)"));
}

void setup() {
  pinMode(BTN_PIN, INPUT_PULLUP);
#ifndef IOSAYUDANTE
  pinMode(LED_R, OUTPUT); pinMode(LED_G, OUTPUT); pinMode(LED_B, OUTPUT); led(true, false, false);
#else
  pet_begin();   // the screen wakes at once with the splash; the pet runs in its own task on the other core
#endif
  prefs.begin("finger", false);
  ledOn = prefs.getBool("led", true);
  authBegin();
  if (prefs.getString("mode", "abs") == "rel") { Rel = new USBHIDRelativeMouse(); Rel->begin(); }
  else { Abs = new ComboMouse(); Abs->begin(); }
  Serial.begin(115200);
  // Dec 20 2026: a new USB identity (iOS 27.2.1 on the Duo stopped following the absolute reports of the old one)
#ifdef IOSAYUDANTE
  USB.PID(0x81F4); USB.productName("iosayudante"); USB.begin();
  { char mac[24]; pet_macString(mac, sizeof mac); Serial.printf("iosayudante %s MAC %s\n", IOSAYUDANTE_VERSION, mac); }
#ifdef FINGER_BLE
  { char n[32]; pet_setupSsid(n, sizeof n); if (!blelink::begin(n)) Serial.println("Bluetooth is off (it did not start); the cable and Wi-Fi work as before"); }
#endif
#else
  USB.PID(0x81F3); USB.productName("Clash Finger 2"); USB.begin();
#endif
  // hold BOOT for 3 s at power-on: forget the saved Wi-Fi
  unsigned long t0 = millis();
  while (digitalRead(BTN_PIN) == LOW && millis() - t0 < 3000) delay(10);
  if (millis() - t0 >= 3000) { prefs.remove("ssid"); prefs.remove("pass"); prefs.remove("ssid2"); prefs.remove("pass2"); prefs.remove("on0"); prefs.remove("on1"); Serial.println("Wi-Fi forgotten"); }
  haveNets = netName(0).length() || netName(1).length();
  if (haveNets) {
    WiFi.mode(WIFI_STA); WiFi.setHostname(HOST_NAME);
    WiFi.setSleep(false);   // no Wi-Fi power save: commands arrive without the ~100 ms sleep delay
    WiFi.setAutoReconnect(false);   // loop() picks the network (home or hotspot)
    joinSaved(10000);
    startCommands();        // also when nothing joined yet: loop() keeps trying both networks
  } else setupPortal();
}

static unsigned long lastUsbCmd = 0;   // last command line over USB serial (the safety stop)
static unsigned long lastNetCmd = 0;   // last UDP command (the own-network scan waits for a quiet moment)

void loop() {
  // lost the network (left home, hotspot off): try the saved ones again every 3 s of silence, each for 6 s
  static unsigned long downSince = 0, lostSince = 0; static bool ownNet = false;
  if (haveNets && !ownNet) {
    if (WiFi.isConnected()) lostSince = 0; else if (!lostSince) lostSince = max(1UL, millis());
    if (lostSince && millis() - lostSince > 20000 && strlen(AP_PASS) >= 8) {     // nothing found for 20 s: own network
      ownNet = true; WiFi.disconnect(); WiFi.mode(WIFI_AP); WiFi.softAP("Clash Finger", AP_PASS);
      udp.stop(); udp.begin(4210); Serial.println("Own network 'Clash Finger' at 192.168.4.1");
    }
  }
  // on its own network: look for the saved ones (hotspot, home) every 12 s and go back to them by itself, with no
  // unplugging (Isidro, Dec 21 2026: "Yes, fix it (Recommended)"). A scan pauses the radio ~1.5 s, so it runs only when
  // no tap, drag or command came in the last 2 s.
  if (haveNets && ownNet) {
    static unsigned long lastScan = 0; static bool scanning = false;
    bool quiet = !pressedAt && !(lastTouch && millis() - lastTouch < 2000) && !(lastNetCmd && millis() - lastNetCmd < 2000);
    if (!scanning && quiet && millis() - lastScan > 12000) {
      if (WiFi.getMode() != WIFI_AP_STA) WiFi.mode(WIFI_AP_STA);   // the scan needs the station side; the AP stays up
      scanning = WiFi.scanNetworks(true, false, false, 120) == WIFI_SCAN_RUNNING; lastScan = millis();
    }
    if (scanning) {
      int n = WiFi.scanComplete();
      if (n != WIFI_SCAN_RUNNING) {
        scanning = false; bool seen = false; String a = netName(0), b = netName(1);
        for (int i = 0; i < n && !seen; i++) { String s = WiFi.SSID(i); seen = s.length() && ((s == a && netOn(0)) || (s == b && netOn(1))); }
        WiFi.scanDelete();
        if (seen) {
          Serial.println("A saved network is back: leaving 'Clash Finger'");
          WiFi.softAPdisconnect(true); WiFi.mode(WIFI_STA); WiFi.setSleep(false);
          ownNet = false; lostSince = 0; downSince = max(1UL, millis() - 3001);   // join right away (below)
        }
      }
    }
  }
  if (haveNets && !ownNet) {
    if (WiFi.getMode() == WIFI_STA && !WiFi.isConnected()) {
      if (!downSince) downSince = millis();
      if (millis() - downSince > 3000) {
        if (joinSaved(6000)) { MDNS.end(); MDNS.begin(HOST_NAME); aliasName(); MDNS.addService("http", "tcp", 80); udp.stop(); udp.begin(4210); }
        downSince = 0;
      }
    } else downSince = 0;
  }
  if (pressedAt && millis() - pressedAt > 3000) press(false);          // never leave the finger down
  // safety stop (Isidro, Dec 21 2026: "Yes, send them (Recommended)"): a press held across packets ("D" ... "U") is let
  // go after 1 s with no command over Wi-Fi or USB, so a paused app or a dropped hotspot can't leave a card held.
  // Taps and drags (AT, AD, T, G, C) press and let go inside their own command, so they never reach this.
  if (pressedAt && millis() - pressedAt > 1000 && millis() - max(lastNetCmd, lastUsbCmd) > 1000) { press(false); Serial.println("safety stop: no command for 1 s, released"); }
  { bool on = WiFi.isConnected(); bool blink = (millis() / 300) % 2;     // LED: state at a glance
    if (ownNet) on = true;                                                // own network: steady green too
    if (lastTouch && millis() - lastTouch < 30000) { bool f = (millis() / 250) % 2; ledRaw(false, f, false); }   // game: flash
    else led(!on && blink, on && millis() >= blueUntil, millis() < blueUntil);
#ifndef IOSAYUDANTE
    if (fuAsking()) ledRaw(false, false, (millis() / 200) % 2); else if (fuArmed() || fuGo) ledRaw(false, false, true);
#endif
  }
  web.handleClient();
#ifdef IOSAYUDANTE
  updTick();
  { static int was = -1; const int g = pet_pilotGate();                              // Stop (or the warning) just closed the gate: let go of the phone
    if (g != was) { if (g && pressedAt) press(false); was = g; }
    static unsigned long at = 0; if (millis() - at > 500) { at = millis(); pet_setTapInfo(settleMs, holdMs, stepMs, Abs != nullptr); } }
#endif
#ifdef FINGER_BLE
  blelink::tick();
  { static uint32_t shown = 0xFFFFFFFFu; uint32_t c = blelink::passkey();        // pairing: Zumbi holds up the code
    if (c != shown) { shown = c; char s[8] = ""; if (c != 0xFFFFFFFFu) snprintf(s, sizeof s, "%06u", (unsigned)c); pet_setPairCode(s); }
    static bool was = false; bool r = blelink::ready();
    if (r != was) { was = r; pet_setBle(r); if (!r && pressedAt) press(false); Serial.println(r ? "BLE: a paired phone is connected" : "BLE: the phone is gone"); } }
  { static int st = -1, ph = -1; static unsigned long at = 0;                      // what the Settings page says about Bluetooth
    if (millis() - at > 1000) { at = millis(); int s1 = blelink::state(), p1 = blelink::bonds(); if (s1 != st || p1 != ph) { st = s1; ph = p1; pet_setBleInfo(s1, p1); } } }
  { char b[512];                                                                   // commands a paired phone wrote
    while (blelink::readLine(b, sizeof b)) {
      lastNetCmd = max(1UL, millis());
      runNet(b, strlen(b)); blelink::reply(lastReply);
      if (auth.wantRefresh()) storeFloor(auth.floorFor());
    } }
#endif
  if (WiFi.isConnected() && strlen(OTA_PASS) > 0) ArduinoOTA.handle();
  int len = udp.parsePacket();
  if (len > 0) {
    lastNetCmd = max(1UL, millis());
    char buf[512]; int r = udp.read(buf, sizeof(buf) - 1); buf[max(0, r)] = 0;
    runNet(buf, (size_t)max(0, r));
    udp.beginPacket(udp.remoteIP(), udp.remotePort()); udp.print(lastReply); udp.endPacket();
    if (auth.wantRefresh()) storeFloor(auth.floorFor());   // after the reply: the flash write never delays a tap
  }
  static String line;
  while (Serial.available()) {
    char ch = Serial.read();
    if (ch == '\n' || ch == '\r') { if (line.length()) { lastUsbCmd = max(1UL, millis()); fromUsb = true; run(line); fromUsb = false; line = ""; } }
    else if (line.length() < 300) line += ch;
  }
  // BOOT button: demo drag from the bottom middle upward
  static bool was = false; bool now = digitalRead(BTN_PIN) == LOW;
#ifndef IOSAYUDANTE
  if (now && !was && fuAsking()) { fuBootAt = max(1UL, millis()); fuAskAt = 0; was = now; return; }   // the app's update
#endif
  if (now && !was) { if (Abs) run("AD 16384 29500 16384 19000 400"); else run("G 500 1250 500 700 400"); }
  was = now;
  delay(1);
}
