## Read-only primitive access with a stable, cached payload header.

type
  PrimitiveReadView*[T: PrimitiveType] = object
    ## Read-only raw access retaining the array's buffer owners and metadata.
    ## Unlike mutable wrappers, its payload pointer cannot be invalidated by
    ## array edits. Copies deep-copy the array and rebuild the cached header.
    ## Borrowed buffers still require their external storage to remain alive.
    header: PrimitiveReadHeader[T]
    owner: Array

  PrimitiveReadSlice*[T: PrimitiveType] = object
    ## Zero-copy window over the first `n` elements of a `PrimitiveReadView`.
    ## Holds only a payload pointer and a length, owns no storage, and is
    ## trivially copyable. It **borrows**: keep the source view alive and
    ## un-reassigned for as long as this value is used.
    header: PrimitiveReadHeader[T]

proc `=copy`[T: PrimitiveType](dst: var PrimitiveReadView[T],
                              src: PrimitiveReadView[T]) =
  if addr(dst) == unsafeAddr(src):
    return
  dst.owner = src.owner
  dst.header = makeReadHeader[T](dst.owner)

proc `=dup`[T: PrimitiveType](src: PrimitiveReadView[T]): PrimitiveReadView[T] =
  result.owner = src.owner
  result.header = makeReadHeader[T](result.owner)

proc readView*[T: PrimitiveType](a: sink PrimitiveArray[T]): PrimitiveReadView[T] =
  ## Consumes a primitive array for repeated bounds-checked raw reads.
  ## Reusing the source invokes its normal deep-copy semantics; last use moves
  ## ownership without copying buffers. Construction is outside the read loop:
  ##
  ## ```nim
  ## let view = array.readView()
  ## for i in 0 ..< view.len:
  ##   discard view.value(i)
  ## ```
  result.owner = move(a.base)
  result.header = makeReadHeader[T](result.owner)

proc header*[T: PrimitiveType](a: PrimitiveReadView[T]):
    PrimitiveReadHeader[T] {.inline.} =
  ## The cached header **by value**: a pointer and a length (24 bytes), so
  ## binding it per element is free, unlike materializing the owned `Array`.
  ## Use it to hoist the header out of a hot loop:
  ##
  ## ```nim
  ## let h = view.header
  ## for i in 0 ..< h.length:
  ##   discard h.readAt(i)
  ## ```
  a.header

proc headerAddr*[T: PrimitiveType](a: PrimitiveReadView[T]):
    ptr PrimitiveReadHeader[T] {.inline.} =
  ## Address of the cached header. Taking it through a `proc` (whose parameter
  ## is already a pointer) avoids materializing the owned `Array`; use it to
  ## hoist the header out of a hot loop.
  unsafeAddr(a.header)

proc headerAddr*[T: PrimitiveType](a: PrimitiveReadSlice[T]):
    ptr PrimitiveReadHeader[T] {.inline.} =
  ## Address of the window's header; see the `PrimitiveReadView` overload.
  unsafeAddr(a.header)

proc prefixTo*[T: PrimitiveType](a: PrimitiveReadView[T], n: int):
    PrimitiveReadSlice[T] =
  ## Zero-copy window over the first `n` elements, no buffer copying.
  ##
  ## The loop bound (`result.len`) and the bound `value` checks are then the
  ## same field, which lets the C compiler prove the per-element check
  ## redundant and vectorize. The result borrows `a`'s storage: keep `a` alive
  ## and un-reassigned while using it.
  ##
  ## Raises `IndexDefect` when `n` is negative or exceeds `a.len`.
  if n < 0 or n > a.header.length:
    raise newException(IndexDefect, "prefix length out of bounds")
  result.header = a.header
  result.header.length = n

proc prefixTo*[T: PrimitiveType](a: PrimitiveReadSlice[T], n: int):
    PrimitiveReadSlice[T] =
  ## Narrow a window further; still zero-copy and bounded by `a.len`.
  if n < 0 or n > a.header.length:
    raise newException(IndexDefect, "prefix length out of bounds")
  result.header = a.header
  result.header.length = n

proc asArray*[T: PrimitiveType](a: PrimitiveReadView[T]): lent Array {.inline.} =
  ## Borrowed type-erased array, including validity and field metadata.
  a.owner

proc toArray*[T: PrimitiveType](a: sink PrimitiveReadView[T]): Array =
  ## Moves ownership back to a type-erased array, without copying buffers.
  result = move(a.owner)

iterator rawValues*[T: PrimitiveType](a: PrimitiveReadView[T], n: int): T =
  ## Raw slot values of the first `n` elements, skipping the validity check.
  ##
  ## `n` is validated once here; the loop then iterates a zero-copy window
  ## whose own length is `n`, so each access's bound is the loop's bound and
  ## the compiler can vectorize. Raises `IndexDefect` when `n` is negative or
  ## exceeds `a.len`.
  ##
  ## ```nim
  ## for v in view.rawValues(n):
  ##   checksum = checksum xor v
  ## ```
  let window = a.prefixTo(n)
  for i in 0 ..< window.len:
    yield window.value(i)

