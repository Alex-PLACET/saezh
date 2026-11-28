## Null, bool and fixed-width families (included from ops.nim).

proc fixedIsPrimitive(dt: DataType): bool =
  dt.kind.isPrimitiveKind

proc newNullFromValues(tmpl: Array, vals: openArray[Value]): Array =
  result = newEmptyArray(tmpl.dtype)
  result.name = tmpl.name
  result.metadata = tmpl.metadata
  result.flags = tmpl.flags
  result.length = vals.len
  result.nullCount = vals.len

proc insertNullRange(dst: var Array, pos: int, src: Array, start, count: int) =
  dst.nullCount = dst.nullCount + count
  dst.length = dst.length + count

proc deleteNullRange(dst: var Array, start, count: int) =
  dst.nullCount = dst.nullCount - count
  dst.length = dst.length - count

proc fixedFromValues(tmpl: Array, vals: openArray[Value]): Array =
  let k = tmpl.dtype.kind
  var bufs: seq[Buffer]
  var nullCount = 0
  if k == dtBool:
    bufs = @[newBuffer(0), newBuffer((vals.len + 7) shr 3)]
  else:
    bufs = @[newBuffer(0), newBuffer(vals.len * byteWidth(tmpl.dtype))]
  for i, v in vals:
    if v.kind == dtNull:
      inc nullCount
    else:
      if not payloadCompatible(k, v):
        raise newException(ValueError,
          "cannot store " & $v.kind & " value in " & format(tmpl.dtype) & " array")
      writeFixedPayload(bufs[1], i, tmpl.dtype, v)
  if nullCount > 0:
    bufs[0] = newBuffer((vals.len + 7) shr 3)
    for i in 0 ..< vals.len:
      setBit(bufs[0].dataPtr, i, vals[i].kind != dtNull)
  result = newArrayFromBuffers(tmpl.dtype, vals.len, bufs)
  result.name = tmpl.name
  result.metadata = tmpl.metadata
  result.flags = tmpl.flags

proc fixedInsertRange(dst: var Array, pos: int, src: Array, start, count: int) =
  let k = dst.dtype.kind
  let nullsInSrc = bitCount(src, src.offset + start, count)
  let needsValidity = nullsInSrc > 0 or dst.nullCount > 0 or
    dst.buffers[0].len > 0
  if needsValidity:
    materializeValidity(dst)
  if needsValidity:
    if src.buffers[0].len == 0:
      insertConstBits(dst.buffers[0], dst.offset + dst.length,
                      dst.offset + pos, count, true)
    else:
      insertBits(dst.buffers[0], dst.offset + dst.length, dst.offset + pos,
                 src.buffers[0].dataPtr, src.offset + start, count)
  if k == dtBool:
    let physical = dst.offset + pos
    insertBits(dst.buffers[1], dst.offset + dst.length, physical,
               src.buffers[1].dataPtr, src.offset + start, count)
  else:
    let w = byteWidth(dst.dtype)
    let physical = dst.offset + pos
    insertBytes(dst.buffers[1], physical * w,
                src.buffers[1].toOpenArray()[((src.offset + start) * w) ..
                  ((src.offset + start + count) * w - 1)])
  dst.nullCount = dst.nullCount + nullsInSrc
  dst.length = dst.length + count

proc fixedDeleteRange(dst: var Array, start, count: int) =
  let k = dst.dtype.kind
  let nullsRemoved = bitCount(dst, dst.offset + start, count)
  if k == dtBool:
    let physical = dst.offset + start
    if dst.buffers[0].len > 0:
      deleteBits(dst.buffers[0], dst.offset + dst.length, physical, count)
    deleteBits(dst.buffers[1], dst.offset + dst.length, physical, count)
  else:
    let w = byteWidth(dst.dtype)
    let physical = dst.offset + start
    if dst.buffers[0].len > 0:
      deleteBits(dst.buffers[0], dst.offset + dst.length, physical, count)
    deleteBytes(dst.buffers[1], physical * w, count * w)
  dst.nullCount = dst.nullCount - nullsRemoved
  dst.length = dst.length - count
