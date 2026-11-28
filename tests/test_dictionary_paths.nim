## Dictionary-array mutation paths: key lookup with offsets, insert into a
## destination with nulls, compaction with unreferenced entries and out-of-range
## keys.
import std/[unittest, options]
import saezh
import saezh/ops
import ./helpers

suite "Dictionary paths":
  ltest "insert into a destination that already has nulls":
    var a = newDictionaryArray[int16]([some(0'i16), none(int16)],
      newStringArray(@["x"]).toArray).toArray
    var b = newDictionaryArray[int16]([0'i16],
      newStringArray(@["y"]).toArray).toArray
    a.insertRange(1, b, 0, 1)
    check a.len == 3
    check a.isNull(2)
    check $a == "[x, y, null]"
    check a.dictionary.len == 2

  ltest "insert reuses an existing dictionary entry":
    var a = newDictionaryArray[int16]([0'i16],
      newStringArray(@["x", "y"]).toArray).toArray
    var b = newDictionaryArray[int16]([1'i16],
      newStringArray(@["x", "y"]).toArray).toArray
    a.insertRange(1, b, 0, 1)
    check a.dictionary.len == 2
    check $a == "[x, y]"

  ltest "insert of an all-null source":
    var a = newDictionaryArray[int16]([0'i16],
      newStringArray(@["x"]).toArray).toArray
    var b = newDictionaryArray[int16]([none(int16)],
      newStringArray(@["x"]).toArray).toArray
    a.insertRange(1, b, 0, 1)
    check a.len == 2
    check a.isNull(1)
    check a.nullCount == 1

  ltest "delete compacts and remaps keys":
    var a = newDictionaryArray[int16]([0'i16, 1'i16, 2'i16],
      newStringArray(@["a", "b", "c"]).toArray).toArray
    check a.dictionary.len == 3
    a.deleteRange(1, 1)
    check $a == "[a, c]"
    check a.dictionary.len == 2
    check $a.dictionary == "[a, c]"

  ltest "assignment reuses an existing entry and compacts":
    var a = newDictionaryArray[int16]([0'i16, 1'i16],
      newStringArray(@["a", "b"]).toArray).toArray
    a[0] = toValue("b")
    check $a == "[b, b]"
    check a.dictionary.len == 1

  ltest "sliced reads with an offset":
    var a = newDictionaryArray[int16]([0'i16, 1'i16, 0'i16],
      newStringArray(@["a", "b"]).toArray).toArray
    let s = a[1 .. 2]
    check $s == "[b, a]"
    check s.nullCount == 0

  ltest "out-of-range keys are reported":
    var d = newStringArray(@["x"]).toArray
    var a = newDictionaryArray[int16]([0'i16], d).toArray
    # Corrupt the key buffer directly to simulate a bad producer.
    store(a.buffers[1], 0, int16(5))
    expect ValueError:
      discard valueAt(a, 0)
    expect ValueError:
      discard isNullAt(a, 0)

  ltest "uint64 keys above high(int) are rejected":
    var a = newDictionaryArray[uint64]([0'u64],
      newStringArray(@["x"]).toArray).toArray
    store(a.buffers[1], 0, uint64(high(int64)) + 1'u64)
    var raised = false
    try:
      discard valueAt(a, 0)
    except ValueError:
      raised = true
    check raised
