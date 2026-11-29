## Read-only element-access benchmark for saezh.
##
## Mirrors benchmarks/cross/bench_arrow.cpp and bench_sparrow.cpp: the same
## value/null spec, the same three read modes, and the same timing protocol
## (reused from ../bench_common, not reimplemented).
##
## Modes:
##   1 raw       -- the layout's raw accessor, no validity read where one exists
##   2 checked   -- isNull(i) ? default : value(i)
##   3 optional  -- the Option[T] / Value the public API returns
##
## Each timed body accumulates into a local and touches the volatile sink once,
## after the loop. Calling `keep` per element would add a volatile
## read-modify-write (~3 ns) that swamps the accessor being measured.
##
## Where saezh exposes no raw accessor (nested kinds return an allocated
## `Value`), mode 1 is reported as `n/a` rather than reaching past the public
## API. Those gaps are a finding, not a benchmark failure.

import std/[options, os]
import saezh
import ../bench_common

const densities = [0, 10, 50, 90]

proc isNullAt(i, n, density: int): bool =
  ## Same deterministic interleaved pattern as the two C++ drivers.
  if density <= 0: false
  else: (i * density) mod 100 < density

proc intValue(i: int): int64 = int64(i mod 64)
proc boolValue(i: int): bool = (i mod 2) == 0
proc stringValue(i: int): string = "v" & $i

proc validityFor(n, density: int): seq[bool] =
  result = newSeq[bool](n)
  for i in 0 ..< n:
    result[i] = not isNullAt(i, n, density)

proc toBits[T](v: T): int =
  ## Cheap int64-shaped consumer for any element type.
  when T is bool: int(v)
  elif T is SomeInteger: int(v and 0x3f)
  else: int(v)

proc caseName(layout, mode: string, density: int): string =
  layout & " — " & mode & " [" & $density & "%]"

var gNaTables: seq[string]
var gNaOnly = false

proc naBench(layout, mode: string, density: int) =
  ## Records an n/a table. main() emits them only in `--na-only` mode, which
  ## run_all.sh calls once, so they are never repeated per layout group.
  ## Emits an n/a table for a (layout, mode) saezh cannot time through its
  ## public API. The merger fills those cells with n/a for this column.
  var table = "\n### " & layout & " — " & mode & " [" & $density & "%]\n"
  table.add "\n| Size | ns/op (min) | ns/op (median) | ns/elem (median) |\n"
  table.add "|---:|---:|---:|---:|\n"
  for n in sizes():
    table.add "| " & $n & " | n/a | n/a | n/a |\n"
  gNaTables.add table

# --- primitive --------------------------------------------------------------

template primitiveCase(T: typedesc, layout: string) =
  block:
    let vals = (block:
      var v = newSeq[T](sizes()[^1])
      for i in 0 ..< v.len:
        when T is bool: v[i] = boolValue(i)
        else: v[i] = T(intValue(i))
      v)
    for density in densities:
      let validity = validityFor(vals.len, density)
      bench(caseName(layout, "raw", density), sizes(),
        proc(n: int): PrimitiveArray[T] =
          newPrimitiveArray[T](vals[0 ..< n], validity[0 ..< n]),
        proc(a: PrimitiveArray[T]) =
          var acc = 0
          for i in 0 ..< a.len:
            acc = acc xor toBits(a.value(i))
          keep acc)
      bench(caseName(layout, "checked", density), sizes(),
        proc(n: int): PrimitiveArray[T] =
          newPrimitiveArray[T](vals[0 ..< n], validity[0 ..< n]),
        proc(a: PrimitiveArray[T]) =
          var acc = 0
          for i in 0 ..< a.len:
            acc = acc xor toBits(if a.isNull(i): default(T) else: a.value(i))
          keep acc)
      bench(caseName(layout, "optional", density), sizes(),
        proc(n: int): PrimitiveArray[T] =
          newPrimitiveArray[T](vals[0 ..< n], validity[0 ..< n]),
        proc(a: PrimitiveArray[T]) =
          var acc = 0
          for i in 0 ..< a.len:
            acc = acc xor a[i].isSome.int
          keep acc)

# --- variable-size binary ---------------------------------------------------

