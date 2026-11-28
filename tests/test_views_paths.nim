## View-layout mutation paths: inline versus out-of-line transitions, nulls on
## both sides, invalid producer data and binary values.
import std/[unittest, options, strutils]
import saezh
import saezh/ops
import ./helpers

suite "View paths":
  ltest "inline to long to inline on assignment":
    var a = newStringViewArray(@["short", "x"])
    a[0] = "a value that is definitely longer than twelve bytes"
    check a[0].get.len > 12
    a[0] = "tiny"
    check a[0].get == "tiny"
    a[1] = "another long value over twelve bytes"
    check a[1].get.len > 12

  ltest "appending long values reuses the last data buffer":
    var a = newStringViewArray(newSeq[string]())
    for i in 0 ..< 5:
      a.add("longer value number " & $i & " padded out")
    check a.len == 5
    for i in 0 ..< 5:
      check a[i].get.startsWith("longer value number ")

  ltest "null source elements inside insert":
    var a = newStringViewArray(@["a"]).toArray
    var b = newStringViewArray(@[some("b"), none(string), some("c")])
    a.insertRange(1, b.toArray, 0, 3)
    check a.len == 4
    check a.isNull(2)
    check a[1].bytesVal == "b"
    check a[3].bytesVal == "c"
    check a.nullCount == 1

  ltest "insert into a destination with nulls":
    var a = newStringViewArray(@[some("a"), none(string)]).toArray
    var b = newStringViewArray(@["b"])
    a.insertRange(1, b.toArray, 0, 1)
    check a.len == 3
    check a.isNull(2)
    check a.nullCount == 1
    a.deleteRange(1, 1)
    check a.len == 2

  ltest "binary views write and compare bytes":
    var a = newBinaryViewArray(@[@[byte 1], @[byte 2]])
    a[0] = @[byte 9, 9]
    check a[0].get == @[byte 9, 9]
    var longVal = newSeq[byte](20)
    for i in 0 ..< 20:
      longVal[i] = byte(i)
    a[1] = longVal
    check a[1].get == longVal
    check $a == "[0909, " & (block:
      var parts: seq[string]
      for v in longVal:
        parts.add toHex(v, 2).toLowerAscii
      parts.join("")) & "]"

  ltest "a corrupted view buffer index is reported":
    var a = newStringViewArray(@["a long value over twelve bytes "])
    # Corrupt the buffer index inside the 16-byte view to point past the data
    # buffers.
    var arr = a.toArray
    arr.buffers[1].ensureOwned()
    let bad = 42'i32
    copyMem(offsetPtr(arr.buffers[1].dataPtr, 8), unsafeAddr bad, 4)
    var raised = false
    try:
      discard valueAt(arr, 0)
    except ValueError:
      raised = true
    check raised

  ltest "a corrupted view offset is reported":
    var a = newStringViewArray(@["a long value over twelve bytes "])
    var arr = a.toArray
    arr.buffers[1].ensureOwned()
    let big = 9_000_000'i32
    copyMem(offsetPtr(arr.buffers[1].dataPtr, 12), unsafeAddr big, 4)
    var raised = false
    try:
      discard valueAt(arr, 0)
    except ValueError:
      raised = true
    check raised

  ltest "null view slots read as null":
    var a = newStringViewArray(@[none(string)])
    check isNullAt(a.toArray, 0)
    check valueAt(a.toArray, 0).kind == dtNull
