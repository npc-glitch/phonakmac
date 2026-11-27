#!/usr/bin/env python3
"""Extract myPhonak's startup writes per aid from decoded btsnoop output (btsnoop_att.py).
Usage: extract_init.py <decoded.txt> <cutoff HH:MM:SS> <outdir> <right-aid LE addr> <left-aid LE addr>
(addresses as printed by btsnoop_att.py's "LE connected" lines)
Writes init-R.txt / init-L.txt: everything the phone wrote to the command (0x0009) and
credit (0x0007) handles before the cutoff (i.e. before the first slider move)."""
import sys
HANDLES = {"h=0x0009": "cmd", "h=0x0007": "credit"}
src, cutoff, outdir, right, left = sys.argv[1:6]
SIDES = {right.upper(): "R", left.upper(): "L"}
lines = open(src).read().splitlines()
out = {"R": [], "L": []}
for i, line in enumerate(lines[:-1]):
    f = line.split()
    if len(f) < 5 or f[2] != "phone->aid" or f[0] >= cutoff:
        continue
    side, kind = SIDES.get(f[1]), HANDLES.get(f[4])
    if side and kind:
        out[side].append(f"{kind} {lines[i + 1].strip()}")
for side, rows in out.items():
    open(f"{outdir}/init-{side}.txt", "w").write("\n".join(rows) + "\n")
    print(side, len(rows), "writes")