template varBinaryCase(V: typedesc, layout: string) =
  block:
    let strs = (block:
      var v = newSeq[string](sizes()[^1])
      for i in 0 ..< v.len:
        v[i] = stringValue(i)
      v)
    let bytes = (block:
      var v = newSeq[seq[byte]](sizes()[^1])
      for i in 0 ..< v.len:
        v[i] = cast[seq[byte]](strs[i])
      v)
    let vals = when V is string: strs else: bytes
    for density in densities:
      let validity = validityFor(vals.len, density)
      bench(caseName(layout, "raw", density), sizes(),
        proc(n: int): VarBinaryArray[V, int32] =
          newVarBinaryArray[V, int32](vals[0 ..< n], validity[0 ..< n]),
        proc(a: VarBinaryArray[V, int32]) =
          var acc = 0
          for i in 0 ..< a.len:
            acc = acc xor a.bytesAt(i).len
          keep acc)
      bench(caseName(layout, "checked", density), sizes(),
        proc(n: int): VarBinaryArray[V, int32] =
          newVarBinaryArray[V, int32](vals[0 ..< n], validity[0 ..< n]),
        proc(a: VarBinaryArray[V, int32]) =
          var acc = 0
          for i in 0 ..< a.len:
            acc = acc xor (if a.isNull(i): 0 else: a.bytesAt(i).len)
          keep acc)
      bench(caseName(layout, "optional", density), sizes(),
        proc(n: int): VarBinaryArray[V, int32] =
          newVarBinaryArray[V, int32](vals[0 ..< n], validity[0 ..< n]),
        proc(a: VarBinaryArray[V, int32]) =
          var acc = 0
          for i in 0 ..< a.len:
            acc = acc xor a[i].isSome.int
          keep acc)

# --- fixed-size binary ------------------------------------------------------

proc fixedBinaryCase() =
  let vals = (block:
    var v = newSeq[seq[byte]](sizes()[^1])
    for i in 0 ..< v.len:
      var b = newSeq[byte](8)
      for j in 0 ..< 8:
        b[j] = byte((i + j) mod 256)
      v[i] = b
    v)
  for density in densities:
    let validity = validityFor(vals.len, density)
    bench(caseName("FixedSizeBinaryArray", "raw", density), sizes(),
      proc(n: int): FixedSizeBinaryArray =
        newFixedSizeBinaryArray(vals[0 ..< n], 8, validity[0 ..< n]),
      proc(a: FixedSizeBinaryArray) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor a.bytesAt(i).len
        keep acc)
    bench(caseName("FixedSizeBinaryArray", "checked", density), sizes(),
      proc(n: int): FixedSizeBinaryArray =
        newFixedSizeBinaryArray(vals[0 ..< n], 8, validity[0 ..< n]),
      proc(a: FixedSizeBinaryArray) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor (if a.isNull(i): 0 else: a.bytesAt(i).len)
        keep acc)
    bench(caseName("FixedSizeBinaryArray", "optional", density), sizes(),
      proc(n: int): FixedSizeBinaryArray =
        newFixedSizeBinaryArray(vals[0 ..< n], 8, validity[0 ..< n]),
      proc(a: FixedSizeBinaryArray) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor a[i].isSome.int
        keep acc)

# --- decimal ----------------------------------------------------------------
#
# No public raw accessor: `rawValue` is private and `[]` returns
# Option[Decimal[T]]. Mode 1 is n/a; modes 2 and 3 use the public Option.

proc decimalCase() =
  let raw = (block:
    var v = newSeq[int64](sizes()[^1])
    for i in 0 ..< v.len:
      v[i] = intValue(i) * 100
    v)
  let raw32 = (block:
    var v = newSeq[int32](sizes()[^1])
    for i in 0 ..< v.len:
      v[i] = int32(intValue(i) * 100)
    v)
  for density in densities:
    let validity = validityFor(raw.len, density)
    naBench("DecimalArray[int32]", "raw", density)
    bench(caseName("DecimalArray[int32]", "checked", density), sizes(),
      proc(n: int): DecimalArray[int32] =
        newDecimalArray[int32](raw32[0 ..< n], 9, 2, validity[0 ..< n]),
      proc(a: DecimalArray[int32]) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor a[i].isSome.int
        keep acc)
    bench(caseName("DecimalArray[int32]", "optional", density), sizes(),
      proc(n: int): DecimalArray[int32] =
        newDecimalArray[int32](raw32[0 ..< n], 9, 2, validity[0 ..< n]),
      proc(a: DecimalArray[int32]) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor a[i].isSome.int
        keep acc)
    naBench("DecimalArray[int64]", "raw", density)
    bench(caseName("DecimalArray[int64]", "checked", density), sizes(),
      proc(n: int): DecimalArray[int64] =
        newDecimalArray[int64](raw[0 ..< n], 18, 2, validity[0 ..< n]),
      proc(a: DecimalArray[int64]) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor a[i].isSome.int
        keep acc)
    bench(caseName("DecimalArray[int64]", "optional", density), sizes(),
      proc(n: int): DecimalArray[int64] =
        newDecimalArray[int64](raw[0 ..< n], 18, 2, validity[0 ..< n]),
      proc(a: DecimalArray[int64]) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor a[i].isSome.int
        keep acc)

