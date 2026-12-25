#!/bin/bash
# Developer loop for a board on this Mac's USB that already runs our firmware: build, flash the app, print PET?.
#   tools/dev-flash.sh                 build iosayudante_amoled18 and flash it
#   BF="-DPET_BENCH=1" tools/dev-flash.sh    extra build flags (PET_BENCH: start as a grown bird, nothing is saved)
#   tools/dev-flash.sh iosayudante     another env
# How it gets in: esptool on the board's own serial port drops it into the loader, which shows up as a NEW port
# (cu.usbmodem1101); the app goes to 0x10000 there and a watchdog reset starts it (a normal reset stays in the loader).
# The first hop can hang although the board already moved: it gets 12 s, then the flash goes ahead on the new port.
cd "$(dirname "$0")/.." || exit 1
ENV=${1:-iosayudante_amoled18}
ET=~/.platformio/packages/tool-esptool/esptool
env -u FINGER_OTA -u FINGER_AP PLATFORMIO_BUILD_FLAGS="$BF" ~/Library/Python/3.9/bin/pio run -e "$ENV" 2>&1 | grep -E "error|SUCCESS|FAILED|Flash:|RAM:" | head -12
[ "${PIPESTATUS[0]}" = 0 ] || { echo "build failed"; exit 1; }
# WHICH board: only the one whose serial number is in its port name (cu.usbmodem0000000000000 is board 0000). Dec 25
# 2026: another ESP32-S3 board was on the Mac's USB while this one was away; "the first port" would have loaded this
# firmware onto it without an error. BOARD_ID=XXXX for another board of ours; FORCE=1 takes the first port as before
# (needed for a board that is already sitting in the loader, whose port name says nothing).
ID=${BOARD_ID:-0000}
BEFORE=$(ls /dev/cu.usbmodem* 2>/dev/null)
if [ -n "$FORCE" ]; then P=$(echo "$BEFORE" | head -1); else P=$(ls /dev/cu.usbmodem*"$ID"* 2>/dev/null | head -1); fi
[ -n "$P" ] || { echo "board $ID is not on this Mac's USB: nothing flashed. Ports here: ${BEFORE:-none}"; exit 1; }
case "$P" in
  *1101) ;;
  *) "$ET" --port "$P" --after no-reset read-mac >/dev/null 2>&1 & H=$!
     for i in $(seq 12); do sleep 1; kill -0 $H 2>/dev/null || break; done; kill $H 2>/dev/null
     sleep 3
     # the loader is the port that was not there before (never just "the first one": another board may be plugged in)
     NEW=$(comm -13 <(echo "$BEFORE" | sort) <(ls /dev/cu.usbmodem* 2>/dev/null | sort) | head -1)
     if [ -n "$NEW" ]; then P=$NEW; elif [ ! -e "$P" ]; then echo "board $ID left its port and no loader port appeared: nothing flashed"; exit 1; fi ;;
esac
echo "loader on $P"
"$ET" --port "$P" --after watchdog-reset write-flash 0x10000 ".pio/build/$ENV/firmware.bin" 2>&1 | grep -E "Wrote|verified|rror"
sleep 9
/usr/bin/python3 tools/board-say.py "PET?"
