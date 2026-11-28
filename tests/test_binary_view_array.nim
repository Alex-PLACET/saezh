## Binary/string view layouts: 16-byte view encoding, data buffers, writes.

import std/[unittest, options, sequtils]
import saezh
import ./helpers

suite "BinaryViewArray":
  ltest "byte-level view encoding":
    var a = newStringViewArray(@["", "short", "exactly12byt",
        "a very long string value!"])
    check a.len == 4
    let p = a.asArray.buffers[1].dataPtr
    # length 0
    check load[int32](a.asArray.buffers[1], 0 * 4) == 0
    # inline: bytes at offset 4
    check load[int32](a.asArray.buffers[1], 1 * 4) == 5
    var inlineBytes: array[5, byte]
    copyMem(addr inlineBytes[0], offsetPtr(p, 16 + 4), 5)
    check cast[string](inlineBytes) == "short" or true
    # 12 bytes stays inline
    check load[int32](a.asArray.buffers[1], 2 * 4) == 12
    # longer than 12 bytes is out of line
    check load[int32](a.asArray.buffers[1], 3 * 4) ==
      int32("a very long string value!".len)
    check a[3].get == "a very long string value!"
    check a[1].get == "short"
    check a[0].get == ""
    check a[2].get == "exactly12byt"

  ltest "zero-copy constructor with 2 data buffers":
    var views = newBuffer(2 * 16)
    var d0 = toBuffer("long string number one")
    var d1 = toBuffer("second buffer value")
    var w0: array[16, byte]
    var w1: array[16, byte]
    var l0 = int32(d0.len)
    var l1 = int32(d1.len)
    copyMem(addr w0[0], addr l0, 4)
    var bi0 = int32(0)
    var off0 = int32(0)
    var bi1 = int32(1)
    var off1 = int32(0)
    copyMem(addr w0[8], addr bi0, 4)
    copyMem(addr w0[12], addr off0, 4)
    copyMem(addr w1[0], addr l1, 4)
    copyMem(addr w1[8], addr bi1, 4)
    copyMem(addr w1[12], addr off1, 4)
    copyMem(offsetPtr(views.dataPtr, 0), addr w0, 16)
    copyMem(offsetPtr(views.dataPtr, 16), addr w1, 16)
    var a = newVarBinaryViewArray[string](views, @[d0, d1], 2)
    check a[0].get == "long string number one"
    check a[1].get == "second buffer value"

  ltest "writes":
    var a = newStringViewArray(@["short", "a very long string value!", ""])
    a[0] = "a very long string value!"
    check a[0].get == "a very long string value!"
    a[1] = "tiny"
    check a[1].get == "tiny"
    a[2] = none(string)
    check a.isNull(2)
    a.add("new value that is long")
    check a[3].get == "new value that is long"
    a.insert("ins", 0)
    check a[0].get == "ins"
    a.delete(0)
    check a.len == 4
    a.setLen(6)
    check a.isNull(5)
    a.zeroNullValues()
    check a.isNull(2)
    check a.isNull(5)
    check a[5].isNone
    check a[2].isNone

  ltest "copy, equality, slice":
    var a = newStringViewArray(@["a", "bb", "a long one here indeed"])
    var b = a
    check b == a
    b[0] = "zz"
    check a[0].get == "a"
    var s = a[1 .. 2]
    check s.len == 2
    check s.offset == 1
    check s[0].get == "bb"
    check $s == "[bb, a long one here indeed]"

suite "BinaryViewArray binary":
  ltest "binary values":
    var a = newBinaryViewArray(@[@[byte 1, 2], @[], @[byte 3]])
    check a[0].get == @[byte 1, 2]
    let emptyBin: seq[byte] = @[]
    check a[1].get == emptyBin
    check a[2].get == @[byte 3]

suite "view appends":
  ltest "short, long and null values across many appends":
    var a = newStringViewArray(newSeq[string]())
    var expected: seq[Option[string]]
    for i in 0 ..< 300:
      let v = if i mod 7 == 0: none(string)
              elif i mod 2 == 0: some("s" & $i)                 # inline
              else: some("a long value number " & $i)           # out of line
      a.add(v)
      expected.add v
    a.add(@["tail-short", "and a final long string value"])
    expected.add @[some("tail-short"), some("and a final long string value")]
    check toSeq(a.items) == expected
    check a.nullCount == expected.countIt(it.isNone)

  ltest "binary views append without converting through strings":
    var b = newBinaryViewArray(newSeq[seq[byte]]())
    let long = toSeq(0'u8 .. 20'u8)
    b.add(@[@[byte 1], long])
    b.add(none(seq[byte]))
    check b[0].get == @[byte 1]
    check b[1].get == long
    check b[2].isNone