# --- nested layouts ---------------------------------------------------------
#
# Every nested accessor returns an owned `Value` (allocating), so mode 1 is
# reported n/a. Modes 2 and 3 both go through the public `[]`.

proc nestedCases() =
  let maxN = sizes()[^1]
  let intVals = (block:
    var v = newSeq[int32](maxN * 2)
    for i in 0 ..< v.len:
      v[i] = int32(intValue(i))
    v)
  let listOffsets = (block:
    var o = newSeq[int](maxN + 1)
    for i in 0 .. maxN: o[i] = i * 2
    o)
  let mapOffsets = (block:
    var o = newSeq[int](maxN + 1)
    for i in 0 .. maxN: o[i] = i
    o)
  let dictVals = (block:
    var d = newSeq[int32](64)
    for i in 0 ..< 64: d[i] = int32(i)
    d)
  let runEnds = (block:
    var e = newSeq[int32](maxN)
    for i in 0 ..< maxN: e[i] = int32(i + 1)
    e)
  let typeIds = (block:
    var t = newSeq[int8](maxN)
    for i in 0 ..< maxN: t[i] = int8(i mod 2)
    t)

  for density in densities:
    let validityAll = validityFor(maxN, density)

    # ListArray
    naBench("ListArray", "raw", density)
    bench(caseName("ListArray", "checked", density), sizes(),
      proc(n: int): ListArray =
        newListArray(newPrimitiveArray[int32](intVals[0 ..< n * 2],
                                              validityFor(n * 2, 0)).toArray,
                     listOffsets[0 .. n], validityAll[0 ..< n]),
      proc(a: ListArray) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor (if a.isNull(i): 0 else: a[i].listVal.len)
        keep acc)
    bench(caseName("ListArray", "optional", density), sizes(),
      proc(n: int): ListArray =
        newListArray(newPrimitiveArray[int32](intVals[0 ..< n * 2],
                                              validityFor(n * 2, 0)).toArray,
                     listOffsets[0 .. n], validityAll[0 ..< n]),
      proc(a: ListArray) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor a[i].isNull.int
        keep acc)

    # StructArray
    naBench("StructArray", "raw", density)
    bench(caseName("StructArray", "checked", density), sizes(),
      proc(n: int): StructArray =
        newStructArray(@[newPrimitiveArray[int32](intVals[0 ..< n],
                                                  validityFor(n, 0)).toArray],
                       validityAll[0 ..< n]),
      proc(a: StructArray) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor (if a.isNull(i): 0 else: a[i].fieldVals.len)
        keep acc)
    bench(caseName("StructArray", "optional", density), sizes(),
      proc(n: int): StructArray =
        newStructArray(@[newPrimitiveArray[int32](intVals[0 ..< n],
                                                  validityFor(n, 0)).toArray],
                       validityAll[0 ..< n]),
      proc(a: StructArray) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor a[i].isNull.int
        keep acc)

    # MapArray
    naBench("MapArray", "raw", density)
    bench(caseName("MapArray", "checked", density), sizes(),
      proc(n: int): MapArray =
        newMapArray(newPrimitiveArray[int32](intVals[0 ..< n],
                                             validityFor(n, 0)).toArray,
                    newPrimitiveArray[int32](intVals[0 ..< n],
                                             validityFor(n, 0)).toArray,
                    mapOffsets[0 .. n], validityAll[0 ..< n]),
      proc(a: MapArray) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor (if a.isNull(i): 0 else: a[i].mapKeys.len)
        keep acc)
    bench(caseName("MapArray", "optional", density), sizes(),
      proc(n: int): MapArray =
        newMapArray(newPrimitiveArray[int32](intVals[0 ..< n],
                                             validityFor(n, 0)).toArray,
                    newPrimitiveArray[int32](intVals[0 ..< n],
                                             validityFor(n, 0)).toArray,
                    mapOffsets[0 .. n], validityAll[0 ..< n]),
      proc(a: MapArray) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor a[i].isNull.int
        keep acc)

    # DictionaryArray
    naBench("DictionaryArray[int32]", "raw", density)
    bench(caseName("DictionaryArray[int32]", "checked", density), sizes(),
      proc(n: int): DictionaryArray[int32] =
        newDictionaryArray[int32](intVals[0 ..< n],
                                  newPrimitiveArray[int32](dictVals).toArray,
                                  validityAll[0 ..< n]),
      proc(a: DictionaryArray[int32]) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor (if a.isNull(i): 0 else: a[i].intVal)
        keep acc)
    bench(caseName("DictionaryArray[int32]", "optional", density), sizes(),
      proc(n: int): DictionaryArray[int32] =
        newDictionaryArray[int32](intVals[0 ..< n],
                                  newPrimitiveArray[int32](dictVals).toArray,
                                  validityAll[0 ..< n]),
      proc(a: DictionaryArray[int32]) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor a[i].isNull.int
        keep acc)

    # RunEndEncodedArray: one run per element, matching the C++ drivers.
    let reeValues = (block:
      var v = newSeq[Option[int32]](maxN)
      for i in 0 ..< maxN:
        v[i] = if isNullAt(i, maxN, density): none(int32) else: some(int32(intValue(i)))
      v)
    naBench("RunEndEncodedArray", "raw", density)
    bench(caseName("RunEndEncodedArray", "checked", density), sizes(),
      proc(n: int): RunEndEncodedArray =
        newRunEndEncodedArray(newPrimitiveArray[int32](runEnds[0 ..< n]).toArray,
                              newPrimitiveArray[int32](reeValues[0 ..< n]).toArray,
                              n, nullable = true),
      proc(a: RunEndEncodedArray) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor (if a.isNull(i): 0 else: a[i].intVal)
        keep acc)
    bench(caseName("RunEndEncodedArray", "optional", density), sizes(),
      proc(n: int): RunEndEncodedArray =
        newRunEndEncodedArray(newPrimitiveArray[int32](runEnds[0 ..< n]).toArray,
                              newPrimitiveArray[int32](reeValues[0 ..< n]).toArray,
                              n, nullable = true),
      proc(a: RunEndEncodedArray) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor a[i].isNull.int
        keep acc)

    # UnionArray (sparse)
    naBench("UnionArray", "raw", density)
    bench(caseName("UnionArray", "checked", density), sizes(),
      proc(n: int): UnionArray =
        newSparseUnionArray(
          @[newPrimitiveArray[int32](intVals[0 ..< n], validityFor(n, 0)).toArray,
            newPrimitiveArray[int32](intVals[0 ..< n], validityFor(n, 0)).toArray],
          typeIds[0 ..< n]),
      proc(a: UnionArray) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor (if a.isNull(i): 0 else: a.typeId(i).int)
        keep acc)
    bench(caseName("UnionArray", "optional", density), sizes(),
      proc(n: int): UnionArray =
        newSparseUnionArray(
          @[newPrimitiveArray[int32](intVals[0 ..< n], validityFor(n, 0)).toArray,
            newPrimitiveArray[int32](intVals[0 ..< n], validityFor(n, 0)).toArray],
          typeIds[0 ..< n]),
      proc(a: UnionArray) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor a[i].isNull.int
        keep acc)

