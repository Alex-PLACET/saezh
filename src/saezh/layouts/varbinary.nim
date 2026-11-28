## `VarBinaryArray[V, O]`: string / binary with 32- or 64-bit offsets.

proc newVarBinaryArray*[V: string | seq[byte]; O: int32 | int64](
    offsets: sink Buffer, data: sink Buffer, length: int,
    validity: sink Buffer = Buffer(), nullable = true, name = "",
    metadata: openArray[(string, string)] = []): VarBinaryArray[V, O] =
  ## Adopts existing offset and data buffers without copying; `offsets` must
  ## have `length + 1` entries pointing into `data`.
  let k = when V is string:
    (if O is int64: dtLargeString else: dtString)
  else:
    (if O is int64: dtLargeBinary else: dtBinary)
  var bufs = @[validity, offsets, data]
  result.base = newArrayFromBuffers(dataType(k), length, bufs)
  if nullable:
    result.base.flags = {afNullable}
  result = withSchema(result, name, metadata, nullable)

proc buildVarBinary[V: string | seq[byte]; O: int32 | int64](
    values: openArray[Option[V]], nullable: bool, name: string,
    metadata: openArray[(string, string)]): VarBinaryArray[V, O] =
  let k = when V is string:
    (if O is int64: dtLargeString else: dtString)
  else:
    (if O is int64: dtLargeBinary else: dtBinary)
  let wide = O is int64
  var offsets = newBuffer((values.len + 1) * (if wide: 8 else: 4))
  var data = newBuffer(0)
  var validity = newBuffer((values.len + 7) shr 3)
  var nulls = 0
  var off = 0'i64
  writeOffset(offsets, 0, 0, wide)
  for i, v in values:
    if v.isSome:
      setBit(validity.dataPtr, i, true)
      let s = v.get
      when V is string:
        if s.len > 0:
          data.add(s.toOpenArrayByte(0, s.len - 1))
        off = addOffsetChecked(off, s.len)
      else:
        if s.len > 0:
          data.add(s)
        off = addOffsetChecked(off, s.len)
      if not wide and off > int64(high(int32)):
        raise newException(ValueError, "offset overflow")
    else:
      inc nulls
    writeOffset(offsets, i + 1, off, wide)
  var bufs = @[if nulls > 0: validity else: newBuffer(0), offsets, data]
  result.base = newArrayFromBuffers(dataType(k), values.len, bufs)
  if nullable:
    result.base.flags = {afNullable}
  result = withSchema(result, name, metadata, nullable)

proc newVarBinaryArray*[V: string | seq[byte]; O: int32 | int64](
    values: openArray[V], validity: openArray[bool] = [], nullable = true,
    name = "", metadata: openArray[(string, string)] = []): VarBinaryArray[V, O] =
  ## Builds from raw values; `validity[i] = false` marks a null.
  ##
  ## An empty `validity` means all valid; a length mismatch or a 32-bit offset
  ## overflow raises `ValueError`.
  checkValidity(validity, values.len)
  var opts = newSeq[Option[V]](values.len)
  for i, v in values:
    if validity.len == 0 or validity[i]:
      opts[i] = some(v)
  result = buildVarBinary[V, O](opts, nullable, name, metadata)

proc newVarBinaryArray*[V: string | seq[byte]; O: int32 | int64](
    values: openArray[Option[V]], nullable = true, name = "",
    metadata: openArray[(string, string)] = []): VarBinaryArray[V, O] =
  ## Builds from optional values; `none(V)` becomes a null slot.
  result = buildVarBinary[V, O](values, nullable, name, metadata)

proc newStringArray*(values: openArray[string], validity: openArray[bool] = [],
                     nullable = true, name = "",
                     metadata: openArray[(string, string)] = []): StringArray =
  ## Builds a 32-bit-offset UTF-8 string array (`dtString`).
  newVarBinaryArray[string, int32](values, validity, nullable, name, metadata)
proc newStringArray*(values: openArray[Option[string]], nullable = true,
                     name = "",
                     metadata: openArray[(string, string)] = []): StringArray =
  ## Builds a 32-bit-offset string array from optional values.
  newVarBinaryArray[string, int32](values, nullable, name, metadata)
proc newLargeStringArray*(values: openArray[string],
                          validity: openArray[bool] = [], nullable = true,
                          name = "",
                          metadata: openArray[(string, string)] = []): LargeStringArray =
  ## Builds a 64-bit-offset string array (`dtLargeString`).
  newVarBinaryArray[string, int64](values, validity, nullable, name, metadata)
proc newLargeStringArray*(values: openArray[Option[string]], nullable = true,
                          name = "",
                          metadata: openArray[(string, string)] = []): LargeStringArray =
  ## Builds a 64-bit-offset string array from optional values.
  newVarBinaryArray[string, int64](values, nullable, name, metadata)
