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
  if offsets[^1] > values.len:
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
  checkValidity(validity, n)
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
  let n = offsets.len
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

proc `[]`*(a: ListArray, i: BackwardsIndex): Value =
  ## The list at `i` as a `Value`; `null` for a null slot.
  ## Raises `IndexDefect` when out of range.
  a[a.base.len - int(i)]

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

proc `[]=`*(a: var ListArray, i: int, v: Value) =
  ## Replaces element `i`; `i == len` appends.
  ## `ValueError` when the payload is not a compatible list.
  if i == a.base.len:
    let tmp = fromValues(a.base, [v])
    insertRange(a.base, a.base.len, tmp, 0, 1)
    return
  checkIndex(a.base, i)
  let tmp = fromValues(a.base, [v])
  deleteRange(a.base, i, 1)
  insertRange(a.base, i, tmp, 0, 1)

proc add*(a: var ListArray, v: Value) =
  ## Appends a list `Value` (an append through `[]=`).
  a[a.base.len] = v

proc insert*(a: var ListArray, v: Value, i: int) =
  ## Inserts a list `Value` at `i`.
  let tmp = fromValues(a.base, [v])
  insertRange(a.base, i, tmp, 0, 1)

proc delete*(a: var ListArray, i: int) =
  ## Removes element `i`; `IndexDefect` when out of range.
  checkIndex(a.base, i)
  deleteRange(a.base, i, 1)

proc delete*(a: var ListArray, s: Slice[int]) =
  ## Removes the inclusive index range `s`.
  if s.b >= a.base.len or s.a < 0:
    raise newException(IndexDefect,
      "index " & $s.b & " not in 0 ..< " & $a.base.len)
  let count = s.b - s.a + 1
  if count > 0:
    deleteRange(a.base, s.a, count)

proc setNull*(a: var ListArray, i: int) =
  ## Marks element `i` null.
  a[i] = nullValue()

proc setLen*(a: var ListArray, n: int, fill = nullValue()) =
  ## Resizes the array, appending `fill` (null by default) when growing.
  if n < 0:
    raise newException(ValueError, "negative length")
  if n < a.base.len:
    deleteRange(a.base, n, a.base.len - n)
  elif n > a.base.len:
    var vals = newSeq[Value](n - a.base.len)
    for i in 0 ..< vals.len:
      vals[i] = fill
    let tmp = fromValues(a.base, vals)
    insertRange(a.base, a.base.len, tmp, 0, vals.len)

proc pop*(a: var ListArray): Value =
  ## Removes and returns the last element; `IndexDefect` when empty.
  if a.base.len == 0:
    raise newException(IndexDefect, "pop from empty array")
  result = a[a.base.len - 1]
  deleteRange(a.base, a.base.len - 1, 1)

proc `[]`*(a: ListArray, s: HSlice[int, int]): ListArray =
  ## Zero-copy slice of the array.
  result.base = a.base[s.a .. s.b]
