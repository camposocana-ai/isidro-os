# Clash Pilot (iPhone, no Mac)

The plan is in [PLAN.md](PLAN.md). An iPhone app + ReplayKit broadcast extension that reads Clash Royale, runs the
cr-eye Eye + Brain on the phone, and drags cards through the Clash Finger board (USB mouse in the iPhone's port,
commands by UDP 4210 over Wi-Fi).

## Build and install (Mac)

```bash
cd ~/Desktop/cr-eye/iphone-bot && xcodebuild -project ClashPilot.xcodeproj -scheme ClashPilot -configuration Release -destination id=<UDID> -derivedDataPath build/dev DEVELOPMENT_TEAM=YOURTEAMID -allowProvisioningUpdates build
```

```bash
xcrun devicectl device install app --device <UDID> build/dev/Build/Products/Release-iphoneos/ClashPilot.app
```

The Eye/Brain sources are compiled in place from `../Sources/CREye` (all but `main`, `Capture`, `Hands`); the data
(`crhome/`) is copied from `../data` and `../templates` on every build (`Config/copy-crhome.sh`). No app group
(Dec 19 2026: the App Store Connect keys can't make profiles), so the app and extension talk over loopback UDP.

Numbers on the Mac: `python3 tools/pilot-listen.py` (UDP 4299). Time a read with no taps (phone unlocked):
`xcrun devicectl device process launch --device <UDID> --terminate-existing com.chenchosapps.clashpilot -- --bench`.

## On the phone

1. Clash Finger board in the iPhone's USB-C port; Settings > Accessibility > Touch > AssistiveTouch on.
2. Clash Pilot: **Ping board** (iOS asks for Local Network: allow), then the round button > Start Broadcast.
   Board with a key (protocol v4, Dec 20 2026): Settings > **Board key**, paste the key from the Mac's
   `tools/finger-key.sh` once (Keychain, shared with the broadcast extension through Config/Keychain.entitlements;
   never shown or logged). A keyed board answers an unsigned ping with "ERR auth".
3. Modes: **Proof** (frames, memory, board ping), **Pointer** (moves the pointer, never clicks), **Watch** (reads and
   decides, touches nothing), **Play** (drags the Brain's plays; Training match first).
