## Sparse and dense unions: type ids, members, writes and slicing.

import std/[unittest, options, sequtils]
import saezh
import ./helpers

proc ints(): Array = newPrimitiveArray[int32]([1'i32, 2]).toArray
proc strs(): Array = newStringArray(@["a", "b"]).toArray

suite "UnionArray":
  ltest "sparse constructor":
    var u = newSparseUnionArray(@[ints(), strs()], [int8 0, 1])
    check u.len == 2
    check not u.isDense
    check u.childCount == 2
    check u.childTypeIds == @[int8 0, 1]
    check u.typeId(0) == 0'i8
    check u.childIndex(1) == 1
    check $u == "[1, b]"
    check u.child(0).len == 2
    expect IndexDefect:
      discard u.child(5)

  ltest "sparse explicit type ids":
    var u = newSparseUnionArray(@[ints(), strs()], [int8 5, 7], [int8 5, 7])
    check u.childTypeIds == @[int8 5, 7]
    check u.typeId(0) == 5'i8
    check u.typeId(1) == 7'i8
    check u.childIndex(1) == 1
    expect ValueError:
      discard newSparseUnionArray(@[ints(), strs()], [int8 9], [int8 5, 7])
    expect ValueError:
      discard newSparseUnionArray(@[ints(), strs()], [int8 5, 7], [int8 5])

  ltest "sparse invalid inputs":
    var short = newPrimitiveArray[int32]([1'i32]).toArray
    expect ValueError:
      discard newSparseUnionArray(@[short, strs()], [int8 0, 1])
    expect ValueError:
      discard newSparseUnionArray(@[ints(), strs()], [int8 3])

  ltest "dense constructor":
    var u = newDenseUnionArray(@[ints(), strs()], [int8 0, 1], [int32 0, 1])
    check u.isDense
    check $u == "[1, b]"
    expect ValueError:
      discard newDenseUnionArray(@[ints(), strs()], [int8 0], [int32 5])
    expect ValueError:
      discard newDenseUnionArray(@[ints(), strs()], [int8 0], [int32 0, 0])

  ltest "null member element":
    var c1 = newPrimitiveArray[int32]([1'i32, 0]).toArray
    c1.children = @[]
    var withNull = newPrimitiveArray[int32]([some(1'i32), none(int32)]).toArray
    var u = newSparseUnionArray(@[withNull, strs()], [int8 0, 0])
    check u.len == 2
    check u.isNull(1)
    check u.nullCount == 0

  ltest "writes with explicit type id":
    var u = newSparseUnionArray(@[ints(), strs()], [int8 0, 1])
    u.add(0'i8, toValue(9'i32))
    check u.len == 3
    check $u[2] == "9"
    u.insert(1'i8, toValue("z"), 0)
    check $u[0] == "z"
    u.set(0, 0'i8, toValue(42'i32))
    check $u[0] == "42"
    expect ValueError:
      u.add(9'i8, toValue(1'i32))
    u.delete(0)
    check u.len == 3
    u.setLen(1)
    check u.len == 1

  ltest "add(v) picks the first compatible member":
    var u = newSparseUnionArray(@[ints(), strs()], [int8 0, 1])
    u.add(toValue("txt"))
    check $u[2] == "txt"
    u.add(nullValue())
    check u.len == 4
    check u.isNull(3)
    var onlyInts = newSparseUnionArray(@[ints()], [int8 0, 0])
    expect ValueError:
      onlyInts.add(toValue("not an int"))

  ltest "sliced read and mutation":
    var u = newSparseUnionArray(@[ints(), strs()], [int8 0, 1])
    var s = u[1 .. 1]
    check s.len == 1
    check $s[0] == "b"
    expect ValueError:
      s.add(0'i8, toValue(1'i32))

  ltest "copy and equality":
    var u = newSparseUnionArray(@[ints(), strs()], [int8 0, 1])
    var c = u
    check c == u
    c[0] = toValue("q")
    check $u[0] == "1"
    check $c[0] == "q"
