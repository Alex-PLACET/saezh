## `PrimitiveArray[T]`: fixed-width primitive values.

proc primitiveValuesBuffer[T: PrimitiveType](values: openArray[T]): Buffer =
  when T is bool:
    var bits: seq[bool]
    for v in values:
      bits.add v
    packBits(bits)
  elif T is DaysTimeInterval or T is MonthDayNanoInterval:
    toBuffer(values)
  else:
    toBuffer(values)

template rawPrimitiveValue(T: typedesc, data: pointer, physical: int): untyped =
  when T is bool:
    T(getBit(data, physical))
  else:
    block:
      var v: T
      # Construction validates the entire byte range; unsigned address
      # arithmetic avoids redundant signed-overflow checks per element.
      # copyMem also permits unaligned foreign buffers.
      copyMem(addr v, cast[pointer](cast[uint](data) +
        uint(physical) * uint(sizeof(T))), sizeof(T))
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
  var nulls = 0
  for v in validity:
    if not v:
      inc nulls
  var bufs: seq[Buffer]
  if nulls > 0:
    bufs.add packBits(validity)
  else:
    bufs.add newBuffer(0)
  bufs.add primitiveValuesBuffer(values)
  result.base = newArrayFromBuffers(dataType(arrowKind(T)), values.len, bufs)
  if nullable:
    result.base.flags = {afNullable}
  result = withSchema(result, name, metadata, nullable)

proc newPrimitiveArray*[T: PrimitiveType](values: openArray[Option[T]],
    nullable = true, name = "",
    metadata: openArray[(string, string)] = []): PrimitiveArray[T] =
  ## Builds an array from optional values; `none(T)` becomes a null slot.
  var raw = newSeq[T](values.len)
  var validity = newSeq[bool](values.len)
  var nulls = 0
  for i, v in values:
    if v.isSome:
      raw[i] = v.get
      validity[i] = true
    else:
      inc nulls
  var bufs: seq[Buffer]
  if nulls > 0:
    bufs.add packBits(validity)
  else:
    bufs.add newBuffer(0)
  bufs.add primitiveValuesBuffer(raw)
  result.base = newArrayFromBuffers(dataType(arrowKind(T)), values.len, bufs)
  if nullable:
    result.base.flags = {afNullable}
  result = withSchema(result, name, metadata, nullable)

proc newPrimitiveArray*[T: PrimitiveType](data: sink Buffer, length: int,
    validity: sink Buffer = Buffer(), nullable = true, name = "",
    metadata: openArray[(string, string)] = []): PrimitiveArray[T] =
  ## Adopts existing buffers without copying: `validity` may be empty (all
  ## valid) and `data` must hold at least `length` values.
  var bufs = @[validity, data]
  result.base = newArrayFromBuffers(dataType(arrowKind(T)), length, bufs)
  if nullable:
    result.base.flags = {afNullable}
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
  ## for i in 0 ..< h.headerLen:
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

proc value*[T: PrimitiveType; I: int = int](a: PrimitiveArray[T], i: I): T {.inline.} =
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
    let limit =
      if bound < 0:
        source[].length
      elif bound <= source[].length:
        bound                      # caller's bound, verified against the array
      else:
        raise newException(IndexDefect, "bound out of bounds")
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

iterator primitiveValidity(bitmap: pointer, start, length: int): bool =
  # Read each bitmap byte once; never read past the final partial byte.
  let bytes = cast[ptr UncheckedArray[byte]](bitmap)
  var physical = uint(start)
  var remaining = length
  while remaining > 0:
    let skip = int(physical and 7)
    let count = min(8 - skip, remaining)
    var bits = bytes[cast[int](physical shr 3)] shr skip
    for bit in 0 ..< count:
      yield (bits and 1) != 0
      bits = bits shr 1
    physical += uint(count)
    remaining -= count

iterator items*[T: PrimitiveType](a: PrimitiveArray[T]): Option[T] =
  ## Iterates elements as options, `none` for nulls.
  ## The array must not be mutated during iteration.
  let length = a.base.len
  if length > 0:
    let data = a.base.buffers[1].dataPtr
    let off = uint(a.base.offset)
    if a.base.buffers[0].len == 0:
      for i in 0 ..< length:
        yield some(rawPrimitiveValue(T, data, cast[int](off + uint(i))))
    else:
      let bitmap = a.base.buffers[0].dataPtr
      var physical = off
      for valid in primitiveValidity(bitmap, a.base.offset, length):
        if valid:
          yield some(rawPrimitiveValue(T, data, cast[int](physical)))
        else:
          yield none(T)
        inc physical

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
      when T is bool:
        yield T(getBit(h.data, cast[int](uint(h.bitOffset) + uint(i))))
      else:
        var v: T
        copyMem(addr v, cast[pointer](cast[uint](h.data) +
          uint(i) * uint(sizeof(T))), sizeof(T))
        yield v

iterator validity*[T: PrimitiveType](a: PrimitiveArray[T]): bool =
  ## Iterates the validity bitmap as booleans (true = valid).
  ## The array must not be mutated during iteration.
  let length = a.base.len
  if a.base.buffers.len == 0 or a.base.buffers[0].len == 0:
    for i in 0 ..< length:
      yield true
  else:
    let bitmap = a.base.buffers[0].dataPtr
    for valid in primitiveValidity(bitmap, a.base.offset, length):
      yield valid

