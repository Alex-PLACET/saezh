# saezh

Apache Arrow columnar in-memory format for Nim.

Mutable arrays with value semantics over the Apache Arrow columnar layout:
copy-on-write for imported data, the Arrow C Data and C Stream interfaces, a
JSON reader for Arrow integration test data, and a typed-wrapper API over
thirteen layout families.

## Install

Requires Nim >= 2.2. There are no dependencies beyond the standard library.

```sh
nimble develop            # or: nimble install saezh
```

Or add the checkout to a project's `nim.cfg`:

```
--path:"path/to/saezh/src"
```

## Usage

```nim
import std/options
import saezh

# Typed wrappers own their Array; assignment deep-copies, `toArray` moves.
var a = newPrimitiveArray[int32]([1'i32, 2, 3])
a.add(4'i32)
a[1] = none(int32)          # write a null
echo $a.toArray             # [1, null, 3, 4]

# Slices are zero-copy views onto the same buffers.
let window = a[1 .. 2]
echo $window.toArray, " nulls=", window.nullCount   # [null, 3] nulls=1
echo a[^1]                  # some(4) — negative indexing

var s = newStringArray(@["a", "bb"])
echo s[1].get               # bb
```

The typed wrappers are `PrimitiveArray[T]`, `NullArray`, `VarBinaryArray[V, O]`
(aliased as `StringArray`, `LargeStringArray`, `BinaryArray`,
`LargeBinaryArray`), `VarBinaryViewArray[V]` (`StringViewArray`,
`BinaryViewArray`), `FixedSizeBinaryArray`, `DecimalArray[T]`, `ListArray`,
`StructArray`, `MapArray`, `UnionArray`, `DictionaryArray[K]` and
`RunEndEncodedArray`. They all share `len`, `nullCount`, `offset`, `dataType`,
`name`, `isNull`, `[]`/`[]=`, `add`, `insert`, `delete`, `setLen`, `pop`,
`asArray` (borrow) and `toArray` (move).

### Building from Nim containers

```nim
let points = build(@[(x: 1'i32, y: "a"), (x: 2'i32, y: "b")])
echo points.fieldNames                    # @["x", "y"]

let lists = build(@[@[1'i32, 2], @[], @[3]])
echo $lists.toArray                       # [[1, 2], [], [3]]

# Option marks nulls; int/uint widen to int64/uint64.
let maybe = build(@[some(1'i32), none(int32)])
echo maybe.nullCount                      # 1
```

Encoders reuse the built array:

```nim
let dict = buildDictionary(@["a", "b", "a"], int16)
echo dict.len, " ", dict.dictionary.len   # 3 2

let runs = buildRunEndEncoded(@[1'i32, 1, 2, 2], int16)
echo runs.numRuns                         # 2
```

### Nested, decimal and encoded layouts

```nim
# List: one child array plus n + 1 offsets; validity marks null lists.
let values = newPrimitiveArray[int32]([1'i32, 2, 3, 4, 5])
let lists = newListArray(values.toArray, [0, 2, 2, 5],
                         validity = [true, false, true])
echo $lists.toArray                       # [[1, 2], null, [3, 4, 5]]

# Struct: named child arrays of equal length.
let people = newStructArray(@[
  newPrimitiveArray[int32]([30'i32, 41], name = "age").toArray,
  newStringArray(@["ann", "bob"], name = "name").toArray])
echo people.fieldNames                    # @["age", "name"]

# Decimal: unscaled integers with precision and scale.
let prices = newDecimalArray[int64]([12345'i64, 99], precision = 10, scale = 2)
echo $prices.toArray                      # [123.45, 0.99]

# Encode any Array as a dictionary or as runs.
let colors = newStringArray(@["red", "blue", "red", "red"])
echo dictionaryEncode(colors.toArray, int8).dictionary.len   # 2
let ree = runEndEncode(newPrimitiveArray[int32]([7'i32, 7, 7, 9]).toArray,
                       int16)
echo ree.numRuns                          # 2
```

### Type-erased access

