## Read-only sweeps matching bench_arrow.cpp's data and payload consumers.
## Owners and borrowed headers are resolved before timing. Optional mode
## constructs Option values and consumes their payload, never just presence.
## Run-end encoded sweeps are sequential; runIndex remains random access.

import std/[options, os, typetraits]
import saezh
import ../bench_common

const
  fixedBinaryWidth = 8
  decimalScale = 2
  decimal32Precision = 9
  decimal64Precision = 18
  unscaledFactor = 100
  byteModulus = 256
  dictionaryLen = valueMask + 1

type
  StructHeaders = tuple[rows: ValidityHeader, field: PrimitiveReadHeader[int32]]
  UnionHeaders = tuple[rows: UnionReadHeader,
                       first: PrimitiveReadHeader[int32],
                       second: PrimitiveReadHeader[int64]]

proc intValue(i: int): int64 = int64(i and valueMask)

template toBits[T](v: T): int =
  when T is distinct: int(distinctBase(T)(v))
  else: int(v)

template lowByte(v: typed): int =
  when v is Int128: int(v.limbs[0] and 0xff)
  else: int(v and 0xff)

proc primitiveSum[T: PrimitiveType](source: PrimitiveReadHeader[T],
                                    mode: static[int]): int =
  let h = source
  when mode == 0:
    when T is distinct:
      type Base = distinctBase(T)
    else:
      type Base = T
    when Base is SomeSignedInt and sizeof(Base) <= sizeof(int):
      # XOR commutes with sign extension; widen once after the reduction.
      var acc: Base
      for i in 0 ..< h.length:
        acc = acc xor Base(h.unsafeReadAt(i))
      result = int(acc)
    else:
      for i in 0 ..< h.length:
        result = result xor toBits(h.unsafeReadAt(i))
  elif mode == 1:
    for i in validIndices(h):
      result = result xor toBits(h.unsafeReadAt(i))
  else:
    when T is bool:
      var i = 0'u
      for valid in bitmapValidity(h.validity.bits, h.validity.shift, h.length):
        let v = if valid: some(h.unsafeReadAt(cast[int](i))) else: none(T)
        result = result xor toBits(v.get(default(T)))
        inc i
    else:
      for v in items(h):
        result = result xor toBits(v.get(default(T)))

proc binarySum[O: int32 | int64](source: VarBinaryReadHeader[O],
                                mode: static[int]): int =
  let h = source
  when mode == 0:
    for i in 0 ..< h.length:
      result = result xor h.unsafeBytesLen(i)
  elif mode == 1:
    for i in validIndices(h):
      result = result xor h.unsafeBytesLen(i)
  else:
    var i = 0'u
    for valid in bitmapValidity(h.validity.bits, h.validity.shift, h.length):
      let v = if valid: some(h.unsafeBytesLen(cast[int](i))) else: none(int)
      result = result xor v.get(0)
      inc i

proc fixedBinarySum(source: FixedSizeBinaryReadHeader, mode: static[int]): int =
  let h = source
  when mode == 0:
    for i in 0 ..< h.length:
      result = result xor int(h.unsafeBytesAt(i)[0])
  elif mode == 1:
    for i in validIndices(h):
      result = result xor int(h.unsafeBytesAt(i)[0])
  else:
    var i = 0'u
    for valid in bitmapValidity(h.validity.bits, h.validity.shift, h.length):
      let v = if valid: some(int(h.unsafeBytesAt(cast[int](i))[0])) else: none(int)
      result = result xor v.get(0)
      inc i

proc decimalSum[T: int32 | int64 | Int128](source: PrimitiveReadHeader[T],
                                          mode: static[int]): int =
  let h = source
  when mode == 0:
    for i in 0 ..< h.length:
      result = result xor lowByte(h.unsafeReadAt(i))
  elif mode == 1:
    for i in validIndices(h):
      result = result xor lowByte(h.unsafeReadAt(i))
  else:
    var i = 0'u
    for valid in bitmapValidity(h.validity.bits, h.validity.shift, h.length):
      let v = if valid:
                some(Decimal[T](value: h.unsafeReadAt(cast[int](i)), scale: decimalScale))
              else: none(Decimal[T])
      result = result xor lowByte(v.get(default(Decimal[T])).value)
      inc i

proc listSum(source: ListReadHeader[int32], mode: static[int]): int =
  let h = source
  when mode == 0:
    for i in 0 ..< h.length:
      result = result xor int(h.offsets[i + 1])
  elif mode == 1:
    for i in validIndices(h):
      result = result xor int(h.offsets[i + 1])
  else:
    var i = 0'u
    for valid in bitmapValidity(h.validity.bits, h.validity.shift, h.length):
      let v = if valid: some(h.unsafeBounds(cast[int](i))) else: none(Slice[int])
      result = result xor (v.get(0 ..< 0).b + 1)
      inc i

