## `DictionaryArray[K]`: dictionary-encoded values.

proc newDictionaryArrayImpl*[K: DictKey](keys: openArray[K],
    keyValidity: openArray[bool], dictionary: sink Array, ordered: bool,
    nullable: bool, name: string,
    metadata: openArray[(string, string)]): DictionaryArray[K] =
  ## Builds an array from integer keys plus a dictionary.
  ##
  ## Raises `ValueError` when a key is outside `0 ..< dictionary.len` or the
  ## validity length does not match `keys`. An unnamed dictionary child is
  ## named `dictionary`.
  checkValidity(keyValidity, keys.len)
  var dict = dictionary
  if dict.name.len == 0:
    dict.name = "dictionary"
  var nulls = 0
  if keyValidity.len > 0:
    for v in keyValidity:
      if not v:
        inc nulls
  for k in keys:
    if int64(k) < 0 or int64(k) >= int64(dict.len):
      raise newException(ValueError, "dictionary key out of range")
  var keyBuf = toBuffer(keys)
  var validBuf = newBuffer(0)
  if nulls > 0:
    validBuf = packBits(keyValidity)
  let bufs = @[validBuf, keyBuf]
  result.base = newArrayFromBuffers(dataType(arrowKind(K)), keys.len, bufs,
                                    @[], some(dict))
  if ordered:
    result.base.flags = result.base.flags + {afDictionaryOrdered}
  result = withSchema(result, name, metadata, nullable)

proc newDictionaryArray*[K: DictKey](keys: openArray[K],
    dictionary: sink Array, validity: openArray[bool] = [],
    ordered = false, nullable = true, name = "",
    metadata: openArray[(string, string)] = []): DictionaryArray[K] =
  ## Builds from raw keys; `validity[i] = false` marks a null key.
  ##
  ## Raises `ValueError` for out-of-range keys or a validity length mismatch.
  newDictionaryArrayImpl(keys, validity, dictionary, ordered, nullable, name,
                         metadata)

proc newDictionaryArray*[K: DictKey](keys: openArray[Option[K]],
    dictionary: sink Array, ordered = false, nullable = true, name = "",
    metadata: openArray[(string, string)] = []): DictionaryArray[K] =
  ## Builds from optional keys; `none(K)` becomes a null slot.
  var raw = newSeq[K](keys.len)
  var validity = newSeq[bool](keys.len)
  for i, k in keys:
    if k.isSome:
      raw[i] = k.get
      validity[i] = true
  newDictionaryArrayImpl(raw, validity, dictionary, ordered, nullable, name,
                         metadata)

proc key*[K: DictKey](a: DictionaryArray[K], i: int): Option[K] =
  ## Dictionary index at position `i`; `none` for a null slot.
  ##
  ## Raises `IndexDefect` when out of range.
  checkIndex(a.base, i)
  if isNullAt(a.base, i):
    none(K)
  else:
    some(load[K](a.base.buffers[1], a.base.offset + i))

proc dictionary*[K: DictKey](a: DictionaryArray[K]): lent Array =
  ## Borrowed dictionary array the keys index into.
  a.base.dict[0]
proc ordered*[K: DictKey](a: DictionaryArray[K]): bool =
  ## True when the Arrow `ordered` dictionary flag is set.
  afDictionaryOrdered in a.base.flags

proc `[]`*[K: DictKey](a: DictionaryArray[K], i: int): Value =
  ## Decoded value at `i`; `nullValue()` for null slots.
  ##
  ## Raises `IndexDefect` when out of range, `ValueError` when the stored key
  ## is outside the dictionary.
  checkIndex(a.base, i)
  if isNullAt(a.base, i):
    return nullValue()
  let k = int(load[K](a.base.buffers[1], a.base.offset + i))
  if k < 0 or k >= a.base.dict[0].len:
    raise newException(ValueError, "dictionary key out of range")
  valueAt(a.base.dict[0], k)