`Array` is the type-erased layout every wrapper wraps. It carries the type,
buffers, children, dictionary, field name/metadata/flags and the extension
keys (`setExtension`/`extensionName`). `visit` binds the matching wrapper
without copying; its body must typecheck for every wrapper, so stick to the
common API inside it:

```nim
let arr: Array = build(@[(x: 1'i32, y: "a")]).toArray
visit arr, w:
  echo w.kind, " len=", w.len             # dtStruct len=1
```

### C Data and C Stream interfaces

```nim
# Owning export: buffers move into the structs, `a` must not be reused.
var a = newPrimitiveArray[int32]([1'i32, 2, 3])
var exported = exportArrow(a.toArray)
var imported = importArrow(exported.array, exported.schema)

# Schema-only export, for handing a type to another library.
var schema = exportArrowSchema(imported)

# Non-owning export: the structs point into `owner`, which must outlive them.
var owner = newPrimitiveArray[int32]([1'i32]).toArray
var view = exportArrowView(owner)

# Streams: one schema plus batches; `importArrowStream` takes ownership and
# releases the producer on destruction.
var stream = exportArrowStream(imported,
  @[newPrimitiveArray[int32]([1'i32, 2]).toArray])
var reader = importArrowStream(stream)
for batch in reader.items:
  echo batch.len                          # 2
```

`importArrow`/`importArrowStream` consume their arguments; the schema-only
`importArrowSchemaView` parses without consuming. Imported buffers are
refcounted through the producer's release callback and are write-protected:
every mutation call goes through `Buffer.ensureOwned`, which replaces foreign
storage with an owned copy first, so the producer's memory is never modified.

### Record batches

```nim
let batch = newRecordBatch(@["x", "y"], @[
  newPrimitiveArray[int32]([1'i32, 2]).toArray,
  newStringArray(@["a", "bb"]).toArray])
echo batch.numRows, " ", batch.columnNames   # 2 @["x", "y"]

# A struct array and a batch convert both ways.
let struct = batch.toStructArray
echo struct.fieldCount                    # 2
```

### Fast reads

Every layout has a `readHeader`: a plain value (pointers, offsets, length)
resolved once, outside the loop. Headers never copy buffers and honour slice
and bit offsets.

```nim
let a = newPrimitiveArray[int64]([1'i64, 2, 3, 4],
                                 validity = [true, false, true, true])
let h = a.readHeader

var total = 0'i64
for i in validIndices(h):                 # skips empty validity bytes
  total += h.unsafeReadAt(i)
echo total                                # 8

for v in items(h):                        # Option[int64] per row
  if v.isSome: total += v.get

# Run-end encoded: forward cursor, one run-end comparison per row.
let runs = runEndEncode(newPrimitiveArray[int32]([7'i32, 7, 9]).toArray, int16)
for (row, run) in runs.readHeader(int16).runs:
  discard (row, run)                      # (0, 0) (1, 0) (2, 1)
```

| Iterator | Yields | Use |
|---|---|---|
| `validIndices(h)` | logical index of each non-null row | sparse or mixed validity |
| `items(h)` | `Option[T]` per row | null-aware value access |
| `runs(h)` / `validRuns(h)` | `(row, run)`, all rows / non-null rows | run-end encoded |
| `optionalRuns(h)` | `(row, Option[physical run])` | run-end encoded, null-aware |

`PrimitiveArray` also exposes `values` (raw, validity-skipped),
`rawValues(n)` and `readView()` for a header bound to an owned array. Do not
mutate or resize an array while iterating it.

### Errors

Every constructor and range edit validates its input and raises `ValueError`
with a message naming the type (`invalid <format> array: …`,
`cannot store <kind> value in <format> array`). Out-of-range indexing raises
`IndexDefect`. Sliced nested, union, run-end-encoded and dictionary arrays
cannot be mutated in place and raise `ValueError` when they are.

## Arrow interoperability