proc newBinaryArray*(values: openArray[seq[byte]], validity: openArray[bool] = [],
                     nullable = true, name = "",
                     metadata: openArray[(string, string)] = []): BinaryArray =
  ## Builds a 32-bit-offset binary array (`dtBinary`).
  newVarBinaryArray[seq[byte], int32](values, validity, nullable, name, metadata)
proc newBinaryArray*(values: openArray[Option[seq[byte]]], nullable = true,
                     name = "",
                     metadata: openArray[(string, string)] = []): BinaryArray =
  ## Builds a 32-bit-offset binary array from optional values.
  newVarBinaryArray[seq[byte], int32](values, nullable, name, metadata)
proc newLargeBinaryArray*(values: openArray[seq[byte]],
                          validity: openArray[bool] = [], nullable = true,
                          name = "",
                          metadata: openArray[(string, string)] = []): LargeBinaryArray =
  ## Builds a 64-bit-offset binary array (`dtLargeBinary`).
  newVarBinaryArray[seq[byte], int64](values, validity, nullable, name, metadata)
proc newLargeBinaryArray*(values: openArray[Option[seq[byte]]], nullable = true,
                          name = "",
                          metadata: openArray[(string, string)] = []): LargeBinaryArray =
  ## Builds a 64-bit-offset binary array from optional values.
  newVarBinaryArray[seq[byte], int64](values, nullable, name, metadata)

proc readValue[V: string | seq[byte]; O: int32 | int64](
    a: VarBinaryArray[V, O], i: int): V =
  let physical = a.base.offset + i
  let lo = readOffset(a.base, physical)
  let hi = readOffset(a.base, physical + 1)
  when V is string:
    result = newString(int(hi - lo))
    if hi > lo:
      copyMem(addr result[0], offsetPtr(a.base.buffers[2].dataPtr, int(lo)),
              int(hi - lo))
  else:
    result = newSeq[byte](int(hi - lo))
    if hi > lo:
      copyMem(addr result[0], offsetPtr(a.base.buffers[2].dataPtr, int(lo)),
              int(hi - lo))

proc `[]`*[V: string | seq[byte]; O: int32 | int64](
    a: VarBinaryArray[V, O], i: int): Option[V] =
  ## Copies out element `i`; `none` for null.
  ##
  ## Raises `IndexDefect` when out of range.
  checkIndex(a.base, i)
  if isNullAt(a.base, i):
    none(V)
  else:
    some(readValue(a, i))

proc `[]`*[V: string | seq[byte]; O: int32 | int64](
    a: VarBinaryArray[V, O], i: BackwardsIndex): Option[V] =
  ## Indexes from the end.
  a[a.base.len - int(i)]

template bytesAt*[V: string | seq[byte]; O: int32 | int64](
    a: VarBinaryArray[V, O], i: int): untyped =
  ## Zero-copy `openArray[byte]` view of element `i`'s payload.
  ##
  ## Valid only while the array's data buffer is alive and unmodified.
  block:
    checkIndex(a.base, i)
    let physical = a.base.offset + i
    let lo = readOffset(a.base, physical)
    let hi = readOffset(a.base, physical + 1)
    cast[ptr UncheckedArray[byte]](a.base.buffers[2].dataPtr).toOpenArray(
      int(lo), max(int(hi) - 1, int(lo)))

iterator items*[V: string | seq[byte]; O: int32 | int64](
    a: VarBinaryArray[V, O]): Option[V] =
  ## Iterates elements as options; each item is a fresh copy.
  for i in 0 ..< a.base.len:
    yield a[i]

iterator pairs*[V: string | seq[byte]; O: int32 | int64](
    a: VarBinaryArray[V, O]): (int, Option[V]) =
  ## Iterates `(index, value)` pairs.
  for i in 0 ..< a.base.len:
    yield (i, a[i])

proc zeroNullValues*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O]) =
  ## Null slots become zero-length; data buffer shrinks accordingly.
  let wide = O is int64
  var newOffsets = newBuffer((a.base.len + 1) * (if wide: 8 else: 4))
  var data = newBuffer(0)
  writeOffset(newOffsets, 0, 0, wide)
  var off = 0'i64
  for i in 0 ..< a.base.len:
    if not isNullAt(a.base, i):
      let v = readValue(a, i)
      when V is string:
        if v.len > 0:
          data.add(v.toOpenArrayByte(0, v.len - 1))
      else:
        if v.len > 0:
          data.add(v)
      off += v.len
    writeOffset(newOffsets, i + 1, off, wide)
  a.base.buffers[1] = newOffsets
  a.base.buffers[2] = data

proc `[]=`*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O], i: int, v: Option[V]) =
  ## Replaces element `i`; raises `IndexDefect` when out of range.
  checkIndex(a.base, i)
  var tmp = buildVarBinary[V, O]([v], nullable = false, name = "", metadata = [])
  deleteRange(a.base, i, 1)
  insertRange(a.base, i, tmp.base, 0, 1)

proc `[]=`*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O], i: int, v: V) =
  ## Replaces element `i` with a non-null value.
  a[i] = some(v)

