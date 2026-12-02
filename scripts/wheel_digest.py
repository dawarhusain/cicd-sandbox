"""Print a wheel's contents as 'sha256  name', one line per file, sorted. Zip timestamps are ignored.

Usage: wheel_digest.py WHEEL            print the digest
       wheel_digest.py WHEEL_A WHEEL_B  exit 1 if the contents differ, and show the differing files
"""
import hashlib
import sys
import zipfile


def digest(path):
    with zipfile.ZipFile(path) as z:
        return {n: hashlib.sha256(z.read(n)).hexdigest() for n in sorted(z.namelist())}


if __name__ == "__main__":
    if len(sys.argv) == 2:
        for n, h in digest(sys.argv[1]).items():
            print(h, n)
        sys.exit(0)
    a, b = digest(sys.argv[1]), digest(sys.argv[2])
    diff = sorted(n for n in a.keys() | b.keys() if a.get(n) != b.get(n))
    for n in diff:
        print(f"DIFF {n}: {a.get(n, 'missing')} vs {b.get(n, 'missing')}")
    sys.exit(1 if diff else 0)
