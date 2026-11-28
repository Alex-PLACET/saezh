# saezh

Apache Arrow columnar in-memory format for Nim.

A Nim 2.x port of [Sparrow](https://github.com/quantstack/sparrow)'s layout
model: mutable arrays with value semantics, copy-on-write for imported data,
the Arrow C Data and C Stream interfaces, a JSON reader for Arrow integration
test data, and a typed-wrapper API (`PrimitiveArray[T]`, `StringArray`,
`ListArray`, `StructArray`, `MapArray`, `UnionArray`, `DictionaryArray[K]`,
`RunEndEncodedArray`, …).

## Usage

```nim
import saezh

var a = newPrimitiveArray[int32]([1'i32, 2, 3])
a.add(4'i32)
a[1] = none(int32)
echo a               # [1, null, 3, 4]

var s = newStringArray(@["a", "bb"])
echo s[1].get        # bb

# C Data Interface round trip
var exported = exportArrow(a.toArray)
var imported = importArrow(exported.array, exported.schema)
```

## Development

```
nimble test              # unit tests
nimble testIntegration   # Arrow integration JSON golden files via a shared lib
nimble bench             # release-mode benchmarks (-- --quick for small sizes)
nimble coverage          # line coverage (>= 99.9 % enforced)
nimble sanitize          # ASan/UBSan run
nimble archery           # cross-implementation run against Arrow C++ (Docker)
```

## License

Apache-2.0. The integration JSON files are copied from Sparrow (Apache-2.0).
