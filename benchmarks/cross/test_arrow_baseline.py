#!/usr/bin/env python3
"""Exercise durable baseline reuse without running real benchmark timings."""

import os
import shutil
import subprocess
import tempfile
from pathlib import Path

from verify_cases import LAYOUTS


def main():
    source = Path(__file__).resolve().parent
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        cross = root / "benchmarks/cross"
        cross.mkdir(parents=True)
        for name in ("run_cpp.sh", "env.sh", "merge_results.py", "verify_cases.py"):
            shutil.copyfile(source / name, cross / name)
        (cross / "bench_arrow.cpp").write_text("test driver\n")
        (cross / "bench_common_cpp.hpp").write_text("test harness\n")
        library = root / "arrow/build/bench-release/release/libarrow.so"
        library.parent.mkdir(parents=True)
        library.write_bytes(b"test library")
        data = root / "measurements.md"
        rows = []
        for layout in LAYOUTS:
            for mode in ("raw", "checked", "optional"):
                for density in (0, 10, 50, 90):
                    rows.append(f"### {layout} — {mode} [{density}%]\n")
                    for size in (100, 1000, 10000, 100000):
                        rows.append(f"| {size} | {size}.0 | {size}.0 | 1.00 |\n")
        data.write_text("".join(rows), encoding="utf-8")
        timings = root / "timing-runs"
        program = ("#!/usr/bin/env python3\nfrom pathlib import Path\n"
                   f"with Path({str(timings)!r}).open('a') as log: log.write('run\\n')\n"
                   f"print(Path({str(data)!r}).read_text(encoding='utf-8'), end='')\n")
        binaries = root / "bin"
        binaries.mkdir()
        compiler = binaries / "g++"
        compiler.write_text("#!/usr/bin/env python3\nimport sys\nfrom pathlib import Path\n"
                            "if '--version' in sys.argv:\n print('test compiler'); sys.exit()\n"
                            "target = Path(sys.argv[sys.argv.index('-o') + 1])\n"
                            f"target.write_text({program!r})\ntarget.chmod(0o755)\n")
        compiler.chmod(0o755)
        taskset = binaries / "taskset"
        taskset.write_text('#!/bin/sh\nshift 2\nexec "$@"\n')
        taskset.chmod(0o755)
        environment = dict(os.environ, PATH=str(binaries) + os.pathsep + os.environ["PATH"],
                           ARROW_CPP=str(root / "arrow"), CPU="4", SKIP_SPARROW="1")
        environment.pop("ARROW_BASELINE", None)
        command = ["bash", str(cross / "run_cpp.sh")]
        subprocess.run(command, env=environment, check=True, capture_output=True)
        baseline = root / "benchmarks/BASELINE-arrow.md"
        saved, stamp = baseline.read_bytes(), baseline.stat().st_mtime_ns
        assert timings.read_text() == "run\n"
        reused = subprocess.run(command, env=environment, check=True, capture_output=True, text=True)
        assert "no Arrow timing run" in reused.stderr
        assert timings.read_text() == "run\n"
        assert baseline.read_bytes() == saved and baseline.stat().st_mtime_ns == stamp
        assert (root / "build/bench/cross/arrow.md").read_bytes() == saved
        subprocess.run(command + ["--out:unused.md"], env=environment, check=True, capture_output=True)
        assert timings.read_text() == "run\n" and baseline.read_bytes() == saved
        subprocess.run(command + ["--quick"], env=environment, check=True, capture_output=True)
        assert timings.read_text() == "run\nrun\n"
        assert baseline.read_bytes() == saved and baseline.stat().st_mtime_ns == stamp
        baseline.write_bytes(saved.splitlines(keepends=True)[0])
        incomplete = subprocess.run(command, env=environment, capture_output=True, text=True)
        assert incomplete.returncode != 0 and "incomplete" in incomplete.stderr
        assert timings.read_text() == "run\nrun\n"
        baseline.write_bytes(saved)
        (cross / "bench_arrow.cpp").write_text("changed driver\n")
        changed = subprocess.run(command, env=environment, capture_output=True, text=True)
        assert changed.returncode != 0 and "context changed" in changed.stderr
        assert timings.read_text() == "run\nrun\n" and baseline.read_bytes() == saved
    print("Arrow baseline reuse, partial-run protection and invalidation: passed")


if __name__ == "__main__":
    main()
