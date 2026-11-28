## `ListArray`: all five list kinds behind one wrapper.

proc newListArray*(values: sink Array, offsets: openArray[int],
    validity: openArray[bool] = [], nullable = true, name = "",
    metadata: openArray[(string, string)] = []): ListArray =
  ## Builds a `+l` array from a child array and `n + 1` offsets.
  ##
  ## Offsets must be non-decreasing, end within the child, and fit in `int32`;
  ## otherwise `ValueError`. An unnamed child is named `"item"`.
  if offsets.len < 1:
    raise newException(ValueError, "offsets must have at least one entry")
  for i in 0 ..< offsets.len - 1:
    if offsets[i] > offsets[i + 1]:
      raise newException(ValueError, "offsets must be non-decreasing")
  if offsets[^1] > values.len: # LCOV_EXCL_LINE executed; gcov credits it only with -g2 debug info
    raise newException(ValueError, "last offset exceeds child length")
  if offsets[^1] > high(int32):
    raise newException(ValueError, "offset overflow")
  let n = offsets.len - 1
  checkValidity(validity, n)
  var buf = newBuffer((n + 1) * 4)
  for i, v in offsets:
    store(buf, i, int32(v))
  var child = values
  if child.name.len == 0:
    child.name = "item"
  var nulls = 0
  for v in validity:
    if not v:
      inc nulls
  var bufs = @[if nulls > 0: packBits(validity) else: newBuffer(0), buf]
  result.base = newArrayFromBuffers(dataType(dtList), n, bufs, @[child])
  result = withSchema(result, name, metadata, nullable)

proc newLargeListArray*(values: sink Array, offsets: openArray[int],
    validity: openArray[bool] = [], nullable = true, name = "",
    metadata: openArray[(string, string)] = []): ListArray =
  ## Builds a `+L` array (64-bit offsets). Validation matches `newListArray`,
  ## without the `int32` limit.
  if offsets.len < 1:
    raise newException(ValueError, "offsets must have at least one entry")
  for i in 0 ..< offsets.len - 1:
    if offsets[i] > offsets[i + 1]:
      raise newException(ValueError, "offsets must be non-decreasing")
  if offsets[^1] > values.len:
    raise newException(ValueError, "last offset exceeds child length")
  let n = offsets.len - 1
  checkValidity(validity, n) # LCOV_EXCL_LINE executed; gcov credits it only with -g2 debug info
  var buf = newBuffer((n + 1) * 8)
  for i, v in offsets:
    store(buf, i, int64(v))
  var child = values
  if child.name.len == 0:
    child.name = "item"
  var nulls = 0
  for v in validity:
    if not v:
      inc nulls
  var bufs = @[if nulls > 0: packBits(validity) else: newBuffer(0), buf]
  result.base = newArrayFromBuffers(dataType(dtLargeList), n, bufs, @[child])
  result = withSchema(result, name, metadata, nullable)

proc newListViewArrayImpl(values: sink Array, offsets, sizes: openArray[int],
                          large: bool, validity: openArray[bool],
                          nullable: bool, name: string,
                          metadata: openArray[(string, string)]): ListArray =
  if offsets.len != sizes.len:
    raise newException(ValueError, "offsets and sizes must have equal length")
  for i in 0 ..< offsets.len:
    if offsets[i] < 0 or sizes[i] < 0:
      raise newException(ValueError, "negative offset or size")
    if offsets[i] + sizes[i] > values.len:
      raise newException(ValueError, "view exceeds child length")
    if offsets[i] + sizes[i] > high(int32) and not large:
      raise newException(ValueError, "offset overflow")
  let n = offsets.len # LCOV_EXCL_LINE offsets length check with an empty list
  checkValidity(validity, n)
  let w = if large: 8 else: 4
  var offBuf = newBuffer(n * w)
  var sizeBuf = newBuffer(n * w)
  for i in 0 ..< n:
    if large:
      store(offBuf, i, int64(offsets[i]))
      store(sizeBuf, i, int64(sizes[i]))
    else:
      store(offBuf, i, int32(offsets[i]))
      store(sizeBuf, i, int32(sizes[i]))
  var child = values
  if child.name.len == 0:
    child.name = "item"
  var nulls = 0
  for v in validity:
    if not v:
      inc nulls
  let dt = if large: dataType(dtLargeListView) else: dataType(dtListView)
  var bufs = @[if nulls > 0: packBits(validity) else: newBuffer(0), offBuf,
               sizeBuf]
  result.base = newArrayFromBuffers(dt, n, bufs, @[child])
  result = withSchema(result, name, metadata, nullable)

