## 64-byte aligned buffers with copy-on-write semantics.

import std/[atomics]
import ./cabi

when defined(windows):
  proc alignedAlloc(size: int): pointer {.importc: "_aligned_malloc", header: "<malloc.h>".}
  proc alignedFree(p: pointer) {.importc: "_aligned_free", header: "<malloc.h>".}
  proc rawFree(p: pointer) {.importc: "free", header: "<stdlib.h>".}
else:
  proc posixMemalign(p: ptr pointer, alignment: csize_t, size: csize_t): cint {.
      importc: "posix_memalign", header: "<stdlib.h>".}
  proc alignedFree(p: pointer) {.importc: "free", header: "<stdlib.h>".}
  proc rawFree(p: pointer) {.importc: "free", header: "<stdlib.h>".}

const alignment = 64

proc offsetPtr*(p: pointer, n: int): pointer {.inline.} =
  ## Byte-offset pointer arithmetic (pointer `+` is unavailable under slim system).
  cast[pointer](cast[uint](p) + uint(n))

var gBytes: Atomic[int64]

proc bytesAllocated*(): int64 =
  ## Total capacity of owned buffers currently alive.
  gBytes.load(moRelaxed)

proc addBytes(n: int64) {.inline.} =
  discard gBytes.fetchAdd(n, moRelaxed)

proc roundUp64(n: int): int {.inline.} =
  (n + alignment - 1) and not (alignment - 1)

proc allocAligned(size: int): pointer =
  let cap = max(alignment, roundUp64(size))
  when defined(windows):
    result = alignedAlloc(cap, alignment)
  else:
    var p: pointer
    if posixMemalign(addr p, csize_t(alignment), csize_t(cap)) != 0:
      raise newException(OutOfMemDefect, "posix_memalign failed")
    result = p
  if result == nil:
    raise newException(OutOfMemDefect, "aligned allocation failed")
  zeroMem(result, cap)
  addBytes(int64(cap))

proc freeAligned(p: pointer, size: int) {.inline.} =
  if p != nil:
    addBytes(-int64(max(alignment, roundUp64(size))))
  when defined(windows):
    alignedFree(p)
  else:
    rawFree(p)

type
  ForeignOwner = object
    ## Shared refcounted owner of one imported `ArrowArray` tree; the producer's
    ## `release` runs when the last `ForeignRef` to it dies.
    refs: Atomic[int]
    root: ArrowArray

  ForeignRef* = object
    ## Atomic refcounted owner of an imported `ArrowArray` tree.
    p*: ptr ForeignOwner

proc `=destroy`(f: var ForeignRef) =
  if f.p != nil:
    if f.p.refs.fetchSub(1, moRelease) == 1:
      if f.p.root.release != nil:
        f.p.root.release(addr f.p.root)
      deallocShared(f.p)
      f.p = nil

proc `=copy`(dst: var ForeignRef, src: ForeignRef) =
  if dst.p != src.p:
    `=destroy`(dst)
    dst.p = src.p
    if dst.p != nil:
      discard dst.p.refs.fetchAdd(1, moRelaxed)

proc `=dup`(src: ForeignRef): ForeignRef =
  result.p = src.p
  if result.p != nil:
    discard result.p.refs.fetchAdd(1, moRelaxed)

proc newForeignRef*(root: var ArrowArray): ForeignRef =
  ## Moves `root` in; the caller's `release` becomes nil.
  let owner = cast[ptr ForeignOwner](allocShared0(sizeof(ForeignOwner)))
  owner.refs.store(1, moRelaxed)
  owner.root = root
  root.release = nil
  root.privateData = nil
  ForeignRef(p: owner)

type
  BufferKind* = enum
    ## `bkOwned` storage is freed here, `bkForeign` is refcounted imported memory
    ## (never written without `ensureOwned`), `bkBorrowed` is caller-owned and never freed.
    bkOwned, bkForeign, bkBorrowed

  Buffer* = object
    ## Byte buffer of 64-byte aligned owned storage; `cap` is rounded up and may
    ## exceed `len`. Copying a buffer deep-copies it into owned storage.
    data: ptr UncheckedArray[byte]
    len: int
    cap: int
    kind: BufferKind
    owner: ForeignRef

proc len*(b: Buffer): int {.inline.} =
  ## Logical byte length (`cap` may be larger).
  b.len

