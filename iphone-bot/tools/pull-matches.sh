#!/bin/zsh
# Copy every match Clash Pilot recorded on the phone into cr-eye/matches/iphone/<start>/ (frames, plays.txt,
# summary.json). The phone never deletes a match; this only copies, skipping matches already on the Mac.
# Usage: tools/pull-matches.sh [DEVICE_UDID]   (default: the test iPhone)
set -e
U=${1:-00000000-0000000000000000}
DEST=~/Desktop/cr-eye/matches/iphone; mkdir -p $DEST
T=$(mktemp -d); trap 'rm -rf $T' EXIT
xcrun devicectl device copy from --device $U --domain-type appDataContainer \
  --domain-identifier com.chenchosapps.clashpilot.broadcast --source Documents/matches --destination $T/m >/dev/null
n=0
for d in $T/m/*(N/); do
  b=${d:t}
  if [[ -d $DEST/$b && $(ls $DEST/$b | wc -l) -ge $(ls $d | wc -l) ]]; then continue; fi
  mkdir -p $DEST/$b; cp -n $d/* $DEST/$b/ 2>/dev/null || true; n=$((n+1))
  echo "$b: $(ls $d/*.jpg 2>/dev/null | wc -l | tr -d ' ') frames, $(wc -l < $d/plays.txt 2>/dev/null | tr -d ' ') plays"
done
echo "copied $n new/updated match(es) to $DEST"
# pictures of screen sizes that had no map yet (Documents/unmapped), for fitting a new map
mkdir -p ~/Desktop/cr-eye/matches/iphone-unmapped
xcrun devicectl device copy from --device $U --domain-type appDataContainer --domain-identifier com.chenchosapps.clashpilot.broadcast \
  --source Documents/unmapped --destination $T/u >/dev/null 2>&1 && cp -n $T/u/* ~/Desktop/cr-eye/matches/iphone-unmapped/ 2>/dev/null && \
  echo "unmapped pictures: $(ls ~/Desktop/cr-eye/matches/iphone-unmapped | wc -l | tr -d ' ')" || true
