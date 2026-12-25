#!/usr/bin/python3
"""Send command lines to an iosayudante / Isidro OS board over its USB serial port and print the replies.
   tools/board-say.py "PET?" "BLE?"        (needs pyserial; the board must be on this Mac's USB)
   tools/board-say.py --port /dev/cu.usbmodemXXXX --wait 1.5 PETSW "PET?"     (--wait: seconds between lines)"""
import glob, os, sys, time
import serial
args = sys.argv[1:]; port = None; wait = 0.4
while args and args[0].startswith('--'):
    if args[0] == '--port': port = args[1]
    elif args[0] == '--wait': wait = float(args[1])
    else: sys.exit('unknown option ' + args[0])
    args = args[2:]
# Which board: the one whose serial number is in its port name (board 0000 is cu.usbmodem0000000000000), never just
# the first port: on Dec 25 2026 another board was on the Mac's USB while this one was away. BOARD_ID=XXXX or --port
# for another board.
bid = os.environ.get('BOARD_ID', '0000')
ports = sorted(glob.glob('/dev/cu.usbmodem*'))
if not port:
    mine = [p for p in ports if bid in p]
    if not mine: sys.exit('board %s is not on this Mac\'s USB (ports here: %s)' % (bid, ', '.join(ports) or 'none'))
    port = mine[0]
s = serial.Serial(port, 115200, timeout=0.3)
time.sleep(0.2); s.reset_input_buffer()
for cmd in args:
    s.write((cmd + '\n').encode()); time.sleep(wait)
    print(cmd, '->', s.read(4000).decode('utf-8', 'replace').strip())
