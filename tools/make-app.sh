#!/bin/zsh
# Builds "Clash Hands.app" into /Applications: the SwiftUI app + the cr-eye engine inside it, signed with the
# Apple Development certificate (a stable signature keeps the Screen Recording + Accessibility permissions).
# --from DIR: install the cr-eye + ClashHands binaries in DIR (the ones tools/cr-gate.sh tested, work/gate/out) instead of
# building (review Dec 20 2026 A4: install exactly what was tested). The old app is kept, not deleted: the last 3 go to
# ~/Library/Application Support/Clash Hands/old-apps/ (review C14). Roll back: tools/make-app.sh --rollback (newest kept).
set -e
cd "$(dirname "$0")/.."
APP="/Applications/Clash Hands.app"; KEEP="$HOME/Library/Application Support/Clash Hands/old-apps"
if [[ ${1:-} == --rollback ]]; then
  last=$(ls -td "$KEEP"/*.app 2>/dev/null | head -1); [[ -n $last ]] || { echo "no kept app"; exit 1; }
  bad="$KEEP/rolled-back-$(date +%Y%m%d-%H%M%S).app"; mv "$APP" "$bad" && mv "$last" "$APP" && echo "Rolled back to $(basename "$last") (the replaced app is $bad)"; exit 0
fi
if [[ ${1:-} == --from ]]; then BIN=${2:?--from needs a folder}
else swift build -c release --product cr-eye >/dev/null && swift build -c release --product ClashHands >/dev/null; BIN=.build/release; fi
[[ -x $BIN/cr-eye && -x $BIN/ClashHands ]] || { echo "no binaries in $BIN"; exit 1; }
T=$(mktemp -d)
mkdir -p "$T/Clash Hands.app/Contents/MacOS" "$T/Clash Hands.app/Contents/Resources"
cp $BIN/ClashHands "$T/Clash Hands.app/Contents/MacOS/ClashHands"
cp $BIN/cr-eye "$T/Clash Hands.app/Contents/MacOS/cr-eye"
swift tools/icon.swift "$T/icon.png" && mkdir "$T/i.iconset"
for s in 16 32 128 256 512; do sips -z $s $s "$T/icon.png" --out "$T/i.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$T/icon.png" --out "$T/i.iconset/icon_${s}x${s}@2x.png" >/dev/null; done
iconutil -c icns "$T/i.iconset" -o "$T/Clash Hands.app/Contents/Resources/AppIcon.icns"
cat > "$T/Clash Hands.app/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.chenchosapps.clashhands</string>
<key>CFBundleName</key><string>Clash Hands</string><key>CFBundleDisplayName</key><string>Clash Hands</string>
<key>CFBundleExecutable</key><string>ClashHands</string><key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>1.0</string><key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
<key>LSMinimumSystemVersion</key><string>14.0</string><key>NSHighResolutionCapable</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>Your iPhone's Play and Deck buttons reach Clash Hands over your home Wi-Fi.</string>
</dict></plist>
PL
ID=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/{print $2; exit}')
codesign --force --options runtime --sign "${ID:--}" "$T/Clash Hands.app/Contents/MacOS/cr-eye"
codesign --force --options runtime --sign "${ID:--}" "$T/Clash Hands.app"
mkdir -p "$KEEP"
if [[ -d $APP ]]; then
  v=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist" 2>/dev/null || date +%Y%m%d%H%M)
  rm -rf "$KEEP/Clash Hands $v.app"; mv "$APP" "$KEEP/Clash Hands $v.app"
  ls -td "$KEEP"/Clash\ Hands\ *.app | tail -n +4 | while read -r old; do mv "$old" "$HOME/.Trash/" 2>/dev/null || true; done
fi
mv "$T/Clash Hands.app" "$APP" && rm -rf "$T"
codesign --verify --deep "$APP" && echo "Installed $APP (signed: ${ID:-ad-hoc})"