proc setNull*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O], i: int) =
  ## Marks element `i` null.
  a[i] = none(V)

proc appendVarBinary[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O], v: Option[V]) =
  ## Appends one slot in place: payload bytes, next offset, validity bit.
  ## `add` uses this so a single append does not build a temp array.
  let wide = O is int64
  prepareMutation(a.base)
  let physical = a.base.offset + a.base.len
  var off = readOffset(a.base, physical)
  # Payload first: an offset overflow must leave the array untouched.
  if v.isSome and v.get.len > 0:
    let s = v.get
    let newOff = addOffsetChecked(off, s.len)
    if not wide and newOff > int64(high(int32)):
      raise newException(ValueError, "offset overflow")
    a.base.buffers[2].setLen(max(int(off) + s.len, a.base.buffers[2].len))
    copyMem(offsetPtr(a.base.buffers[2].dataPtr, int(off)), unsafeAddr s[0],
            s.len)
    off = newOff
  if v.isNone or a.base.nullCount > 0 or a.base.buffers[0].len > 0:
    materializeValidity(a.base)
    a.base.buffers[0].setLen(max((physical + 8) shr 3, a.base.buffers[0].len))
    setBit(a.base.buffers[0].dataPtr, physical, v.isSome)
  if v.isNone:
    inc a.base.nullCount
  a.base.buffers[1].setLen(max((physical + 2) * (if wide: 8 else: 4),
                               a.base.buffers[1].len))
  writeOffset(a.base.buffers[1], physical + 1, off, wide)
  inc a.base.length

proc add*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O], v: Option[V]) =
  ## Appends one optional value (`none` appends a null).
  a.appendVarBinary(v)

proc add*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O], v: V) =
  ## Appends one non-null value.
  a.add(some(v))

proc add*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O], vals: openArray[Option[V]]) =
  ## Appends several optional values; empty input is a no-op.
  if vals.len == 0:
    return
  var tmp = buildVarBinary[V, O](vals, nullable = false, name = "", metadata = [])
  insertRange(a.base, a.base.len, tmp.base, 0, vals.len)

proc add*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O], vals: openArray[V]) =
  ## Appends several non-null values.
  var opts = newSeq[Option[V]](vals.len)
  for i, v in vals:
    opts[i] = some(v)
  a.add(opts)

proc insert*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O], v: Option[V], i: int) =
  ## Inserts one optional value before index `i`.
  var tmp = buildVarBinary[V, O]([v], nullable = false, name = "", metadata = [])
  insertRange(a.base, i, tmp.base, 0, 1)

proc insert*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O], v: V, i: int) =
  ## Inserts one non-null value before index `i`.
  a.insert(some(v), i)

proc insert*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O], vals: openArray[Option[V]], i: int) =
  ## Inserts several optional values before index `i`; empty input is a no-op.
  if vals.len == 0:
    return
  var tmp = buildVarBinary[V, O](vals, nullable = false, name = "", metadata = [])
  insertRange(a.base, i, tmp.base, 0, vals.len)

proc insert*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O], vals: openArray[V], i: int) =
  ## Inserts several non-null values before index `i`.
  var opts = newSeq[Option[V]](vals.len)
  for j, v in vals:
    opts[j] = some(v)
  a.insert(opts, i)

proc delete*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O], i: int) =
  ## Removes element `i`; raises `IndexDefect` when out of range.
  checkIndex(a.base, i)
  deleteRange(a.base, i, 1)

proc delete*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O], s: Slice[int]) =
  ## Removes the inclusive slice `s`; raises `IndexDefect` when out of bounds.
  if s.b >= a.base.len or s.a < 0:
    raise newException(IndexDefect,
      "index " & $s.b & " not in 0 ..< " & $a.base.len)
  let count = s.b - s.a + 1
  if count > 0:
    deleteRange(a.base, s.a, count)

proc setLen*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O], n: int, fill: Option[V] = none(V)) =
  ## Resizes to `n`, growing with `fill` (null by default).
  ##
  ## Raises `ValueError` for a negative length.
  if n < 0:
    raise newException(ValueError, "negative length")
  if n < a.base.len:
    deleteRange(a.base, n, a.base.len - n)
  elif n > a.base.len:
    var vals = newSeq[Option[V]](n - a.base.len)
    for i in 0 ..< vals.len:
      vals[i] = fill
    a.add(vals)

proc pop*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O]): Option[V] =
  ## Removes and returns the last element; raises `IndexDefect` when empty.
  if a.base.len == 0:
    raise newException(IndexDefect, "pop from empty array")
  result = a[a.base.len - 1]
  deleteRange(a.base, a.base.len - 1, 1)

proc `[]`*[V: string | seq[byte]; O: int32 | int64](
    a: VarBinaryArray[V, O], s: HSlice[int, int]): VarBinaryArray[V, O] =
  ## Zero-copy slice of the array.
  result.base = a.base[s.a .. s.b]
