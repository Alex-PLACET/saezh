## Dictionary-encoded arrays (index kind + dictionary values).

proc keyWidth*(k: DataTypeKind): int =
  ## Byte width of a dictionary index kind; 8 for anything not 1/2/4 bytes.
  case k
  of dtInt8, dtUInt8: 1
  of dtInt16, dtUInt16: 2
  of dtInt32, dtUInt32: 4
  else: 8

proc readFixedKey*(a: Array, i: int): int =
  ## Reads the validated index key at logical `i`; returns -1 for a null slot.
  ## Raises `ValueError` for a non-index dtype or a uint64 key exceeding `int`.
  let physical = a.offset + i
  if a.buffers[0].len > 0 and not getBit(a.buffers[0].dataPtr, physical):
    return -1
  let buf = a.buffers[1]
  case a.dtype.kind
  of dtInt8: int(load[int8](buf, physical))
  of dtUInt8: int(load[uint8](buf, physical))
  of dtInt16: int(load[int16](buf, physical))
  of dtUInt16: int(load[uint16](buf, physical))
  of dtInt32: int(load[int32](buf, physical))
  of dtUInt32: int(load[uint32](buf, physical))
  of dtInt64: int(load[int64](buf, physical))
  of dtUInt64:
    let u = load[uint64](buf, physical)
    if u > uint64(high(int)): raise newException(ValueError, "dictionary key overflow")
    int(u)
  else:
    raise newException(ValueError, "not a dictionary index kind")

proc writeKeyToBuf*(buf: var Buffer, kind: DataTypeKind, physical: int, key: int) =
  ## Stores `key` as an index of `kind`; raises `ValueError("dictionary key
  ## overflow")` when it does not fit the index width, or for a non-index kind.
  case kind
  of dtInt8:
    if key < int(low(int8)) or key > int(high(int8)):
      raise newException(ValueError, "dictionary key overflow")
    store(buf, physical, int8(key))
  of dtUInt8:
    if key < 0 or key > int(high(uint8)):
      raise newException(ValueError, "dictionary key overflow")
    store(buf, physical, uint8(key))
  of dtInt16:
    if key < int(low(int16)) or key > int(high(int16)):
      raise newException(ValueError, "dictionary key overflow")
    store(buf, physical, int16(key))
  of dtUInt16:
    if key < 0 or key > int(high(uint16)):
      raise newException(ValueError, "dictionary key overflow")
    store(buf, physical, uint16(key))
  of dtInt32:
    if key < int(low(int32)) or key > int(high(int32)):
      raise newException(ValueError, "dictionary key overflow")
    store(buf, physical, int32(key))
  of dtUInt32:
    if key < 0 or key > int(high(uint32)):
      raise newException(ValueError, "dictionary key overflow")
    store(buf, physical, uint32(key))
  of dtInt64:
    store(buf, physical, int64(key))
  of dtUInt64:
    if key < 0: raise newException(ValueError, "dictionary key overflow")
    store(buf, physical, uint64(key))
  else:
    raise newException(ValueError, "not a dictionary index kind")

proc dictionaryFromValues*(tmpl: Array, vals: openArray[Value]): Array =
  ## Encodes `vals` against `tmpl`'s dictionary type, interning values in
  ## first-seen order; nulls get a null valid bit and no key. Not type-checked:
  ## incompatible payloads surface from the per-value coercion below.
  var dictVals: seq[Value]
  var keys: seq[int] = newSeq[int](vals.len)
  var validBits: seq[bool] = newSeq[bool](vals.len)
  for i, v in vals:
    if v.kind == dtNull:
      continue
    var found = -1
    for d, existing in dictVals:
      if existing == v:
        found = d
        break
    if found < 0:
      dictVals.add v
      found = dictVals.len - 1
    keys[i] = found
    validBits[i] = true
  var dict = fromValues(tmpl.dict[0], dictVals)
  var keyBuf = newBuffer(vals.len * keyWidth(tmpl.dtype.kind))
  var nulls = 0
  for i, ok in validBits:
    if not ok:
      inc nulls
  var validBuf = newBuffer(0)
  if nulls > 0:
    validBuf = newBuffer((vals.len + 7) shr 3)
    for i, ok in validBits:
      if ok:
        setBit(validBuf.dataPtr, i, true)
  result = newArrayFromBuffers(tmpl.dtype, vals.len, @[validBuf, keyBuf], @[],
                               some(dict))
  for i, k in keys:
    writeKeyToBuf(result.buffers[1], result.dtype.kind, i, k)
  result.name = tmpl.name
  result.metadata = tmpl.metadata
  result.flags = tmpl.flags

