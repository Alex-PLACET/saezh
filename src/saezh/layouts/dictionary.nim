## `DictionaryArray[K]`: dictionary-encoded values.

{.push overflowChecks: off.}
  # Header arithmetic stays plain: offsets are validated at construction
  # and stored arithmetic on them must not cost a per-element `jo`.

# --- read header ------------------------------------------------------------

type DictionaryReadHeader*[K: DictKey] = object
  ## Zero-copy snapshot: raw keys with their validity, plus the dictionary
  ## entries' validity and length.
  keys*: PrimitiveReadHeader[K]
  dictValidity*: ValidityBits
  dictLength*: int

template readHeader*[K: DictKey](a: DictionaryArray[K]): DictionaryReadHeader[K] =
  ## `ValueError` for a null, union, run-end encoded or dictionary-encoded
  ## dictionary (its nullity is not its own bitmap).
  block:
    let d = addr a.base.dict[0]
    if not ownBitmapNullity(d[]):
      raise newException(ValueError,
        "cannot read a " & format(d[].dtype) & " dictionary through a header")
    DictionaryReadHeader[K](keys: makeReadHeader[K](a.base),
      dictValidity: validityBitsAt(d[], 0), dictLength: d[].len)

proc raiseDictionaryKey() {.noinline, noreturn.} =
  raise newException(ValueError, "dictionary key out of range")

template unsafeIsNull*[K: DictKey](h: DictionaryReadHeader[K], i: int): bool =
  ## Unchecked twin of `isNull`: no bounds check; `i` must be in
  ## `0 ..< h.keys.length`. A null key is null without a key-range check.
  isNullBit(h.keys.validity, i) or
    (h.dictValidity.bits != nil and
      isNullBit(h.dictValidity, int(readRawAt(h.keys, i))))

iterator validIndices*[K: DictKey](h: DictionaryReadHeader[K]): int =
  ## Valid logical element indices: a valid key whose dictionary entry is also
  ## valid. Skips the key bitmap a byte at a time; a dictionary bitmap is rare
  ## enough that the entry test stays per element.
  if h.dictValidity.bits == nil:
    for i in validIndices(h.keys.validity.bits, h.keys.validity.shift, # LCOV_EXCL_LINE inline iterator header
                          h.keys.length):
      yield i
  else:
    for i in validIndices(h.keys.validity.bits, h.keys.validity.shift, # LCOV_EXCL_LINE inline iterator header
                          h.keys.length):
      let key = readRawAt(h.keys, i)
      when K is uint64:
        if key < uint64(h.dictLength) and
            isNullBit(h.dictValidity.bits, h.dictValidity.shift, int(key)) == false:
          yield i
      else:
        if int64(key) >= 0 and int64(key) < int64(h.dictLength) and # LCOV_EXCL_LINE inline iterator body
            isNullBit(h.dictValidity.bits, h.dictValidity.shift, int(key)) == false:
          yield i

template isNull*[K: DictKey](h: DictionaryReadHeader[K], i: int): bool =
  ## Logical nullity, as `DictionaryArray.isNull`: a null key or a null entry.
  block:
    let index = i
    checkHeaderIndex(index, h.keys.length)
    if isNullBit(h.keys.validity, index):
      true
    else:
      let key = readRawAt(h.keys, index)
      when K is uint64:
        if key >= uint64(h.dictLength): raiseDictionaryKey()
      else:
        if int64(key) < 0 or int64(key) >= int64(h.dictLength):
          raiseDictionaryKey()
      isNullBit(h.dictValidity, int(key))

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
  let k = int(load[K](a.base.buffers[1], a.base.offset + i)) # LCOV_EXCL_LINE inlined key load folded into the null check
  if k < 0 or k >= a.base.dict[0].len:
    raise newException(ValueError, "dictionary key out of range")
  valueAt(a.base.dict[0], k)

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

{.pop.}
