## `StructArray`.

proc newStructArray*(fields: sink seq[Array], validity: openArray[bool] = [],
    nullable = true, name = "", metadata: openArray[(string, string)] = []):
    StructArray =
  ## Builds a `+s` array from its field arrays.
  ##
  ## Every field must have the same length (`ValueError`); with no fields the
  ## length comes from `validity`.
  var n: int
  if fields.len > 0:
    n = fields[0].len
    for f in fields:
      if f.len != n:
        raise newException(ValueError, "all struct fields must have the same length")
  else:
    n = validity.len
  checkValidity(validity, n)
  var nulls = 0
  for v in validity:
    if not v:
      inc nulls
  var bufs = @[if nulls > 0: packBits(validity) else: newBuffer(0)]
  result.base = newArrayFromBuffers(dataType(dtStruct), n, bufs, fields)
  result = withSchema(result, name, metadata, nullable)

proc fieldCount*(a: StructArray): int =
  ## Number of fields.
  a.base.children.len
proc field*(a: StructArray, i: int): lent Array =
  ## Borrowed field array `i`; raises `IndexDefect` when out of range.
  if i < 0 or i >= a.base.children.len:
    raise newException(IndexDefect,
      "index " & $i & " not in 0 ..< " & $a.base.children.len)
  a.base.children[i]
proc field*(a: StructArray, name: string): lent Array =
  ## First field named `name`; `KeyError` when absent.
  for f in a.base.children:
    if f.name == name:
      return f
  raise newException(KeyError, "field '" & name & "' not found")

proc fieldNames*(a: StructArray): seq[string] =
  ## All field names in order.
  for f in a.base.children:
    result.add f.name

proc addField*(a: var StructArray, f: sink Array) =
  ## Appends a field; its length must match the struct's (`ValueError`).
  if a.base.len != 0 and f.len != a.base.len:
    raise newException(ValueError, "field length must match struct length")
  if a.base.len == 0:
    a.base.length = f.len
  a.base.children.add f

proc setField*(a: var StructArray, i: int, f: sink Array) =
  ## Replaces field `i`; length must match (`ValueError`), index must exist.
  if i < 0 or i >= a.base.children.len:
    raise newException(IndexDefect,
      "index " & $i & " not in 0 ..< " & $a.base.children.len)
  if f.len != a.base.len:
    raise newException(ValueError, "field length must match struct length")
  a.base.children[i] = f

proc popFields*(a: var StructArray, n = 1): seq[Array] =
  ## Removes the last `n` fields and returns them.
  if n < 0 or n > a.base.children.len:
    raise newException(ValueError, "invalid field count")
  for _ in 0 ..< n:
    result.add a.base.children.pop()
  if a.base.children.len == 0:
    a.base.length = 0
    a.base.nullCount = 0

proc `[]`*(a: StructArray, i: int): Value =
  ## Row `i` as a struct `Value`; `null` for a null row.
  ##
  ## Raises `IndexDefect` when out of range.
  structValueAt(a.base, i)

proc `[]`*(a: StructArray, i: BackwardsIndex): Value =
  ## Indexes from the end.
  a[a.base.len - int(i)]

iterator items*(a: StructArray): Value =
  ## Yields each row as a struct `Value`.
  for i in 0 ..< a.base.len:
    yield structValueAt(a.base, i)

iterator pairs*(a: StructArray): (int, Value) =
  ## Yields `(index, struct Value)` pairs.
  for i in 0 ..< a.base.len:
    yield (i, structValueAt(a.base, i))

proc `[]=`*(a: var StructArray, i: int, v: Value) =
  ## Replaces row `i`; `i == len(a)` appends.
  if i == a.base.len:
    let tmp = fromValues(a.base, [v])
    insertRange(a.base, a.base.len, tmp, 0, 1)
    return
  checkIndex(a.base, i)
  let tmp = fromValues(a.base, [v])
  deleteRange(a.base, i, 1)
  insertRange(a.base, i, tmp, 0, 1)

proc add*(a: var StructArray, v: Value) =
  ## Appends one struct value.
  a[a.base.len] = v

proc insert*(a: var StructArray, v: Value, i: int) =
  ## Appends a struct `Value` (an append through `[]=`).
  let tmp = fromValues(a.base, [v])
  insertRange(a.base, i, tmp, 0, 1)

proc delete*(a: var StructArray, i: int) =
  ## Removes row `i`; `IndexDefect` when out of range.
  checkIndex(a.base, i)
  deleteRange(a.base, i, 1)

proc delete*(a: var StructArray, s: Slice[int]) =
  ## Removes the inclusive index range `s`.
  if s.b >= a.base.len or s.a < 0:
    raise newException(IndexDefect,
      "index " & $s.b & " not in 0 ..< " & $a.base.len)
  let count = s.b - s.a + 1
  if count > 0:
    deleteRange(a.base, s.a, count)

proc setNull*(a: var StructArray, i: int) =
  ## Marks row `i` null.
  a[i] = nullValue()

proc setLen*(a: var StructArray, n: int, fill = nullValue()) =
  ## Marks row `i` null.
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

proc pop*(a: var StructArray): Value =
  ## Removes and returns the last row; `IndexDefect` when empty.
  if a.base.len == 0:
    raise newException(IndexDefect, "pop from empty array")
  result = a[a.base.len - 1]
  deleteRange(a.base, a.base.len - 1, 1)

proc `[]`*(a: StructArray, s: HSlice[int, int]): StructArray =
  ## Zero-copy slice of the array.
  result.base = a.base[s.a .. s.b]
