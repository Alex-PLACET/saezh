#!/usr/bin/env bash
# Builds and runs bench_extra.nim / bench_extra_arrow.cpp (append, random access,
# odd-offset slices) pinned to one core, after checking both drivers: appended
# arrays element by element, access cases by matching checksums. Writes
# benchmarks/RESULTS-extra.md; with arguments (--quick, --filter:...) it writes
# build/bench/cross/RESULTS-extra-quick.md instead.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=env.sh
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
OUT="$ROOT/build/bench/cross"
SRC="$ROOT/benchmarks/cross"
mkdir -p "$OUT"
require_lib "$ARROW_LIB/libarrow.so" ARROW_CPP
CPU="${CPU:-$(pick_cpu 4)}"
require_cpu "$CPU"

REPORT="$ROOT/benchmarks/RESULTS-extra.md"
[[ $# -gt 0 ]] && REPORT="$OUT/RESULTS-extra-quick.md"

nim c -d:release --hints:off --warnings:off --path:"$ROOT/src" \
  --path:"$ROOT/benchmarks" --nimcache:"$OUT/nimcache-extra" \
  -o:"$OUT/bench_extra" "$SRC/bench_extra.nim"
g++ "${CXXFLAGS_COMMON[@]}" -I "$ARROW_CPP/src" -I "$ARROW_BUILD/src" \
  -o "$OUT/bench_extra_arrow" "$SRC/bench_extra_arrow.cpp" \
  -L "$ARROW_LIB" -larrow -Wl,-rpath,"$ARROW_LIB"

"$OUT/bench_extra" --verify-cases > "$OUT/extra-nim.verify"
"$OUT/bench_extra_arrow" --verify-cases > "$OUT/extra-arrow.verify"
python3 - "$OUT/extra-nim.verify" "$OUT/extra-arrow.verify" <<'PY'
import sys
def cases(path):
    return {tuple(l.split("\t")[:2]): l.split("\t")[2].strip()
            for l in open(path) if l.count("\t") == 2}
nim, arrow = cases(sys.argv[1]), cases(sys.argv[2])
bad = [k for k in nim if arrow.get(k) != nim[k]]
if len(nim) != 64 or set(nim) != set(arrow) or bad:
    sys.exit(f"access checksums differ ({len(nim)} cases): {bad[:5]}")
print("64 access checksums per driver: passed; appends verified in both", file=sys.stderr)
PY

taskset -c "$CPU" "$OUT/bench_extra" "$@" > "$OUT/extra-nim.md"
taskset -c "$CPU" "$OUT/bench_extra_arrow" "$@" > "$OUT/extra-arrow.md"

python3 - "$OUT/extra-arrow.md" "$OUT/extra-nim.md" "$REPORT" \
  "$(sed -n 's/^#define ARROW_VERSION_STRING "\(.*\)"/\1/p' "$ARROW_BUILD/src/arrow/util/config.h")" \
  "$SRC" <<'PY'
import sys
sys.path.insert(0, sys.argv[5])
from merge_results import parse
arrow, nim = parse(sys.argv[1]), parse(sys.argv[2])
modes = [("append", "Append one value at a time",
          "Arrow builders (`Append`/`AppendNull`, then `Finish`) vs saezh `add`, "
          "from an empty array, no reservation."),
         ("random raw", "Random access, raw", "Every row once in a fixed pseudo-random order."),
         ("random checked", "Random access, checked", "Same order; nulls skipped."),
         ("slice raw", "Odd-offset slice, raw", "Scan of rows `[3, n + 3)` of an `n + 3`-row array."),
         ("slice checked", "Odd-offset slice, checked", "Same slice; nulls skipped.")]
lines = ["# Append, random access and odd-offset slices", "",
         f"saezh vs Arrow C++ {sys.argv[4]}. Median ns per element; ratio = saezh / "
         "Arrow (below 1 is faster). Both drivers are verified before timing "
         "(`benchmarks/cross/run_extra.sh`)."]
for mode, title, note in modes:
    keys = sorted((k for k in set(arrow) & set(nim) if k[1] == mode),
                  key=lambda k: (k[0], k[2], k[3]))
    if not keys:
        continue
    lines += ["", f"## {title}", "", note, "",
              "| Layout | Null % | Rows | saezh | Arrow C++ | Ratio |", "|---|---:|---:|---:|---:|---:|"]
    lines += [f"| {k[0]} | {k[2]} | {k[3]} | {nim[k]:.2f} | {arrow[k]:.2f} | {nim[k] / arrow[k]:.2f}× |"
              for k in keys]
open(sys.argv[3], "w").write("\n".join(lines) + "\n")
print("wrote", sys.argv[3])
PY
