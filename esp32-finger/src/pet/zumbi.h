// Zumbi, the iosayudante pet: a small round hummingbird (a nod to Huitzila). Original design, drawn in code.
// This file is plain C++ (no Arduino): the firmware and the Mac preview (preview/) run the same life rules
// and the same drawing. The board glue (screen, touch, motion sensor, clock, speaker) is in pet_board.cpp.
#pragma once
#include <stdint.h>
#include "gfx.h"

// Screen size in pixels. The pet is laid out in a 412 x 412 "design space" (the round 1.46" screen it was first
// drawn for). Another screen (a build flag sets PET_W / PET_H) centres that space on itself (PET_DX, PET_DY); when
// it is not that square (PET_RECT) the edge furniture changes too: straight care bars, rounded panels (zumbi.cpp).
#ifndef PET_W
#define PET_W 412
#define PET_H 412
#endif
#define PET_DESIGN 412
#define PET_DX ((PET_W - PET_DESIGN) / 2)
#define PET_DY ((PET_H - PET_DESIGN) / 2)
#define PET_RECT (PET_W != PET_DESIGN || PET_H != PET_DESIGN)
#define PET_BTN_Y (PET_RECT ? 342 : 326)     // design-space y of the three buttons
#ifndef PET_CORNER
#define PET_CORNER 48                        // PET_RECT: radius of the glass corners (preview mask; nothing is drawn there)
#endif
#include "pet_api.h"
#define PET_VERSION IOSAYUDANTE_VERSION

enum PetStage : uint8_t { STAGE_EGG = 0, STAGE_CHICK = 1, STAGE_ADULT = 2, STAGE_GOLDEN = 3 };
enum PetLang : uint8_t { LANG_BOTH = 0, LANG_ES = 1, LANG_EN = 2 };

// Kept on the board (Preferences "zumbi"/"save"), every minute and when it falls asleep.
struct PetSave {
  uint32_t magic;          // PET_MAGIC when valid
  uint8_t stage, lang, sound, brightness;   // brightness 10..100 %
  uint8_t nameIdx;         // index in the name list (settings card)
  uint8_t hatchTaps;       // egg: taps so far
  uint8_t goodHoursToday;  // hours today with every bar above 40 %
  uint8_t hoursToday;      // hours counted today
  float nectar, happy, energy;   // 0..100
  uint32_t xp;
  uint32_t tapsHelped;     // AT/AD/T/G commands the board has done
  uint32_t ageSec;         // seconds alive (counted while powered, plus capped time while off)
  uint32_t lastEpoch;      // UTC seconds at the last save (0 = clock never set)
  uint16_t goodDays;       // days of good care (golden after 14)
  uint16_t dayNumber;      // day counter for the hourly care check
  uint16_t careHourTick;   // ageSec / 3600 when the hourly care check last ran
  uint16_t tapXpToday;     // XP from petting today (capped)
  char customName[16];     // a name typed on the board's web page (empty = list name)
};
#define PET_MAGIC 0x5A554D42u   // "ZUMB"

enum PetSfx : uint8_t { SFX_NONE = 0, SFX_CHIRP, SFX_HAPPY, SFX_SIP, SFX_POP, SFX_START, SFX_WIN, SFX_SLEEP, SFX_WAKE, SFX_HATCH, SFX_LEVEL, SFX_CLICK, SFX_DIZZY };

struct Particle { float x, y, vx, vy, life, max, size; uint8_t kind; Col c; uint8_t page; };   // kind: 0 heart, 1 sparkle, 2 dot, 3 petal, 4 "+1", 5 z
struct PlayFlower { float x, y, born, life; bool alive, hit; float hitAt; uint8_t hue; };

