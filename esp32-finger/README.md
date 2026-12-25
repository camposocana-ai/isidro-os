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

## Dec 23 2026: Bluetooth, and the 1.8" AMOLED board (branch feat/amoled18-zumbi, not merged)

**Bluetooth (Isidro: "we will need to make it work with bluetooth ... priority is ble").** The ESP32-S3 gift boards
are now also a Bluetooth LE mouse (`src/ble/ble_link.*`, built with `-DFINGER_BLE`; the Flipper's S2 has no
Bluetooth). Same pointer as over the cable (exact position + button), so the phone's port stays free for the charger.
- Pair: iPhone/iPad Settings > Bluetooth > `iosayudante-XXXX`; Zumbi holds up a 6-digit code, type it on the phone.
  Only someone holding the board can pair (new code each time, 90 s to finish). Up to 3 phones are remembered.
- While a paired phone is connected the pointer goes over Bluetooth, otherwise over the cable as before. A press goes
  to one link, a release to both. Taps are paced to the phone's listening rhythm (11 to 30 ms, the phone decides), so
  a tap over Bluetooth is slower than the cable's ~38 ms.
- Commands over Bluetooth too: service `c1a50001-6f0b-4a3e-9d2b-c1a5f1a9e001`, write a line (ending in a line feed) to
  `...0002`, the reply is a notification on `...0003`. Only a phone paired with the code may write, and a board with
  a key takes only signed (v4) packets there, like over Wi-Fi.
- `BLE?` -> `OK BLE off|wait|pair|link|yes name=... every=<ms>ms phones=<n> heap=<bytes>`; `P` ends with `ble=...`.
  `BLE forget` (USB serial only) forgets every phone.
- State Dec 23: builds for both S3 boards and runs on the AMOLED board (announcing, `ble=wait`). **Not yet tried with
  a phone**: pairing, whether iOS follows the exact-position pointer over Bluetooth, and tap timing are open.

**Isidro OS** (Isidro, Dec 23 2026: "Lets call our firmware Isidro OS. Lets make it super easy to use, easy swipes and
smooth.. smooth touch bigger wording and text. Let the board be the HOME away from home"). Version 1.3.0.
- Name: the screens and the settings page say "Isidro OS" (`OS_NAME` in `src/pet/zumbi.cpp`). The technical names stay
  as they were (network and Bluetooth name `iosayudante-XXXX`, USB product, update file names, the web pages), so
  boards already given away and their update files keep working.
- Bigger text: nothing under 22 px on the AMOLED board (18 px only on the round one where the circle leaves no room);
  the clock is 26 px, codes on the signs up to 44 px. Sizes are baked by `tools/make_font.py` (F14 to F60). Signs pick
  the biggest size that fits (`fitFont`). The three buttons went from 54 to 68 px across, with a 44 px touch radius;
  settings rows are 54 px high on the AMOLED board with bigger +/- and switch.
- Pair with Clash Pilot over Bluetooth: `../iphone-bot/Shared/PilotBLE.swift` (Board tab > Bluetooth).
- Smooth swipes (`src/pet/frame.h`): each page has a finished picture in the panel's own format (RGB565, in PSRAM);
  while a swipe is under the finger or settling, a frame is two pictures side by side copied straight into the strips
  that go to the panel, nothing is drawn. Measured on the 1.8" board with the scripted swipe (`PETSW`, then `PET?`
  shows `slide=<frames>,<average ms>,<slowest ms>`): 54 frames, 26 ms average (first version, 32-bit pictures copied
  into a frame buffer: 76 ms), slowest 62 ms (the first frame, which converts the picture on screen). The loop caps
  at 30 frames a second. The other pages' pictures are redrawn one at a time when idle (`shots=` counts them).
- Smooth touch: touch is read by its own task about 120 times a second and queued (before: once per drawn frame, so
  a quick tap could fall between two reads). A touch that wakes a dark screen only wakes it.