proc `[]`*[K: DictKey](a: DictionaryArray[K], i: BackwardsIndex): Value =
  ## Indexes from the end.
  a[a.base.len - int(i)]

iterator items*[K: DictKey](a: DictionaryArray[K]): Value =
  ## Iterates decoded values, `nullValue()` for nulls.
  for i in 0 ..< a.base.len:
    yield a[i]

iterator pairs*[K: DictKey](a: DictionaryArray[K]): (int, Value) =
  ## Iterates `(index, decoded value)` pairs.
  for i in 0 ..< a.base.len:
    yield (i, a[i])

proc dictionaryEncode*[K: DictKey](a: Array, _: typedesc[K]): DictionaryArray[K] =
  ## Encodes `a` into a dictionary array whose dictionary lists distinct values
  ## in first-occurrence order.
  ##
  ## Raises `ValueError` when more distinct values than `high(K)` are found.
  # Build keys and the distinct dictionary in first-occurrence order.
  var dictVals: seq[Value]
  var keys = newSeq[K](a.len)
  var validity = newSeq[bool](a.len)
  for i in 0 ..< a.len:
    let v = valueAt(a, i)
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
    if int64(found) < int64(low(K)) or int64(found) > int64(high(K)):
      raise newException(ValueError, "dictionary key overflow")
    keys[i] = K(found)
    validity[i] = true
  var dict = fromValues(a, dictVals)
  dict.name = "dictionary"
  newDictionaryArrayImpl(keys, validity, dict, false, true, a.name,
                         a.metadata)

proc `[]=`*[K: DictKey](a: var DictionaryArray[K], i: int, v: Value) =
  ## Replaces element `i`, adding `v` to the dictionary when absent; the
  ## dictionary is compacted. `i == len(a)` appends.
  if i == a.base.len:
    let tmp = fromValues(a.base, [v])
    insertRange(a.base, a.base.len, tmp, 0, 1)
    return
  checkIndex(a.base, i)
  let tmp = fromValues(a.base, [v])
  deleteRange(a.base, i, 1)
  insertRange(a.base, i, tmp, 0, 1)

proc add*[K: DictKey](a: var DictionaryArray[K], v: Value) =
  ## Appends `v`, inserting it into the dictionary when absent.
  a[a.base.len] = v

proc insert*[K: DictKey](a: var DictionaryArray[K], v: Value, i: int) =
  ## Inserts `v` before index `i`, extending the dictionary as needed.
  let tmp = fromValues(a.base, [v])
  insertRange(a.base, i, tmp, 0, 1)

proc delete*[K: DictKey](a: var DictionaryArray[K], i: int) =
  ## Removes element `i`, compacting the dictionary afterwards.
  ##
  ## Raises `IndexDefect` when out of range.
  checkIndex(a.base, i)
  deleteRange(a.base, i, 1)

proc delete*[K: DictKey](a: var DictionaryArray[K], s: Slice[int]) =
  ## Removes the inclusive slice `s` and compacts the dictionary.
  ##
  ## Raises `IndexDefect` when out of bounds.
  if s.b >= a.base.len or s.a < 0:
    raise newException(IndexDefect,
      "index " & $s.b & " not in 0 ..< " & $a.base.len)
  let count = s.b - s.a + 1
  if count > 0:
    deleteRange(a.base, s.a, count)

proc setNull*[K: DictKey](a: var DictionaryArray[K], i: int) =
  ## Marks element `i` null.
  a[i] = nullValue()

proc setLen*[K: DictKey](a: var DictionaryArray[K], n: int,
                         fill = nullValue()) =
  ## Resizes to `n`, growing with `fill` (null by default).
  ##
  ## Raises `ValueError` for a negative length.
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

proc `[]`*[K: DictKey](a: DictionaryArray[K], s: HSlice[int, int]):
    DictionaryArray[K] =
  ## Zero-copy slice; the dictionary is shared unchanged.
  result.base = a.base[s.a .. s.b]
