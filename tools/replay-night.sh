#!/bin/bash
# tools/replay-night.sh [DEVICE] [UNTIL] : watch Clash Royale replays all night on one phone (Isidro, Dec 20 2026: "go all
# night watching replays too, the more data gathered the better"). Watching only. The watcher (replay-watch.py run)
# captures; one worker (replay-watch.py worker) analyses finished replays in the background. The watcher is restarted when
# it exits early; after 3 stuck exits in a row the night ends with a note. Stops at UNTIL (default 08:00), or when
# ~/Desktop/cr-eye/.replays-stop exists, or at < 6 GB free disk. Logs: /tmp/cr-replays.log (watcher), /tmp/cr-replays-worker.log.
# Morning summary: outbox/<date>-replays.md (replay-watch.py report).
DEV=${1:-iphone12}; UNTIL=${2:-08:00}
CR="$HOME/Desktop/cr-eye"; LOG=/tmp/cr-replays.log; WLOG=/tmp/cr-replays-worker.log
TMPD=${REPLAY_TMP:-/private/tmp/claude-501/s/519588487485/scratchpad/replay-frames}
cd "$CR" || exit 1
mkdir -p "$TMPD"; rm -f "$TMPD"/*.watcher-done
echo "$(date '+%H:%M:%S') night start on $DEV until $UNTIL" >> $LOG
for n in $(seq 1 ${WORKERS:-3}); do   # analysis (~2.5 min a replay) is slower than watching at x2 (~1.7 min): 3 side by side
  nice -n 15 python3 tools/replay-watch.py worker --until "$UNTIL" --exit-when-done --keep-first 0 --log $WLOG >> $WLOG.out 2>&1 &
  sleep 2
done
stuck=0
endsec=$(python3 -c "import time,sys;h,m=map(int,'$UNTIL'.split(':'));n=time.localtime();u=time.mktime((n.tm_year,n.tm_mon,n.tm_mday,h,m,0,0,0,-1));print(int(u+86400 if u<time.time() else u))")
while [ "$(date +%s)" -lt "$endsec" ] && [ ! -e "$CR/.replays-stop" ]; do
  # one driver per phone: wait while the Clash bot plays on it
  while pgrep -f "cr-eye play --fps 6 --phone http://localhost:8792" >/dev/null; do sleep 30; done
  rm -f "$TMPD"/*.watcher-done
  start=$(date +%s)
  nice -n 5 python3 tools/replay-watch.py run --device "$DEV" --count 1000 --until "$UNTIL" --battlelog 0 --speed "${SPEED:-2}" --log $LOG >> $LOG.out 2>&1
  ran=$(( $(date +%s) - start ))
  # a watcher that quits within 30 s (a crash, no picture from the phone) counts as stuck too: Dec 21 07:25-08:00 it quit
  # after 14 s 94 times in a row, never said STUCK, and the night went on doing nothing
  if tail -5 $LOG | grep -q "STUCK" || [ $ran -lt 30 ]; then stuck=$((stuck + 1)); else stuck=0; fi
  echo "$(date '+%H:%M:%S') watcher exit after ${ran}s (stuck run $stuck)" >> $LOG
  if tail -3 $LOG | grep -q "free disk"; then break; fi
  if [ $stuck -ge 3 ]; then echo "$(date '+%H:%M:%S') STUCK 3 times in a row: night over, see $LOG" >> $LOG; break; fi
  sleep 5
done
touch "$TMPD/$DEV.watcher-done"
while pgrep -f "replay-watch.py worker" >/dev/null; do sleep 20; done   # every worker (reloaded ones too) is done
python3 tools/replay-watch.py report --write "outbox/$(date +%Y-%m-%d)-replays.md" > /dev/null 2>&1
tail -40 $LOG | grep -E "STUCK|free disk|gaps|tap ->|run over" >> "outbox/$(date +%Y-%m-%d)-replays.md"
echo "$(date '+%H:%M:%S') night over" >> $LOG
