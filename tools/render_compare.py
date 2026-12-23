#!/usr/bin/env python3
"""Compares two folders written by tools/render_dump.gd, sample by sample.

Usage: python3 tools/render_compare.py <reference folder> <other folder>
Exits 0 only when there are renders and all are bit-identical. Otherwise it lists each one that
differs, with the largest difference in dB relative to full scale.
"""

import array
import math
import os
import sys


def load(path):
    samples = array.array("f")
    with open(path, "rb") as file:
        samples.frombytes(file.read())
    return samples


def main():
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    reference, other = sys.argv[1], sys.argv[2]
    names = sorted(set(os.listdir(reference)) | set(os.listdir(other)))
    different = 0
    silent = 0
    for name in names:
        a_path = os.path.join(reference, name)
        b_path = os.path.join(other, name)
        if not (os.path.exists(a_path) and os.path.exists(b_path)):
            print(f"DIFF {name}: only in one folder")
            different += 1
            continue
        a = load(a_path)
        b = load(b_path)
        if not any(a):
            silent += 1
        if a.tobytes() == b.tobytes():
            continue
        different += 1
        if len(a) != len(b):
            print(f"DIFF {name}: {len(a)} and {len(b)} samples")
            continue
        largest = 0.0
        count = 0
        for x, y in zip(a, b):
            if x != y:
                count += 1
                # NaN compares unequal to itself and ends up as inf.
                d = abs(x - y)
                largest = max(largest, d if d == d else math.inf)
        level = 20.0 * math.log10(largest) if largest > 0.0 else -math.inf
        print(f"DIFF {name}: {count} samples, largest {level:.1f} dBFS")
    print(f"{len(names)} renders, {different} differ, {silent} are silent in the reference")
    return 1 if different or not names else 0


if __name__ == "__main__":
    sys.exit(main())
