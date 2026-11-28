## Type-erased `Value` constructors, equality, string form and map lookup.

import std/[unittest, options]
import saezh/[value, types, bigint, float16]
import ./helpers

suite "value":
  ltest "constructors":
    check toValue(1'i32).kind == dtInt32
    check toValue(1'u64).kind == dtUInt64
    check toValue(1.5'f32).kind == dtFloat32
    check toValue("x").kind == dtString
    check toValue(@[byte 1]).kind == dtBinary
    check toValue(Decimal[int64](value: 1'i64, scale: 2)).kind == dtDecimal64
    check toValue(Decimal[int32](value: 1'i32, scale: 2)).kind == dtDecimal32
    check toValue(Decimal[Int128](value: toInt128(1), scale: 2)).kind == dtDecimal128
    check toValue(Decimal[Int256](value: toInt256(1), scale: 2)).kind == dtDecimal256
    check listValue(@[toValue(1'i32)]).kind == dtList
    check listValue(@[], dtLargeList).kind == dtLargeList
    check structValue(@["a"], @[toValue(1'i32)]).kind == dtStruct
    check mapValue(@[toValue(1'i32)], @[toValue(2'i32)]).kind == dtMap
    check nullValue().kind == dtNull
    check toValue(DaysTimeInterval(days: 1, milliseconds: 2)).kind == dtIntervalDaysTime
    check toValue(MonthDayNanoInterval(months: 1, days: 2,
        nanoseconds: 3)).kind == dtIntervalMonthDayNanoseconds

  ltest "equality":
    check toValue(1'i32) == toValue(1'i32)
    check not (toValue(1'i32) == toValue(2'i32))
    check not (toValue(1'i32) == toValue(1'i64))
    check structValue(@["a"], @[toValue(1'i32)]) == structValue(@["z"], @[
        toValue(1'i32)])
    check not (structValue(@["a"], @[toValue(1'i32)]) == structValue(@["a"], @[
        toValue(2'i32)]))
    check mapValue(@[toValue(1'i32)], @[toValue(2'i32)]) ==
      mapValue(@[toValue(1'i32)], @[toValue(2'i32)])
    check listValue(@[toValue(1'i32), nullValue()]) == listValue(@[toValue(
        1'i32), nullValue()])
    check toValue(Decimal[int32](value: 1'i32, scale: 2)) !=
      toValue(Decimal[int32](value: 1'i32, scale: 3))

  ltest "string form for every kind":
    check $nullValue() == "null"
    check $toValue(true) == "true"
    check $toValue(false) == "false"
    check $toValue(42'i32) == "42"
    check $toValue(42'u32) == "42"
    check $toValue(3.5'f32) == "3.5"
    check $toValue(3.5'f64) == "3.5"
    check $toValue("abc") == "abc"
    check $toValue(@[byte 0xde, 0xad]) == "dead"
    check $toValue(Decimal[int32](value: 12345'i32, scale: 2)) == "123.45"
    check $toValue(DaysTimeInterval(days: 2, milliseconds: 500)) == "2d500ms"
    check $toValue(MonthDayNanoInterval(months: 1, days: 2, nanoseconds: 3)) == "1M2d3ns"
    check $listValue(@[toValue(1'i32), nullValue(), toValue(3'i32)]) == "[1, null, 3]"
    check $structValue(@["a", "b"], @[toValue(1'i32), toValue("x")]) == "{a: 1, b: x}"
    check $structValue(@[], @[toValue(1'i32)]) == "{1}"
    check $mapValue(@[toValue("a")], @[toValue(1'i32)]) == "{a: 1}"

  ltest "map lookup":
    let m = mapValue(@[toValue("a"), toValue("b")], @[toValue(1'i32), toValue(2'i32)])
    check m.contains(toValue("a"))
    check not m.contains(toValue("z"))
    check m[toValue("b")] == toValue(2'i32)
    expect KeyError:
      discard m[toValue("z")]
    expect ValueError:
      discard toValue(1'i32)[toValue(1'i32)]
