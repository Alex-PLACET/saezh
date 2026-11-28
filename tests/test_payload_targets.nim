## Writes a `Value` into every fixed-width target type, exercising each
## physical copy path in `writeFixedPayload` and the dispatcher guards.
import std/[unittest, options, strutils]
import saezh
import saezh/ops
import ./helpers

proc emptyOf(dt: DataType): Array =
  newEmptyArray(dt)

proc one(dt: DataType, v: Value): Array =
  fromValues(emptyOf(dt), [v])

suite "Every fixed-width payload target":
  ltest "integer targets, width by width":
    check one(dataType(dtInt8), toValue(1'i64))[0].intVal == 1
    check one(dataType(dtInt16), toValue(2'i64))[0].intVal == 2
    check one(dataType(dtInt32), toValue(3'i64))[0].intVal == 3
    check one(dataType(dtInt64), toValue(4'i64))[0].intVal == 4
    check one(dataType(dtUInt8), toValue(5'u64))[0].uintVal == 5
    check one(dataType(dtUInt16), toValue(6'u64))[0].uintVal == 6
    check one(dataType(dtUInt32), toValue(7'u64))[0].uintVal == 7
    check one(dataType(dtUInt64), toValue(8'u64))[0].uintVal == 8

  ltest "unsigned targets accept signed values in range":
    check one(dataType(dtUInt8), toValue(200'i64))[0].uintVal == 200
    check one(dataType(dtUInt16), toValue(40000'i64))[0].uintVal == 40000
    check one(dataType(dtUInt32), toValue(70000'i64))[0].uintVal == 70000
    expect ValueError:
      discard one(dataType(dtUInt8), toValue(256'i64))
    expect ValueError:
      discard one(dataType(dtUInt16), toValue(65536'i64))
    expect ValueError:
      discard one(dataType(dtUInt32), toValue(4294967296'i64))
    expect ValueError:
      discard one(dataType(dtUInt64), toValue(-1'i64))

  ltest "float targets from every float width":
    check one(dataType(dtFloat16), toValue(1.5'f64))[0].floatVal == 1.5
    check one(dataType(dtFloat32), toValue(1.5'f32))[0].floatVal == 1.5
    check one(dataType(dtFloat64), toValue(1.5'f64))[0].floatVal == 1.5

  ltest "float into unsigned rejects negatives and fractions":
    expect ValueError:
      discard one(dataType(dtUInt32), toValue(-1.0'f64))
    expect ValueError:
      discard one(dataType(dtUInt32), toValue(1.5'f64))

  ltest "temporal targets":
    check one(dataType(dtDateDays), toValue(7'i64))[0].intVal == 7
    check one(dataType(dtDateMilliseconds), toValue(8'i64))[0].intVal == 8
    check one(dataType(dtTimeSeconds), toValue(9'i32))[0].intVal == 9
    check one(dataType(dtTimeMilliseconds), toValue(10'i32))[0].intVal == 10
    check one(dataType(dtTimeMicroseconds), toValue(11'i64))[0].intVal == 11
    check one(dataType(dtTimeNanoseconds), toValue(12'i64))[0].intVal == 12
    check one(dataType(dtTimestampSeconds), toValue(13'i64))[0].intVal == 13
    check one(dataType(dtTimestampMilliseconds), toValue(14'i64))[0].intVal == 14
    check one(dataType(dtTimestampMicroseconds), toValue(15'i64))[0].intVal == 15
    check one(dataType(dtTimestampNanoseconds), toValue(16'i64))[0].intVal == 16
    check one(dataType(dtDurationSeconds), toValue(17'i64))[0].intVal == 17
    check one(dataType(dtDurationMilliseconds), toValue(18'i64))[0].intVal == 18
    check one(dataType(dtDurationMicroseconds), toValue(19'i64))[0].intVal == 19
    check one(dataType(dtDurationNanoseconds), toValue(20'i64))[0].intVal == 20
    check one(dataType(dtIntervalMonths), toValue(21'i32))[0].intVal == 21

  ltest "interval structs":
    let d = one(dataType(dtIntervalDaysTime),
                toValue(DaysTimeInterval(days: 3, milliseconds: 4)))[0]
    check d.daysTimeVal.days == 3
    let m = one(dataType(dtIntervalMonthDayNanoseconds),
                toValue(MonthDayNanoInterval(months: 5)))[0]
    check m.mdnVal.months == 5

  ltest "decimal targets of every width, with range checks":
    check one(parseFormat("d:9,2,32"), toValue(Decimal[int32](value: 5'i32, scale: 2)))[0].decVal == toInt256(5)
    check one(parseFormat("d:18,2,64"), toValue(Decimal[int64](value: 5'i64, scale: 2)))[0].decVal == toInt256(5)
    check one(parseFormat("d:38,2"), toValue(Decimal[Int128](value: toInt128(5), scale: 2)))[0].decVal == toInt256(5)
    check one(parseFormat("d:76,2,256"), toValue(Decimal[Int256](value: toInt256(5), scale: 2)))[0].decVal == toInt256(5)
    expect ValueError:
      discard one(parseFormat("d:9,2,32"),
                  toValue(Decimal[int64](value: 100000000000'i64, scale: 2)))
    expect ValueError:
      discard one(parseFormat("d:18,2,64"),
                  toValue(Decimal[Int128](value: parseInt128("100000000000000000000"), scale: 2)))

  ltest "bool target only accepts bools":
    check one(dataType(dtBool), toValue(true))[0].boolVal
    expect ValueError:
      discard one(dataType(dtBool), toValue(1'i32))

  ltest "null payloads zero the slot":
    for dt in [dataType(dtInt32), dataType(dtFloat64), parseFormat("d:38,2"),
               parseFormat("w:4"), dataType(dtIntervalDaysTime)]:
      let a = one(dt, nullValue())
      check a.isNull(0)

  ltest "incompatible kinds are rejected with a format in the message":
    try:
      discard one(dataType(dtInt32), toValue("x"))
      check false
    except ValueError as e:
      check "i" in e.msg
    try:
      discard one(dataType(dtString), toValue(1'i32))
      check false
    except ValueError as e:
      check "u" in e.msg

suite "insertRange guards":
  ltest "position, bounds and type checks":
    var a = newPrimitiveArray[int32]([1'i32]).toArray
    var b = newPrimitiveArray[int32]([2'i32]).toArray
    expect IndexDefect:
      a.insertRange(5, b, 0, 1)
    expect IndexDefect:
      a.insertRange(0, b, 1, 1)
    var wrong = newPrimitiveArray[float32]([1.0'f32]).toArray
    expect ValueError:
      a.insertRange(0, wrong, 0, 1)
    # zero-count insert at the end is a no-op; beyond the end is an error
    a.insertRange(1, b, 0, 0)
    check a.len == 1
    expect IndexDefect:
      a.insertRange(3, b, 0, 0)

  ltest "deleteRange bounds":
    var a = newPrimitiveArray[int32]([1'i32, 2, 3]).toArray
    expect IndexDefect:
      a.deleteRange(1, 5)
    expect IndexDefect:
      a.deleteRange(-1, 1)
    a.deleteRange(3, 0)
    check a.len == 3

suite "equalArrays raw fast path":
  ltest "fixed-width payload differences are detected by bytes":
    var a = newPrimitiveArray[float64]([1.0'f64, 2.0]).toArray
    var b = newPrimitiveArray[float64]([1.0'f64, 3.0]).toArray
    check not (a == b)
    var c = newPrimitiveArray[float64]([1.0'f64, 2.0]).toArray
    check a == c
    var d = newPrimitiveArray[int32]([1'i32, 2]).toArray
    var e = newPrimitiveArray[int32]([1'i32, 9]).toArray
    check not (d == e)
