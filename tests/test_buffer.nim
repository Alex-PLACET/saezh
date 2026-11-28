## Aligned buffers, copy-on-write, foreign ownership and byte accounting.

import std/[unittest]
import saezh/[buffer, cabi]
import std/sequtils
import ./helpers

proc counterRelease(a: ptr ArrowArray) {.cdecl.} =
  discard

var cCounter: int

proc countingRelease(a: ptr ArrowArray) {.cdecl.} =
  inc cCounter

suite "buffer":
  ltest "zeroed, aligned, capacity multiple of 64":
    let b = newBuffer(10)
    check b.len == 10
    check b.kind == bkOwned
    check (cast[int](b.dataPtr) and 63) == 0
    for i in 0 ..< b.len:
      check cast[ptr UncheckedArray[byte]](b.dataPtr)[i] == 0
    let b2 = newBuffer(64)
    check b2.len == 64
    check (cast[int](b2.dataPtr) and 63) == 0

  ltest "empty buffer":
    let b = newBuffer(0)
    check b.len == 0
    check b.dataPtr == nil

  ltest "setLen grow zero-fills and shrink keeps prefix":
    var b = toBuffer([1'u8, 2, 3])
    b.setLen(70)
    check b.len == 70
    for i in 3 ..< 70:
      check cast[ptr UncheckedArray[byte]](b.dataPtr)[i] == 0
    b.setLen(2)
    check b.len == 2
    check cast[ptr UncheckedArray[byte]](b.dataPtr)[0] == 1
    check cast[ptr UncheckedArray[byte]](b.dataPtr)[1] == 2

  ltest "add/insertBytes/deleteBytes":
    var b = newBuffer(0)
    b.add([1'u8, 2])
    b.add([3'u8])
    check b.len == 3
    b.insertBytes(0, [9'u8])
    b.insertBytes(4, [8'u8])
    check b.toOpenArray().toSeq == @[byte 9, 1, 2, 3, 8]
    b.insertBytes(2, [7'u8, 6])
    check b.toOpenArray().toSeq == @[byte 9, 1, 7, 6, 2, 3, 8]
    b.deleteBytes(2, 2)
    check b.toOpenArray().toSeq == @[byte 9, 1, 2, 3, 8]
    b.deleteBytes(0, 1)
    b.deleteBytes(3, 1)
    check b.toOpenArray().toSeq == @[byte 1, 2, 3]

  ltest "copy is deep":
    let a = toBuffer([10'u8, 20, 30])
    let b = a
    check b.dataPtr != a.dataPtr
    check b.kind == bkOwned
    check b.toOpenArray().toSeq == @[byte 10, 20, 30]
    var c = a
    store(c, 0, 99)
    check a.toOpenArray()[0] == 10
    check c.toOpenArray()[0] == 99

  ltest "move keeps pointer":
    var a = toBuffer([1'u8, 2, 3])
    let p = a.dataPtr
    proc take(b: sink Buffer): pointer = b.dataPtr
    check take(move(a)) == p

  ltest "bytesAllocated round trip":
    let before = bytesAllocated()
    block:
      var b = newBuffer(100)
      check bytesAllocated() > before
      b.add([1'u8])
      discard b
    check bytesAllocated() == before

  ltest "foreign buffers share one refcounted owner":
    cCounter = 0
    var root = ArrowArray(release: countingRelease)
    let mem = allocShared0(4)
    let owner = newForeignRef(root)
    check root.release == nil
    block:
      var b1 = foreignBuffer(mem, 4, owner)
      var b2 = foreignBuffer(mem, 2, owner)
      check b1.kind == bkForeign
      check cCounter == 0
      discard b1
      check cCounter == 0
      discard b2
      check cCounter == 0
    check cCounter == 0
    deallocShared(mem)

  ltest "ensureOwned copies foreign and borrowed":
    cCounter = 0
    var root = ArrowArray(release: countingRelease)
    let owner = newForeignRef(root)
    let mem = allocShared0(4)
    cast[ptr UncheckedArray[byte]](mem)[0] = 42
    var b = foreignBuffer(mem, 4, owner)
    b.ensureOwned()
    check b.kind == bkOwned
    check b.dataPtr != mem
    check cast[ptr UncheckedArray[byte]](b.dataPtr)[0] == 42
    store(b, 0, 1)
    check cast[ptr UncheckedArray[byte]](mem)[0] == 42
    var bb = borrowedBuffer(mem, 4)
    bb.ensureOwned()
    check bb.kind == bkOwned
    store(bb, 1, 5)
    check cast[ptr UncheckedArray[byte]](mem)[1] == 0
    deallocShared(mem)

  ltest "borrowed buffer does not manage memory":
    cCounter = 0
    var mem = toBuffer([1'u8, 2, 3])
    let b = borrowedBuffer(mem.dataPtr, 3)
    check b.kind == bkBorrowed
    check b.toOpenArray().toSeq == @[byte 1, 2, 3]

  ltest "load/store unaligned":
    var b = newBuffer(9)
    store(b, 1, 0xdeadbeef'u32)
    check load[uint32](b, 1) == 0xdeadbeef'u32
    store(b, 7, 0x1234'u16)
    check load[uint16](b, 7) == 0x1234'u16

  ltest "toBuffer generic":
    let b = toBuffer([1'i32, 2, 3])
    check b.len == 12
    check load[int32](b, 1) == 2

  ltest "reserve preserves data":
    var b = toBuffer([1'u8, 2, 3])
    b.reserve(1000)
    check b.len == 3
    check b.toOpenArray().toSeq == @[byte 1, 2, 3]

  ltest "empty copy yields no allocation":
    let a = newBuffer(0)
    let b = a
    check b.len == 0
    check b.dataPtr == nil
