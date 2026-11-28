## Data types, format strings, temporal conversions and decimal formatting.

import std/[unittest, times, options]
import saezh/[types, float16, bigint]
import ./helpers

suite "types":
  ltest "format round trip for every kind":
    var kinds: seq[DataTypeKind]
    for k in DataTypeKind.low .. DataTypeKind.high:
      kinds.add k
    for k in kinds:
      var dt = dataType(k)
      case k
      of dtFixedSizeBinary:
        dt.byteWidth = 16
      of dtFixedSizeList:
        dt.listSize = 3
      of dtDecimal32:
        dt.precision = 9
        dt.scale = 2
      of dtDecimal64:
        dt.precision = 18
        dt.scale = 3
      of dtDecimal128:
        dt.precision = 38
        dt.scale = 10
      of dtDecimal256:
        dt.precision = 76
        dt.scale = 10
      of dtTimestampSeconds, dtTimestampMilliseconds, dtTimestampMicroseconds,
         dtTimestampNanoseconds:
        dt.timezone = "UTC"
      of dtDenseUnion:
        dt.typeIds = @[int8 5, 7]
      of dtSparseUnion:
        dt.typeIds = @[int8 0, 1]
      else:
        discard
      let f = format(dt)
      check parseFormat(f) == dt
      check $dt == f

  ltest "specific formats":
    check format(dataType(dtNull)) == "n"
    check format(dataType(dtUInt8)) == "C"
    check format(parseFormat("+w:4")) == "+w:4"
    check format(parseFormat("d:10,2")) == "d:10,2"
    check parseFormat("d:10,2").kind == dtDecimal128
    check format(parseFormat("d:9,2,32")) == "d:9,2,32"
    check format(parseFormat("d:18,3,64")) == "d:18,3,64"
    check format(parseFormat("d:38,10,128")) == "d:38,10"
    check format(parseFormat("d:76,10,256")) == "d:76,10,256"
    check format(parseFormat("tss:")) == "tss:"
    check format(parseFormat("tsu:UTC")) == "tsu:UTC"
    check format(parseFormat("tsn:Europe/Paris")) == "tsn:Europe/Paris"
    check parseFormat("tsu:UTC").timezone == "UTC"
    check parseFormat("+ud:5,7").typeIds == @[int8 5, 7]
    check parseFormat("+us:").typeIds.len == 0
    check format(parseFormat("+r")) == "+r"
    check format(parseFormat("w:16")) == "w:16"

  ltest "invalid formats raise":
    for bad in ["", "x", "w:", "w:-1", "d:1", "d:1,2,48", "+w:", "+ud:a"]:
      expect ValueError:
        discard parseFormat(bad)

  ltest "DataType equality ignores irrelevant parameters":
    var a = dataType(dtInt32)
    var b = dataType(dtInt32)
    a.precision = 10
    check a == b
    check parseFormat("tsu:UTC") == parseFormat("tsu:UTC")
    check not (parseFormat("tsu:UTC") == parseFormat("tsu:"))
    check parseFormat("d:38,10") == parseFormat("d:38,10,128")
    check not (parseFormat("d:38,10") == parseFormat("d:38,11"))
    check parseFormat("w:16") != parseFormat("w:8")

  ltest "arrowKind for every PrimitiveType":
    check arrowKind(bool) == dtBool
    check arrowKind(int8) == dtInt8
    check arrowKind(int16) == dtInt16
    check arrowKind(int32) == dtInt32
    check arrowKind(int64) == dtInt64
    check arrowKind(uint8) == dtUInt8
    check arrowKind(uint16) == dtUInt16
    check arrowKind(uint32) == dtUInt32
    check arrowKind(uint64) == dtUInt64
    check arrowKind(Float16) == dtFloat16
    check arrowKind(float32) == dtFloat32
    check arrowKind(float64) == dtFloat64
    check arrowKind(DateDays) == dtDateDays
    check arrowKind(DateMilliseconds) == dtDateMilliseconds
    check arrowKind(TimeSeconds) == dtTimeSeconds
    check arrowKind(TimeMilliseconds) == dtTimeMilliseconds
    check arrowKind(TimeMicroseconds) == dtTimeMicroseconds
    check arrowKind(TimeNanoseconds) == dtTimeNanoseconds
    check arrowKind(DurationSeconds) == dtDurationSeconds
    check arrowKind(DurationMilliseconds) == dtDurationMilliseconds
    check arrowKind(DurationMicroseconds) == dtDurationMicroseconds
    check arrowKind(DurationNanoseconds) == dtDurationNanoseconds
    check arrowKind(TimestampSeconds) == dtTimestampSeconds
    check arrowKind(TimestampMilliseconds) == dtTimestampMilliseconds
    check arrowKind(TimestampMicroseconds) == dtTimestampMicroseconds
    check arrowKind(TimestampNanoseconds) == dtTimestampNanoseconds
    check arrowKind(IntervalMonths) == dtIntervalMonths
    check arrowKind(DaysTimeInterval) == dtIntervalDaysTime
    check arrowKind(MonthDayNanoInterval) == dtIntervalMonthDayNanoseconds

  ltest "byteWidth":
    check byteWidth(dataType(dtBool)) == 1
    check byteWidth(dataType(dtInt8)) == 1
    check byteWidth(dataType(dtUInt8)) == 1
    check byteWidth(dataType(dtInt16)) == 2
    check byteWidth(dataType(dtFloat16)) == 2
    check byteWidth(dataType(dtInt32)) == 4
    check byteWidth(dataType(dtFloat32)) == 4
    check byteWidth(dataType(dtDateDays)) == 4
    check byteWidth(dataType(dtTimeMilliseconds)) == 4
    check byteWidth(dataType(dtIntervalMonths)) == 4
    check byteWidth(dataType(dtDecimal32)) == 4
    check byteWidth(dataType(dtInt64)) == 8
    check byteWidth(dataType(dtFloat64)) == 8
    check byteWidth(dataType(dtDateMilliseconds)) == 8
    check byteWidth(dataType(dtTimestampNanoseconds)) == 8
    check byteWidth(dataType(dtTimeMicroseconds)) == 8
    check byteWidth(dataType(dtIntervalDaysTime)) == 8
    check byteWidth(dataType(dtDecimal64)) == 8
    check byteWidth(dataType(dtIntervalMonthDayNanoseconds)) == 16
    check byteWidth(dataType(dtDecimal128)) == 16
    check byteWidth(dataType(dtDecimal256)) == 32
    check byteWidth(parseFormat("w:16")) == 16
    check byteWidth(dataType(dtString)) == 0
    check byteWidth(dataType(dtList)) == 0

  ltest "temporal conversions":
    check toTime(TimestampMilliseconds(1500)) == initTime(1, 500_000_000)
    check toTime(TimestampSeconds(2)).toUnix == 2
    check toTime(TimestampMicroseconds(1_500_000)).toUnix == 1
    check toTime(DateDays(1)).toUnix == 86400
    check toDuration(DurationSeconds(2)).inSeconds == 2
    check toDuration(DurationMilliseconds(1500)).inMilliseconds == 1500
    check toDuration(DurationNanoseconds(5)).inNanoseconds == 5

  ltest "Decimal formatting":
    check $Decimal[int32](value: 12345'i32, scale: 2) == "123.45"
    check $Decimal[int64](value: -5'i64, scale: 2) == "-0.05"
    check $Decimal[int32](value: 1'i32, scale: -2) == "100"
    check $Decimal[int32](value: 0'i32, scale: 2) == "0.00"
    check $Decimal[int64](value: -123'i64, scale: 0) == "-123"
    check $Decimal[Int128](value: parseInt128(
        "170141183460469231731687303715884105727"), scale: 0) ==
      "170141183460469231731687303715884105727"

  ltest "Decimal equality includes scale":
    check Decimal[int32](value: 1'i32, scale: 2) == Decimal[int32](value: 1'i32, scale: 2)
    check not (Decimal[int32](value: 1'i32, scale: 2) == Decimal[int32](
        value: 1'i32, scale: 3))

  ltest "temporal borrowed ops":
    check DateDays(1) < DateDays(2)
    check DateDays(1) <= DateDays(1)
    check $DateDays(5) == "5"
    check TimestampNanoseconds(7) == TimestampNanoseconds(7)
