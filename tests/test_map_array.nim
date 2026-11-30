## Map layout: canonical child names, bounds, lookups and writes.

import std/[unittest, options, sequtils]
import saezh
import ./helpers

suite "MapArray":
  ltest "construction and canonical names":
    var m = newMapArray(newStringArray(@["k1", "k2"]).toArray,
                        newPrimitiveArray[int32]([1'i32, 2]).toArray, [0, 1, 2])
    check m.len == 2
    check m.dataType == dataType(dtMap)
    check m.entries.name == "entries"
    check m.mapKeys.name == "key"
    check m.mapItems.name == "value"
    check not m.keysSorted
    check m.bounds(0) == 0 ..< 1
    check m.bounds(1) == 1 ..< 2
    var sorted = newMapArray(newStringArray(@["a"]).toArray,
                             newPrimitiveArray[int32]([1'i32]).toArray,
                             [0, 1], keysSorted = true)
    check sorted.keysSorted
    expect ValueError:
      discard newMapArray(newStringArray(@["a"]).toArray,
                          newPrimitiveArray[int32]([1'i32]).toArray, [0, 2])

  ltest "Value access and lookup":
    var m = newMapArray(newStringArray(@["a", "b"]).toArray,
                        newPrimitiveArray[int32]([1'i32, 2]).toArray, [0, 1, 2])
    check $m[0] == "{a: 1}"
    check $m == "[{a: 1}, {b: 2}]"
    let v = m[0]
    check v.contains(toValue("a"))
    check v[toValue("a")] == toValue(1'i32)
    expect KeyError:
      discard v[toValue("zz")]

  ltest "writes":
    var m = newMapArray(newStringArray(@["a"]).toArray,
                        newPrimitiveArray[int32]([1'i32]).toArray, [0, 1])
    var mv = mapValue(@[toValue("c")], @[toValue(3'i32)])
    m.add(mv)
    check $m[1] == "{c: 3}"
    m.insert(mapValue(@[toValue("d")], @[toValue(4'i32)]), 0)
    check $m[0] == "{d: 4}"
    m.delete(0)
    check m.len == 2
    m[0] = mv
    check $m[0] == "{c: 3}"
    m.setNull(1)
    check m.isNull(1)
    m.setLen(4)
    check m.len == 4
    check m.isNull(3)

  ltest "empty map and multi-entry map":
    var m = newMapArray(newStringArray(@["k1", "k2"]).toArray,
                        newPrimitiveArray[int32]([1'i32, 2]).toArray,
                        [0, 0, 2])
    check m.len == 2
    check $m[0] == "{}"
    var m2 = newMapArray(newStringArray(@["a", "b"]).toArray,
                         newPrimitiveArray[int32]([1'i32, 2]).toArray, [0, 2])
    check $m2[0] == "{a: 1, b: 2}"

  ltest "sliced mutation raises":
    var m = newMapArray(newStringArray(@["a", "b"]).toArray,
                        newPrimitiveArray[int32]([1'i32, 2]).toArray, [0, 1, 2])
    var s = m[1 .. 1]
    check s.len == 1
    expect ValueError:
      s.setNull(0)

  ltest "copy and equality":
    var m = newMapArray(newStringArray(@["a"]).toArray,
                        newPrimitiveArray[int32]([1'i32]).toArray, [0, 1])
    var c = m
    check c == m
    c[0] = mapValue(@[toValue("z")], @[toValue(9'i32)])
    check $m[0] == "{a: 1}"
    check $c[0] == "{z: 9}"
    # equal arrays with identical content
    var m2 = newMapArray(newStringArray(@["a"]).toArray,
                         newPrimitiveArray[int32]([1'i32]).toArray, [0, 1])
    check m == m2

suite "Map value validation":
  ltest "a map value with mismatched key and value counts is rejected":
    var tmpl = newEmptyArray(dataType(dtMap),
      children = @[newEmptyArray(dataType(dtStruct),
        children = @[newEmptyArray(dataType(dtNull)),
                     newEmptyArray(dataType(dtNull))])])
    let bad = Value(kind: dtMap, mapKeys: @[toValue(1'i32)],
                    mapVals: @[])
    expect ValueError:
      discard fromValues(tmpl, [bad])
