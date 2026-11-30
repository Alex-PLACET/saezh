# saezh

Apache Arrow columnar in-memory format for Nim.

A Nim 2.x port of [Sparrow](https://github.com/quantstack/sparrow)'s layout
model: mutable arrays with value semantics, copy-on-write for imported data,
the Arrow C Data and C Stream interfaces, a JSON reader for Arrow integration
test data, and a typed-wrapper API over thirteen layout families.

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

The hot paths are inline: `getBit`, `Buffer.load`/`store` and the wrapper length
accessors expand at the call site, so a scan resolves its payload pointer once
and decodes each validity byte once. On the matched int32 read probe that puts
the raw scan at **0.12 ns/element**, the same as Arrow C++'s own raw scan
(0.12–0.16 ns) over identical buffers. Sparrow's index path measures 5–39 ns on
the same layouts because `has_value(i)` advances a bitmap iterator from the
start on every call, which makes a full sweep quadratic.

Per-index checks cost what they cost: `isNull` plus the value read is 1.68 ns at
0 % null (Arrow: 2.03), and the `Option[T]`-returning `items` iterator is 0.56 ns
(Arrow: 3.01) because it hoists the payload pointer and decodes a whole validity
byte at a time. At 50 % null the balance flips — 3.08 ns against Arrow's 1.21 —
since each slot now branches unpredictably. Nested layouts are the real gap:
`[]` returns an owned `Value` with allocated field and key sequences, so
`StructArray` reads at ~93 ns/element against Arrow's 0.96. Closing that needs a
borrowing view API, a design change rather than a fix.

Writes are amortised: a single `add` writes the slot in place at 16 ns for int32
(down from 237 ns when it routed through a one-element `insertRange`), and
`add(openArray)` batches remain the fastest way to fill an array at ~2.6 ns per
element. Method and full tables: `benchmarks/RESULTS.md` (single-language) and
`benchmarks/RESULTS-cross.md` (Arrow C++ vs Sparrow vs saezh). Rerun
`nimble bench` / `nimble benchCross` on the target machine before quoting any of
it — the numbers are hardware- and pinning-specific.

## Development

```
nimble test              # unit tests
nimble testIntegration   # Arrow integration JSON golden files via a shared lib
nimble bench             # release-mode benchmarks (-- --quick for small sizes)
nimble coverage          # line coverage (>= 99.9 % enforced)
nimble sanitize          # ASan/UBSan run
nimble archery           # cross-implementation run against Arrow C++ (Docker)
nimble benchCross        # three-way read benchmark (needs Arrow and Sparrow
                         # Release builds; see benchmarks/RESULTS-cross.md)
```

The suite covers all 31 Arrow integration JSON fixtures, round-trips every
`DataTypeKind` through the C Data Interface, and checks the mutation API against
a `seq[Option[T]]` model.

Coverage exclusions are in-source: a line ending in `# LCOV_EXCL_LINE <reason>`
is a statement gcov cannot attribute (it executes, but gcc folds it onto a
neighbouring counter). Only such lines -- and the Windows-only branch of
`freeAligned` -- are excluded; reachable code gets a test.

Recorded numbers live in `benchmarks/RESULTS.md` (single-language cases) and
`benchmarks/RESULTS-cross.md` (Arrow C++ vs Sparrow vs saezh).

## License

Apache-2.0. The integration JSON files are copied from Sparrow (Apache-2.0).
