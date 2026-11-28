## Overload coverage for the optional (`Option[...]`) constructors and the
## array/slice insert and delete variants of each wrapper family.

import std/[unittest, options, sequtils]
import saezh
import ./helpers

suite "VarBinary optional overloads":
  ltest "every constructor and alias":
    var a = newStringArray(@[some("a"), none(string), some("")])
    check a.len == 3
    check a.isNull(1)
    var b = newLargeStringArray(@[some("a"), none(string)])
    check b.len == 2
    var c = newBinaryArray(@[some(@[byte 1]), none(seq[byte])])
    check c.len == 2
    var d = newLargeBinaryArray(@[some(@[byte 1]), none(seq[byte])])
    check d.len == 2
    var e = newStringArray(@["x"], validity = [false])
    check e.isNull(0)
    var f = newLargeStringArray(@["x"], validity = [true])
    check not f.isNull(0)
    var g = newBinaryArray(@[@[byte 1]], validity = [false])
    check g.isNull(0)
    var h = newLargeBinaryArray(@[@[byte 1]], validity = [true])
    check not h.isNull(0)

  ltest "validity mismatch raises":
    expect ValueError:
      discard newStringArray(@["a", "b"], validity = [true])

  ltest "insert with arrays and slices of every overload":
    var a = newStringArray(@["a", "b"])
    a.insert(@[some("x"), none(string)], 1)
    check a.len == 4
    a.insert(@["y"], 0)
    check a[0].get == "y"
    var b = newBinaryArray(@[@[byte 1]])
    b.insert(@[some(@[byte 2])], 0)
    check b[0].get == @[byte 2]
    b.insert(@[@[byte 3]], 0)
    check b[0].get == @[byte 3]

  ltest "slice deletes with explicit ranges":
    var a = newStringArray(@["a", "b", "c", "d"])
    a.delete(1 .. 2)
    check a.len == 2
    expect IndexDefect:
      a.delete(0 .. 9)
    var b = newLargeStringArray(@["a", "b", "c"])
    b.delete(0 .. 0)
    check b.len == 2
    var c = newBinaryArray(@[@[byte 1], @[byte 2], @[byte 3]])
    c.delete(0 .. 1)
    check c.len == 1
    var d = newLargeBinaryArray(@[@[byte 1], @[byte 2]])
    d.delete(0 .. 0)
    check d.len == 1

  ltest "add/insert Options for the large aliases":
    var a = newLargeStringArray(newSeq[Option[string]]())
    a.add(some("x"))
    a.add(none(string))
    check a.len == 2
    a.insert(some("y"), 0)
    check a[0].get == "y"
    var b = newLargeBinaryArray(newSeq[Option[seq[byte]]]())
    b.add(some(@[byte 1]))
    b.add(none(seq[byte]))
    check b.len == 2

suite "View array optional overloads":
  ltest "all constructors":
    var a = newStringViewArray(@[some("a"), none(string)])
    check a.len == 2
    var b = newBinaryViewArray(@[some(@[byte 1]), none(seq[byte])])
    check b.len == 2
    var c = newStringViewArray(@["x"], validity = [false])
    check c.isNull(0)
    var d = newBinaryViewArray(@[@[byte 1]], validity = [true])
    check not d.isNull(0)

  ltest "insert/delete/openArray overloads":
    var a = newStringViewArray(@["a", "b"])
    a.insert(@[some("x")], 0)
    check a[0].get == "x"
    a.insert(@["y"], 0)
    check a[0].get == "y"
    a.delete(0 .. 1)
    check a.len == 2
    expect IndexDefect:
      a.delete(0 .. 5)
    var b = newBinaryViewArray(@[@[byte 1]])
    b.insert(@[some(@[byte 2])], 0)
    check b[0].get == @[byte 2]
    b.insert(@[@[byte 3]], 0)
    check b[0].get == @[byte 3]

suite "Fixed-size binary optional overloads":
  ltest "Options, insert variants, slice delete":
    var a = newFixedSizeBinaryArray(@[some(@[byte 1, 2]), none(seq[byte])], 2)
    check a.len == 2
    check a.isNull(1)
    a.insert(@[some(@[byte 3, 4])], 0)
    check a[0].get == @[byte 3, 4]
    a.insert(@[@[byte 5, 6]], 0)
    check a[0].get == @[byte 5, 6]
    a.delete(0 .. 1)
    check a.len == 2
    expect IndexDefect:
      a.delete(0 .. 9)
    var b = newFixedSizeBinaryArray(newSeq[Option[seq[byte]]](), 2)
    b.add(some(@[byte 7, 8]))
    check b.len == 1

suite "Decimal optional overloads":
  ltest "Option element and insert/delete variants":
    var a = newDecimalArray[int64](@[some(1'i64), none(int64)], 18, 2)
    check a.len == 2
    check a.isNull(1)
    a.insert(@[some(Decimal[int64](value: 3'i64, scale: 2))], 0)
    check a.len == 3
    a.insert(@[Decimal[int64](value: 4'i64, scale: 2)], 0)
    check a.len == 4
    a.delete(0 .. 1)
    check a.len == 2
    expect IndexDefect:
      a.delete(0 .. 9)
    a.add(@[Decimal[int64](value: 5'i64, scale: 2)])
    check a.len == 3
    a.add(@[some(Decimal[int64](value: 6'i64, scale: 2))])
    check a.len == 4

suite "Primitive optional overloads":
  ltest "insert/add openArray variants and slice delete":
    var a = newPrimitiveArray[int32]([1'i32, 2])
    a.insert(@[3'i32], 0)
    check a[0].get == 3
    a.insert(@[some(4'i32), none(int32)], 0)
    check a.len == 5
    a.delete(0 .. 1)
    check a.len == 3
    expect IndexDefect:
      a.delete(0 .. 99)
    a.add(@[some(7'i32)])
    check a.len == 4
