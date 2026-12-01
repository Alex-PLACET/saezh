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

# pick_cpu PREFERRED: echo PREFERRED when the current affinity allows it, else
# the first allowed CPU id (or 0 when the affinity cannot be read).
pick_cpu() {
  local preferred="$1" list part a b i
  local -a ids parts
  list="$(sed -n 's/^Cpus_allowed_list:[[:space:]]*//p' /proc/self/status)"
  [[ -n $list ]] || { echo "$preferred"; return; }
  IFS=',' read -ra parts <<< "$list"
  for part in "${parts[@]}"; do
    [[ -n $part ]] || continue
    if [[ $part == *-* ]]; then
      a="${part%-*}"; b="${part#*-}"
      for ((i = a; i <= b; i++)); do ids+=("$i"); done
    else
      ids+=("$part")
    fi
  done
  for i in "${ids[@]}"; do
    [[ $i == "$preferred" ]] && { echo "$preferred"; return; }
  done
  echo "${ids[0]:-0}"
}

# require_cpu CPU: fail with an actionable message unless CPU is allowed.
require_cpu() {
  if ! taskset -c "$1" true >/dev/null 2>&1; then
    echo "CPU=$1 is not in the current affinity; set CPU=<allowed id>" >&2
    exit 1
  fi
}
