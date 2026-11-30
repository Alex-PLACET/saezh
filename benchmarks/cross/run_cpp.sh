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
mkdir -p "$OUT"

require_lib "$ARROW_LIB/libarrow.so" ARROW_CPP
require_lib "$SPARROW_LIB/libsparrow.so" SPARROW_LIB

SRC="$ROOT/benchmarks/cross"

echo "building bench_arrow..." >&2
g++ "${CXXFLAGS_COMMON[@]}" \
  -I "$ARROW_CPP/src" -I "$ARROW_BUILD/src" \
  -o "$OUT/bench_arrow" "$SRC/bench_arrow.cpp" \
  -L "$ARROW_LIB" -larrow -Wl,-rpath,"$ARROW_LIB"

echo "building bench_sparrow..." >&2
clang++ "${CXXFLAGS_COMMON[@]}" \
  -I "$SPARROW/include" \
  -o "$OUT/bench_sparrow" "$SRC/bench_sparrow.cpp" \
  -L "$SPARROW_LIB" -lsparrow -Wl,-rpath,"$SPARROW_LIB"

echo "running bench_arrow..." >&2
"$OUT/bench_arrow" "$@" > "$OUT/arrow.md"

echo "running bench_sparrow..." >&2
LD_LIBRARY_PATH="$SPARROW_LIB" "$OUT/bench_sparrow" "$@" > "$OUT/sparrow.md"

echo "wrote $OUT/arrow.md and $OUT/sparrow.md" >&2
