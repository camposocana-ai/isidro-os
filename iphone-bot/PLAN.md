# Clash Pilot: the iPhone bot with no Mac (plan, Dec 19 2026)

Isidro (Dec 19 2026): "start a different sessions so we can start putting everything together, our brain, an iphone
app that is reading the screen with our bot that is sending the drags to our board while on the clash royale app".

## The pieces

```
 iPhone (Clash Royale in front)
 ┌───────────────────────────────────────────────────────────────┐
 │ ReplayKit broadcast ──frames──▶ Clash Pilot Broadcast ext.     │
 │  (Control Center / in-app       │  1 convert NV12 → small RGB  │
 │   "Start" button)               │  2 Eye.read  (cr-eye core)   │
 │                                 │  3 Brain.decide              │
 │                                 │  4 card slot → drag points   │
 │                                 └──UDP 4210 "AD x1 y1 x2 y2 ms"─┼──Wi-Fi──▶ Clash Finger board
 │ Clash Pilot app: start button, mode, board address, live numbers│           (USB mouse in the
 └───────────────────────────────────────────────────────────────┘◀──USB-C──  iPhone's port)
```

| Piece | Where | State |
|---|---|---|
| Eye + Brain (`Sources/CREye`, all but `main`, `Capture`, `Hands`) | compiled straight from `../Sources/CREye` into the iOS targets (Xcode folder-synced group, no copy, no fork) | compiles for iOS (Dec 19: two `#if os(macOS)` guards added in `Menus.swift`, `Phone.swift`) |
| Data (cards, decks, rules, counters, phone-profile, templates, `troops/prints.bin`) | copied into the extension at build time from `../data`, `../templates` (~22 MB on disk) | build script |
| Board link | `Board.send` from `Phone.swift` (plain UDP sockets, works on iOS) | proven Mac → board; phone → board is the proof below |
| Broadcast extension | `iphone-bot/Broadcast` | proof: fps, memory, board ping/pointer/drag |
| App | `iphone-bot/App` | start broadcast, mode, board host, numbers from the extension |
| iPhone screen map | a new entry in `data/phone-profile.json` for the phone's size in points | needs real frames from the phone (the extension saves some) |

Bundle ids: `com.chenchosapps.clashpilot` (+ `.broadcast`), team YOURTEAMID. No app group for now: on Dec 19 both App
Store Connect keys failed to make profiles ("Your account has roles \"\""), so the app and extension talk over loopback UDP
(settings 127.0.0.1:4298, numbers 4297) and sign with the team wildcard profile.

## Order

1. **Proof: screen in, command out.** App + broadcast extension on the phone. Extension counts frames (fps, size,
   pixel format), measures its own memory (`phys_footprint`, the number iOS kills at), pings the board every 2 s
   (round trip from the phone), moves the board's pointer (no click) in "pointer" mode. Numbers go to the app and to a
   Mac listener (`tools/pilot-listen.py`, UDP 4299) so nobody has to read them off the phone.
2. **Eye on the phone.** Same build, mode "watch": every free moment the extension converts the newest frame, maps it
   into the 964 x 1448 reference frame, runs `Eye.read` + `Brain.decide`, and reports ms per read, reads per second and
   memory. Saves a JPEG every 3 s (max 40) for measuring the iPhone's screen map.
3. **iPhone screen map.** From the saved frames, measure the arena/hand/timer pieces like the iPad's
   (`cr-eye phonemap`), add the entry to `data/phone-profile.json`, check with `cr-eye read`.
4. **Hands on the phone.** Mode "play" (Training matches first): Brain's play → card slot → `AD` drag through the
   board. Same guards as the Mac Hands: battle only, elixir check, min gap, spot inside the arena, never a menu tap.
5. **Menus without the Mac** (later): Battle / OK taps through the board, with the guest-only and no-Shop/gem guards.
6. **Board without home Wi-Fi** (later): board joins the iPhone's Personal Hotspot, or the Bluetooth ESP32 (on order)
   with commands over BLE.

## Risks (biggest first)

1. **iPhone and the board's pointer.** iPhone only takes a mouse with AssistiveTouch on. The iPad needed the two-in-one
   pointer (absolute position + relative button); whether iPhone honours the absolute report is untested. If not:
   relative mode with a "home to a corner, then move" step (drift risk; never push into an edge, iOS takes it as a
   gesture). Test this first with the app's "pointer" mode.
2. **50 MB memory cap of the broadcast extension.** Apple Vision text reading and the feature-print model are loaded
   inside it. Measured in step 2; if too big: fewer OCR boxes, `.fast` recognition, digits by templates instead of
   Vision, read at a smaller scale.
