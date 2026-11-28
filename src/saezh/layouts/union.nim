## `UnionArray`: dense and sparse unions.

{.push overflowChecks: off.}
  # Header arithmetic stays plain: offsets are validated at construction
  # and stored arithmetic on them must not cost a per-element `jo`.

# --- read header ------------------------------------------------------------

type UnionReadHeader* = object
  ## Zero-copy snapshot of a dense or sparse union: type ids, dense offsets,
  ## the logical window and the borrowed members.
  typeIds*: ptr UncheckedArray[int8]
  valueOffsets*: ptr UncheckedArray[int32]
    ## Dense only; nil when sparse.
  start*: int
    ## Array offset.
  length*: int
  children*: ptr UncheckedArray[Array]
    ## Borrowed members.
  childIndexOf*: array[128, int8]
    ## Type id -> member position, -1 when undeclared.

template readHeader*(a: UnionArray): UnionReadHeader =
  ## `ValueError` when a declared type id is negative.
  block:
    var h: UnionReadHeader
    h.length = a.base.len
    h.start = a.base.offset
    if h.length > 0:
      h.typeIds = cast[ptr UncheckedArray[int8]](
        offsetPtr(a.base.buffers[0].dataPtr, a.base.offset))
      if a.base.dtype.kind == dtDenseUnion:
        h.valueOffsets = cast[ptr UncheckedArray[int32]](
          offsetPtr(a.base.buffers[1].dataPtr, a.base.offset * sizeof(int32)))
    if a.base.children.len > 0:
      h.children = cast[ptr UncheckedArray[Array]](addr a.base.children[0])
    for t in 0 ..< h.childIndexOf.len:
      h.childIndexOf[t] = -1
    for idx, id in a.base.dtype.typeIds:
      if id < 0:
        raise newException(ValueError, "union type id " & $id & " is negative")
      h.childIndexOf[id] = int8(idx) # LCOV_EXCL_LINE template body
    h

template unsafeTypeId*(h: UnionReadHeader, i: int): int8 =
  ## Unchecked twin of `typeId`: no bounds check; `i` must be in
  ## `0 ..< h.length`.
  h.typeIds[i] # LCOV_EXCL_LINE template body

template typeId*(h: UnionReadHeader, i: int): int8 =
  ## Type id of element `i`; `IndexDefect` when out of range.
  block:
    let index = i
    checkHeaderIndex(index, h.length)
    unsafeTypeId(h, index)

template unsafeValueOffset*(h: UnionReadHeader, i: int): int =
  ## Unchecked twin of `valueOffset`: no bounds check; `i` must be in
  ## `0 ..< h.length`.
  if h.valueOffsets == nil: cast[int](uint(h.start) + uint(i))
  else: int(h.valueOffsets[i])

template valueOffset*(h: UnionReadHeader, i: int): int =
  ## Index of element `i` in its member: stored offset (dense) or
  ## `start + i` (sparse).
  block:
    let index = i
    checkHeaderIndex(index, h.length)
    unsafeValueOffset(h, index)

proc raiseUnionTypeId(tid: int8) {.noinline, noreturn.} =
  raise newException(ValueError, "union type id " & $tid & " is not declared")

proc raiseDenseOffset() {.noinline, noreturn.} =
  raise newException(ValueError, "dense union child offset out of range")

template unsafeIsNull*(h: UnionReadHeader, i: int): bool =
  ## Unchecked twin of `isNull`: no bounds check; `i` must be in
  ## `0 ..< h.length`. Undeclared type ids and dense offsets past their member
  ## still raise `ValueError`.
  block:
    let tid = unsafeTypeId(h, i)
    if tid < 0 or h.childIndexOf[tid] < 0:
      raiseUnionTypeId(tid)
    let member = int(h.childIndexOf[tid])
    let off = unsafeValueOffset(h, i)
    if h.valueOffsets != nil and (off < 0 or off >= h.children[member].len):
      raiseDenseOffset()
    isNullAt(h.children[member], off)

template isNull*(h: UnionReadHeader, i: int): bool =
  ## Logical nullity of the selected member, as `UnionArray.isNull`.
  block:
    let index = i
    checkHeaderIndex(index, h.length)
    unsafeIsNull(h, index)

proc newSparseUnionArray*(children: sink seq[Array],
    typeIds: openArray[int8], childTypeIds: openArray[int8] = [],
    nullable = false, name = "",
    metadata: openArray[(string, string)] = []): UnionArray =
  ## Builds a `+us:<ids>` array.
  ##
  ## Each child must be at least as long as `typeIds`; ids default to the child
  ## indices. Undeclared ids or short children raise `ValueError`.
  var ids: seq[int8]
  if childTypeIds.len == 0:
    for i in 0 ..< children.len:
      ids.add int8(i)
  else:
    if childTypeIds.len != children.len:
      raise newException(ValueError, "child type ids count mismatch")
    ids = @childTypeIds # LCOV_EXCL_LINE executed; gcov credits it only with -g2 debug info
  for t in typeIds:
    if t notin ids:
      raise newException(ValueError, "union type id " & $t & " is not declared")
  for c in children:
    if c.len < typeIds.len:
      raise newException(ValueError, "sparse union member shorter than length")
  var dt = dataType(dtSparseUnion)
  dt.typeIds = ids
  var tids = newBuffer(typeIds.len)
  for i, t in typeIds:
    store(tids, i, t)
  result.base = newArrayFromBuffers(dt, typeIds.len, @[tids], children)
  result = withSchema(result, name, metadata, nullable)

