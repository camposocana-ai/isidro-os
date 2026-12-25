// iosayudante: what the finger firmware (usb_main.cpp) calls on the pet. Only built with -DIOSAYUDANTE.
#pragma once
#include <stdint.h>
#define IOSAYUDANTE_VERSION "1.2.0"

void pet_begin();                         // screen + pet task; call early in setup(), it shows the splash at once
void pet_boardTapped(bool drag);          // a tap (AT/T) or drag (AD/G) command just ran; safe from any task
void pet_setPortal(const char* ssid);     // the Wi-Fi setup network is open: hold the "join <ssid>" sign
void pet_setupSsid(char* out, int n);     // "iosayudante-" + last 4 hex digits of the Wi-Fi (station) MAC, uppercase
void pet_macString(char* out, int n);     // "xx:xx:xx:xx:xx:xx" (station MAC, what the flasher reads)
void pet_setUpdate(const char* code, int pct);   // Wi-Fi update sign ("" hides it): pct -1 = show the 4-digit code,
                                                 // -3 = "press PWR", -4 = "locked: press PWR", 0..100 = installing,
                                                 // 101 = done (restarting), -2 = failed
uint32_t pet_pwrPresses();                // short PWR presses since start (the update page needs one; any press unlocks it)