- Ordinary frames (Zumbi moving), measured on the 1.8" board with `PET?` (Dec 23 2026, evening):
  before 144 ms a frame (draw 120 = copy 16.5 + shapes 103; send 22; 236 rows x 368 columns), about 7 frames a
  second. After: **26 to 29 ms a frame** (draw 19 to 21 = copy 4.5 + pictures 14.5; send 5 to 7; 177 rows x 123
  columns), so the loop's cap of 30 frames a second is reached. Swipes unchanged: `slide=69,26,62`. How:
  - Sprites (`gfx.h` Sprite / `Canvas::blit`, `zumbi.cpp` `sprite()`): the chip needs about 2 microseconds for every
    pixel of a shape (counted on the Mac: 58,000 pixel steps for the egg screen, 132,000 for the grown bird), a copy
    about a tenth. Whatever keeps its shape is drawn once into a small see-through picture and then only copied,
    moved, turned and scaled, smooth to a fraction of a pixel: the bird as far wing, body, face and near wing, the
    egg, nest, branch, feeding flower, game flowers, shadow, "?" bubble, the sign cards with their words, the three
    care bars, the three buttons. 28 slots, the least recently used one makes room. A picture depends only on its
    key, so the self-test still compares every frame with a full redraw (0 wrong on both screens).
    `PET?` ends with `spr=<pictures drawn>,<times there was no memory>`: the second number must stay 0.
  - Columns as well as rows (`frame.h`): only the box that changed is copied back and sent (`cols=` in `PET?`). On
    the 1.8" panel the box is rounded to 4 columns and 2 rows; the round board still gets full-width rows (never
    tried there with narrower windows).
  - The sky (gradient, daylight, soft discs, stars) is one cached picture, redrawn only when its colours change,
    which now happens in 5-minute steps (`skyFor`). Counted on the Mac, a background redraw fell from 278,000 pixel
    steps to 135,000 with nothing cached and far fewer once the bars' and buttons' pictures exist.
    NOT measured on the board yet: how long a frame takes when the background is redrawn (a button press, the
    minute changing). Before these changes one such frame was seen at 337 ms (draw 291). `PET?` has no number
    for it; add one (slowest frame since the last `PET?`, and the background's own time).
  - Still slow, known: the game (the timer ring makes every frame a full one), a golden bird's halo (drawn afresh
    every frame), the stats and settings pages' glass panel, and the other pages' pictures being redrawn every
    minute because the minute is in every page's key (`shots=` climbs by 2 a minute).
