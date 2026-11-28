## Round-trips one array of every `DataTypeKind` through the C Data Interface,
## exercising the per-kind buffer sizing and import branches.
import std/[unittest, options]
import saezh
import ./helpers

proc rt(a: Array): Array =
  var ex = exportArrow(a)
  result = importArrow(ex.array, ex.schema)

proc checkRT(a: Array, label: string) =
  let back = rt(a)
  if not (back == a):
    checkpoint(label & ": " & $a & " -> " & $back)
  check back == a
  check back.len == a.len
  check back.nullCount == a.nullCount

proc arr[T](vals: openArray[T]): Array = newPrimitiveArray[T](@vals).toArray

suite "Every kind round-trips through C data":
  ltest "null, bool and all fixed-width primitives":
    checkRT(newNullArray(2).toArray, "null")
    checkRT(arr([true, false]), "bool")
    checkRT(arr([1'i8, -2'i8]), "int8")
    checkRT(arr([1'i16, -2'i16]), "int16")
    checkRT(arr([1'i32, -2'i32]), "int32")
    checkRT(arr([1'i64, -2'i64]), "int64")
    checkRT(arr([1'u8, 2'u8]), "uint8")
    checkRT(arr([1'u16, 2'u16]), "uint16")
    checkRT(arr([1'u32, 2'u32]), "uint32")
    checkRT(arr([1'u64, 2'u64]), "uint64")
    checkRT(arr([toFloat16(1.5'f32)]), "float16")
    checkRT(arr([1.5'f32, -2.5'f32]), "float32")
    checkRT(arr([1.5'f64, -2.5'f64]), "float64")

  ltest "temporal and interval kinds":
    checkRT(arr([DateDays(1)]), "dateDays")
    checkRT(arr([DateMilliseconds(2'i64)]), "dateMs")
    checkRT(arr([TimeSeconds(3'i32)]), "timeSec")
    checkRT(arr([TimeMilliseconds(4'i32)]), "timeMs")
    checkRT(arr([TimeMicroseconds(5'i64)]), "timeUs")
    checkRT(arr([TimeNanoseconds(6'i64)]), "timeNs")
    checkRT(arr([DurationSeconds(7'i64)]), "durSec")
    checkRT(arr([DurationMilliseconds(8'i64)]), "durMs")
    checkRT(arr([DurationMicroseconds(9'i64)]), "durUs")
    checkRT(arr([DurationNanoseconds(10'i64)]), "durNs")
    checkRT(arr([TimestampSeconds(11'i64)]), "tsSec")
    checkRT(arr([TimestampMilliseconds(12'i64)]), "tsMs")
    checkRT(arr([TimestampMicroseconds(13'i64)]), "tsUs")
    checkRT(arr([TimestampNanoseconds(14'i64)]), "tsNs")
    checkRT(arr([IntervalMonths(15'i32)]), "intervalMonths")
    checkRT(arr([DaysTimeInterval(days: 1, milliseconds: 2)]), "daysTime")
    checkRT(arr([MonthDayNanoInterval(months: 1, days: 2, nanoseconds: 3)]),
            "monthDayNano")

  ltest "decimals of every width":
    checkRT(newDecimalArray[int32]([1'i32], 9, 2).toArray, "decimal32")
    checkRT(newDecimalArray[int64]([2'i64], 18, 2).toArray, "decimal64")
    checkRT(newDecimalArray[Int128]([toInt128(3)], 38, 2).toArray, "decimal128")
    checkRT(newDecimalArray[Int256]([toInt256(4)], 76, 2).toArray, "decimal256")

  ltest "variable-width and fixed-size binary":
    checkRT(newStringArray(@["a", "", "ccc"]).toArray, "string")
    checkRT(newLargeStringArray(@["a", "bb"]).toArray, "largeString")
    checkRT(newBinaryArray(@[@[byte 1], @[]]).toArray, "binary")
    checkRT(newLargeBinaryArray(@[@[byte 2]]).toArray, "largeBinary")
    # Inline and out-of-line values together force both view read paths.
    checkRT(newStringViewArray(@["short",
                                 "a value longer than twelve bytes",
                                 ""]).toArray, "stringView")
    checkRT(newStringViewArray(@["one long value over twelve bytes",
                                 "another long value here"]).toArray,
            "stringViewLongOnly")
    checkRT(newBinaryViewArray(@[@[byte 1], @[byte 2, 3]]).toArray, "binaryView")
    checkRT(newFixedSizeBinaryArray(@[@[byte 1, 2], @[byte 3, 4]], 2).toArray,
            "fixedSizeBinary")

  ltest "nested kinds":
    let ints = arr([1'i32, 2, 3])
    checkRT(newListArray(ints, [0, 1, 3]).toArray, "list")
    checkRT(newLargeListArray(ints, [0, 2, 3]).toArray, "largeList")
    checkRT(newListViewArray(ints, [0, 2], [1, 1]).toArray, "listView")
    checkRT(newLargeListViewArray(ints, [0], [2]).toArray, "largeListView")
    checkRT(newFixedSizeListArray(ints, 3).toArray, "fixedSizeList")
    var f1 = arr([1'i32, 2])
    f1.name = "a"
    var f2 = newStringArray(@["x", "y"]).toArray
    f2.name = "b"
    checkRT(newStructArray(@[f1, f2]).toArray, "struct")
    checkRT(newMapArray(newStringArray(@["k"]).toArray, arr([1'i32]),
                        [0, 1]).toArray, "map")

  ltest "union and encoded kinds":
    var c1 = arr([1'i32, 2])
    var c2 = newStringArray(@["a", "b"]).toArray
    checkRT(newSparseUnionArray(@[c1, c2], [int8 0, 1]).toArray, "sparseUnion")
    checkRT(newDenseUnionArray(@[c1, c2], [int8 0, 1], [int32 0, 1]).toArray,
            "denseUnion")
    checkRT(newDictionaryArray[int16]([0'i16, 1'i16],
                                      newStringArray(@["x", "y"]).toArray).toArray,
            "dictionary")
    checkRT(runEndEncode(arr([1'i32, 1, 2]), int16).toArray, "ree")

  ltest "empty arrays of every kind keep their type":
    for dt in [dataType(dtNull), dataType(dtBool), dataType(dtInt32),
               dataType(dtFloat64), dataType(dtString), dataType(dtLargeBinary),
               dataType(dtStringView), parseFormat("w:4"),
               parseFormat("d:38,2"), dataType(dtDateDays),
               dataType(dtTimestampNanoseconds)]:
      let empty = newEmptyArray(dt)
      let back = rt(empty)
      check sameType(back, empty)
      check back.len == 0
