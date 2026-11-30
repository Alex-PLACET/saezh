#!/usr/bin/env bash
# Builds and runs the Arrow-vs-saezh Int32 read benchmark.
#
# One command, seconds of runtime:
#   bash benchmarks/cross/run_reads.sh
#
# Both drivers are compiled at -O3 with their normal release settings (Nim keeps
# its runtime checks on, bounds checks included) and run pinned to ONE CPU, so
# the two columns are measured under the same conditions. Each driver's whole
# output is preserved in build/bench/cross/reads, the checksum blocks are
# diffed, and the tables plus checksums land in reads.md beside them.
#
# Twelve modes per (offset, null density): raw-indexed, checked-indexed,
# optional-indexed, raw-scan, optional-scan, raw-view-indexed, raw-view-full,
# raw-view-prefix, raw-view-bound, raw-mutable-scan, raw-indexed-bound and
# raw-indexed-checked. raw-indexed-checked's Arrow side is a benchmark-local
# bounds-checked accessor (uint64 compare then Value), not an Arrow native API;
# the Arrow driver checks negative and length indices before timing. Nim's
# bounds are covered by test_primitive_value.nim.
#
# Optional filtering (one substring match, forwarded to both drivers; the
# checksum pass still covers every case):
#   bash benchmarks/cross/run_reads.sh --filter:raw-scan
#   bash benchmarks/cross/run_reads.sh --filter:null=50
#
# Overridable: ARROW_CPP (checkout; Release lib under build/bench-release/release)
#              CPU        (logical CPU id to pin to)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=env.sh
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
OUT="$ROOT/build/bench/cross/reads"
mkdir -p "$OUT"

require_lib "$ARROW_LIB/libarrow.so" ARROW_CPP

readonly slots=16381
readonly preferred_cpu=18

# Pin to one allowed CPU: `preferred_cpu` when the current affinity allows it,
# else the first allowed id.
first_allowed_cpu() {
  local list part a b i
  local -a ids parts
  list="$(sed -n 's/^Cpus_allowed_list:[[:space:]]*//p' /proc/self/status)"
  [[ -n $list ]] || { echo 0; return; }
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
    [[ $i == "$preferred_cpu" ]] && { echo "$preferred_cpu"; return; }
  done
  echo "${ids[0]:-0}"
}
CPU="${CPU:-$(first_allowed_cpu)}"
if ! taskset -c "$CPU" true >/dev/null 2>&1; then
  echo "CPU=$CPU is not in the current affinity; set CPU=<allowed id>" >&2
  exit 1
fi

ARGS=("$@")
SRC="$ROOT/benchmarks/cross"

echo "building bench_arrow_reads (-O3)..." >&2
g++ "${CXXFLAGS_COMMON[@]}" \
  -I "$ARROW_CPP/src" -I "$ARROW_BUILD/src" \
  -o "$OUT/bench_arrow_reads" "$SRC/bench_arrow_reads.cpp" \
  -L "$ARROW_LIB" -larrow -Wl,-rpath,"$ARROW_LIB"

echo "building bench_primitive_reads (-O3, Nim checks on)..." >&2
nim c -d:release --cc:gcc --opt:speed --passC:-O3 --hints:off \
  --checks:on --boundChecks:on --overflowChecks:on \
  --path:"$ROOT/src" --path:"$ROOT/benchmarks" \
  --nimcache:"$OUT/nimcache" -o:"$OUT/bench_primitive_reads" \
  "$SRC/bench_primitive_reads.nim"

# Linkage: the Arrow driver must resolve libarrow from the Release build, and
# neither binary may have an unresolved object.
if ! ldd "$OUT/bench_arrow_reads" | grep -q "libarrow.so"; then
  echo "bench_arrow_reads does not link libarrow.so" >&2
  exit 1
fi
for bin in bench_arrow_reads bench_primitive_reads; do
  if ldd "$OUT/$bin" | grep -q "not found"; then
    echo "$bin has unresolved libraries:" >&2
    ldd "$OUT/$bin" >&2
    exit 1
  fi
done

