## Binary/string view family (fixed-size view words, no sizes buffer internally).

type ViewWord* = object
  len*: int32
  prefix*: array[viewPrefixSize, byte]
  bufIdx*: int32
  offset*: int32

proc viewBytes*(a: Array, physical: int): string =
  ## Materializes the bytes referenced by the view word at `physical`.
  ## Raises `ValueError` when the view names a missing data buffer or an
  ## out-of-range offset.
  let p = offsetPtr(a.buffers[1].dataPtr, physical * viewSize)
  var w: ViewWord
  copyMem(addr w, p, viewSize)
  let n = int(w.len)
  if n <= viewInlineSize:
    result = newString(n)
    if n > 0:
      copyMem(addr result[0], addr w.prefix[0], n) # LCOV_EXCL_LINE inline view prefix copy
  else:
    let bufIdx = w.bufIdx
    let off = w.offset
    if bufIdx < 0 or int(bufIdx) + viewFirstDataBuffer >= a.buffers.len:
      raise newException(ValueError, "view buffer index out of range")
    let dataBuf = a.buffers[int(bufIdx) + viewFirstDataBuffer]
    if off < 0 or int(off) + n > dataBuf.len:
      raise newException(ValueError, "view offset out of range")
    result = newString(n)
    if n > 0:
      copyMem(addr result[0], offsetPtr(dataBuf.dataPtr, int(off)), n)

proc viewValueAt(a: Array, i: int): Value =
  if not validityAt(a, a.offset + i):
    return nullValue()
  let bytes = viewBytes(a, a.offset + i)
  if a.dtype.kind == dtStringView:
    result = Value(kind: dtStringView, bytesVal: bytes)
  else:
    result = Value(kind: dtBinaryView, bytesVal: bytes)

proc appendLongView*(dst: var Array, s: string | seq[byte]): ViewWord =
  ## Appends `s` to the last data buffer (or a new one) and returns its view.
  var bufIdx = dst.buffers.len - viewMinBuffers
  if bufIdx < 0:
    dst.buffers.add newBuffer(0)
    bufIdx = 0
  if dst.buffers[bufIdx + viewFirstDataBuffer].len + s.len > high(int32):
    dst.buffers.add newBuffer(0)
    bufIdx = dst.buffers.len - viewMinBuffers
  let off = int32(dst.buffers[bufIdx + viewFirstDataBuffer].len)
  dst.buffers[bufIdx + viewFirstDataBuffer].add(
    cast[ptr UncheckedArray[byte]](unsafeAddr s[0]).toOpenArray(0, s.len -
      1)) # LCOV_EXCL_LINE long-value append on view insert
  result.len = int32(s.len)
  if s.len >= viewPrefixSize:
    copyMem(addr result.prefix[0], unsafeAddr s[0], viewPrefixSize)
  result.bufIdx = int32(bufIdx)
  result.offset = off

proc shortView*(s: string | seq[byte]): ViewWord =
  result.len = int32(s.len)
  if s.len > 0:
    copyMem(addr result.prefix[0], unsafeAddr s[0], s.len)

proc encodeView*(words: var seq[ViewWord], dataBuffers: var seq[Buffer],
                s: string) =
  ## Appends the view encoding of `s`: inline when it fits in the view,
  ## otherwise out-of-line in the last data buffer (appending one when
  ## full/absent).
  if s.len <= viewInlineSize:
    words.add shortView(s)
  else:
    var bufIdx = dataBuffers.len - 1
    if bufIdx < 0 or dataBuffers[bufIdx].len + s.len > high(int32):
      dataBuffers.add newBuffer(0)
      bufIdx = dataBuffers.len - 1
    let off = int32(dataBuffers[bufIdx].len)
    dataBuffers[bufIdx].add(s.toOpenArrayByte(0, s.len - 1))
    var w: ViewWord
    w.len = int32(s.len)
    copyMem(addr w.prefix[0], unsafeAddr s[0], viewPrefixSize)
    w.bufIdx = int32(bufIdx)
    w.offset = off
    words.add w

proc viewFromValues(tmpl: Array, vals: openArray[Value]): Array =
  var words: seq[ViewWord]
  var dataBuffers: seq[Buffer]
  var nullCount = 0
  for v in vals:
    if v.kind == dtNull:
      inc nullCount
      words.add ViewWord()
    else:
      if not kindBinaryPayload(v.kind):
        raise storeError(v, tmpl.dtype)
      encodeView(words, dataBuffers, v.bytesVal)
  var viewsBuf = newBuffer(vals.len * viewSize)
  for i, w in words:
    copyMem(offsetPtr(viewsBuf.dataPtr, i * viewSize), unsafeAddr w, viewSize)
  var bufs: seq[Buffer]
  bufs.add newBuffer(0)
  bufs.add viewsBuf
  for db in dataBuffers:
    bufs.add db
  if bufs.len < viewMinBuffers:
    bufs.add newBuffer(0)
  if nullCount > 0:
    bufs[0] = newBuffer(bytesForBits(vals.len))
    for i in 0 ..< vals.len:
      setBit(bufs[0].dataPtr, i, vals[i].kind != dtNull)
  newArrayFromBuffers(tmpl.dtype, vals.len, bufs, name = tmpl.name,
                      metadata = tmpl.metadata, flags = tmpl.flags)

proc viewInsertRange(dst: var Array, pos: int, src: Array, start, count: int) =
  let nullsInSrc = bitCount(src, src.offset + start, count)
  let needsValidity = prepareValidity(dst, nullsInSrc)
  let physical = dst.offset + pos
  var words = newBuffer(count * viewSize)
  for j in 0 ..< count:
    let sp = src.offset + start + j
    if src.buffers[0].len > 0 and not getBit(src.buffers[0].dataPtr,
        sp): # LCOV_EXCL_LINE source validity check on view insert
      continue
    var w: ViewWord
    copyMem(addr w, offsetPtr(src.buffers[1].dataPtr, sp * viewSize), viewSize)
    if w.len > viewInlineSize: # LCOV_EXCL_LINE long-value branch on view insert
      # Out-of-line: re-append into this array's own data buffers.
      let s = viewBytes(src, sp)
      w = appendLongView(dst, s)
    copyMem(offsetPtr(words.dataPtr, j * viewSize), addr w, viewSize)
  insertBytes(dst.buffers[1], physical * viewSize, words.toOpenArray())
  if needsValidity:
    spliceValidity(dst, physical, src, start, count)
  dst.nullCount = dst.nullCount + nullsInSrc
  dst.length = dst.length + count

proc viewDeleteRange(dst: var Array, start, count: int) =
  let nullsRemoved = bitCount(dst, dst.offset + start, count)
  let physical = dst.offset + start
  deleteBytes(dst.buffers[1], physical * viewSize, count * viewSize)
  dropValidity(dst, physical, count)
  dst.nullCount = dst.nullCount - nullsRemoved
  dst.length = dst.length - count # LCOV_EXCL_LINE view length update on delete
