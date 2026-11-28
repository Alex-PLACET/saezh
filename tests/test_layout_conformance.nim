## Compile-time conformance of the common and element API for every wrapper.

import std/[unittest, options, assertions]
import saezh
import ./helpers

## Compile-time conformance of the common + element API for every wrapper
## instantiation (Sparrow's test_all_layouts_mandatory_methods.cpp equivalent).

template checkCommonApi(A: typedesc) =
  static:
    doAssert compiles((proc (x: var A) =
      discard x.len
      discard x.nullCount
      discard x.offset
      discard x.dataType
      discard x.name
      x.name = "n"
      discard x.metadata
      x.metadata = @[("k", "v")]
      discard x.isNull(0)
      discard x.asArray
      discard x.toArray
      discard x[0 .. 0]
      discard (x == x)
      discard $x
    ))

template checkElementApi(A: typedesc) =
  static:
    doAssert compiles((proc (x: var A) =
      discard x[0]
      discard x[^1]
      x.add(x[0])
      x.insert(x[0], 0)
      x.delete(0)
      x.delete(0 .. 0)
      x.setLen(1)
      discard x.pop()
      x[0] = x[0]
      x.setNull(0)
    ))

suite "layout conformance":
  test "primitive arrays":
    checkCommonApi(PrimitiveArray[bool])
    checkCommonApi(PrimitiveArray[int8])
    checkCommonApi(PrimitiveArray[int16])
    checkCommonApi(PrimitiveArray[int32])
    checkCommonApi(PrimitiveArray[int64])
    checkCommonApi(PrimitiveArray[uint8])
    checkCommonApi(PrimitiveArray[uint16])
    checkCommonApi(PrimitiveArray[uint32])
    checkCommonApi(PrimitiveArray[uint64])
    checkCommonApi(PrimitiveArray[Float16])
    checkCommonApi(PrimitiveArray[float32])
    checkCommonApi(PrimitiveArray[float64])
    checkCommonApi(PrimitiveArray[DateDays])
    checkCommonApi(PrimitiveArray[DateMilliseconds])
    checkCommonApi(PrimitiveArray[TimeSeconds])
    checkCommonApi(PrimitiveArray[TimeMilliseconds])
    checkCommonApi(PrimitiveArray[TimeMicroseconds])
    checkCommonApi(PrimitiveArray[TimeNanoseconds])
    checkCommonApi(PrimitiveArray[DurationSeconds])
    checkCommonApi(PrimitiveArray[DurationMilliseconds])
    checkCommonApi(PrimitiveArray[DurationMicroseconds])
    checkCommonApi(PrimitiveArray[DurationNanoseconds])
    checkCommonApi(PrimitiveArray[TimestampSeconds])
    checkCommonApi(PrimitiveArray[TimestampMilliseconds])
    checkCommonApi(PrimitiveArray[TimestampMicroseconds])
    checkCommonApi(PrimitiveArray[TimestampNanoseconds])
    checkCommonApi(PrimitiveArray[IntervalMonths])
    checkCommonApi(PrimitiveArray[DaysTimeInterval])
    checkCommonApi(PrimitiveArray[MonthDayNanoInterval])
    checkElementApi(PrimitiveArray[int32])

  test "null array":
    checkCommonApi(NullArray)
    static:
      doAssert compiles((proc (x: var NullArray) = x.setLen(1)))

  test "variable-length arrays":
    checkCommonApi(StringArray)
    checkCommonApi(LargeStringArray)
    checkCommonApi(BinaryArray)
    checkCommonApi(LargeBinaryArray)
    checkElementApi(StringArray)

  test "view arrays":
    checkCommonApi(StringViewArray)
    checkCommonApi(BinaryViewArray)
    checkElementApi(StringViewArray)

  test "fixed-size binary":
    checkCommonApi(FixedSizeBinaryArray)
    checkElementApi(FixedSizeBinaryArray)

  test "decimals":
    checkCommonApi(DecimalArray[int32])
    checkCommonApi(DecimalArray[int64])
    checkCommonApi(DecimalArray[Int128])
    checkCommonApi(DecimalArray[Int256])
    checkElementApi(DecimalArray[int32])

  test "nested layouts":
    checkCommonApi(ListArray)
    checkCommonApi(StructArray)
    checkCommonApi(MapArray)
    checkElementApi(ListArray)
    checkElementApi(StructArray)
    checkElementApi(MapArray)

  test "encoded layouts":
    checkCommonApi(UnionArray)
    checkCommonApi(DictionaryArray[int8])
    checkCommonApi(DictionaryArray[uint8])
    checkCommonApi(DictionaryArray[int16])
    checkCommonApi(DictionaryArray[uint16])
    checkCommonApi(DictionaryArray[int32])
    checkCommonApi(DictionaryArray[uint32])
    checkCommonApi(DictionaryArray[int64])
    checkCommonApi(DictionaryArray[uint64])
    checkCommonApi(RunEndEncodedArray)

  test "negatives":
    static:
      doAssert not compiles((var x: PrimitiveArray[string]; discard x.len))
      doAssert not compiles((var x: PrimitiveArray[int]; discard x.len))
      doAssert not compiles((var x: DictionaryArray[float32]; discard x.len))