proc structSum(source: StructHeaders, mode: static[int]): int =
  let h = source
  when mode == 0:
    result = primitiveSum(h.field, 0)
  elif mode == 1:
    for i in validIndices(h.rows.validity.bits, h.rows.validity.shift, h.rows.length):
      result = result xor int(h.field.unsafeReadAt(i))
  else:
    var i = 0'u
    for valid in bitmapValidity(h.rows.validity.bits, h.rows.validity.shift, h.rows.length):
      let v = if valid: some(h.field.unsafeReadAt(cast[int](i))) else: none(int32)
      result = result xor int(v.get(0'i32))
      inc i

proc dictionarySum(source: DictionaryReadHeader[int32], mode: static[int]): int =
  let h = source
  when mode == 0:
    result = primitiveSum(h.keys, 0)
  elif mode == 1:
    for i in validIndices(h):
      result = result xor int(h.keys.unsafeReadAt(i))
  else:
    var i = 0'u
    for valid in bitmapValidity(h.keys.validity.bits, h.keys.validity.shift, h.keys.length):
      var v = none(int32)
      if valid:
        let key = h.keys.unsafeReadAt(cast[int](i))
        if h.dictValidity.bits == nil or getBit(h.dictValidity.bits,
            cast[int](uint(h.dictValidity.shift) + uint(key))):
          v = some(key)
      result = result xor int(v.get(0'i32))
      inc i

proc runSum(h: RunEndReadHeader[int32], mode: static[int]): int =
  when mode == 1:
    for (i, run) in validRuns(h):
      result = result xor run
  elif mode == 0:
    for (i, run) in runs(h):
      result = result xor run
  else:
    for (i, v) in optionalRuns(h):
      result = result xor v.get(0)

template unionValue(h: UnionHeaders, i: int): int =
  block:
    let off = h.rows.unsafeValueOffset(i)
    if h.rows.unsafeTypeId(i) == 0: int(h.first.unsafeReadAt(off))
    else: int(h.second.unsafeReadAt(off))

proc unionSum(h: UnionHeaders, mode: static[int]): int =
  for i in 0 ..< h.rows.length:
    when mode == 0:
      result = result xor unionValue(h, i)
    elif mode == 1:
      if not h.rows.unsafeIsNull(i): result = result xor unionValue(h, i)
    else:
      let v = if h.rows.unsafeIsNull(i): none(int) else: some(unionValue(h, i))
      result = result xor v.get(0)

proc resolveStruct(a: StructArray): StructHeaders =
  (a.readHeader, a.fieldHeader(0, int32))

proc resolveUnion(a: UnionArray): UnionHeaders =
  (a.readHeader, a.child(0).readHeader(int32), a.child(1).readHeader(int64))

template readModes(layout: string, density: int, prepare, resolve: untyped,
                   H: typedesc, sum: untyped) =
  bench(layout & " — raw [" & $density & "%]", sizes(), prepare,
        (proc(h: H) = keep sum(h, 0)), resolve)
  bench(layout & " — checked [" & $density & "%]", sizes(), prepare,
        (proc(h: H) = keep sum(h, 1)), resolve)
  bench(layout & " — optional [" & $density & "%]", sizes(), prepare,
        (proc(h: H) = keep sum(h, 2)), resolve)

template primitiveCase(T: typedesc, layout: string) =
  block:
    for sourceDensity in densities:
      let density = int(sourceDensity)
      let prep = proc(n: int): PrimitiveArray[T] =
        var vals = newSeq[T](n)
        let validity = validityFor(n, density)
        for i in 0 ..< n:
          if validity[i]:
            when T is bool: vals[i] = (i mod 2) == 0
            elif T is distinct: vals[i] = T(distinctBase(T)(intValue(i)))
            else: vals[i] = T(intValue(i))
        newPrimitiveArray[T](vals, validity)
      let resolve = proc(a: PrimitiveArray[T]): PrimitiveReadHeader[T] = a.readHeader
      readModes(layout, density, prep, resolve, PrimitiveReadHeader[T], primitiveSum)

template varBinaryCase(V: typedesc, O: typedesc, layout: string) =
  block:
    for sourceDensity in densities:
      let density = int(sourceDensity)
      let prep = proc(n: int): VarBinaryArray[V, O] =
        var vals = newSeq[V](n)
        for i in 0 ..< n:
          when V is string: vals[i] = "v" & $i
          else: vals[i] = cast[seq[byte]]("v" & $i)
        newVarBinaryArray[V, O](vals, validityFor(n, density))
      let resolve = proc(a: VarBinaryArray[V, O]): VarBinaryReadHeader[O] = a.readHeader
      readModes(layout, density, prep, resolve, VarBinaryReadHeader[O], binarySum)

proc fixedBinaryCase() =
  for sourceDensity in densities:
    let density = int(sourceDensity)
    let prep = proc(n: int): FixedSizeBinaryArray =
      var vals = newSeq[seq[byte]](n)
      let validity = validityFor(n, density)
      for i in 0 ..< n:
        vals[i] = newSeq[byte](fixedBinaryWidth)
        if validity[i]:
          for j in 0 ..< fixedBinaryWidth:
            vals[i][j] = byte((i + j) mod byteModulus)
      newFixedSizeBinaryArray(vals, fixedBinaryWidth, validity)
    let resolve = proc(a: FixedSizeBinaryArray): FixedSizeBinaryReadHeader = a.readHeader
    readModes("FixedSizeBinaryArray", density, prep, resolve,
              FixedSizeBinaryReadHeader, fixedBinarySum)

template decimalCase(T: typedesc, precision: int, layout: string) =
  block:
    for sourceDensity in densities:
      let density = int(sourceDensity)
      let prep = proc(n: int): DecimalArray[T] =
        var vals = newSeq[T](n)
        let validity = validityFor(n, density)
        for i in 0 ..< n:
          if validity[i]:
            when T is Int128: vals[i] = toInt128(intValue(i) * unscaledFactor)
            else: vals[i] = T(intValue(i) * unscaledFactor)
        newDecimalArray[T](vals, precision, decimalScale, validity)
      let resolve = proc(a: DecimalArray[T]): PrimitiveReadHeader[T] = a.readHeader
      readModes(layout, density, prep, resolve, PrimitiveReadHeader[T], decimalSum)

proc nestedCases() =
  for sourceDensity in densities:
    let density = int(sourceDensity)
    block:
      let prep = proc(n: int): ListArray =
        var child: seq[int32]
        var offsets = newSeq[int](n + 1)
        let validity = validityFor(n, density)
        for i in 0 ..< n:
          if validity[i]:
            child.add int32(intValue(i))
            child.add int32(intValue(i) + 1)
          offsets[i + 1] = child.len
        newListArray(newPrimitiveArray[int32](child).toArray, offsets, validity)
      let resolve = proc(a: ListArray): ListReadHeader[int32] = a.readHeader(int32)
      readModes("ListArray", density, prep, resolve, ListReadHeader[int32], listSum)
    block:
      let prep = proc(n: int): StructArray =
        var vals = newSeq[int32](n)
        for i in 0 ..< n: vals[i] = int32(intValue(i))
        newStructArray(@[newPrimitiveArray[int32](vals).toArray], validityFor(n, density))
      readModes("StructArray", density, prep, resolveStruct, StructHeaders, structSum)
    block:
      let prep = proc(n: int): MapArray =
        var keys, items: seq[int32]
        var offsets = newSeq[int](n + 1)
        let validity = validityFor(n, density)
        for i in 0 ..< n:
          if validity[i]:
            keys.add int32(intValue(i))
            items.add int32(intValue(i) + 1)
          offsets[i + 1] = keys.len
        newMapArray(newPrimitiveArray[int32](keys).toArray,
                    newPrimitiveArray[int32](items).toArray, offsets, validity)
      let resolve = proc(a: MapArray): ListReadHeader[int32] = a.readHeader
      readModes("MapArray", density, prep, resolve, ListReadHeader[int32], listSum)
    block:
      let prep = proc(n: int): DictionaryArray[int32] =
        var keys = newSeq[int32](n)
        var values = newSeq[int32](dictionaryLen)
        let validity = validityFor(n, density)
        for i in 0 ..< n:
          if validity[i]: keys[i] = int32(intValue(i))
        for i in 0 ..< values.len: values[i] = int32(i)
        newDictionaryArray[int32](keys, newPrimitiveArray[int32](values).toArray, validity)
      let resolve = proc(a: DictionaryArray[int32]): DictionaryReadHeader[int32] = a.readHeader
      readModes("DictionaryArray", density, prep, resolve,
                DictionaryReadHeader[int32], dictionarySum)
    block:
      let prep = proc(n: int): RunEndEncodedArray =
        var ends = newSeq[int32](n)
        var vals = newSeq[int32](n)
        let validity = validityFor(n, density)
        for i in 0 ..< n:
          ends[i] = int32(i + 1)
          if validity[i]: vals[i] = int32(intValue(i))
        newRunEndEncodedArray(newPrimitiveArray[int32](ends).toArray,
          newPrimitiveArray[int32](vals, validity).toArray, n, nullable = true)
      let resolve = proc(a: RunEndEncodedArray): RunEndReadHeader[int32] = a.readHeader(int32)
      readModes("RunEndEncodedArray", density, prep, resolve, RunEndReadHeader[int32], runSum)
    block:
      let prep = proc(n: int): UnionArray =
        var first = newSeq[int32](n)
        var second = newSeq[int64](n)
        var ids = newSeq[int8](n)
        let validity = validityFor(n, density)
        for i in 0 ..< n:
          ids[i] = int8(i mod 2)
          if validity[i]:
            first[i] = int32(intValue(i))
            second[i] = intValue(i)
        newSparseUnionArray(@[newPrimitiveArray[int32](first, validity).toArray,
          newPrimitiveArray[int64](second, validity).toArray], ids, nullable = true)
      readModes("SparseUnionArray", density, prep, resolveUnion, UnionHeaders, unionSum)
    block:
      let prep = proc(n: int): UnionArray =
        var first = newSeq[int32]((n + 1) div 2)
        var second = newSeq[int64](n div 2)
        var validFirst = newSeq[bool](first.len)
        var validSecond = newSeq[bool](second.len)
        var ids = newSeq[int8](n)
        var offsets = newSeq[int32](n)
        for i in 0 ..< n:
          ids[i] = int8(i mod 2)
          offsets[i] = int32(i div 2)
          let valid = not isNullAt(i, density)
          if ids[i] == 0:
            validFirst[i div 2] = valid
            if valid: first[i div 2] = int32(intValue(i))
          else:
            validSecond[i div 2] = valid
            if valid: second[i div 2] = intValue(i)
        newDenseUnionArray(@[newPrimitiveArray[int32](first, validFirst).toArray,
          newPrimitiveArray[int64](second, validSecond).toArray], ids, offsets, nullable = true)
      readModes("DenseUnionArray", density, prep, resolveUnion, UnionHeaders, unionSum)

proc verifyMode3() =
  const n = 16
  const density = 50
  var vals = newSeq[int32](n)
  for i in 0 ..< n: vals[i] = int32(intValue(i))
  let a = newPrimitiveArray[int32](vals, validityFor(n, density))
  var nulls = 0
  for i in 0 ..< n:
    let v = if a.isNull(i): none(int32) else: some(a.value(i))
    if v.isNone:
      inc nulls
      echo "null"
    else:
      echo v.get
  stderr.writeLine "nulls=" & $nulls
  quit(if nulls == n * density div densityModulus: 0 else: 1)

proc verifyReductions() =
  # Narrow accumulators must preserve sign extension, including empty inputs.
  for values in [@[low(int32)], @[-1'i32, 7'i32, low(int32)],
                 newSeq[int32](0)]:
    var expected = 0
    for value in values:
      expected = expected xor int(value)
    let a = newPrimitiveArray(values)
    doAssert primitiveSum(a.readHeader, 0) == expected
    var dates = newSeq[DateDays](values.len)
    for i, value in values:
      dates[i] = DateDays(value)
    let d = newPrimitiveArray(dates)
    doAssert primitiveSum(d.readHeader, 0) == expected
  for length in 0 .. 9:
    var values = newSeq[bool](length)
    var valid = newSeq[bool](length)
    var expected, nullableExpected: int
    for i in 0 ..< length:
      values[i] = (i mod 3) == 0
      valid[i] = (i mod 4) != 2
      expected = expected xor int(values[i])
      if valid[i]:
        nullableExpected = nullableExpected xor int(values[i])
    let a = newPrimitiveArray(values)
    let b = newPrimitiveArray(values, valid)
    doAssert primitiveSum(a.readHeader, 2) == expected
    doAssert primitiveSum(b.readHeader, 2) == nullableExpected

proc main() =
  for p in commandLineParams():
    if p == "--verify": verifyMode3()
    if p == "--verify-cases": verifyReductions()
  setup("Cross-implementation read-only comparison (saezh)")
  primitiveCase(int32, "Int32Array")
  primitiveCase(int64, "Int64Array")
  primitiveCase(float64, "Float64Array")
  primitiveCase(bool, "BooleanArray")
  primitiveCase(DateDays, "Date32Array")
  primitiveCase(TimestampMicroseconds, "TimestampArray")
  varBinaryCase(string, int32, "StringArray")
  varBinaryCase(string, int64, "LargeStringArray")
  varBinaryCase(seq[byte], int32, "BinaryArray")
  fixedBinaryCase()
  decimalCase(int32, decimal32Precision, "Decimal32Array")
  decimalCase(int64, decimal64Precision, "Decimal64Array")
  decimalCase(Int128, decimal64Precision, "Decimal128Array")
  nestedCases()
  finish()

when isMainModule:
  main()
