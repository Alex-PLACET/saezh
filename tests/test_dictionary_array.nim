## Dictionary-encoded arrays for every key type: keys, compaction, ordering.

import std/[unittest, options, sequtils]
import saezh
import ./helpers

template dictKeySuite(K: typedesc) =
  suite "DictionaryArray[" & $K & "]":
    ltest "construction and keys":
      var d = newStringArray(@["a", "b", "c"]).toArray
      var keys = newSeq[K](3)
      keys[0] = K(0)
      keys[1] = K(2)
      keys[2] = K(1)
      var a = newDictionaryArray[K](keys, d)
      check a.len == 3
      check a.dictionary.len == 3
      check $a == "[a, c, b]"
      check a.key(0).get == K(0)
      check not a.ordered
      expect ValueError:
        discard newDictionaryArray[K]([K(5)], d)

    ltest "null keys and null dictionary values":
      var d = newPrimitiveArray[int32]([some(1'i32), none(int32)]).toArray
      var keys = newSeq[Option[K]](2)
      keys[0] = some(K(0))
      keys[1] = some(K(1))
      var a = newDictionaryArray[K](keys, d)
      check not a.isNull(0)
      check a.isNull(1)
      check $a == "[1, null]"
      var keys2 = newSeq[Option[K]](2)
      keys2[0] = none(K)
      keys2[1] = some(K(0))
      var b = newDictionaryArray[K](keys2, newStringArray(@["x"]).toArray)
      check b.isNull(0)
      check b.key(0).isNone

    ltest "ordered flag":
      var a = newDictionaryArray[K]([K(0)], newStringArray(@["x"]).toArray,
                                    ordered = true)
      check a.ordered

    ltest "add existing and new values":
      var a = newDictionaryArray[K]([K(0)], newStringArray(@["x"]).toArray)
      a.add(toValue("x"))
      check a.len == 2
      check a.dictionary.len == 1
      a.add(toValue("y"))
      check a.len == 3
      check a.dictionary.len == 2
      check $a == "[x, x, y]"

    ltest "delete compacts the dictionary":
      var a = newDictionaryArray[K]([K(0), K(1), K(0)],
                                    newStringArray(@["x", "y"]).toArray)
      a.delete(0)
      check a.len == 2
      check $a == "[y, x]"
      check a.dictionary.len == 2
      a.delete(0)
      check a.len == 1
      check $a == "[x]"
      check a.dictionary.len == 1

    ltest "assignment orphans dictionary entries":
      var a = newDictionaryArray[K]([K(0), K(1)], newStringArray(@["x", "y"]).toArray)
      a[0] = toValue("y")
      check a.len == 2
      check $a == "[y, y]"
      check a.dictionary.len == 1

    ltest "setLen, slice and sliced mutation":
      var a = newDictionaryArray[K]([K(0)], newStringArray(@["x"]).toArray)
      a.setLen(3)
      check a.len == 3
      check a.isNull(2)
      var s = a[1 .. 2]
      check s.len == 2
      expect ValueError:
        s.add(toValue("y"))

    ltest "equality compares decoded values":
      var a = newDictionaryArray[K]([K(0), K(1)], newStringArray(@["x", "y"]).toArray)
      var b = newDictionaryArray[K]([K(1), K(0)], newStringArray(@["y", "x"]).toArray)
      check a == b

    ltest "copy is deep":
      var a = newDictionaryArray[K]([K(0)], newStringArray(@["x"]).toArray)
      var c = a
      check c == a
      c[0] = toValue("z")
      check $a[0] == "x"

dictKeySuite(int8)
dictKeySuite(uint8)
dictKeySuite(int16)
dictKeySuite(uint16)
dictKeySuite(int32)
dictKeySuite(uint32)
dictKeySuite(int64)
dictKeySuite(uint64)

suite "dictionaryEncode":
  ltest "first-occurrence order":
    var a = dictionaryEncode(newStringArray(@["a", "b", "a"]).toArray, int16)
    check a.len == 3
    check a.dictionary.len == 2
    check a.key(0).get == 0'i16
    check a.key(1).get == 1'i16
    check a.key(2).get == 0'i16
    check $a.dictionary == "[a, b]"

  ltest "nulls become null keys":
    var d = newStringArray(@["a", "b", "a"]).toArray
    var src = newStringArray(@[some("a"), none(string), some("b")]).toArray
    var a = dictionaryEncode(src, int16)
    check a.len == 3
    check a.key(0).get == 0'i16
    check a.key(1).isNone
    check a.key(2).get == 1'i16

  ltest "small key type overflow raises":
    var vals = newSeq[string](129)
    for i in 0 ..< 129:
      vals[i] = "v" & $i
    var src = newStringArray(vals).toArray
    expect ValueError:
      discard dictionaryEncode(src, int8)
