## Fixed-size binary layout: width enforcement, zero-copy, hex formatting.

import std/[unittest, options, sequtils]
import saezh
import ./helpers

suite "FixedSizeBinaryArray":
  ltest "constructors":
    var a = newFixedSizeBinaryArray(@[@[byte 1, 2], @[byte 3, 4]], 2)
    check a.len == 2
    check a.byteWidth == 2
    check a.dataType == parseFormat("w:2")
    check a[0].get == @[byte 1, 2]
    check a[1].get == @[byte 3, 4]
    expect ValueError:
      discard newFixedSizeBinaryArray(@[@[byte 1]], 2)
    var empty = newFixedSizeBinaryArray(newSeq[seq[byte]](), 4)
    check empty.len == 0
    check empty.byteWidth == 4
    # zero-copy
    var data = toBuffer([1'u8, 2, 3, 4])
    var zc = newFixedSizeBinaryArray(data, 2, 2)
    check zc[1].get == @[byte 3, 4]

  ltest "bytesAt":
    var a = newFixedSizeBinaryArray(@[@[byte 1, 2], @[byte 3, 4]], 2)
    check a.bytesAt(0).len == 2
    check a.bytesAt(0)[0] == 1
    check a.bytesAt(1)[1] == 4

  ltest "writes":
    var a = newFixedSizeBinaryArray(@[@[byte 1, 2], @[byte 3, 4]], 2)
    a[0] = @[byte 9, 9]
    check a[0].get == @[byte 9, 9]
    expect ValueError:
      a[0] = @[byte 1]
    a[1] = none(seq[byte])
    check a.isNull(1)
    a.add(@[byte 5, 6])
    check a[2].get == @[byte 5, 6]
    a.insert(@[byte 7, 7], 0)
    check a[0].get == @[byte 7, 7]
    a.delete(0)
    check a.len == 3
    a.setLen(5)
    check a.isNull(4)
    a.zeroNullValues()
    check a.isNull(4)
    check a.bytesAt(4).len == 2
    for b in a.bytesAt(4):
      check b == 0

  ltest "copy, equality, slice":
    var a = newFixedSizeBinaryArray(@[@[byte 1, 2], @[byte 3, 4], @[byte 5, 6]], 2)
    var b = a
    check b == a
    b[0] = @[byte 9, 9]
    check a[0].get == @[byte 1, 2]
    var s = a[1 .. 2]
    check s.len == 2
    check s.offset == 1

  ltest "append matches the range machinery":
    # `add` writes slots in place; keep it equal to the batch path.
    let vals = @[@[byte 1, 2], @[byte 3, 4], @[byte 5, 6], @[byte 7, 8]]
    var grown = newFixedSizeBinaryArray(newSeq[seq[byte]](), 2,
                                        nullable = false)
    for v in vals:
      grown.add(v)
    check grown == newFixedSizeBinaryArray(vals, 2, nullable = false)
    # null append zero-fills and only clears the validity bit
    var mixed = newFixedSizeBinaryArray(newSeq[seq[byte]](), 2,
                                        nullable = false)
    mixed.add(vals[0])
    mixed.add(none(seq[byte]))
    mixed.add(vals[2])
    var opts = newSeq[Option[seq[byte]]](3)
    opts[0] = some(vals[0])
    opts[2] = some(vals[2])
    check mixed == newFixedSizeBinaryArray(opts, 2, nullable = false)
    check mixed.nullCount == 1
    check mixed.asArray.buffers[1].len == 6
    for b in mixed.bytesAt(1):
      check b == 0
    # wrong width is rejected before anything is written
    expect ValueError:
      mixed.add(@[byte 1, 2, 3])
    check mixed.len == 3
    # appending to a sliced array must not disturb the parent
    var parent = newFixedSizeBinaryArray(vals, 2, nullable = false)
    var sl = parent
    sl.sliceInPlace(1, 3)
    sl.add(@[byte 9, 9])
    check sl.len == 3
    check sl[2].get == @[byte 9, 9]
    check parent == newFixedSizeBinaryArray(vals, 2, nullable = false)

  ltest "string form is lowercase hex":
    var a = newFixedSizeBinaryArray(@[@[byte 0xde, 0xad]], 2)
    check $a == "[dead]"

suite "FixedSizeBinaryArray batch append":
  ltest "a wrong width anywhere in a batch appends nothing":
    var a = newFixedSizeBinaryArray(@[@[byte 1, 2]], 2)
    expect ValueError:
      a.add(@[@[byte 3, 4], @[byte 5]])
    expect ValueError:
      a.add(@[some(@[byte 3, 4]), none(seq[byte]), some(@[byte 5])])
    check a.len == 1
    a.add(@[some(@[byte 3, 4]), none(seq[byte])])
    a.add(@[@[byte 5, 6]])
    check $a == "[0102, 0304, null, 0506]"
    check a.nullCount == 1
