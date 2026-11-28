## 64-byte aligned buffers with copy-on-write semantics.

import std/[atomics]
import ./cabi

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

proc capacityFor(n: int): int {.inline.} =
  ## Owned capacity for `n` bytes: a multiple of `alignment`, never smaller than
  ## one alignment block.
  max(alignment, (n + alignment - 1) and not (alignment - 1))

proc allocAligned(size: int, zeroFrom = 0): pointer =
  ## 64-byte aligned capacity for `size` bytes, zeroed from byte `zeroFrom` on
  ## (callers that immediately copy into the head skip zeroing it).
  ##
  ## Carved from Nim's shared heap, which keeps freed chunks for reuse: libc
  ## `posix_memalign` served large buffers with fresh `mmap` pages, so every
  ## growth step page-faulted (~285k faults per write sweep). The raw block
  ## pointer is stored just before the aligned address for `freeAligned`.
  let cap = capacityFor(size)
  let raw = allocShared(cap + alignment)  # raises OutOfMemDefect on failure
  let aligned = (cast[uint](raw) + uint(alignment)) and not uint(alignment - 1)
  result = cast[pointer](aligned)
  cast[ptr pointer](aligned - uint(sizeof(pointer)))[] = raw
  zeroMem(offsetPtr(result, zeroFrom), cap - zeroFrom)
  addBytes(int64(cap)) # LCOV_EXCL_LINE inlined counter update folded into zeroMem

proc freeAligned(p: pointer, size: int) {.inline.} =
  if p != nil:
    addBytes(-int64(capacityFor(size)))
    deallocShared(cast[ptr pointer](cast[uint](p) - uint(sizeof(pointer)))[])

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
  result.p = src.p # LCOV_EXCL_LINE foreign-buffer copy keeps producing bkOwned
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

proc initOwned(b: var Buffer, len: int) =
  ## Turns `b` into an owned buffer of `len` zeroed bytes.
  b.len = len
  b.kind = bkOwned
  if len > 0:
    b.cap = capacityFor(len)
    b.data = cast[ptr UncheckedArray[byte]](allocAligned(b.cap))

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
  # `=destroy(dst)` already dropped any foreign owner; the owned copy keeps none.
  `=destroy`(dst)
  initOwned(dst, src.len)
  if src.len > 0:
    copyMem(cast[pointer](dst.data), cast[pointer](src.data), src.len)

proc `=dup`(src: Buffer): Buffer =
  initOwned(result, src.len)
  if src.len > 0:
    copyMem(cast[pointer](result.data), cast[pointer](src.data), src.len)

proc newBuffer*(len: int): Buffer =
  ## Owned, zeroed buffer.
  initOwned(result, len)

proc toBuffer*[T](values: openArray[T]): Buffer =
  ## Raw little-endian copy of `values`; `T` must be trivially copyable.
  initOwned(result, values.len * sizeof(T))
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

proc ownSlow(b: var Buffer) {.noinline.} =
  ## `ensureOwned` for non-owned storage.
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
  initOwned(b, n)
  copyMem(cast[pointer](b.data), cast[pointer](oldData), n)
  # The fresh storage is owned, so the foreign owner reference is dropped.
  # `reset` destroys *and* zeroes the field (a bare `=destroy(field)` may act
  # on a copy under ORC, leaving a stale pointer).
  reset(b.owner)

proc ensureOwned*(b: var Buffer) {.inline.} =
  ## Copy-on-write: replaces non-owned storage by an owned byte-identical copy.
  ## Inline owned check: every write calls this, almost always on owned storage.
  if b.kind != bkOwned:
    ownSlow(b)

proc growSlow(b: var Buffer, n: int) {.noinline.} =
  ## `reserve` past the current capacity: at least doubles, rounded to 64.
  let newCap = capacityFor(max(n, b.cap * 2))
  let newData = cast[ptr UncheckedArray[byte]](allocAligned(newCap, b.len))
  if b.len > 0:
    copyMem(cast[pointer](newData), cast[pointer](b.data), b.len)
  freeAligned(cast[pointer](b.data), b.cap)
  b.data = newData
  b.cap = newCap

proc reserve*(b: var Buffer, n: int) {.inline.} =
  ## Ensures owned capacity of at least `n` bytes (at least doubling, rounded to
  ## 64); existing contents are preserved and the old storage freed.
  ensureOwned(b)
  if n > b.cap:
    growSlow(b, n)

proc raiseNegativeLength() {.noinline, noreturn.} =
  raise newException(ValueError, "negative buffer length")

proc setLen*(b: var Buffer, n: int) {.inline.} =
  ## Sets the logical length, growing capacity as needed; newly reachable bytes
  ## past the previous length are not zeroed. Raises `ValueError` if `n < 0`.
  if n < 0:
    raiseNegativeLength()
  if n == b.len:
    return
  if n > b.len:
    reserve(b, n)
  else:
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

proc store*[T](b: var Buffer, i: int, v: T) {.inline.} =
  ## Writes element `i` with an unaligned `copyMem` (no bounds check); copy-on-write
  ## first, so imported memory is never modified.
  ensureOwned(b)
  copyMem(offsetPtr(cast[pointer](b.data), cast[int](uint(i) * uint(sizeof(T)))),
          unsafeAddr v, sizeof(T))

var gZeroBlock {.align(alignment).}: array[alignment, byte] # LCOV_EXCL_LINE executed; gcov credits it only with -g2 debug info

proc zeroBlockPtr*(): pointer =
  ## Shared, 64-byte aligned, all-zero block usable as an empty validity buffer;
  ## it must never be written.
  addr gZeroBlock[0]
