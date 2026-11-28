## Schema and array diff messages used by the integration harness.

import std/[unittest, strutils]
import saezh
import saezh/integration/compare
import ./helpers

proc intArr(vals: seq[int32], name = ""): Array =
  newPrimitiveArray[int32](vals, name = name).toArray

suite "schemaDiff":
  ltest "equal schemas produce no diff":
    var a = intArr(@[1'i32], name = "x")
    check schemaDiff("P", a, a) == ""

  ltest "format difference":
    var a = intArr(@[1'i32])
    var b = newPrimitiveArray[float32]([1.0'f32]).toArray
    let d = schemaDiff("P", a, b)
    check d.len > 0
    check "format differs" in d

  ltest "child name difference":
    var f1 = intArr(@[1'i32], name = "a")
    var g1 = intArr(@[1'i32], name = "b")
    var s1 = newStructArray(@[f1]).toArray
    var s2 = newStructArray(@[g1]).toArray
    let d = schemaDiff("P", s1, s2)
    check "name differs" in d

  ltest "metadata difference":
    var a = intArr(@[1'i32])
    a.metadata = @[("k", "v")]
    var b = intArr(@[1'i32])
    check "metadata differs" in schemaDiff("P", a, b)
    check "metadata differs" in schemaDiff("P", b, a)

  ltest "flags difference":
    var a = intArr(@[1'i32])
    a.flags = {afDictionaryOrdered}
    var b = intArr(@[1'i32])
    check "flags differ" in schemaDiff("P", a, b)
    check "DICTIONARY_ORDERED" in schemaDiff("P", a, b)
    var c = intArr(@[1'i32])
    c.flags = {afMapKeysSorted}
    check "MAP_KEYS_SORTED" in schemaDiff("P", c, b)

  ltest "children count difference":
    var f1 = intArr(@[1'i32], name = "a")
    var s1 = newStructArray(@[f1]).toArray
    var s2 = newStructArray(@[f1, f1]).toArray
    check "children count differs" in schemaDiff("P", s1, s2)

  ltest "dictionary difference":
    var d1 = newDictionaryArray[int32]([0'i32],
      newStringArray(@["x"]).toArray).toArray
    var d2 = newDictionaryArray[int32]([0'i32],
      newStringArray(@["x"]).toArray).toArray
    check schemaDiff("P", d1, d2) == ""
    d2.dict[0].name = "other"
    check schemaDiff("P", d1, d2) == ""

  ltest "dictionary flag difference":
    var d1 = newDictionaryArray[int32]([0'i32],
      newStringArray(@["x"]).toArray, ordered = true).toArray
    var d2 = newDictionaryArray[int32]([0'i32],
      newStringArray(@["x"]).toArray).toArray
    check "flags differ" in schemaDiff("P", d1, d2)
    check "DICTIONARY_ORDERED" in schemaDiff("P", d1, d2)

suite "arrayDiff":
  ltest "equal arrays":
    var a = intArr(@[1'i32, 2])
    check arrayDiff("B", a, a) == ""

  ltest "null count mismatch":
    var a = newPrimitiveArray[int32]([some(1'i32), none(int32)]).toArray
    var b = newPrimitiveArray[int32]([1'i32, 2]).toArray
    let d = arrayDiff("B", a, b)
    check "null count mismatch" in d

  ltest "length mismatch":
    var a = intArr(@[1'i32])
    var b = intArr(@[1'i32, 2])
    check "length mismatch" in arrayDiff("B", a, b)

  ltest "type mismatch":
    var a = intArr(@[1'i32])
    var b = newStringArray(@["x"]).toArray
    check "type mismatch" in arrayDiff("B", a, b)

  ltest "value mismatch":
    var a = intArr(@[1'i32, 5])
    var b = intArr(@[1'i32, 6])
    let d = arrayDiff("B", a, b)
    check "value mismatch at index 1" in d
