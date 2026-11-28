#!/usr/bin/env python3
"""Check real driver-body checksums against the shared logical data contract."""

import re
import sys
from pathlib import Path

LAYOUTS = (
    "Int32Array", "Int64Array", "Float64Array", "BooleanArray", "Date32Array",
    "TimestampArray", "StringArray", "LargeStringArray", "BinaryArray",
    "FixedSizeBinaryArray", "Decimal32Array", "Decimal64Array", "Decimal128Array",
    "ListArray", "StructArray", "MapArray", "DictionaryArray", "RunEndEncodedArray",
    "SparseUnionArray", "DenseUnionArray",
)
CASE = re.compile(r"(\S+) — (raw|checked|optional) \[(\d+)%\]")


def expected(layout, mode, density, size):
    checksum = end = 0
    for i in range(size):
        valid = density == 0 or (i * density) % 100 >= density
        if layout in ("ListArray", "MapArray"):
            if valid:
                end += 2 if layout == "ListArray" else 1
            value = end
        elif layout == "RunEndEncodedArray":
            value = i
        elif layout == "StructArray":
            value = i % 64
        elif layout in ("StringArray", "LargeStringArray", "BinaryArray"):
            value = len("v" + str(i)) if valid else 0
        elif layout == "BooleanArray":
            value = int(i % 2 == 0) if valid else 0
        elif layout.startswith("Decimal"):
            value = ((i % 64) * 100) & 255 if valid else 0
        elif layout == "FixedSizeBinaryArray":
            value = i % 256 if valid else 0
        else:
            value = i % 64 if valid else 0
        if mode != "raw" and not valid:
            value = 0
        checksum ^= value
    return checksum


def verify(path):
    seen = set()
    for line in Path(path).read_text(encoding="utf-8").splitlines():
        name, size, checksum = line.split("\t")
        match = CASE.fullmatch(name)
        if match is None:
            raise ValueError(f"{path}: invalid case {name!r}")
        layout, mode, density = match.groups()
        size, density, checksum = int(size), int(density), int(checksum)
        key = (layout, mode, density)
        if key in seen or layout not in LAYOUTS or size != 19:
            raise ValueError(f"{path}: unexpected or duplicate case {name!r}, size={size}")
        seen.add(key)
        want = expected(layout, mode, density, size)
        if checksum != want:
            raise ValueError(f"{path}: {name}: checksum={checksum}, expected={want}")
    want_keys = {(layout, mode, density) for layout in LAYOUTS
                 for mode in ("raw", "checked", "optional") for density in (0, 10, 50, 90)}
    if seen != want_keys:
        raise ValueError(f"{path}: missing={want_keys - seen}, unexpected={seen - want_keys}")


def main():
    if len(sys.argv) != 3:
        sys.exit("usage: verify_cases.py ARROW.verify NIM.verify")
    for path in sys.argv[1:]:
        verify(path)
    print("240 payload checksums per driver: passed")


if __name__ == "__main__":
    main()
