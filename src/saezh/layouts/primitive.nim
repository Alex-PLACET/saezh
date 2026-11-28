## `PrimitiveArray[T]`: fixed-width primitive values.

proc primitiveValuesBuffer[T: PrimitiveType](values: openArray[T]): Buffer =
  when T is bool: packBits(values) else: toBuffer(values)

template rawPrimitiveValue(T: typedesc, data: pointer, physical: int): untyped =
  when T is bool:
    T(getBit(data, physical))
  else:
    block:
      # `copyMem` overwrites every byte; the zero-fill would be dead work.
      var v {.noInit.}: T
      # Byte slots retain unaligned-load support and let the C compiler use
      # pointer induction instead of integer address arithmetic.
      type Slot = array[sizeof(T), byte]
      let slots = cast[ptr UncheckedArray[Slot]](data)
      {.push boundChecks: false.}
      let selected = unsafeAddr slots[physical]
      {.pop.}
      copyMem(addr v, selected, sizeof(T))
      v

proc storeRaw[T: PrimitiveType](a: var PrimitiveArray[T], physical: int, v: T) =
  a.base.buffers[1].ensureOwned()
  when T is bool:
    setBit(a.base.buffers[1].dataPtr, physical, v)
  else:
    store(a.base.buffers[1], physical, v)

# --- constructors -----------------------------------------------------------

proc newPrimitiveArray*[T: PrimitiveType](values: openArray[T],
    validity: openArray[bool] = [], nullable = true, name = "",
    metadata: openArray[(string, string)] = []): PrimitiveArray[T] =
  ## Builds an array from raw values; `validity[i] = false` marks a null.
  ##
  ## An empty `validity` means all values are valid; a different length raises
  ## `ValueError`.
  checkValidity(validity, values.len)
  var bufs = @[packValidity(validity), primitiveValuesBuffer(values)]
  result.base = newArrayFromBuffers(dataType(arrowKind(T)), values.len, bufs)
  result = withSchema(result, name, metadata, nullable)

proc newPrimitiveArray*[T: PrimitiveType](values: openArray[Option[T]],
    nullable = true, name = "",
    metadata: openArray[(string, string)] = []): PrimitiveArray[T] =
  ## Builds an array from optional values; `none(T)` becomes a null slot.
  var raw = newSeq[T](values.len)
  var validity = newSeq[bool](values.len) # LCOV_EXCL_LINE executed; gcov credits it only with -g2 debug info
  for i, v in values: # LCOV_EXCL_LINE executed; gcov credits it only with -g2 debug info
    if v.isSome:
      raw[i] = v.get
      validity[i] = true
  withSchema(newPrimitiveArray(raw, validity, nullable = false), name, metadata,
             nullable)

proc newPrimitiveArray*[T: PrimitiveType](data: sink Buffer, length: int,
    validity: sink Buffer = Buffer(), nullable = true, name = "",
    metadata: openArray[(string, string)] = []): PrimitiveArray[T] =
  ## Adopts existing buffers without copying: `validity` may be empty (all
  ## valid) and `data` must hold at least `length` values.
  var bufs = @[validity, data]
  result.base = newArrayFromBuffers(dataType(arrowKind(T)), length, bufs)
  result = withSchema(result, name, metadata, nullable)

# --- read header ------------------------------------------------------------

template readHeader*[T: PrimitiveType](a: PrimitiveArray[T]):
    PrimitiveReadHeader[T] =
  ## Snapshot of the payload pointer and length for repeated raw reads.
  ##
  ## **Computed on demand and never stored**, so it cannot go stale: any
  ## mutation that moves or reallocates the buffer is followed by a fresh call.
  ## It is only valid while the array is not resized, appended to, or
  ## otherwise reallocated — the same window in which any pointer into the
  ## buffer is valid. Copying the 24-byte result is free.
  ##
  ## ```nim
  ## let h = a.readHeader          # once, before the loop
  ## for i in 0 ..< h.length:
  ##   checksum = checksum xor h.readAt(i)
  ## ```
  makeReadHeader[T](a.base)

# --- element access ---------------------------------------------------------

proc `[]`*[T: PrimitiveType](a: PrimitiveArray[T], i: int): Option[T] {.inline.} =
  ## Element `i` as an option, `none` when the slot is null.
  ##
  ## Raises `IndexDefect` when out of range.
  # Keep the raising path cold; valid reads need no checkIndex exception poll.
  if i < 0 or i >= a.base.len:
    checkIndex(a.base, i)
    return
  let physical = cast[int](uint(a.base.offset) + uint(i))
  if a.base.buffers[0].len > 0 and
      not getBit(a.base.buffers[0].dataPtr, physical):
    none(T)
  else:
    some(rawPrimitiveValue(T, a.base.buffers[1].dataPtr, physical))

