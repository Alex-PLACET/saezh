#!/usr/bin/env python3
"""Run with python3 benchmarks/cross/test_merge_results.py."""

import subprocess
import sys
import tempfile
from pathlib import Path

from merge_results import parse


def main():
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        arrow, nim, sparrow, merged = (root / name for name in
                                       ("arrow.md", "nim.md", "sparrow.md", "merged.md"))
        arrow.write_text("### Int32Array — raw [50%]\n"
                         "| 100000 | 11900.0 | 11972.8 | 0.12 |\n"
                         "| 100 | n/a | n/a | n/a |\n", encoding="utf-8")
        nim.write_text("### Int32Array — raw [50%]\n"
                       "| 100000 | 14900.0 | 14967.0 | 0.15 |\n", encoding="utf-8")
        sparrow.write_text("", encoding="utf-8")
        key = ("Int32Array", "raw", 50, 100000)
        a, n = parse(arrow), parse(nim)
        assert a[key] == 11972.8 / 100000
        assert n[key] == 14967.0 / 100000
        assert n[key] > 1.25 * a[key]  # Rounded 0.15/0.12 would hide this failure.
        assert ("Int32Array", "raw", 50, 100) not in a
        subprocess.run([sys.executable, str(Path(__file__).with_name("merge_results.py")),
                        str(nim), str(arrow), str(sparrow), str(merged)], check=True)
        report = merged.read_text(encoding="utf-8")
        assert "| 100000 | 0.119728 | n/a | 0.149670 |" in report
        assert "### Int32Array — raw [50%]" in report
    print("merge precision: passed")


if __name__ == "__main__":
    main()