proc verifyMode3() =
  ## 16 elements at 50 % density: exactly 8 must be null. Prints one line per
  ## element so all three drivers can be diffed byte-for-byte.
  const
    kN = 16
    kDensity = 50
  let vals = (block:
    var v = newSeq[int32](kN)
    for i in 0 ..< v.len: v[i] = int32(intValue(i))
    v)
  let a = newPrimitiveArray[int32](vals, validityFor(kN, kDensity))
  var nulls = 0
  for i in 0 ..< kN:
    if a[i].isNone:
      inc nulls
      echo "null"
    else:
      echo a[i].get
  stderr.writeLine "nulls=" & $nulls
  quit(if nulls == 8: 0 else: 1)

proc main() =
  for p in commandLineParams():
    if p == "--verify":
      verifyMode3()
    if p == "--na-only":
      gNaOnly = true
  if gNaOnly:
    for layout in ["DecimalArray[int32]", "DecimalArray[int64]", "ListArray",
                   "StructArray", "MapArray", "DictionaryArray[int32]",
                   "RunEndEncodedArray", "UnionArray"]:
      for density in densities:
        naBench(layout, "raw", density)
    for table in gNaTables:
      echo table
    return

  setup("Cross-implementation read-only comparison (saezh)")
  primitiveCase(int32, "PrimitiveArray[int32]")
  primitiveCase(int64, "PrimitiveArray[int64]")
  primitiveCase(float64, "PrimitiveArray[float64]")
  primitiveCase(bool, "PrimitiveArray[bool]")
  varBinaryCase(string, "VarBinaryArray[string]")
  fixedBinaryCase()
  decimalCase()
  nestedCases()
  keep sinkValue()
  finish()

when isMainModule:
  main()
