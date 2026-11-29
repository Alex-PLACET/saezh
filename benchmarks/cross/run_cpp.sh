#!/usr/bin/env bash
# Builds and runs the two C++ cross-implementation drivers, teeing their
# Markdown into build/bench/cross/cpp.md.
#
# Overridable paths:
#   ARROW_CPP   arrow/cpp checkout (Release lib must exist under build/bench-release)
#   SPARROW     sparrow checkout
#   SPARROW_LIB sparrow Release lib directory
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$ROOT/build/bench/cross"
mkdir -p "$OUT"

ARROW_CPP="${ARROW_CPP:-/home/alexisp/Documents/Dev2/arrow/cpp}"
SPARROW="${SPARROW:-/home/alexisp/Documents/Dev2/quantstack/sparrow}"
SPARROW_LIB="${SPARROW_LIB:-$SPARROW/build/Clang 22.1.8 x86_64-pc-linux-gnu/Release/bin/Release}"
ARROW_LIB="$ARROW_CPP/build/bench-release/release"

for required in "$ARROW_LIB/libarrow.so" "$SPARROW_LIB/libsparrow.so"; do
  if [[ ! -e "$required" ]]; then
    echo "missing: $required" >&2
    echo "build Arrow first (see benchmarks/RESULTS-cross.md) or set ARROW_CPP/SPARROW_LIB." >&2
    exit 1
  fi
done

SRC="$ROOT/benchmarks/cross"

echo "building bench_arrow..." >&2
g++ -std=c++20 -O3 -DNDEBUG \
  -I "$ARROW_CPP/src" -I "$ARROW_CPP/build/bench-release/src" \
  -o "$OUT/bench_arrow" "$SRC/bench_arrow.cpp" \
  -L "$ARROW_LIB" -larrow -Wl,-rpath,"$ARROW_LIB"

echo "building bench_sparrow..." >&2
clang++ -std=c++20 -O3 -DNDEBUG \
  -I "$SPARROW/include" \
  -o "$OUT/bench_sparrow" "$SRC/bench_sparrow.cpp" \
  -L "$SPARROW_LIB" -lsparrow -Wl,-rpath,"$SPARROW_LIB"

echo "running bench_arrow..." >&2
"$OUT/bench_arrow" "$@" > "$OUT/arrow.md"

echo "running bench_sparrow..." >&2
LD_LIBRARY_PATH="$SPARROW_LIB" "$OUT/bench_sparrow" "$@" > "$OUT/sparrow.md"

echo "wrote $OUT/arrow.md and $OUT/sparrow.md" >&2
