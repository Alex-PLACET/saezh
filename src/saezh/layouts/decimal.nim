## `DecimalArray[T]`: fixed-width decimal storage with rescaling writes.

proc decimalPrecision(T: typedesc): int =
  when T is int32: 9
  elif T is int64: 18
  elif T is Int128: 38
  else: 76

proc toWide[T: int32 | int64 | Int128 | Int256](x: T): Int256 =
  when T is int32 or T is int64:
    toInt256(int64(x))
  elif T is Int128:
    toInt256(x)
  else:
    x

proc rescaleTo[U: int32 | int64 | Int128 | Int256](
    value: Int256, fromScale, scale: int): U =
  ## Rescales an unscaled `value` from `fromScale` to `scale`.
  ##
  ## Working in the widest representation keeps the 32/64-bit paths exact; the
  ## result is checked against `U`'s range by the caller.
  var wide = value
  if fromScale < scale:
    wide = mulPow10(wide, scale - fromScale)
  elif fromScale > scale:
    wide = divPow10(wide, fromScale - scale)
  when U is int32:
    int32(toInt64(wide))
  elif U is int64:
    toInt64(wide)
  elif U is Int128:
    toInt128(wide)
  else:
    wide

proc newDecimalArray*[T: int32 | int64 | Int128 | Int256](
    values: openArray[T], precision, scale: int,
    validity: openArray[bool] = [], nullable = true, name = "",
    metadata: openArray[(string, string)] = []): DecimalArray[T] =
  ## Builds from raw unscaled integers interpreted at the given `scale`.
  ##
  ## An empty `validity` means all valid; a length mismatch raises `ValueError`.
  checkValidity(validity, values.len)
  var data = newBuffer(values.len * sizeof(T))
  for i, v in values:
    store(data, i, v)
  var nulls = 0
  if validity.len > 0:
    for v in validity:
      if not v:
        inc nulls
  var bufs = @[if nulls > 0: packBits(validity) else: newBuffer(0), data]
  result.base = newArrayFromBuffers(
    parseFormat("d:" & $precision & "," & $scale & "," & $ (sizeof(T) * 8)),
    values.len, bufs)
  if nullable:
    result.base.flags = {afNullable}
  result = withSchema(result, name, metadata, nullable)

proc newDecimalArray*[T: int32 | int64 | Int128 | Int256](
    values: openArray[Option[T]], precision, scale: int, nullable = true,
    name = "", metadata: openArray[(string, string)] = []): DecimalArray[T] =
  ## Builds from optional unscaled integers; `none` becomes a null slot.
  var raw = newSeq[T](values.len)
  var validity = newSeq[bool](values.len)
  for i, v in values:
    if v.isSome:
      raw[i] = v.get
      validity[i] = true
  result = newDecimalArray(raw, precision, scale, validity, nullable, name,
                           metadata)

proc newDecimalArray*[T: int32 | int64 | Int128 | Int256](
    data: sink Buffer, length, precision, scale: int,
    validity: sink Buffer = Buffer(), nullable = true, name = "",
    metadata: openArray[(string, string)] = []): DecimalArray[T] =
  ## Adopts an existing unscaled-value buffer without copying.
  var bufs = @[validity, data]
  result.base = newArrayFromBuffers(
    parseFormat("d:" & $precision & "," & $scale & "," & $(sizeof(T) * 8)),
    length, bufs)
  if nullable:
    result.base.flags = {afNullable}
  result = withSchema(result, name, metadata, nullable)

proc scale*[T: int32 | int64 | Int128 | Int256](a: DecimalArray[T]): int =
  ## Number of fractional decimal digits.
  a.base.dtype.scale
proc precision*[T: int32 | int64 | Int128 | Int256](a: DecimalArray[T]): int =
  ## Maximum number of significant decimal digits.
  a.base.dtype.precision