proc value*[T: PrimitiveType; I: int = int](a: PrimitiveArray[T],
    i: I): T {.inline.} =
  ## Raw slot value ignoring validity; null slots yield unspecified data.
  ##
  ## Raises `IndexDefect` when out of range.
  if i < 0 or i >= a.base.len:
    checkIndex(a.base, i)
    return
  rawPrimitiveValue(T, a.base.buffers[1].dataPtr,
    cast[int](uint(a.base.offset) + uint(i)))

template value*[T: PrimitiveType](a: PrimitiveArray[T], i: int,
                                   bound: int = -1): T =
  ## Raw slot value ignoring validity; raises `IndexDefect` out of range.
  ##
  ## The check is always performed; `bound` selects the limit to check against,
  ## which must not exceed `a.len` (`IndexDefect` otherwise). Passing the `n`
  ## of a loop over `0 ..< n` makes the accessor's bound the same value as the
  ## loop's, so the comparison folds into the loop. Omit it to check against
  ## `a.len`.
  ##
  ## A template, so the native bounds check expands in the caller rather than
  ## becoming a per-slot goto-exception poll. The int-constrained proc overload
  ## above keeps `value[T]` usable as a first-class callback.
  block:
    let source = unsafeAddr(a.asArray)
    let index = i
    let limit = checkedLimit(bound, source[].length)
    when T is bool:
      var v: T
      if index < 0 or index >= limit:
        checkIndex(source[], index)
      else:
        v = rawPrimitiveValue(T, source[].buffers[1].dataPtr,
          cast[int](uint(source[].offset) + uint(index)))
      v
    else:
      # A byte-slot view provides native logical bounds without an aligned
      # typed dereference. Taking its address reads no payload bytes.
      type Slot = array[sizeof(T), byte]
      {.push boundChecks: on.}
      let data = source[].buffers[1].dataPtr
      let slots = cast[ptr UncheckedArray[Slot]](data)
      discard unsafeAddr slots.toOpenArray(
        0, cast[int](uint(limit) - 1'u))[index]
      {.pop.}
      rawPrimitiveValue(T, data,
        cast[int](uint(source[].offset) + uint(index)))

iterator items*[T: PrimitiveType](a: PrimitiveArray[T]): Option[T] =
  ## Iterates elements as options, `none` for nulls, in logical order.
  ## The array must not be mutated during iteration.
  ##
  ## Same iterator as the read header's `items`, so slices, bit-packed bools
  ## and validity-byte caching behave identically on both.
  for v in items(a.readHeader):
    yield v

iterator pairs*[T: PrimitiveType](a: PrimitiveArray[T]): (int, Option[T]) =
  ## Iterates `(index, value)` pairs; do not mutate the array during iteration.
  var i = 0
  for v in a.items:
    yield (i, v)
    inc i

iterator values*[T: PrimitiveType](a: PrimitiveArray[T]): T =
  ## Iterates raw slot values, skipping the validity check.
  ## The array must not be mutated during iteration.
  let length = a.base.len
  if length > 0:
    let data = a.base.buffers[1].dataPtr
    let off = uint(a.base.offset)
    for i in 0 ..< length:
      yield rawPrimitiveValue(T, data, cast[int](off + uint(i)))

iterator rawValues*[T: PrimitiveType](a: PrimitiveArray[T], n: int): T =
  ## Raw slot values of the first `n` elements, skipping the validity check.
  ##
  ## `n` is validated **once**, before the loop; the loop bound then already
  ## proves every access in range, so no per-element check remains and the
  ## compiler can vectorize. Raises `IndexDefect` when `n` is negative or
  ## exceeds `a.len`. Do not resize or otherwise reallocate `a` while
  ## iterating.
  if n < 0 or n > a.base.len:
    raise newException(IndexDefect,
      "count " & $n & " not in 0 .. " & $a.base.len)
  if n > 0:
    let h = a.readHeader
    for i in 0 ..< n:
      yield readRawAt(h, i)

iterator validity*[T: PrimitiveType](a: PrimitiveArray[T]): bool =
  ## Iterates the validity bitmap as booleans (true = valid).
  ## The array must not be mutated during iteration.
  let length = a.base.len
  if a.base.buffers.len == 0 or a.base.buffers[0].len == 0:
    for i in 0 ..< length:
      yield true
  else:
    let bitmap = a.base.buffers[0].dataPtr
    for valid in bitmapValidity(bitmap, a.base.offset, length):
      yield valid

proc zeroNullValues*[T: PrimitiveType](a: var PrimitiveArray[T],
                                       fill = default(T)) =
  ## Overwrites the payload of null slots with `fill` so the data buffer holds
  ## no stale bytes; the validity bitmap is unchanged.
  for i in 0 ..< a.base.len:
    if isNullAt(a.base, i):
      a.storeRaw(a.base.offset + i, fill)

# --- writes -----------------------------------------------------------------

proc writeValidity(a: var Array, i: int, valid: bool) =
  ## Sets logical slot `i`'s validity bit and keeps `nullCount` in step,
  ## copying a foreign bitmap first. A no-op when the slot already matches.
  let wasNull = isNullAt(a, i)
  if valid != wasNull:
    return
  if valid:
    a.buffers[0].ensureOwned()
    setBit(a.buffers[0].dataPtr, a.offset + i, true)
    dec a.nullCount
  else:
    materializeValidity(a)
    setBit(a.buffers[0].dataPtr, a.offset + i, false)
    inc a.nullCount

# Append hot paths: a primitive array always has two buffers and slot positions
# are bounded by the length, so seq-index and overflow checks are redundant.
{.push boundChecks: off, overflowChecks: off.}
proc appendValidity(a: var Array, valid: bool) {.inline.} =
  ## Validity bit and null count of the slot about to be appended at
  ## `offset + length` (the caller bumps the length). Arrays without nulls keep
  ## no bitmap. `materializeValidity` runs only when the bitmap does not yet
  ## cover the existing rows (the first null, or a short import), so a steady
  ## append is a grow-if-needed and one bit store.
  if valid and a.nullCount == 0 and a.buffers[0].len == 0:
    return
  let physical = a.offset + a.length
  if a.buffers[0].len < bytesForBits(physical):
    materializeValidity(a)
  a.buffers[0].setLen(max(bytesForBits(physical + 1), a.buffers[0].len))
  # `setLen` leaves a same-length foreign bitmap alone: copy it before writing.
  a.buffers[0].ensureOwned()
  setBit(a.buffers[0].dataPtr, physical, valid)
  if not valid:
    inc a.nullCount
{.pop.}

proc appendSlot[T: PrimitiveType](a: var PrimitiveArray[T], v: Option[T]) {.inline.}

proc `[]=`*[T: PrimitiveType](a: var PrimitiveArray[T], i: int,
                              v: Option[T]) =
  ## Replaces element `i` in place; `i == len(a)` appends. Any other
  ## out-of-range index raises `IndexDefect`.
  if i < 0 or i > a.base.len:
    raise newException(IndexDefect,
      "index " & $i & " not in 0 ..< " & $(a.base.len + 1))
  if i == a.base.len:
    a.appendSlot(v)
    return
  writeValidity(a.base, i, v.isSome)
  # Null slots get `default(T)`, so no stale payload survives the write.
  a.storeRaw(a.base.offset + i, v.get(default(T)))

proc `[]=`*[T: PrimitiveType](a: var PrimitiveArray[T], i: int, v: T) =
  ## Replaces element `i` with a non-null value.
  a[i] = some(v)

proc setNull*[T: PrimitiveType](a: var PrimitiveArray[T], i: int) =
  ## Marks element `i` null; raises `IndexDefect` when out of range.
  a[i] = none(T)

{.push boundChecks: off, overflowChecks: off.}
proc appendSlot[T: PrimitiveType](a: var PrimitiveArray[T], v: Option[T]) {.inline.} =
  ## Appends one slot in place: validity bit, payload, length bump. `add` uses
  ## this so a single append does not build a one-element temp array. Each
  ## buffer write copies foreign storage first (`setLen`, `store`,
  ## `materializeValidity`), so no blanket `prepareMutation` is needed.
  let physical = a.base.offset + a.base.len
  appendValidity(a.base, v.isSome)
  when T is bool:
    a.base.buffers[1].setLen(max(bytesForBits(physical + 1),
                                  a.base.buffers[1].len))
    setBit(a.base.buffers[1].dataPtr, physical, v.isSome and v.get)
  else:
    # The payload is written for nulls too (as `default(T)`), matching the
    # one-element `insertRange` path this replaced, so a truncated-then-regrown
    # slot can never expose stale bytes.
    a.base.buffers[1].setLen(max((physical + 1) * sizeof(T),
                                 a.base.buffers[1].len))
    store(a.base.buffers[1], physical, v.get(default(T)))
  inc a.base.length
{.pop.}

proc add*[T: PrimitiveType](a: var PrimitiveArray[T], v: Option[T]) {.inline.} =
  ## Appends one optional value (`none` appends a null).
  a.appendSlot(v)

proc add*[T: PrimitiveType](a: var PrimitiveArray[T], v: T) {.inline.} =
  ## Appends one non-null value.
  a.appendSlot(some(v))

proc add*[T: PrimitiveType](a: var PrimitiveArray[T], vals: openArray[Option[T]]) =
  ## Appends several optional values; a no-op for an empty slice.
  if vals.len == 0:
    return
  var tmp = newPrimitiveArray(vals, nullable = false)
  insertRange(a.base, a.base.len, tmp.base, 0, vals.len)

proc add*[T: PrimitiveType](a: var PrimitiveArray[T], vals: openArray[T]) =
  ## Appends several non-null values.
  if vals.len == 0:
    return
  # One pass straight into place, like `appendSlot` per value.
  let physical = a.base.offset + a.base.len
  let n = vals.len
  if a.base.nullCount > 0 or a.base.buffers[0].len > 0:
    materializeValidity(a.base)
    a.base.buffers[0].setLen(max(bytesForBits(physical + n),
                                  a.base.buffers[0].len))
    fillBits(a.base.buffers[0].dataPtr, physical, n, true)
  when T is bool:
    a.base.buffers[1].setLen(max(bytesForBits(physical + n),
                                 a.base.buffers[1].len))
    packBitsInto(a.base.buffers[1].dataPtr, physical, vals)
  else:
    a.base.buffers[1].setLen(max((physical + n) * sizeof(T),
                                 a.base.buffers[1].len))
    copyMem(offsetPtr(a.base.buffers[1].dataPtr, physical * sizeof(T)),
            unsafeAddr vals[0], n * sizeof(T))
  a.base.length += n

proc insert*[T: PrimitiveType](a: var PrimitiveArray[T], v: Option[T], i: int) =
  ## Inserts one optional value before index `i`; out-of-range `i` raises
  ## `IndexDefect` from the range edit.
  var tmp = newPrimitiveArray([v], nullable = false)
  insertRange(a.base, i, tmp.base, 0, 1)

proc insert*[T: PrimitiveType](a: var PrimitiveArray[T], v: T, i: int) =
  ## Inserts one non-null value before index `i`.
  a.insert(some(v), i)

proc insert*[T: PrimitiveType](a: var PrimitiveArray[T],
                               vals: openArray[Option[T]], i: int) =
  ## Inserts several optional values before index `i`; empty input is a no-op.
  if vals.len == 0:
    return
  var tmp = newPrimitiveArray(vals, nullable = false)
  insertRange(a.base, i, tmp.base, 0, vals.len)

proc insert*[T: PrimitiveType](a: var PrimitiveArray[T], vals: openArray[T],
                               i: int) =
  ## Inserts several non-null values before index `i`.
  if vals.len == 0:
    return
  var tmp = newPrimitiveArray(vals, nullable = false)
  insertRange(a.base, i, tmp.base, 0, vals.len)

proc setLen*[T: PrimitiveType](a: var PrimitiveArray[T], n: int,
                               fill: Option[T] = none(T)) =
  ## Resizes to `n`, growing with `fill` (null by default).
  ##
  ## Raises `ValueError` for a negative length.
  resizeWith(a, n, fill)

# --- timezone ---------------------------------------------------------------

template timestampType(T: typedesc): bool =
  T is TimestampSeconds or T is TimestampMilliseconds or
    T is TimestampMicroseconds or T is TimestampNanoseconds

proc timezone*[T: PrimitiveType](a: PrimitiveArray[T]): string =
  ## Timezone of a timestamp array; empty for other kinds.
  when timestampType(T):
    a.base.dtype.timezone
  else:
    ""

proc `timezone=`*[T: PrimitiveType](a: var PrimitiveArray[T], tz: string) =
  ## Sets the timestamp timezone; raises `ValueError` for non-timestamp arrays.
  when timestampType(T):
    a.base.dtype.timezone = tz
  else:
    raise newException(ValueError, "not a timestamp array")
