# Benchmarks

Release-mode numbers from `nimble bench`. Every case is warmed up once, then
run in 5 repetitions sized to at least 50 ms each; the table reports the minimum
and the **median** (the number to quote), as ns per operation and ns per element.

Machine: Intel i7-13700H (20 threads), Linux 7.3.5, Nim 2.4.2, `-d:release`.

Run with:

```
nimble bench                     # full sizes: 100, 1 000, 10 000, 100 000
nimble bench -- --quick           # sizes 10, 100, 1 000 (CI smoke)
nimble bench -- --filter:append   # substring filter over case names
nimble bench -- --out:build/bench/results.md
```

## Append fast path: before / after

`PrimitiveArray[T].add`, `VarBinaryArray[V].add` and
`FixedSizeBinaryArray.add` used to route a single element through
`insertRange`: a one-element temporary array (2 allocations, a validation pass,
an `Option[T]` seq, `packBits`) plus a buffer copy. They now write the slot in
place.

Measured with one harness built against both source trees (pre-change `HEAD`
vs. this tree), 100 000 elements, median ns/element:

| Case | Before | After | Speedup |
|---|---:|---:|---:|
| `PrimitiveArray[int32].add` | 236.6 | 16.3 | 14.5× |
| `StringArray.add` (avg 7-byte strings) | 347.0 | 42.1 | 8.2× |

`add(openArray)` batches were already amortised (one temp array per batch, not
per element) and are unchanged; they remain the fastest way to fill an array:
int32 `~2.6 ns/elem`, string `~59 ns/elem`.

## Current tables

`nimble bench`, full mode, this machine. Regenerate with `--out:`; numbers move
with the machine, so only compare runs taken on the same host.

### Primitive arrays (ns/elem, median)

| Case | 100 | 1 000 | 10 000 | 100 000 |
|---|---:|---:|---:|---:|
| `int32` construct | 1.55 | 0.22 | 0.14 | 0.15 |
| `int32` construct, 10 % null | 4.48 | 2.40 | 2.15 | 3.96 |
| `int32` `[]` | 8.48 | 8.46 | 8.47 | 8.47 |
| `int32` `.values` | 1.70 | 1.85 | 1.94 | 1.94 |
| `int32` `pairs` | 9.53 | 9.52 | 9.52 | 9.53 |
| `int32` copy | 0.04 | 0.00 | 0.00 | 0.00 |
| `int32` `add` | 14.14 | 11.88 | 11.71 | 15.08 |
| `int32` `add(openArray)` | 6.15 | 2.67 | 2.49 | 2.57 |

`.copy` is ~0 ns/element because the copy is lazy (buffers are shared until a
write); the first write pays the deep copy.

### Layouts and operations

See the per-run Markdown output for every case: the harness emits one table per
case, grouped by area (`bench_primitive`, `bench_null_count`,
`bench_fixed_binary`, `bench_string`, `bench_nested`, `bench_cdata`,
`bench_json`, `bench_ops`). This file keeps only the append comparison above,
which is the change that motivated the suite; the rest is a baseline to diff
against future runs.

## Reading the numbers

- Allocation floor on this machine is ~22 ns for a fresh 64-byte buffer, so any
  case at or below that per operation is doing no meaningful allocation.
- `countClearBits` is word-wise: ~0.07 ns/element regardless of density, which
  is why `nullCount` recomputation is cheap and the constructor's per-element
  cost is dominated by input copying, not the bitmap scan.
- CI runs only `nimble bench -- --quick` and asserts nothing about timing:
  shared runners are too noisy. Medians locally, on an idle machine.
