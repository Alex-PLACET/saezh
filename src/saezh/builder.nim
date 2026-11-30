## Build typed arrays (and record-like structures) from Nim containers.

import std/[options]
import saezh/[types, core, layouts, bigint]
import saezh/array as arrayApi

proc buildOption[U](values: openArray[Option[U]], name: string): auto =
  when U is PrimitiveType:
    newPrimitiveArray[U](values, name = name)
  elif U is int:
    var converted = newSeq[Option[int64]](values.len)
    for i, v in values:
      if v.isSome:
        converted[i] = some(int64(v.get))
    newPrimitiveArray[int64](converted, name = name)
  elif U is uint:
    var converted = newSeq[Option[uint64]](values.len)
    for i, v in values:
      if v.isSome:
        converted[i] = some(uint64(v.get))
    newPrimitiveArray[uint64](converted, name = name)
  elif U is string:
    newStringArray(values, name = name)
  elif U is seq[byte]:
    newBinaryArray(values, name = name)
  elif U is Decimal:
    type Unscaled = typeof(default(U).value)
    var raw = newSeq[Option[Unscaled]](values.len)
    var scale = 0
    var haveScale = false
    for i, v in values:
      if v.isSome:
        raw[i] = some(v.get.value)
        if not haveScale:
          scale = v.get.scale
          haveScale = true
    newDecimalArray[Unscaled](raw, decimalPrecision(Unscaled), scale,
                              name = name)
  else:
    {.error: "build: unsupported element type Option[" & $U & "]".}

proc build*[T](values: openArray[T], name = ""): auto =
  ## Build an array from a Nim container, inferring the Arrow type.
  ##
  ## `int` becomes `int64`, `uint` becomes `uint64`, `seq` becomes a list,
  ## `tuple`/`object` becomes a struct, and `Option` marks nulls. Unsupported
  ## element types are a compile-time error.
  when T is PrimitiveType:
    newPrimitiveArray[T](values, name = name)
  elif T is int:
    var converted = newSeq[int64](values.len)
    for i, v in values:
      converted[i] = int64(v)
    newPrimitiveArray[int64](converted, name = name)
  elif T is uint:
    var converted = newSeq[uint64](values.len)
    for i, v in values:
      converted[i] = uint64(v)
    newPrimitiveArray[uint64](converted, name = name)
  elif T is string:
    newStringArray(values, name = name)
  elif T is seq[byte]:
    newBinaryArray(values, name = name)
  elif T is Decimal:
    type Unscaled = typeof(default(T).value)
    const precision = decimalPrecision(Unscaled)
    let scale = if values.len > 0: values[0].scale else: 0
    var raw = newSeq[Unscaled](values.len)
    for i, v in values:
      raw[i] = v.value
    newDecimalArray[Unscaled](raw, precision, scale, name = name)
  elif T is Option:
    buildOption(values, name)
  elif T is seq:
    var childVals: seq[typeof(values[0][0])]
    var sizes: seq[int]
    for row in values:
      sizes.add row.len
      for v in row:
        childVals.add v
    let child = build(childVals, "item")
    newListArray(child.toArray, offsetsFromSizes(sizes), name = name)
  elif T is array[0..0, byte] or T is array:
    when typeof(values[0][0]) is byte:
      var rows = newSeq[seq[byte]](values.len)
      for i, v in values:
        var b = newSeq[byte](v.len)
        for j, x in v:
          b[j] = x
        rows[i] = b
      newFixedSizeBinaryArray(rows, values[0].len, name = name)
    else:
      var flat: seq[typeof(values[0][0])]
      for v in values:
        for x in v:
          flat.add x
      let child = build(flat, "item")
      newFixedSizeListArray(child.toArray, values[0].len, name = name)
  elif T is tuple or T is object:
    var fields: seq[Array]
    for fieldName, firstVal in fieldPairs(values[0]):
      var colVals: seq[typeof(firstVal)]
      for v in values:
        for fn2, fv2 in fieldPairs(v):
          when fn2 == fieldName:  # LCOV_EXCL_LINE gcov folds the field-name compare into the next line
            colVals.add fv2
      var col = build(colVals, fieldName).toArray
      col.name = fieldName
      fields.add col
    newStructArray(fields, name = name)
  else:
    {.error: "build: unsupported element type " & $T.}

proc buildDictionary*[T, K](values: openArray[T],
                            _: typedesc[K]): DictionaryArray[K] =
  ## Build `values` then dictionary-encode them with key type `K`.
  ##
  ## `K` must be a `DictKey`; otherwise it is a compile-time error.
  when K isnot DictKey:
    {.error: "buildDictionary: key type must be a DictKey".}
  let built = build(values)
  dictionaryEncode(built.toArray, K)

proc buildRunEndEncoded*[T, R: int16 | int32 | int64](values: openArray[T],
    _: typedesc[R]): RunEndEncodedArray =
  ## Build `values` then run-end encode them with run-end type `R`.
  let built = build(values)
  runEndEncode(built.toArray, R)