- The Home page and the timing commands came on Dec 24: see "Dec 24 2026" below.
- Tools: `tools/dev-flash.sh` (build, two-hop flash of a board on the Mac's USB, print `PET?`), `tools/board-say.py`
  (send command lines over USB serial, print the replies).
- Watch: free internal memory is about 22 KB with Wi-Fi and Bluetooth both on (`BLE?` shows `heap=`); not yet tried
  with a phone connected over Bluetooth at the same time.

**The 1.8" AMOLED board** (Waveshare ESP32-S3-Touch-AMOLED-1.8, 368x448): env `iosayudante_amoled18`, pins in
`src/boards/amoled18.h`, preview with `./preview/build.sh amoled18`. Only the revision with a CO5300 screen + CST816
touch is driven (the older SH8601 + FT3168 one is not, yet). `PET?` over USB serial says what the board sees: every
chip, the last touch, the power chip, and how long a frame takes.
- Re-flash a board that already runs ours: esptool on its serial port drops it into the loader, which shows up as a
  NEW port (`cu.usbmodem1101`); flash there, then `--after watchdog-reset` starts the app (a normal reset stays in
  the loader).
- Drawing speed: the chip has no fast divide or square root (each ~15 multiplies, measured), which made a bird frame
  ~250 ms. The hot shapes in `gfx.h` are now divide-free (egg scene 304 -> 87 ms a frame); the bird scene is still
  being brought down. The round board gets the same speed-up.

## Dec 24 2026: Home page, and eyes for a chat that cannot see the screen (same branch, not merged)

**State: flashed on the 1.8" board Dec 24 2026 about 7:30 PM and measured there** (numbers below). Both builds
(`iosayudante_amoled18`, `iosayudante`) and both Mac self-tests (0 wrong) were run again after the memory fix.

**Measured on the board (Dec 24 2026, chick stage, evening sky, scripted touches):**
| What | Time |
|---|---|
| Ordinary frame, Home | 12 to 13 ms (draw 8 to 9, send 2 to 3) |
| Ordinary frame, Zumbi's page | 27 to 30 ms (draw 20 to 22, send 6 to 7) |
| Ordinary frame, Stats / Settings | 9 to 10 ms |
| Swipe frame (`slide=`) | 25 to 26 ms average, slowest 58 to 65 |
| Background redrawn, Home (minute change) | 47 to 50 ms |
| Background redrawn, Zumbi's page, pictures already made | 59 ms |
| Background redrawn, Zumbi's page, feed button pressed | 101 ms (the three buttons are made again as "not live") |
| Background redrawn, Settings (arriving, or a tap on a row) | 186 to 190 ms |
| Background redrawn with the sky repainted (5-minute step at dawn and dusk) | 221 to 420 ms seen |
| Slowest whole frame seen | 506 ms (draw 462): falling asleep on Zumbi's page (branch, folded wings, buttons, all new) |
| A page picture for the swipes (`shot=`) | 113 to 335 ms, about once a minute |
So the number step 1 owed: a button press on Zumbi's page costs one frame of about 160 to 230 ms (background 101 ms
of it). STILL TOO SLOW, in order of how often a person sees it: Settings taps (190 ms each), the feed / sleep button
press (100 to 420 ms), the once-a-minute page picture (a hitch of 0.1 to 0.3 s in Zumbi's hover), the sky repaint.
Ideas, not tried: keep both looks of the buttons as pictures from the start; make the settings rows pictures; draw
a stale page picture only when a finger goes down instead of every minute; repaint the sky into its cache over
several frames.

**Big memory ran out (found and fixed Dec 24).** With 4 page pictures and the kept panel, `spr=` showed 6 pictures
that found no memory (the feeding flower was among them). Now a slot gives back the surplus when a small picture moves
into a big slot (`Sprite::reserve`), and when memory is short the pictures used longest ago give theirs back
(`spriteFill`, `Sprite::release`). `PET?` ends with `big=<free>K,<largest piece>K,<pictures that gave memory back>`.
After the fix: `spr=104,0`, `big=660K..1576K`, 3 given back, swipes unchanged. Adding a fifth page costs 330 KB more:
watch `big=` and the second number of `spr=`.

**Seen, not explained:** `PETSW` started on Zumbi's page once ended on Home instead of back on Zumbi's page (one of its
two drags did not turn the page). Two chats ran `tools/dev-flash.sh` in this folder in the same minute once; one
build failed with "Image does not have a valid ELF header" (both wrote the same files). One flasher at a time.

**Home (Isidro: "Big clock + Zumbi (Recommended)"; "Let the board be the HOME away from home").** The pages are now,
left to right: 0 Home, 1 Zumbi, 2 Stats, 3 Settings (`PetPage`, `PET_PAGES` 4 in `src/pet/zumbi.h`); the board starts
on Home. Pictures: `preview/frames-amoled18/23-home.png` to `27-egg-wifi-setup.png` (and `preview/frames/` for the
round board).
- Home shows: a status row with bigger marks (Wi-Fi, AM or PM in the middle, the link dot, the battery; 1.5 times the
  old size on the 1.8" board), the time in 120 px digits (92 px on the round board; `src/pet/font_clock.h`, made by
  `tools/make_font.py --clock`, digits, colon and dash only; "12:00" is 318 px of the 368), the date (Spanish 34 px
  "Jueves 24 dic", English 26 px under it "Thursday, Dec 24"; one line when one language is chosen), Zumbi alive at
  0.62 size (the egg in its nest before it hatches; asleep on the branch at night), one line with a dot:
  "Conectado · Connected" (green) or "Sin teléfono · No phone" (hollow), and four page dots.
- 12-hour clock (`PetWorld::clock24` false). There is no switch for it yet: it comes with the settings in step 3 and
  must be saved in a SECOND Preferences entry (`PetSave` keeps its 64 bytes). My call, Isidro has not been asked.
- A tap on Zumbi on Home pets him there (hearts, chirp); on the egg it opens Zumbi's page, where the egg is hatched;
  asleep at night it peeks. Particles now carry their page (`Particle::page`, `PetWorld::partPage`).
- Night sleep starts on Home as well as on Zumbi's page, and the screen dims to 8% there too.
- A sign (Wi-Fi setup, update code, Bluetooth code) is held up on Zumbi's page, so `pet_update` now goes to that page
  when a sign comes up, whichever page was open. Before, a board resting on another page showed no code at all.
- An egg now shows the signs too (the card sits under the nest). Before, a board that had not hatched showed no Wi-Fi
  setup sign and no Bluetooth code: a new family board would have had no way to show its code.
- Each page's key (`pet_staticKey`) holds only what that page shows. Before, the minute was in every page's key, so
  every page's picture was redrawn every minute. Now the minute redraws only Home and Zumbi's page.
- The frosted panel behind Stats and Settings is one kept picture (`gGlass`), not drawn afresh each time. It is NOT in
  the 28 sprite slots on purpose: a slot keeps the biggest size it ever held.

**`PET?` now ends with** `slow=<ms>,<draw>,<send> bg=<last>,<slowest>us x<count> shot=<ms> page=<n> mode=<n> stage=<n>
screen=<0|1>`:
- `slow`: the slowest frame since the last `PET?` (swipe frames are not counted here, `slide=` has them), with its
  draw and send parts. Each `PET?` starts the count again, so ask once to clear, do the thing, ask again.
- `bg`: the background being redrawn (a button press, the minute changing): the last one and the slowest one in
  microseconds, and how many there were since the last `PET?`. It is part of that frame's draw time.
- `shot`: the slowest page picture made for the swipes since the last `PET?` (it runs after a frame, when idle).
- `page`: 0 Home, 1 Zumbi, 2 Stats, 3 Settings. `mode`: 0 splash, 1 idle, 2 feed, 3 play, 4 play end, 5 sleep.
  `stage`: 0 egg, 1 chick, 2 adult, 3 golden. `screen`: 0 when the screen is dark (a first touch only wakes it).

**A finger that is not there** (USB serial only, refused over Wi-Fi and Bluetooth, so nothing the screen asks a person
to accept can be answered from the phone or the network): `PETTAP x y [ms]` and `PETDRAG x1 y1 x2 y2 ms`, in SCREEN
pixels, through the touch task's queue like a real finger. On the 1.8" board screen x = design x - 22 and screen y =
design y + 18. Useful spots there: Zumbi on Home 184,318; on Zumbi's page the bird 184,210 and the three buttons
96,360 / 184,360 / 272,360 (feed, play, sleep); next page `PETDRAG 300 224 60 224 300`, previous page
`PETDRAG 60 224 300 224 300`.

**To measure when the board is back** (the number step 1 still owes: a frame with the background redrawn):
```
tools/dev-flash.sh
tools/board-say.py "PET?"                                   # page=0 mode=1 expected; clears the slowest-frame count
tools/board-say.py --wait 2 "PETDRAG 300 224 60 224 300" "PET?"   # to Zumbi's page: page=1
tools/board-say.py --wait 2 "PETTAP 96 360" "PET?"          # feed: mode=2, bg= and slow= are the button-press frame
tools/board-say.py --wait 65 "PET?" "PET?"                  # a minute passes: bg x1 (or x2), shot= the Home picture
```
Write the numbers here. If `slow` is still far over 60 ms, the README's "Still slow, known" list says where to look.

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


## Dec 25 2026: settings from the app (`CFG`), backgrounds, and the name the app looks for

Isidro: "board still doesnt work with clash pilot? should be configured and customised such as pet name through the
app." Then: "lets add customisation, make it super user friendly UI and customizarion settings/abilities".

**On the board since Dec 25 about 12:30 PM** (1.4.0), both previews 0 wrong, both firmware builds pass. Measured there:

| Check | Result |
|---|---|
| `CFG?` and every key over the cable | OK; a bad value answers `ERR CFG ...` and changes nothing |
| `CFG` over Wi-Fi (UDP 4210) | OK |
| Settings after a restart (`R`) | kept (`bright=60 clock=24 theme=ocean pet=0 name=Lulú`) |
| Phone pairing after the flash and the restart | kept (`BLE?` `phones=1`) |
| `ping clash-finger.local` | answers from the board, before and after a restart |
| Home at rest with Zumbi hidden | `ms=1 draw=0` |
| Page swipe with Zumbi hidden (`PETSW`) | `slide=56,25,60`: 25 ms a frame |
| Pictures that found no memory | 0 (`spr=65,0`) |

Not checked: `CFG` over Bluetooth (no phone was connected), a real power cut, the app panel on a phone.

- **Why the app could not find this board on Wi-Fi:** Clash Pilot looks for `clash-finger.local` only; this board
  answered only as `iosayudante-xxxx.local`. Now it answers to `clash-finger.local` as well (`aliasName()` in
  `src/usb_main.cpp`), unless another board on the network already has that name.
- **`CFG?`** reads the settings, **`CFG key=value`** changes one (USB serial, UDP 4210, Bluetooth):

  | key | values |
  |---|---|
  | `name` | up to 15 bytes, to the end of the line; empty = one of the board's own names |
  | `lang` | `both`, `es`, `en` |
  | `sound` | `1`, `0` |
  | `bright` | `10` to `100` |
  | `clock` | `12`, `24` |
  | `theme` | `sky` (follows the day), `black`, `ocean`, `sunset`, `forest`, `rose` |
  | `pet` | `1`, `0`: `0` hides Zumbi and his two pages (the pages are then Home, Settings). Isidro, Dec 25: "Keep, with a switch" |

  The reply holds every setting, the name last: `OK CFG lang=both sound=1 bright=80 clock=12 theme=sky pet=1
  themes=sky,black,ocean,sunset,forest,rose os=1.4.0 name=Zumbi`. A bad value answers `ERR CFG ...` and changes nothing.
  `clock` and `theme` live in a second saved entry (`"cfg"`); the pet's own save is unchanged.
- **The app's side** is `board-customise-2026-12-25.diff` in the worktree root: a "Customise" panel in the Board tab.
- Version 1.4.0. Preview pictures 28 to 33 show the backgrounds, 34 to 36 the board with Zumbi hidden.
- To check on the board after flashing: see "First thing when the board is on the Mac's USB again" in
  `HANDOFF-amoled18.md` (last section).

## Dec 25 2026 (later): Settings on the board itself, and the Clash Pilot page (same branch, not merged)

Isidro: "lets add customisation, make it super user friendly UI and customizarion settings/abilities" and "lets add
our clash pilot app/options to the board itself".

**Where it stands.** Version 1.5.0 (the new Settings page) is ON the board and measured there. Version 1.6.0 adds the
Clash Pilot page and the tap gate: built, both previews 0 wrong, both firmware builds pass, **NOT flashed**, because it
makes the board refuse to tap until someone accepts the warning on its screen. Isidro said yes to that flash by pop-up
(Dec 25, about 4:15 PM: "Flash it now (Recommended)") and judged the new Settings page on the glass ("Looks good"),
but by then the board was no longer on the Mac's USB (another chat's board was), so nothing was flashed.
`tools/dev-flash.sh` and `tools/board-say.py` now only talk to the board whose serial number is in its port name
(`0000`; `BOARD_ID=` for another, `FORCE=1` / `--port` to override): they used to take the first port they found.

