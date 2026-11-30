# Shared environment for the cross-implementation benchmark drivers.
# Source it from the run_*.sh scripts; do not execute it directly.
#
# Every path is overridable from the caller's environment:
#   ARROW_CPP    arrow/cpp checkout (Release lib under build/bench-release)
#   SPARROW      sparrow checkout
#   SPARROW_LIB  sparrow Release lib directory

ARROW_CPP="${ARROW_CPP:-/home/alexisp/Documents/Dev2/arrow/cpp}"
ARROW_BUILD="$ARROW_CPP/build/bench-release"
ARROW_LIB="$ARROW_BUILD/release"
SPARROW="${SPARROW:-/home/alexisp/Documents/Dev2/quantstack/sparrow}"
SPARROW_LIB="${SPARROW_LIB:-$SPARROW/build/Clang 22.1.8 x86_64-pc-linux-gnu/Release/bin/Release}"

# Both C++ drivers use the same optimisation flags.
CXXFLAGS_COMMON=(-std=c++20 -O3 -DNDEBUG)

# require_lib PATH VAR: fail with an actionable message unless PATH exists.
require_lib() {
  local path="$1" var="$2"
  if [[ ! -e "$path" ]]; then
    echo "missing: $path" >&2
    echo "build it first (see benchmarks/RESULTS-cross.md) or set $var." >&2
    exit 1
  fi
}
