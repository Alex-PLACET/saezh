## `FixedSizeBinaryArray`.

proc newFixedSizeBinaryArray*(values: openArray[seq[byte]], byteWidth: int,
    validity: openArray[bool] = [], nullable = true, name = "",
    metadata: openArray[(string, string)] = []): FixedSizeBinaryArray =
  ## Builds from raw values, each of which must be exactly `byteWidth` bytes.
  ##
  ## Raises `ValueError` on a width mismatch or a validity length mismatch.
  checkValidity(validity, values.len)
  var data = newBuffer(values.len * byteWidth)
  for i, v in values:
    if v.len != byteWidth:
      raise newException(ValueError,
        "value of length " & $v.len & " does not match byte width " & $byteWidth)
    if byteWidth > 0:
      copyMem(offsetPtr(data.dataPtr, i * byteWidth), unsafeAddr v[0], byteWidth)
  var bufs = @[packValidity(validity), data]
  result.base = newArrayFromBuffers(parseFormat("w:" & $byteWidth), values.len, bufs)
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

{.push overflowChecks: off.}
  # Header arithmetic stays plain: offsets are validated at construction
  # and stored arithmetic on them must not cost a per-element `jo`.

# --- read header ------------------------------------------------------------

type FixedSizeBinaryReadHeader* = object
  ## Zero-copy snapshot of a fixed-size binary array: first byte of logical
  ## element 0, the value width and the validity bits.
  data*: pointer
  width*: int
  length*: int
  validity*: ValidityBits

template readHeader*(a: FixedSizeBinaryArray): FixedSizeBinaryReadHeader =
  ## Header for repeated `bytesAt` / `isNull`; hoist it out of hot loops.
  block:
    var h: FixedSizeBinaryReadHeader
    h.width = a.base.dtype.byteWidth
    h.length = a.base.len
    if h.length > 0:
      h.data = offsetPtr(a.base.buffers[1].dataPtr, a.base.offset * h.width)
    h.validity = validityBitsAt(a.base, 0)
    h

template unsafeIsNull*(h: FixedSizeBinaryReadHeader, i: int): bool =
  ## Unchecked twin of `isNull`: no bounds check; `i` must be in
  ## `0 ..< h.length`.
  isNullBit(h.validity, i)

template isNull*(h: FixedSizeBinaryReadHeader, i: int): bool =
  ## True when element `i` is null; `IndexDefect` when out of range.
  block:
    let index = i
    checkHeaderIndex(index, h.length)
    unsafeIsNull(h, index)

iterator validIndices*(h: FixedSizeBinaryReadHeader): int =
  ## Valid element indices; skips nulls a validity byte at a time.
  for i in validIndices(h.validity.bits, h.validity.shift, h.length):
    yield i

template unsafeBytesAt*(h: FixedSizeBinaryReadHeader, i: int): untyped =
  ## Unchecked twin of `bytesAt`: no bounds check; `i` must be in
  ## `0 ..< h.length`.
  cast[ptr UncheckedArray[byte]](cast[pointer](cast[uint](h.data) + # LCOV_EXCL_LINE template body
    uint(i) * uint(h.width))).toOpenArray(0, h.width - 1) # LCOV_EXCL_LINE template body

template bytesAt*(h: FixedSizeBinaryReadHeader, i: int): untyped =
  ## Zero-copy `openArray[byte]` view of element `i`'s `width` bytes.
  block:
    let index = i # LCOV_EXCL_LINE template body
    checkHeaderIndex(index, h.length)
    unsafeBytesAt(h, index)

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

proc checkFixedWidth(a: FixedSizeBinaryArray, v: seq[byte])

proc `[]=`*(a: var FixedSizeBinaryArray, i: int, v: Option[seq[byte]]) =
  ## Replaces element `i` in place; `v` must have exactly `byteWidth` bytes.
  ##
  ## Raises `IndexDefect` when out of range, `ValueError` on a wrong width;
  ## either leaves the array unchanged.
  checkIndex(a.base, i)
  if v.isSome:
    a.checkFixedWidth(v.get)
  let w = a.base.dtype.byteWidth
  writeValidity(a.base, i, v.isSome)
  a.base.buffers[1].ensureOwned()
  if w > 0:
    let slot = offsetPtr(a.base.buffers[1].dataPtr, (a.base.offset + i) * w)
    if v.isSome: copyMem(slot, unsafeAddr v.get[0], w)
    else: zeroMem(slot, w)

proc `[]=`*(a: var FixedSizeBinaryArray, i: int, v: seq[byte]) =
  ## Replaces element `i` with a non-null value of `byteWidth` bytes.
  a[i] = some(v)

proc setNull*(a: var FixedSizeBinaryArray, i: int) =
  ## Marks element `i` null.
  a[i] = none(seq[byte])

proc checkFixedWidth(a: FixedSizeBinaryArray, v: seq[byte]) =
  let w = a.base.dtype.byteWidth
  if v.len != w:
    raise newException(ValueError,
      "value of length " & $v.len & " does not match byte width " & $w)

proc appendFixedBinary(a: var FixedSizeBinaryArray, v: seq[byte], valid: bool) =
  ## Appends one slot in place: validity bit, fixed-width payload, length bump.
  ## `add` uses this so an append neither builds a temp array nor copies `v`;
  ## each buffer write copies foreign storage first. `v` is width-checked.
  let w = a.base.dtype.byteWidth
  let physical = a.base.offset + a.base.len
  appendValidity(a.base, valid)
  a.base.buffers[1].setLen(max((physical + 1) * w, a.base.buffers[1].len))
  if w > 0:
    let slot = offsetPtr(a.base.buffers[1].dataPtr, physical * w)
    if valid: copyMem(slot, unsafeAddr v[0], w)
    else: zeroMem(slot, w)
  inc a.base.length

proc add*(a: var FixedSizeBinaryArray, v: Option[seq[byte]]) =
  ## Appends one optional value; `none` appends a null, a wrong width raises
  ## `ValueError`.
  if v.isSome:
    a.checkFixedWidth(v.get)
    a.appendFixedBinary(v.get, true)
  else:
    a.appendFixedBinary(@[], false)

proc add*(a: var FixedSizeBinaryArray, v: seq[byte]) =
  ## Appends one non-null value of `byteWidth` bytes.
  a.checkFixedWidth(v)
  a.appendFixedBinary(v, true)

proc add*(a: var FixedSizeBinaryArray, vals: openArray[Option[seq[byte]]]) =
  ## Appends several optional values; empty input is a no-op and any wrong
  ## width raises `ValueError` before anything is appended.
  for v in vals:
    if v.isSome: a.checkFixedWidth(v.get)
  for v in vals:
    if v.isSome: a.appendFixedBinary(v.get, true)
    else: a.appendFixedBinary(@[], false)

proc add*(a: var FixedSizeBinaryArray, vals: openArray[seq[byte]]) =
  ## Appends several non-null values, all of `byteWidth` bytes; a wrong width
  ## raises `ValueError` before anything is appended.
  for v in vals:
    a.checkFixedWidth(v)
  for v in vals:
    a.appendFixedBinary(v, true)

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
  a.insert(asOptions(vals), i)

proc setLen*(a: var FixedSizeBinaryArray, n: int,
             fill: Option[seq[byte]] = none(seq[byte])) =
  ## Resizes to `n`, growing with `fill` (null by default).
  ##
  ## Raises `ValueError` for a negative length or a wrong fill width.
  resizeWith(a, n, fill)

{.pop.} # LCOV_EXCL_LINE executed; gcov credits it only with -g2 debug info
