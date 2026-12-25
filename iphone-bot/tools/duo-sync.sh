#!/bin/zsh
# duo-sync.sh: copy the Duo's newly finished Clash Pilot matches to the Mac by itself (Dec 20 2026, Isidro picked
# "Yes, auto when home (Recommended)" to "Should your Duo's matches go to the Mac automatically, so every game you
# play with Clash Pilot trains the bot?").
# Runs every 10 min from launchd (com.chenchos.clash-duo-sync). When the Duo is reachable (home Wi-Fi or cable) it
# lists Documents/matches in the broadcast extension, and copies only folders the Mac lacks or has fewer files of,
# leaving out a folder changed in the last 4 min (a match still being written). It only reads from the phone: nothing
# on the Duo is deleted or changed, and the broadcast keeps running. New folders are listed in
# matches/iphone/NEW.txt for the next training run. Usage: duo-sync.sh [UDID]   --selftest checks the folder filter.
set -u
U=${1:-00000000-0000000000000000}
DEST=~/Desktop/cr-eye/matches/iphone; mkdir -p $DEST
BID=com.chenchosapps.clashpilot.broadcast
LOCK=/tmp/clash-duo-sync.lock

# which listed folders to copy: name + minutes since change; prints the names to fetch
pick() {   # stdin: "<name> <ageMinutes> <phoneFiles>" lines
  while read -r name age files; do
    [[ $name == 20??-??-??_?????? ]] || continue
    (( age < 4 )) && continue
    have=0; [[ -d $DEST/$name ]] && have=$(ls $DEST/$name | wc -l | tr -d ' ')
    (( have >= files && files > 0 )) && continue
    echo $name
  done
}

if [[ ${1:-} == --selftest ]]; then
  DEST=$(mktemp -d); mkdir -p $DEST/2026-12-20_100000; touch $DEST/2026-12-20_100000/{a,b,c}
  got=$(printf '%s\n' "2026-12-20_100000 30 3" "2026-12-20_110000 30 5" "2026-12-20_120000 2 5" "notes 30 1" "2026-12-20_100000 30 4" | pick | tr '\n' ' ')
  rm -rf $DEST
  [[ $got == "2026-12-20_110000 2026-12-20_100000 " ]] && { echo "selftest PASS"; exit 0; } || { echo "selftest FAIL: '$got'"; exit 1; }
fi

[[ -e $LOCK ]] && (( $(date +%s) - $(stat -f %m $LOCK) < 1800 )) && exit 0
touch $LOCK; trap 'rm -f $LOCK' EXIT
J=$(mktemp); T=$(mktemp -d); trap 'rm -rf $J $T $LOCK' EXIT
xcrun devicectl device info files --device $U --domain-type appDataContainer --domain-identifier $BID \
  --subdirectory Documents/matches --json-output $J >/dev/null 2>&1 || exit 0     # Duo not reachable: try next time
list=$(/usr/bin/python3 -I - "$J" <<'EOF'
import json, sys, time, datetime, collections
d = json.load(open(sys.argv[1])); files = d.get("result", {}).get("files", [])
now = time.time(); count = collections.Counter(); newest = {}
for f in files:
    p = f.get("relativePath") or f.get("path") or ""
    parts = p.strip("/").split("/")
    if len(parts) < 2: continue
    top = parts[0]
    if parts[-1] and len(parts) == 2: count[top] += 1
    m = f.get("metadata", {}).get("lastModDate") or f.get("lastModDate") or ""
    try: t = datetime.datetime.fromisoformat(m.replace("Z", "+00:00")).timestamp()
    except Exception: t = now
    newest[top] = max(newest.get(top, 0), t)
for top, n in count.items(): print(top, int((now - newest.get(top, now)) / 60), n)
EOF
)
n=0
for name in $(print -r -- "$list" | pick); do
  xcrun devicectl device copy from --device $U --domain-type appDataContainer --domain-identifier $BID \
    --source Documents/matches/$name --destination $T/$name >/dev/null 2>&1 || continue
  mkdir -p $DEST/$name; cp -n $T/$name/* $DEST/$name/ 2>/dev/null
  grep -qx $name $DEST/NEW.txt 2>/dev/null || echo $name >> $DEST/NEW.txt
  echo "$(date '+%F %T') copied $name ($(ls $DEST/$name | wc -l | tr -d ' ') files)"; n=$((n+1))
done
(( n > 0 )) && echo "$(date '+%F %T') $n match(es) from the Duo"
exit 0
