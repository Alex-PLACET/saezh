## Read headers: every header must agree with the wrapper API on the same
## array, including sliced (non-zero offset) arrays, empty values and the
## documented error paths.

import std/[unittest, options, sequtils]
import saezh
import ./helpers

suite "Read headers":
  ltest "primitive header matches the wrapper on a sliced int32 array":
    let vals = (block:
      var v = newSeq[int32](20)
      for i in 0 ..< v.len: v[i] = int32(i)
      v)
    let validity = (block:
      var v = newSeq[bool](20)
      for i in 0 ..< v.len: v[i] = i mod 3 != 0
      v)
    let s = newPrimitiveArray[int32](vals, validity)[3 .. 17]
    let h = s.readHeader
    check h.length == 15
    for i in 0 ..< h.length:
      check h.isNull(i) == s.isNull(i)
      check h.readAt(i) == s.value(i)
    check h.readAt(0) == 3'i32
    expect IndexDefect:
      discard h.isNull(-1)
    expect IndexDefect:
      discard h.isNull(h.length)

  ltest "primitive header on a sliced bool array":
    let vals = (block:
      var v = newSeq[bool](20)
      for i in 0 ..< v.len: v[i] = i mod 2 == 0
      v)
    let validity = (block:
      var v = newSeq[bool](20)
      for i in 0 ..< v.len: v[i] = i mod 5 != 0
      v)
    let s = newPrimitiveArray[bool](vals, validity)[3 .. 17]
    let h = s.readHeader
    check h.length == 15
    for i in 0 ..< h.length:
      check h.isNull(i) == s.isNull(i)
      check h.readAt(i) == s.value(i)

  ltest "header without nulls has no bitmap":
    let s = newPrimitiveArray[int32]([1'i32, 2, 3])
    let h = s.readHeader
    check h.validity.bits == nil
    for i in 0 ..< h.length:
      check not h.isNull(i)

  ltest "decimal headers match the wrapper":
    block:
      let s = newDecimalArray[int32]([some(1'i32), none(int32), some(-3'i32)],
          9, 2)
      let h = s.readHeader
      check h.length == 3
      check h.readAt(0) == 1'i32
      check h.isNull(1)
      check h.readAt(2) == -3'i32
    block:
      let s = newDecimalArray[int64]([some(1'i64), none(int64), some(-3'i64)],
          18, 2)
      let h = s.readHeader
      check h.readAt(0) == 1'i64
      check h.isNull(1)
    block:
      let s = newDecimalArray[Int128]([some(toInt128(1'i64)), none(Int128),
                                       some(toInt128(-3'i64))], 38, 2)
      let h = s.readHeader
      check h.readAt(0) == toInt128(1'i64)
      check h.isNull(1)
      check h.readAt(2) == toInt128(-3'i64)

  ltest "var-binary headers match the wrapper on sliced arrays":
    block:
      let s = newStringArray(["a", "", "ccc", "dd"], [true, true, true, false])[
          1 .. 3]
      let h = s.readHeader
      check h.length == 3
      for i in 0 ..< h.length:
        check h.isNull(i) == s.isNull(i)
        check h.bytesAt(i).len == (if s.isNull(i): 0 else: s[i].get.len)
      check h.bytesAt(0).len == 0 # the empty value
      check @(h.bytesAt(1)) == @[byte 'c', byte 'c', byte 'c']
      expect IndexDefect:
        discard h.bytesAt(3)
    block:
      let s = newLargeStringArray(["a", "", "ccc", "dd"],
                                  [true, true, true, false])[1 .. 3]
      let h = s.readHeader
      check h.bytesAt(0).len == 0
      check @(h.bytesAt(1)) == @[byte 'c', byte 'c', byte 'c']
      check h.isNull(2) == s.isNull(2)
    block:
      let s = newBinaryArray([@[byte 1, 2], @[], @[byte 3]],
                             [true, true, false])[1 .. 2]
      let h = s.readHeader
      check h.bytesAt(0).len == 0
      check h.isNull(1) == s.isNull(1)

  ltest "fixed-size binary header matches the wrapper on a sliced array":
    let vals = @[@[byte 1, 2, 3], @[byte 4, 5, 6], @[byte 7, 8, 9],
                 @[byte 10, 11, 12]]
    let s = newFixedSizeBinaryArray(vals, 3, [true, false, true, true])[1 .. 3]
    let h = s.readHeader
    check h.length == 3
    check h.width == 3
    for i in 0 ..< h.length:
      check h.isNull(i) == s.isNull(i)
      # `bytesAt` is the raw payload: null slots keep their stored bytes.
      check @(h.bytesAt(i)) == vals[1 + i]
    check @(h.bytesAt(0)) == @[byte 4, 5, 6]
    expect IndexDefect:
      discard h.bytesAt(3)

  ltest "list headers match the wrapper":
    let child = newPrimitiveArray[int32]([10'i32, 11, 12, 13, 14]).toArray
    let s = newListArray(child, [0, 2, 2, 5], [true, false, true])[1 .. 2]
    let h = s.readHeader(int32)
    check h.length == 2
    for i in 0 ..< h.length:
      check h.bounds(i) == s.bounds(i)
      check h.isNull(i) == s.isNull(i)
    check h.bounds(0) == (2 .. 1) # an empty list
    expect IndexDefect:
      discard h.bounds(2)

  ltest "large-list headers match the wrapper":
    let child = newPrimitiveArray[int32]([10'i32, 11, 12, 13, 14]).toArray
    let s = newLargeListArray(child, [0, 2, 2, 5], [true, false, true])[1 .. 2]
    let h = s.readHeader(int64)
    for i in 0 ..< h.length:
      check h.bounds(i) == s.bounds(i)
      check h.isNull(i) == s.isNull(i)

  ltest "list header rejects the wrong width and non-offset lists":
    let child = newPrimitiveArray[int32]([10'i32, 11]).toArray
    let small = newListArray(child, [0, 1, 2])
    expect ValueError:
      discard small.readHeader(int64)
    let large = newLargeListArray(child, [0, 1, 2])
    expect ValueError:
      discard large.readHeader(int32)
    let view = newListViewArray(child, [0, 1], [1, 1])
    expect ValueError:
      discard view.readHeader(int32)

  ltest "map header matches the wrapper":
    let keys = newPrimitiveArray[int32]([1'i32, 2, 3]).toArray
    let items = newPrimitiveArray[int32]([10'i32, 20, 30]).toArray
    let s = newMapArray(keys, items, [0, 2, 3], [false, true])[0 .. 1]
    let h = s.readHeader
    check h.length == 2
    for i in 0 ..< h.length:
      check h.bounds(i) == s.bounds(i)
      check h.isNull(i) == s.isNull(i)

  ltest "struct headers match the wrapper":
    let f0 = newPrimitiveArray[int32]([1'i32, 2, 3, 4]).toArray
    let f1 = newStringArray(["a", "b", "c", "d"]).toArray
    let s = newStructArray(@[f0, f1], [true, false, true, true])[1 .. 3]
    let h = s.readHeader
    let f = s.fieldHeader(0, int32)
    check h.length == 3
    check f.length == 3
    for i in 0 ..< h.length:
      check h.isNull(i) == s.isNull(i)
      check f.readAt(i) == 1'i32 + int32(i + 1)
      check f.isNull(i) == false
    expect IndexDefect:
      discard s.fieldHeader(2, int32)
    expect ValueError:
      discard s.fieldHeader(1, int32)

  ltest "struct field header rejects a short field":
    let short = newArrayFromBuffers(dataType(dtStruct), 3, @[newBuffer(0)],
      @[newPrimitiveArray[int32]([1'i32]).toArray]).to(StructArray)
    expect ValueError:
      discard short.fieldHeader(0, int32)

  ltest "dictionary header matches the wrapper":
    let dict = newPrimitiveArray[int32]([10'i32, 20, 30],
                                        [true, false, true]).toArray
    let s = newDictionaryArray[int32]([0'i32, 1, 2, 0], dict,
                                      [true, true, false, true])[1 .. 3]
    let h = s.readHeader
    for i in 0 ..< h.keys.length:
      check h.isNull(i) == s.isNull(i)
    check h.keys.readAt(0) == 1'i32
    check h.keys.readAt(2) == 0'i32
    check h.dictLength == 3

  ltest "dictionary header reports an out-of-range key":
    var raw = newDictionaryArray[int16]([0'i16, 1],
                                        newStringArray(@["x",
                                            "y"]).toArray).toArray
    store(raw.buffers[1], 0, int16(5))
    let wrapped = raw.to(DictionaryArray[int16])
    let h = wrapped.readHeader
    expect ValueError:
      discard h.isNull(0)
    check not h.isNull(1)

  ltest "dictionary header reports a uint64 key above high(int)":
    var raw = newDictionaryArray[uint64]([0'u64, 1],
                                         newStringArray(@["x",
                                             "y"]).toArray).toArray
    store(raw.buffers[1], 0, high(uint64))
    let wrapped = raw.to(DictionaryArray[uint64])
    let h = wrapped.readHeader
    expect ValueError:
      discard h.isNull(0)

  ltest "dictionary header rejects a dictionary without its own bitmap":
    let s = newDictionaryArray[int32]([0'i32],
      newNullArray(1).toArray)
    expect ValueError:
      discard s.readHeader

  ltest "run-end header matches the wrapper":
    let runEnds = newPrimitiveArray[int32]([2'i32, 5, 6]).toArray
    let vals = newPrimitiveArray[int32]([10'i32, 20, 30],
                                        [true, false, true]).toArray
    let s = newRunEndEncodedArray(runEnds, vals, 6, nullable = true)[1 .. 4]
    let h = s.readHeader(int32)
    check h.length == 4
    for i in 0 ..< h.length:
      check h.runIndex(i) == s.runIndex(i)
      check h.isNull(i) == s.isNull(i)
    expect IndexDefect:
      discard h.runIndex(4)

  ltest "run-end header without a values bitmap is never null":
    let runEnds = newPrimitiveArray[int32]([2'i32, 4]).toArray
    let vals = newPrimitiveArray[int32]([10'i32, 20]).toArray
    let s = newRunEndEncodedArray(runEnds, vals)
    let h = s.readHeader(int32)
    for i in 0 ..< h.length:
      check not h.isNull(i)

  ltest "run-end header rejects the wrong run-end type and nested values":
    let runEnds = newPrimitiveArray[int32]([2'i32, 4]).toArray
    let vals = newPrimitiveArray[int32]([10'i32, 20]).toArray
    let s = newRunEndEncodedArray(runEnds, vals)
    expect ValueError:
      discard s.readHeader(int64)
    let unionVals = newSparseUnionArray(
      @[newPrimitiveArray[int32]([1'i32, 2]).toArray], [int8 0, 0]).toArray
    let nested = newRunEndEncodedArray(runEnds, unionVals, 4)
    expect ValueError:
      discard nested.readHeader(int32)

  ltest "sparse union header matches the wrapper":
    let c0 = newPrimitiveArray[int32]([10'i32, 11, 12, 13]).toArray
    let c1 = newPrimitiveArray[int64]([20'i64, 21, 22, 23],
                                      [true, false, true, true]).toArray
    let s = newSparseUnionArray(@[c0, c1], [int8 0, 1, 0, 1])[1 .. 3]
    let h = s.readHeader
    check h.length == 3
    for i in 0 ..< h.length:
      check h.typeId(i) == s.typeId(i)
      check h.valueOffset(i) == s.offset + i
      check h.isNull(i) == s.isNull(i)
    check h.typeId(0) == 1'i8
    check h.isNull(0) # the int64 member's second slot is null
    expect IndexDefect:
      discard h.typeId(3)

  ltest "dense union header matches the wrapper":
    let c0 = newPrimitiveArray[int32]([10'i32, 11]).toArray
    let c1 = newPrimitiveArray[int64]([20'i64, 21], [true, false]).toArray
    let s = newDenseUnionArray(@[c0, c1], [int8 0, 1, 0, 1],
                               [0'i32, 0, 1, 1])[1 .. 3]
    let h = s.readHeader
    check h.length == 3
    for i in 0 ..< h.length:
      check h.typeId(i) == s.typeId(i)
      check h.isNull(i) == s.isNull(i)
    check h.valueOffset(0) == 0
    check h.isNull(0) == false
    check h.isNull(2) == true

  ltest "union header reports an undeclared type id and a bad dense offset":
    var raw = newSparseUnionArray(
      @[newPrimitiveArray[int32]([1'i32, 2]).toArray],
      [int8 0, 0]).toArray
    store(raw.buffers[0], 0, int8 5)
    let wrapped = raw.to(UnionArray)
    let h = wrapped.readHeader
    expect ValueError:
      discard h.isNull(0)
    check not h.isNull(1)
    var rawDense = newDenseUnionArray(@[newPrimitiveArray[int32]([1'i32]).toArray],
                                      [int8 0], [0'i32]).toArray
    store(rawDense.buffers[1], 0, int32 9)
    let wrappedDense = rawDense.to(UnionArray)
    let dh = wrappedDense.readHeader
    expect ValueError:
      discard dh.isNull(0)

  ltest "union header rejects a negative declared type id":
    let u = newSparseUnionArray(@[newPrimitiveArray[int32]([1'i32]).toArray],
                                [int8 -1], [int8 -1])
    expect ValueError:
      discard u.readHeader

  ltest "generic header checks the element type":
    expect ValueError:
      discard newStringArray(["x"]).asArray.readHeader(int32)
    let a = newPrimitiveArray[int32]([5'i32, 6])
    let generic = a.asArray.readHeader(int32)
    let direct = a.readHeader
    check generic.length == direct.length
    for i in 0 ..< generic.length:
      check generic.readAt(i) == direct.readAt(i)

  ltest "empty headers":
    let s = newStringArray(newSeq[string]())
    let h = s.readHeader
    check h.length == 0
    expect IndexDefect:
      discard h.bytesAt(0)
    let child = newPrimitiveArray[int32](newSeq[int32]()).toArray
    let l = newListArray(child, [0])
    let lh = l.readHeader(int32)
    check lh.length == 0
    expect IndexDefect:
      discard lh.bounds(0)

  ltest "dictionary isNull covers a null key and a null entry":
    let dict = newPrimitiveArray[int32]([10'i32, 20], [true, false]).toArray
    let s = newDictionaryArray[int32]([0'i32, 1, 0], dict, [true, true, false])
    check not s.isNull(0)
    check s.isNull(1) # null entry
    check s.isNull(2) # null key

suite "Unchecked header twins":
  # Each unchecked twin must return exactly what its checked counterpart does
  # for every index the caller has already proven in range.
  ltest "primitive":
    let vals = (block:
      var v = newSeq[int32](12)
      for i in 0 ..< v.len: v[i] = int32(i)
      v)
    let validity = (block:
      var v = newSeq[bool](12)
      for i in 0 ..< v.len: v[i] = i mod 4 != 0
      v)
    let s = newPrimitiveArray[int32](vals, validity)[2 .. 10]
    let h = s.readHeader
    for i in 0 ..< h.length:
      check h.unsafeIsNull(i) == h.isNull(i)
      check h.unsafeReadAt(i) == h.readAt(i)

  ltest "var-binary":
    let s = newStringArray(["a", "", "ccc", "dd"], [true, false, true, true])
    let h = s.readHeader
    for i in 0 ..< h.length:
      check h.unsafeIsNull(i) == h.isNull(i)
      check @(h.unsafeBytesAt(i)) == @(h.bytesAt(i))

  ltest "fixed-size binary":
    let vals = @[@[byte 1, 2], @[byte 3, 4], @[byte 5, 6]]
    let s = newFixedSizeBinaryArray(vals, 2, [true, false, true])
    let h = s.readHeader
    for i in 0 ..< h.length:
      check h.unsafeIsNull(i) == h.isNull(i)
      check @(h.unsafeBytesAt(i)) == @(h.bytesAt(i))

  ltest "list and map":
    let child = newPrimitiveArray[int32]([10'i32, 11, 12, 13]).toArray
    let s = newListArray(child, [0, 1, 3, 4], [true, false, true])
    let h = s.readHeader(int32)
    for i in 0 ..< h.length:
      check h.unsafeIsNull(i) == h.isNull(i)
      check h.unsafeBounds(i) == h.bounds(i)
    let keys = newPrimitiveArray[int32]([1'i32, 2]).toArray
    let m = newMapArray(keys, keys, [0, 1, 2], [false, true])
    let mh = m.readHeader
    for i in 0 ..< mh.length:
      check mh.unsafeIsNull(i) == mh.isNull(i)
      check mh.unsafeBounds(i) == mh.bounds(i)

  ltest "struct":
    let s = newStructArray(@[newPrimitiveArray[int32]([1'i32, 2, 3]).toArray],
                           [false, true, true])
    let v = s.readHeader # ValidityHeader
    for i in 0 ..< v.length:
      check v.unsafeIsNull(i) == v.isNull(i)

  ltest "dictionary":
    let dict = newPrimitiveArray[int32]([10'i32, 20], [true, false]).toArray
    let s = newDictionaryArray[int32]([0'i32, 1, 0, 1], dict,
                                      [true, true, false, true])
    let h = s.readHeader
    for i in 0 ..< h.keys.length:
      check h.unsafeIsNull(i) == h.isNull(i)

  ltest "run-end encoded":
    let runEnds = newPrimitiveArray[int32]([2'i32, 5, 6]).toArray
    let vals = newPrimitiveArray[int32]([10'i32, 20, 30],
                                        [true, false, true]).toArray
    let s = newRunEndEncodedArray(runEnds, vals, 6, nullable = true)[1 .. 4]
    let h = s.readHeader(int32)
    for i in 0 ..< h.length:
      check h.unsafeIsNull(i) == h.isNull(i)
      check h.unsafeRunIndex(i) == h.runIndex(i)

  ltest "union":
    let c0 = newPrimitiveArray[int32]([10'i32, 11]).toArray
    let c1 = newPrimitiveArray[int64]([20'i64, 21], [true, false]).toArray
    let s = newDenseUnionArray(@[c0, c1], [int8 0, 1, 0, 1],
                               [0'i32, 0, 1, 1])[1 .. 3]
    let h = s.readHeader
    for i in 0 ..< h.length:
      check h.unsafeIsNull(i) == h.isNull(i)
      check h.unsafeTypeId(i) == h.typeId(i)
      check h.unsafeValueOffset(i) == h.valueOffset(i)

suite "validIndices iterator":
  # The iterator yields exactly the non-null positions, independent of how the
  # validity bitmap happens to be aligned relative to the slice.
  proc checkAgainstWrapper[T](a: PrimitiveArray[T]) =
    let h = a.readHeader
    var seen: seq[int]
    for i in validIndices(h): seen.add i
    var expected: seq[int]
    for i in 0 ..< a.len:
      if not a.isNull(i): expected.add i
    check seen == expected

  ltest "matches the wrapper at every slice alignment":
    var vals = newSeq[int32](40)
    var validity = newSeq[bool](40)
    for i in 0 ..< 40:
      vals[i] = int32(i)
      validity[i] = i mod 3 != 0
    let full = newPrimitiveArray[int32](vals, validity)
    for start in 0 .. 9:
      checkAgainstWrapper(full[start .. 39])

  ltest "no bitmap yields every index":
    let a = newPrimitiveArray[int32]([1'i32, 2, 3])
    let h = a.readHeader
    var seen: seq[int]
    for i in validIndices(h): seen.add i
    check seen == @[0, 1, 2]

  ltest "all-null and empty arrays":
    let a = newPrimitiveArray[int32]([1'i32, 2], [false, false])
    let h = a.readHeader
    var seen: seq[int]
    for i in validIndices(h): seen.add i
    check seen.len == 0
    let e = newPrimitiveArray[int32](newSeq[int32]())
    let eh = e.readHeader
    for i in validIndices(eh): seen.add i
    check seen.len == 0

  ltest "var-binary, fixed-size binary and list headers agree with isNull":
    let s = newStringArray(["a", "b", "c", "d"], [true, false, true, false])
    let sh = s.readHeader
    var got: seq[int]
    for i in validIndices(sh): got.add i
    check got == @[0, 2]

    let f = newFixedSizeBinaryArray(@[@[byte 1], @[byte 2], @[byte 3]],
                                    1, [false, true, true])
    let fh = f.readHeader
    got = @[]
    for i in validIndices(fh): got.add i
    check got == @[1, 2]

    let child = newPrimitiveArray[int32]([10'i32, 11, 12]).toArray
    let l = newListArray(child, [0, 1, 2, 3], [true, true, false])
    let lh = l.readHeader(int32)
    got = @[]
    for i in validIndices(lh): got.add i
    check got == @[0, 1]

  ltest "dictionary and run-end headers agree with isNull":
    let dict = newPrimitiveArray[int32]([10'i32, 20], [true, false]).toArray
    let d = newDictionaryArray[int32]([0'i32, 1, 0, 1], dict,
                                      [true, true, false, true])
    let dh = d.readHeader
    var got: seq[int]
    for i in validIndices(dh): got.add i
    var expected: seq[int]
    for i in 0 ..< d.len:
      if not d.isNull(i): expected.add i
    check got == expected

    let runEnds = newPrimitiveArray[int32]([2'i32, 5, 6]).toArray
    let vals = newPrimitiveArray[int32]([10'i32, 20, 30],
                                        [true, false, true]).toArray
    let r = newRunEndEncodedArray(runEnds, vals, 6, nullable = true)
    let rh = r.readHeader(int32)
    got = @[]
    for (i, run) in validRuns(rh): got.add i
    expected = @[]
    for i in 0 ..< r.len:
      if not r.isNull(i): expected.add i
    check got == expected

suite "validIndices bitmap alignment and masks":
  # Every head shift, every body byte value and every tail length, compared
  # against a bit-at-a-time model of the same bitmap window.
  proc modelIndices(bitmap: openArray[byte], start, length: int): seq[int] =
    for i in 0 ..< length:
      let bit = start + i
      let b = (bitmap[bit shr 3] shr (bit and 7)) and 1'u8
      if b != 0'u8:
        result.add i

  ltest "all shifts, tails and sparse/dense byte masks":
    var bitmap = newSeq[byte](16)
    for byteIdx in 0 ..< bitmap.len:
      # Mix of full, empty and sparse bytes so each mask class is exercised.
      let m = byteIdx mod 4
      bitmap[byteIdx] =
        if m == 0: 0xff'u8
        elif m == 1: 0x00'u8
        elif m == 2: 0x55'u8
        else: 0x92'u8
    for shift in 0 ..< 8:
      for length in [0, 1, 7, 8, 9, 15, 16, 23, 24]:
        var got: seq[int]
        for i in validIndices(addr bitmap[0], shift, length): got.add i
        check got == modelIndices(bitmap, shift, length)

  ltest "all valid and all null arrays at every shift":
    for shift in 0 ..< 8:
      var allValid = newSeq[byte](16)
      var allNull = newSeq[byte](16)
      for i in 0 ..< 16 * 8:
        if i >= shift:
          setBit(addr allValid[0], i - shift, true)
      var got: seq[int]
      for i in validIndices(addr allValid[0], shift, 20): got.add i
      var expected: seq[int]
      for i in 0 ..< 20: expected.add i
      check got == expected
      got = @[]
      for i in validIndices(addr allNull[0], shift, 20): got.add i
      check got.len == 0

  ltest "sliced wrapper agrees at every start offset":
    var vals = newSeq[int32](48)
    var validity = newSeq[bool](48)
    for i in 0 ..< 48:
      vals[i] = int32(i)
      validity[i] = i mod 7 != 0 and i mod 5 != 0
    let full = newPrimitiveArray[int32](vals, validity)
    for start in 0 ..< 13:
      let s = full[start .. 47]
      let h = s.readHeader
      var got: seq[int]
      for i in validIndices(h): got.add i
      var expected: seq[int]
      for i in 0 ..< s.len:
        if not s.isNull(i): expected.add i
      check got == expected

suite "Wide header offsets and limbs":
  ltest "64-bit spans beyond 4 GiB keep their full length":
    # Synthetic header over a one-byte data buffer: the offsets are what carry
    # the >4 GiB span, so no large allocation is needed.
    let offs = [0'i64, 5_000_000_000'i64, 5_000_000_123'i64]
    var h: VarBinaryReadHeader[int64]
    h.offsets = cast[ptr UncheckedArray[int64]](unsafeAddr offs[0])
    h.data = nil
    h.length = 2
    check h.unsafeBytesLen(0) == 5_000_000_000
    check h.unsafeBytesLen(1) == 123

    let loffs = [0'i64, 4_300_000_000'i64, 4_300_000_007'i64]
    var lh: ListReadHeader[int64]
    lh.offsets = cast[ptr UncheckedArray[int64]](unsafeAddr loffs[0])
    lh.length = 2
    check lh.unsafeBoundsLen(0) == 4_300_000_000
    check lh.unsafeBoundsLen(1) == 7

  ltest "int32 spans keep their existing arithmetic":
    let offs = [0'i32, 7'i32]
    var h: VarBinaryReadHeader[int32]
    h.offsets = cast[ptr UncheckedArray[int32]](unsafeAddr offs[0])
    h.data = nil
    h.length = 1
    check h.unsafeBytesLen(0) == 7

  ltest "Int128 and Int256 reads preserve non-zero high limbs":
    let wide = [Int128(limbs: [1'u64, 0x8000_0000_0000_0001'u64]),
                Int128(limbs: [2'u64, 0xffff_ffff_ffff_ffff'u64])]
    let s = newDecimalArray[Int128](wide, 38, 2)
    let h = s.readHeader
    for i in 0 ..< h.length:
      check h.readAt(i) == wide[i]

    let wider = [Int256(limbs: [3'u64, 0'u64, 0x8000_0000_0000_0000'u64, 1'u64])]
    let t = newDecimalArray[Int256](wider, 76, 2)
    let th = t.readHeader
    let iv = th.readAt(0)
    check iv == wider[0]
    check iv.limbs[2] == 0x8000_0000_0000_0000'u64

suite "Header items iterator":
  # `items(h)` feeds `PrimitiveArray.items`, so it must agree with the wrapper
  # at every slice alignment (nonzero payload/validity phases), every tail
  # length, with no bitmap, and with an all-null window over a nil payload.

  ltest "int32 headers agree with the source at every slice alignment and tail":
    var vals = newSeq[int32](41)
    var validity = newSeq[bool](41)
    for i in 0 ..< 41:
      vals[i] = int32(i * 3 - 7)
      validity[i] = i mod 3 != 0 and i mod 7 != 0
    let full = newPrimitiveArray[int32](vals, validity)
    for start in 0 .. 9:
      for n in [1, 7, 8, 9, 16, 23]:
        let s = full[start .. start + n - 1]
        var got: seq[Option[int32]]
        for v in items(s.readHeader): got.add v
        check got.len == n
        var expected: seq[Option[int32]]
        for i in 0 ..< n:
          expected.add (if validity[start + i]: some(vals[start + i])
                        else: none(int32))
        check got == expected
        check got == toSeq(s.items)

  ltest "bool headers agree with the source at every bit alignment and tail":
    var vals = newSeq[bool](41)
    var validity = newSeq[bool](41)
    for i in 0 ..< 41:
      vals[i] = i mod 2 == 0
      validity[i] = i mod 5 != 0
    let full = newPrimitiveArray[bool](vals, validity)
    for start in 0 .. 9:
      for n in [1, 7, 8, 9, 16, 23]:
        let s = full[start .. start + n - 1]
        let h = s.readHeader
        # Slicing puts payload and validity phases at this alignment.
        check h.bitOffset == start mod 8
        check h.validity.shift == start mod 8
        var got: seq[Option[bool]]
        for v in items(h): got.add v
        check got.len == n
        var expected: seq[Option[bool]]
        for i in 0 ..< n:
          expected.add (if validity[start + i]: some(vals[start + i])
                        else: none(bool))
        check got == expected
        check got == toSeq(s.items)

  ltest "no bitmap yields every value":
    let a = newPrimitiveArray[int32]([4'i32, 5, 6])
    check a.readHeader.validity.bits == nil
    var got: seq[Option[int32]]
    for v in items(a.readHeader): got.add v
    check got == @[some(4'i32), some(5'i32), some(6'i32)]
    let b = newPrimitiveArray[bool]([true, false, true, true, false])
    check b.readHeader.validity.bits == nil
    var gotB: seq[Option[bool]]
    for v in items(b.readHeader): gotB.add v
    check gotB == @[some(true), some(false), some(true), some(true), some(false)]
    # Long enough to force nil-bitmap body and tail handling.
    var flags = newSeq[bool](20)
    for i in 0 ..< 20: flags[i] = i mod 3 == 0
    let c = newPrimitiveArray[bool](flags)
    check c.readHeader.validity.bits == nil
    var gotC: seq[Option[bool]]
    for v in items(c.readHeader): gotC.add v
    check gotC == toSeq(c.items)
    check gotC.len == 20
    let empty = newPrimitiveArray[int32](newSeq[int32]())
    check toSeq(items(empty.readHeader)).len == 0

  ltest "independent payload and validity phases":
    # Synthetic header: payload starts at bit 5, validity at bit 3. Payload
    # bits [5, 25), validity bits [3, 23): head, two body bytes whose validity
    # windows straddle two bytes, tail.
    var payload = newSeq[byte](4)
    var validity = newSeq[byte](3)
    for i in 0 ..< 20:
      setBit(addr payload[0], 5 + i, i mod 3 == 0)
      setBit(addr validity[0], 3 + i, i mod 4 != 0)
    var h: PrimitiveReadHeader[bool]
    h.data = addr payload[0]
    h.bitOffset = 5
    h.length = 20
    h.validity = ValidityBits(bits: addr validity[0], shift: 3)
    var expected: seq[Option[bool]]
    for i in 0 ..< 20:
      expected.add (if getBit(addr validity[0], 3 + i):
                      some(getBit(addr payload[0], 5 + i)) else: none(bool))
    var got: seq[Option[bool]]
    for v in items(h): got.add v
    check got == expected

  ltest "all-null windows never read the payload":
    var zeros = [0'u8, 0'u8, 0'u8]
    var h: PrimitiveReadHeader[int32]
    h.data = nil # would fault on any payload read
    h.length = 3
    h.validity = ValidityBits(bits: addr zeros[0], shift: 0)
    var got: seq[Option[int32]]
    for v in items(h): got.add v
    check got == @[none(int32), none(int32), none(int32)]

    # bool: head (6 slots), one all-null body byte and a tail, nil payload.
    var b: PrimitiveReadHeader[bool]
    b.data = nil
    b.bitOffset = 2
    b.length = 16
    b.validity = ValidityBits(bits: addr zeros[0], shift: 2)
    var gotB: seq[Option[bool]]
    for v in items(b): gotB.add v
    check gotB.len == 16
    check gotB.allIt(it.isNone)

  ltest "dense, empty and mixed validity chunks, with tails":
    # Three aligned chunks: all null, all valid, alternating; then a tail.
    var vals = newSeq[bool](27)
    var validity = newSeq[bool](27)
    for i in 0 ..< 27:
      vals[i] = i mod 2 == 0
      validity[i] = if i < 8: false
                    elif i < 16: true
                    else: i mod 2 == 1
    let a = newPrimitiveArray[bool](vals, validity)
    for start in [0, 8, 16, 3]:
      let s = a[start .. 26]
      var got: seq[Option[bool]]
      for v in items(s.readHeader): got.add v
      check got.len == 27 - start
      check got == toSeq(s.items)
    # The all-null chunk must not consult the payload at all.
    var nulls = a[0 .. 7]
    var allNull: seq[Option[bool]]
    for v in items(nulls.readHeader): allNull.add v
    check allNull.allIt(it.isNone)

    # No bitmap: payload-only body and tail, at every start phase.
    var flags = newSeq[bool](24)
    for i in 0 ..< 24: flags[i] = i mod 3 == 0
    let plain = newPrimitiveArray[bool](flags)
    for start in 0 .. 7:
      let s = plain[start .. 23]
      var got: seq[Option[bool]]
      for v in items(s.readHeader): got.add v
      check got == toSeq(s.items)

  ltest "validity bits outside the window are ignored":
    # The parent contract: a partial validity chunk must mask its unused bits
    # before the payload is considered readable. 0xFE with shift 0 and length 1
    # is a single null slot, so the nil payload must not be dereferenced.
    var tail = [0xFE'u8, 0xFE'u8]
    var one: PrimitiveReadHeader[bool]
    one.data = nil
    one.length = 1
    one.validity = ValidityBits(bits: addr tail[0], shift: 0)
    var got: seq[Option[bool]]
    for v in items(one): got.add v
    check got == @[none(bool)]

    # Every shift and short length: only the window's own bits count, the set
    # bits before `shift` and past `shift + length` are outside it.
    for shift in 0 .. 7:
      for len in 1 .. 8:
        var bits = [0xFF'u8, 0xFF'u8, 0xFF'u8]
        for k in 0 ..< len: setBit(addr bits[0], shift + k, false)
        var h: PrimitiveReadHeader[bool]
        h.data = nil
        h.length = len
        h.validity = ValidityBits(bits: addr bits[0], shift: shift)
        var allNull: seq[Option[bool]]
        for v in items(h): allNull.add v
        check allNull.len == len
        check allNull.allIt(it.isNone)

        # Same window with every bit set must read the payload exactly `len`
        # times, i.e. never past the last slot of the window.
        var payload = [0xFF'u8, 0xFF'u8, 0xFF'u8]
        setBit(addr bits[0], shift + len - 1, true)
        var h2: PrimitiveReadHeader[bool]
        h2.data = addr payload[0]
        h2.bitOffset = 0
        h2.length = len
        h2.validity = ValidityBits(bits: addr bits[0], shift: shift)
        var mixed: seq[Option[bool]]
        for v in items(h2): mixed.add v
        check mixed.len == len
        check mixed[^1] == some(true)
        for k in 0 ..< len - 1:
          check mixed[k].isNone

  ltest "bool tail never overreads a partial payload byte":
    # Bits 3..7 of a single-byte payload: five head slots, no body byte.
    var one = [0b0001_0110'u8]
    var h: PrimitiveReadHeader[bool]
    h.data = addr one[0]
    h.bitOffset = 3
    h.length = 5
    var got: seq[Option[bool]]
    for v in items(h): got.add v
    check got == @[some(false), some(true), some(false), some(false),
                   some(false)]
