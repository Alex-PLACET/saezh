## The five list kinds: constructors, bounds, views, nested lists and writes.

import std/[unittest, options, sequtils]
import saezh
import ./helpers

proc intChild(n: int): Array =
  var vals = newSeq[int32](n)
  for i in 0 ..< n:
    vals[i] = int32(i)
  newPrimitiveArray[int32](vals).toArray

suite "ListArray":
  ltest "constructors and invalid inputs":
    var l = newListArray(intChild(3), [0, 2, 3])
    check l.len == 2
    check l.dataType == dataType(dtList)
    check l.child.len == 3
    expect ValueError:
      discard newListArray(intChild(3), [0, 2, 1])
    expect ValueError:
      discard newListArray(intChild(3), [0, 5])
    expect ValueError:
      discard newListArray(intChild(3), [])
    var ll = newLargeListArray(intChild(3), [0, 1, 3])
    check ll.dataType == dataType(dtLargeList)
    var lv = newListViewArray(intChild(3), [0, 1], [1, 2])
    check lv.len == 2
    expect ValueError:
      discard newListViewArray(intChild(3), [0], [1, 2])
    expect ValueError:
      discard newListViewArray(intChild(3), [1], [5])
    var fl = newFixedSizeListArray(intChild(6), 3)
    check fl.len == 2
    check fl.listSize == 3
    expect ValueError:
      discard newFixedSizeListArray(intChild(5), 3)
    expect ValueError:
      discard newFixedSizeListArray(intChild(3), 0)

  ltest "access with nested nulls":
    var child = newPrimitiveArray[int32]([1'i32, 2, 3, 4]).toArray
    var l = newListArray(child, [0, 2, 2, 4], [true, false, true])
    check l.len == 3
    check l.nullCount == 1
    check $l[0] == "[1, 2]"
    check l.isNull(1)
    check $l[2] == "[3, 4]"
    check $l == "[[1, 2], null, [3, 4]]"
    check l.bounds(0) == 0 ..< 2
    check l.bounds(2) == 2 ..< 4

  ltest "addList / insertList":
    var l = newListArray(intChild(0), [0])
    l.addList(intChild(2))
    check l.len == 1
    check $l[0] == "[0, 1]"
    l.insertList(intChild(1), 0)
    check $l[0] == "[0]"
    expect ValueError:
      l.addList(newStringArray(@["x"]).toArray)

  ltest "Value writes":
    var l = newListArray(intChild(0), [0])
    l.add(listValue(@[toValue(5'i32), toValue(6'i32)]))
    check $l[0] == "[5, 6]"
    l.insert(listValue(@[toValue(7'i32)]), 0)
    check $l[0] == "[7]"
    l[0] = listValue(@[toValue(8'i32), toValue(9'i32)])
    check $l[0] == "[8, 9]"
    l.setNull(1)
    check l.isNull(1)
    l.delete(0)
    check l.len == 1
    l.setLen(3)
    check l.len == 3
    check l.isNull(2)

  ltest "fixed-size list nulls occupy child slots":
    var child = newPrimitiveArray[int32]([1'i32, 2, 3]).toArray
    var l = newFixedSizeListArray(child, 3, [false])
    check l.len == 1
    check l.isNull(0)
    check l.child.len == 3

  ltest "nested list of list":
    var inner = newListArray(intChild(2), [0, 1, 2]).toArray
    var outer = newListArray(inner, [0, 1, 2])
    check $outer == "[[[0]], [[1]]]"

  ltest "list view with overlapping and out-of-order reads":
    var child = newPrimitiveArray[int32]([10'i32, 20, 30]).toArray
    var l = newListViewArray(child, [2, 0, 1], [1, 2, 2])
    check $l[0] == "[30]"
    check $l[1] == "[10, 20]"
    check $l[2] == "[20, 30]"

  ltest "sliced read and sliced mutation":
    var child = newPrimitiveArray[int32]([1'i32, 2, 3, 4]).toArray
    var l = newListArray(child, [0, 1, 2, 3, 4])
    var s = l[1 .. 2]
    check s.len == 2
    check $s[0] == "[2]"
    expect ValueError:
      s.setNull(0)
    expect ValueError:
      s.add(listValue(@[toValue(1'i32)]))

  ltest "copy and move":
    var child = newPrimitiveArray[int32]([1'i32, 2]).toArray
    var l = newListArray(child, [0, 1, 2])
    var c = l
    check c == l
    c[0] = listValue(@[toValue(9'i32)])
    check $l[0] == "[1]"
    check $c[0] == "[9]"