proc newDenseUnionArray*(children: sink seq[Array],
    typeIds: openArray[int8], offsets: openArray[int32],
    childTypeIds: openArray[int8] = [], nullable = false, name = "",
    metadata: openArray[(string, string)] = []): UnionArray =
  ## Builds a `+ud:<ids>` array with an explicit child offset per element.
  ##
  ## Offsets must address their member (`ValueError` otherwise), and ids default
  ## to the child indices.
  var ids: seq[int8]
  if childTypeIds.len == 0:
    for i in 0 ..< children.len:
      ids.add int8(i)
  else:
    if childTypeIds.len != children.len:
      raise newException(ValueError, "child type ids count mismatch")
    ids = @childTypeIds # LCOV_EXCL_LINE executed; gcov credits it only with -g2 debug info
  if typeIds.len != offsets.len:
    raise newException(ValueError, "type ids and offsets must have equal length")
  for j, t in typeIds:
    if t notin ids:
      raise newException(ValueError, "union type id " & $t & " is not declared")
    let idx = ids.find(t)
    if offsets[j] < 0 or int(offsets[j]) >= children[idx].len:
      raise newException(ValueError, "dense union offset out of range")
  var dt = dataType(dtDenseUnion)
  dt.typeIds = ids
  var tids = newBuffer(typeIds.len)
  for i, t in typeIds:
    store(tids, i, t)
  var offs = toBuffer(offsets)
  result.base = newArrayFromBuffers(dt, typeIds.len, @[tids, offs], children)
  result = withSchema(result, name, metadata, nullable)

proc isDense*(a: UnionArray): bool =
  ## Whether the union is dense (`+ud`).
  a.base.dtype.kind == dtDenseUnion
proc childCount*(a: UnionArray): int =
  ## Number of member arrays.
  a.base.children.len

proc child*(a: UnionArray, k: int): lent Array =
  ## Borrowed member array `k`; raises `IndexDefect` when out of range.
  if k < 0 or k >= a.base.children.len:
    raise newException(IndexDefect,
      "index " & $k & " not in 0 ..< " & $a.base.children.len)
  a.base.children[k]

proc childTypeIds*(a: UnionArray): seq[int8] =
  ## Declared type ids, in child order; copied out.
  a.base.dtype.typeIds

proc typeId*(a: UnionArray, i: int): int8 =
  ## Type id stored for element `i`; raises `IndexDefect` when out of range.
  checkIndex(a.base, i)
  load[int8](a.base.buffers[0], a.base.offset + i)

proc childIndex*(a: UnionArray, i: int): int =
  ## Position of element `i`'s type id among the declared ids.
  checkIndex(a.base, i)
  let tid = a.typeId(i)
  for idx, id in a.base.dtype.typeIds:
    if id == tid:
      return idx
  raise newException(ValueError, "union type id " & $tid & " is not declared")

proc `[]`*(a: UnionArray, i: int): Value =
  ## Value of the member selected for element `i`; `null` for a null slot.
  ##
  ## Raises `IndexDefect` when out of range.
  unionValueAt(a.base, i)

iterator items*(a: UnionArray): Value =
  ## Yields the selected member's value for each element.
  for i in 0 ..< a.base.len:
    yield unionValueAt(a.base, i)

iterator pairs*(a: UnionArray): (int, Value) =
  ## Yields `(index, member Value)` pairs.
  for i in 0 ..< a.base.len:
    yield (i, unionValueAt(a.base, i))

proc add*(a: var UnionArray, typeId: int8, v: Value) =
  ## Appends `v` into the member declared for `typeId`.
  ## `ValueError` when the id is undeclared or the payload is incompatible.
  let tmp = unionFromValue(a.base, typeId, v)
  insertRange(a.base, a.base.len, tmp, 0, 1)

proc insert*(a: var UnionArray, typeId: int8, v: Value, i: int) =
  ## Inserts `v` as `typeId` at position `i`.
  let tmp = unionFromValue(a.base, typeId, v)
  insertRange(a.base, i, tmp, 0, 1)

proc set*(a: var UnionArray, i: int, typeId: int8, v: Value) =
  ## Replaces element `i` with `v` typed as `typeId`; `i == len` appends.
  if i == a.base.len:
    a.add(typeId, v)
    return
  checkIndex(a.base, i)
  var tmp = unionFromValue(a.base, typeId, v)
  deleteRange(a.base, i, 1)
  insertRange(a.base, i, tmp, 0, 1)

{.pop.}
