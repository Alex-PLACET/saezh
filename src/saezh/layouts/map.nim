## `MapArray`.

proc newMapArray*(keys: sink Array, items: sink Array,
    offsets: openArray[int], validity: openArray[bool] = [],
    keysSorted = false, nullable = true, name = "",
    metadata: openArray[(string, string)] = []): MapArray =
  ## Builds a `+m` array from key/value children and `n + 1` offsets.
  ##
  ## Wraps both children in a non-nullable `entries` struct and names unnamed
  ## children `"key"`/`"value"`. `keysSorted` only sets `afMapKeysSorted`; it is
  ## never verified. `ValueError` on bad offsets or lengths.
  if offsets.len < 1:
    raise newException(ValueError, "offsets must have at least one entry")
  for i in 0 ..< offsets.len - 1:
    if offsets[i] > offsets[i + 1]:
      raise newException(ValueError, "offsets must be non-decreasing")
  if offsets[^1] > keys.len:
    raise newException(ValueError, "last offset exceeds entries length")
  let n = offsets.len - 1
  checkValidity(validity, n)
  var keyArr = keys
  var valArr = items
  if keyArr.name.len == 0:
    keyArr.name = "key"
  if valArr.name.len == 0:
    valArr.name = "value"
  var entries = newArrayFromBuffers(dataType(dtStruct), keyArr.len,
                                    @[newBuffer(0)], @[keyArr, valArr])
  entries.name = "entries"
  var buf = newBuffer((n + 1) * 4)
  for i, v in offsets:
    if v > high(int32):
      raise newException(ValueError, "offset overflow")
    store(buf, i, int32(v))
  var nulls = 0
  for v in validity:
    if not v:
      inc nulls
  var bufs = @[if nulls > 0: packBits(validity) else: newBuffer(0), buf]
  result.base = newArrayFromBuffers(dataType(dtMap), n, bufs, @[entries])
  if keysSorted:
    result.base.flags = result.base.flags + {afMapKeysSorted}
  result = withSchema(result, name, metadata, nullable)

proc entries*(a: MapArray): lent Array =
  ## The `entries` struct child holding `key` and `value`.
  a.base.children[0]
proc mapKeys*(a: MapArray): lent Array =
  ## The key child array (all keys of every entry, flattened).
  a.base.children[0].children[0]
proc mapItems*(a: MapArray): lent Array =
  ## The value child array (all values of every entry, flattened).
  a.base.children[0].children[1]
proc keysSorted*(a: MapArray): bool =
  ## Whether the Arrow `keysSorted` flag is set; the keys themselves are not
  ## verified to be sorted.
  afMapKeysSorted in a.base.flags

proc bounds*(a: MapArray, i: int): Slice[int] =
  ## The `entries` struct child holding `key` and `value`.
  checkIndex(a.base, i)
  let (lo, hi) = listOffsets(a.base, i)
  lo ..< hi

proc `[]`*(a: MapArray, i: int): Value = mapValueAt(a.base, i)
proc `[]`*(a: MapArray, i: BackwardsIndex): Value = a[a.base.len - int(i)]

iterator items*(a: MapArray): Value =
  ## Yields each element as a map `Value`.
  for i in 0 ..< a.base.len:
    yield mapValueAt(a.base, i)

iterator pairs*(a: MapArray): (int, Value) =
  ## Yields `(index, map Value)` pairs.
  for i in 0 ..< a.base.len:
    yield (i, mapValueAt(a.base, i))

proc `[]=`*(a: var MapArray, i: int, v: Value) =
  if i == a.base.len:
    let tmp = fromValues(a.base, [v])
    insertRange(a.base, a.base.len, tmp, 0, 1)
    return
  checkIndex(a.base, i)
  let tmp = fromValues(a.base, [v])
  deleteRange(a.base, i, 1)
  insertRange(a.base, i, tmp, 0, 1)

proc add*(a: var MapArray, v: Value) =
  ## Appends one map value.
  a[a.base.len] = v

proc insert*(a: var MapArray, v: Value, i: int) =
  ## Appends a map `Value` (an append through `[]=`).
  let tmp = fromValues(a.base, [v])
  insertRange(a.base, i, tmp, 0, 1)

proc delete*(a: var MapArray, i: int) =
  ## Removes element `i`; `IndexDefect` when out of range.
  checkIndex(a.base, i)
  deleteRange(a.base, i, 1)

proc delete*(a: var MapArray, s: Slice[int]) =
  ## Removes the inclusive index range `s`.
  if s.b >= a.base.len or s.a < 0:
    raise newException(IndexDefect,
      "index " & $s.b & " not in 0 ..< " & $a.base.len)
  let count = s.b - s.a + 1
  if count > 0:
    deleteRange(a.base, s.a, count)

proc setNull*(a: var MapArray, i: int) =
  ## Marks element `i` null.
  a[i] = nullValue()

proc setLen*(a: var MapArray, n: int, fill = nullValue()) =
  ## Marks element `i` null.
  if n < 0:
    raise newException(ValueError, "negative length")
  if n < a.base.len:
    deleteRange(a.base, n, a.base.len - n)
  elif n > a.base.len:
    var vals = newSeq[Value](n - a.base.len)
    for i in 0 ..< vals.len:
      vals[i] = fill
    let tmp = fromValues(a.base, vals)
    insertRange(a.base, a.base.len, tmp, 0, vals.len)

proc pop*(a: var MapArray): Value =
  ## Removes and returns the last element; `IndexDefect` when empty.
  if a.base.len == 0:
    raise newException(IndexDefect, "pop from empty array")
  result = a[a.base.len - 1]
  deleteRange(a.base, a.base.len - 1, 1)

proc `[]`*(a: MapArray, s: HSlice[int, int]): MapArray =
  result.base = a.base[s.a .. s.b]
