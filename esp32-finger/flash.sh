#!/bin/bash
# ./flash.sh usb   - flash over the USB cable (board plugged into the Mac)
# ./flash.sh wifi  - flash over Wi-Fi (board running Clash Finger 2+, on the same Wi-Fi)
# ./flash.sh app   - build + sign the update that Clash Pilot carries (iphone-bot/App/Firmware/), for app updates
set -e
cd "$(dirname "$0")"
export FINGER_OTA="$(cat ~/.config/clash-finger/ota-pass)"
export FINGER_AP="$(cat ~/.config/clash-finger/ap-pass 2>/dev/null)"   # the board's own Wi-Fi password (v3.1)
PIO=~/Library/Python/3.9/bin/pio
if [ "$1" = app ]; then
  $PIO run -e flipper_s2
  V=$(sed -n 's/^#define FW_VERSION "\(.*\)"/\1/p' src/usb_main.cpp)
  mkdir -p ../iphone-bot/App/Firmware
  tools/sign-update.sh .pio/build/flipper_s2/firmware.bin ../iphone-bot/App/Firmware/finger-update.bin
  echo "$V" > ../iphone-bot/App/Firmware/finger-version.txt; echo "app update: Clash Finger $V"
elif [ "$1" = wifi ]; then $PIO run -e flipper_s2_ota -t upload
else PORT=$(ls /dev/cu.usbmodem* | head -1); $PIO run -e flipper_s2 -t upload --upload-port "$PORT"; fi
