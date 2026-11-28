## Build typed arrays (and record-like structures) from Nim containers.

import std/[options, tables]
import saezh/[types, core, value, layouts, float16, bigint]
import saezh/array as arrayApi

proc buildPrimitive[T: PrimitiveType](values: openArray[T], name: string): auto =
  newPrimitiveArray[T](values, name = name)

proc buildOption[U](values: openArray[Option[U]], name: string): auto =
  var unwrapped = newSeq[U](values.len)
  for i, v in values:
    when U is string:
      unwrapped[i] = if v.isSome: v.get else: ""
    elif U is seq[byte]:
      unwrapped[i] = if v.isSome: v.get else: @[]
    else:
      unwrapped[i] = if v.isSome: v.get else: default(U)
  when U is PrimitiveType:
    var opts = newSeq[Option[U]](values.len)
    for i, v in values:
      opts[i] = v
    newPrimitiveArray[U](opts, name = name)
  elif U is string:
    newStringArray(values, name = name)
  elif U is seq[byte]:
    newBinaryArray(values, name = name)
  elif U is Decimal:
    newDecimalArray[U.value.type](newSeq[U.value.type](values.len), 38, 0)
  else:
    newNullArray(values.len, name = name)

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
    const width = sizeof(T.value)
    const precision = when width == 4: 9 elif width == 8: 18 elif width == 16: 38 else: 76
    var scale = if values.len > 0: values[0].scale else: 0
    var raw = newSeq[T.value](values.len)
    for i, v in values:
      raw[i] = v.value
    newDecimalArray[T.value](raw, precision, scale, name = name)
  elif T is Option:
    buildOption(values, name)
  elif T is seq:
    var childVals: seq[typeof(values[0][0])]
    var sizes: seq[int]
    for row in values:
      sizes.add row.len
      for v in row:
        childVals.add v
    var child = build(childVals, "item")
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
      var child = build(flat, "item")
      newFixedSizeListArray(child.toArray, values[0].len, name = name)
  elif T is tuple or T is object:
    var fields: seq[Array]
    for fieldName, firstVal in fieldPairs(values[0]):
      var colVals: seq[typeof(firstVal)]
      for v in values:
        for fn2, fv2 in fieldPairs(v):
          when fn2 == fieldName:
            colVals.add fv2
      var tmpl = build(colVals, fieldName)
      var col = tmpl.toArray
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
