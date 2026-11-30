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

const
  fixedBinaryWidth = 8
    ## Bytes per fixed-size binary value, matching both C++ drivers.
  decimalScale = 2
    ## Fractional digits of every decimal case.
  decimal32Precision = 9
  decimal64Precision = 18
  unscaledFactor = 100
    ## Unscaled payload multiplier: `intValue(i) * 100` at scale 2 is `i.00`.
  byteModulus = 256
    ## Fixed-size binary payloads repeat every 256 bytes.
  dictionaryLen = valueMask + 1
    ## Dictionary entries, one per distinct `intValue`.

const naLayouts = ["DecimalArray[int32]", "DecimalArray[int64]", "ListArray",
                   "StructArray", "MapArray", "DictionaryArray[int32]",
                   "RunEndEncodedArray", "UnionArray"]
  ## Layouts with no public raw accessor: their `raw` mode is `n/a`.

proc intValue(i: int): int64 = int64(i and valueMask)
proc boolValue(i: int): bool = (i mod 2) == 0
proc stringValue(i: int): string = "v" & $i

proc toBits[T](v: T): int =
  ## Cheap int64-shaped consumer for any element type.
  when T is bool: int(v)
  elif T is SomeInteger: int(v and valueMask)
  else: int(v)

proc caseName(layout, mode: string, density: int): string =
  layout & " — " & mode & " [" & $density & "%]"

proc naTable(layout, mode: string, density: int): string =
  ## An all-`n/a` table for a (layout, mode) saezh cannot time through its
  ## public API; the merger fills those cells with `n/a` for this column.
  result = "\n### " & caseName(layout, mode, density) & "\n"
  result.add "\n" & tableHeader & "\n"
  for n in sizes():
    result.add "| " & $n & " | n/a | n/a | n/a |\n"

type
  NaKey = tuple[layout, mode: string, density: int]

iterator naCases(): NaKey =
  ## Every (layout, raw-mode, density) cell the merger expects as `n/a`.
  for layout in naLayouts:
    for density in densities:
      yield (layout, "raw", density)

template nullBits(a: typed) =
  ## XOR the value bit for each valid slot into `acc`; the six nested layouts
  ## share this body in their `optional` mode.
  var acc = 0
  for i in 0 ..< a.len:
    acc = acc xor a[i].isNull.int
  keep acc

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
      let prep = proc(n: int): PrimitiveArray[T] =
        newPrimitiveArray[T](vals[0 ..< n], validity[0 ..< n])
      bench(caseName(layout, "raw", density), sizes(), prep,
        proc(a: PrimitiveArray[T]) =
          var acc = 0
          for i in 0 ..< a.len:
            acc = acc xor toBits(a.value(i))
          keep acc)
      bench(caseName(layout, "checked", density), sizes(), prep,
        proc(a: PrimitiveArray[T]) =
          var acc = 0
          for i in 0 ..< a.len:
            acc = acc xor toBits(if a.isNull(i): default(T) else: a.value(i))
          keep acc)
      bench(caseName(layout, "optional", density), sizes(), prep,
        proc(a: PrimitiveArray[T]) =
          var acc = 0
          for i in 0 ..< a.len:
            acc = acc xor a[i].isSome.int
          keep acc)

# --- variable-size binary ---------------------------------------------------

