import random, subprocess, sys, os
os.chdir(os.path.dirname(os.path.abspath(__file__)))
subprocess.check_call([os.environ.get("CC", "cc"), "-O1", "-Wall", "-I../compat", "bn_test.c", "-o", "bn_test"])
random.seed(6); q = []; want = []
for i in range(600):
    n = random.choice([16, 32, 64, 128, 256]); m = random.getrandbits(8 * n) | 1
    if i % 3: m |= 1 << (8 * n - 1)
    if m == 1: continue
    a, b = random.getrandbits(8 * n), random.getrandbits(8 * n)
    if i % 50 == 0: a = 0
    s, t = random.getrandbits(1), random.getrandbits(1); h = lambda v: v.to_bytes(n, "little").hex()
    q.append(f"{n} {s} {t} {h(m)} {h(a)} {h(b)}")
    want.append(((-a if s else a) * (-b if t else b) * pow(pow(2, 8 * n, m), -1, m) % m).to_bytes(n, "big").hex())
got = subprocess.run(["./bn_test"], input="\n".join(q) + "\n", text=True, capture_output=True).stdout.split()
bad = sum(x != y for x, y in zip(got, want)); print(len(want), "cases,", bad, "wrong"); sys.exit(bad or len(got) != len(want))
