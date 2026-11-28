## Binary/string view family (16-byte views, no sizes buffer internally).

type ViewWord* = object
  len*: int32
  prefix*: array[4, byte]
  bufIdx*: int32
  offset*: int32

proc viewBytes*(a: Array, physical: int): string =
  ## Materializes the bytes referenced by the 16-byte view word at `physical`.
  ## Raises `ValueError` when the view names a missing data buffer or an
  ## out-of-range offset.
  let p = offsetPtr(a.buffers[1].dataPtr, physical * 16)
  var w: ViewWord
  copyMem(addr w, p, 16)
  let n = int(w.len)
  if n <= 12:
    result = newString(n)
    if n > 0:
      copyMem(addr result[0], addr w.prefix[0], n)
  else:
    let bufIdx = w.bufIdx
    let off = w.offset
    if bufIdx < 0 or int(bufIdx) + 2 >= a.buffers.len:
      raise newException(ValueError, "view buffer index out of range")
    let dataBuf = a.buffers[int(bufIdx) + 2]
    if off < 0 or int(off) + n > dataBuf.len:
      raise newException(ValueError, "view offset out of range")
    result = newString(n)
    if n > 0:
      copyMem(addr result[0], offsetPtr(dataBuf.dataPtr, int(off)), n)

proc viewIsNull(a: Array, i: int): bool =
  not validityAt(a, a.offset + i)

proc viewValueAt(a: Array, i: int): Value =
  if not validityAt(a, a.offset + i):
    return nullValue()
  let bytes = viewBytes(a, a.offset + i)
  if a.dtype.kind == dtStringView:
    result = Value(kind: dtStringView, bytesVal: bytes)
  else:
    result = Value(kind: dtBinaryView, bytesVal: bytes)

proc appendLongView(dst: var Array, s: string): ViewWord =
  ## Appends `s` to the last data buffer (or a new one) and returns its view.
  var bufIdx = dst.buffers.len - 3
  if bufIdx < 0:
    dst.buffers.add newBuffer(0)
    bufIdx = 0
  if dst.buffers[bufIdx + 2].len + s.len > high(int32):
    dst.buffers.add newBuffer(0)
    bufIdx = dst.buffers.len - 3
  let off = int32(dst.buffers[bufIdx + 2].len)
  dst.buffers[bufIdx + 2].add(s.toOpenArrayByte(0, s.len - 1))
  result.len = int32(s.len)
  if s.len >= 4:
    copyMem(addr result.prefix[0], unsafeAddr s[0], 4)
  result.bufIdx = int32(bufIdx)
  result.offset = off

proc shortView(s: string): ViewWord =
  result.len = int32(s.len)
  if s.len > 0:
    copyMem(addr result.prefix[0], unsafeAddr s[0], s.len)

proc encodeView*(words: var seq[ViewWord], dataBuffers: var seq[Buffer],
                s: string) =
  ## Appends the view encoding of `s`: inline when `<= 12` bytes, otherwise
  ## out-of-line in the last data buffer (appending one when full/absent).
  if s.len <= 12:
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
    copyMem(addr w.prefix[0], unsafeAddr s[0], 4)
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
        raise newException(ValueError,
          "cannot store " & $v.kind & " value in " & format(tmpl.dtype) & " array")
      encodeView(words, dataBuffers, v.bytesVal)
  var viewsBuf = newBuffer(vals.len * 16)
  for i, w in words:
    copyMem(offsetPtr(viewsBuf.dataPtr, i * 16), unsafeAddr w, 16)
  var bufs: seq[Buffer]
  bufs.add newBuffer(0)
  bufs.add viewsBuf
  for db in dataBuffers:
    bufs.add db
  if bufs.len < 3:
    bufs.add newBuffer(0)
  if nullCount > 0:
    bufs[0] = newBuffer((vals.len + 7) shr 3)
    for i in 0 ..< vals.len:
      setBit(bufs[0].dataPtr, i, vals[i].kind != dtNull)
  result = newArrayFromBuffers(tmpl.dtype, vals.len, bufs)
  result.name = tmpl.name
  result.metadata = tmpl.metadata
  result.flags = tmpl.flags

proc viewInsertRange(dst: var Array, pos: int, src: Array, start, count: int) =
  let nullsInSrc = bitCount(src, src.offset + start, count)
  let needsValidity = nullsInSrc > 0 or dst.nullCount > 0 or
    dst.buffers[0].len > 0
  if needsValidity:
    materializeValidity(dst)
  let physical = dst.offset + pos
  var words = newBuffer(count * 16)
  for j in 0 ..< count:
    let sp = src.offset + start + j
    if src.buffers[0].len > 0 and not getBit(src.buffers[0].dataPtr, sp):
      continue
    var w: ViewWord
    copyMem(addr w, offsetPtr(src.buffers[1].dataPtr, sp * 16), 16)
    if w.len > 12:
      # Out-of-line: re-append into this array's own data buffers.
      let s = viewBytes(src, sp)
      w = appendLongView(dst, s)
    copyMem(offsetPtr(words.dataPtr, j * 16), addr w, 16)
  insertBytes(dst.buffers[1], physical * 16, words.toOpenArray())
  if needsValidity:
    if src.buffers[0].len == 0:
      insertConstBits(dst.buffers[0], dst.offset + dst.length, physical,
                      count, true)
    else:
      insertBits(dst.buffers[0], dst.offset + dst.length, physical,
                 src.buffers[0].dataPtr, src.offset + start, count)
  dst.nullCount = dst.nullCount + nullsInSrc
  dst.length = dst.length + count

proc viewDeleteRange(dst: var Array, start, count: int) =
  let nullsRemoved = bitCount(dst, dst.offset + start, count)
  let physical = dst.offset + start
  deleteBytes(dst.buffers[1], physical * 16, count * 16)
  if dst.buffers[0].len > 0:
    deleteBits(dst.buffers[0], dst.offset + dst.length, physical, count)
  dst.nullCount = dst.nullCount - nullsRemoved
  dst.length = dst.length - count
