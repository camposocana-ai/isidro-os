#!/bin/bash
# tools/night-run.sh PORT : keep `cr-eye play --forever` running on one phone all night (Isidro, Dec 19 2026:
# "FULL STEAM AHEAD.. keep playing matches on the iphone 12 all night"). Restarts the bot whenever it exits; exits itself
# (so the chat watching it wakes up) after 3 stops in a row on an unknown screen (a pop-up it must not tap) or 3 starts
# that die within a minute. Board off: taps go through WebDriverAgent. Log: /tmp/cr-night-PORT.log (+ /tmp/cr-iphone12.log).
PORT=${1:-8792}
HOME_DIR="$HOME/Desktop/cr-eye"
LOG=/tmp/cr-iphone12.log
cd "$HOME_DIR" || exit 1
unknown=0; quick=0
WDA_URL=${WDA_URL:-http://192.168.1.50:8100}; WDA_UDID=${WDA_UDID:-00000000-0000000000000000}
# WDA's xcodebuild test dies after some hours (Dec 20 02:07, after ~6 h): start it again when it stops answering
# "ready" is not enough: WDA can answer status yet refuse to see the screen ("Not authorized for performing UI testing
# actions", Dec 20 09:55, after another app took the phone): check a real screenshot too
wda_ok() { curl -s -m4 "$WDA_URL/status" | grep -q '"ready"' && ! curl -s -m10 "$WDA_URL/screenshot" | head -c 400 | grep -q '"error"'; }
heal_wda() {
  wda_ok && return 0
  echo "$(date '+%H:%M:%S') WDA down: restarting it" >> /tmp/cr-night-$PORT.log
  pkill -f "xcodebuild.*WebDriverAgentRunner.*id=$WDA_UDID"; sleep 2
  "$HOME_DIR/tools/wda-start.sh" "$WDA_UDID"
  for i in $(seq 1 45); do sleep 4; wda_ok && { echo "$(date '+%H:%M:%S') WDA up" >> /tmp/cr-night-$PORT.log; return 0; }; done
  return 1
}
while true; do
  # wait for a bot that is already running on this port (e.g. finishing its match before a planned restart)
  while pgrep -f "cr-eye play --fps 6 --phone http://localhost:$PORT" >/dev/null; do sleep 10; done
  # Clash Hands (the Mac app) playing the same phone through another mirror port: one driver per phone, the app wins
  # (Dec 20 10:09: both drove the iPhone 12 for ~3 min)
  while pgrep -f "Clash Hands.app/Contents/MacOS/cr-eye play" >/dev/null; do sleep 15; done
  # the replay watcher on the same phone (Dec 21 05:09: the bot started while replay-night.sh was watching TV Royale; the
  # two drove the 12 for 35 min and the replay night ended STUCK): wait for it (stop it with ~/Desktop/cr-eye/.replays-stop)
  while pgrep -f "replay-night.sh iphone12|replay-watch.py run --device iphone12" >/dev/null; do
    [ -z "$said" ] && { echo "$(date '+%H:%M:%S') waiting: the replay watcher has the phone" >> /tmp/cr-night-$PORT.log; said=1; }
    sleep 30; done; said=
  heal_wda || { echo "STUCK: WDA will not start"; exit 4; }
  rm -f "$HOME_DIR/.stop"
  [ -s "$LOG" ] && cp "$LOG" "/tmp/cr-iphone12-$(date +%H%M%S).log"
  start=$(date +%s)
  echo "$(date '+%H:%M:%S') start" >> /tmp/cr-night-$PORT.log
  CR_EYE_BOARD=off ./.build/release/cr-eye play --fps 6 --phone "http://localhost:$PORT" --forever > "$LOG" 2>&1
  ran=$(( $(date +%s) - start ))
  # a run that played for 5+ minutes was not stuck: the count starts again
  if grep -q "An unknown screen for 90 s" "$LOG" && [ $ran -lt 300 ]; then unknown=$((unknown + 1)); else unknown=0; fi
  if [ $ran -lt 60 ]; then quick=$((quick + 1)); else quick=0; fi
  echo "$(date '+%H:%M:%S') exit after ${ran}s (unknown-screen run $unknown, quick run $quick)" >> /tmp/cr-night-$PORT.log
  if [ $unknown -ge 3 ]; then echo "STUCK: unknown screen 3 times in a row"; tail -3 "$LOG"; exit 2; fi
  if [ $quick -ge 3 ]; then echo "STUCK: bot dies within a minute"; tail -5 "$LOG"; exit 3; fi
  sleep 5
done
