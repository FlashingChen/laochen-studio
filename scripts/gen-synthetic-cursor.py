#!/usr/bin/env python3
"""Writes a synthetic cursor.jsonl (moves, a teleport, shape changes and clicks) for testing the renderer.
Usage: gen-synthetic-cursor.py out.jsonl [duration_seconds]"""
import json, math, sys

out = sys.argv[1]
duration = float(sys.argv[2]) if len(sys.argv) > 2 else 12.0
W, H = 1920, 1080
events = [{"type": "meta", "version": 1, "captureSize": [W, H], "area": [0, 0, 1920, 1080], "scale": 1.0,
           "source": "eventTap", "keyEventsCaptured": True, "cursorShapesCaptured": True}]

def ease(u): return u * u * (3 - 2 * u)

# (t0, t1, from, to) smooth segments; everything else holds. A teleport is a jump between two events 8 ms apart.
segments = [
    (2.0, 3.4, (0.20, 0.30), (0.50, 0.50)),
    (4.0, 4.9, (0.50, 0.50), (0.75, 0.35)),
    (6.0, 6.008, (0.75, 0.35), (0.15, 0.80)),   # teleport
    (7.0, 8.4, (0.15, 0.80), (0.30, 0.60)),
    (9.0, 9.8, (0.30, 0.60), (0.62, 0.42)),
]
def pos(t):
    p = (0.20, 0.30)
    for t0, t1, a, b in segments:
        if t < t0: return p
        if t <= t1:
            u = ease((t - t0) / (t1 - t0))
            return (a[0] + (b[0] - a[0]) * u, a[1] + (b[1] - a[1]) * u)
        p = b
    return p

hz = 120
n = int(duration * hz)
for i in range(n + 1):
    t = i / hz
    x, y = pos(t)
    events.append({"t": round(t, 4), "type": "move", "nx": round(x, 5), "ny": round(y, 5),
                   "x": round(x * W, 1), "y": round(y * H, 1)})
for t, shape in [(0.0, "arrow"), (6.5, "ibeam"), (7.6, "arrow"), (8.0, "pointingHand"), (9.0, "arrow")]:
    events.append({"t": t, "type": "cursor", "shape": shape})
for t in [3.5, 5.0, 8.5, 10.0]:
    x, y = pos(t)
    for dt, st in [(0, "down"), (0.1, "up")]:
        events.append({"t": round(t + dt, 4), "type": "click", "nx": round(x, 5), "ny": round(y, 5),
                       "x": round(x * W, 1), "y": round(y * H, 1), "button": "left", "state": st})
events[1:] = sorted(events[1:], key=lambda e: e["t"])
with open(out, "w") as f:
    for e in events: f.write(json.dumps(e, separators=(",", ":")) + "\n")
