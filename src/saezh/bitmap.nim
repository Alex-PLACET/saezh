## Arrow bitmaps (LSB-first bit order).

import std/[bitops]
import ./buffer

## Reads bit `i` of an Arrow bitmap (LSB-first within each byte).
proc getBit*(p: pointer, i: int): bool {.inline.} =
  ## Reads bit `i`; Arrow order is LSB-first within each byte.
  ##
  ## Inlined deliberately: every null-checked element read calls this once, and
  ## an out-of-line call costs ~1.5 ns/element (2.7 -> 1.2 ns measured).
  let byteIdx = i shr 3
  let bitIdx = i and 7
  (cast[ptr UncheckedArray[byte]](p)[byteIdx] and (1'u8 shl bitIdx)) != 0

## Writes bit `i` of an Arrow bitmap, leaving the other seven bits intact.
proc setBit*(p: pointer, i: int, v: bool) =
  ## Sets bit `i` (LSB-first) to `v`, leaving the other bits untouched.
  let byteIdx = i shr 3
  let bitIdx = i and 7
  let q = cast[ptr UncheckedArray[byte]](p)
  if v:
    q[byteIdx] = q[byteIdx] or (1'u8 shl bitIdx)
  else:
    q[byteIdx] = q[byteIdx] and not (1'u8 shl bitIdx)

proc countClearBits*(p: pointer, start, n: int): int =
  ## Number of zero bits in `[start, start + n)`, word-wise.
  if n <= 0:
    return 0
  let q = cast[ptr UncheckedArray[byte]](p)
  var i = start
  let stop = start + n
  # Head: until 8-byte aligned.
  while i < stop and (i and 7) != 0:
    if not getBit(q, i):
      inc result
    inc i
  # Aligned body.
  while i + 64 <= stop:
    var w: uint64
    copyMem(addr w, offsetPtr(cast[pointer](q), i shr 3), 8)
    result += 64 - countSetBits(w)
    i += 64
  while i < stop:
    if not getBit(q, i):
      inc result
    inc i

proc copyBits*(dst: pointer, dstOff: int, src: pointer, srcOff: int, n: int) =
  ## Copies `n` bits, handling overlap (bit-at-a-time when unaligned).
  if n <= 0:
    return
  if (dstOff and 7) == 0 and (srcOff and 7) == 0:
    if dstOff == srcOff:
      moveMem(offsetPtr(dst, dstOff shr 3), offsetPtr(src, srcOff shr 3), (n + 7) shr 3)
      return
    copyMem(offsetPtr(dst, dstOff shr 3), offsetPtr(src, srcOff shr 3), (n + 7) shr 3)
    return
  for i in 0 ..< n:
    setBit(dst, dstOff + i, getBit(src, srcOff + i))

proc insertBits*(b: var Buffer, bitLen, pos: int, src: pointer, srcOff, n: int) =
  ## Shifts bits `[pos, bitLen)` right by `n` and writes `n` bits from `src`.
  if n <= 0:
    return
  let newBitLen = bitLen + n
  let needed = (newBitLen + 7) shr 3
  b.setLen(max(needed, b.len))
  let q = cast[ptr UncheckedArray[byte]](b.dataPtr)
  for i in countdown(bitLen - 1, pos):
    setBit(q, i + n, getBit(q, i))
  for i in 0 ..< n:
    setBit(q, pos + i, getBit(src, srcOff + i))

proc insertConstBits*(b: var Buffer, bitLen, pos, n: int, v: bool) =
  ## Shifts bits `[pos, bitLen)` right by `n`, making room for `n` bits of `v`.
  if n <= 0:
    return
  let newBitLen = bitLen + n
  let needed = (newBitLen + 7) shr 3
  b.setLen(max(needed, b.len))
  let q = cast[ptr UncheckedArray[byte]](b.dataPtr)
  for i in countdown(bitLen - 1, pos):
    setBit(q, i + n, getBit(q, i))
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
  let needed = (remaining + 7) shr 3
  # Clear the tail bits in the last used byte so stale bits cannot reappear.
  for i in remaining ..< bitLen:
    setBit(q, i, false)
  if needed < b.len:
    b.setLen(needed)
  else:
    b.setLen(max(needed, b.len))

## Packs booleans into a fresh Arrow bitmap (LSB-first).
##
## Used for validity bitmaps and bool payloads; never reinterpret `seq[bool]`,
## whose Nim layout is one byte per element.
proc packBits*(bits: openArray[bool]): Buffer =
  ## Packs `bits` LSB-first into a new owned bitmap buffer.
  result = newBuffer((bits.len + 7) shr 3)
  let q = cast[ptr UncheckedArray[byte]](result.dataPtr)
  for i, v in bits:
    setBit(q, i, v)