proc zeroNullValues*[T: PrimitiveType](a: var PrimitiveArray[T],
                                       fill = default(T)) =
  ## Overwrites the payload of null slots with `fill` so the data buffer holds
  ## no stale bytes; the validity bitmap is unchanged.
  for i in 0 ..< a.base.len:
    if isNullAt(a.base, i):
      a.storeRaw(a.base.offset + i, fill)

# --- writes -----------------------------------------------------------------

proc `[]=`*[T: PrimitiveType](a: var PrimitiveArray[T], i: int,
                              v: Option[T]) =
  ## Replaces element `i`; `i == len(a)` appends. Any other out-of-range index
  ## raises `IndexDefect`.
  if i < 0 or i > a.base.len:
    raise newException(IndexDefect,
      "index " & $i & " not in 0 ..< " & $(a.base.len + 1))
  var validity: seq[bool]
  var raw: seq[T]
  if v.isSome:
    validity = @[true]
    raw = @[v.get]
  else:
    validity = @[false]
    raw = @[default(T)]
  var tmp = newPrimitiveArray(raw, validity, nullable = false)
  if i == a.base.len:
    insertRange(a.base, i, tmp.base, 0, 1)
  else:
    deleteRange(a.base, i, 1)
    insertRange(a.base, i, tmp.base, 0, 1)

proc `[]=`*[T: PrimitiveType](a: var PrimitiveArray[T], i: int, v: T) =
  ## Replaces element `i` with a non-null value.
  a[i] = some(v)

proc setNull*[T: PrimitiveType](a: var PrimitiveArray[T], i: int) =
  ## Marks element `i` null; raises `IndexDefect` when out of range.
  a[i] = none(T)

proc appendSlot[T: PrimitiveType](a: var PrimitiveArray[T], v: Option[T]) =
  ## Appends one slot in place: validity bit, payload, length bump. `add` uses
  ## this so a single append does not build a one-element temp array.
  prepareMutation(a.base)
  let physical = a.base.offset + a.base.len
  if v.isNone or a.base.nullCount > 0 or a.base.buffers[0].len > 0:
    materializeValidity(a.base)
    a.base.buffers[0].setLen(max((physical + 8) shr 3, a.base.buffers[0].len))
    setBit(a.base.buffers[0].dataPtr, physical, v.isSome)
  if v.isNone:
    inc a.base.nullCount
  when T is bool:
    a.base.buffers[1].setLen(max((physical + 8) shr 3, a.base.buffers[1].len))
    setBit(a.base.buffers[1].dataPtr, physical, v.isSome and v.get)
  else:
    # The payload is written for nulls too (as `default(T)`), matching the
    # one-element `insertRange` path this replaced, so a truncated-then-regrown
    # slot can never expose stale bytes.
    a.base.buffers[1].setLen(max((physical + 1) * sizeof(T),
                                 a.base.buffers[1].len))
    store(a.base.buffers[1], physical, v.get(default(T)))
  inc a.base.length

proc add*[T: PrimitiveType](a: var PrimitiveArray[T], v: Option[T]) =
  ## Appends one optional value (`none` appends a null).
  a.appendSlot(v)

proc add*[T: PrimitiveType](a: var PrimitiveArray[T], v: T) =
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
  var tmp = newPrimitiveArray(vals, nullable = false)
  insertRange(a.base, a.base.len, tmp.base, 0, vals.len)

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

proc delete*[T: PrimitiveType](a: var PrimitiveArray[T], i: int) =
  ## Removes element `i`; raises `IndexDefect` when out of range.
  checkIndex(a.base, i)
  deleteRange(a.base, i, 1)

proc delete*[T: PrimitiveType](a: var PrimitiveArray[T], s: Slice[int]) =
  ## Removes the inclusive slice `s`; raises `IndexDefect` when it exceeds the
  ## array.
  if s.b >= a.base.len or s.a < 0:
    raise newException(IndexDefect,
      "index " & $s.b & " not in 0 ..< " & $a.base.len)
  let count = s.b - s.a + 1
  if count > 0:
    deleteRange(a.base, s.a, count)

proc setLen*[T: PrimitiveType](a: var PrimitiveArray[T], n: int,
                               fill: Option[T] = none(T)) =
  ## Resizes to `n`, growing with `fill` (null by default).
  ##
  ## Raises `ValueError` for a negative length.
  if n < 0:
    raise newException(ValueError, "negative length")
  if n < a.base.len:
    deleteRange(a.base, n, a.base.len - n)
  elif n > a.base.len:
    var vals = newSeq[Option[T]](n - a.base.len)
    for i in 0 ..< vals.len:
      vals[i] = fill
    a.add(vals)

proc pop*[T: PrimitiveType](a: var PrimitiveArray[T]): Option[T] =
  ## Removes and returns the last element; raises `IndexDefect` when empty.
  if a.base.len == 0:
    raise newException(IndexDefect, "pop from empty array")
  result = a[a.base.len - 1]
  deleteRange(a.base, a.base.len - 1, 1)

proc `[]`*[T: PrimitiveType](a: PrimitiveArray[T], i: BackwardsIndex): Option[T] =
  ## Indexes from the end (`a[^1]` is the last element).
  a[a.base.len - int(i)]

# --- timezone ---------------------------------------------------------------

template timestampType(T: typedesc): bool =
  when T is TimestampSeconds or T is TimestampMilliseconds or
       T is TimestampMicroseconds or T is TimestampNanoseconds:
    true
  else:
    false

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
