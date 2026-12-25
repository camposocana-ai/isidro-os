// iosayudante: what the finger firmware (usb_main.cpp) calls on the pet. Only built with -DIOSAYUDANTE.
#pragma once
#include <stdint.h>
#define IOSAYUDANTE_VERSION "1.6.0"

void pet_begin();                         // screen + pet task; call early in setup(), it shows the splash at once
void pet_boardTapped(bool drag);          // a tap (AT/T) or drag (AD/G) command just ran; safe from any task
void pet_setPortal(const char* ssid);     // the Wi-Fi setup network is open: hold the "join <ssid>" sign
void pet_setupSsid(char* out, int n);     // "iosayudante-" + last 4 hex digits of the Wi-Fi (station) MAC, uppercase
void pet_macString(char* out, int n);     // "xx:xx:xx:xx:xx:xx" (station MAC, what the flasher reads)
void pet_setUpdate(const char* code, int pct);   // Wi-Fi update sign ("" hides it): pct -1 = show the 4-digit code,
                                                 // -3 = "press PWR", -4 = "locked: press PWR", 0..100 = installing,
                                                 // 101 = done (restarting), -2 = failed
void pet_setPairCode(const char* code);   // Bluetooth pairing: hold up this 6-digit code ("" hides it); wakes the screen
void pet_demoSwipe();                      // PETSW: a scripted page swipe there and back (PET? then shows slide=frames,avg ms,max ms)
void pet_demoTouch(int x1, int y1, int x2, int y2, int ms);   // PETTAP / PETDRAG: a scripted finger, in screen pixels
void pet_setBle(bool linked);             // a paired phone is connected over Bluetooth (counts as "plugged in")
void pet_setBleInfo(int state, int phones);   // Bluetooth for the Settings page: 0 off, 1 waiting, 2 pairing, 3 linking, 4 connected; phones remembered
uint32_t pet_pwrPresses();                // short PWR presses since start (the update page needs one; any press unlocks it)
// CFG: the settings a person may change from the app, the network or the cable (Isidro, Dec 25 2026: "should be
// configured and customised ... through the app"). args "" = just read them; "key=value" = change one (the value runs
// to the end of the line, so a name may have spaces). Keys: name lang sound bright clock theme pet (pet=0 hides Zumbi and his two pages). Writes the reply line
// ("OK CFG ..." with every setting, name last, or "ERR CFG ...") and returns true when it was OK. Safe from any task.
bool pet_cfg(const char* args, char* out, int n);
// Clash Pilot (the board's own page). The board is the phone's finger; this is what the rest of the firmware asks it.
// pet_pilotGate: may the board move the phone's pointer? 0 yes, 1 no: the ban warning has not been accepted on the
// board's own screen (saved; only a finger there accepts it), 2 no: Stop is pressed (not saved). Safe from any task.
int pet_pilotGate();
void pet_pilotRefused();                  // a pointer command was just refused: the page that says why comes up (not more than once in 20 s of refusals)
void pet_setTapInfo(int settleMs, int holdMs, int stepMs, bool absMode);   // the tap timing and pointer mode in force, for the page and PILOT?
// PILOT: "" reads; "state=<word>" is the app saying what it is doing (1 to 11 lowercase letters; the page knows off,
// idle, menu, battle, paused); "want=stop" stops from anywhere; "want=run" and "accept=0" (show the warning again) are
// taken from the cable only. Nothing here accepts the warning. Writes "OK PILOT v=1 gate=open|warn|stop accept=0|1
// want=run|stop seq=N taps=N all=N tp=settle,hold step=N mode=abs|rel app=<word|none> age=<s>" or "ERR PILOT ...".
bool pet_pilot(const char* args, bool fromUsb, char* out, int n);
void pet_debug(char* out, int n);         // one line of what the pet's board sees (the PET? command)
