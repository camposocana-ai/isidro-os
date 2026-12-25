#!/bin/zsh
# tools/hands-update.sh : keeps /Applications/Clash Hands.app on the newest build (Isidro, Dec 20 2026: "make sure clash
# hands is ALWAYS running newest builds" / "like on my duo"). Clash Hands runs `hands-update.sh --once` at launch and every
# 60 s (a LaunchAgent can't: macOS keeps background services out of ~/Desktop).
# Every 60 s: when a session has built a newer cr-eye or ClashHands (.build/release), and no build is running, and the new
# engine passes `cr-eye selftest`, it installs it with tools/make-app.sh. The app then restarts its engine on the new build
# between matches by itself (App.swift swapIfNewer) and reopens its window only while it is not playing (relaunchIfNewer).
# A build that fails the self-test is skipped until the next build. Log: /tmp/hands-update.log. `--once` = one check.
# Since Dec 20 2026 (review A4) a newer .build is only the SIGNAL: tools/cr-gate.sh --no-ios snapshots the code, builds
# it, runs every self-test and the decision diff, and make-app.sh --from work/gate/out installs exactly those tested
# binaries (before, make-app rebuilt whatever was on disk after the test). The gate remembers a source it already failed.
cd "$(dirname "$0")/.." || exit 1
APP="/Applications/Clash Hands.app"; LOG=/tmp/hands-update.log; FAILED=/tmp/hands-update.failed
B=.build/release/cr-eye; U=.build/release/ClashHands
say() { echo "$(date '+%m-%d %H:%M:%S') $*" >> $LOG; }
check() {
  [[ -x $B && -x $U ]] || return
  [[ $B -nt "$APP/Contents/MacOS/cr-eye" || $U -nt "$APP/Contents/MacOS/ClashHands" ]] || return
  (( $(date +%s) - $(stat -f %m $B) > 90 )) || return                 # let a build settle
  pgrep -f "swift-build|swift-frontend" >/dev/null && return            # a session is building: next round
  [[ -f $FAILED && "$(cat $FAILED)" == "$(stat -f %m $B)" ]] && return  # this build signal already failed the gate
  local t; t=$(tools/cr-gate.sh --no-ios 2>&1 | tail -1)
  if [[ $t != "GATE PASS"* ]]; then say "NOT installed: $t (work/gate/log.txt)"; stat -f %m $B > $FAILED; return; fi
  if tools/make-app.sh --from work/gate/out >> $LOG 2>&1; then say "installed tested build ($t)"; else say "make-app.sh failed"; return; fi
}
# Periodic jobs (review Dec 20 2026 C20): macOS refuses LaunchAgents any file in ~/Desktop ("Operation not permitted",
# exit 127), so the Duo sync and the Supercell API jobs ride on this 60 s loop, which Clash Hands runs with its own
# Desktop access. Each runs in the background when due; work/jobs/<name>.stamp holds the last start, .log its output.
job() {  # job NAME EVERY_SECONDS command...
  local n=$1 every=$2; shift 2; local st=work/jobs/$n.stamp; mkdir -p work/jobs
  [[ -f $st ]] && (( $(date +%s) - $(stat -f %m $st) < every )) && return
  pgrep -f -- "$*" >/dev/null 2>&1 && return                                # still running from last time
  touch $st; ( nice -n 10 "$@" >> work/jobs/$n.log 2>&1 & )
}
jobs_due() {
  job duo-sync 600 /bin/zsh iphone-bot/tools/duo-sync.sh
  job api-pull 1800 /usr/bin/python3 -I tools/cr-api.py
  job api-crawl 10800 /usr/bin/python3 -I tools/cr-api-crawl.py --max 1500
  (( 10#$(date +%H%M) >= 430 && 10#$(date +%H%M) < 1200 )) && job learn-counters 72000 /usr/bin/python3 -I tools/learn-counters.py   # nightly, after 04:30 (was launchd com.chenchos.cr-eye-learn)
}
if [[ $1 == --once ]]; then check; jobs_due; exit 0; fi
# --jobs-loop: only the periodic jobs, every 60 s (started with nohup from a shell that can open ~/Desktop, for when
# Clash Hands is closed; the stamps keep the two loops from running a job twice). Stop: pkill -f "hands-update.sh --jobs-loop"
if [[ $1 == --jobs-loop ]]; then while true; do jobs_due; sleep 60; done; fi
while true; do check; jobs_due; sleep 60; done
