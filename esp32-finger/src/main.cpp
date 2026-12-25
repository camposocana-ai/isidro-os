// Clash Finger (Isidro, Dec 19 2026: "write the esp32 firmware now so its ready").
// The ESP32 pairs with an iPhone/iPad as a Bluetooth mouse (turn on Accessibility > Touch > AssistiveTouch on iPhone;
// iPad shows the pointer by itself). It takes commands, one per line, from either
//   - USB serial at 115200 (the Mac, for the first test), or
//   - its own Bluetooth service (our iPhone app later): write to CMD_RX, replies come as notifications on CMD_TX.
// A mouse only moves relative to where it is, so every tap/drag first "homes" the pointer: a long push to the
// top-left corner, where iOS stops it. Positions are in mouse counts from that corner; the caller converts screen
// points to counts after calibrating (turn Pointer Acceleration off in Accessibility > Pointer Control).
//
// Commands (case-insensitive, numbers are integers):
//   P                       ping -> "OK finger 1"
//   H                       home the pointer to the top-left corner
//   M dx dy                 move by dx, dy counts
//   D | U | C               left button down | up | click
//   T x y                   tap at (x, y) counts from the corner (home, move, click)
//   G x1 y1 x2 y2 ms        drag: home, move to (x1,y1), press, move to (x2,y2) over ms milliseconds, release
//   S stepms                delay between mouse reports while moving (default 7 ms)
// Replies: "OK <cmd>" when done, "ERR <why>" on a bad line, "CONNECTED"/"DISCONNECTED" on Bluetooth changes.
#include <Arduino.h>
#include <NimBLEDevice.h>
#include <NimBLEHIDDevice.h>

static const char* NAME = "Clash Finger";
static const char* CMD_SVC = "c1a50001-6f0b-4a3e-9d2b-c1a5f1a9e001";
static const char* CMD_RX  = "c1a50002-6f0b-4a3e-9d2b-c1a5f1a9e001";
static const char* CMD_TX  = "c1a50003-6f0b-4a3e-9d2b-c1a5f1a9e001";
static const int LED = 2;

// 3-button relative mouse with wheel, report id 1: [buttons, x, y, wheel]
static const uint8_t REPORT_MAP[] = {
  0x05, 0x01, 0x09, 0x02, 0xA1, 0x01, 0x09, 0x01, 0xA1, 0x00, 0x85, 0x01,
  0x05, 0x09, 0x19, 0x01, 0x29, 0x05, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x05, 0x81, 0x02,
  0x75, 0x03, 0x95, 0x01, 0x81, 0x03,
  0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x09, 0x38, 0x15, 0x81, 0x25, 0x7F, 0x75, 0x08, 0x95, 0x03, 0x81, 0x06,
  0xC0, 0xC0
};

static NimBLEHIDDevice* hid;
static NimBLECharacteristic* input;
static NimBLECharacteristic* tx;
static volatile bool connected = false;
static uint8_t buttons = 0;
static int stepMs = 7;
static QueueHandle_t lines;          // commands from Bluetooth, handled in loop()
struct Line { char s[96]; };

static void reply(const String& s) {
  Serial.println(s);
  if (connected && tx) { tx->setValue((uint8_t*)s.c_str(), s.length()); tx->notify(); }
}

static void report(int8_t x, int8_t y) {
  if (!connected) return;
  uint8_t r[4] = { buttons, (uint8_t)x, (uint8_t)y, 0 };
  input->setValue(r, sizeof(r)); input->notify();
  delay(stepMs);
}

static void moveBy(long dx, long dy) {
  while (dx != 0 || dy != 0) {
    int8_t sx = (int8_t)constrain(dx, -127, 127), sy = (int8_t)constrain(dy, -127, 127);
    report(sx, sy); dx -= sx; dy -= sy;
  }
}

// the same distance spread evenly over `ms`, so iOS sees a steady finger-like drag
static void moveOver(long dx, long dy, long ms) {
  long steps = max(1L, ms / max(1, stepMs));
  long ax = 0, ay = 0;
  for (long i = 1; i <= steps; i++) {
    long tx_ = dx * i / steps, ty_ = dy * i / steps;
    long sx = tx_ - ax, sy = ty_ - ay;
    while (sx != 0 || sy != 0) {
      int8_t a = (int8_t)constrain(sx, -127, 127), b = (int8_t)constrain(sy, -127, 127);
      report(a, b); sx -= a; sy -= b; ax += a; ay += b;
    }
    if (tx_ == ax && ty_ == ay && dx == 0 && dy == 0) delay(stepMs);
  }
}

static void press(bool down) { buttons = down ? 1 : 0; report(0, 0); }
static void home() { for (int i = 0; i < 40; i++) report(-127, -127); delay(20); }