iterator rawValues*[T: PrimitiveType](a: PrimitiveReadSlice[T], n: int): T =
  ## Raw slot values of the first `n` elements of the window; see the
  ## `PrimitiveReadView` overload.
  let window = a.prefixTo(n)
  for i in 0 ..< window.len:
    yield window.value(i)

proc len*[T: PrimitiveType](a: PrimitiveReadView[T]): int {.inline.} =
  ## Logical element count.
  a.header.length

proc len*[T: PrimitiveType](a: PrimitiveReadSlice[T]): int {.inline.} =
  ## Logical element count of the window.
  a.header.length

proc `==`*[T: PrimitiveType](a, b: PrimitiveReadView[T]): bool =
  ## Logical array equality; cached pointer addresses do not participate.
  equalArrays(a.owner, b.owner)

# One bounds-checked body for both view kinds. `source` is the address of the
# caller's own header, so the length read for the check is a field of the value
# the loop iterates.
template rawAt(T: typedesc[PrimitiveType], headerExpr: untyped,
               index: int, limit = -1): untyped =
  ## `headerExpr` is expanded **once**; it may be a header value, a pointer, or
  ## a call returning either. No error channel is introduced, so the bounds
  ## raise stays the caller's and hot loops remain vectorizable.
  ##
  ## `limit` selects the bound to check against. Callers must pass a value
  ## they have already verified against the header's length (see `value` with
  ## a `bound`, and `prefixTo`); the check still runs every call.
  let bound = headerExpr
  when bound is ptr PrimitiveReadHeader[T]:
    template hlen: int = bound[].length
    template hdata: pointer = bound[].data
    template hoff: int = (when T is bool: bound[].bitOffset else: 0)
  else:
    template hlen: int = bound.length
    template hdata: pointer = bound.data
    template hoff: int = (when T is bool: bound.bitOffset else: 0)
  # Branch-free: for `limit < 0` the comparison falls back to `hlen`.
  let checked = (if limit >= 0: limit else: hlen)
  when T is bool:
    if index < 0 or index >= checked:
      raise newException(IndexDefect, "index out of bounds")
    T(getBit(hdata, cast[int](uint(hoff) + uint(index))))
  else:
    type ElementSlot = system.array[sizeof(T), byte]
    let slots = cast[ptr UncheckedArray[ElementSlot]](hdata)
    {.push boundChecks: on.}
    let selected = unsafeAddr slots.toOpenArray(
      0, cast[int](uint(checked) - 1'u))[index]
    {.pop.}
    var v: T
    copyMem(addr v, selected, sizeof(T))
    v

template readAt*[T: PrimitiveType](h: PrimitiveReadHeader[T], i: int,
                                   bound: int = -1): T =
  ## Raw slot `i` through a header value obtained from `header`. A template, so
  ## it adds no error channel and hot loops stay vectorizable. `bound` selects
  ## the limit to check against; it must not exceed the header's length.
  rawAt(T, h, i, bound)

template readAt*[T: PrimitiveType](header: ptr PrimitiveReadHeader[T],
                                   i: int, bound: int = -1): T =
  ## Pointer form of `readAt`; prefer the value form in hot loops.
  rawAt(T, header, i, bound)

template value*[T: PrimitiveType](a: PrimitiveReadView[T], i: int,
                                   bound: int = -1): T =
  ## Raw slot value ignoring validity; null slots yield unspecified data.
  ## Raises `IndexDefect` out of range, even with `--boundChecks:off`.
  ##
  ## The check always runs; `bound` selects the limit to check against, which
  ## must not exceed the view's length (otherwise `IndexDefect`). Passing the
  ## `n` of a loop over `0 ..< n` makes the accessor's bound the same value as
  ## the loop's, so the comparison folds into the loop and the sweep
  ## vectorizes.
  ##
  ## Takes the cached header by value (24 bytes), so this does not copy the
  ## owned `Array`. For a whole-range sweep, hoist `view.header` or use
  ## `prefixTo(n)` / `rawValues(n)`.
  block:
    let index = i            # evaluated before the receiver, as documented
    let h = header(a)
    let limit =
      if bound < 0:
        h.length
      elif bound <= h.length:
        bound                      # caller's tighter bound, already verified
      else:
        raise newException(IndexDefect, "bound out of bounds")
    rawAt(T, unsafeAddr(h), index, limit)

template value*[T: PrimitiveType](a: PrimitiveReadSlice[T], i: int,
                                   bound: int = -1): T =
  ## Raw slot value of the window; same bounds, limit and unaligned-load rules
  ## as `PrimitiveReadView.value`. Zero-copy: binds only a pointer and a length.
  block:
    let index = i
    let operand {.cursor.} = a
    let limit =
      if bound < 0:
        operand.header.length
      elif bound <= operand.header.length:
        bound
      else:
        raise newException(IndexDefect, "bound out of bounds")
    # Address the window's field in place: copying it into a local defeats the
    # loop-bound fold for the zero-copy window form.
    rawAt(T, unsafeAddr(operand.header), index, limit)