proc rawValue[T: int32 | int64 | Int128 | Int256](a: DecimalArray[T],
                                                  i: int): T =
  load[T](a.base.buffers[1], a.base.offset + i)

proc `[]`*[T: int32 | int64 | Int128 | Int256](
    a: DecimalArray[T], i: int): Option[Decimal[T]] =
  ## Element `i` as a `Decimal` at this array's scale; `none` for null.
  ##
  ## Raises `IndexDefect` when out of range.
  checkIndex(a.base, i)
  if isNullAt(a.base, i):
    none(Decimal[T])
  else:
    some(Decimal[T](value: a.rawValue(i), scale: a.base.dtype.scale))

proc `[]`*[T: int32 | int64 | Int128 | Int256](
    a: DecimalArray[T], i: BackwardsIndex): Option[Decimal[T]] =
  ## Indexes from the end.
  a[a.base.len - int(i)]

iterator items*[T: int32 | int64 | Int128 | Int256](
    a: DecimalArray[T]): Option[Decimal[T]] =
  ## Iterates elements as options.
  for i in 0 ..< a.base.len:
    yield a[i]

iterator pairs*[T: int32 | int64 | Int128 | Int256](
    a: DecimalArray[T]): (int, Option[Decimal[T]]) =
  ## Iterates `(index, value)` pairs.
  for i in 0 ..< a.base.len:
    yield (i, a[i])

proc zeroNullValues*[T: int32 | int64 | Int128 | Int256](
    a: var DecimalArray[T]) =
  ## Zero-fills the unscaled payload of null slots; validity is unchanged.
  a.base.buffers[1].ensureOwned()
  for i in 0 ..< a.base.len:
    if isNullAt(a.base, i):
      store(a.base.buffers[1], a.base.offset + i, default(T))

proc storeScaled[T: int32 | int64 | Int128 | Int256](
    a: var DecimalArray[T], i: int, v: Option[Decimal[T]]) =
  checkIndex(a.base, i)
  var raw: T
  if v.isSome:
    raw = rescaleTo[T](toWide(v.get.value), v.get.scale, a.base.dtype.scale)
  var tmp = newDecimalArray([if v.isSome: some(raw) else: none(T)],
                            a.base.dtype.precision, a.base.dtype.scale,
                            nullable = false)
  deleteRange(a.base, i, 1)
  insertRange(a.base, i, tmp.base, 0, 1)

proc `[]=`*[T: int32 | int64 | Int128 | Int256](
    a: var DecimalArray[T], i: int, v: Option[Decimal[T]]) =
  ## Replaces element `i`, rescaling `v` to the array's scale; `none` writes
  ## a null. Raises `IndexDefect` when out of range.
  storeScaled(a, i, v)

proc `[]=`*[T: int32 | int64 | Int128 | Int256](
    a: var DecimalArray[T], i: int, v: Decimal[T]) =
  ## Replaces element `i`, rescaling `v` to the array's scale.
  storeScaled(a, i, some(v))

proc setNull*[T: int32 | int64 | Int128 | Int256](
    a: var DecimalArray[T], i: int) =
  ## Marks element `i` null.
  storeScaled(a, i, none(Decimal[T]))

proc add*[T: int32 | int64 | Int128 | Int256](
    a: var DecimalArray[T], v: Option[Decimal[T]]) =
  ## Appends one optional value, rescaled to the array's scale on write.
  var raw: T
  if v.isSome:
    raw = rescaleTo[T](toWide(v.get.value), v.get.scale, a.base.dtype.scale)
  var tmp = newDecimalArray([if v.isSome: some(raw) else: none(T)],
                            a.base.dtype.precision, a.base.dtype.scale,
                            nullable = false)
  insertRange(a.base, a.base.len, tmp.base, 0, 1)

proc add*[T: int32 | int64 | Int128 | Int256](
    a: var DecimalArray[T], v: Decimal[T]) =
  ## Appends one value, rescaled to the array's scale.
  a.add(some(v))

