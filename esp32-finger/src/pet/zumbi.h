// Zumbi, the iosayudante pet: a small round hummingbird (a nod to Huitzila). Original design, drawn in code.
// This file is plain C++ (no Arduino): the firmware and the Mac preview (preview/) run the same life rules
// and the same drawing. The board glue (screen, touch, motion sensor, clock, speaker) is in pet_board.cpp.
#pragma once
#include <stdint.h>
#include "gfx.h"

#define PET_W 412
#define PET_H 412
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

struct Particle { float x, y, vx, vy, life, max, size; uint8_t kind; Col c; };   // kind: 0 heart, 1 sparkle, 2 dot, 3 petal, 4 "+1", 5 z
struct PlayFlower { float x, y, born, life; bool alive, hit; float hitAt; uint8_t hue; };

enum PetMode : uint8_t { MODE_SPLASH = 0, MODE_IDLE, MODE_FEED, MODE_PLAY, MODE_PLAY_END, MODE_SLEEP };

struct PetWorld {
  PetSave s;
  // ---- set by the board every frame ----
  float t = 0;                 // seconds since start (animation clock)
  bool timeValid = false; int hour = 12, minute = 0, wday = 0;
  int wifiBars = -1;           // 0..4 joined, -1 no Wi-Fi
  bool portal = false; char portalSsid[32] = "";   // setup network open: hold the sign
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
  // cards: 0 pet, 1 stats, 2 settings
  int card = 0; float cardPos = 0; float drag = 0; bool dragging = false;
  float pressedBtnAt = -10; int pressedBtn = -1;
  // effects
  Particle p[40]; int np = 0;
  uint32_t seed = 12345;
  // ---- out to the board ----
  PetSfx sfx = SFX_NONE;       // one sound to play (board clears it)
  bool wantSave = false;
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
bool pet_fullFrame(const PetWorld& w);   // cards, splash, game: draw everything every frame
