## Variable-length binary (string/binary, 32 and 64-bit offsets).

proc offsetWidth(k: DataTypeKind): int =
  if k in {dtLargeString, dtLargeBinary, dtLargeList, dtLargeListView}: 8 else: 4

proc readOffset*(a: Array, idx: int): int64 =
  ## Reads offset entry `idx`, widening to int64; 64-bit for large variants.
  if a.dtype.kind in {dtLargeString, dtLargeBinary, dtLargeList, dtLargeListView}:
    load[int64](a.buffers[1], idx)
  else:
    int64(load[int32](a.buffers[1], idx))

proc writeOffset*(buf: var Buffer, idx: int, v: int64, wide: bool) =
  ## Writes `v` as an int32 (narrowing, caller must have bounds-checked) or
  ## int64 offset entry at `idx`.
  if wide:
    store(buf, idx, v)
  else:
    store(buf, idx, int32(v))

proc varBinaryValueAt(a: Array, i: int): Value =
  if not validityAt(a, a.offset + i):
    return nullValue()
  let physical = a.offset + i
  let lo = readOffset(a, physical)
  let hi = readOffset(a, physical + 1)
  var s = newString(int(hi - lo))
  if hi > lo:
    copyMem(addr s[0], offsetPtr(a.buffers[2].dataPtr, int(lo)), int(hi - lo))
  if a.dtype.kind in {dtString, dtLargeString}:
    result = Value(kind: dtString, bytesVal: s)
  else:
    result = Value(kind: dtBinary, bytesVal: s)

proc varBinaryFromValues(tmpl: Array, vals: openArray[Value]): Array =
  let wide = tmpl.dtype.kind in {dtLargeString, dtLargeBinary}
  var offsets = newBuffer((vals.len + 1) * (if wide: 8 else: 4))
  var data = newBuffer(0)
  var nullCount = 0
  var off = 0'i64
  writeOffset(offsets, 0, 0, wide)
  for i, v in vals:
    if v.kind == dtNull:
      inc nullCount
    else:
      if not kindBinaryPayload(v.kind):
        raise newException(ValueError,
          "cannot store " & $v.kind & " value in " & format(tmpl.dtype) & " array")
      if v.bytesVal.len > 0:
        data.add(v.bytesVal.toOpenArrayByte(0, v.bytesVal.len - 1))
      off = addOffsetChecked(off, v.bytesVal.len)
      if not wide and off > int64(high(int32)):
        raise newException(ValueError, "offset overflow")
    writeOffset(offsets, i + 1, off, wide)
  var bufs = @[newBuffer(0), offsets, data]
  if nullCount > 0:
    bufs[0] = newBuffer((vals.len + 7) shr 3)
    for i in 0 ..< vals.len:
      setBit(bufs[0].dataPtr, i, vals[i].kind != dtNull)
  result = newArrayFromBuffers(tmpl.dtype, vals.len, bufs)
  result.name = tmpl.name
  result.metadata = tmpl.metadata
  result.flags = tmpl.flags

proc varBinaryInsertRange(dst: var Array, pos: int, src: Array, start,
                          count: int) =
  let wide = dst.dtype.kind in {dtLargeString, dtLargeBinary}
  let nullsInSrc = bitCount(src, src.offset + start, count)
  let needsValidity = nullsInSrc > 0 or dst.nullCount > 0 or
    dst.buffers[0].len > 0
  if needsValidity:
    materializeValidity(dst)
  let physical = dst.offset + pos
  let srcLo = readOffset(src, src.offset + start)
  let srcHi = readOffset(src, src.offset + start + count)
  let dstOff = readOffset(dst, physical)
  let byteCount = int(srcHi - srcLo)
  # 1. Shift the trailing destination offsets (entries after `physical`) so that
  #    the offsets inserted next are not shifted themselves.
  for j in physical + 1 .. dst.offset + dst.length:
    let v = readOffset(dst, j)
    writeOffset(dst.buffers[1], j, addOffsetChecked(v, byteCount), wide)
  # 2. Copy the payload bytes in.
  if byteCount > 0:
    insertBytes(dst.buffers[2], int(dstOff),
                src.buffers[2].toOpenArray()[int(srcLo) ..< int(srcHi)])
  # 3. Insert the shifted source offsets (skipping the first, already present
  #    as the destination offset at `physical`).
  let w = if wide: 8 else: 4
  var raw = newBuffer(count * w)
  for j in 1 .. count:
    let v = readOffset(src, src.offset + start + j) - srcLo + dstOff
    writeOffset(raw, j - 1, v, wide)
  insertBytes(dst.buffers[1], (physical + 1) * w, raw.toOpenArray())
  if needsValidity:
    if src.buffers[0].len == 0:
      insertConstBits(dst.buffers[0], dst.offset + dst.length, physical,
                      count, true)
    else:
      insertBits(dst.buffers[0], dst.offset + dst.length, physical,
                 src.buffers[0].dataPtr, src.offset + start, count)
  dst.nullCount = dst.nullCount + nullsInSrc
  dst.length = dst.length + count

proc varBinaryDeleteRange(dst: var Array, start, count: int) =
  let wide = dst.dtype.kind in {dtLargeString, dtLargeBinary}
  let nullsRemoved = bitCount(dst, dst.offset + start, count)
  let physical = dst.offset + start
  let lo = readOffset(dst, physical)
  let hi = readOffset(dst, physical + count)
  let byteCount = int(hi - lo)
  # 1. Shift trailing offsets down; entries `physical+1 .. physical+count` are
  #    then dropped (their values are already correct for the survivors).
  for j in physical + 1 .. dst.offset + dst.length:
    let v = readOffset(dst, j)
    writeOffset(dst.buffers[1], j, addOffsetChecked(v, -byteCount), wide)
  # 2. Drop the payload bytes.
  if byteCount > 0:
    deleteBytes(dst.buffers[2], int(lo), byteCount)
  # 3. Drop the offset entries (keeping the one at `physical`).
  let w = if wide: 8 else: 4
  deleteBytes(dst.buffers[1], (physical + 1) * w, count * w)
  if dst.buffers[0].len > 0:
    deleteBits(dst.buffers[0], dst.offset + dst.length, physical, count)
  dst.nullCount = dst.nullCount - nullsRemoved
  dst.length = dst.length - count
