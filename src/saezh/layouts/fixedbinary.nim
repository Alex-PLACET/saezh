## `FixedSizeBinaryArray`.

proc newFixedSizeBinaryArray*(values: openArray[seq[byte]], byteWidth: int,
    validity: openArray[bool] = [], nullable = true, name = "",
    metadata: openArray[(string, string)] = []): FixedSizeBinaryArray =
  ## Builds from raw values, each of which must be exactly `byteWidth` bytes.
  ##
  ## Raises `ValueError` on a width mismatch or a validity length mismatch.
  checkValidity(validity, values.len)
  var data = newBuffer(values.len * byteWidth)
  var nulls = 0
  for i, v in values:
    if v.len != byteWidth:
      raise newException(ValueError,
        "value of length " & $v.len & " does not match byte width " & $byteWidth)
    if byteWidth > 0 and v.len > 0:
      copyMem(offsetPtr(data.dataPtr, i * byteWidth), unsafeAddr v[0], byteWidth)
  if validity.len > 0:
    for v in validity:
      if not v:
        inc nulls
  var bufs = @[if nulls > 0: packBits(validity) else: newBuffer(0), data]
  result.base = newArrayFromBuffers(parseFormat("w:" & $byteWidth), values.len, bufs)
  if nullable:
    result.base.flags = {afNullable}
  result = withSchema(result, name, metadata, nullable)

proc newFixedSizeBinaryArray*(values: openArray[Option[seq[byte]]],
    byteWidth: int, nullable = true, name = "",
    metadata: openArray[(string, string)] = []): FixedSizeBinaryArray =
  ## Builds from optional values; `none` slots are zero-filled. Every present
  ## value must be exactly `byteWidth` bytes or `ValueError` is raised.
  var raw = newSeq[seq[byte]](values.len)
  var validity = newSeq[bool](values.len)
  for i, v in values:
    if v.isSome:
      raw[i] = v.get
      validity[i] = true
    else:
      raw[i] = newSeq[byte](byteWidth)
  result = newFixedSizeBinaryArray(raw, byteWidth, validity, nullable, name,
                                   metadata)

proc newFixedSizeBinaryArray*(data: sink Buffer, byteWidth: int, length: int,
    validity: sink Buffer = Buffer(), nullable = true, name = "",
    metadata: openArray[(string, string)] = []): FixedSizeBinaryArray =
  ## Adopts existing buffers without copying; `data` must hold `length *
  ## byteWidth` bytes.
  var bufs = @[validity, data]
  result.base = newArrayFromBuffers(parseFormat("w:" & $byteWidth), length, bufs)
  if nullable:
    result.base.flags = {afNullable}
  result = withSchema(result, name, metadata, nullable)

proc byteWidth*(a: FixedSizeBinaryArray): int =
  ## Fixed byte width of every value.
  a.base.dtype.byteWidth

proc readBytes(a: FixedSizeBinaryArray, i: int): seq[byte] =
  let w = a.base.dtype.byteWidth
  result = newSeq[byte](w)
  if w > 0:
    copyMem(addr result[0],
            offsetPtr(a.base.buffers[1].dataPtr, (a.base.offset + i) * w), w)

proc `[]`*(a: FixedSizeBinaryArray, i: int): Option[seq[byte]] =
  ## Copies out element `i`; `none` for null.
  ##
  ## Raises `IndexDefect` when out of range.
  checkIndex(a.base, i)
  if isNullAt(a.base, i):
    none(seq[byte])
  else:
    some(readBytes(a, i))

proc `[]`*(a: FixedSizeBinaryArray, i: BackwardsIndex): Option[seq[byte]] =
  ## Indexes from the end.
  a[a.base.len - int(i)]

template bytesAt*(a: FixedSizeBinaryArray, i: int): untyped =
  ## Zero-copy `openArray[byte]` view of element `i`'s `byteWidth` bytes.
  ##
  ## Valid only while the array's buffer stays alive and unmodified.
  block:
    checkIndex(a.base, i)
    let w = a.base.dtype.byteWidth
    cast[ptr UncheckedArray[byte]](offsetPtr(a.base.buffers[1].dataPtr,
      (a.base.offset + i) * w)).toOpenArray(0, max(w - 1, 0))

iterator items*(a: FixedSizeBinaryArray): Option[seq[byte]] =
  ## Iterates elements as options; each item is a fresh copy.
  for i in 0 ..< a.base.len:
    yield a[i]

iterator pairs*(a: FixedSizeBinaryArray): (int, Option[seq[byte]]) =
  ## Iterates `(index, value)` pairs.
  for i in 0 ..< a.base.len:
    yield (i, a[i])

proc zeroNullValues*(a: var FixedSizeBinaryArray) =
  ## Zero-fills the payload of null slots; the validity bitmap is unchanged.
  let w = a.base.dtype.byteWidth
  a.base.buffers[1].ensureOwned()
  for i in 0 ..< a.base.len:
    if isNullAt(a.base, i):
      zeroMem(offsetPtr(a.base.buffers[1].dataPtr, (a.base.offset + i) * w), w)

proc `[]=`*(a: var FixedSizeBinaryArray, i: int, v: Option[seq[byte]]) =
  ## Replaces element `i`; `v` must have exactly `byteWidth` bytes.
  ##
  ## Raises `IndexDefect` when out of range, `ValueError` on a wrong width.
  checkIndex(a.base, i)
  var tmp = newFixedSizeBinaryArray([v], a.base.dtype.byteWidth,
                                    nullable = false)
  deleteRange(a.base, i, 1)
  insertRange(a.base, i, tmp.base, 0, 1)

proc `[]=`*(a: var FixedSizeBinaryArray, i: int, v: seq[byte]) =
  ## Replaces element `i` with a non-null value of `byteWidth` bytes.
  a[i] = some(v)

