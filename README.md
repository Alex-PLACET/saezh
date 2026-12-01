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

Repeated reads of a primitive column can hoist the payload header out of the
loop. The header is a value (pointer plus length), so binding it per element is
free, and `value(i, bound)` keeps its bounds check while letting the compiler
fold it into the loop bound:

```nim
let view = newPrimitiveArray[int32](@[10'i32, 20, 30]).readView()
let h = view.header
var total = 0
for i in 0 ..< h.length:
  total += int(h.readAt(i))

for v in view.rawValues(2):               # first 2, no validity read
  total += int(v)
```

`PrimitiveArray` also exposes `values` (raw, validity-skipped),
`rawValues(n)` and `items` (as `Option[T]`). Do not mutate or resize an array
while iterating it.

### Errors

Every constructor and range edit validates its input and raises `ValueError`
with a message naming the type (`invalid <format> array: …`,
`cannot store <kind> value in <format> array`). Out-of-range indexing raises
`IndexDefect`. Sliced nested, union, run-end-encoded and dictionary arrays
cannot be mutated in place and raise `ValueError` when they are.
## Performance

Median of 5 repetitions, after one warmup. Rerun `nimble bench` and
`nimble benchCross` on the target machine before quoting them.

Int32 read probe — 16 381 slots, physical offset 0, 0 % null, pinned to CPU 4
(`run_reads.sh`):

| Read path | saezh (ns/element) | Arrow C++ (ns/element) |
|---|---:|---:|
| Raw scan (`values` iterator) | 0.07 | 0.07 |
| Raw scan, explicit bound (`rawValues(n)`) | 0.07 | 0.07 |
| Raw indexed (`value(i)`) | 0.40 | **0.07** |
| Raw indexed, checked (`value(i, n)`) | 0.27 | 0.28 |
| `isNull` + value | 0.85 | 0.98 |
| `Option[T]` iterator (`items`) | 0.29 | 1.00 |
| `Option[T]` indexed (`[]`) | 0.84 | 6.45 |

The Arrow C++ comparison resolves typed accessors and borrowed headers before
timing, keeping each owner alive throughout the sweeps. All three modes consume
the same payload-derived value: `raw` ignores validity, `checked` substitutes
zero for nulls, and `optional` wraps and consumes the value rather than presence.
Run-end encoded rows measure forward sequential traversal in both drivers.

Run `nimble benchCross -- --verify-cases` to check the actual bodies against an
independent reference for all 20 layouts, three modes and four null densities.
Filtered/quick runs write scratch reports; a full run writes
`benchmarks/RESULTS-cross.md`. Full runs save Arrow's 960 measurements once in
`benchmarks/BASELINE-arrow.md` and reuse them thereafter, retiming only saezh.
The baseline records its source, compiler, library, host and pinned CPU; a
context mismatch fails rather than silently rerunning Arrow. Set
`ARROW_BASELINE` to a new file to deliberately establish a different baseline.
Ratios use median ns/op divided by size, not rounded ns/element values.

`validIndices` skips empty validity bytes, fast-paths full bytes and enumerates
set bits in mixed bytes. Run-end headers expose `runs` (including null runs)
and `validRuns`; both yield `(logical index, physical run index)` in order.

Append, 100 000 elements, from `nimble bench` (`results_primitive.md`,
`results_string.md`):

| Case | Median (ns/element) | Median (ns/op) |
|---|---:|---:|
| `PrimitiveArray[int32].add` | 15.08 | 1 508 007.9 |
| `StringArray.add` (7-byte strings) | 48.50 | 4 850 145.8 |

## Development

```
nimble test              # unit tests
nimble testIntegration   # Arrow integration JSON golden files via a shared lib
nimble bench             # release-mode benchmarks (-- --quick for small sizes)
nimble coverage          # line coverage (>= 99.9 % enforced)
nimble sanitize          # ASan/UBSan run
nimble archery           # cross-implementation run against Arrow C++ (Docker)
nimble benchCross        # Arrow-vs-saezh read benchmark (needs an Arrow C++
                         # Release build; see benchmarks/RESULTS-cross.md)
nimble benchCross -- --verify-cases  # 240 payload checksums per driver, untimed
```

The suite covers all 31 Arrow integration JSON fixtures, round-trips every
`DataTypeKind` through the C Data Interface, and checks the mutation API against
a `seq[Option[T]]` model.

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
