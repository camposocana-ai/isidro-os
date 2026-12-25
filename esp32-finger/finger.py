#!/usr/bin/env python3
"""finger.py: talk to the Clash Finger ESP32 over USB serial from the Mac (no pyserial needed).
  python3 finger.py                 # find the board, ping it
  python3 finger.py "G 400 900 400 500 300"   # send one or more commands, print the replies
Commands are in src/main.cpp's header (P, H, M, D, U, C, T, G, S)."""
import glob, os, sys, termios, time

def port():
    ps = sorted(glob.glob("/dev/cu.usbserial*") + glob.glob("/dev/cu.SLAB_USBtoUART*") + glob.glob("/dev/cu.wchusbserial*") + [p for p in glob.glob("/dev/cu.usbmodem*") if "blackmagic" not in p])
    if not ps: sys.exit("No ESP32 found: plug it in with a data micro-USB cable (CP2102/CH340 driver may be needed).")
    return ps[0]

def open_port(p):
    fd = os.open(p, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    a = termios.tcgetattr(fd)
    a[0] = 0; a[1] = 0; a[2] = termios.CS8 | termios.CREAD | termios.CLOCAL; a[3] = 0
    a[4] = a[5] = termios.B115200
    termios.tcsetattr(fd, termios.TCSANOW, a)
    return fd

def send(fd, line, wait=8.0):
    os.write(fd, (line + "\n").encode())
    out, t0 = b"", time.time()
    while time.time() - t0 < wait:
        try: out += os.read(fd, 256)
        except BlockingIOError: time.sleep(0.02)
        if b"OK" in out or b"ERR" in out:
            time.sleep(0.05); break
    return out.decode(errors="replace").strip()

if __name__ == "__main__":
    p = port(); fd = open_port(p); time.sleep(0.3)
    cmds = sys.argv[1:] or ["P"]
    for c in cmds: print(f"{c} -> {send(fd, c)}")
