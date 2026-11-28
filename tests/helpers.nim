import std/[unittest, sequtils, formatfloat, strutils]
import saezh/[buffer, types, float16]

template ltest*(name: string, body: untyped) =
  ## Leak-checked test: the owned byte count must return to its baseline.
  test name:
    let before = bytesAllocated()
    block:
      body
    check bytesAllocated() == before

proc text*(x: float32 | float64): string =
  ## `$` for floats lives in system.dollars only without nimPreviewSlimSystem.
  var s: string
  s.addFloat(x)
  s

proc sampleValues*(T: typedesc): seq[T] =
  when T is bool:
    @[true, false, true, false, true]
  elif T is DaysTimeInterval:
    @[DaysTimeInterval(days: 1, milliseconds: 0),
      DaysTimeInterval(days: -2, milliseconds: 500),
      DaysTimeInterval(days: 3, milliseconds: 25),
      DaysTimeInterval(days: 0, milliseconds: 1),
      DaysTimeInterval(days: 7, milliseconds: 999)]
  elif T is MonthDayNanoInterval:
    @[MonthDayNanoInterval(months: 1, days: 0, nanoseconds: 0),
      MonthDayNanoInterval(months: -2, days: 3, nanoseconds: 500),
      MonthDayNanoInterval(months: 0, days: 1, nanoseconds: -25),
      MonthDayNanoInterval(months: 5, days: 2, nanoseconds: 1),
      MonthDayNanoInterval(months: -1, days: -1, nanoseconds: 999)]
  elif T is SomeInteger:
    @[T(0), T(1), T(2), T(3), T(4)]
  elif T is Float16:
    @[toFloat16(0.0'f32), toFloat16(1.5'f32), toFloat16(-2.25'f32),
      toFloat16(3.0'f32), toFloat16(-4.0'f32)]
  elif T is SomeFloat:
    @[T(0), T(1.5), T(-2.25), T(3), T(-4)]
  else:
    @[T(0), T(1), T(2), T(3), T(4)]