// The pages, left to right (Isidro OS, Dec 24 2026; Isidro picked "Big clock + Zumbi" for Home): a swipe moves between
// them, the board starts on Home. PET_PAGES is how many there are.
// Dec 25 2026 (Isidro: "lets add our clash pilot app/options to the board itself"): PAGE_PILOT. A PetPage says what a
// page IS; where it sits in the row is another matter: Home, Zumbi, Stats, Clash Pilot, Settings, or with Zumbi hidden
// Home, Clash Pilot, Settings (posIn / kindIn in zumbi.cpp).
enum PetPage : uint8_t { PAGE_HOME = 0, PAGE_PET = 1, PAGE_STATS = 2, PAGE_SET = 3, PAGE_PILOT = 4 };
#define PET_PAGES 5
struct PetWorld;
int pet_pageCount(const PetWorld& w);   // pages in the row right now: PET_PAGES, or 3 while Zumbi is hidden
int pet_pagePos(const PetWorld& w, int kind);   // where a PetPage sits in the row right now (below 0: it is not in the row)
int pet_pageKind(const PetWorld& w);    // the PetPage that is open

// Backgrounds the owner can pick (Isidro, Dec 25 2026: "lets add customisation"). THEME_SKY follows the time of day;
// THEME_BLACK is plain black (on this AMOLED black pixels are off: the calmest look and the least power).
enum PetTheme : uint8_t { THEME_SKY = 0, THEME_BLACK, THEME_OCEAN, THEME_SUNSET, THEME_FOREST, THEME_ROSE, THEME_N };

enum PetMode : uint8_t { MODE_SPLASH = 0, MODE_IDLE, MODE_FEED, MODE_PLAY, MODE_PLAY_END, MODE_SLEEP };

// Settings (Isidro, Dec 25 2026: "super user friendly UI and customizarion settings/abilities"): a list of big rows,
// and one sheet per row. The rows are in this order; row i opens sheet i + 1.
enum PetSheet : uint8_t { SHEET_NONE = 0, SHEET_BG, SHEET_CLOCK, SHEET_LANG, SHEET_LIGHT, SHEET_SOUND, SHEET_PET, SHEET_NAME, SHEET_WIFI, SHEET_BLE, SHEET_ABOUT, SHEET_N,
                         SHEET_PILOT = SHEET_N };   // the Clash Pilot page's own sheet (tap timing, mode): not a row of the settings list

