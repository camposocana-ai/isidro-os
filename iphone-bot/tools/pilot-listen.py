#!/usr/bin/env python3
"""Clash Pilot numbers on the Mac: the broadcast extension sends its live stats (JSON) to UDP 4299 once a second
when the app's "Mac for numbers" field has this Mac's address. Prints one line per packet and appends the raw JSON to
iphone-bot/logs/pilot-<date>.jsonl.   python3 tools/pilot-listen.py [--port 4299]   --self-test"""
import json, os, socket, sys, time

def line(s):
    return ("%s %-7s frames %5d %4.1f fps %sx%s %s | mem %5.1f peak %5.1f left %5.1f | board %s ok %d miss %d sent %d"
            " | reads %d %.1f/s %4.0f ms (conv %.0f eye %.0f brain %.1f) | %s el %s %s | %s") % (
        time.strftime("%H:%M:%S"), s.get("mode", ""), s.get("frames", 0), s.get("fps", 0), s.get("frameW"), s.get("frameH"),
        s.get("pixelFormat", ""), s.get("memMB", 0), s.get("memPeakMB", 0), s.get("memLeftMB", 0),
        ("%.0f ms" % s["boardRTTms"]) if s.get("boardRTTms", -1) >= 0 else "--", s.get("boardOK", 0), s.get("boardFail", 0),
        s.get("commands", 0), s.get("reads", 0), s.get("readsPerSec", 0), s.get("readMs", 0), s.get("convertMs", 0),
        s.get("eyeMs", 0), s.get("brainMs", 0), "battle" if s.get("battle") else "-", s.get("elixir"), ",".join(s.get("hand", [])),
        s.get("lastPlay") or s.get("suggestion", ""))

if "--self-test" in sys.argv:
    print(line({"mode": "watch", "frames": 10, "fps": 30, "boardRTTms": 12, "hand": ["Giant"], "battle": True}))
    print("pilot-listen self-test OK"); sys.exit(0)

port = int(sys.argv[sys.argv.index("--port") + 1]) if "--port" in sys.argv else 4299
logdir = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "logs"); os.makedirs(logdir, exist_ok=True)
path = os.path.join(logdir, "pilot-%s.jsonl" % time.strftime("%Y-%m-%d"))
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); sock.bind(("0.0.0.0", port))
print("listening on UDP %d, log %s" % (port, path), flush=True)
with open(path, "a") as log:
    while True:
        data, addr = sock.recvfrom(65536)
        try: s = json.loads(data)
        except ValueError: continue
        log.write(json.dumps({"at": time.time(), "from": addr[0], **s}) + "\n"); log.flush()
        print(("BENCH from %s\n%s" % (addr[0], s["bench"])) if "bench" in s else line(s), flush=True)
