## Struct layout: field access by index/name, field add/set/pop, null rows.

import std/[unittest, options, sequtils]
import saezh
import ./helpers

proc named(t: typedesc, vals: seq): Array =
  discard

suite "StructArray":
  ltest "construction and names":
    var f1 = newPrimitiveArray[int32]([1'i32, 2]).toArray
    f1.name = "a"
    var f2 = newStringArray(@["x", "y"]).toArray
    f2.name = "b"
    var s = newStructArray(@[f1, f2])
    check s.len == 2
    check s.fieldCount == 2
    check s.fieldNames == @["a", "b"]
    check $s.field(0) == "[1, 2]"
    check $s.field("a") == "[1, 2]"
    expect KeyError:
      discard s.field("zzz")
    expect IndexDefect:
      discard s.field(5)
    expect ValueError:
      var g1 = newPrimitiveArray[int32]([1'i32]).toArray
      var g2 = newPrimitiveArray[int32]([1'i32, 2]).toArray
      discard newStructArray(@[g1, g2])

  ltest "zero-field struct":
    var s = newStructArray(newSeq[Array](), [true, false])
    check s.len == 2
    check s.fieldCount == 0

  ltest "Value access and writes":
    var f1 = newPrimitiveArray[int32]([1'i32, 2]).toArray
    f1.name = "a"
    var f2 = newStringArray(@["x", "y"]).toArray
    f2.name = "b"
    var s = newStructArray(@[f1, f2])
    check $s[0] == "{a: 1, b: x}"
    check $s == "[{a: 1, b: x}, {a: 2, b: y}]"
    s.add(structValue(@["a", "b"], @[toValue(3'i32), toValue("z")]))
    check s.len == 3
    check $s[2] == "{a: 3, b: z}"
    s.insert(structValue(@["a", "b"], @[toValue(0'i32), toValue("w")]), 0)
    check $s[0] == "{a: 0, b: w}"
    expect ValueError:
      s.add(structValue(@["a"], @[toValue(1'i32)]))
    s.delete(0)
    check s.len == 3
    s[0] = structValue(@["a", "b"], @[toValue(9'i32), toValue("q")])
    check $s[0] == "{a: 9, b: q}"

  ltest "null row insertion writes child nulls":
    var f1 = newPrimitiveArray[int32]([1'i32, 2]).toArray
    f1.name = "a"
    var s = newStructArray(@[f1])
    s.add(nullValue())
    check s.len == 3
    check s.isNull(2)
    check s.field(0).len == 3
    check s.field(0).isNull(2)

  ltest "add/set/pop fields":
    var f1 = newPrimitiveArray[int32]([1'i32, 2]).toArray
    f1.name = "a"
    var s = newStructArray(@[f1])
    var f2 = newStringArray(@["x", "y"]).toArray
    f2.name = "b"
    s.addField(f2)
    check s.fieldCount == 2
    expect ValueError:
      s.addField(newPrimitiveArray[int32]([1'i32]).toArray)
    var f3 = newPrimitiveArray[float64]([1.0'f64, 2.0]).toArray
    f3.name = "c"
    s.setField(1, f3)
    check s.fieldNames == @["a", "c"]
    expect ValueError:
      s.setField(0, newPrimitiveArray[int32]([1'i32]).toArray)
    let popped = s.popFields(1)
    check popped.len == 1
    check s.fieldCount == 1

  ltest "setLen and sliced mutation":
    var f1 = newPrimitiveArray[int32]([1'i32, 2]).toArray
    f1.name = "a"
    var s = newStructArray(@[f1])
    s.setLen(4)
    check s.len == 4
    check s.isNull(3)
    var sl = s[1 .. 2]
    check sl.len == 2
    expect ValueError:
      sl.setNull(0)

  ltest "copy and equality":
    var f1 = newPrimitiveArray[int32]([1'i32, 2]).toArray
    f1.name = "a"
    var s = newStructArray(@[f1])
    var c = s
    check c == s
    c[0] = structValue(@["a"], @[toValue(9'i32)])
    check $s[0] == "{a: 1}"
    check $c[0] == "{a: 9}"
    var duplicated = newStructArray(@[f1, f1])
    check duplicated.fieldNames == @["a", "a"]
