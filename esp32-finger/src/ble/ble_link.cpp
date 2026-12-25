// iosayudante over Bluetooth: see ble_link.h.
#ifdef FINGER_BLE
#include "ble_link.h"
#include <BLE.h>

namespace blelink {
namespace {

const BLEUUID CMD_SVC("c1a50001-6f0b-4a3e-9d2b-c1a5f1a9e001");
const BLEUUID CMD_RX("c1a50002-6f0b-4a3e-9d2b-c1a5f1a9e001");
const BLEUUID CMD_TX("c1a50003-6f0b-4a3e-9d2b-c1a5f1a9e001");

// The same two reports as the USB pointer (ComboMouse in usb_main.cpp): 1 = exact position, 2 = ordinary mouse.
const uint8_t MAP[] = {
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

const uint32_t NO_CODE = 0xFFFFFFFFu;
struct Line { char s[512]; };

BLEServer server;
BLEHIDDevice* hid = nullptr;
BLECharacteristic inAbs, inRel, cmdTx;
QueueHandle_t lines = nullptr;
bool started = false;

// set on the Bluetooth task, read in loop()
volatile bool up = false, enc = false, wantSecure = false, wantParams = false;
volatile uint16_t conn = 0xFFFF, itvUnits = 24, mtu = 23;   // interval in 1.25 ms units
volatile uint32_t code = NO_CODE;
volatile unsigned long upAt = 0;                             // when the phone connected (pairing gets 90 s)

// the pointer's pacing (loop() only)
bool pendAbs = false; int16_t px = 0, py = 0;
long accX = 0, accY = 0; uint8_t btn = 0;
unsigned long lastTx = 0, tAbs = 0, tBtn = 0;

// command lines are put together on the Bluetooth task
char part[512]; size_t partN = 0;

void pushLine() { if (!partN) return; Line l; memcpy(l.s, part, partN); l.s[partN] = 0; partN = 0; if (lines) xQueueSend(lines, &l, 0); }
void feed(const uint8_t* d, size_t n, uint16_t m) {
  for (size_t i = 0; i < n; i++) {
    char ch = (char)d[i];
    if (ch == '\n' || ch == '\r') pushLine();
    else if (partN < sizeof(part) - 1) part[partN++] = ch;
  }
  // a write that does not fill the packet is a whole command even with no line end (a longer one continues)
  if (partN && n + 3 < m) pushLine();
}

bool put(BLECharacteristic& c, const uint8_t* d, size_t n) {
  for (int i = 0; i < 12; i++) {                  // the stack's queue is full for a moment: the next radio slot frees it
    c.setValue(d, n);
    if (c.notify()) { lastTx = millis(); return true; }
    delay(3);
  }
  return false;
}
int itv() { int ms = (itvUnits * 5 + 3) / 4; return ms < 8 ? 8 : (ms > 60 ? 60 : ms); }
int gap() { int g = itv() / 2; return g < 5 ? 5 : g; }             // two movement reports per listening slot at most
void waitUntil(unsigned long t0, int ms) { long left = (long)ms - (long)(millis() - t0); if (left > 0 && left < 200) delay(left); }

void sendAbs() {
  uint8_t r[5] = {0, (uint8_t)(px & 0xff), (uint8_t)(px >> 8), (uint8_t)(py & 0xff), (uint8_t)(py >> 8)};
  pendAbs = false; if (put(inAbs, r, 5)) tAbs = millis();
}
void sendRel() {
  int burst = 0;
  while (accX != 0 || accY != 0) {
    int8_t sx = (int8_t)constrain(accX, -127L, 127L), sy = (int8_t)constrain(accY, -127L, 127L);
    uint8_t r[4] = {btn, (uint8_t)sx, (uint8_t)sy, 0};
    if (!put(inRel, r, 4)) { accX = accY = 0; return; }
    accX -= sx; accY -= sy;
    if (++burst % 2 == 0 && (accX != 0 || accY != 0)) delay(gap());
  }
}

}  // namespace

bool begin(const char* name) {
  if (started) return true;
  lines = xQueueCreate(4, sizeof(Line));
  BTStatus st = BLE.begin(name);
  if (!st) { Serial.printf("Bluetooth did not start: %s\n", st.toString()); return false; }

  BLESecurity sec = BLE.getSecurity();
  sec.setIOCapability(BLEIOCapability::DisplayOnly);   // the board shows a code, the phone asks for it
  sec.setAuthenticationMode(true, true, true);         // remember the phone, code needed, modern pairing
  sec.setRandomPassKey(); sec.regenPassKeyOnConnect(true);
  sec.onPassKeyDisplay([](const BLEConnInfo&, uint32_t pk) { code = pk % 1000000u; });
  sec.onAuthenticationComplete([](const BLEConnInfo&, bool ok) { code = NO_CODE; if (ok) { enc = true; wantParams = true; } });

  server = BLE.createServer();
  server.advertiseOnDisconnect(true);
  server.onConnect([](BLEServer, const BLEConnInfo& c) {
    conn = c.getHandle(); itvUnits = c.getInterval(); mtu = c.getMTU(); enc = false; upAt = millis(); up = true; wantSecure = true; });
  server.onDisconnect([](BLEServer, const BLEConnInfo&, uint8_t) {
    up = false; enc = false; conn = 0xFFFF; code = NO_CODE; partN = 0; wantSecure = wantParams = false; });

  hid = new BLEHIDDevice(server);
  hid->manufacturer("Chenchos");
  hid->pnp(0x02, 0x303A, 0x81F4, 0x0120);              // the board's USB identity
  hid->hidInfo(0x00, 0x02);
  hid->reportMap(MAP, sizeof(MAP));
  hid->setBatteryLevel(100);
  inAbs = hid->inputReport(1);
  inRel = hid->inputReport(2);

  BLEService svc = server.createService(CMD_SVC);
  BLECharacteristic rx = svc.createCharacteristic(CMD_RX, BLEProperty::Write | BLEProperty::WriteNR, BLEPermission::WriteAuthenticated);
  cmdTx = svc.createCharacteristic(CMD_TX, BLEProperty::Read | BLEProperty::Notify, BLEPermission::ReadAuthenticated);
  rx.onWrite([](BLECharacteristic& chr, const BLEConnInfo& c) {
    if (!c.isEncrypted() || !c.isAuthenticated()) return;          // only a phone that typed the code
    size_t n = 0; const uint8_t* d = chr.getValue(&n);
    if (d && n) feed(d, n, c.getMTU());
  });

  st = server.start();
  if (!st) { Serial.printf("Bluetooth services did not start: %s\n", st.toString()); return false; }
  BLEAdvertising adv = BLE.getAdvertising();
  adv.setAppearance(BLE_APPEARANCE_HID_MOUSE);
  adv.addServiceUUID(BLEUUID((uint16_t)0x1812));       // "I am a mouse": this is what puts it in Settings > Bluetooth
  adv.setScanResponse(true);
  st = adv.start();
  if (!st) { Serial.printf("Bluetooth is not announcing: %s\n", st.toString()); return false; }
  started = true;
  return true;
}

void tick() {
  if (!started) return;
  if (wantSecure && up) { wantSecure = false; BLE.getSecurity().startSecurity(conn); }   // pair (or re-lock) right away
  static unsigned long last = 0;
  if (millis() - last < 250) return;
  last = millis();
  if (!up) return;
  bool e = false;
  for (const BLEConnInfo& c : server.getConnections()) {
    if (c.getHandle() != conn) continue;
    e = c.isEncrypted() && c.isAuthenticated(); itvUnits = c.getInterval(); mtu = c.getMTU();
  }
  if (e && !enc) wantParams = true;
  enc = e;
  // something connected and did not pair (a scanner app, a wrong code, a phone walking away mid-way): let it go
  // after 90 s, so the board announces itself again
  if (!enc && millis() - upAt > 90000) { server.disconnect(conn); return; }
  if (enc && wantParams) {                             // ask the phone to listen as often as it allows a mouse to ask
    wantParams = false;
    BLEConnParams p; p.minInterval = 9; p.maxInterval = 12; p.latency = 0; p.timeout = 400;   // 11.25 to 15 ms
    server.updateConnParams(conn, p);
  }
}

State state() { return !started ? OFF : !up ? WAITING : enc ? READY : code != NO_CODE ? PAIRING : CONNECTED; }
bool ready() { return started && up && enc; }
uint32_t passkey() { return started && up && !enc ? (uint32_t)code : NO_CODE; }
int intervalMs() { return (itvUnits * 5 + 3) / 4; }
int bonds() { return started ? (int)BLE.getSecurity().getBondedDevices().size() : 0; }
void forget() {
  if (!started) return;
  if (up) server.disconnect(conn);
  delay(150);
  BLE.getSecurity().deleteAllBonds();
}

void abs(int16_t x, int16_t y) {
  if (!ready()) return;
  if (accX != 0 || accY != 0) sendRel();
  px = x; py = y; pendAbs = true;
  if (millis() - lastTx >= (unsigned long)gap()) sendAbs();
}
void rel(uint8_t buttons, int8_t dx, int8_t dy) {
  if (!ready()) { btn = 0; accX = accY = 0; pendAbs = false; return; }
  buttons &= 7;
  if (buttons != btn) {
    if (pendAbs) sendAbs();
    sendRel();
    if (buttons) waitUntil(tAbs, itv());                 // the phone has seen where the pointer is before the press
    waitUntil(tBtn, 2 * itv());                          // and a press and its release never share a listening slot
    btn = buttons;
    uint8_t r[4] = {btn, 0, 0, 0}; put(inRel, r, 4); tBtn = millis();
  }
  accX += dx; accY += dy;
  if ((accX != 0 || accY != 0) && millis() - lastTx >= (unsigned long)gap()) sendRel();
}
void flush() {
  if (!ready()) return;
  if (pendAbs) { waitUntil(lastTx, gap()); sendAbs(); }
  if (accX != 0 || accY != 0) sendRel();
}

bool readLine(char* out, size_t n) {
  Line l;
  if (!lines || xQueueReceive(lines, &l, 0) != pdTRUE) return false;
  strlcpy(out, l.s, n); return true;
}
void reply(const String& s) {
  if (!ready()) return;
  String v = s + "\n"; size_t step = mtu > 23 ? (size_t)mtu - 3 : 20, off = 0;
  while (off < v.length()) { size_t k = min(step, (size_t)v.length() - off); put(cmdTx, (const uint8_t*)v.c_str() + off, k); off += k; }
}

}  // namespace blelink
#endif
