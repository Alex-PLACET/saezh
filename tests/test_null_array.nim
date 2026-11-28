## All-null arrays.

import std/[unittest, sequtils]
import saezh
import ./helpers

suite "NullArray":
  ltest "construction and access":
    var a = newNullArray(3)
    check a.len == 3
    check a.nullCount == 3
    check a.dataType == dataType(dtNull)
    check a[0].kind == dtNull
    check a[2].isNull
    check a[^1].kind == dtNull
    expect IndexDefect:
      discard a[3]
    check $a == "[null, null, null]"
    check toSeq(a.items).len == 3
    check toSeq(a.pairs).len == 3

  ltest "setLen":
    var a = newNullArray(2)
    a.setLen(5)
    check a.len == 5
    check a.nullCount == 5
    a.setLen(1)
    check a.len == 1

  ltest "copy and slice":
    var a = newNullArray(4)
    var b = a
    check b == a
    var s = a[1 .. 2]
    check s.len == 2
    check s.offset == 1
    check s.nullCount == 2
    check $s == "[null, null]"
