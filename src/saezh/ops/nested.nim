## List, struct and map families (included from ops.nim).

proc offsetsFromSizes*(sizes: openArray[int]): seq[int] =
  ## Converts per-element sizes into the `len+1` cumulative offset vector.
  ## Raises `ValueError` for a negative size.
  result = newSeq[int](sizes.len + 1)
  var acc = 0
  for i, s in sizes:
    if s < 0:
      raise newException(ValueError, "negative list size")
    acc += s
    result[i + 1] = acc

proc listOffsets*(a: Array, i: int): (int, int) =
  ## Child index range of logical element `i` for offsets-based list kinds.
  let physical = a.offset + i
  let wide = a.dtype.kind == dtLargeList
  if wide:
    (int(load[int64](a.buffers[1], physical)),
     int(load[int64](a.buffers[1], physical + 1)))
  else:
    (int(load[int32](a.buffers[1], physical)),
     int(load[int32](a.buffers[1], physical + 1)))

proc listViewRange*(a: Array, i: int): (int, int) =
  ## `(offset, offset+size)` child range of logical element `i` for list-view
  ## kinds, whose elements may overlap or be out of order.
  let physical = a.offset + i
  let wide = a.dtype.kind == dtLargeListView
  let off = if wide:
    int(load[int64](a.buffers[1], physical))
  else:
    int(load[int32](a.buffers[1], physical))
  let size = if wide:
    int(load[int64](a.buffers[2], physical))
  else:
    int(load[int32](a.buffers[2], physical))
  (off, off + size)

proc writeListOffset(a: var Array, idx: int, v: int64) =
  if a.dtype.kind == dtLargeList:
    store(a.buffers[1], idx, v)
  else:
    store(a.buffers[1], idx, int32(v))

proc writeListViewOffset(a: var Array, idx: int, off, size: int64) =
  if a.dtype.kind == dtLargeListView:
    store(a.buffers[1], idx, off)
    store(a.buffers[2], idx, size)
  else:
    store(a.buffers[1], idx, int32(off))
    store(a.buffers[2], idx, int32(size))

proc listValueAt*(a: Array, i: int): Value =
  ## Materializes element `i` as a list `Value` by reading its child range.
  ## Raises `ValueError` only if called on a non-list kind.
  if not validityAt(a, a.offset + i):
    return nullValue()
  var lo, hi: int
  case a.dtype.kind
  of dtList, dtLargeList:
    (lo, hi) = listOffsets(a, i)
  of dtListView, dtLargeListView:
    (lo, hi) = listViewRange(a, i)
  of dtFixedSizeList:
    lo = (a.offset + i) * a.dtype.listSize
    hi = lo + a.dtype.listSize
  else:
    raise newException(ValueError, "not a list kind")
  var items: seq[Value]
  for j in lo ..< hi:
    items.add valueAt(a.children[0], j)
  listValue(items, a.dtype.kind)