proc newListViewArray*(values: sink Array, offsets, sizes: openArray[int],
    validity: openArray[bool] = [], nullable = true, name = "",
    metadata: openArray[(string, string)] = []): ListArray =
  ## Builds a `+vl` array of views: `offsets[i]`/`sizes[i]` may overlap and need
  ## not be ordered, but every window must lie inside the child (`ValueError`).
  newListViewArrayImpl(values, offsets, sizes, false, validity, nullable, name,
                       metadata)

proc newLargeListViewArray*(values: sink Array, offsets, sizes: openArray[int],
    validity: openArray[bool] = [], nullable = true, name = "",
    metadata: openArray[(string, string)] = []): ListArray =
  ## Builds a `+vL` array (64-bit offsets and sizes).
  newListViewArrayImpl(values, offsets, sizes, true, validity, nullable, name,
                       metadata)

proc newFixedSizeListArray*(values: sink Array, listSize: int,
    validity: openArray[bool] = [], nullable = true, name = "",
    metadata: openArray[(string, string)] = []): ListArray =
  ## Builds a `+w:<listSize>` array.
  ##
  ## `listSize` must be positive and the child length a multiple of it;
  ## otherwise `ValueError`.
  if listSize <= 0:
    raise newException(ValueError, "list size must be positive")
  var n = values.len div listSize
  if values.len mod listSize != 0:
    raise newException(ValueError, "child length must be a multiple of list size")
  if validity.len > 0:
    if validity.len != n:
      raise newException(ValueError, "validity length does not match element count")
  var child = values
  if child.name.len == 0:
    child.name = "item"
  var nulls = 0
  for v in validity:
    if not v:
      inc nulls
  var dt = dataType(dtFixedSizeList)
  dt.listSize = listSize
  var bufs = @[if nulls > 0: packBits(validity) else: newBuffer(0)]
  result.base = newArrayFromBuffers(dt, n, bufs, @[child])
  result = withSchema(result, name, metadata, nullable)

{.push overflowChecks: off.}
  # Header arithmetic stays plain: offsets are validated at construction
  # and stored arithmetic on them must not cost a per-element `jo`.

# --- read header ------------------------------------------------------------

type ListReadHeader*[O: int32 | int64] = object
  ## Zero-copy snapshot of an offset list: offset entry of logical element 0
  ## and the validity bits. Valid while the array is unmodified.
  offsets*: ptr UncheckedArray[O]
  length*: int
  validity*: ValidityBits

template makeListReadHeader[O: int32 | int64](a: Array): ListReadHeader[O] =
  block:
    var h: ListReadHeader[O]
    h.length = a.len
    h.offsets = cast[ptr UncheckedArray[O]](
      offsetPtr(a.buffers[1].dataPtr, a.offset * sizeof(O)))
    h.validity = validityBitsAt(a, 0)
    h

template readHeader*[O: int32 | int64](a: ListArray, _: typedesc[O]):
    ListReadHeader[O] =
  ## `dtList` with `int32`, `dtLargeList` with `int64`; `ValueError` for any
  ## other list kind or width (list views and fixed-size lists have no header).
  block: # LCOV_EXCL_LINE executed; gcov credits it only with -g2 debug info
    if a.base.kind != (when O is int32: dtList else: dtLargeList):
      raise newException(ValueError,
        "cannot read " & format(a.base.dtype) & " offsets as " & $O)
    makeListReadHeader[O](a.base)

template unsafeIsNull*[O: int32 | int64](h: ListReadHeader[O], i: int): bool =
  ## Unchecked twin of `isNull`: no bounds check; `i` must be in
  ## `0 ..< h.length`.
  isNullBit(h.validity, i)

template isNull*[O: int32 | int64](h: ListReadHeader[O], i: int): bool =
  ## True when element `i` is null; `IndexDefect` when out of range.
  block:
    let index = i
    checkHeaderIndex(index, h.length)
    unsafeIsNull(h, index)

iterator validIndices*[O: int32 | int64](h: ListReadHeader[O]): int =
  ## Valid element indices; skips nulls a validity byte at a time.
  for i in validIndices(h.validity.bits, h.validity.shift, h.length):
    yield i

