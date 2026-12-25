# Clash Finger (ESP32 Bluetooth mouse)

Isidro, Dec 19 2026: a ~$10 ESP32 as the "finger" for a standalone iPhone Clash bot. It pairs with the iPhone/iPad as a
Bluetooth mouse and does taps and drags on command. No Mac in the final setup: our iPhone app will send the commands
over the board's own Bluetooth service (UUIDs in src/main.cpp). For the first test the Mac sends them over USB.

Board: AITRIP ESP-WROOM-32 (classic ESP32, micro-USB). Needs a micro-USB **data** cable.

## Flash (once)
    pip3 install platformio            # first time only, ~300 MB of tools
    cd ~/Desktop/cr-eye/esp32-finger && pio run -t upload
    pio device monitor                 # shows "Clash Finger ready"

## Go/no-go test
1. iPad: Settings > Bluetooth > "Clash Finger". (iPhone: also Accessibility > Touch > AssistiveTouch on.)
   Accessibility > Pointer Control: Pointer Acceleration off.
2. Clash Royale: start a Training match (no trophies).
3. On the Mac, with the board still on USB for power + commands:
       python3 finger.py P "M 200 200"           # the pointer should move
       python3 finger.py "G 300 1600 300 900 350"  # drag from the hand area up into the arena
   Adjust the counts until the drag starts on a card. If the card lands, the finger works.

Commands: P ping, H home, M dx dy, D/U/C button, T x y tap, G x1 y1 x2 y2 ms drag, S stepms.
Not compiled yet (no ESP32 tools on the Mac when written).

## Dec 19 2026: tested on the iPad (Flipper Wi-Fi board, firmware "finger 2")
- Mode `abs` (default) is a two-in-one USB pointer: report 1 puts the pointer at an exact spot
  (0..32767 across and down), report 2 is a normal mouse whose button does the click. iPadOS ignores
  clicks from a pure absolute pointer, and a pure relative mouse drifts, so both are needed.
- Result: typed "Hi from the clash finger" in Notes, 24/24 keys right, about 100 ms per tap
  from the Mac over Wi-Fi (command sent → reply).
- Map a screen spot to the board: x = (px - left) / width * 32767, y = (py - top) / height * 32767.
- Updates go over Wi-Fi: `./flash.sh wifi` (password in ~/.config/clash-finger/ota-pass).
- Don't push the pointer into screen edges (the old `H`/`T`/`G` commands do): iPadOS takes it as a gesture.
- Faster (same evening): UDP port 4210 (same commands, one packet) answers a ping in ~10 ms.
  Taps with the default timing (TP 3 18) take ~38 ms each end to end, 20/20 keys right.
  A shorter press (TP 1 8) gave ~27 ms but dropped 1 key in 11, so 18 ms hold stays the default.

## Protocol v4: a key per board (Dec 20 2026, review A2/D23)
Before v4 anyone on the same Wi-Fi (or any web page, through the old `GET /cmd`) could tap and drag on the phone.
Now each board can have its own 16-byte key, and a board with a key runs only packets signed with it.
- Packet (UDP 4210): `#<counter> <tag> <commands>`. tag = first 8 bytes of HMAC-SHA256(key, BE64(counter) ||
  commands), 16 hex. Counter = microseconds since 1970 on the sender (rises by itself, survives a sender restart).
  Code: `src/finger_auth.h` (board, plain C++), `Sources/CREye/FingerAuth.swift` (cr-eye and Clash Pilot, through
  `Board.send`), `tools/finger_auth_ref.py` (reference + `test/auth_vectors.txt`).
