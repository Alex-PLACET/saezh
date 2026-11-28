## `VarBinaryViewArray[V]`: string / binary views.

proc newVarBinaryViewArray*[V: string | seq[byte]](
    views: sink Buffer, dataBuffers: sink seq[Buffer], length: int,
    validity: sink Buffer = Buffer(), nullable = true, name = "",
    metadata: openArray[(string, string)] = []): VarBinaryViewArray[V] =
  ## Adopts an existing 16-byte-per-element view buffer plus its data buffers
  ## without copying.
  var bufs: seq[Buffer] = @[validity, views]
  for db in dataBuffers:
    bufs.add db
  if bufs.len < viewMinBuffers:
    bufs.add newBuffer(0)
  result.base = newArrayFromBuffers(dataType(viewKind(V)), length, bufs)
  result = withSchema(result, name, metadata, nullable)

proc buildViews[V: string | seq[byte]](values: openArray[Option[V]],
                                       nullable: bool, name: string,
                                       metadata: openArray[(string, string)]):
    VarBinaryViewArray[V] =
  var words: seq[ViewWord]
  var dataBuffers: seq[Buffer]
  var validity = newBuffer(bytesForBits(values.len))
  var nulls = 0
  for i, v in values:
    if v.isSome:
      setBit(validity.dataPtr, i, true)
      when V is string:
        encodeView(words, dataBuffers, v.get)
      else:
        var s = newString(v.get.len)
        if v.get.len > 0:
          copyMem(addr s[0], unsafeAddr v.get[0], v.get.len)
        encodeView(words, dataBuffers, s)
    else:
      inc nulls
      words.add ViewWord()
  var viewsBuf = newBuffer(values.len * viewSize)
  for i, w in words:
    copyMem(offsetPtr(viewsBuf.dataPtr, i * 16), unsafeAddr w, 16)
  var bufs: seq[Buffer]
  bufs.add(if nulls > 0: validity else: newBuffer(0))
  bufs.add viewsBuf
  for db in dataBuffers:
    bufs.add db
  if bufs.len < viewMinBuffers:
    bufs.add newBuffer(0)
  result.base = newArrayFromBuffers(dataType(viewKind(V)), values.len, bufs)
  result = withSchema(result, name, metadata, nullable)

proc newVarBinaryViewArray*[V: string | seq[byte]](values: openArray[V],
    validity: openArray[bool] = [], nullable = true, name = "",
    metadata: openArray[(string, string)] = []): VarBinaryViewArray[V] =
  ## Builds from raw values, inlining short payloads and buffering long ones.
  ##
  ## An empty `validity` means all valid; a length mismatch raises `ValueError`.
  checkValidity(validity, values.len)
  result = buildViews[V](asOptions(values, validity), nullable, name, metadata)

proc newVarBinaryViewArray*[V: string | seq[byte]](
    values: openArray[Option[V]], nullable = true, name = "",
    metadata: openArray[(string, string)] = []): VarBinaryViewArray[V] =
  ## Builds from optional values; `none(V)` becomes a null slot.
  result = buildViews[V](values, nullable, name, metadata)

proc newStringViewArray*(values: openArray[string],
                         validity: openArray[bool] = [], nullable = true,
                         name = "",
                         metadata: openArray[(string, string)] = []): StringViewArray =
  ## Builds a UTF-8 string view array (`dtStringView`).
  newVarBinaryViewArray[string](values, validity, nullable, name, metadata)
proc newStringViewArray*(values: openArray[Option[string]], nullable = true,
                         name = "",
                         metadata: openArray[(string, string)] = []): StringViewArray =
  ## Builds a string view array from optional values.
  newVarBinaryViewArray[string](values, nullable, name, metadata)
proc newBinaryViewArray*(values: openArray[seq[byte]],
                         validity: openArray[bool] = [], nullable = true,
                         name = "",
                         metadata: openArray[(string, string)] = []): BinaryViewArray =
  ## Builds a binary view array (`dtBinaryView`).
  newVarBinaryViewArray[seq[byte]](values, validity, nullable, name, metadata)
proc newBinaryViewArray*(values: openArray[Option[seq[byte]]], nullable = true,
                         name = "",
                         metadata: openArray[(string, string)] = []): BinaryViewArray =
  ## Builds a binary view array from optional values.
  newVarBinaryViewArray[seq[byte]](values, nullable, name, metadata)

proc readViewValue[V: string | seq[byte]](a: VarBinaryViewArray[V], i: int): V =
  let s = viewBytes(a.base, a.base.offset + i) # LCOV_EXCL_LINE executed; gcov credits it only with -g2 debug info
  when V is string:
    result = s
  else:
    result = newSeq[byte](s.len)
    if s.len > 0:
      copyMem(addr result[0], unsafeAddr s[0],
          s.len) # LCOV_EXCL_LINE inline short-string copy

proc `[]`*[V: string | seq[byte]](a: VarBinaryViewArray[V], i: int): Option[V] =
  ## Copies out element `i`; `none` for null.
  ##
  ## Raises `IndexDefect` when out of range.
  checkIndex(a.base, i)
  if isNullAt(a.base, i):
    none(V)
  else:
    some(readViewValue(a, i)) # LCOV_EXCL_LINE Option view element read

template bytesAt*[V: string | seq[byte]](a: VarBinaryViewArray[V],
                                         i: int): untyped =
  ## Zero-copy `openArray[byte]` view into the backing data buffer.
  ##
  ## Valid only while the array and its buffers stay alive and unmodified.
  block:
    checkIndex(a.base, i)
    let s = viewBytes(a.base, a.base.offset + i)
    cast[ptr UncheckedArray[byte]](unsafeAddr s[0]).toOpenArray(0, max(s.len - 1, 0))