proc setNull*(a: var FixedSizeBinaryArray, i: int) =
  ## Marks element `i` null.
  a[i] = none(seq[byte])

proc appendFixedBinary(a: var FixedSizeBinaryArray, v: Option[seq[byte]]) =
  ## Appends one slot in place: validity bit, fixed-width payload, length bump.
  ## `add` uses this so a single append does not build a temp array.
  let w = a.base.dtype.byteWidth
  if v.isSome and v.get.len != w:
    raise newException(ValueError,
      "value of length " & $v.get.len & " does not match byte width " & $w)
  prepareMutation(a.base)
  let physical = a.base.offset + a.base.len
  if v.isNone or a.base.nullCount > 0 or a.base.buffers[0].len > 0:
    materializeValidity(a.base)
    a.base.buffers[0].setLen(max((physical + 8) shr 3, a.base.buffers[0].len))
    setBit(a.base.buffers[0].dataPtr, physical, v.isSome)
  if v.isNone:
    inc a.base.nullCount
    a.base.buffers[1].setLen(max((physical + 1) * w, a.base.buffers[1].len))
    if w > 0:
      zeroMem(offsetPtr(a.base.buffers[1].dataPtr, physical * w), w)
  else:
    a.base.buffers[1].setLen(max((physical + 1) * w, a.base.buffers[1].len))
    if w > 0:
      copyMem(offsetPtr(a.base.buffers[1].dataPtr, physical * w),
              unsafeAddr v.get[0], w)
  inc a.base.length

proc add*(a: var FixedSizeBinaryArray, v: Option[seq[byte]]) =
  ## Appends one optional value; `none` appends a null, a wrong width raises
  ## `ValueError`.
  a.appendFixedBinary(v)

proc add*(a: var FixedSizeBinaryArray, v: seq[byte]) =
  ## Appends one non-null value of `byteWidth` bytes.
  a.add(some(v))

proc add*(a: var FixedSizeBinaryArray, vals: openArray[Option[seq[byte]]]) =
  ## Appends several optional values; empty input is a no-op and any wrong
  ## width raises `ValueError`.
  if vals.len == 0:
    return
  var tmp = newFixedSizeBinaryArray(vals, a.base.dtype.byteWidth,
                                    nullable = false)
  insertRange(a.base, a.base.len, tmp.base, 0, vals.len)

proc add*(a: var FixedSizeBinaryArray, vals: openArray[seq[byte]]) =
  ## Appends several non-null values, all of `byteWidth` bytes.
  var opts = newSeq[Option[seq[byte]]](vals.len)
  for i, v in vals:
    opts[i] = some(v)
  a.add(opts)

proc insert*(a: var FixedSizeBinaryArray, v: Option[seq[byte]], i: int) =
  ## Inserts one optional value before index `i`.
  var tmp = newFixedSizeBinaryArray([v], a.base.dtype.byteWidth,
                                    nullable = false)
  insertRange(a.base, i, tmp.base, 0, 1)

proc insert*(a: var FixedSizeBinaryArray, v: seq[byte], i: int) =
  ## Inserts one non-null value before index `i`.
  a.insert(some(v), i)

proc insert*(a: var FixedSizeBinaryArray, vals: openArray[Option[seq[byte]]],
             i: int) =
  ## Inserts several optional values before index `i`; empty input is a no-op.
  if vals.len == 0:
    return
  var tmp = newFixedSizeBinaryArray(vals, a.base.dtype.byteWidth,
                                    nullable = false)
  insertRange(a.base, i, tmp.base, 0, vals.len)

proc insert*(a: var FixedSizeBinaryArray, vals: openArray[seq[byte]], i: int) =
  ## Inserts several non-null values before index `i`.
  var opts = newSeq[Option[seq[byte]]](vals.len)
  for j, v in vals:
    opts[j] = some(v)
  a.insert(opts, i)

proc delete*(a: var FixedSizeBinaryArray, i: int) =
  ## Removes element `i`; raises `IndexDefect` when out of range.
  checkIndex(a.base, i)
  deleteRange(a.base, i, 1)

proc delete*(a: var FixedSizeBinaryArray, s: Slice[int]) =
  ## Removes the inclusive slice `s`; raises `IndexDefect` when out of bounds.
  if s.b >= a.base.len or s.a < 0:
    raise newException(IndexDefect,
      "index " & $s.b & " not in 0 ..< " & $a.base.len)
  let count = s.b - s.a + 1
  if count > 0:
    deleteRange(a.base, s.a, count)

proc setLen*(a: var FixedSizeBinaryArray, n: int,
             fill: Option[seq[byte]] = none(seq[byte])) =
  ## Resizes to `n`, growing with `fill` (null by default).
  ##
  ## Raises `ValueError` for a negative length or a wrong fill width.
  if n < 0:
    raise newException(ValueError, "negative length")
  if n < a.base.len:
    deleteRange(a.base, n, a.base.len - n)
  elif n > a.base.len:
    var vals = newSeq[Option[seq[byte]]](n - a.base.len)
    for i in 0 ..< vals.len:
      vals[i] = fill
    a.add(vals)

proc pop*(a: var FixedSizeBinaryArray): Option[seq[byte]] =
  ## Removes and returns the last element; raises `IndexDefect` when empty.
  if a.base.len == 0:
    raise newException(IndexDefect, "pop from empty array")
  result = a[a.base.len - 1]
  deleteRange(a.base, a.base.len - 1, 1)

proc `[]`*(a: FixedSizeBinaryArray, s: HSlice[int, int]): FixedSizeBinaryArray =
  ## Zero-copy slice of the array.
  result.base = a.base[s.a .. s.b]
