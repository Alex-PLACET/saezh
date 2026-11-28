## Edge paths of `Buffer` and `Bitmap`: foreign/borrowed storage, growth,
## zero-length cases and unaligned access.

import std/[unittest, sequtils]
import saezh
import ./helpers

suite "Buffer edge paths":
  ltest "unaligned buffer arithmetic":
    var b = newBuffer(10)
    store(b, 0, 0x11223344'i32)
    check load[int32](b, 0) == 0x11223344'i32
    # 1-byte access at every offset exercises the copyMem paths.
    for i in 0 ..< 10:
      store(b, i, byte(i))
    for i in 0 ..< 10:
      check load[byte](b, i) == byte(i)

  ltest "foreign buffer with zero length":
    var root: ArrowArray
    var owner = newForeignRef(root)
    let mem = allocShared0(1)
    var b = foreignBuffer(mem, 0, owner)
    check b.len == 0
    b.ensureOwned()
    check b.kind == bkOwned
    check b.len == 0
    deallocShared(mem)

  ltest "reserve on a foreign buffer uses the copied capacity":
    var root: ArrowArray
    var owner = newForeignRef(root)
    let mem = allocShared0(8)
    cast[ptr UncheckedArray[byte]](mem)[0] = 7
    var b = foreignBuffer(mem, 4, owner)
    b.reserve(100)
    check b.kind == bkOwned
    check b.len == 4
    check load[byte](b, 0) == 7
    check b.cap >= 100
    b.add([9'u8])
    check b.len == 5
    deallocShared(mem)

  ltest "reserve growth preserves contents and frees old storage":
    var b = toBuffer([1'u8, 2, 3])
    let before = bytesAllocated()
    b.reserve(b.cap * 4)
    check b.len == 3
    check b.toOpenArray().toSeq == @[byte 1, 2, 3]
    # Exactly one allocation of the new capacity replaced the old one.
    check bytesAllocated() == before + int64(b.cap - 64)
    let grown = bytesAllocated()
    b.reserve(8)  # already big enough: no-op
    check bytesAllocated() == grown

  ltest "setLen grow zero-fills a reused buffer":
    var b = toBuffer([1'u8, 2, 3])
    b.setLen(64)
    for i in 3 ..< 64:
      check load[byte](b, i) == 0
    check b.len == 64

  ltest "setLen on a foreign buffer copies then truncates":
    var root: ArrowArray
    var owner = newForeignRef(root)
    let mem = allocShared0(8)
    for i in 0 ..< 4:
      cast[ptr UncheckedArray[byte]](mem)[i] = byte(i + 1)
    var b = foreignBuffer(mem, 4, owner)
    b.setLen(2)
    check b.kind == bkOwned
    check b.len == 2
    check load[byte](b, 0) == 1
    deallocShared(mem)

  ltest "deleteBytes on foreign memory copies first":
    var root: ArrowArray
    var owner = newForeignRef(root)
    let mem = allocShared0(8)
    for i in 0 ..< 4:
      cast[ptr UncheckedArray[byte]](mem)[i] = byte(i)
    var b = foreignBuffer(mem, 4, owner)
    b.deleteBytes(1, 2)
    check b.kind == bkOwned
    check b.toOpenArray().toSeq == @[byte 0, 3]
    check cast[ptr UncheckedArray[byte]](mem)[1] == 1
    deallocShared(mem)

  ltest "empty buffers compare and copy":
    let a = newBuffer(0)
    var b = a
    check b.len == 0
    check b.dataPtr == nil
    b.setLen(0)
    check b.len == 0

  ltest "ownerRefs reports the refcount":
    var root: ArrowArray
    var owner = newForeignRef(root)
    let mem = allocShared0(2)
    let b = foreignBuffer(mem, 2, owner)
    check ownerRefs(b) == 2
    var owned = toBuffer([1'u8])
    check ownerRefs(owned) == -1
    deallocShared(mem)

suite "Bitmap edge paths":
  ltest "countClearBits across a full aligned word":
    var bits = newSeq[bool](192)
    for i in 0 ..< 192:
      bits[i] = (i mod 7) != 0
    var b = newBuffer(24)
    for i in 0 ..< 192:
      setBit(b.dataPtr, i, bits[i])
    var expected = 0
    for i in 8 ..< 136:
      if not bits[i]: inc expected
    check countClearBits(b.dataPtr, 8, 128) == expected

  ltest "copyBits with overlapping unaligned ranges":
    var b = newBuffer(8)
    for i in 0 ..< 40:
      setBit(b.dataPtr, i, (i mod 3) == 0)
    var model: seq[bool]
    for i in 0 ..< 40:
      model.add (i mod 3) == 0
    copyBits(b.dataPtr, 1, b.dataPtr, 1, 30)
    for i in 0 ..< 30:
      check getBit(b.dataPtr, 1 + i) == model[1 + i]

  ltest "insertBits grows the buffer and shifts":
    var b = newBuffer(1)
    for i in 0 ..< 4:
      setBit(b.dataPtr, i, true)
    let src = newBuffer(1)
    setBit(src.dataPtr, 0, false)
    insertBits(b, 4, 2, src.dataPtr, 0, 1)
    check getBit(b.dataPtr, 0)
    check getBit(b.dataPtr, 1)
    check not getBit(b.dataPtr, 2)
    check getBit(b.dataPtr, 3)
    check getBit(b.dataPtr, 4)

  ltest "insertConstBits grows and shifts":
    var b = newBuffer(1)
    setBit(b.dataPtr, 0, true)
    insertConstBits(b, 1, 1, 3, false)
    check getBit(b.dataPtr, 0)
    check not getBit(b.dataPtr, 1)
    check not getBit(b.dataPtr, 3)

  ltest "deleteBits clears the tail":
    var b = packBits(@[true, true, true, true, true, true, true, true, true])
    deleteBits(b, 9, 0, 4)
    check b.len == 1
    for i in 5 ..< 8:
      check not getBit(b.dataPtr, i)
