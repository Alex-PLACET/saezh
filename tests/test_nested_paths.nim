## Null rows, validity materialisation and validation failures in the nested
## `insertRange`/`deleteRange`/`fromValues` implementations.
import std/[unittest, options]
import saezh
import saezh/ops
import ./helpers

proc arr[T](vals: openArray[T]): Array = newPrimitiveArray[T](@vals).toArray

suite "list insert with nulls on both sides":
  ltest "null destination materialises validity, null source splices it":
    var child = arr([1'i32, 2, 3])
    var dst = newListArray(child, [0, 1, 3], [true, true]).toArray
    var src = newListArray(child, [0, 1, 2], [false, true]).toArray
    dst.insertRange(1, src, 0, 2)
    check dst.len == 4
    check dst.isNull(1)
    check not dst.isNull(2)
    check dst.nullCount == 1
    dst.deleteRange(1, 1)
    check dst.nullCount == 0

  ltest "inserting an all-valid source into a destination with nulls":
    var child = arr([1'i32, 2])
    var dst = newListArray(child, [0, 1, 2], [false, true]).toArray
    var src = newListArray(child, [0, 1]).toArray
    dst.insertRange(0, src, 0, 1)
    check dst.len == 3
    check not dst.isNull(0)
    check dst.isNull(1)
    check dst.nullCount == 1

  ltest "list view insert with a null source element":
    var child = arr([1'i32, 2, 3])
    var dst = newListViewArray(child, [0], [2]).toArray
    var src = newListViewArray(child, [2], [1], [false]).toArray
    dst.insertRange(1, src, 0, 1)
    check dst.len == 2
    check dst.isNull(1)
    dst.deleteRange(1, 1)
    check dst.len == 1

  ltest "large list null splice":
    var child = arr([1'i32, 2])
    var dst = newLargeListArray(child, [0, 2]).toArray
    var src = newLargeListArray(child, [0, 1], [false]).toArray
    dst.insertRange(1, src, 0, 1)
    check dst.isNull(1)
    check dst.nullCount == 1

suite "fixed-size list and struct null rows":
  ltest "fixed-size list insert of a null row keeps child slots":
    var child = arr([1'i32, 2])
    var dst = newFixedSizeListArray(child, 2).toArray
    var src = newFixedSizeListArray(arr([9'i32, 8]), 2, [false]).toArray
    dst.insertRange(1, src, 0, 1)
    check dst.len == 2
    check dst.isNull(1)
    check dst.children[0].len == 4

  ltest "struct insert with nulls on both sides":
    var f = arr([1'i32, 2])
    f.name = "a"
    var dst = newStructArray(@[f], [false, true]).toArray
    var src = newStructArray(@[arr([3'i32])], [false]).toArray
    dst.insertRange(1, src, 0, 1)
    check dst.len == 3
    check dst.isNull(1)
    check dst.nullCount == 2
    dst.deleteRange(0, 1)
    check dst.nullCount == 1

  ltest "struct fromValues rejects a wrong field count":
    var f = arr([1'i32, 2])
    f.name = "a"
    var g = arr([3'i32])
    g.name = "b"
    var tmpl = newEmptyArray(dataType(dtStruct), @[f, g])
    expect ValueError:
      discard fromValues(tmpl, [structValue(@["a"], @[toValue(1'i32)])])
    let ok = fromValues(tmpl, [structValue(@["a", "b"],
                                            @[toValue(1'i32), toValue(2'i32)])])
    check ok.len == 1
    check $ok[0] == "{a: 1, b: 2}"

suite "map nulls and fromValues":
  ltest "map insert with a null row":
    var keys = newStringArray(@["a", "b"]).toArray
    var vals = arr([1'i32, 2])
    var dst = newMapArray(keys, vals, [0, 1, 2]).toArray
    var src = newMapArray(newStringArray(@["z"]).toArray, arr([9'i32]),
                          [0, 0, 1], [false, true]).toArray
    dst.insertRange(1, src, 0, 2)
    check dst.len == 4
    check dst.isNull(1)
    check not dst.isNull(2)
    dst.deleteRange(1, 1)
    check dst.len == 3

  ltest "map fromValues builds entries and names children":
    var keys = newStringArray(newSeq[string]()).toArray
    var vals = arr(newSeq[int32]())
    var entries = newArrayFromBuffers(dataType(dtStruct), 0, @[newBuffer(0)],
                                      @[keys, vals])
    var tmpl = newEmptyArray(dataType(dtMap), @[entries])
    let m = fromValues(tmpl, [
      mapValue(@[toValue("a"), toValue("b")],
               @[toValue(1'i32), toValue(2'i32)]),
      nullValue()])
    check m.len == 2
    check $m[0] == "{a: 1, b: 2}"
    check m.isNull(1)
    check m.children[0].name == "entries"

  ltest "map fromValues rejects mismatched keys and values":
    var keys = newStringArray(newSeq[string]()).toArray
    var vals = arr(newSeq[int32]())
    var entries = newArrayFromBuffers(dataType(dtStruct), 0, @[newBuffer(0)],
                                      @[keys, vals])
    var tmpl = newEmptyArray(dataType(dtMap), @[entries])
    expect ValueError:
      discard fromValues(tmpl, [mapValue(@[toValue("a")], @[])])

suite "offsetsFromSizes":
  ltest "accumulates and rejects negatives":
    check offsetsFromSizes(@[1, 2, 3]) == @[0, 1, 3, 6]
    check offsetsFromSizes(@[]) == @[0]
    check offsetsFromSizes(@[0, 0]) == @[0, 0, 0]
    expect ValueError:
      discard offsetsFromSizes(@[1, -1])

suite "int32 list paths (small offsets)":
  ltest "list insert into a destination with nulls":
    var child = arr([1'i32, 2, 3, 4])
    var dst = newListArray(child, [0, 2, 4], [false, true]).toArray
    var src = newListArray(child, [0, 1, 2], [true, false]).toArray
    dst.insertRange(1, src, 0, 2)
    check dst.len == 4
    check not dst.isNull(1)
    check dst.isNull(2)
    check dst.nullCount == 2
    dst.deleteRange(1, 2)
    check dst.len == 2
    check dst.nullCount == 1

  ltest "list insert of an all-valid source into a null destination":
    var child = arr([1'i32, 2])
    var dst = newListArray(child, [0, 1, 2], [false, true]).toArray
    var src = newListArray(child, [0, 1]).toArray
    dst.insertRange(0, src, 0, 1)
    check dst.len == 3
    check not dst.isNull(0)
    check dst.isNull(1)

  ltest "list delete removes the child slice":
    var child = arr([1'i32, 2, 3, 4, 5])
    var l = newListArray(child, [0, 2, 4, 5]).toArray
    l.deleteRange(1, 1)
    check $l == "[[1, 2], [5]]"
    check l.children[0].len == 3
    l.deleteRange(0, 1)
    check l.len == 1

  ltest "map insert with int32 offsets and nulls":
    var keys = newStringArray(@["a", "b"]).toArray
    var vals = arr([1'i32, 2])
    var dst = newMapArray(keys, vals, [0, 1, 2]).toArray
    var src = newMapArray(newStringArray(@["z"]).toArray, arr([9'i32]),
                          [0, 0, 1], [false, true]).toArray
    dst.insertRange(0, src, 0, 2)
    check dst.len == 4
    check dst.isNull(0)
    check $dst[1] == "{z: 9}"
    dst.deleteRange(0, 2)
    check $dst == "[{a: 1}, {b: 2}]"

  ltest "list view fromValues with a null element":
    var tmpl = newEmptyArray(dataType(dtListView), @[arr([1'i32])])
    let lv = fromValues(tmpl, [listValue(@[toValue(1'i32)]), nullValue()])
    check lv.len == 2
    check lv.isNull(1)
    var ltmpl = newEmptyArray(dataType(dtLargeListView), @[arr([1'i32])])
    let llv = fromValues(ltmpl, [listValue(@[toValue(2'i32)]), nullValue()])
    check llv.len == 2
    check llv.isNull(1)
