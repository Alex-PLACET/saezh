## `UnionArray`: dense and sparse unions.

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
    ids = @childTypeIds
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
    ids = @childTypeIds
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

proc `[]`*(a: UnionArray, i: BackwardsIndex): Value =
  ## Indexes from the end.
  a[a.base.len - int(i)]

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

proc `[]=`*(a: var UnionArray, i: int, v: Value) =
  if i == a.base.len:
    let tmp = fromValues(a.base, [v])
    insertRange(a.base, a.base.len, tmp, 0, 1)
    return
  checkIndex(a.base, i)
  let tmp = fromValues(a.base, [v])
  deleteRange(a.base, i, 1)
  insertRange(a.base, i, tmp, 0, 1)

proc add*(a: var UnionArray, v: Value) =
  ## Appends a value, picking the first member able to hold it.
  a[a.base.len] = v

proc insert*(a: var UnionArray, v: Value, i: int) =
  ## Appends `v` into the first member whose kind can hold it.
  let tmp = fromValues(a.base, [v])
  insertRange(a.base, i, tmp, 0, 1)

proc delete*(a: var UnionArray, i: int) =
  ## Removes element `i` (member garbage is left in place).
  checkIndex(a.base, i)
  deleteRange(a.base, i, 1)

proc delete*(a: var UnionArray, s: Slice[int]) =
  ## Removes the inclusive index range `s`.
  if s.b >= a.base.len or s.a < 0:
    raise newException(IndexDefect,
      "index " & $s.b & " not in 0 ..< " & $a.base.len)
  let count = s.b - s.a + 1
  if count > 0:
    deleteRange(a.base, s.a, count)

proc setLen*(a: var UnionArray, n: int, fill = nullValue()) =
  ## Resizes the union.
  ##
  ## Growing appends `fill`, which is routed to the first compatible member.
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

proc `[]`*(a: UnionArray, s: HSlice[int, int]): UnionArray =
  ## Zero-copy slice of the array; the member children are not narrowed.
  result.base = a.base[s.a .. s.b]
