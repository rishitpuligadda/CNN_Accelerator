"""Print selected signals of a counterexample VCD, one row per step:  python3 vcdshow.py trace.vcd sig1 sig2 ..."""
import sys, re
path, want = sys.argv[1], sys.argv[2:]
ids, cur, rows, scope = {}, {}, [], []
t = None
for ln in open(path):
    ln = ln.strip()
    if ln.startswith("$scope"): scope.append(ln.split()[2])
    elif ln.startswith("$upscope"): scope.pop()
    elif ln.startswith("$var"):
        p = ln.split(); name = ".".join(scope[1:] + [p[4]])
        ids.setdefault(p[3], []).append(name)
    elif ln.startswith("#"):
        if t is not None: rows.append((t, dict(cur)))
        t = int(ln[1:])
    elif ln and ln[0] in "01xz" and len(ln) > 1 and not ln.startswith("$"):
        for n in ids.get(ln[1:], []): cur[n] = ln[0]
    elif ln.startswith("b"):
        v, i = ln[1:].split()
        for n in ids.get(i, []): cur[n] = str(int(v, 2)) if set(v) <= {"0", "1"} else v
if t is not None: rows.append((t, dict(cur)))
names = []
for w in want:
    names += [n for n in sorted({n for l in ids.values() for n in l}) if n == w or n.endswith("." + w)]
print("step " + " ".join(f"{n[-14:]:>14}" for n in names))
for k, (t, v) in enumerate(rows):
    if k % 2 == 0 or True:
        print(f"{t:4d} " + " ".join(f"{v.get(n, '-'):>14}" for n in names))
