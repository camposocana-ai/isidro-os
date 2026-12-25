#!/bin/bash
# Load new replay-watch.py code into a running night (tools/replay-night.sh) without losing a replay:
# waits for the replay being recorded to finish (its meta.json), restarts the watcher (the night loop starts the
# new one 5 s later), then restarts the worker once it is between replays. Usage: [WORKERS=3] tools/replay-reload.sh [watcher|worker|both]
WHAT=${1:-both}
TMPD=${REPLAY_TMP:-/private/tmp/claude-501/s/519588487485/scratchpad/replay-frames}
CR="$HOME/Desktop/cr-eye"; cd "$CR" || exit 1
python3 tools/replay-watch.py --selftest | tail -1 | grep -q "OK" || { echo "selftest fails: not reloading"; exit 1; }
if [ "$WHAT" != worker ]; then
  D=$(ls -td "$TMPD"/2026-* 2>/dev/null | head -1)
  for i in $(seq 1 300); do [ -z "$D" ] || [ -f "$D/meta.json" ] && break; sleep 1; done
  pkill -f "replay-watch.py run" && echo "$(date +%T) watcher reloaded after $(basename "$D")" | tee -a /tmp/cr-replays.log
fi
if [ "$WHAT" != watcher ]; then
  for i in $(seq 1 600); do
    busy=0
    for d in "$TMPD"/2026-*; do
      [ -f "$d/meta.json" ] && [ ! -f "$d/ready" ] && [ ! -f "$d/failed" ] && [ ! -f "$d/skipped" ] && \
        [ ! -f "$CR/matches/replays/$(basename "$d")/summary.json" ] && ls "$d" | grep -q jpg && busy=1
    done
    [ $busy = 0 ] && break; sleep 2
  done
  UNTIL=$(pgrep -fl "replay-watch.py worker" | sed -n 's/.*--until \([0-9:]*\).*/\1/p' | head -1)
  pkill -f "replay-watch.py worker"; sleep 1
  for n in $(seq 1 ${WORKERS:-3}); do   # ~2.5 min of analysis per x2 replay (1.7 min): several side by side
    nohup nice -n 15 python3 tools/replay-watch.py worker --until "${UNTIL:-08:00}" --exit-when-done --keep-first 0 \
      --log /tmp/cr-replays-worker.log >> /tmp/cr-replays-worker.log.out 2>&1 &
    echo "$(date +%T) worker reloaded (pid $!)" | tee -a /tmp/cr-replays-worker.log; sleep 2
  done
fi
