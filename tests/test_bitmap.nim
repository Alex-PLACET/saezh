## Arrow bitmaps: LSB-first access, null counting, insert/delete shifting.

import std/[unittest, random, sequtils]
import saezh/[buffer, bitmap]
import ./helpers

const
  seed = 42
    ## Fixed seed so the randomised insert/delete model reproduces.
  iterations = 500
    ## Random bitmap edits checked against the model.

suite "bitmap":
  ltest "get/set":
    var b = newBuffer(2)
    setBit(b.dataPtr, 0, true)
    setBit(b.dataPtr, 9, true)
    check getBit(b.dataPtr, 0)
    check not getBit(b.dataPtr, 1)
    check getBit(b.dataPtr, 9)
    setBit(b.dataPtr, 0, false)
    check not getBit(b.dataPtr, 0)
    check cast[ptr UncheckedArray[byte]](b.dataPtr)[1] == 0b00000010

  ltest "countClearBits":
    var bits: seq[bool]
    for i in 0 ..< 200:
      bits.add (i mod 3 == 0)
    let b = packBits(bits)
    for start in 0 ..< 40:
      for n in 0 ..< 60:
        var expected = 0
        for i in start ..< start + n:
          if not bits[i]:
            inc expected
        check countClearBits(b.dataPtr, start, n) == expected
    check countClearBits(b.dataPtr, 199, 1) == 1
    check countClearBits(b.dataPtr, 0, 0) == 0

  ltest "byte-wise validity preserves offsets and partial tails":
    for pattern in 0 ..< 4:
      var model = newSeq[bool](47)
      for i in 0 ..< model.len:
        model[i] = case pattern
          of 0: false
          of 1: true
          of 2: (i mod 2) == 0
          else: (i mod 7) == 3
      let bitmap = packBits(model)
      for start in 0 ..< 16:
        for length in [0, 1, 7, 8, 9, 15, 16, 31, 32]:
          var seen: seq[bool]
          for valid in bitmapValidity(bitmap.dataPtr, start, length):
            seen.add valid
          check seen == model[start ..< start + length]
    for length in [-1, 0, 1, 7, 8, 9, 16, 31]:
      var seen: seq[bool]
      for valid in bitmapValidity(nil, 13, length):
        seen.add valid
      check seen == newSeqWith(max(length, 0), true)

  ltest "copyBits":
    let src = packBits(@[true, false, true, true, false, false, true, false, true])
    var dst = newBuffer(2)
    copyBits(dst.dataPtr, 0, src.dataPtr, 0, 9)
    for i in 0 ..< 9:
      check getBit(dst.dataPtr, i) == getBit(src.dataPtr, i)
    var dst2 = newBuffer(2)
    copyBits(dst2.dataPtr, 3, src.dataPtr, 1, 6)
    for i in 0 ..< 6:
      check getBit(dst2.dataPtr, 3 + i) == getBit(src.dataPtr, 1 + i)

  ltest "packBits LSB-first":
    let b = packBits(@[true, false, true, true])
    check cast[ptr UncheckedArray[byte]](b.dataPtr)[0] == 0b1101

  ltest "insert/delete bits against a model":
    var r = initRand(seed)
    var model: seq[bool]
    var bitLen = 0
    var b = newBuffer(0)
    for iter in 0 ..< iterations:
      if model.len == 0 or r.rand(1) == 0:
        let pos = if model.len == 0: 0 else: r.rand(model.len)
        let n = r.rand(5)
        var srcBits: seq[bool]
        for _ in 0 ..< n:
          srcBits.add r.rand(1) == 0
        let src = packBits(srcBits)
        insertBits(b, bitLen, pos, src.dataPtr, 0, n)
        for i in 0 ..< n:
          model.insert(srcBits[i], pos + i)
        bitLen += n
      else:
        let pos = r.rand(model.len)
        let n = min(r.rand(4) + 1, model.len - pos)
        deleteBits(b, bitLen, pos, n)
        for _ in 0 ..< n:
          model.delete(pos)
        bitLen -= n
      check bitLen == model.len
      # verify all bits
      for i in 0 ..< bitLen:
        if getBit(b.dataPtr, i) != model[i]:
          check getBit(b.dataPtr, i) == model[i]
          break
    # tail bits beyond bitLen must be cleared after deletes
    for i in bitLen ..< b.len * 8:
      check not getBit(b.dataPtr, i)

  ltest "insertConstBits":
    var b = newBuffer(0)
    var model: seq[bool]
    insertConstBits(b, 0, 0, 3, true)
    model = @[true, true, true]
    insertConstBits(b, 3, 1, 2, false)
    model.insert(false, 1)
    model.insert(false, 1)
    for i, v in model:
      check getBit(b.dataPtr, i) == v

  ltest "insertBits cross-word and unaligned":
    var srcBits: seq[bool]
    for i in 0 ..< 200:
      srcBits.add (i mod 2 == 0)
    let src = packBits(srcBits)
    var model: seq[bool]
    for i in 0 ..< 100:
      model.add (i mod 5 == 0)
    var b = packBits(model)
    insertBits(b, 100, 37, src.dataPtr, 5, 130)
    for i in 0 ..< 130:
      model.insert(srcBits[5 + i], 37 + i)
    for i, v in model:
      check getBit(b.dataPtr, i) == v

  ltest "fillBits and packBitsInto match a bit model at every offset":
    # Every start shift and length across byte boundaries; bits outside the
    # written range must keep their previous value.
    var r = initRand(7)
    for start in 0 ..< 17:
      for n in 0 ..< 40:
        var model = newSeq[bool](64)
        for i in 0 ..< model.len: model[i] = r.rand(1) == 1
        var b = packBits(model)
        let fill = r.rand(1) == 1
        fillBits(b.dataPtr, start, n, fill)
        for i in start ..< start + n: model[i] = fill
        for i, v in model: check getBit(b.dataPtr, i) == v
        var vals = newSeq[bool](n)
        for i in 0 ..< n: vals[i] = r.rand(1) == 1
        packBitsInto(b.dataPtr, start, vals)
        for i in 0 ..< n: model[start + i] = vals[i]
        for i, v in model: check getBit(b.dataPtr, i) == v
