## Dense and sparse union families.

proc unionChildIndex*(a: Array, i: int): int =
  ## Position (in `children`/`typeIds`) of the member selected by slot `i`.
  ## Raises `ValueError` when the stored type id is not declared.
  let tid = load[int8](a.buffers[0], a.offset + i)
  for idx, id in a.dtype.typeIds:
    if id == tid:
      return idx
  raise newException(ValueError, "union type id " & $tid & " is not declared")

proc unionIsNullAt*(a: Array, i: int): bool =
  ## Nullity of the member selected at `i` (dense unions follow their offset;
  ## sparse unions share the logical index). Raises `ValueError` on a bad type
  ## id or dense child offset.
  let idx = unionChildIndex(a, i)
  var childOffset: int
  if a.dtype.kind == dtDenseUnion:
    childOffset = int(load[int32](a.buffers[1], a.offset + i))
    if childOffset < 0 or childOffset >= a.children[idx].len:
      raise newException(ValueError, "dense union child offset out of range")
  else:
    childOffset = a.offset + i
  isNullAt(a.children[idx], childOffset)

proc unionValueAt*(a: Array, i: int): Value =
  ## Reads the member value selected at `i`. Raises `ValueError` on a bad type
  ## id or dense child offset.
  let idx = unionChildIndex(a, i)
  if a.dtype.kind == dtDenseUnion:
    let off = int(load[int32](a.buffers[1], a.offset + i))
    if off < 0 or off >= a.children[idx].len:
      raise newException(ValueError, "dense union child offset out of range")
    valueAt(a.children[idx], off)
  else:
    valueAt(a.children[idx], a.offset + i)

proc unionFromValues*(tmpl: Array, vals: openArray[Value]): Array =
  ## Picks, per value, the first member whose kind is payload-compatible.
  let nMembers = tmpl.children.len
  if nMembers == 0:
    raise newException(ValueError, "union array has no members")
  let dense = tmpl.dtype.kind == dtDenseUnion
  var typeIds = newBuffer(vals.len)
  var offsets = newBuffer(if dense: vals.len * 4 else: 0)
  var memberVals = newSeq[seq[Value]](nMembers)
  for m in 0 ..< nMembers:
    memberVals[m] = @[]
  for i, v in vals:
    var chosen = -1
    if v.kind == dtNull:
      chosen = 0
    else:
      for m in 0 ..< nMembers:
        if payloadCompatible(tmpl.children[m].dtype.kind, v):
          chosen = m
          break
    if chosen < 0:
      raise newException(ValueError,
        "cannot store " & $v.kind & " value in " & format(tmpl.dtype) & " array")
    store(typeIds, i, tmpl.dtype.typeIds[chosen])
    if dense:
      store(offsets, i, int32(memberVals[chosen].len))
      memberVals[chosen].add v
    else:
      for m in 0 ..< nMembers:
        if m == chosen:
          memberVals[m].add v
        else:
          memberVals[m].add nullValue()
  var members: seq[Array]
  for m in 0 ..< nMembers:
    if dense:
      members.add fromValues(tmpl.children[m], memberVals[m])
    else:
      members.add fromValues(tmpl.children[m], memberVals[m])
  var bufs: seq[Buffer]
  if dense:
    bufs = @[typeIds, offsets]
  else:
    bufs = @[typeIds]
  result = newArrayFromBuffers(tmpl.dtype, vals.len, bufs, members)
  result.name = tmpl.name
  result.metadata = tmpl.metadata
  result.flags = tmpl.flags

proc unionFromValue*(tmpl: Array, typeId: int8, v: Value): Array =
  ## One-element union of member `typeId`: dense appends only to that member,
  ## sparse pads every other member with a null. Raises `ValueError` when the
  ## id is not declared.
  var idx = -1
  for i, id in tmpl.dtype.typeIds:
    if id == typeId:
      idx = i
      break
  if idx < 0:
    raise newException(ValueError, "union type id " & $typeId & " is not declared")
  let dense = tmpl.dtype.kind == dtDenseUnion
  let nMembers = tmpl.children.len
  var memberVals = newSeq[seq[Value]](nMembers)
  for m in 0 ..< nMembers:
    memberVals[m] = @[]
  for m in 0 ..< nMembers:
    if m == idx:
      memberVals[m].add v
    elif not dense:
      memberVals[m].add nullValue()
  var members: seq[Array]
  for m in 0 ..< nMembers:
    members.add fromValues(tmpl.children[m], memberVals[m])
  var typeIds = newBuffer(1)
  store(typeIds, 0, typeId)
  var bufs: seq[Buffer]
  if dense:
    var offsets = newBuffer(4)
    store(offsets, 0, int32(0))
    bufs = @[typeIds, offsets]
  else:
    bufs = @[typeIds]
  result = newArrayFromBuffers(tmpl.dtype, 1, bufs, members)
  result.name = tmpl.name
  result.metadata = tmpl.metadata
  result.flags = tmpl.flags

proc unionInsertRange*(dst: var Array, pos: int, src: Array, start,
                       count: int) =
  ## Sparse unions insert the same range into every member; dense unions append
  ## each element to its selected member and splice new child offsets. Type ids
  ## are copied verbatim. Raises `ValueError` for undeclared ids.
  let dense = dst.dtype.kind == dtDenseUnion
  let physical = dst.offset + pos
  if dense:
    # Per element: append the selected member value, then splice type id/offset.
    var rawTids = newBuffer(count)
    var rawOffs = newBuffer(count * 4)
    for j in 0 ..< count:
      let sp = src.offset + start + j
      let tid = load[int8](src.buffers[0], sp)
      store(rawTids, j, tid)
      let srcOff = int(load[int32](src.buffers[1], sp))
      var idx = -1
      for i, id in dst.dtype.typeIds:
        if id == tid:
          idx = i
          break
      if idx < 0:
        raise newException(ValueError, "union type id " & $tid & " is not declared")
      let newOff = dst.children[idx].len
      insertRange(dst.children[idx], newOff, src.children[idx], srcOff, 1)
      store(rawOffs, j, int32(newOff))
    insertBytes(dst.buffers[0], physical, rawTids.toOpenArray())
    insertBytes(dst.buffers[1], physical * 4, rawOffs.toOpenArray())
  else:
    # Every member receives the same-sized range.
    for m in 0 ..< dst.children.len:
      insertRange(dst.children[m], physical, src.children[m],
                  src.offset + start, count)
    var rawTids = newBuffer(count)
    for j in 0 ..< count:
      store(rawTids, j, load[int8](src.buffers[0], src.offset + start + j))
    insertBytes(dst.buffers[0], physical, rawTids.toOpenArray())
  dst.length = dst.length + count

proc unionDeleteRange*(dst: var Array, start, count: int) =
  ## Sparse unions delete the same range from every member; dense unions only
  ## drop type id/offset entries (member values are left in place).
  let dense = dst.dtype.kind == dtDenseUnion
  let physical = dst.offset + start
  if dense:
    deleteBytes(dst.buffers[0], physical, count)
    deleteBytes(dst.buffers[1], physical * 4, count * 4)
  else:
    for m in 0 ..< dst.children.len:
      deleteRange(dst.children[m], physical, count)
    deleteBytes(dst.buffers[0], physical, count)
  dst.length = dst.length - count
