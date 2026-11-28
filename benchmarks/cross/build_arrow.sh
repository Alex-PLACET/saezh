#!/usr/bin/env bash
# Downloads an Apache Arrow C++ release and builds only libarrow (Release, shared)
# for bench_arrow.cpp: no compute, IPC, CSV, JSON, dataset, filesystem, Parquet,
# tests, utilities or alternative allocators.
#
# Usage: build_arrow.sh [DEST] [VERSION]
#   DEST     extraction root, default build/arrow
#   VERSION  e.g. 26.0.1; default: latest GitHub release
# Prints the ARROW_CPP path to pass to the benchmark scripts.
set -euo pipefail

DEST="${1:-build/arrow}"
VERSION="${2:-}"
if [[ -z $VERSION ]]; then
  VERSION="$(curl -sSfL https://api.github.com/repos/apache/arrow/releases/latest \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"].removeprefix("apache-arrow-"))')"
fi
SRC="$DEST/apache-arrow-$VERSION"
mkdir -p "$DEST"
if [[ ! -d $SRC/cpp ]]; then
  curl -sSfL "https://www.apache.org/dyn/closer.lua?action=download&filename=arrow/arrow-$VERSION/apache-arrow-$VERSION.tar.gz" \
    | tar -xz -C "$DEST"
fi

# env.sh expects the library at $ARROW_CPP/build/bench-release/release.
cmake -S "$SRC/cpp" -B "$SRC/cpp/build/bench-release" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_CXX_COMPILER=g++ \
  -DARROW_BUILD_SHARED=ON -DARROW_BUILD_STATIC=OFF \
  -DARROW_BUILD_TESTS=OFF -DARROW_BUILD_BENCHMARKS=OFF \
  -DARROW_BUILD_EXAMPLES=OFF -DARROW_BUILD_UTILITIES=OFF \
  -DARROW_COMPUTE=OFF -DARROW_ACERO=OFF -DARROW_IPC=OFF -DARROW_CSV=OFF \
  -DARROW_JSON=OFF -DARROW_DATASET=OFF -DARROW_PARQUET=OFF \
  -DARROW_FILESYSTEM=OFF -DARROW_FLIGHT=OFF -DARROW_SUBSTRAIT=OFF \
  -DARROW_JEMALLOC=OFF -DARROW_MIMALLOC=OFF \
  -DARROW_WITH_UTF8PROC=OFF -DARROW_WITH_RE2=OFF \
  -DARROW_DEPENDENCY_SOURCE=BUNDLED >&2
cmake --build "$SRC/cpp/build/bench-release" --target arrow_shared >&2
realpath "$SRC/cpp"
