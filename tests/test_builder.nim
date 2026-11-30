## `build` type inference from Nim containers plus the dictionary and
## run-end encoders.

import std/[unittest, options, tables, sequtils, formatfloat]
import saezh
import ./helpers

suite "builder":
  ltest "primitive-ish scalars":
    let ints = build(@[1, 2, 3])
    check ints is PrimitiveArray[int64]
    check $ints == "[1, 2, 3]"
    let uints = build(@[1'u, 2'u])
    check uints is PrimitiveArray[uint64]
    let f32s = build(@[1.5'f32, 2.5'f32])
    check f32s is PrimitiveArray[float32]
    let strs = build(@["a", "bb"])
    check strs is StringArray
    check $strs == "[a, bb]"
    let bins = build(@[@[byte 1, 2], @[byte 3]])
    check bins is BinaryArray
    check $bins == "[0102, 03]"

  ltest "optionals":
    let a = build(@[some(1'i32), none(int32)])
    check a is PrimitiveArray[int32]
    check a.len == 2
    check a.isNull(1)
    let b = build(@[some("x"), none(string)])
    check b is StringArray
    check b.isNull(1)
    let c = build(newSeq[Option[int64]]())
    check c.len == 0

  ltest "decimal build":
    let d = build(@[Decimal[int32](value: 123'i32, scale: 2),
                     Decimal[int32](value: 456'i32, scale: 2)])
    check d is DecimalArray[int32]
    check d.scale == 2
    check $d == "[1.23, 4.56]"
    let empty = build(newSeq[Decimal[int64]]())
    check empty.scale == 0

  ltest "nested sequences":
    let a = build(@[@[1'i32, 2], @[], @[3]])
    check a is ListArray
    check a.len == 3
    check $a == "[[1, 2], [], [3]]"
    let b = build(@[@[some(1'i32), none(int32)], @[some(3'i32)]])
    check b is ListArray
    check b.len == 2
    check $b == "[[1, null], [3]]"

  ltest "fixed-size arrays":
    let a = build(@[[byte 1, 2], [byte 3, 4]])
    check a is FixedSizeBinaryArray
    check a.byteWidth == 2
    let b = build(@[[1.5'f32, 2.5'f32], [3.5'f32, 4.5'f32]])
    check b is ListArray
    check b.dataType.kind == dtFixedSizeList
    check b.listSize == 2

  ltest "tuples become structs":
    let a = build(@[(x: 1'i32, y: "a"), (x: 2'i32, y: "b")])
    check a is StructArray
    check a.fieldNames == @["x", "y"]
    check $a == "[{x: 1, y: a}, {x: 2, y: b}]"

  ltest "dictionary and run-end builders":
    let vals = @["a", "b", "a"]
    let d = buildDictionary(vals, int16)
    check d is DictionaryArray[int16]
    check d.len == 3
    check d.dictionary.len == 2
    let v2 = @[1'i32, 1, 2, 2]
    let r = buildRunEndEncoded(v2, int16)
    check r is RunEndEncodedArray
    check r.numRuns == 2
    check $r == "[1, 1, 2, 2]"

  ltest "optional decimal keeps values, nulls, name and scale":
    let d = build(@[some(Decimal[int64](value: 12345'i64, scale: 2)),
                    none(Decimal[int64])], name = "d")
    check d is DecimalArray[int64]
    check d.len == 2
    check d.name == "d"
    check d.isNull(1)
    check $d[0].get == "123.45"
    check d.precision == 18
    check d.scale == 2

  ltest "optional int and uint widen to int64 and uint64":
    let a = build(@[some(1), none(int)])
    check a is PrimitiveArray[int64]
    check a.len == 2
    check a[0] == some(1'i64)
    check a.isNull(1)
    let b = build(@[some(1'u), none(uint)])
    check b is PrimitiveArray[uint64]
    check b[0] == some(1'u64)
    check b.isNull(1)

  ltest "empty input":
    let a = build(newSeq[int]())
    check a.len == 0
    check a is PrimitiveArray[int64]
