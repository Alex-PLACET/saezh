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
  let s = viewBytes(a.base, a.base.offset + i)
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
  ## Replaces element `i`; raises `IndexDefect` when out of range.
  checkIndex(a.base, i)
  var tmp = buildViews[V]([v], nullable = false, name = "", metadata = [])
  deleteRange(a.base, i, 1)
  insertRange(a.base, i, tmp.base, 0, 1)

proc `[]=`*[V: string | seq[byte]](a: var VarBinaryViewArray[V], i: int, v: V) =
  ## Replaces element `i` with a non-null value.
  a[i] = some(v)

proc setNull*[V: string | seq[byte]](a: var VarBinaryViewArray[V], i: int) =
  ## Marks element `i` null.
  a[i] = none(V)

proc add*[V: string | seq[byte]](a: var VarBinaryViewArray[V], v: Option[V]) =
  ## Appends one optional value (`none` appends a null).
  var tmp = buildViews[V]([v], nullable = false, name = "", metadata = [])
  insertRange(a.base, a.base.len, tmp.base, 0, 1)

proc add*[V: string | seq[byte]](a: var VarBinaryViewArray[V], v: V) =
  ## Appends one non-null value.
  a.add(some(v))

proc add*[V: string | seq[byte]](a: var VarBinaryViewArray[V],
                                 vals: openArray[Option[V]]) =
  ## Appends several optional values; empty input is a no-op.
  if vals.len == 0:
    return
  var tmp = buildViews[V](vals, nullable = false, name = "", metadata = [])
  insertRange(a.base, a.base.len, tmp.base, 0, vals.len)

proc add*[V: string | seq[byte]](a: var VarBinaryViewArray[V],
                                 vals: openArray[V]) =
  ## Appends several non-null values.
  a.add(asOptions(vals))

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