template unsafeBounds*[O: int32 | int64](h: ListReadHeader[O],
                                        i: int): Slice[int] =
  ## Unchecked twin of `bounds`: no bounds check; `i` must be in
  ## `0 ..< h.length`.
  int(h.offsets[i]) ..< int(h.offsets[i + 1])

template unsafeBoundsLen*[O: int32 | int64](h: ListReadHeader[O],
                                           i: int): int =
  ## Unchecked child count of element `i`: `unsafeBounds(i).len` without
  ## building the `Slice`. Subtract in the offset width (see
  ## `VarBinaryReadHeader.unsafeBytesLen`) and unsigned, so template expansion
  ## at the caller adds neither a sign-extend chain nor an overflow check.
  # Full-width difference, so offsets past 4 GiB keep their real length.
  when O is int32:
    int(cast[uint32](h.offsets[i + 1]) - cast[uint32](h.offsets[i]))
  else:
    headerOffsetSpan(h.offsets[i], h.offsets[i + 1])

template bounds*[O: int32 | int64](h: ListReadHeader[O], i: int): Slice[int] =
  ## Child range of element `i`, as `ListArray.bounds`.
  block:
    let index = i
    checkHeaderIndex(index, h.length)
    unsafeBounds(h, index)

proc child*(a: ListArray): lent Array =
  ## Borrowed child array holding every list's elements.
  a.base.children[0]

proc bounds*(a: ListArray, i: int): Slice[int] =
  ## Half-open `lo ..< hi` range of element `i` inside the child array.
  ##
  ## Raises `IndexDefect` when out of range and `ValueError` for non-list kinds.
  checkIndex(a.base, i)
  case a.base.dtype.kind
  of dtList, dtLargeList:
    let (lo, hi) = listOffsets(a.base, i)
    lo ..< hi
  of dtListView, dtLargeListView:
    let (lo, hi) = listViewRange(a.base, i)
    lo ..< hi
  of dtFixedSizeList:
    let lo = (a.base.offset + i) * a.base.dtype.listSize
    lo ..< lo + a.base.dtype.listSize
  else:
    raise newException(ValueError, "not a list array")

proc listSize*(a: ListArray): int =
  ## Element count of a fixed-size list; raises `ValueError` for other kinds.
  if a.base.dtype.kind != dtFixedSizeList:
    raise newException(ValueError, "listSize is only defined for fixed-size lists")
  a.base.dtype.listSize

proc `[]`*(a: ListArray, i: int): Value =
  ## Element `i` as a list `Value`; `null` for a null slot.
  ##
  ## Raises `IndexDefect` when out of range.
  listValueAt(a.base, i)

iterator items*(a: ListArray): Value =
  ## Yields each element as a list `Value`.
  for i in 0 ..< a.base.len:
    yield listValueAt(a.base, i)

iterator pairs*(a: ListArray): (int, Value) =
  ## Yields `(index, list Value)` pairs.
  for i in 0 ..< a.base.len:
    yield (i, listValueAt(a.base, i))

proc arrayToSeq*(a: Array): seq[Value] =
  ## Materialises every logical element as a `Value`.
  for i in 0 ..< a.len:
    result.add valueAt(a, i)

proc addList*(a: var ListArray, items: Array) =
  ## Appends one list whose elements are `items`.
  ##
  ## `items` must have the child's type (and exactly `listSize` elements for a
  ## fixed-size list); otherwise `ValueError`.
  if not sameType(items, a.base.children[0]):
    raise newException(ValueError, "list element type mismatch")
  if a.base.dtype.kind == dtFixedSizeList:
    if items.len != a.base.dtype.listSize:
      raise newException(ValueError, "list value has wrong size")
  var v = listValue(arrayToSeq(items), a.base.dtype.kind)
  let tmp = fromValues(a.base, [v])
  insertRange(a.base, a.base.len, tmp, 0, 1)

proc insertList*(a: var ListArray, items: Array, i: int) =
  ## Inserts one list built from `items` at index `i`.
  if not sameType(items, a.base.children[0]):
    raise newException(ValueError, "list element type mismatch")
  var v = listValue(arrayToSeq(items), a.base.dtype.kind)
  let tmp = fromValues(a.base, [v])
  insertRange(a.base, i, tmp, 0, 1)

{.pop.}