3. **Speed.** Mac read ~220 ms. The phone's CPU is fast, but the extension gets less time when Clash is busy. A read
   of 300 ms or more gives ~3 reads/s, still workable (the Mac bot runs ~5).
4. **Wi-Fi between phone and board.** Needs the same network + iOS "Local Network" permission (asked by the app's
   board ping). Away from home: Personal Hotspot for the board, or BLE.
5. **USB-C port taken by the board** → the phone can't charge while it plays. Long sessions drain the battery
   (the iPad's 5% battery already lost two matches). Bluetooth board frees the port.
6. **Broadcast stops** when the phone locks, a call comes in, or memory runs out; it needs a human tap to start
   (iOS rule). The app shows when it stopped.
7. **Clash's own lag on taps** (seen on the iPad, 2-5 s with WebDriverAgent touches; the board was immediate).

## Which iPhone

Paired with the Mac: Isidro's iPhone 17 Pro Max (, his own phone: install only after his yes), the iPhone
19,4 (, likely the "iPhone Duo" that played Clash before through iPhone Mirroring; a fold changes the screen
size, so the map needs one entry per screen), a third phone (not for this). All are USB-C, so the
Flipper board plugs in by cable; the Bluetooth ESP32 is for when the port must stay free.
**Target: the test iPhone19,4 ().** Isidro's tap, Dec 19 evening: "Test iPhone (Recommended)" (relayed by the eye
session). No install on his iPhone 17 Pro Max.

## Rules kept

Guest/allowed accounts only, no gems or purchases, never a Shop/Upgrade/gem tap; Isidro does all sign-ins; no
modding or wrapping of the Clash app (ReplayKit + a USB mouse only); one driver at a time (no Clash Hands on the same
device while Pilot plays); never delete match logs.

## Improvement list (Dec 19 2026 night, Isidro: "keep thinking of ways to improve it completely. In every aspect. Reaction time, counters, conectivity, lag, etc")

Measured on the test iPhone today: read 160-180 ms (convert ~35, Eye ~130), 4-6 reads/s in a battle, a play ~370-450 ms
of board time (3 packets), memory peak ~40 MB of ~270 MB allowed, board ping 16-30 ms on home Wi-Fi.

**Built, waiting to be installed/flashed at home (not tested yet):**
- Board firmware v3 (one flash over Wi-Fi): Personal Hotspot as 2nd network with auto switch; "#id" run-once packets
  (safe resend); P reports Wi-Fi name, signal, uptime, count; stuck-press guard (3 s); R = restart; status LED.
- App: board found on the hotspot (172.20.10.2-14 sweep) or by name, re-found after 2 missed pings.
- Reaction: a play is ONE packet (timing, card, 150 ms, spot, park) sent off the reader's thread, so the screen keeps
  being read during the ~0.4 s of taps (before: the reader stood still for each play).
- Counters: the troop namer (prints.bin, ~38 MB) now ships in the extension, so the phone knows WHICH troop it faces.
  Watch memory in the first match (expect ~80 MB, limit ~270).
- Pointer parks at the top of the arena after each play (its circle sat on the cards in saved frames).
- A notification when the broadcast stops, so no match is played without Pilot.

**Next, needs the phone and measuring:**
1. Tap timing: try W 80-100 ms between card and spot, hold 40 ms (now 150 / 60). Each step = ms off every play.
2. Read speed: read tower HP every 3rd read and the timer once a second (OCR is most of the ~130 ms Eye time);
   convert the next frame while the last one is being read (overlap ~35 ms). Target 8+ reads/s.
3. DONE (built): result read from the result screen ("Winner!" above 25% = loss, below = win; trophy number on my
   name's row). Tested on the 4 saved result screens: 4/4 results, 3/4 trophy changes (one blank, none wrong).
4. Auto-upload matches to the Mac when the phone is home (the Mac listener asks for new folders), so nothing waits
   for pull-matches.sh.
5. Hand reading with the pointer: check card IDs stay right when the circle is over a card (parking should fix it).
6. DONE (built): a battle starts after 2 battle reads (was 3).
7. Counters from the Mac's learning: the phone uses the same Brain + data files at build time; rebuild the app after the
   Mac bot's tuning changes (or ship data files to the phone without a rebuild: later).

**Later, needs new hardware:**
- Bluetooth: the Flipper board (ESP32-S2) has no Bluetooth. The ordered ESP32 WROOM-32 can; test first whether iPhone
  takes an exact-position pointer over Bluetooth and whether the broadcast extension may use Bluetooth.
- A battery for the board (it now runs off the phone's port).