struct PetWorld {
  PetSave s;
  // ---- set by the board every frame ----
  float t = 0;                 // seconds since start (animation clock)
  bool timeValid = false; int hour = 12, minute = 0, wday = 4, mday = 24, month = 11;   // wday 0 = Sunday, month 0 = January
  bool clock24 = false;        // Home shows 3:05 PM (false) or 15:05
  uint8_t theme = 0;           // the background: a PetTheme (0 = the sky that follows the day)
  bool petOn = true;           // false: Zumbi and his two pages are hidden (CFG pet=0); the pages are then Home, Settings
  bool petShownWas = true;     // (zumbi.cpp) what the row of pages was last frame, to keep the open page when it changes
  int wifiBars = -1;           // 0..4 joined, -1 no Wi-Fi
  // what the board knows about its links (the Wi-Fi, Bluetooth and About sheets)
  char netName[33] = "", netIp[16] = "", hostName[24] = "";   // the joined network, the board's address, its name on the network
  bool usbHost = false;        // a computer or phone has taken the board on the cable
  // Clash Pilot: the board is the phone's finger (it cannot see the phone's screen; reading the match stays in the app)
  bool pilotAccept = false;    // the ban warning was accepted on this screen (saved); until then the board refuses to tap
  bool pilotStop = false;      // Stop is pressed on the board (not saved: a restart is Start again)
  bool pilotNudge = false;     // a tap was just refused: open the Clash Pilot page so the person sees why (pet_update clears it)
  uint32_t pilotTaps = 0;      // taps and drags done since the board started
  char pilotApp[12] = ""; float pilotAppAt = -1000;   // what the app last said it is doing ("" = never), and when (w.t)
  uint8_t tapSettle = 3, tapStep = 1; uint16_t tapHold = 18; bool tapAbs = true;   // tap timing in force (ms) and the pointer mode
  uint8_t bleState = 0, blePhones = 0;   // Bluetooth: 0 off, 1 waiting, 2 pairing, 3 linking, 4 connected; phones remembered
  bool portal = false; char portalSsid[32] = "";   // setup network open: hold the sign
  char bleCode[8] = "";                           // Bluetooth pairing: hold up this code ("" = none)
  char updCode[8] = ""; int updPct = -1;          // Wi-Fi update asked: hold the code sign (updCode "" = none)
  bool linked = false;         // USB host accepted the board
  float battery = -1;          // 0..1, -1 = not known (USB only)
  bool charging = false;
  float tiltX = 0, tiltY = 0;  // gravity in g (screen x right, y down)
  float shake = 0;             // how hard it was just shaken (g above rest)
  // ---- pet runtime ----
  PetMode mode = MODE_SPLASH; float modeAt = 0;
  float lookX = 0, lookY = 0;  // where the eyes look (-1..1)
  float blinkAt = 2.0f;        // next blink
  float zipAt = -10, zipDir = 1; uint32_t zipCount = 0; float lastBoardTap = -100;
  float heartsAt = -10, chirpAt = -10, dizzyUntil = -10, wakeAt = -1000, peekUntil = -10;
  float lean = 0;              // radians, eased toward the tilt
  float flyX = 0, flyY = 0;    // offset of the bird from its home spot (feeding, playing)
  bool napping = false;        // Moon button sleep (not night)
  // play
  PlayFlower fl[6]; int score = 0; float nextFlowerAt = 0;
  // cards: the page at rest (a PetPage), where the row of pages is right now, and the finger
  int card = 0; float cardPos = 0; float drag = 0; bool dragging = false;
  float pressedBtnAt = -10; int pressedBtn = -1;
  // settings: the open sheet (a PetSheet, 0 = the list), which screen of the list, and the row or button under the finger
  uint8_t sheet = SHEET_NONE, setScreen = 0;
  bool pressOn = false; float pressX = 0, pressY = 0, pressHW = 0, pressHH = 0, pressR = 0;
  // effects
  Particle p[40]; int np = 0; uint8_t partPage = PAGE_PET;   // partPage: the page new particles belong to
  uint32_t seed = 12345;
  // ---- out to the board ----
  PetSfx sfx = SFX_NONE;       // one sound to play (board clears it)
  bool wantSave = false;
  bool cfgDirty = false;       // clock24, theme or petOn was changed on the glass: the board saves them ("cfg") and clears this
  uint8_t pilotAsk = 0;        // the Clash Pilot page was tapped: 1 the warning was accepted, 2 Stop, 3 Start (the fields above already say so; the board keeps it and clears this)
  uint32_t staticVer = 1;      // bumps when the background layer has to be redrawn
  int levelShown = 0;
};

// life
void pet_init(PetWorld& w, bool fresh);                 // after s is loaded (fresh = no save found)
void pet_offline(PetWorld& w, uint32_t secondsOff);      // the board was off this long (capped, gentle)
void pet_update(PetWorld& w, float dt);
void pet_boardTap(PetWorld& w, bool drag);              // the board just tapped or dragged on the phone
// touch: down / move / up in screen pixels
void pet_touch(PetWorld& w, int phase, float x, float y);   // phase 0 down, 1 move, 2 up
bool pet_isNight(const PetWorld& w);
bool pet_asleep(const PetWorld& w);
int pet_level(const PetSave& s);
const char* pet_name(const PetSave& s);
const char* const* pet_names(int* n);

// drawing: the static layer (sky, ring, buttons, top row) changes rarely; the live layer every frame.
// staticKey() changes whenever the static layer looks different, so the board knows when to redraw it.
uint32_t pet_staticKey(const PetWorld& w);
void pet_drawStatic(Canvas& c, const PetWorld& w);
void pet_drawLive(Canvas& c, PetWorld& w);
// Sliding between pages (Isidro OS, Dec 23 2026, Isidro: "easy swipes and smooth"): frame.h keeps a finished picture
// of each page and only slides pictures while a swipe is under the finger or settling.
bool pet_sliding(const PetWorld& w);                 // a page swipe is under the finger or still settling
bool pet_canSwipe(const PetWorld& w);                // pages can be swiped right now (not in the game, the splash, a sign)
PetWorld& pet_pageWorld(const PetWorld& w, int page);   // a copy of w as it would be, resting on that page
bool pet_fullFrame(const PetWorld& w);   // cards, splash, game: draw everything every frame
uint32_t pet_spriteFreed();
void pet_spriteStats(uint32_t& drawn, uint32_t& failed);   // pictures drawn so far, and times there was no memory for one
