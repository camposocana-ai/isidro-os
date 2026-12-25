#!/bin/bash
# tools/finger-key.sh : give a Clash Finger / iosayudante board its own key (protocol v4, review A2/D23, Dec 20 2026).
# The board must be on the Mac's USB cable (holding it is the proof; the key never goes over Wi-Fi).
#   tools/finger-key.sh                 make a new random key, write it to the board over USB serial ("KEY <hex>"),
#                                       save the Mac copy in ~/.config/cr-finger-keys/<board-id>.key (600), then offer
#                                       it to the phone once (clipboard or QR). Refuses a board that has a key already.
#   tools/finger-key.sh --replace       same, for a board that has a key (the old key stops working at once)
#   tools/finger-key.sh status          ask the board over USB: key set or unset, and its id
#   tools/finger-key.sh phone [<id>]    offer the Mac copy to the phone again (Clash Pilot > Settings > Board key)
#   tools/finger-key.sh --selftest      run all of the above against a pretend board (a pty), in a temp HOME
# Options: --port /dev/cu.usbmodemXXXX (when more than one is plugged in), --phone copy|qr|none (skip the question).
# The key is never printed, never put on a command line (it goes to helpers on stdin) and never logged. The clipboard
# copy is wiped after 90 s; the QR picture lives in a private temp folder and is removed when you press Enter.
# Never reads or writes ~/.config/clash-finger (Isidro's rule: that folder is the OTA/AP passwords').
set -euo pipefail
DIR=$HOME/.config/cr-finger-keys
PORT=${FINGER_KEY_PORT:-}; REPLACE=0; PHONE=""; CMD=new; ID=""
while [ $# -gt 0 ]; do case $1 in
  --port) PORT=$2; shift;; --replace) REPLACE=1;; --phone) PHONE=$2; shift;;
  status|phone) CMD=$1; [ $# -gt 1 ] && [ "${2:0:2}" != -- ] && { ID=$2; shift; };;
  --selftest) CMD=selftest;;
  -h|--help) sed -n 2,16p "$0"; exit 0;;
  *) echo "unknown: $1 (see --help)" >&2; exit 2;; esac; shift; done

