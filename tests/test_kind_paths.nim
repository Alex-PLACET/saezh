## Every list kind and encoded kind through the ops engine, plus validity
## fast paths.

import std/[unittest, options, sequtils]
import saezh
import saezh/ops
import ./helpers

proc arr[T](vals: openArray[T]): Array = newPrimitiveArray[T](@vals).toArray

suite "Every list kind through the ops engine":
  ltest "large list insert/delete/concat":
    var child = arr([1'i32, 2, 3])
    var dst = newLargeListArray(child, [0, 1, 3]).toArray
    var src = newLargeListArray(child, [0, 2]).toArray
    dst.insert(src, 1)
    check $dst == "[[1], [1, 2], [2, 3]]"
    dst.deleteRange(1, 1)
    check $dst == "[[1], [2, 3]]"
    dst.delete(0 .. 0)
    check dst.len == 1
    var add = newLargeListArray(child, [0, 1]).toArray
    dst.add(add)
    check dst.len == 2

  ltest "list view insert/delete":
    var child = arr([1'i32, 2, 3])
    var dst = newListViewArray(child, [0, 1], [2, 1]).toArray
    var src = newListViewArray(child, [2], [1]).toArray
    dst.insert(src, 1)
    check dst.len == 3
    check $dst == "[[1, 2], [3], [2]]"
    dst.delete(1)
    check dst.len == 2
    var lv = newLargeListViewArray(child, [0], [3]).toArray
    var lvSrc = newLargeListViewArray(child, [1], [2]).toArray
    lv.insert(lvSrc, 0)
    check lv.len == 2

  ltest "fixed-size list insert/delete":
    var child = arr([1'i32, 2, 3, 4])
    var dst = newFixedSizeListArray(child, 2).toArray
    var src = newFixedSizeListArray(arr([9'i32, 8]), 2).toArray
    dst.insert(src, 1)
    check dst.len == 3
    check $dst == "[[1, 2], [9, 8], [3, 4]]"
    dst.delete(0)
    check $dst == "[[9, 8], [3, 4]]"
    dst.delete(0 .. 0)
    check dst.len == 1

  ltest "map insert and delete shift entries":
    var keys = newStringArray(@["a", "b"]).toArray
    var vals = arr([1'i32, 2])
    var m = newMapArray(keys, vals, [0, 1, 2]).toArray
    var m2 = newMapArray(newStringArray(@["z"]).toArray, arr([9'i32]), [0, 1]).toArray
    m.insert(m2, 1)
    check $m == "[{a: 1}, {z: 9}, {b: 2}]"
    m.delete(1)
    check $m == "[{a: 1}, {b: 2}]"

suite "Encoded kinds through the ops engine":
  ltest "dictionary insert merges dictionaries":
    var a = newDictionaryArray[int16]([0'i16], newStringArray(@["x"]).toArray).toArray
    var b = newDictionaryArray[int16]([0'i16], newStringArray(@["y"]).toArray).toArray
    a.insert(b, 1)
    check a.len == 2
    check $a == "[x, y]"
    check a.dictionary.len == 2
    a.add(toValue("x"))
    check a.dictionary.len == 2
    a.delete(1)
    check $a == "[x, x]"

  ltest "dense union insert appends to members":
    var c1 = arr([1'i32, 2])
    var c2 = newStringArray(@["a", "b"]).toArray
    var u = newDenseUnionArray(@[c1, c2], [int8 0, 1], [int32 0, 1]).toArray
    var u2 = newDenseUnionArray(@[c1, c2], [int8 1, 0], [int32 0, 0]).toArray
    u.insert(u2, 1)
    check u.len == 4
    check $u == "[1, a, 1, b]"
    u.deleteRange(1, 2)
    check u.len == 2

  ltest "run-end insert/delete across runs":
    var re = runEndEncode(arr([1'i32, 1, 2, 2]), int16).toArray
    var re2 = runEndEncode(arr([5'i32, 5, 5]), int16).toArray
    re.insert(re2, 1)
    check re.len == 7
    check $re == "[1, 5, 5, 5, 1, 2, 2]"
    re.deleteRange(1, 3)
    check $re == "[1, 1, 2, 2]"
    re.delete(0 .. 1)
    check re.len == 2

suite "Decimal and interval payloads for every width":
  ltest "decimal32/64/128/256 read back":
    var d32 = newDecimalArray[int32]([1'i32, 2], 9, 2).toArray
    check d32[0].decScale == 2
    check d32[0].decVal == toInt256(1)
    var d64 = newDecimalArray[int64]([3'i64], 18, 4).toArray
    check d64[0].decScale == 4
    var d128 = newDecimalArray[Int128]([toInt128(4)], 38, 1).toArray
    check d128[0].decVal == toInt256(4)
    var d256 = newDecimalArray[Int256]([toInt256(5)], 76, 3).toArray
    check d256[0].decVal == toInt256(5)
    for d in [d32, d64, d128, d256]:
      discard $d

  ltest "interval payloads":
    var dt = newPrimitiveArray[DaysTimeInterval]([DaysTimeInterval(days: 1, milliseconds: 2)]).toArray
    check dt[0].daysTimeVal.days == 1
    var mdn = newPrimitiveArray[MonthDayNanoInterval]([MonthDayNanoInterval(months: 3)]).toArray
    check mdn[0].mdnVal.months == 3
    check $mdn[0] == "3M0d0ns"

  ltest "fixed-size binary payload read of every width":
    for w in [1, 2, 4, 8, 16]:
      var data = newSeq[seq[byte]](2)
      data[0] = newSeq[byte](w)
      data[1] = newSeq[byte](w)
      for i in 0 ..< w:
        data[0][i] = byte(i)
        data[1][i] = byte(255 - i)
      var a = newFixedSizeBinaryArray(data, w).toArray
      check a[0].bytesVal.len == w
      check a[1].bytesVal.len == w
      check a[0].bytesVal[0] == chr(0)
      discard $a

suite "Validity fast paths":
  ltest "equalArrays compares bit-packed bools":
    var a = newPrimitiveArray[bool]([true, false, true]).toArray
    var b = newPrimitiveArray[bool]([true, false, true]).toArray
    check a == b
    var b2 = newPrimitiveArray[bool]([true, true, true]).toArray
    check not (a == b2)
    var n1 = newPrimitiveArray[bool]([some(true), none(bool)]).toArray
    var n2 = newPrimitiveArray[bool]([some(true), none(bool)]).toArray
    check n1 == n2
    var n3 = newPrimitiveArray[bool]([some(true), some(false)]).toArray
    check not (n1 == n3)

  ltest "fixed-width equality with nulls in different places":
    var a = newPrimitiveArray[int32]([some(1'i32), none(int32)]).toArray
    var b = newPrimitiveArray[int32]([none(int32), some(1'i32)]).toArray
    check not (a == b)

  ltest "addOffsetChecked bounds":
    check addOffsetChecked(0'i32, 5) == 5'i32
    expect ValueError:
      discard addOffsetChecked(high(int32), 1)
    check addOffsetChecked(int64(5), -2) == 3'i64
    expect ValueError:
      discard addOffsetChecked(high(int64), 1)