static void run(String l) {
  l.trim(); if (l.length() == 0) return;
  char c = toupper(l[0]);
  long a[5] = {0, 0, 0, 0, 0}; int n = 0;
  int i = 1;
  while (n < 5 && i < (int)l.length()) {
    while (i < (int)l.length() && l[i] == ' ') i++;
    if (i >= (int)l.length()) break;
    int j = i; while (j < (int)l.length() && l[j] != ' ') j++;
    a[n++] = l.substring(i, j).toInt(); i = j;
  }
  if (!connected && c != 'P' && c != 'S') { reply("ERR not paired"); return; }
  switch (c) {
    case 'P': reply(String("OK finger 1 ") + (connected ? "paired" : "waiting")); return;
    case 'H': home(); break;
    case 'M': if (n < 2) { reply("ERR M dx dy"); return; } moveBy(a[0], a[1]); break;
    case 'D': press(true); break;
    case 'U': press(false); break;
    case 'C': press(true); delay(40); press(false); break;
    case 'T': if (n < 2) { reply("ERR T x y"); return; } home(); moveBy(a[0], a[1]); delay(30); press(true); delay(40); press(false); break;
    case 'G': if (n < 5) { reply("ERR G x1 y1 x2 y2 ms"); return; }
      home(); moveBy(a[0], a[1]); delay(30); press(true); delay(60);
      moveOver(a[2] - a[0], a[3] - a[1], a[4]); delay(40); press(false); break;
    case 'S': if (n < 1) { reply("ERR S stepms"); return; } stepMs = constrain(a[0], 1, 50); break;
    default: reply("ERR unknown " + l); return;
  }
  reply("OK " + l);
}

class ServerCB : public NimBLEServerCallbacks {
  void onConnect(NimBLEServer*) override { connected = true; digitalWrite(LED, HIGH); Serial.println("CONNECTED"); }
  void onDisconnect(NimBLEServer*) override { connected = false; buttons = 0; digitalWrite(LED, LOW); Serial.println("DISCONNECTED"); }
};
class RxCB : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* ch) override {
    std::string v = ch->getValue(); Line l; size_t k = 0;
    for (char ch_ : v) {                    // several commands may come in one write, split on newlines
      if (ch_ == '\n' || ch_ == '\r') { if (k) { l.s[k] = 0; xQueueSend(lines, &l, 0); k = 0; } }
      else if (k < sizeof(l.s) - 1) l.s[k++] = ch_;
    }
    if (k) { l.s[k] = 0; xQueueSend(lines, &l, 0); }
  }
};

void setup() {
  pinMode(LED, OUTPUT); digitalWrite(LED, LOW);
  Serial.begin(115200);
  lines = xQueueCreate(16, sizeof(Line));
  NimBLEDevice::init(NAME);
  NimBLEDevice::setSecurityAuth(true, false, true);          // bond, no passkey, secure connections
  NimBLEDevice::setSecurityIOCap(BLE_HS_IO_NO_INPUT_OUTPUT);
  NimBLEServer* server = NimBLEDevice::createServer();
  server->setCallbacks(new ServerCB());

  hid = new NimBLEHIDDevice(server);
  input = hid->inputReport(1);
  hid->manufacturer()->setValue("Chenchos");
  hid->pnp(0x02, 0xe502, 0xa111, 0x0210);
  hid->hidInfo(0x00, 0x02);
  hid->reportMap((uint8_t*)REPORT_MAP, sizeof(REPORT_MAP));
  hid->setBatteryLevel(100);
  hid->startServices();

  NimBLEService* svc = server->createService(CMD_SVC);
  NimBLECharacteristic* rx = svc->createCharacteristic(CMD_RX, NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::WRITE_NR);
  tx = svc->createCharacteristic(CMD_TX, NIMBLE_PROPERTY::NOTIFY);
  rx->setCallbacks(new RxCB());
  svc->start();

  NimBLEAdvertising* adv = NimBLEDevice::getAdvertising();
  adv->setAppearance(0x03C2);                                // HID mouse
  adv->addServiceUUID(hid->hidService()->getUUID());
  adv->setScanResponse(true);
  adv->start();
  Serial.println("Clash Finger ready: pair 'Clash Finger' in Bluetooth settings");
}

void loop() {
  static String serialLine;
  while (Serial.available()) {
    char ch = Serial.read();
    if (ch == '\n' || ch == '\r') { if (serialLine.length()) { run(serialLine); serialLine = ""; } }
    else if (serialLine.length() < 95) serialLine += ch;
  }
  Line l;
  while (xQueueReceive(lines, &l, 0) == pdTRUE) run(String(l.s));
  delay(2);
}
