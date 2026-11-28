#!/usr/bin/env python3
"""Merge the three drivers' Markdown into one comparison report.

Every driver emits the same shape:

    ### <layout> — <mode> [<density>%]

    | Size | ns/op (min) | ns/op (median) | ns/elem (median) |
    |---:|---:|---:|---:|
    | 100 | ... | ... | 3.41 |

so the merge is a single pass per file, keyed by (layout, mode, density, size)
with the implementation as the column.
"""

import re
import sys
from collections import defaultdict

HEADING = re.compile(r"^###\s+(.*?)\s+—\s+(.*?)\s+\[(\d+)%\]\s*$")

ROW = re.compile(r"^\|\s*(\d+)\s*\|\s*([\d.]+|n/a)\s*\|\s*([\d.]+|n/a)\s*\|\s*([\d.]+|n/a)\s*\|\s*$")


def parse(path):
    values = {}
    layout = mode = density = None
    try:
        handle = open(path, encoding="utf-8")
    except FileNotFoundError:
        return values
    with handle:
        for line in handle:
            heading = HEADING.match(line.rstrip("\n"))
            if heading:
                layout = heading.group(1)
                mode, density = heading.group(2), int(heading.group(3))
                continue
            row = ROW.match(line.rstrip("\n"))
            if row and layout is not None:
                size = int(row.group(1))
                if row.group(3) != "n/a":
                    values[(layout, mode, density, size)] = float(row.group(3)) / max(size, 1)
    return values


def main():
    if len(sys.argv) != 5:
        sys.exit(f"usage: {sys.argv[0]} NIM.md ARROW.md SPARROW.md OUT.md")
    nim_path, arrow_path, sparrow_path, out_path = sys.argv[1:5]
    nim = parse(nim_path)
    arrow = parse(arrow_path)
    sparrow = parse(sparrow_path)

    keys = defaultdict(set)
    for source in (nim, arrow, sparrow):
        for layout, mode, density, size in source:
            keys[(layout, mode)].add(density)
    sizes = sorted({size for source in (nim, arrow, sparrow) for (*_, size) in source})
    densities = sorted({density for source in (nim, arrow, sparrow) for (*_, density, _) in source})

    # Canonical layout order, then mode order.
    layout_order = [
        "Int32Array", "Int64Array", "Float64Array", "BooleanArray",
        "StringArray", "LargeStringArray", "BinaryArray", "FixedSizeBinaryArray",
        "Date32Array", "TimestampArray",
        "Decimal32Array", "Decimal64Array", "Decimal128Array",
        "ListArray", "StructArray", "MapArray", "DictionaryArray",
        "RunEndEncodedArray", "SparseUnionArray", "DenseUnionArray",
    ]
    mode_order = ["raw", "checked", "optional"]

    def layout_rank(layout):
        base = layout.split("[")[0]
        for candidate in layout_order:
            if candidate.split("[")[0] == base:
                return layout_order.index(candidate)
        return len(layout_order)

    def mode_rank(mode):
        return mode_order.index(mode) if mode in mode_order else len(mode_order)

    with open(out_path, "w", encoding="utf-8") as out:
        out.write("## Results\n\n")
        out.write(
            "One table per (layout, mode), ns/element median, rows are null densities\n"
            "and columns are array sizes. `n/a` means that driver has no case for\n"
            "the layout.\n\n"
        )
        for layout, mode in sorted(keys, key=lambda k: (layout_rank(k[0]), k[0], mode_rank(k[1]), k[1])):
            for density in densities:
                if density not in keys[(layout, mode)]:
                    continue
                out.write(f"### {layout} — {mode} [{density}%]\n\n")
                out.write("| Size | Arrow C++ | Sparrow | saezh |\n")
                out.write("|---:|---:|---:|---:|\n")
                for size in sizes:
                    cells = []
                    for source in (arrow, sparrow, nim):
                        value = source.get((layout, mode, density, size))
                        cells.append("n/a" if value is None else f"{value:.6f}")
                    out.write(f"| {size} | {cells[0]} | {cells[1]} | {cells[2]} |\n")
                out.write("\n")


if __name__ == "__main__":
    main()
