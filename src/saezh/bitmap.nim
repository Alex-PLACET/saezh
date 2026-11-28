## Arrow bitmaps (LSB-first bit order).

import std/[bitops]
import ./buffer

const
  bitsPerByte* = 8
    ## Bits in one bitmap byte.
  byteIndexShift* = 3
    ## `bit shr byteIndexShift` is the byte holding the bit.
  bitIndexMask* = bitsPerByte - 1
    ## `bit and bitIndexMask` is the bit's position inside that byte.
  wordBits = sizeof(uint64) * bitsPerByte
    ## Bits in the word `countClearBits` reads at a time.

proc bytesForBits*(bits: int): int {.inline.} =
  ## Byte count needed for `bits` bitmap bits, rounded up.
  (bits + bitIndexMask) shr byteIndexShift

## Reads bit `i` of an Arrow bitmap (LSB-first within each byte).
# Indexes a `ptr UncheckedArray` with bound checks off, so the body cannot
# raise; `enforceNoRaises` records that, and callers stop polling the error
# flag after each call (the poll cost ~0.3 ns/element in a checked loop).
{.push overflowChecks: off.}
{.push boundChecks: off.}
proc getBit*(p: pointer, i: int): bool {.inline, enforceNoRaises.} =
  ## Reads bit `i`; Arrow order is LSB-first within each byte.
  ##
  ## Inlined deliberately: every null-checked element read calls this once, and
  ## an out-of-line call costs ~1.5 ns/element (2.7 -> 1.2 ns measured).
  ## With no `[]` that can raise, callers stop polling the exception flag.
  let byteIdx = i shr byteIndexShift
  let bitIdx = i and bitIndexMask
  ((cast[ptr UncheckedArray[byte]](p)[byteIdx] shr bitIdx) and 1'u8) != 0'u8
{.pop.}
{.pop.}

iterator bitmapValidity*(bitmap: pointer, start, length: int): bool =
  ## Validity flags in `[start, start + length)`, reading each byte once.
  ## A nil bitmap means all valid; nonpositive lengths yield nothing.
  ## Otherwise `start` must be nonnegative and storage must cover the range.
  if length > 0:
    if bitmap == nil:
      for i in 0 ..< length:
        yield true
    else:
      let bytes = cast[ptr UncheckedArray[byte]](bitmap)
      var physical = uint(start)
      var remaining = uint(length)
      while remaining > 0:
        let skip = physical and uint(bitIndexMask)
        let count = min(uint(bitsPerByte) - skip, remaining)
        var bits = bytes[cast[int](physical shr byteIndexShift)] shr skip
        for bit in 0'u ..< count:
          yield (bits and 1'u8) != 0
          bits = bits shr 1
        physical += count
        remaining -= count

## Writes bit `i` of an Arrow bitmap, leaving the other seven bits intact.
proc setBit*(p: pointer, i: int, v: bool) {.inline.} =
  ## Sets bit `i` (LSB-first) to `v`, leaving the other bits untouched.
  let byteIdx = i shr byteIndexShift
  let bitIdx = i and bitIndexMask
  let q = cast[ptr UncheckedArray[byte]](p)
  if v:
    q[byteIdx] = q[byteIdx] or (1'u8 shl bitIdx)
  else:
    q[byteIdx] = q[byteIdx] and not (1'u8 shl bitIdx)

proc fillBits*(p: pointer, start, n: int, v: bool) =
  ## Sets bits `[start, start + n)` to `v`: whole bytes at once, bit by bit only
  ## in the unaligned head and tail. Bits outside the range are untouched.
  var i = start
  let stop = start + n
  while i < stop and (i and bitIndexMask) != 0:
    setBit(p, i, v)
    inc i
  let fullBytes = (stop - i) shr byteIndexShift
  if fullBytes > 0:
    let q = cast[ptr UncheckedArray[byte]](p)
    let first = i shr byteIndexShift
    for k in first ..< first + fullBytes:
      q[k] = (if v: 0xff'u8 else: 0'u8)
    i += fullBytes * bitsPerByte
  while i < stop:
    setBit(p, i, v)
    inc i

proc packBitsInto*(p: pointer, start: int, bits: openArray[bool]) =
  ## Writes `bits` LSB-first at bit `start`: eight values per byte store, bit by
  ## bit only in the unaligned head and tail. Bits outside the range are
  ## untouched.
  let q = cast[ptr UncheckedArray[byte]](p)
  var j = 0
  while j < bits.len and ((start + j) and bitIndexMask) != 0:
    setBit(p, start + j, bits[j])
    inc j
  while j + bitsPerByte <= bits.len:
    var b = 0'u8
    for k in 0 ..< bitsPerByte:
      b = b or (uint8(bits[j + k]) shl k)
    q[(start + j) shr byteIndexShift] = b
    j += bitsPerByte
  while j < bits.len:
    setBit(p, start + j, bits[j])
    inc j

proc countClearBits*(p: pointer, start, n: int): int =
  ## Number of zero bits in `[start, start + n)`, word-wise.
  if n <= 0:
    return 0
  let q = cast[ptr UncheckedArray[byte]](p)
  var i = start
  let stop = start + n
  # Head: until word-aligned.
  while i < stop and (i and bitIndexMask) != 0:
    if not getBit(q, i):
      inc result
    inc i
  # Aligned body.
  while i + wordBits <= stop:
    var w: uint64
    copyMem(addr w, offsetPtr(cast[pointer](q), i shr byteIndexShift),
            sizeof(uint64))
    result += wordBits - countSetBits(w)
    i += wordBits
  while i < stop:
    if not getBit(q, i):
      inc result
    inc i

proc copyBits*(dst: pointer, dstOff: int, src: pointer, srcOff: int, n: int) =
  ## Copies `n` bits, handling overlap (bit-at-a-time when unaligned).
  if n <= 0:
    return
  if (dstOff and bitIndexMask) == 0 and (srcOff and bitIndexMask) == 0:
    # `moveMem`, not `copyMem`: the ranges may overlap, and memmove is defined
    # for that case.
    moveMem(offsetPtr(dst, dstOff shr byteIndexShift),
            offsetPtr(src, srcOff shr byteIndexShift), bytesForBits(n))
    return
  for i in 0 ..< n:
    setBit(dst, dstOff + i, getBit(src, srcOff + i))

proc openGap(b: var Buffer, bitLen, pos, n: int): ptr UncheckedArray[byte] =
  ## Makes room for `n` bits at `pos` by shifting `[pos, bitLen)` right, and
  ## returns the byte pointer the fill loop writes through.
  b.setLen(max(bytesForBits(bitLen + n), b.len))
  result = cast[ptr UncheckedArray[byte]](b.dataPtr)
  for i in countdown(bitLen - 1, pos):
    setBit(result, i + n, getBit(result, i))

proc insertBits*(b: var Buffer, bitLen, pos: int, src: pointer, srcOff, n: int) =
  ## Shifts bits `[pos, bitLen)` right by `n` and writes `n` bits from `src`.
  if n <= 0:
    return
  let q = openGap(b, bitLen, pos, n)
  for i in 0 ..< n:
    setBit(q, pos + i, getBit(src, srcOff + i))

proc insertConstBits*(b: var Buffer, bitLen, pos, n: int, v: bool) =
  ## Shifts bits `[pos, bitLen)` right by `n`, making room for `n` bits of `v`.
  if n <= 0:
    return
  let q = openGap(b, bitLen, pos, n)
  for i in 0 ..< n:
    setBit(q, pos + i, v)

proc deleteBits*(b: var Buffer, bitLen, pos, n: int) =
  ## Removes `n` bits at `pos`, shifting the rest left and clearing the tail so
  ## stale bits cannot reappear.
  if n <= 0:
    return
  let q = cast[ptr UncheckedArray[byte]](b.dataPtr)
  for i in pos ..< bitLen - n:
    setBit(q, i, getBit(q, i + n))
  let remaining = bitLen - n
  # Clear the tail bits in the last used byte so stale bits cannot reappear.
  for i in remaining ..< bitLen:
    setBit(q, i, false)
  b.setLen(bytesForBits(remaining))

## Packs booleans into a fresh Arrow bitmap (LSB-first).
##
## Used for validity bitmaps and bool payloads; never reinterpret `seq[bool]`,
## whose Nim layout is one byte per element.
proc packBits*(bits: openArray[bool]): Buffer =
  ## Packs `bits` LSB-first into a new owned bitmap buffer.
  result = newBuffer(bytesForBits(bits.len))
  packBitsInto(result.dataPtr, 0, bits)

proc packValidity*(valid: openArray[bool]): Buffer =
  ## Validity bitmap of `valid`, or an empty buffer when no slot is null.
  if false in valid: packBits(valid) else: newBuffer(0)