echo "running pinned to CPU $CPU..." >&2
taskset -c "$CPU" "$OUT/bench_arrow_reads" "${ARGS[@]}" > "$OUT/arrow.log"
taskset -c "$CPU" "$OUT/bench_primitive_reads" "${ARGS[@]}" > "$OUT/nim.log"

# Checksums: both drivers must print byte-identical CHECKSUM blocks. They print
# every case even under --filter, so filtering never weakens this check.
extract_sums() { grep '^CHECKSUM offset=' "$1" || true; }
if ! grep -q '^CHECKSUM offset=' "$OUT/nim.log"; then
  echo "no checksums printed; refusing to report timings" >&2
  exit 1
fi
if ! diff -u <(extract_sums "$OUT/arrow.log") <(extract_sums "$OUT/nim.log") \
     > "$OUT/checksums.diff"; then
  echo "checksum mismatch between arrow and saezh (see $OUT/checksums.diff)" >&2
  exit 1
fi
rm -f "$OUT/checksums.diff"

# One row per case: the median ns/element of the fixed `slots` size.
extract_timings() {
  awk -v size="$slots" '
    /^### / { name = substr($0, 5); next }
    $0 ~ "^\\| " size " \\|" {
      split($0, f, "|");
      gsub(/ /, "", f[5]);
      print name "\t" f[5];
    }
  ' "$1" | LC_ALL=C sort
}

{
  echo "# Int32 reads: Arrow C++ vs saezh"
  echo
  echo "Command: \`bash benchmarks/cross/run_reads.sh ${ARGS[*]:-}\`"
  echo "Pinned to CPU $CPU; g++ -O3 -DNDEBUG; Nim -d:release -O3 with runtime checks on."
  echo "Slots: $slots, physical offsets 0 and 5, null densities 0/10/50/90."
  echo "Modes: raw-indexed, checked-indexed, optional-indexed, raw-scan, optional-scan,"
  echo "raw-view-indexed, raw-view-full, raw-view-prefix, raw-view-bound,"
  echo "raw-mutable-scan, raw-indexed-bound, raw-indexed-checked."
  echo "raw-indexed-checked's Arrow accessor is benchmark-local (uint64 bound check + Value), not an Arrow API."
  echo "ns/element; medians of 5 repetitions, each >=50 ms, after one warmup."
  echo
  cat <<'WHY'
Anti-elision: each scan is a `noinline` function whose loop XORs the raw int32
values into a local accumulator, then executes an empty `asm volatile("" ::: "memory")`
and folds the accumulator into a `volatile` sink. The memory clobber keeps the
loop vectorisable while telling the compiler the buffers may have changed, so no
repetition can reuse an earlier loop result; the volatile store makes the call
observable. The same int32 XOR checksum is asserted against the same constants
in both drivers before any timing, so a faster number cannot come from doing
less work.
WHY
  echo
  echo "| Case | saezh ns/elem | Arrow ns/elem | saezh / Arrow |"
  echo "|---|---:|---:|---:|"
  # Each log has one "### <case>" section per case with a single data row; join
  # the two on the case name so every row is a matched comparison.
  extract_timings "$OUT/nim.log" > "$OUT/nim.tsv"
  extract_timings "$OUT/arrow.log" > "$OUT/arrow.tsv"
  if [[ ! -s "$OUT/nim.tsv" || ! -s "$OUT/arrow.tsv" ]]; then
    echo "no timed cases matched the filter" >&2
    exit 1
  fi
  if ! diff -u <(cut -f1 "$OUT/nim.tsv") <(cut -f1 "$OUT/arrow.tsv"); then
    echo "timed case sets differ between drivers" >&2
    exit 1
  fi
  LC_ALL=C join -t $'\t' "$OUT/nim.tsv" "$OUT/arrow.tsv" |
    awk -F'\t' '{
      r = ($3 > 0) ? $2 / $3 : 0;
      printf "| %s | %s | %s | %.2fx |\n", $1, $2, $3, r;
    }'
  echo
  echo "## Checksums (identical in both drivers, asserted before timing)"
  echo
  echo '```'
  extract_sums "$OUT/nim.log"
  echo '```'
} > "$OUT/reads.md"

echo "wrote $OUT/reads.md (logs: arrow.log nim.log, checksums matched)" >&2