# one line to the board over USB serial, its OK/ERR reply on stdout. The line comes on stdin (never in argv).
serial() {
  python3 -I -c '
import os, sys, termios, time
port = sys.argv[1]; line = sys.stdin.readline().strip()
fd = os.open(port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
a = termios.tcgetattr(fd); a[0] = 0; a[1] = 0; a[2] = termios.CS8 | termios.CREAD | termios.CLOCAL; a[3] = 0
a[4] = a[5] = termios.B115200; termios.tcsetattr(fd, termios.TCSANOW, a)
time.sleep(0.2)
try:
    while os.read(fd, 4096): pass
except (BlockingIOError, OSError): pass
os.write(fd, (line + "\n").encode()); line = None
buf, t0 = b"", time.time()
while time.time() - t0 < 4:
    try: buf += os.read(fd, 256)
    except (BlockingIOError, OSError): time.sleep(0.02)
    for l in buf.decode(errors="replace").splitlines():
        if l.startswith("OK KEY") or l.startswith("ERR"): print(l); sys.exit(0)
sys.exit("no answer from the board on " + port)
' "$PORT"
}
find_port() {
  [ -n "$PORT" ] && return
  local ps=(); for p in /dev/cu.usbmodem*; do [ -e "$p" ] && ps+=("$p"); done
  [ ${#ps[@]} -eq 1 ] && { PORT=${ps[0]}; return; }
  [ ${#ps[@]} -eq 0 ] && { echo "No board on USB. Plug it into the Mac with a data cable (iosayudante: it has a USB serial port while running)." >&2; exit 1; }
  echo "More than one USB serial port: pick one with --port (${ps[*]})" >&2; exit 1
}
board_state() {   # -> "set <id>" / "unset <id>"
  local r; r=$(echo "KEY?" | serial) || exit 1
  case $r in "OK KEY set id="*|"OK KEY unset id="*) set -- $r; echo "$3 ${4#id=}";;
    *) echo "The board answered \"$r\": its firmware has no keys yet (flash the v4 firmware first)." >&2; exit 1;; esac
}
offer_phone() {   # $1 = key file
  local how=$PHONE
  if [ -z "$how" ]; then
    if [ -t 0 ]; then read -r -p "Phone (Clash Pilot > Settings > Board key): [c]opy to clipboard, [q]r code, [n]othing? " how
    else how=none; fi
  fi
  case $how in
    c|copy)
      python3 -I -c 'import sys; print("cr-finger-key:" + open(sys.argv[1]).read().strip(), end="")' "$1" | pbcopy
      echo "Copied. On the iPhone (same Apple ID, Handoff on): Clash Pilot > Settings > Board key > paste > Save. The clipboard is wiped in 90 s."
      ( sleep 90; if python3 -I -c 'import subprocess,sys; sys.exit(0 if subprocess.run(["pbpaste"],capture_output=True,text=True).stdout == "cr-finger-key:" + open(sys.argv[1]).read().strip() else 1)' "$1"; then pbcopy < /dev/null; fi ) >/dev/null 2>&1 &
      ;;
    q|qr)
      local t; t=$(mktemp -d); chmod 700 "$t"
      cat > "$t/qr.swift" <<'SWIFT'
import CoreImage
import Foundation
import ImageIO
let key = String(data: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8)!.trimmingCharacters(in: .whitespacesAndNewlines)
let f = CIFilter(name: "CIQRCodeGenerator")!
f.setValue(Data(("cr-finger-key:" + key).utf8), forKey: "inputMessage"); f.setValue("M", forKey: "inputCorrectionLevel")
let img = f.outputImage!.transformed(by: CGAffineTransform(scaleX: 14, y: 14))
let cg = CIContext().createCGImage(img, from: img.extent)!
let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(d, cg, nil); exit(CGImageDestinationFinalize(d) ? 0 : 1)
SWIFT
      tr -d '\n' < "$1" | swift "$t/qr.swift" "$t/board-key.png" 2>/dev/null || { rm -rf "$t"; echo "Couldn't make the QR picture." >&2; return 1; }
      [ -n "${FINGER_KEY_NOOPEN:-}" ] || open -a Preview "$t/board-key.png"
      echo "Scan it with the iPhone Camera, tap Copy, then Clash Pilot > Settings > Board key > paste > Save."
      if [ -t 0 ]; then read -r -p "Press Enter when the phone has it (the picture is then removed) " _; fi
      [ -n "${FINGER_KEY_NOOPEN:-}" ] || osascript -e 'tell application "Preview" to close (every window whose name contains "board-key")' >/dev/null 2>&1 || true
      rm -rf "$t"; echo "QR removed."
      ;;
    *) echo "Phone not set. Later: tools/finger-key.sh phone $(basename "$1" .key)";;
  esac
}

case $CMD in
status)
  find_port; s=$(board_state); echo "Board ${s#* } on $PORT: key ${s%% *}."
  [ -s "$DIR/${s#* }.key" ] && echo "The Mac has a copy: $DIR/${s#* }.key" || echo "The Mac has no copy for it."
  ;;
phone)
  if [ -z "$ID" ]; then ks=("$DIR"/*.key); [ ${#ks[@]} -eq 1 ] && [ -e "${ks[0]}" ] && ID=$(basename "${ks[0]}" .key); fi
  [ -n "$ID" ] && [ -s "$DIR/$ID.key" ] || { echo "No key to show: tools/finger-key.sh phone <board-id> (ids: $(ls "$DIR" 2>/dev/null | sed 's/\.key$//' | tr '\n' ' '))" >&2; exit 1; }
  offer_phone "$DIR/$ID.key"
  ;;
new)
  find_port
  s=$(board_state); id=${s#* }
  case $id in ""|*/*|.*) echo "The board gave an odd id \"$id\"." >&2; exit 1;; esac
  if [ "${s%% *}" = set ] && [ $REPLACE -eq 0 ]; then
    echo "Board $id already has a key. Use --replace to give it a new one (the old one stops working)." >&2; exit 1; fi
  (umask 077; mkdir -p "$DIR"); chmod 700 "$DIR"
  tmp=$(mktemp "$DIR/.new.XXXXXX"); chmod 600 "$tmp"
  openssl rand -hex 16 > "$tmp"
  [ "$(tr -d '\n' < "$tmp" | wc -c | tr -d ' ')" = 32 ] || { rm -f "$tmp"; echo "couldn't make a key" >&2; exit 1; }
  r=$( { printf 'KEY '; tr -d '\n' < "$tmp"; echo; } | serial ) || { rm -f "$tmp"; exit 1; }
  [ "$r" = "OK KEY set" ] || { rm -f "$tmp"; echo "The board said \"$r\"; nothing saved." >&2; exit 1; }
  mv -f "$tmp" "$DIR/$id.key"; chmod 600 "$DIR/$id.key"
  s=$(board_state); [ "${s%% *}" = set ] || { echo "The board doesn't report the key after setting it." >&2; exit 1; }
  echo "Board $id has its key. Mac copy: $DIR/$id.key (600). cr-eye picks it up by itself (CR_EYE_BOARD_ID=$id if several)."
  offer_phone "$DIR/$id.key"
  ;;
