## Payload coercion policies: integer ranges, float/binary interchange,
## decimal rescaling and the erased-API edge paths.

import std/[unittest, strutils, options]
import saezh
import saezh/float16 as f16
import ./helpers
import saezh/c_stream

proc writeInto(dt: DataType, v: Value): Value =
  ## Writes `v` into a single-element array of `dt` and reads it back.
  var tmpl = newEmptyArray(dt)
  var arr = fromValues(tmpl, [v])
  result = valueAt(arr, 0)

suite "Value payload coercion":
  ltest "integer to integer with range checks":
    check writeInto(dataType(dtInt8), toValue(5'i64)).intVal == 5
    check writeInto(dataType(dtInt8), toValue(5'u8)).intVal == 5
    expect ValueError:
      discard writeInto(dataType(dtInt8), toValue(200'i64))
    expect ValueError:
      discard writeInto(dataType(dtInt8), toValue(200'u64))
    check writeInto(dataType(dtUInt8), toValue(200'i64)).uintVal == 200'u64
    expect ValueError:
      discard writeInto(dataType(dtUInt8), toValue(-1'i64))
    check writeInto(dataType(dtInt16), toValue(300'i64)).intVal == 300
    check writeInto(dataType(dtUInt16), toValue(300'u16)).uintVal == 300'u64
    expect ValueError:
      discard writeInto(dataType(dtUInt16), toValue(70000'i64))
    check writeInto(dataType(dtInt32), toValue(70000'i64)).intVal == 70000
    check writeInto(dataType(dtUInt32), toValue(70000'i64)).uintVal == 70000'u64
    expect ValueError:
      discard writeInto(dataType(dtUInt32), toValue(-5'i64))
    check writeInto(dataType(dtInt64), toValue(9'u64)).intVal == 9
    expect ValueError:
      discard writeInto(dataType(dtInt64), toValue(high(uint64)))
    check writeInto(dataType(dtUInt64), toValue(9'i64)).uintVal == 9'u64
    expect ValueError:
      discard writeInto(dataType(dtUInt64), toValue(-1'i64))
    # temporal integer payloads accept plain integers
    check writeInto(dataType(dtTimeNanoseconds), toValue(42'i64)).intVal == 42
    check writeInto(dataType(dtIntervalMonths), toValue(-3'i32)).intVal == -3

  ltest "integral floats are accepted, fractional ones rejected":
    check writeInto(dataType(dtInt32), toValue(7.0'f64)).intVal == 7
    check writeInto(dataType(dtUInt8), toValue(200.0'f64)).uintVal == 200
    expect ValueError:
      discard writeInto(dataType(dtInt32), toValue(1.5'f64))
    expect ValueError:
      discard writeInto(dataType(dtUInt8), toValue(300.0'f64))
    expect ValueError:
      discard writeInto(dataType(dtInt32), toValue(-1.0e300))

  ltest "float payloads interchange":
    check writeInto(dataType(dtFloat64), toValue(1.5'f32)).floatVal == 1.5
    check writeInto(dataType(dtFloat32), toValue(1.5'f64)).floatVal == 1.5
    check writeInto(dataType(dtFloat16), toValue(f16.toFloat16(
        2.0'f32))).floatVal == 2.0

  ltest "binary payloads interchange":
    check writeInto(dataType(dtString), toValue(@[byte 0x61])).bytesVal == "a"
    check writeInto(dataType(dtBinary), toValue("a")).bytesVal == "a"
    check writeInto(dataType(dtStringView), toValue("a")).bytesVal == "a"
    check writeInto(dataType(dtLargeBinary), toValue(@[byte 0x61])).bytesVal == "a"

  ltest "fixed-size binary enforces width":
    var dt = dataType(dtFixedSizeBinary)
    dt.byteWidth = 2
    check writeInto(dt, toValue(@[byte 1, 2])).bytesVal.len == 2
    expect ValueError:
      discard writeInto(dt, toValue(@[byte 1]))

  ltest "decimal rescaling on write":
    var dt = parseFormat("d:38,3")
    let v = writeInto(dt, toValue(Decimal[int32](value: 5'i32, scale: 1)))
    check v.decVal == toInt256(500)
    check v.decScale == 3
    var dt2 = parseFormat("d:38,2")
    let v2 = writeInto(dt2, toValue(Decimal[int32](value: 12345'i32, scale: 4)))
    check v2.decVal == toInt256(123)

  ltest "incompatible payloads raise":
    expect ValueError:
      discard writeInto(dataType(dtInt32), toValue("x"))
    expect ValueError:
      discard writeInto(dataType(dtString), toValue(1'i32))
    expect ValueError:
      discard writeInto(dataType(dtBool), toValue(1'i32))
    expect ValueError:
      discard writeInto(dataType(dtStruct), toValue(1'i32))

  ltest "null writes and reads back as null":
    for dt in [dataType(dtInt32), dataType(dtString), dataType(dtFloat64),
               parseFormat("w:4"), dataType(dtDecimal128)]:
      let v = writeInto(dt, nullValue())
      check v.kind == dtNull

  ltest "union type-id writes":
    var c1 = newPrimitiveArray[int32]([1'i32]).toArray
    var c2 = newStringArray(@["a"]).toArray
    var u = newSparseUnionArray(@[c1, c2], [int8 0], [int8 0, 1])
    u.add(1'i8, toValue("b"))
    check $u[1] == "b"
    expect ValueError:
      u.add(7'i8, toValue("c"))
    var d = newDenseUnionArray(@[c1, c2], [int8 5], [int32 0], [int8 5, 7])
    d.add(7'i8, toValue("z"))
    check $d[1] == "z"

  ltest "sparse union add with null and every member":
    var c1 = newPrimitiveArray[int32]([1'i32]).toArray
    var c2 = newStringArray(@["a"]).toArray
    var u = newSparseUnionArray(@[c1, c2], [int8 0])
    u.add(nullValue())
    check u.isNull(1)
    u.add(toValue(3'i32))
    check $u[2] == "3"
    check u.child(1).len == 3

  ltest "array-level value access for every kind":
    var kinds: seq[Array]
    kinds.add newNullArray(1).toArray
    kinds.add newPrimitiveArray[bool]([true]).toArray
    kinds.add newPrimitiveArray[int8]([1'i8]).toArray
    kinds.add newPrimitiveArray[uint16]([1'u16]).toArray
    kinds.add newPrimitiveArray[float32]([1.0'f32]).toArray
    kinds.add newPrimitiveArray[f16.Float16]([f16.toFloat16(1.0'f32)]).toArray
    kinds.add newStringArray(@["a"]).toArray
    kinds.add newLargeStringArray(@["a"]).toArray
    kinds.add newBinaryArray(@[@[byte 1]]).toArray
    kinds.add newStringViewArray(@["a"]).toArray
    kinds.add newBinaryViewArray(@[@[byte 1]]).toArray
    kinds.add newFixedSizeBinaryArray(@[@[byte 1]], 1).toArray
    kinds.add newDecimalArray[int64]([1'i64], 18, 2).toArray
    kinds.add newPrimitiveArray[DateDays]([DateDays(5)]).toArray
    kinds.add newPrimitiveArray[DurationNanoseconds]([DurationNanoseconds(5)]).toArray
    kinds.add newPrimitiveArray[IntervalMonths]([IntervalMonths(5)]).toArray
    kinds.add newPrimitiveArray[DaysTimeInterval]([DaysTimeInterval(
        days: 1)]).toArray
    kinds.add newPrimitiveArray[MonthDayNanoInterval]([MonthDayNanoInterval(
        months: 1)]).toArray
    for a in kinds:
      let v = valueAt(a, 0)
      check v.kind != dtDenseUnion
      check isNullAt(a, 0) == (v.kind == dtNull)
      discard $v

suite "Array API edge paths":
  ltest "insert and add of empty and non-empty arrays":
    var a = newPrimitiveArray[int32]([1'i32]).toArray
    var empty: Array = newPrimitiveArray[int32](newSeq[int32]()).toArray
    a.add(empty)
    a.insert(empty, 0)
    check a.len == 1
    var other = newPrimitiveArray[int32]([2'i32, 3]).toArray
    a.insert(other, 0)
    check $a == "[2, 3, 1]"
    var vals: seq[Value] = @[]
    a.add(vals)
    check a.len == 3
    a.add(@[toValue(4'i32), toValue(5'i32)])
    check a.len == 5

  ltest "delete slice edge cases":
    var a = newPrimitiveArray[int32]([1'i32, 2, 3]).toArray
    a.delete(3 .. 1) # empty slice (b < a): count <= 0
    check a.len == 3
    expect IndexDefect:
      a.delete(0 .. 5)
    expect IndexDefect:
      a.delete(5)

  ltest "setLen negative and fill":
    var a = newPrimitiveArray[int32]([1'i32]).toArray
    expect ValueError:
      a.setLen(-1)
    a.setLen(3, toValue(7'i32))
    check $a == "[1, 7, 7]"
    var n = newNullArray(2).toArray
    n.setLen(4)
    check n.len == 4

  ltest "sliceInPlace guards and empty kinds":
    var a = newPrimitiveArray[int32]([1'i32, 2, 3]).toArray
    expect IndexDefect:
      a.sliceInPlace(-1, 2)
    expect IndexDefect:
      a.sliceInPlace(2, 1)
    expect IndexDefect:
      a.sliceInPlace(0, 5)
    a.sliceInPlace(1, 3)
    check a.len == 2
    # unions and REE report nullCount 0 when sliced
    var c1 = newPrimitiveArray[int32]([1'i32, 2]).toArray
    var u = newSparseUnionArray(@[c1], [int8 0, 0]).toArray
    u.sliceInPlace(0, 1)
    check u.nullCount == 0
    var ree = runEndEncode(newPrimitiveArray[int32]([1'i32, 1]).toArray,
                           int16).toArray
    ree.sliceInPlace(0, 1)
    check ree.nullCount == 0
    var nul = newNullArray(4).toArray
    nul.sliceInPlace(1, 3)
    check nul.nullCount == 2

  ltest "Array indexing and iteration":
    var a = newPrimitiveArray[int32]([1'i32, 2, 3]).toArray
    check $a[^1] == "3"
    check a.isNull(0) == false
    var seen: seq[string]
    for i, v in a.pairs:
      seen.add $i & "=" & $v
    check seen == @["0=1", "1=2", "2=3"]

  ltest "nested kind value writes through the erased API":
    var child = newPrimitiveArray[int32]([1'i32]).toArray
    var l = newListArray(child, [0, 1]).toArray
    l.add(listValue(@[toValue(9'i32)]))
    check $l == "[[1], [9]]"
    l[0] = listValue(@[toValue(8'i32), toValue(7'i32)])
    check $l[0] == "[8, 7]"
    l.insert(listValue(@[]), 1)
    check l.len == 3
    l.delete(1)
    check l.len == 2
    l.setLen(4)
    check l.isNull(3)

    var f = newPrimitiveArray[int32]([1'i32]).toArray
    f.name = "x"
    var s = newStructArray(@[f]).toArray
    s.add(structValue(@["x"], @[toValue(5'i32)]))
    check $s == "[{x: 1}, {x: 5}]"
    s.setLen(1)
    check s.len == 1

    var m = newMapArray(newStringArray(@["a"]).toArray,
                        newPrimitiveArray[int32]([1'i32]).toArray,
                        [0, 1]).toArray
    m.add(mapValue(@[toValue("b")], @[toValue(2'i32)]))
    check m.len == 2
    m.setLen(1)
    check m.len == 1

    var re = runEndEncode(newPrimitiveArray[int32]([1'i32, 1]).toArray,
                          int16).toArray
    re.add(toValue(2'i32))
    check re.len == 3
    re.setLen(1)
    check re.len == 1

    var d = newDictionaryArray[int32]([0'i32],
      newStringArray(@["v"]).toArray).toArray
    d.add(toValue("v"))
    check d.len == 2
    d.setLen(1)
    check d.len == 1

  ltest "stream error paths":
    var schema = newPrimitiveArray[int32]([1'i32]).toArray
    var stream = exportArrowStream(schema, @[])
    var reader = importArrowStream(stream)
    check reader.schema().len == 0
    check reader.next().isNone
    var invalid: ArrowArrayStream
    expect ValueError:
      discard importArrowStream(invalid)

suite "Fixed-width and encoded internals":
  ltest "bool payload range and coercion":
    check writeInto(dataType(dtBool), toValue(true)).boolVal
    expect ValueError:
      discard writeInto(dataType(dtBool), toValue(1'i32))
    var a = newPrimitiveArray[bool]([true, false]).toArray
    check $a == "[true, false]"
    a.add(toValue(false))
    check a.len == 3

  ltest "run-end rebuilds on every mutation":
    var re = runEndEncode(newPrimitiveArray[int32](
      [1'i32, 1, 1, 2, 2]).toArray, int16).toArray
    check re.len == 5
    re.insert(toValue(9'i32), 2)
    check re.len == 6
    check re[2] == toValue(9'i32)
    re.delete(2)
    check re.len == 5
    re.delete(0 .. 1)
    check re.len == 3
    re.add(toValue(2'i32))
    check re.len == 4
    re[0] = toValue(7'i32)
    check re[0] == toValue(7'i32)
    check re.nullCount == 0

  ltest "run-end type validation and overflow":
    expect ValueError:
      discard newRunEndEncodedArray(
        newPrimitiveArray[float32]([1.0'f32]).toArray,
        newPrimitiveArray[int32]([1'i32]).toArray)
    var reEnds = newPrimitiveArray[int16]([int16 30, 32]).toArray
    var vals = fromValues(newPrimitiveArray[int32](newSeq[int32]()).toArray,
                          @[toValue(1'i32), toValue(2'i32)])
    var ok = newRunEndEncodedArray(reEnds, vals, length = 31)
    check ok.len == 31
    expect ValueError:
      discard newRunEndEncodedArray(reEnds, vals, length = 33)
    var re = runEndEncode(newPrimitiveArray[int16](
      [1'i16, 2]).toArray, int32).toArray
    check re.len == 2

  ltest "dictionary compaction and key widths":
    var d = newDictionaryArray[int8]([0'i8, 1'i8, 2'i8],
      newStringArray(@["a", "b", "c"]).toArray).toArray
    d.delete(1)
    check $d == "[a, c]"
    check d.dictionary.len == 2
    d[0] = toValue("c")
    check d.dictionary.len == 1
    var u = newDictionaryArray[uint64]([0'u64],
      newPrimitiveArray[int32]([5'i32]).toArray).toArray
    check u.isDictionary
    # Compact an array with no nulls and one referenced entry.
    var e = newDictionaryArray[int32]([0'i32],
      newStringArray(@["x", "y"]).toArray).toArray
    var copy = e
    copy.delete(0)
    check copy.len == 0

  ltest "list view and fixed-size list through the erased API":
    var child = newPrimitiveArray[int32]([1'i32, 2, 3]).toArray
    var lv = newListViewArray(child, [0, 1], [2, 1]).toArray
    check $lv == "[[1, 2], [2]]"
    lv.add(listValue(@[toValue(9'i32)]))
    check lv.len == 3
    var fl = newFixedSizeListArray(
      newPrimitiveArray[int32]([1'i32, 2, 3, 4]).toArray, 2).toArray
    check fl.len == 2
    fl.setLen(1)
    check fl.len == 1
    expect ValueError:
      discard newFixedSizeListArray(
        newPrimitiveArray[int32]([1'i32]).toArray, 2)

  ltest "fixed-size binary payload writes":
    var f = newFixedSizeBinaryArray(@[@[byte 1, 2], @[byte 3, 4]], 2).toArray
    f[0] = toValue(@[byte 9, 9])
    check f[0].bytesVal == "\x09\x09"
    f.add(toValue(@[byte 5, 6]))
    check f.len == 3
    f.insert(toValue(@[byte 7, 7]), 0)
    check f.len == 4
    check f[0].bytesVal.len == 2
    f.delete(0)
    check f.len == 3
    expect ValueError:
      f.add(toValue(@[byte 1]))

  ltest "struct field name lookups":
    var f1 = newPrimitiveArray[int32]([1'i32]).toArray
    f1.name = "a"
    var f2 = newPrimitiveArray[int32]([2'i32]).toArray
    f2.name = "b"
    var s = newStructArray(@[f1, f2]).toArray
    check s.children[1].name == "b"
    var fields = newStructArray(@[f1]).toArray
    check fields.children.len == 1

suite "fromValues for every nested kind":
  ltest "list kinds through fromValues":
    var ints = newPrimitiveArray[int32](newSeq[int32]()).toArray
    for dt in [dataType(dtList), dataType(dtLargeList),
               dataType(dtListView), dataType(dtLargeListView)]:
      var tmpl = newEmptyArray(dt, @[ints])
      var a = fromValues(tmpl, [listValue(@[toValue(1'i32), toValue(2'i32)]),
                                nullValue(),
                                listValue(@[])])
      check a.len == 3
      check $a[0] == "[1, 2]"
      check a.isNull(1)
      check $a[2] == "[]"
      check a.dataType == dt
    var fsTmpl = newEmptyArray(parseFormat("+w:2"), @[ints])
    var fs = fromValues(fsTmpl, [listValue(@[toValue(1'i32), toValue(2'i32)]),
                                 nullValue()])
    check fs.len == 2
    expect ValueError:
      discard fromValues(fsTmpl, [listValue(@[toValue(1'i32)])])

  ltest "struct and map through fromValues":
    var f1 = newPrimitiveArray[int32](newSeq[int32]()).toArray
    f1.name = "a"
    var f2 = newStringArray(newSeq[string]()).toArray
    f2.name = "b"
    var sTmpl = newEmptyArray(dataType(dtStruct), @[f1, f2])
    var s = fromValues(sTmpl, [
      structValue(@["a", "b"], @[toValue(1'i32), toValue("x")]),
      nullValue()])
    check s.len == 2
    check $s[0] == "{a: 1, b: x}"
    check s.isNull(1)
    expect ValueError:
      discard fromValues(sTmpl, [structValue(@["a"], @[toValue(1'i32)])])

    var keys = newStringArray(newSeq[string]()).toArray
    keys.name = "key"
    var vals = newPrimitiveArray[int32](newSeq[int32]()).toArray
    vals.name = "value"
    var entries = newArrayFromBuffers(dataType(dtStruct), 0, @[newBuffer(0)],
                                      @[keys, vals])
    entries.name = "entries"
    var mTmpl = newEmptyArray(dataType(dtMap), @[entries])
    var m = fromValues(mTmpl, [
      mapValue(@[toValue("k")], @[toValue(1'i32)]), nullValue()])
    check m.len == 2
    check $m[0] == "{k: 1}"
    check m.isNull(1)
    expect ValueError:
      discard fromValues(mTmpl, [mapValue(@[toValue("k")], @[])])

  ltest "union fromValues picks compatible members":
    var c1 = newPrimitiveArray[int32](newSeq[int32]()).toArray
    var c2 = newStringArray(newSeq[string]()).toArray
    var dt = dataType(dtSparseUnion)
    dt.typeIds = @[int8 0, 1]
    var tmpl = newEmptyArray(dt, @[c1, c2])
    var u = fromValues(tmpl, [toValue(1'i32), toValue("x"), nullValue()])
    check u.len == 3
    check $u[0] == "1"
    check $u[1] == "x"
    check u.isNull(2)

    var dTmpl = newEmptyArray(dataType(dtDenseUnion), @[c1, c2])
    dTmpl.dtype.typeIds = @[int8 0, 1]
    var d = fromValues(dTmpl, [toValue(1'i32), toValue("x")])
    check $d[0] == "1"
    check $d[1] == "x"

  ltest "run-end fromValues merges adjacent equal values":
    var ints = newPrimitiveArray[int32](newSeq[int32]()).toArray
    var reTmpl = newEmptyArray(dataType(dtRunEndEncoded),
      @[newPrimitiveArray[int16](newSeq[int16]()).toArray, ints])
    var re = fromValues(reTmpl, [toValue(1'i32), toValue(1'i32),
                                 toValue(2'i32), nullValue(), nullValue()])
    check re.len == 5
    check re.children[0].len == 3
    check $re == "[1, 1, 2, null, null]"
