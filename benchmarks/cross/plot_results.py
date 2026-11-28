#!/usr/bin/env python3
"""Render saezh/Arrow C++ time ratios per layout and mode as an SVG bar chart.

Usage: plot_results.py <arrow.md> <saezh.md> <out.svg> [density] [size]
"""
import sys
from merge_results import parse

MODES = (("raw", "#4e79a7"), ("checked", "#f28e2b"), ("optional", "#59a14f"))


def render(arrow, nim, density, size):
    layouts = sorted({k[0] for k in arrow})
    row, bar, left, width, top = 30, 8, 190, 520, 50
    xmax = 1.6
    h = top + row * len(layouts) + 40
    x = lambda r: left + width * min(r, xmax) / xmax
    out = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 760 {h}" '
           f'font-family="sans-serif" font-size="12" fill="#888">',
           f'<text x="{left}" y="18" font-size="14">saezh time / Arrow C++ time '
           f'({size:,} rows, {density}% null; lower is faster)</text>']
    for i, (mode, color) in enumerate(MODES):
        out.append(f'<rect x="{left + i * 110}" y="28" width="10" height="10" fill="{color}"/>'
                   f'<text x="{left + i * 110 + 14}" y="37">{mode}</text>')
    for t in (0, 0.5, 1.0, 1.5):
        dash = "" if t == 1 else ' stroke-dasharray="3 3"'
        out.append(f'<line x1="{x(t)}" y1="{top - 4}" x2="{x(t)}" y2="{h - 30}" '
                   f'stroke="#888" stroke-width="{1.5 if t == 1 else 0.4}"{dash}/>'
                   f'<text x="{x(t)}" y="{h - 14}" text-anchor="middle">{t:.1f}×</text>')
    for j, layout in enumerate(layouts):
        y = top + j * row
        out.append(f'<text x="{left - 8}" y="{y + 16}" text-anchor="end">'
                   f'{layout.removesuffix("Array")}</text>')
        for i, (mode, color) in enumerate(MODES):
            k = (layout, mode, density, size)
            r = nim[k] / arrow[k]
            out.append(f'<rect x="{left}" y="{y + i * bar + 1}" width="{x(r) - left:.1f}" '
                       f'height="{bar - 1}" fill="{color}"><title>{layout} {mode}: '
                       f'{nim[k]:.3f} vs {arrow[k]:.3f} ns/elem ({r:.2f}×)</title></rect>')
    out.append('</svg>')
    return "\n".join(out) + "\n"


if __name__ == "__main__":
    arrow, nim, dest = sys.argv[1:4]
    density = int(sys.argv[4]) if len(sys.argv) > 4 else 50
    size = int(sys.argv[5]) if len(sys.argv) > 5 else 100000
    with open(dest, "w") as f:
        f.write(render(parse(arrow), parse(nim), density, size))
