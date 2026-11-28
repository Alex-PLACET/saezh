## String/binary layouts with 32- and 64-bit offsets.

import std/[unittest, options, sequtils, strutils]
import saezh
import ./helpers

template varBinarySuite(V: typedesc, O: typedesc, ctor: untyped) =
  suite "VarBinaryArray[" & $V & ", " & $O & "]":
    ltest "constructors":
      var vals: seq[V]
      when V is string:
        vals = @["hello", "", "world", "κλειδί"]
      else:
        vals = @[@[byte 1, 2], @[], @[byte 3], @[byte 4, 5, 6]]
      var a = ctor(vals)
      check a.len == 4
      check $a == "[" & (block:
        var parts: seq[string]
        for v in vals:
          when V is string: parts.add v
          else: parts.add v.mapIt(toHex(it, 2).toLowerAscii).join
        parts.join(", ")) & "]"
      # zero-copy constructor shares passed buffers
      var b = ctor(vals)
      let off = b.asArray.buffers[1]
      let dat = b.asArray.buffers[2]
      var zc = newVarBinaryArray[V, O](off, dat, vals.len)
      check zc.len == vals.len
      check zc[0].get == vals[0]

    ltest "access":
      var vals: seq[V]
      when V is string:
        vals = @["a", "bb", ""]
      else:
        vals = @[@[byte 1], @[byte 2, 3], @[]]
      var a = ctor(vals)
      check a[0].get == vals[0]
      check a[1].get == vals[1]
      check a[2].get == vals[2]
      check a[^1].get == vals[2]
      check a.bytesAt(1).len == vals[1].len
      expect IndexDefect:
        discard a[3]

    ltest "writes":
      var vals: seq[V]
      when V is string:
        vals = @["a", "bb", "ccc"]
      else:
        vals = @[@[byte 1], @[byte 2, 3], @[]]
      var a = ctor(vals)
      when V is string:
        a[0] = "longer value"
        check a[0].get == "longer value"
        a[1] = "x"
        check a[1].get == "x"
        check a[2].get == "ccc"
        a[2] = none(V)
        check a.isNull(2)
        check a.nullCount == 1
        check a.len == 3
        a.add("new")
        check a[3].get == "new"
        a.add(none(V))
        check a.len == 5
        a.add(@["p", "q"])
        check a.len == 7
        a.insert("ins", 0)
        check a[0].get == "ins"
        a.insert(some("end"), a.len)
        check a[^1].get == "end"
        a.insert(@["m1"], 2)
        check a[2].get == "m1"
        a.delete(0)
        a.delete(1 .. 2)
        check a.len == 7
        a.setLen(8)
        check a.isNull(7)
        a.setNull(0)
        check a.isNull(0)
        check a.pop().isNone
        check a.len == 7
        a.zeroNullValues()
        check a.isNull(0)
      else:
        a[0] = @[byte 9, 9]
        check a[0].get == @[byte 9, 9]
        a[1] = none(V)
        check a.nullCount == 1
        check a[1].isNone
        a.add(@[byte 7])
        check a.len == 4
        a.insert(@[byte 1], 0)
        check a[0].get == @[byte 1]
        a.delete(0)
        check a.len == 4
        a.setLen(5)
        check a.isNull(4)
        a.zeroNullValues()
        check a.isNull(4)

    ltest "copy, equality, slice":
      var vals: seq[V]
      when V is string:
        vals = @["a", "bb", "ccc", "dddd"]
      else:
        vals = @[@[byte 1], @[byte 2], @[byte 3], @[byte 4]]
      var a = ctor(vals)
      var b = a
      check b == a
      when V is string:
        b[0] = "zzz"
        check a[0].get == "a"
      else:
        b[0] = none(V)
        check not a.isNull(0)
      var s = a[1 .. 2]
      check s.len == 2
      check s.offset == 1
      check s[0].get == vals[1]
      var t = a
      t.sliceInPlace(1, 3)
      check t.len == 2

  ltest "append matches the range machinery":
    # `add` writes slots in place now; keep it equal to the batch path.
    var vals: seq[V]
    when V is string:
      vals = @["hello", "", "world", "κλειδί", "x"]
    else:
      vals = @[@[byte 1, 2], @[], @[byte 3], @[byte 4, 5, 6], @[byte 9]]
    var grown = newVarBinaryArray[V, O](newSeq[V](), nullable = false)
    for v in vals:
      grown.add(v)
    check grown == newVarBinaryArray[V, O](vals, nullable = false)
    # null append keeps the offset and only clears the validity bit
    var withNull = newVarBinaryArray[V, O](newSeq[V](), nullable = false)
    withNull.add(vals[0])
    withNull.add(none(V))
    withNull.add(vals[2])
    var opts = newSeq[Option[V]](3)
    opts[0] = some(vals[0])
    opts[2] = some(vals[2])
    check withNull == newVarBinaryArray[V, O](opts, nullable = false)
    check withNull.nullCount == 1
    check withNull.asArray.buffers[2].len == vals[0].len + vals[2].len
    # the next offset advances by the payload length, empties included
    var offs = newVarBinaryArray[V, O](newSeq[V](), nullable = false)
    offs.add(vals[1])
    offs.add(vals[0])
    check offs.asArray.buffers[1].len == 3 * (if O is int64: 8 else: 4)
    check offs.asArray.buffers[2].len == vals[0].len
    # appending to a sliced array must not disturb the parent
    var parent = newVarBinaryArray[V, O](vals, nullable = false)
    var sl = parent
    sl.sliceInPlace(1, 3)
    sl.add(vals[4])
    check sl.len == 3
    check sl[2].get == vals[4]
    check parent == newVarBinaryArray[V, O](vals, nullable = false)
    # offset overflow is still caught on the fast path
    when O is int32:
      var offs2 = newBuffer(8)
      store(offs2, 0, 0'i32)
      store(offs2, 1, high(int32) - 1)
      var near = newVarBinaryArray[V, O](offs2, newBuffer(4), 1,
                                         nullable = false)
      expect ValueError:
        near.add(vals[0])
      # A batch whose first value fits but whose total overflows appends nothing.
      let fits = when V is string: "a" else: @[1'u8]
      let overflows = when V is string: "bc" else: @[2'u8, 3]
      expect ValueError:
        near.add(@[fits, overflows])
      expect ValueError:
        near.add(@[some(fits), none(V), some(overflows)])
      check near.len == 1
      check near.asArray.buffers[2].len == 4

  ltest "offset overflow":
    expect ValueError:
      discard addOffsetChecked(high(int32) - 1'i32, 2)

varBinarySuite(string, int32, newStringArray)
varBinarySuite(string, int64, newLargeStringArray)
varBinarySuite(seq[byte], int32, newBinaryArray)
varBinarySuite(seq[byte], int64, newLargeBinaryArray)

suite "VarBinaryArray UTF-8 and empty":
  ltest "utf8 preserved":
    var a = newStringArray(@["héllo", "κλειδί", ""])
    check a[0].get == "héllo"
    check a[1].get == "κλειδί"
    check a[2].get == ""