- The board refuses a bad tag or an untagged packet (`ERR auth`) and a counter that isn't newer (`ERR old`). The very
  same packet again (a resend after a lost reply) gets the first reply and is not run twice (replaces v3's `#id`).
  The last counter survives a restart: a floor 15 s ahead is kept in Preferences and refreshed after the reply, so
  the flash write is never in a tap's way (only the first packet after 15 s of silence waits for it). After a power
  cut the senders are refused for at most 15 s; `R`, `MODE` and updates store the exact counter (no wait).
- A board with no key works exactly as before (v3; a signed packet is fine too). `P` says `OK finger 4 ...` once it
  has a key (`OK finger 3 ...` without).
- The key is set over USB serial only: `KEY <32 hex>`, `KEY?` (`OK KEY set|unset id=<board id>`, never the key),
  `KEY off`, `KEY bench` (times the check on the board). Over Wi-Fi `KEY` answers `ERR KEY only over USB`.
- `GET /cmd` is gone (UDP is the only network command path). USB serial stays open.
- Cost: 0.5-0.6 us a packet on the Mac (`test/host/run.sh`); on the board `KEY bench` measures it (PSA HMAC-SHA256
  of a ~80-byte packet: a few tens of microseconds expected, well under 1 ms; not measured on a board yet).
- Setting it up: `tools/finger-key.sh` (in cr-eye/tools) with the board on the Mac's USB; Mac copy in
  `~/.config/cr-finger-keys/<board id>.key`, phone copy in Clash Pilot > Settings > Board key (Keychain).
- Tests: `./test/host/run.sh` (the same headers built for the Mac: vectors, replay, restart floor, the update
  splitter; 46 checks), `cr-eye selftest` (the Swift sender against the same vectors).

## iosayudante (Dec 20 2026): the gift board with Zumbi the pet
Isidro: a free Christmas gift for friends and family (never sold), "cool like a neopet", labelled for fun as
**iosayudante**. Same finger firmware (src/usb_main.cpp, protocol v3/v4 and every reply unchanged) on a 1.46" round
ESP32-S3 touch board (412x412, SPD2010 screen + touch, QMI8658 motion, PCF85063 clock, PCM5101 speaker, battery),
with **Zumbi**, a little round hummingbird (a nod to Huitzila), living on the screen. Original art, drawn in code from
shapes and gradients: no pictures, nothing copied from any game.

- Build the image for the flasher: `./make-iosayudante.sh` -> `dist/iosayudante.bin` (bootloader + partitions + app
  merged, flash at 0x0) and `dist/iosayudante.json` (`version`, `chip`, `sha256`, `builtAt`). It never reads
  ~/.config/clash-finger: the password-based Wi-Fi updates (ArduinoOTA) are off and the setup network is open.
  It also writes `dist/iosayudante-update-<version>.bin` (the app + its signature) for the update page below.
- **Wi-Fi update page** (v1.1.0, Dec 20 2026, Isidro: "add the wifi update page"; hardened in v1.2.0, review A3):
  `http://iosayudante-xxxx.local/update` on the home Wi-Fi, or `http://192.168.4.1/update` on the setup network (also
  linked from `/` and the setup page). Opening the page makes NO code: Zumbi holds up "press the PWR button"
  (`preview/frames/19-update-press-pwr.png`). One short PWR press puts a new 4-digit code on the sign (one use,
  3 minutes, gone after 3 wrong tries; while an update sign is up PWR never turns the screen off). Pick
  `iosayudante-update-<version>.bin` (Files on the phone) and type the code. Wrong codes count across codes: 6 wrong
  in 10 minutes lock `/update` (kept over a restart) until PWR is pressed (`20-update-locked.png`).
  **Signed updates**: the file is the app image + a 72-byte trailer (raw ECDSA P-256 r||s over the image's SHA-256,
  then `IOSAYSG1`; `src/update_sig.h`). The board hashes the image as it writes it, never writes the trailer, and
  checks the signature with the public key built into it (`src/pet/update_pubkey.h`) before `Update.end()`. Unsigned
  (the old 1.1.0 file too), wrong-key, cut-off or broken files are thrown away, Zumbi says "didn't work" for 8 s
  (`21-update-failed.png`) and the old firmware keeps running. Only an ESP32 app image (0xE9 + app description
  0xABCD5432 at byte 32) is taken; the merged flasher file is refused.
  The private key is `~/.config/iosayudante-sign/update-key.pem` (made by make-iosayudante.sh the first time, 600,
  never printed, never in a build; the script checks the built images don't contain it, verifies the new file's
  signature with openssl and that a one-byte change fails). Boards built with this key take updates signed with it
  only: keep that folder backed up, or those boards need the USB flasher. Not yet tried on a real board.
- Boards already on 1.1.0 have the old page (code on page open, no signature check) until they get 1.2.0: flash it
  over USB (Clash Hands > Boards), or give them the 1.2.0 update file on their old page (they ignore the 72 bytes
  after the image; expected to work, not tried).
- See the pet on the Mac (no board needed): `./preview/build.sh` -> `preview/zumbi-sheet.png` + `preview/frames/`.
  It runs the firmware's own drawing code and first a self-test of the board's frame pipeline (2 minutes of
  scripted life, every frame compared with a full redraw; must say `0 wrong`).
- USB: product "iosayudante", PID 0x81F4. Boot line on USB serial: `iosayudante <version> MAC xx:xx:xx:xx:xx:xx`.
- Wi-Fi setup: with no saved network the board opens `iosayudante-XXXX` (last 4 hex digits of the Wi-Fi MAC,
  uppercase); Zumbi holds a sign with that name and 192.168.4.1. The rest of the Wi-Fi behaviour is the finger's.
- Pins: all in `src/boards/round146.h` (a clone with other pins is a one-file change). Lines marked VERIFY come from
  Waveshare's demo code only, not their pin table: battery ADC (GPIO8), PWR key (GPIO6), power latch (GPIO7),
  the motion-sensor axes, and whether the panel's TE line pulses on GPIO18.

The pet:
- Life: egg (5 taps hatch it) -> chick -> adult (2 days and level 3) -> golden (14 days of good care). Bars around the
  edge: nectar (left), happy (bottom), energy (right). They fade over hours, never minutes; it never dies, only gets
  sad and droopy. Care gives XP and levels. It sleeps 22:00-07:00 (screen dims) and wakes in the morning.
- Touch: tap Zumbi = hearts + chirp. Buttons: flower = feed (it flies to a fuchsia and sips), ball = 20 s game (tap the
  flowers), moon = nap. Swipe left: stats card (age, level, helps), again: settings (name, brightness, sound, language
  ES / EN / both).
- Motion: tilt = it leans; shake = wakes it; shake hard = dizzy eyes.
- The board's job: every AT/AD/T/G command makes it zip sideways and counts on "Ayudas / Helps". No USB host = a "?"
  bubble. Screen off after 2 min idle (stays on while taps keep coming); touch, shake or PWR wakes it.
  PWR short press = screen off/on; hold 3 s = power off on battery.
- Saves to Preferences ("zumbi") every minute and when it falls asleep. Clock: the RTC (UTC), set by NTP on Wi-Fi;
  time zone `PET_TZ` in round146.h (default US Central).

Files: `src/pet/gfx.*` (anti-aliased renderer, RGB565 + dither), `zumbi.*` (life + drawing), `frame.h` (cached
background, double buffer, changed rows only), `pet_board.cpp` (screen, touch, sensors, sound, the pet task on core 0,
never blocking the command loop), `spd2010_init.h` (panel start-up values, Espressif, Apache-2.0), `font_nunito.h`
(Nunito ExtraBold, SIL OFL, made by `tools/make_font.py`; licence in preview/fonts/).
The Flipper envs (`flipper_s2`, `flipper_s2_ota`) build the same code as before: every iosayudante change in
usb_main.cpp is inside `#ifdef IOSAYUDANTE`.

Tools added here: `make-iosayudante.sh` (merged image + json), `preview/build.sh` (Mac preview + pipeline self-test),
`tools/make_font.py` (bakes the font header).