selftest)
  T=$(mktemp -d); trap 'kill $FAKE 2>/dev/null; rm -rf "$T"' EXIT
  python3 -I -c '
import os, sys, time, tty
m, s = os.openpty(); tty.setraw(s); print(os.ttyname(s), flush=True)
key = None; buf = b""; t0 = time.time(); log = open(sys.argv[1], "wb")
while time.time() - t0 < 60:
    try: d = os.read(m, 256)
    except OSError: time.sleep(0.02); continue
    buf += d
    while b"\n" in buf:
        l, buf = buf.split(b"\n", 1); l = l.strip().decode(); log.write((l[:4] + "\n").encode()); log.flush()
        if l == "KEY?": r = "OK KEY " + ("set" if key else "unset") + " id=clash-finger"
        elif l.startswith("KEY ") and len(l) == 36: key = l[4:]; open(sys.argv[2], "w").write(key); r = "OK KEY set"
        else: r = "ERR KEY <32 hex>"
        os.write(m, ("noise line\r\n" + r + "\r\n").encode())
' "$T/fake.log" "$T/fake.key" > "$T/port" &
  FAKE=$!; disown $FAKE; for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$T/port" ] && break; sleep 0.2; done
  P=$(head -1 "$T/port"); n=0; f=0
  ok() { n=$((n+1)); if eval "$1"; then echo "PASS $2"; else f=$((f+1)); echo "FAIL $2"; fi; }
  H=$T/home; mkdir -p "$H"
  out1=$(HOME=$H "$0" --port "$P" status 2>&1 || true)
  ok '[[ $out1 == *"key unset"* ]]' "status: a new board says unset"
  out2=$(HOME=$H "$0" --port "$P" --phone none 2>&1 || true)
  K=$H/.config/cr-finger-keys/clash-finger.key
  ok '[ -s "$K" ] && [ "$(stat -f %Lp "$K")" = 600 ] && [ "$(stat -f %Lp "$(dirname "$K")")" = 700 ]' "new: Mac copy saved, file 600, folder 700"
  ok '[ "$(tr -d "\n" < "$K")" = "$(cat "$T/fake.key")" ] && [ "$(tr -d "\n" < "$K" | wc -c | tr -d " ")" = 32 ]' "new: the board got the same 32-hex key"
  ok '! grep -q "$(cat "$T/fake.key")" <<< "$out1$out2"' "new: the key is never printed"
  out3=$(HOME=$H "$0" --port "$P" --phone none 2>&1 || true)
  ok '[[ $out3 == *"already has a key"* ]]' "new: a keyed board is refused without --replace"
  old=$(cat "$T/fake.key"); out4=$(HOME=$H "$0" --port "$P" --replace --phone none 2>&1 || true)
  ok '[ "$(cat "$T/fake.key")" != "$old" ] && [ "$(tr -d "\n" < "$K")" = "$(cat "$T/fake.key")" ] && ! grep -q "$(cat "$T/fake.key")" <<< "$out4"' "--replace: a new key on both sides, not printed"
  ok '! ls "$H/.config" | grep -q clash-finger' "never touches ~/.config/clash-finger"
  ok '[ -z "$(ls -A "$H/.config/cr-finger-keys" | grep -v "^clash-finger.key$")" ]' "no temp files left"
  out5=$(HOME=$H FINGER_KEY_NOOPEN=1 "$0" phone clash-finger --phone qr < /dev/null 2>&1 || true)
  ok '[[ $out5 == *"QR removed"* ]] && ! grep -q "$(cat "$T/fake.key")" <<< "$out5"' "phone --phone qr: QR made and removed, key not printed"
  echo "finger-key selftest: $((n-f))/$n $([ $f -eq 0 ] && echo PASS || echo FAIL)"; [ $f -eq 0 ]
  ;;
esac