### Checked on the board before the new work (1.4.0)

| Check | Result |
|---|---|
| `P`, `CFG?`, `BLE?` | alive on Wi-Fi and the cable; `phones=1` before and after a restart |
| `CFG theme=`, `clock=`, `name=` then a restart (`R`) | kept |
| `CFG pet=0` / `CFG pet=1` | the row of pages ends at page 1 / at page 3 |
| `ping clash-finger.local` and `ping iosayudante-0000.local` | both answer from the board |
| Pictures that found no memory | 0 |

Small fix found on the way: `CFG name=` (emptied) answered `name=` with nothing after it; it now answers the board's
own name for the pet. Not checked: a real power cut (only `R`), `CFG` over Bluetooth.

### Settings, made friendly (1.5.0, on the board)

- **A list of big rows** (58 px tall on the 1.8", 56 px on the round screen, text 22 px and up), five to a screen on the
  1.8" and four on the round one. A flick up or down, or the "1/2" button, shows the other rows. Each row says what it
  is set to at its right.
- **A tap on a row opens its sheet**, which fills the page and has one big "Listo · Done" button:

  | Row | Sheet |
  |---|---|
  | Fondo · Background | six swatches, the picked one ringed in green |
  | Reloj · Clock | 12 h or 24 h |
  | Idioma · Language | both, Spanish, English |
  | Brillo · Light | minus and plus (10 to 100), a big number and a bar |
  | Sonido · Sound | on or silent |
  | Mascota · Pet | show or hide ("Nothing is erased") |
  | Nombre · Name | the board's names as chips (greyed while the pet is hidden) |
  | Wi-Fi, Bluetooth, Acerca de · About | only to read: network, signal, address; state, name, phones remembered; version, board name, the update address |

  Everything `CFG` can change can now be changed with a finger, and the two stay in step.
- **Swiping to another page is off while a sheet is open** (`pet_canSwipe`).
- **What is saved where:** background, clock and the pet switch in `"cfg"` (`PetCfg`), the rest in the pet's own save,
  which is still 64 bytes.
- **Code:** `setHits()` in `src/pet/zumbi.cpp` lists everything a finger can press, so the drawing, the press
  highlight and the taps cannot disagree. `PetSheet` in `zumbi.h`. Preview pictures 16 and 37 to 48.

Measured on the board with scripted touches (`PETTAP`, `PETDRAG`; `bg` in `PET?`):

| What | Before the two speed-ups | Now |
|---|---|---|
| A tap on a row, Done, the 1/2 button | 198 to 202 ms | **97 to 101 ms** |
| A tap inside the light sheet | 118 ms | **57 to 59 ms** |
| Picking another background (the sky is repainted) | 405 ms | 315 to 375 ms |
| A page swipe (`slide=`) | 26 ms a frame | 26 ms a frame (unchanged) |
| Pictures that found no memory (`spr=`) | 0 | 0 |
| Big memory free (`big=`) | | 1.5 to 1.7 MB, largest piece 1.5 MB |

The two speed-ups: `Canvas::blit` takes a short cut for a picture that is neither scaled nor turned, and the sky WITH
the frosted panel on it is kept as one finished picture (`glassPanel()`, 660 KB of big memory) and copied.

Still slow: picking a background. Isidro on the look and feel of the page on the glass (pop-up, Dec 25): "Looks good".
On the round screen two rows and a few sheet labels reach a little past the inner circle of the frosted panel.

### Clash Pilot, on the board (1.6.0, built, NOT flashed)

The board is the phone's finger. It cannot see the phone's screen, so reading the match stays in the phone app. The
new page shows what the board itself knows, and holds the one control that is the board's own.

- **The row of pages** is now Home, Zumbi, Stats, Clash Pilot, Settings; with Zumbi hidden: Home, Clash Pilot,
  Settings (`posIn` / `kindIn`, `PAGE_PILOT`, `PET_PAGES` 5: one more kept page picture, 330 KB of big memory).
- **The warning comes first.** Until a finger on the board's own screen taps "Acepto · I accept", the page is the
  warning: "Algunos juegos prohíben el juego automático. Podrías perder tu cuenta para siempre. / Some games ban
  automated play. You could lose your account for good." (the round screen says it without "para siempre / for
  good"). Nothing else accepts it: no command does, and the scripted finger (`PETTAP`) is taken from the cable only.
  The yes is saved in `"cfg"` (`PetCfg` grew from 4 to 8 bytes; a board that saved the 4-byte shape keeps its
  settings. A build older than 1.6.0 would not read the 8-byte shape and would start from its defaults).
- **After that the page shows:** the three ways to the phone (Cable, Wi-Fi, Bluetooth: a green dot when up), the taps
  done since the board started (counted live, a green blink at each), what the app last said it is doing, the tap
  timing, and one big button: "Parar · Stop" (red) or "Iniciar · Start" (green). A tap on the timing row opens a sheet
  that reads hold, settle, step and mode. They are only read here: the app sets them itself at the start of a run
  (`TP 8 <hold>`), so a value changed on the board would be overwritten.
- **The gate** (`src/usb_main.cpp`, `runOne`): while the warning is not accepted, every command that moves or presses
  the phone's pointer (`A AT AD RM M H T G D C`) answers exactly `ERR ban-warning: accept on the board`; while Stop is
  pressed, exactly `ERR stopped: press Start on the board`. `U` (release) always runs, and the board lets go of a held
  press the moment the gate closes. `P TP S K W CFG PILOT BLE? KEY LED` are not gated. A refused command lights the
  screen and brings the Clash Pilot page up (at most once in 20 seconds of refusals, so the page can be left).
  Stop is not saved: after a restart the board is on Start again.
- **`PILOT?`** reads; **`PILOT state=<word>`** is the app saying what it is doing (1 to 11 lowercase letters; the page
  knows `off idle menu battle paused` and shows "Sin app · No app" when nothing was said for 90 seconds, so the app
  should repeat it at least every 30 seconds); **`PILOT want=stop`** stops from anywhere; **`PILOT want=run`** and
  **`PILOT accept=0`** (show the warning again) are taken from USB serial only. All answer one line:

  `OK PILOT v=1 gate=open accept=1 want=run seq=3 taps=312 all=1596 tp=8,18 step=1 mode=abs app=battle age=2`

  `gate` is `open`, `warn` or `stop`; `seq` goes up by one each time accept or want changes (0 at start); `taps` since
  start, `all` since the board was new; `tp` is settle,hold in ms; `app=none age=0` when the app never spoke.
  Bad input answers `ERR PILOT ...`.
- **The app's side is not built.** These lines were sent to the Clash coordinator chat before the board side was
  built ("reads clean", no changes asked). Nothing in `iphone-bot/` was touched.
- **Tested on the Mac only:** the self-test now swipes to the page, checks that a refused tap brings the warning up,
  that a tap off the button accepts nothing, that the button accepts, then the timing sheet, Stop and Start
  (`./preview/build.sh amoled18` and `./preview/build.sh`: 3600 frames, 0 wrong, plain and sliding). Preview pictures
  49 to 54.
- **Not tested, because it is not on the board:** the gate with real commands, `PILOT` over the cable, Wi-Fi and
  Bluetooth, the page's redraw time, big memory with the fifth page picture (`big=` and `spr=` in `PET?`), a held
  press let go at Stop.

**After flashing 1.6.0**, from the Mac: `tools/board-say.py "PILOT?" "AT 16000 16000"` must answer `gate=warn` and
`ERR ban-warning: accept on the board` (and the screen must come up on the warning). The accepting is Isidro's own
finger. Then `PILOT?` says `gate=open`, `AT` answers `OK`, and Stop / Start on the glass change `want=` and `seq=`.
Then `PET?` for `spr=` (second number 0) and `big=`.
