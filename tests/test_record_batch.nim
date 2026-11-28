## Record batches: constructors, column access, struct conversion, export.

import std/[unittest, options, strutils]
import saezh
import ./helpers

suite "RecordBatch":
  ltest "constructors":
    var rb = newRecordBatch(@["a", "b"],
      @[newPrimitiveArray[int32]([1'i32, 2]).toArray,
        newStringArray(@["x", "y"]).toArray],
      name = "rb", metadata = [("k", "v")])
    check rb.numColumns == 2
    check rb.numRows == 2
    check rb.columnNames == @["a", "b"]
    check rb.name == "rb"
    check rb.metadata == @[("k", "v")]
    expect ValueError:
      discard newRecordBatch(@["a"],
        @[newPrimitiveArray[int32]([1'i32]).toArray,
          newPrimitiveArray[int32]([2'i32]).toArray])
    expect ValueError:
      discard newRecordBatch(@["a", "b"],
        @[newPrimitiveArray[int32]([1'i32]).toArray,
          newPrimitiveArray[int32]([2'i32, 3]).toArray])

  ltest "accessors and KeyError":
    var rb = newRecordBatch(@["a", "b"],
      @[newPrimitiveArray[int32]([1'i32]).toArray,
        newStringArray(@["x"]).toArray])
    check rb.contains("a")
    check not rb.contains("z")
    check rb.columnName(1) == "b"
    check $rb["a"] == "[1]"
    check $rb[1] == "[x]"
    check rb.columns.len == 2
    expect KeyError:
      discard rb["zzz"]
    expect IndexDefect:
      discard rb[5]

  ltest "add columns":
    var rb = newRecordBatch(@["a"],
      @[newPrimitiveArray[int32]([1'i32, 2]).toArray])
    rb.add("b", newStringArray(@["x", "y"]).toArray)
    check rb.numColumns == 2
    expect ValueError:
      rb.add("c", newPrimitiveArray[int32]([1'i32]).toArray)
    var named = newStringArray(@["p", "q"], name = "n").toArray
    rb.add(named)
    check rb.columnNames == @["a", "b", "n"]

  ltest "duplicate names keep first lookup":
    var rb = newRecordBatch(@["a", "a"],
      @[newPrimitiveArray[int32]([1'i32]).toArray,
        newPrimitiveArray[int32]([2'i32]).toArray])
    check $rb["a"] == "[1]"

  ltest "struct conversion round trip":
    var rb = newRecordBatch(@["a", "b"],
      @[newPrimitiveArray[int32]([1'i32, 2]).toArray,
        newStringArray(@["x", "y"]).toArray])
    var s = toStructArray(rb)
    check s.len == 2
    check s.fieldCount == 2
    check s.name == rb.name
    var back = toRecordBatch(s)
    check back.numRows == 2
    check back.columnNames == @["a", "b"]

  ltest "export/import round trip":
    var rb = newRecordBatch(@["a", "b"],
      @[newPrimitiveArray[int32]([1'i32, 2]).toArray,
        newStringArray(@["x", "y"]).toArray])
    var ex = exportRecordBatch(rb)
    var sch = ex.schema
    let imported = importArrow(ex.array, sch)
    check imported.len == 2
    check imported.children.len == 2
    check imported.children[0].name == "a"
    check $imported == "[{a: 1, b: x}, {a: 2, b: y}]"

  ltest "copy and equality":
    var a = newRecordBatch(@["x"],
      @[newPrimitiveArray[int32]([1'i32]).toArray])
    var b = newRecordBatch(@["x"],
      @[newPrimitiveArray[int32]([1'i32]).toArray])
    check a == b
    var c = newRecordBatch(@["x"],
      @[newPrimitiveArray[int32]([2'i32]).toArray])
    check not (a == c)
    var d = newRecordBatch(@["y"],
      @[newPrimitiveArray[int32]([1'i32]).toArray])
    check not (a == d)

  ltest "string form":
    var rb = newRecordBatch(@["a", "b"],
      @[newPrimitiveArray[int32]([1'i32, 2]).toArray,
        newStringArray(@["x", "y"]).toArray])
    check $rb == "a | b\n1 | x\n2 | y"