proc cap*(b: Buffer): int {.inline.} =
  ## Allocated capacity in bytes (a multiple of the 64-byte alignment).
  b.cap
proc kind*(b: Buffer): BufferKind {.inline.} =
  ## How the storage is owned; see `BufferKind`.
  b.kind
proc dataPtr*(b: Buffer): pointer {.inline.} =
  ## Raw pointer to the first byte; valid until the buffer is resized or freed.
  cast[pointer](b.data)

proc `=destroy`(b: var Buffer) =
  if b.kind == bkOwned:
    freeAligned(cast[pointer](b.data), b.cap)
  `=destroy`(b.owner)
  b.data = nil
  b.len = 0
  b.cap = 0

proc `=copy`(dst: var Buffer, src: Buffer) =
  if dst.data == src.data and dst.len == src.len and dst.kind == src.kind and
      dst.owner.p == src.owner.p:
    return
  `=destroy`(dst)
  dst.len = src.len
  dst.kind = bkOwned
  # `=destroy(dst)` already dropped any foreign owner; the owned copy keeps none.
  if src.len == 0:
    return
  dst.cap = max(alignment, roundUp64(src.len))
  dst.data = cast[ptr UncheckedArray[byte]](
    allocAligned(dst.cap))
  copyMem(cast[pointer](dst.data), cast[pointer](src.data), src.len)

proc `=dup`(src: Buffer): Buffer =
  result.len = src.len
  result.kind = bkOwned
  if src.len != 0:
    result.cap = max(alignment, roundUp64(src.len))
    result.data = cast[ptr UncheckedArray[byte]](allocAligned(result.cap))
    copyMem(cast[pointer](result.data), cast[pointer](src.data), src.len)

proc newBuffer*(len: int): Buffer =
  ## Owned, zeroed buffer.
  result.len = len
  result.kind = bkOwned
  if len > 0:
    result.cap = max(alignment, roundUp64(len))
    result.data = cast[ptr UncheckedArray[byte]](allocAligned(result.cap))

proc toBuffer*(bytes: openArray[byte]): Buffer =
  ## Owned copy of `bytes`, rounded up to a 64-byte capacity.
  result.len = bytes.len
  result.kind = bkOwned
  if bytes.len > 0:
    result.cap = max(alignment, roundUp64(bytes.len))
    result.data = cast[ptr UncheckedArray[byte]](allocAligned(result.cap))
    if bytes.len > 0:
      copyMem(cast[pointer](result.data), unsafeAddr bytes[0], bytes.len)

proc toBuffer*[T](values: openArray[T]): Buffer =
  ## Raw little-endian copy of `values`; `T` must be trivially copyable.
  result.len = values.len * sizeof(T)
  result.kind = bkOwned
  if result.len > 0:
    result.cap = max(alignment, roundUp64(result.len))
    result.data = cast[ptr UncheckedArray[byte]](allocAligned(result.cap))
    if values.len > 0:
      copyMem(cast[pointer](result.data), unsafeAddr values[0], result.len)

proc foreignBuffer*(p: pointer, len: int, owner: ForeignRef): Buffer =
  ## Zero-copy view of imported memory; `owner` keeps the producer's allocation alive.
  result.data = cast[ptr UncheckedArray[byte]](p)
  result.len = len
  result.kind = bkForeign
  result.owner = owner

proc borrowedBuffer*(p: pointer, len: int): Buffer =
  ## Zero-copy view of caller-owned memory; the caller must keep it alive, and
  ## writes go through `ensureOwned` so the original is never modified.
  result.data = cast[ptr UncheckedArray[byte]](p)
  result.len = len
  result.kind = bkBorrowed

proc ownerRefs*(b: Buffer): int =
  ## Debug/diagnostic helper: foreign owner refcount, or -1 when unowned.
  if b.owner.p == nil: -1 else: b.owner.p.refs.load(moRelaxed)

proc ensureOwned*(b: var Buffer) =
  ## Copy-on-write: replaces non-owned storage by an owned byte-identical copy.
  if b.kind == bkOwned:
    return
  if b.len == 0:
    # An empty buffer carries no storage, so drop any foreign provenance: the
    # result must be indistinguishable from a freshly created owned buffer.
    # `reset` both releases and zeroes the owner field, so no stale refcount is
    # decremented again when the buffer itself is destroyed.
    reset(b.owner)
    b.kind = bkOwned
    b.data = nil
    b.len = 0
    b.cap = 0
    return
  let n = b.len
  let oldData = b.data
  b.kind = bkOwned
  b.data = cast[ptr UncheckedArray[byte]](allocAligned(n))
  b.cap = max(alignment, roundUp64(n))
  copyMem(cast[pointer](b.data), cast[pointer](oldData), n)
  # The fresh storage is owned, so the foreign owner reference is dropped.
  # `reset` destroys *and* zeroes the field (a bare `=destroy(field)` may act
  # on a copy under ORC, leaving a stale pointer).
  reset(b.owner)
  b.len = n