proc dictionaryInsertRange*(dst: var Array, pos: int, src: Array, start,
                            count: int) =
  ## Splices source keys into `dst`, remapping them onto its dictionary:
  ## existing entries are matched by value and new values are appended first.
  ## Keys are re-encoded, so the shared dictionary stays consistent.
  let physical = dst.offset + pos
  var dict = dst.dict[0]
  let nullsInSrc = bitCount(src, src.offset + start, count)
  let needsValidity = nullsInSrc > 0 or dst.nullCount > 0 or
    dst.buffers[0].len > 0
  if needsValidity:
    materializeValidity(dst)
  let w = keyWidth(dst.dtype.kind)
  var tempKeys = newBuffer(count * w)
  var tempNulls = 0
  for j in 0 ..< count:
    let sp = src.offset + start + j
    if src.buffers[0].len > 0 and not getBit(src.buffers[0].dataPtr, sp):
      inc tempNulls
  for j in 0 ..< count:
    let sp = src.offset + start + j
    if src.buffers[0].len > 0 and not getBit(src.buffers[0].dataPtr, sp):
      continue
    let value = valueAt(src, start + j)
    var found = -1
    for d in 0 ..< dict.len:
      if valueAt(dict, d) == value:
        found = d
        break
    if found < 0:
      let tmp = fromValues(dict, [value])
      insertRange(dict, dict.len, tmp, 0, 1)
      found = dict.len - 1
    writeKeyToBuf(tempKeys, dst.dtype.kind, j, found)
  insertBytes(dst.buffers[1], physical * w, tempKeys.toOpenArray())
  if needsValidity:
    if src.buffers[0].len == 0:
      insertConstBits(dst.buffers[0], dst.offset + dst.length, physical, count,
                      true)
    else:
      insertBits(dst.buffers[0], dst.offset + dst.length, physical,
                 src.buffers[0].dataPtr, src.offset + start, count)
  dst.dict[0] = dict
  dst.nullCount = dst.nullCount + nullsInSrc
  dst.length = dst.length + count

proc compactDictionary*(a: var Array) =
  ## Drops unreferenced dictionary entries and remaps keys in place.
  if a.dict.len == 0:
    return
  var used: seq[bool] = newSeq[bool](a.dict[0].len)
  var hasNullKey = false
  for i in 0 ..< a.len:
    let physical = a.offset + i
    if a.buffers[0].len > 0 and not getBit(a.buffers[0].dataPtr, physical):
      hasNullKey = true
      continue
    let k = readFixedKey(a, i)
    if k < 0 or k >= a.dict[0].len:
      raise newException(ValueError, "dictionary key out of range")
    used[k] = true
  var remap = newSeq[int](a.dict[0].len)
  for i in 0 ..< remap.len:
    remap[i] = -1
  var kept: seq[Value]
  for i, u in used:
    if u:
      remap[i] = kept.len
      kept.add valueAt(a.dict[0], i)
  var newDict = fromValues(a.dict[0], kept)
  for i in 0 ..< a.len:
    let physical = a.offset + i
    if a.buffers[0].len > 0 and not getBit(a.buffers[0].dataPtr, physical):
      continue
    let k = readFixedKey(a, i)
    writeKeyToBuf(a.buffers[1], a.dtype.kind, physical, remap[k])
  a.dict[0] = newDict

proc dictionaryDeleteRange*(dst: var Array, start, count: int) =
  ## Drops the key range and then compacts the dictionary, so unreferenced
  ## entries do not leak after deletes.
  let physical = dst.offset + start
  let nullsRemoved = bitCount(dst, dst.offset + start, count)
  let w = keyWidth(dst.dtype.kind)
  deleteBytes(dst.buffers[1], physical * w, count * w)
  if dst.buffers[0].len > 0:
    deleteBits(dst.buffers[0], dst.offset + dst.length, physical, count)
  dst.nullCount = dst.nullCount - nullsRemoved
  dst.length = dst.length - count
  compactDictionary(dst)