iterator items*[V: string | seq[byte]](a: VarBinaryViewArray[V]): Option[V] =
  ## Iterates elements as options; each item is a fresh copy.
  for i in 0 ..< a.base.len:
    yield a[i]

iterator pairs*[V: string | seq[byte]](a: VarBinaryViewArray[V]): (int, Option[V]) =
  ## Iterates `(index, value)` pairs.
  for i in 0 ..< a.base.len:
    yield (i, a[i])

proc zeroNullValues*[V: string | seq[byte]](a: var VarBinaryViewArray[V]) =
  ## Clears the view word of every null slot so no stale pointers or lengths
  ## remain in the encoded buffer.
  for i in 0 ..< a.base.len:
    if isNullAt(a.base, i):
      var w = ViewWord()
      copyMem(offsetPtr(a.base.buffers[1].dataPtr,
                      (a.base.offset + i) * viewSize), addr w, viewSize)

proc `[]=`*[V: string | seq[byte]](a: var VarBinaryViewArray[V], i: int,
                                   v: Option[V]) =
  ## Replaces element `i` in place: a new view word (a long value's bytes are
  ## appended to the last data buffer). Raises `IndexDefect` when out of range.
  checkIndex(a.base, i)
  var w: ViewWord
  if v.isSome:
    w = if v.get.len <= viewInlineSize: shortView(v.get)
        else: appendLongView(a.base, v.get)
  writeValidity(a.base, i, v.isSome)
  a.base.buffers[1].ensureOwned()
  copyMem(offsetPtr(a.base.buffers[1].dataPtr, (a.base.offset + i) * viewSize),
          addr w, viewSize)

proc `[]=`*[V: string | seq[byte]](a: var VarBinaryViewArray[V], i: int, v: V) =
  ## Replaces element `i` with a non-null value.
  a[i] = some(v)

proc setNull*[V: string | seq[byte]](a: var VarBinaryViewArray[V], i: int) =
  ## Marks element `i` null.
  a[i] = none(V)

proc appendView[V: string | seq[byte]](a: var VarBinaryViewArray[V], v: V,
                                        valid: bool) =
  ## Appends one slot in place: view word (inline, or long bytes into the last
  ## data buffer), validity bit, length bump. No temp array, no copy of `v`;
  ## each buffer write copies foreign storage first.
  let physical = a.base.offset + a.base.len
  var w: ViewWord
  if valid:
    w = if v.len <= viewInlineSize: shortView(v) else: appendLongView(a.base, v)
  appendValidity(a.base, valid)
  a.base.buffers[1].setLen(max((physical + 1) * viewSize, a.base.buffers[1].len))
  copyMem(offsetPtr(a.base.buffers[1].dataPtr, physical * viewSize), addr w,
          viewSize)
  inc a.base.length

proc add*[V: string | seq[byte]](a: var VarBinaryViewArray[V], v: Option[V]) =
  ## Appends one optional value (`none` appends a null).
  if v.isSome: a.appendView(v.get, true)
  else: a.appendView(default(V), false)

proc add*[V: string | seq[byte]](a: var VarBinaryViewArray[V], v: V) =
  ## Appends one non-null value.
  a.appendView(v, true)

proc add*[V: string | seq[byte]](a: var VarBinaryViewArray[V],
                                 vals: openArray[Option[V]]) =
  ## Appends several optional values; empty input is a no-op.
  for v in vals:
    a.add(v)

proc add*[V: string | seq[byte]](a: var VarBinaryViewArray[V],
                                 vals: openArray[V]) =
  ## Appends several non-null values.
  for v in vals:
    a.appendView(v, true)

proc insert*[V: string | seq[byte]](a: var VarBinaryViewArray[V],
                                    v: Option[V], i: int) =
  ## Inserts one optional value before index `i`.
  var tmp = buildViews[V]([v], nullable = false, name = "", metadata = [])
  insertRange(a.base, i, tmp.base, 0, 1)

proc insert*[V: string | seq[byte]](a: var VarBinaryViewArray[V], v: V, i: int) =
  ## Inserts one non-null value before index `i`.
  a.insert(some(v), i)

proc insert*[V: string | seq[byte]](a: var VarBinaryViewArray[V],
                                    vals: openArray[Option[V]], i: int) =
  ## Inserts several optional values before index `i`; empty input is a no-op.
  if vals.len == 0:
    return
  var tmp = buildViews[V](vals, nullable = false, name = "", metadata = [])
  insertRange(a.base, i, tmp.base, 0, vals.len)

proc insert*[V: string | seq[byte]](a: var VarBinaryViewArray[V],
                                    vals: openArray[V], i: int) =
  ## Inserts several non-null values before index `i`.
  a.insert(asOptions(vals), i)

proc setLen*[V: string | seq[byte]](a: var VarBinaryViewArray[V], n: int,
                                    fill: Option[V] = none(V)) =
  ## Resizes to `n`, growing with `fill` (null by default).
  ##
  ## Raises `ValueError` for a negative length.
  resizeWith(a, n, fill)

proc pop*[V: string | seq[byte]](a: var VarBinaryViewArray[V]): Option[V] =
  ## Removes and returns the last element; raises `IndexDefect` when empty.
  if a.base.len == 0:
    raise newException(IndexDefect, "pop from empty array")
  result = a[a.base.len - 1]
  deleteRange(a.base, a.base.len - 1, 1)

proc `[]`*[V: string | seq[byte]](a: VarBinaryViewArray[V],
                                  s: HSlice[int, int]): VarBinaryViewArray[V] =
  ## Zero-copy slice of the array.
  result.base = a.base[s.a .. s.b]