proc reserve*(b: var Buffer, n: int) =
  ## Ensures owned capacity of at least `n` bytes (at least doubling, rounded to
  ## 64); existing contents are preserved and the old storage freed.
  ensureOwned(b)
  if n <= b.cap:
    return
  var newCap = max(max(n, b.cap * 2), alignment)
  newCap = roundUp64(newCap)
  let newData = cast[ptr UncheckedArray[byte]](allocAligned(newCap))
  if b.len > 0:
    copyMem(cast[pointer](newData), cast[pointer](b.data), b.len)
  freeAligned(cast[pointer](b.data), b.cap)
  b.data = newData
  b.cap = newCap

proc setLen*(b: var Buffer, n: int) =
  ## Sets the logical length, growing capacity as needed; newly reachable bytes
  ## past the previous length are not zeroed. Raises `ValueError` if `n < 0`.
  if n < 0:
    raise newException(ValueError, "negative buffer length")
  if n == b.len:
    return
  if n > b.len:
    reserve(b, n)
  elif b.kind != bkOwned:
    ensureOwned(b)
  b.len = n

proc add*(b: var Buffer, bytes: openArray[byte]) =
  ## Appends `bytes`; triggers copy-on-write for non-owned storage.
  if bytes.len == 0:
    return
  reserve(b, b.len + bytes.len)
  copyMem(offsetPtr(cast[pointer](b.data), b.len), unsafeAddr bytes[0], bytes.len)
  b.len += bytes.len

proc insertBytes*(b: var Buffer, pos: int, bytes: openArray[byte]) =
  ## Inserts `bytes` at `pos`, shifting the tail right; `pos` must be in `0 .. len`.
  if bytes.len == 0:
    return
  reserve(b, b.len + bytes.len)
  if pos < b.len:
    moveMem(offsetPtr(cast[pointer](b.data), pos + bytes.len),
            offsetPtr(cast[pointer](b.data), pos), b.len - pos)
  copyMem(offsetPtr(cast[pointer](b.data), pos), unsafeAddr bytes[0], bytes.len)
  b.len += bytes.len

proc deleteBytes*(b: var Buffer, pos, n: int) =
  ## Removes `n` bytes at `pos`, shifting the tail left; `pos + n` must be <= `len`.
  if n == 0:
    return
  if b.kind != bkOwned:
    ensureOwned(b)
  if pos + n < b.len:
    moveMem(offsetPtr(cast[pointer](b.data), pos),
            offsetPtr(cast[pointer](b.data), pos + n), b.len - pos - n)
  b.len -= n

template toOpenArray*(b: Buffer): untyped =
  ## Zero-copy view of the buffer contents.
  cast[ptr UncheckedArray[byte]](b.data).toOpenArray(0, b.len - 1)

proc load*[T](b: Buffer, i: int): T {.inline.} =
  ## Reads element `i` with an unaligned `copyMem` (no bounds check).
  ##
  ## Inlined deliberately: this is the innermost call of every element read, and
  ## leaving it out of line costs ~4x per element (0.6 -> 2.5 ns) because the
  ## address computation cannot be hoisted out of the loop.
  copyMem(addr result, offsetPtr(cast[pointer](b.data), i * sizeof(T)), sizeof(T))

proc store*[T](b: var Buffer, i: int, v: T) =
  ## Writes element `i` with an unaligned `copyMem` (no bounds check); copy-on-write
  ## first, so imported memory is never modified.
  ensureOwned(b)
  copyMem(offsetPtr(cast[pointer](b.data), i * sizeof(T)), unsafeAddr v, sizeof(T))

var gZeroBlock {.align(64).}: array[64, byte]

proc zeroBlockPtr*(): pointer =
  ## Shared, 64-byte aligned, all-zero block usable as an empty validity buffer;
  ## it must never be written.
  addr gZeroBlock[0]
