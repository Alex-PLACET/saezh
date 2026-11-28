## Decimal layouts for every storage width, including rescaling writes.

import std/[unittest, options, sequtils, formatfloat, strutils]
import saezh
import ./helpers

template decimalSuite(T: typedesc, bits: int) =
  suite "DecimalArray[" & $T & "]":
    ltest "constructors and format":
      var vals = newSeq[T](3)
      when T is int32:
        vals = @[T(1), T(2), T(3)]
      elif T is int64:
        vals = @[T(1), T(2), T(3)]
      elif T is Int128:
        vals = @[toInt128(1), toInt128(2), toInt128(3)]
      else:
        vals = @[toInt256(1), toInt256(2), toInt256(3)]
      var a = newDecimalArray[T](vals, 38, 2)
      check a.len == 3
      check a.scale == 2
      check a.precision == 38
      when bits == 128:
        check format(a.dataType) == "d:38,2"
      else:
        check format(a.dataType) == "d:38,2," & $bits
      when T is int32:
        var b = newDecimalArray[int32]([1'i32], 9, 2)
        check format(b.dataType) == "d:9,2,32"
      when T is int64:
        var b = newDecimalArray[int64]([1'i64], 18, 2)
        check format(b.dataType) == "d:18,2,64"
      when T is Int256:
        var b = newDecimalArray[Int256]([toInt256(1)], 76, 2)
        check format(b.dataType) == "d:76,2,256"
      var optVals: array[2, Option[T]]
      when T is int32 or T is int64:
        optVals[0] = some(T(1))
      elif T is Int128:
        optVals[0] = some(toInt128(1))
      else:
        optVals[0] = some(toInt256(1))
      optVals[1] = none(T)
      var opt = newDecimalArray[T](optVals, 38, 2)
      check opt.len == 2
      check opt.nullCount == 1
      # zero-copy
      var data = toBuffer(vals)
      var zc = newDecimalArray[T](data, 3, 38, 2)
      check zc.len == 3

    ltest "access returns the array scale":
      when T is int32:
        var a = newDecimalArray[int32]([12345'i32], 9, 2)
        check a[0].get == Decimal[int32](value: 12345'i32, scale: 2)
        check $a[0].get == "123.45"
      when T is int64:
        var a = newDecimalArray[int64]([12345'i64], 18, 2)
        check a[0].get == Decimal[int64](value: 12345'i64, scale: 2)
        check $a[0].get == "123.45"
      when T is Int128:
        var a = newDecimalArray[Int128]([toInt128(12345)], 38, 2)
        check a[0].get.scale == 2
        check $a[0].get == "123.45"
      when T is Int256:
        var a = newDecimalArray[Int256]([toInt256(12345)], 76, 2)
        check a[0].get.scale == 2
        check $a[0].get == "123.45"

    ltest "rescaling writes":
      when T is int32:
        var a = newDecimalArray[int32]([0'i32, 0'i32], 9, 3)
        a[0] = Decimal[int32](value: 5'i32, scale: 1)
        check a[0].get.value == 500'i32
        var b = newDecimalArray[int32]([0'i32], 9, 2)
        b[0] = Decimal[int32](value: 12345'i32, scale: 4)
        check b[0].get.value == 123'i32
      when T is int64:
        var a = newDecimalArray[int64]([0'i64, 0'i64], 18, 3)
        a[0] = Decimal[int64](value: 5'i64, scale: 1)
        check a[0].get.value == 500'i64
        var b = newDecimalArray[int64]([0'i64], 18, 2)
        b[0] = Decimal[int64](value: 12345'i64, scale: 4)
        check b[0].get.value == 123'i64
      when T is Int128:
        var a = newDecimalArray[Int128]([toInt128(0), toInt128(0)], 38, 3)
        a[0] = Decimal[Int128](value: toInt128(5), scale: 1)
        check a[0].get.value == toInt128(500)
      when T is Int256:
        var a = newDecimalArray[Int256]([toInt256(0), toInt256(0)], 76, 3)
        a[0] = Decimal[Int256](value: toInt256(5), scale: 1)
        check a[0].get.value == toInt256(500)

    ltest "add, insert, delete, setLen":
      when T is int32:
        var a = newDecimalArray[int32]([1'i32, 2'i32], 9, 2)
        a.add(Decimal[int32](value: 3'i32, scale: 2))
        check a.len == 3
        a.insert(Decimal[int32](value: 0'i32, scale: 2), 0)
        check a[0].get.value == 0'i32
        a.delete(0)
        check a.len == 3
        a.setLen(5)
        check a.isNull(4)
        a.zeroNullValues()
        check a.isNull(4)
        let p = a.pop()
        check p.isNone
        check a.len == 4
        var b = a[1 .. 2]
        check b.len == 2
        check b.scale == 2
        var c = a
        check c == a
        c[0] = Decimal[int32](value: 9'i32, scale: 2)
        check a[0].get.value == 1'i32
      when T is int64:
        var a = newDecimalArray[int64]([1'i64, 2'i64], 18, 2)
        a.add(Decimal[int64](value: 3'i64, scale: 2))
        check a.len == 3
      when T is Int128:
        var a = newDecimalArray[Int128]([toInt128(1)], 38, 2)
        a.add(Decimal[Int128](value: toInt128(3), scale: 2))
        check a.len == 2
      when T is Int256:
        var a = newDecimalArray[Int256]([toInt256(1)], 76, 2)
        a.add(Decimal[Int256](value: toInt256(3), scale: 2))
        check a.len == 2

decimalSuite(int32, 32)
decimalSuite(int64, 64)
decimalSuite(Int128, 128)
decimalSuite(Int256, 256)
