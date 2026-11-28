## `NullArray`: all-null, no buffers.

proc newNullArray*(length: int, nullable = true, name = "",
                   metadata: openArray[(string, string)] = []): NullArray =
  ## Creates an all-null array of `length` elements.
  ##
  ## Raises `ValueError` for a negative length.
  if length < 0:
    raise newException(ValueError, "negative length")
  result.base = newEmptyArray(dataType(dtNull))
  result.base.length = length
  result.base.nullCount = length
  result = withSchema(result, name, metadata, nullable)

proc `[]`*(a: NullArray, i: int): Value =
  ## Returns the null value at `i`; raises `IndexDefect` when out of range.
  checkIndex(a.base, i)
  nullValue()

proc `[]`*(a: NullArray, i: BackwardsIndex): Value =
  ## Indexes from the end.
  a[a.base.len - int(i)]

iterator items*(a: NullArray): Value =
  ## Yields `nullValue()` once per element.
  for i in 0 ..< a.base.len:
    yield nullValue()

iterator pairs*(a: NullArray): (int, Value) =
  ## Yields `(index, nullValue())` pairs.
  for i in 0 ..< a.base.len:
    yield (i, nullValue())

proc setLen*(a: var NullArray, n: int) =
  ## Resizes the array; every element stays null. Raises `ValueError` when
  ## `n` is negative.
  if n < 0:
    raise newException(ValueError, "negative length")
  a.base.length = n
  a.base.nullCount = n

proc `[]`*(a: NullArray, s: HSlice[int, int]): NullArray =
  ## Zero-copy slice of the array.
  result.base = a.base[s.a .. s.b]
