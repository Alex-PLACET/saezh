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

# saezh names layouts by their Nim type (PrimitiveArray[int32]); Arrow and
# Sparrow use the Arrow layout name (Int32Array). Map to the Arrow name so the
# three land in the same table.
LAYOUT_ALIASES = {
    "DecimalArray[int32]": "Decimal32Array",
    "PrimitiveArray[int32]": "Int32Array",
    "PrimitiveArray[int64]": "Int64Array",
    "PrimitiveArray[float64]": "Float64Array",
    "PrimitiveArray[bool]": "BooleanArray",
    "VarBinaryArray[string]": "StringArray",
    "DecimalArray[int64]": "Decimal64Array",
    "DictionaryArray[int32]": "DictionaryArray",
    "UnionArray": "SparseUnionArray",
}


def canonical(layout):
    return LAYOUT_ALIASES.get(layout, layout)
ROW = re.compile(r"^\|\s*(\d+)\s*\|\s*([\d.]+|n/a)\s*\|\s*([\d.]+|n/a)\s*\|\s*([\d.]+|n/a)\s*\|\s*$")


def parse(path, impl):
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
                layout = canonical(heading.group(1))
                mode, density = heading.group(2), int(heading.group(3))
                continue
            row = ROW.match(line.rstrip("\n"))
            if row and layout is not None:
                size = int(row.group(1))
                if row.group(4) != "n/a":
                    values[(layout, mode, density, size)] = float(row.group(4))
    return values


def main():
    if len(sys.argv) != 5:
        sys.exit(f"usage: {sys.argv[0]} NIM.md ARROW.md SPARROW.md OUT.md")
    nim_path, arrow_path, sparrow_path, out_path = sys.argv[1:5]
    nim = parse(nim_path, "saezh")
    arrow = parse(arrow_path, "arrow")
    sparrow = parse(sparrow_path, "sparrow")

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
        "Date32Array", "TimestampArray", "Decimal32Array", "Decimal64Array", "Decimal128Array",
        "ListArray", "StructArray", "MapArray", "DictionaryArray",
        "DictionaryArray[int32]", "RunEndEncodedArray",
        "SparseUnionArray", "UnionArray", "DenseUnionArray",
        "PrimitiveArray[int32]", "PrimitiveArray[int64]",
        "PrimitiveArray[float64]", "PrimitiveArray[bool]",
        "VarBinaryArray[string]",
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
            "and columns are array sizes. `n/a` means that implementation exposes no\n"
            "public read path for that combination.\n\n"
        )
        seen = set()
        for layout, mode in sorted(keys, key=lambda k: (layout_rank(k[0]), k[0], mode_rank(k[1]), k[1])):
            if (layout, mode) in seen:
                continue
            seen.add((layout, mode))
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
                        cells.append("n/a" if value is None else f"{value:.2f}")
                    out.write(f"| {size} | {cells[0]} | {cells[1]} | {cells[2]} |\n")
                out.write("\n")


if __name__ == "__main__":
    main()