proc add*[T: int32 | int64 | Int128 | Int256](
    a: var DecimalArray[T], vals: openArray[Option[Decimal[T]]]) =
  ## Appends several optional values, each rescaled to the array's scale.
  for v in vals:
    a.add(v)

proc add*[T: int32 | int64 | Int128 | Int256](
    a: var DecimalArray[T], vals: openArray[Decimal[T]]) =
  ## Appends several values, each rescaled to the array's scale.
  for v in vals:
    a.add(v)

proc insert*[T: int32 | int64 | Int128 | Int256](
    a: var DecimalArray[T], v: Option[Decimal[T]], i: int) =
  ## Inserts one optional value before index `i`, rescaled on write.
  var raw: T
  if v.isSome:
    raw = rescaleTo[T](toWide(v.get.value), v.get.scale, a.base.dtype.scale)
  var tmp = newDecimalArray([if v.isSome: some(raw) else: none(T)],
                            a.base.dtype.precision, a.base.dtype.scale,
                            nullable = false)
  insertRange(a.base, i, tmp.base, 0, 1)

proc insert*[T: int32 | int64 | Int128 | Int256](
    a: var DecimalArray[T], v: Decimal[T], i: int) =
  ## Inserts one value before index `i`, rescaled on write.
  a.insert(some(v), i)

proc insert*[T: int32 | int64 | Int128 | Int256](
    a: var DecimalArray[T], vals: openArray[Option[Decimal[T]]], i: int) =
  ## Inserts several optional values starting at index `i`.
  var j = i
  for v in vals:
    a.insert(v, j)
    inc j

proc insert*[T: int32 | int64 | Int128 | Int256](
    a: var DecimalArray[T], vals: openArray[Decimal[T]], i: int) =
  ## Inserts several values starting at index `i`.
  var j = i
  for v in vals:
    a.insert(v, j)
    inc j

proc delete*[T: int32 | int64 | Int128 | Int256](a: var DecimalArray[T], i: int) =
  ## Removes element `i`; raises `IndexDefect` when out of range.
  checkIndex(a.base, i)
  deleteRange(a.base, i, 1)

proc delete*[T: int32 | int64 | Int128 | Int256](
    a: var DecimalArray[T], s: Slice[int]) =
  ## Removes the inclusive slice `s`; raises `IndexDefect` when out of bounds.
  if s.b >= a.base.len or s.a < 0:
    raise newException(IndexDefect,
      "index " & $s.b & " not in 0 ..< " & $a.base.len)
  let count = s.b - s.a + 1
  if count > 0:
    deleteRange(a.base, s.a, count)

proc setLen*[T: int32 | int64 | Int128 | Int256](
    a: var DecimalArray[T], n: int,
    fill: Option[Decimal[T]] = none(Decimal[T])) =
  ## Resizes to `n`, growing with `fill` (null by default).
  ##
  ## Raises `ValueError` for a negative length.
  if n < 0:
    raise newException(ValueError, "negative length")
  if n < a.base.len:
    deleteRange(a.base, n, a.base.len - n)
  elif n > a.base.len:
    var vals = newSeq[Option[Decimal[T]]](n - a.base.len)
    for i in 0 ..< vals.len:
      vals[i] = fill
    a.add(vals)

proc pop*[T: int32 | int64 | Int128 | Int256](
    a: var DecimalArray[T]): Option[Decimal[T]] =
  ## Removes and returns the last element; raises `IndexDefect` when empty.
  if a.base.len == 0:
    raise newException(IndexDefect, "pop from empty array")
  result = a[a.base.len - 1]
  deleteRange(a.base, a.base.len - 1, 1)

proc `[]`*[T: int32 | int64 | Int128 | Int256](
    a: DecimalArray[T], s: HSlice[int, int]): DecimalArray[T] =
  ## Zero-copy slice of the array.
  result.base = a.base[s.a .. s.b]
