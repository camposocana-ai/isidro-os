// iosayudante over Bluetooth (Isidro, Dec 23 2026: "we will need to make it work with bluetooth ... priority is ble").
// The board is a Bluetooth LE mouse for the iPhone/iPad, with the very same pointer it has over the cable (report 1 =
// exact position 0..32767, report 2 = ordinary mouse + the button), so the phone's port stays free for the charger.
// It also has its own command service (the UUIDs of the first Bluetooth finger, src/main.cpp): write a command line to
// CMD_RX, the reply comes as a notification on CMD_TX.
//
// Pairing: the board shows a new 6-digit code on its screen each time and the phone asks for it, so only someone
// holding the board can pair (the review of Dec 20 2026 found the first Bluetooth finger took commands from anyone
// nearby). Commands are taken only over a link paired that way. Up to 3 phones are remembered.
//
// Built only with -DFINGER_BLE (the ESP32-S3 boards; the Flipper's ESP32-S2 has no Bluetooth).
#pragma once
#include <Arduino.h>

namespace blelink {
enum State : uint8_t { OFF = 0, WAITING = 1, PAIRING = 2, CONNECTED = 3, READY = 4 };   // READY: paired, reports go out

bool begin(const char* name);            // start Bluetooth; false when the radio would not start
void tick();                             // from loop(): housekeeping (a few microseconds when nothing changed)
State state();
bool ready();                            // a paired phone is connected: send the pointer over Bluetooth
uint32_t passkey();                      // the 6-digit code to show right now, or 0xFFFFFFFF when there is none
int intervalMs();                        // how often the phone listens (it sets this; 11 to 30 ms)
int bonds();                             // phones remembered
void forget();                           // forget every phone (they must pair again)

// The pointer. Positions may be given as fast as the caller likes: the newest one goes out at the pace the phone
// listens. Button changes are never dropped and are kept one listening slot apart, so a tap is seen as a tap.
void abs(int16_t x, int16_t y);          // exact position, 0..32767 both ways
void rel(uint8_t buttons, int8_t dx, int8_t dy);   // ordinary mouse movement and the button (bit 0 = pressed)
void flush();                            // send whatever is still waiting (call at the end of a command)

bool readLine(char* out, size_t n);      // the next command line a paired phone wrote, if any
void reply(const String& s);             // the answer to it
}