proc listFromValues*(tmpl: Array, vals: openArray[Value]): Array =
  ## Builds a list/list-view/fixed-size-list array by appending each value's
  ## items to one child. Raises `ValueError` for non-list payloads or a
  ## fixed-size value whose item count differs from `listSize`.
  let k = tmpl.dtype.kind
  var child = emptyLike(tmpl.children[0])
  var offsets = newBuffer(if k in {dtList, dtLargeList}:
    (vals.len + 1) * (if k == dtLargeList: 8 else: 4) else: 0)
  var viewOffsets = newBuffer(0)
  var viewSizes = newBuffer(0)
  if k in {dtListView, dtLargeListView}:
    let w = if k == dtLargeListView: 8 else: 4
    viewOffsets = newBuffer(vals.len * w)
    viewSizes = newBuffer(vals.len * w)
  var validBuf = newBuffer((vals.len + 7) shr 3)
  var nulls = 0
  var acc = 0'i64
  if k in {dtList, dtLargeList}:
    if k == dtLargeList:
      store(offsets, 0, 0'i64)
    else:
      store(offsets, 0, int32(0))
  for i, v in vals:
    if v.kind == dtNull:
      inc nulls
      if k == dtFixedSizeList:
        var row: seq[Value]
        for _ in 0 ..< tmpl.dtype.listSize:
          row.add nullValue()
        appendValues(child, row)
      elif k in {dtListView, dtLargeListView}:
        if k == dtLargeListView:
          store(viewOffsets, i, int64(0))
          store(viewSizes, i, int64(0))
        else:
          store(viewOffsets, i, int32(0))
          store(viewSizes, i, int32(0))
      else:
        acc += 0
    else:
      if not kindListPayload(v.kind):
        raise newException(ValueError,
          "cannot store " & $v.kind & " value in " & format(tmpl.dtype) & " array")
      setBit(validBuf.dataPtr, i, true)
      if k == dtFixedSizeList:
        if v.listVal.len != tmpl.dtype.listSize:
          raise newException(ValueError,
            "list value has " & $v.listVal.len & " items, expected " &
            $tmpl.dtype.listSize)
        appendValues(child, v.listVal)
      elif k in {dtListView, dtLargeListView}:
        let start = child.len
        appendValues(child, v.listVal)
        if k == dtLargeListView:
          store(viewOffsets, i, int64(start))
          store(viewSizes, i, int64(v.listVal.len))
        else:
          store(viewOffsets, i, int32(start))
          store(viewSizes, i, int32(v.listVal.len))
      else:
        appendValues(child, v.listVal)
        acc += v.listVal.len
    if k in {dtList, dtLargeList}:
      if k == dtLargeList:
        store(offsets, i + 1, acc)
      else:
        store(offsets, i + 1, int32(acc))
  var bufs: seq[Buffer]
  case k
  of dtList, dtLargeList:
    bufs = @[if nulls > 0: validBuf else: newBuffer(0), offsets]
  of dtListView, dtLargeListView:
    bufs = @[if nulls > 0: validBuf else: newBuffer(0), viewOffsets, viewSizes]
  else:
    bufs = @[if nulls > 0: validBuf else: newBuffer(0)]
  result = newArrayFromBuffers(tmpl.dtype, vals.len, bufs, @[child])
  result.name = tmpl.name
  result.metadata = tmpl.metadata
  result.flags = tmpl.flags

proc listInsertRange*(dst: var Array, pos: int, src: Array, start, count: int) =
  ## Inserts into a list: child items are spliced in and trailing offsets are
  ## shifted by the inserted child count. List-views re-append the referenced
  ## items to the destination child (they may point anywhere), while fixed-size
  ## lists and structs insert into every child at a scaled/same position.
  let k = dst.dtype.kind
  let nullsInSrc = bitCount(src, src.offset + start, count)
  let needsValidity = nullsInSrc > 0 or dst.nullCount > 0 or
    dst.buffers[0].len > 0
  if needsValidity:
    materializeValidity(dst)
  let physical = dst.offset + pos
  if needsValidity:
    if src.buffers[0].len == 0:
      insertConstBits(dst.buffers[0], dst.offset + dst.length, physical,
                      count, true)
    else:
      insertBits(dst.buffers[0], dst.offset + dst.length, physical,
                 src.buffers[0].dataPtr, src.offset + start, count)
  case k
  of dtList, dtLargeList, dtMap:
    let wide = k == dtLargeList
    let w = if wide: 8 else: 4
    var srcLo, srcHi: int
    if wide:
      srcLo = int(load[int64](src.buffers[1], src.offset + start))
      srcHi = int(load[int64](src.buffers[1], src.offset + start + count))
    else:
      srcLo = int(load[int32](src.buffers[1], src.offset + start))
      srcHi = int(load[int32](src.buffers[1], src.offset + start + count))
    var dstOff: int
    if wide:
      dstOff = int(load[int64](dst.buffers[1], physical))
    else:
      dstOff = int(load[int32](dst.buffers[1], physical))
    let childCount = srcHi - srcLo
    # Shift trailing offsets first.
    for j in physical + 1 .. dst.offset + dst.length:
      let v = if wide:
        load[int64](dst.buffers[1], j)
      else:
        int64(load[int32](dst.buffers[1], j))
      let shifted = addOffsetChecked(v, childCount)
      if wide:
        store(dst.buffers[1], j, shifted)
      else:
        store(dst.buffers[1], j, int32(shifted))
    if childCount > 0:
      insertRange(dst.children[0], dstOff, src.children[0], srcLo, childCount)
    var raw = newBuffer(count * w)
    for j in 1 .. count:
      let v = if wide:
        load[int64](src.buffers[1], src.offset + start + j)
      else:
        int64(load[int32](src.buffers[1], src.offset + start + j))
      let shifted = v - srcLo + dstOff
      if wide:
        store(raw, j - 1, shifted)
      else:
        store(raw, j - 1, int32(shifted))
    insertBytes(dst.buffers[1], (physical + 1) * w, raw.toOpenArray())
  of dtListView, dtLargeListView:
    let w = if k == dtLargeListView: 8 else: 4
    var rawOff = newBuffer(count * w)
    var rawSize = newBuffer(count * w)
    for j in 0 ..< count:
      let sp = src.offset + start + j
      if src.buffers[0].len > 0 and not getBit(src.buffers[0].dataPtr, sp):
        discard
      else:
        var lo, hi: int
        if k == dtLargeListView:
          (lo, hi) = listViewRange(src, start + j)
        else:
          (lo, hi) = listViewRange(src, start + j)
        let dstStart = dst.children[0].len
        if hi > lo:
          insertRange(dst.children[0], dstStart, src.children[0], lo, hi - lo)
        if w == 8:
          store(rawOff, j, int64(dstStart))
          store(rawSize, j, int64(hi - lo))
        else:
          store(rawOff, j, int32(dstStart))
          store(rawSize, j, int32(hi - lo))
    insertBytes(dst.buffers[1], physical * w, rawOff.toOpenArray())
    insertBytes(dst.buffers[2], physical * w, rawSize.toOpenArray())
  of dtFixedSizeList:
    let ls = dst.dtype.listSize
    let srcLo = (src.offset + start) * ls
    insertRange(dst.children[0], physical * ls, src.children[0], srcLo,
                count * ls)
  of dtStruct:
    for field in dst.children.mitems:
      insertRange(field, physical, src.children[0], start + src.offset, count)
  else:
    discard
  dst.nullCount = dst.nullCount + nullsInSrc
  dst.length = dst.length + count

proc listDeleteRange*(dst: var Array, start, count: int) =
  ## Removes list elements: drops the referenced child items and shifts trailing
  ## offsets down. List-views only drop their offset/size entries (items are
  ## left behind); fixed-size lists and structs delete from every child.
  let k = dst.dtype.kind
  let nullsRemoved = bitCount(dst, dst.offset + start, count)
  let physical = dst.offset + start
  case k
  of dtList, dtLargeList, dtMap:
    let wide = k == dtLargeList
    let w = if wide: 8 else: 4
    var lo, hi: int
    if wide:
      lo = int(load[int64](dst.buffers[1], physical))
      hi = int(load[int64](dst.buffers[1], physical + count))
    else:
      lo = int(load[int32](dst.buffers[1], physical))
      hi = int(load[int32](dst.buffers[1], physical + count))
    let childCount = hi - lo
    for j in physical + 1 .. dst.offset + dst.length:
      let v = if wide:
        load[int64](dst.buffers[1], j)
      else:
        int64(load[int32](dst.buffers[1], j))
      let shifted = addOffsetChecked(v, -childCount)
      if wide:
        store(dst.buffers[1], j, shifted)
      else:
        store(dst.buffers[1], j, int32(shifted))
    if childCount > 0:
      deleteRange(dst.children[0], lo, childCount)
    deleteBytes(dst.buffers[1], (physical + 1) * w, count * w)
  of dtListView, dtLargeListView:
    let w = if k == dtLargeListView: 8 else: 4
    deleteBytes(dst.buffers[1], physical * w, count * w)
    deleteBytes(dst.buffers[2], physical * w, count * w)
  of dtFixedSizeList:
    deleteRange(dst.children[0], physical * dst.dtype.listSize,
                count * dst.dtype.listSize)
  of dtStruct:
    for field in dst.children.mitems:
      deleteRange(field, physical, count)
  else:
    discard
  if dst.buffers[0].len > 0:
    deleteBits(dst.buffers[0], dst.offset + dst.length, physical, count)
  dst.nullCount = dst.nullCount - nullsRemoved
  dst.length = dst.length - count

proc structValueAt*(a: Array, i: int): Value =
  ## Builds a struct `Value` from the field children at `i`, using field names.
  if not validityAt(a, a.offset + i):
    return nullValue()
  var names: seq[string]
  var vals: seq[Value]
  for field in a.children:
    names.add field.name
    vals.add valueAt(field, a.offset + i)
  structValue(names, vals)

proc structFromValues*(tmpl: Array, vals: openArray[Value]): Array =
  ## Transposes struct values into one child array per field; a null row nulls
  ## every field. Raises `ValueError` for non-struct payloads or a field-count
  ## mismatch.
  let nFields = tmpl.children.len
  var columns = newSeq[seq[Value]](nFields)
  for i in 0 ..< nFields:
    columns[i] = newSeq[Value](vals.len)
  var validBuf = newBuffer((vals.len + 7) shr 3)
  var nulls = 0
  for row, v in vals:
    if v.kind == dtNull:
      inc nulls
      for f in 0 ..< nFields:
        columns[f][row] = nullValue()
    else:
      if v.kind != dtStruct:
        raise newException(ValueError,
          "cannot store " & $v.kind & " value in " & format(tmpl.dtype) & " array")
      if v.fieldVals.len != nFields:
        raise newException(ValueError,
          "struct value has " & $v.fieldVals.len & " fields, expected " &
          $nFields)
      setBit(validBuf.dataPtr, row, true)
      for f in 0 ..< nFields:
        columns[f][row] = v.fieldVals[f]
  var fields: seq[Array]
  for f in 0 ..< nFields:
    fields.add fromValues(tmpl.children[f], columns[f])
  let bufs = @[if nulls > 0: validBuf else: newBuffer(0)]
  result = newArrayFromBuffers(tmpl.dtype, vals.len, bufs, fields)
  result.name = tmpl.name
  result.metadata = tmpl.metadata
  result.flags = tmpl.flags

proc structInsertRange*(dst: var Array, pos: int, src: Array, start, count: int) =
  ## Inserts the same row range into every field child.
  let nullsInSrc = bitCount(src, src.offset + start, count)
  let needsValidity = nullsInSrc > 0 or dst.nullCount > 0 or
    dst.buffers[0].len > 0
  if needsValidity:
    materializeValidity(dst)
  let physical = dst.offset + pos
  if needsValidity:
    if src.buffers[0].len == 0:
      insertConstBits(dst.buffers[0], dst.offset + dst.length, physical, count,
                      true)
    else:
      insertBits(dst.buffers[0], dst.offset + dst.length, physical,
                 src.buffers[0].dataPtr, src.offset + start, count)
  for f in 0 ..< dst.children.len:
    insertRange(dst.children[f], physical, src.children[f], src.offset + start,
                count)
  dst.nullCount = dst.nullCount + nullsInSrc
  dst.length = dst.length + count

proc structDeleteRange*(dst: var Array, start, count: int) =
  ## Deletes the row range from every field child.
  let nullsRemoved = bitCount(dst, dst.offset + start, count)
  let physical = dst.offset + start
  for f in 0 ..< dst.children.len:
    deleteRange(dst.children[f], physical, count)
  if dst.buffers[0].len > 0:
    deleteBits(dst.buffers[0], dst.offset + dst.length, physical, count)
  dst.nullCount = dst.nullCount - nullsRemoved
  dst.length = dst.length - count

proc mapValueAt*(a: Array, i: int): Value =
  ## Builds a map `Value` from the entries struct range of element `i`.
  if not validityAt(a, a.offset + i):
    return nullValue()
  # Borrow, do not copy: `Array` is value-semantic, so `let entries =
  # a.children[0]` deep-copies the whole child array on every element read,
  # making a full sweep O(n^2).
  let entries = addr a.children[0]
  let (lo, hi) = listOffsets(a, i)
  var keys: seq[Value]
  var vals: seq[Value]
  for j in lo ..< hi:
    keys.add valueAt(entries.children[0], j)
    vals.add valueAt(entries.children[1], j)
  mapValue(keys, vals)

proc mapFromValues*(tmpl: Array, vals: openArray[Value]): Array =
  ## Builds a map array (`entries` struct of key/value children plus offsets).
  ## Raises `ValueError` for non-map payloads or mismatched key/value counts.
  var offsets = newBuffer((vals.len + 1) * 4)
  var validBuf = newBuffer((vals.len + 7) shr 3)
  var nulls = 0
  var acc = 0'i32
  store(offsets, 0, 0'i32)
  var allKeys: seq[Value]
  var allVals: seq[Value]
  for i, v in vals:
    if v.kind == dtNull:
      inc nulls
    else:
      if v.kind != dtMap:
        raise newException(ValueError,
          "cannot store " & $v.kind & " value in " & format(tmpl.dtype) & " array")
      setBit(validBuf.dataPtr, i, true)
      if v.mapKeys.len != v.mapVals.len:
        raise newException(ValueError, "map value has mismatched keys and values")
      for j, k in v.mapKeys:
        allKeys.add k
        allVals.add v.mapVals[j]
      acc += int32(v.mapKeys.len)
    store(offsets, i + 1, acc)
  var keysArr = fromValues(tmpl.children[0].children[0], allKeys)
  var valsArr = fromValues(tmpl.children[0].children[1], allVals)
  if keysArr.name.len == 0:
    keysArr.name = "key"
  if valsArr.name.len == 0:
    valsArr.name = "value"
  var entries = newArrayFromBuffers(dataType(dtStruct), allKeys.len,
                                    @[newBuffer(0)], @[keysArr, valsArr])
  entries.name = "entries"
  let bufs = @[if nulls > 0: validBuf else: newBuffer(0), offsets]
  result = newArrayFromBuffers(tmpl.dtype, vals.len, bufs, @[entries])
  result.name = tmpl.name
  result.metadata = tmpl.metadata
  result.flags = tmpl.flags

proc mapInsertRange*(dst: var Array, pos: int, src: Array, start, count: int) =
  ## Maps are offset-based lists over their `entries` child, so they share the
  ## list insertion mechanics.
  listInsertRange(dst, pos, src, start, count)

proc mapDeleteRange*(dst: var Array, start, count: int) =
  ## Maps share the list deletion mechanics (entries child range + offsets).
  listDeleteRange(dst, start, count)