template varBinaryCase(V: typedesc, layout: string) =
  block:
    let vals = (block:
      var v = newSeq[V](sizes()[^1])
      for i in 0 ..< v.len:
        when V is string:
          v[i] = stringValue(i)
        else:
          v[i] = cast[seq[byte]](stringValue(i))
      v)
    for density in densities:
      let validity = validityFor(vals.len, density)
      let prep = proc(n: int): VarBinaryArray[V, int32] =
        newVarBinaryArray[V, int32](vals[0 ..< n], validity[0 ..< n])
      bench(caseName(layout, "raw", density), sizes(), prep,
        proc(a: VarBinaryArray[V, int32]) =
          var acc = 0
          for i in 0 ..< a.len:
            acc = acc xor a.bytesAt(i).len
          keep acc)
      bench(caseName(layout, "checked", density), sizes(), prep,
        proc(a: VarBinaryArray[V, int32]) =
          var acc = 0
          for i in 0 ..< a.len:
            acc = acc xor (if a.isNull(i): 0 else: a.bytesAt(i).len)
          keep acc)
      bench(caseName(layout, "optional", density), sizes(), prep,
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
      var b = newSeq[byte](fixedBinaryWidth)
      for j in 0 ..< fixedBinaryWidth:
        b[j] = byte((i + j) mod byteModulus)
      v[i] = b
    v)
  for density in densities:
    let validity = validityFor(vals.len, density)
    let prep = proc(n: int): FixedSizeBinaryArray =
      newFixedSizeBinaryArray(vals[0 ..< n], fixedBinaryWidth,
                              validity[0 ..< n])
    bench(caseName("FixedSizeBinaryArray", "raw", density), sizes(), prep,
      proc(a: FixedSizeBinaryArray) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor a.bytesAt(i).len
        keep acc)
    bench(caseName("FixedSizeBinaryArray", "checked", density), sizes(), prep,
      proc(a: FixedSizeBinaryArray) =
        var acc = 0
        for i in 0 ..< a.len:
          acc = acc xor (if a.isNull(i): 0 else: a.bytesAt(i).len)
        keep acc)
    bench(caseName("FixedSizeBinaryArray", "optional", density), sizes(), prep,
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
  let maxN = sizes()[^1]
  let raw64 = (block:
    var v = newSeq[int64](maxN)
    for i in 0 ..< v.len:
      v[i] = intValue(i) * unscaledFactor
    v)
  let raw32 = (block:
    var v = newSeq[int32](maxN)
    for i in 0 ..< v.len:
      v[i] = int32(intValue(i) * unscaledFactor)
    v)
  for density in densities:
    let validity = validityFor(maxN, density)
    template decimalBench(T: typedesc, raw: untyped, precision: int) =
      block:
        let prep = proc(n: int): DecimalArray[T] =
          newDecimalArray[T](raw[0 ..< n], precision, decimalScale,
                             validity[0 ..< n])
        bench(caseName("DecimalArray[" & $T & "]", "checked", density), sizes(),
          prep,
          proc(a: DecimalArray[T]) =
            var acc = 0
            for i in 0 ..< a.len:
              acc = acc xor a[i].isSome.int
            keep acc)
        bench(caseName("DecimalArray[" & $T & "]", "optional", density), sizes(),
          prep,
          proc(a: DecimalArray[T]) =
            var acc = 0
            for i in 0 ..< a.len:
              acc = acc xor a[i].isSome.int
            keep acc)
    decimalBench(int32, raw32, decimal32Precision)
    decimalBench(int64, raw64, decimal64Precision)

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
    var d = newSeq[int32](dictionaryLen)
    for i in 0 ..< dictionaryLen: d[i] = int32(i)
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
    block:
      let prep = proc(n: int): ListArray =
        newListArray(newPrimitiveArray[int32](intVals[0 ..< n * 2],
                                              validityFor(n * 2, 0)).toArray,
                     listOffsets[0 .. n], validityAll[0 ..< n])
      bench(caseName("ListArray", "checked", density), sizes(), prep,
        proc(a: ListArray) =
          var acc = 0
          for i in 0 ..< a.len:
            acc = acc xor (if a.isNull(i): 0 else: a[i].listVal.len)
          keep acc)
      bench(caseName("ListArray", "optional", density), sizes(), prep,
        proc(a: ListArray) =
          nullBits(a))

    # StructArray
    block:
      let prep = proc(n: int): StructArray =
        newStructArray(@[newPrimitiveArray[int32](intVals[0 ..< n],
                                                  validityFor(n, 0)).toArray],
                       validityAll[0 ..< n])
      bench(caseName("StructArray", "checked", density), sizes(), prep,
        proc(a: StructArray) =
          var acc = 0
          for i in 0 ..< a.len:
            acc = acc xor (if a.isNull(i): 0 else: a[i].fieldVals.len)
          keep acc)
      bench(caseName("StructArray", "optional", density), sizes(), prep,
        proc(a: StructArray) =
          nullBits(a))

    # MapArray
    block:
      let prep = proc(n: int): MapArray =
        newMapArray(newPrimitiveArray[int32](intVals[0 ..< n],
                                             validityFor(n, 0)).toArray,
                    newPrimitiveArray[int32](intVals[0 ..< n],
                                             validityFor(n, 0)).toArray,
                    mapOffsets[0 .. n], validityAll[0 ..< n])
      bench(caseName("MapArray", "checked", density), sizes(), prep,
        proc(a: MapArray) =
          var acc = 0
          for i in 0 ..< a.len:
            acc = acc xor (if a.isNull(i): 0 else: a[i].mapKeys.len)
          keep acc)
      bench(caseName("MapArray", "optional", density), sizes(), prep,
        proc(a: MapArray) =
          nullBits(a))

    # DictionaryArray
    block:
      let prep = proc(n: int): DictionaryArray[int32] =
        newDictionaryArray[int32](intVals[0 ..< n],
                                  newPrimitiveArray[int32](dictVals).toArray,
                                  validityAll[0 ..< n])
      bench(caseName("DictionaryArray[int32]", "checked", density), sizes(), prep,
        proc(a: DictionaryArray[int32]) =
          var acc = 0
          for i in 0 ..< a.len:
            acc = acc xor (if a.isNull(i): 0 else: a[i].intVal)
          keep acc)
      bench(caseName("DictionaryArray[int32]", "optional", density), sizes(), prep,
        proc(a: DictionaryArray[int32]) =
          nullBits(a))

    # RunEndEncodedArray: one run per element, matching the C++ drivers.
    let reeValues = (block:
      var v = newSeq[Option[int32]](maxN)
      for i in 0 ..< maxN:
        v[i] = if isNullAt(i, density): none(int32)
               else: some(int32(intValue(i)))
      v)
    block:
      let prep = proc(n: int): RunEndEncodedArray =
        newRunEndEncodedArray(
          newPrimitiveArray[int32](runEnds[0 ..< n]).toArray,
          newPrimitiveArray[int32](reeValues[0 ..< n]).toArray,
          n, nullable = true)
      bench(caseName("RunEndEncodedArray", "checked", density), sizes(), prep,
        proc(a: RunEndEncodedArray) =
          var acc = 0
          for i in 0 ..< a.len:
            acc = acc xor (if a.isNull(i): 0 else: a[i].intVal)
          keep acc)
      bench(caseName("RunEndEncodedArray", "optional", density), sizes(), prep,
        proc(a: RunEndEncodedArray) =
          nullBits(a))

    # UnionArray (sparse)
    block:
      let prep = proc(n: int): UnionArray =
        newSparseUnionArray(
          @[newPrimitiveArray[int32](intVals[0 ..< n], validityFor(n, 0)).toArray,
            newPrimitiveArray[int32](intVals[0 ..< n], validityFor(n, 0)).toArray],
          typeIds[0 ..< n])
      bench(caseName("UnionArray", "checked", density), sizes(), prep,
        proc(a: UnionArray) =
          var acc = 0
          for i in 0 ..< a.len:
            acc = acc xor (if a.isNull(i): 0 else: a.typeId(i).int)
          keep acc)
      bench(caseName("UnionArray", "optional", density), sizes(), prep,
        proc(a: UnionArray) =
          nullBits(a))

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
  quit(if nulls == kN * kDensity div densityModulus: 0 else: 1)

proc main() =
  var naOnly = false
  for p in commandLineParams():
    if p == "--verify":
      verifyMode3()
    if p == "--na-only":
      naOnly = true
  # run_all.sh emits the n/a tables once, from their own pass, so the per-group
  # runs do not repeat them.
  if naOnly:
    for (layout, mode, density) in naCases():
      echo naTable(layout, mode, density)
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
  finish()

when isMainModule:
  main()