saezh is checked against Arrow C++ with Arrow's own integration harness,
[archery](https://arrow.apache.org/docs/developers/continuous_integration/archery.html),
through the C Data Interface in both directions:

| Phase | Direction | Result |
|---|---|---|
| C Data, `ArrowSchema` | Arrow C++ exports, saezh imports | pass |
| C Data, `ArrowArray` | Arrow C++ exports, saezh imports | pass |
| C Data, `ArrowSchema` | saezh exports, Arrow C++ imports | pass |
| C Data, `ArrowArray` | saezh exports, Arrow C++ imports | pass |

**0 failures, 3 skips** over every generated and golden integration file,
including primitives, decimals, dates/intervals/durations, binary and string
views, list views, nested and recursive nested types, maps (canonical and
non-canonical names), dense and sparse unions, dictionaries (nested, ordered,
unsigned), run-end encoded, extension types, custom metadata and duplicate
field names. The three skips are cases Arrow C++ itself does not support over
the C `ArrowSchema`. archery also checks that released memory returns to zero.

Run it with `ci/run_archery.sh` (Docker, or podman when no Docker daemon is
running). It builds an image from `ci/docker/integration.dockerfile`, builds
the saezh shared library (`nimble integrationLib`) and Arrow C++, then runs
the C Data phases.

## Performance

Read throughput against Arrow C++ (Release build) over 20 layouts, three read
modes, four null densities (0, 10, 50, 90 %) and four sizes (100 to 100 000
rows): 960 cells per driver. Median of 5 repetitions after one warmup, pinned
to one core (`taskset -c 4`). Ratios are saezh time divided by Arrow time:
below 1 is faster.

The three modes consume the same payload-derived value in both drivers:

- **raw**: read every value, ignoring validity;
- **checked**: test validity, substitute zero for nulls;
- **optional**: build an `Option`/`std::optional` per row and consume the
  value, not just presence.

<img src="benchmarks/charts/ratio-100k-50null.svg" alt="saezh/Arrow C++ time ratio per layout and mode, 100 000 rows, 50% null">

<img src="benchmarks/charts/ratio-100k-0null.svg" alt="saezh/Arrow C++ time ratio per layout and mode, 100 000 rows, no nulls">

### Summary

| Rows | saezh faster | Within 1.25× | Median ratio | Slowest cell |
|---:|---:|---:|---:|---|
| 100 | 211 / 240 | 237 / 240 | 0.68× | Timestamp raw, 10 % null, 1.39× |
| 1 000 | 204 / 240 | 240 / 240 | 0.69× | Timestamp raw, 0 % null, 1.22× |
| 10 000 | 204 / 240 | 240 / 240 | 0.69× | Boolean checked, 10 % null, 1.18× |
| 100 000 | 201 / 240 | 240 / 240 | 0.69× | Boolean checked, 10 % null, 1.18× |

At 100 000 rows, by mode and by null density:

| Mode | saezh faster | Median ratio |
|---|---:|---:|
| raw | 60 / 80 | 0.84× |
| checked | 77 / 80 | 0.54× |
| optional | 64 / 80 | 0.81× |

| Null density | saezh faster | Median ratio |
|---:|---:|---:|
| 0 % | 55 / 60 | 0.27× |
| 10 % | 50 / 60 | 0.80× |
| 50 % | 53 / 60 | 0.73× |
| 90 % | 43 / 60 | 0.80× |

### Per layout, 100 000 rows, 50 % null (ns/element)

| Layout | raw saezh | raw Arrow | checked saezh | checked Arrow | optional saezh | optional Arrow |
|---|---:|---:|---:|---:|---:|---:|
| Int32 | 0.071 | 0.120 | 0.262 | 0.489 | 0.439 | 0.487 |
| Int64 | 0.136 | 0.133 | 0.254 | 0.458 | 0.435 | 0.451 |
| Float64 | 0.288 | 0.278 | 0.403 | 0.535 | 0.504 | 0.532 |
| Boolean | 0.668 | 0.664 | 0.461 | 0.548 | 0.577 | 0.537 |
| Date32 | 0.067 | 0.121 | 0.256 | 0.488 | 0.435 | 0.488 |
| Timestamp | 0.143 | 0.133 | 0.272 | 0.460 | 0.475 | 0.464 |
| Decimal32 | 0.116 | 0.362 | 0.260 | 0.531 | 0.431 | 0.535 |
| Decimal64 | 0.143 | 0.364 | 0.277 | 0.531 | 0.475 | 0.536 |
| Decimal128 | 0.325 | 0.389 | 0.388 | 0.537 | 0.487 | 0.537 |
| FixedSizeBinary | 0.335 | 0.364 | 0.358 | 0.531 | 0.528 | 0.531 |
| String | 0.122 | 0.138 | 0.420 | 0.596 | 0.440 | 0.596 |
| LargeString | 0.194 | 0.178 | 0.405 | 0.532 | 0.447 | 0.531 |
| Binary | 0.120 | 0.138 | 0.464 | 0.595 | 0.444 | 0.611 |
| List | 0.121 | 0.244 | 0.362 | 0.597 | 0.454 | 0.663 |
| Map | 0.120 | 0.244 | 0.366 | 0.598 | 0.449 | 0.667 |
| Struct | 0.070 | 0.120 | 0.256 | 0.484 | 0.457 | 0.477 |
| Dictionary | 0.071 | 0.120 | 0.300 | 0.484 | 0.460 | 0.476 |
| RunEndEncoded | 0.338 | 0.663 | 0.921 | 1.060 | 0.619 | 1.060 |
| SparseUnion | 0.341 | 0.405 | 2.703 | 3.935 | 2.737 | 3.986 |
| DenseUnion | 0.426 | 0.456 | 2.819 | 4.564 | 2.813 | 4.560 |

Remaining gaps are within 1.1× (Boolean optional, LargeString/Timestamp raw)
and inside run-to-run noise on the test machine. All 960 cells are in
[`benchmarks/RESULTS-cross.md`](benchmarks/RESULTS-cross.md).

### Methodology

Both drivers resolve typed accessors and borrowed headers before timing and
keep each owner alive throughout. `nimble benchCross -- --verify-cases` checks
the 240 timed bodies (20 layouts × 3 modes × 4 densities) against an
independent Python reference in both drivers, untimed.

A full run writes `benchmarks/RESULTS-cross.md`. Arrow's 960 measurements are
recorded once in `benchmarks/BASELINE-arrow.md`, with source, compiler,
library, host and pinned CPU; later runs retime only saezh, and a context
mismatch fails rather than silently re-timing Arrow. Set `ARROW_BASELINE` to a
new file to establish a different baseline. Regenerate the charts with
`benchmarks/cross/plot_results.py <arrow.md> <saezh.md> <out.svg> [density]`.

### Writes

Append, 100 000 elements, from `nimble bench`:

| Case | ns/element |
|---|---:|
| `PrimitiveArray[int32].add` | 15.08 |
| `StringArray.add` (7-byte strings) | 48.50 |

## Development

```
nimble test              # unit tests
nimble testIntegration   # Arrow integration JSON golden files via a shared lib
nimble bench             # release-mode benchmarks (-- --quick for small sizes)
nimble coverage          # line coverage (>= 99.9 % enforced)
nimble sanitize          # ASan/UBSan run
nimble archery           # Arrow C++ integration via archery (Docker/podman)
nimble benchCross        # Arrow-vs-saezh read benchmark (needs an Arrow C++
                         # Release build; see benchmarks/RESULTS-cross.md)
nimble benchCross -- --verify-cases  # 240 payload checksums per driver, untimed
```

The suite covers all 31 Arrow integration JSON fixtures, round-trips every
`DataTypeKind` through the C Data Interface, and checks the mutation API against
a `seq[Option[T]]` model. `ci/run_archery.sh` runs Arrow's own integration
harness against Arrow C++ (see [Arrow interoperability](#arrow-interoperability)).

Coverage exclusions are in-source: a line ending in `# LCOV_EXCL_LINE <reason>`
is a statement gcov cannot attribute (it executes, but gcc folds it onto a
neighbouring counter). Only such lines -- and the Windows-only branch of
`freeAligned` -- are excluded; reachable code gets a test.

Recorded numbers live in `benchmarks/RESULTS.md` (single-language cases) and
`benchmarks/RESULTS-cross.md` (Arrow C++ vs saezh).

## License

Apache-2.0. The JSON files under `tests/integration/jsons/` are in the Apache
Arrow integration-test format and are used as golden files; they may derive
from Arrow's own test data, which is Apache-2.0.
