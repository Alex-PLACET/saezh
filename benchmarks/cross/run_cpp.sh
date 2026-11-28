#!/usr/bin/env bash
# Builds and runs the two C++ cross-implementation drivers, writing their
# Markdown to build/bench/cross/arrow.md and build/bench/cross/sparrow.md.
#
# Overridable paths: ARROW_CPP, SPARROW, SPARROW_LIB (see env.sh).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=env.sh
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
OUT="$ROOT/build/bench/cross"
BASELINE="${ARROW_BASELINE:-$ROOT/benchmarks/BASELINE-arrow.md}"
mkdir -p "$OUT"

require_lib "$ARROW_LIB/libarrow.so" ARROW_CPP
# Sparrow's public index path is O(n) per element, so its sweeps dominate the
# run time. SKIP_SPARROW=1 leaves its column empty (`n/a`) while iterating.
if [[ -z ${SKIP_SPARROW:-} ]]; then
  require_lib "$SPARROW_LIB/libsparrow.so" SPARROW_LIB
fi

# CPU 4 is a 5.0 GHz P-core; 12-19 are E-cores.
CPU="${CPU:-$(pick_cpu 4)}"
require_cpu "$CPU"

SRC="$ROOT/benchmarks/cross"
FULL_RUN=true
for arg in "$@"; do
  case "$arg" in
    --out:*) ;; # output destination does not change the measured cells
    *) FULL_RUN=false ;;
  esac
done

validate_full_arrow() {
  python3 - "$1" "$SRC" <<'PY'
import math
import sys
sys.path.insert(0, sys.argv[2])
from merge_results import parse
from verify_cases import LAYOUTS
cells = parse(sys.argv[1])
expected = {(layout, mode, density, size) for layout in LAYOUTS
            for mode in ("raw", "checked", "optional")
            for density in (0, 10, 50, 90) for size in (100, 1000, 10000, 100000)}
if set(cells) != expected or any(not math.isfinite(v) or v <= 0 for v in cells.values()):
    sys.exit("Arrow baseline is incomplete or invalid; refusing to reuse or save it")
PY
}

# Only unfiltered full runs create/reuse the durable baseline. Partial runs
# keep writing scratch data and can never replace the full measurements.
if "$FULL_RUN"; then
  CONTEXT="$(
    echo "host: $(hostname)"
    echo "system: $(uname -smr)"
    echo "cpu: $CPU ($(awk -F': ' '/model name/{print $2; exit}' /proc/cpuinfo))"
    echo "compiler: $(g++ --version | head -1)"
    echo "flags: ${CXXFLAGS_COMMON[*]}"
    echo "driver_sha256: $(sha256sum < "$SRC/bench_arrow.cpp" | cut -d' ' -f1)"
    echo "harness_sha256: $(sha256sum < "$SRC/bench_common_cpp.hpp" | cut -d' ' -f1)"
    echo "arrow_library_sha256: $(sha256sum < "$ARROW_LIB/libarrow.so" | cut -d' ' -f1)"
  )"
  SIGNATURE="<!-- arrow-baseline-sha256: $(printf '%s\n' "$CONTEXT" | sha256sum | cut -d' ' -f1) -->"
  if [[ -f "$BASELINE" ]]; then
    if [[ $(head -1 "$BASELINE") != "$SIGNATURE" ]]; then
      echo "Arrow baseline context changed; set ARROW_BASELINE to a new file to measure again." >&2
      exit 1
    fi
    validate_full_arrow "$BASELINE"
  fi
fi

echo "building bench_arrow..." >&2
g++ "${CXXFLAGS_COMMON[@]}" \
  -I "$ARROW_CPP/src" -I "$ARROW_BUILD/src" \
  -o "$OUT/bench_arrow" "$SRC/bench_arrow.cpp" \
  -L "$ARROW_LIB" -larrow -Wl,-rpath,"$ARROW_LIB"

if [[ -z ${SKIP_SPARROW:-} ]]; then
  echo "building bench_sparrow..." >&2
  clang++ "${CXXFLAGS_COMMON[@]}" \
    -I "$SPARROW/include" \
    -o "$OUT/bench_sparrow" "$SRC/bench_sparrow.cpp" \
    -L "$SPARROW_LIB" -lsparrow -Wl,-rpath,"$SPARROW_LIB"
fi

if "$FULL_RUN" && [[ -f "$BASELINE" ]]; then
  echo "reusing Arrow baseline: $BASELINE (no Arrow timing run)" >&2
  cp "$BASELINE" "$OUT/arrow.md"
else
  echo "running bench_arrow pinned to CPU $CPU..." >&2
  taskset -c "$CPU" "$OUT/bench_arrow" "$@" > "$OUT/arrow.md"
  if "$FULL_RUN"; then
    validate_full_arrow "$OUT/arrow.md"
    mkdir -p "$(dirname "$BASELINE")"
    pending="$(mktemp "$BASELINE.XXXXXX")"
    trap 'rm -f "$pending"' EXIT
    {
      printf '%s\n\n# Arrow C++ full benchmark baseline\n\n' "$SIGNATURE"
      printf 'Recorded UTC: %s\n\n```\n%s\n```\n' "$(date -u +%FT%TZ)" "$CONTEXT"
      cat "$OUT/arrow.md"
    } > "$pending"
    mv "$pending" "$BASELINE"
    trap - EXIT
    echo "saved Arrow baseline: $BASELINE" >&2
  fi
fi

if [[ -z ${SKIP_SPARROW:-} ]]; then
  echo "running bench_sparrow pinned to CPU $CPU..." >&2
  LD_LIBRARY_PATH="$SPARROW_LIB" taskset -c "$CPU" "$OUT/bench_sparrow" "$@" > "$OUT/sparrow.md"
else
  echo "skipping bench_sparrow (SKIP_SPARROW=1)" >&2
  : > "$OUT/sparrow.md"
fi

echo "wrote $OUT/arrow.md and $OUT/sparrow.md" >&2
