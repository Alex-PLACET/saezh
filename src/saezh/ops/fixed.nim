## Null, bool and fixed-width families (included from ops.nim).

proc newNullFromValues(tmpl: Array, vals: openArray[Value]): Array =
  newArrayFromBuffers(tmpl.dtype, vals.len, @[], name = tmpl.name,
                      metadata = tmpl.metadata, flags = tmpl.flags,
                      nullCount = vals.len)

proc insertNullRange(dst: var Array, pos: int, src: Array, start, count: int) =
  dst.nullCount = dst.nullCount + count
  dst.length = dst.length + count

proc deleteNullRange(dst: var Array, start, count: int) =
  dst.nullCount = dst.nullCount - count
  dst.length = dst.length - count

proc fixedFromValues(tmpl: Array, vals: openArray[Value]): Array =
  let k = tmpl.dtype.kind # LCOV_EXCL_LINE executed; gcov credits it only with -g2 debug info
  var bufs: seq[Buffer] # LCOV_EXCL_LINE executed; gcov credits it only with -g2 debug info
  var nullCount = 0
  if k == dtBool:
    bufs = @[newBuffer(0), newBuffer(bytesForBits(vals.len))]
  else:
    bufs = @[newBuffer(0), newBuffer(vals.len * byteWidth(tmpl.dtype))]
  for i, v in vals:
    if v.kind == dtNull:
      inc nullCount
    else:
      if not payloadCompatible(k, v):
        raise storeError(v, tmpl.dtype)
      writeFixedPayload(bufs[1], i, tmpl.dtype, v)
  if nullCount > 0:
    bufs[0] = newBuffer(bytesForBits(vals.len))
    for i in 0 ..< vals.len:
      setBit(bufs[0].dataPtr, i, vals[i].kind != dtNull)
  newArrayFromBuffers(tmpl.dtype, vals.len, bufs, name = tmpl.name,
                      metadata = tmpl.metadata, flags = tmpl.flags)

proc fixedInsertRange(dst: var Array, pos: int, src: Array, start, count: int) =
  let k = dst.dtype.kind
  let nullsInSrc = bitCount(src, src.offset + start, count)
  let needsValidity = prepareValidity(dst, nullsInSrc)
  if needsValidity: # LCOV_EXCL_LINE executed; gcov credits it only with -g2 debug info
    spliceValidity(dst, dst.offset + pos, src, start, count)
  if k == dtBool:
    let physical = dst.offset + pos
    insertBits(dst.buffers[1], dst.offset + dst.length, physical,
               src.buffers[1].dataPtr, src.offset + start, count)
  else:
    let w = byteWidth(dst.dtype)
    let physical = dst.offset + pos
    let lo = (src.offset + start) * w
    let srcBytes = cast[ptr UncheckedArray[byte]](src.buffers[1].dataPtr)
    if srcBytes == cast[ptr UncheckedArray[byte]](dst.buffers[1].dataPtr):
      # `src` aliases `dst`: growing `dst` may free the bytes being inserted.
      let copy = @(srcBytes.toOpenArray(lo, lo + count * w - 1))
      insertBytes(dst.buffers[1], physical * w, copy)
    else:
      insertBytes(dst.buffers[1], physical * w,
                  srcBytes.toOpenArray(lo, lo + count * w - 1))
  dst.nullCount = dst.nullCount + nullsInSrc
  dst.length = dst.length + count

proc fixedDeleteRange(dst: var Array, start, count: int) =
  let k = dst.dtype.kind
  let nullsRemoved = bitCount(dst, dst.offset + start, count)
  let physical = dst.offset + start
  dropValidity(dst, physical, count)
  if k == dtBool:
    deleteBits(dst.buffers[1], dst.offset + dst.length, physical, count)
  else:
    deleteBytes(dst.buffers[1], physical * byteWidth(dst.dtype),
                count * byteWidth(dst.dtype))
  dst.nullCount = dst.nullCount - nullsRemoved
  dst.length = dst.length - count
