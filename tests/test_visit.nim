## `visit` dispatch binds the right wrapper with no copying.

import std/[unittest, options]
import saezh
import ./helpers

suite "visit":
  ltest "binds the expected wrapper for every kind":
    block:
      var a = newPrimitiveArray[int32]([1'i32]).toArray
      var hits = 0
      visit a, w:
        check w is PrimitiveArray[int32]
        check w.len == 1
        inc hits
      check hits == 1
    block:
      var a = newStringArray(@["x"]).toArray
      visit a, w:
        check w is VarBinaryArray[string, int32]
    block:
      var a = newStringViewArray(@["x"]).toArray
      visit a, w:
        check w is VarBinaryViewArray[string]
    block:
      var a = newNullArray(2).toArray
      visit a, w:
        check w is NullArray
    block:
      var a = newFixedSizeBinaryArray(@[@[byte 1, 2]], 2).toArray
      visit a, w:
        check w is FixedSizeBinaryArray
    block:
      var a = newDecimalArray[int32]([1'i32], 9, 2).toArray
      visit a, w:
        check w is DecimalArray[int32]
    block:
      var a = newListArray(newPrimitiveArray[int32]([1'i32]).toArray,
                           [0, 1]).toArray
      visit a, w:
        check w is ListArray
    block:
      var f = newPrimitiveArray[int32]([1'i32]).toArray
      f.name = "a"
      var a = newStructArray(@[f]).toArray
      visit a, w:
        check w is StructArray
    block:
      var a = newDictionaryArray[int32]([0'i32],
        newStringArray(@["x"]).toArray).toArray
      visit a, w:
        check w is DictionaryArray[int32]
    block:
      var a = runEndEncode(newPrimitiveArray[int32]([1'i32]).toArray,
                           int16).toArray
      visit a, w:
        check w is RunEndEncodedArray

  ltest "visit does not copy":
    var a = newPrimitiveArray[int32]([1'i32, 2]).toArray
    let before = bytesAllocated()
    visit a, w:
      check w.len == 2
      check w is PrimitiveArray[int32]
    check bytesAllocated() == before
