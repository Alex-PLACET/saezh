## `RunEndEncodedArray`.

proc newRunEndEncodedArray*(runEnds: sink Array, values: sink Array,
    length = -1, nullable = false, name = "",
    metadata: openArray[(string, string)] = []): RunEndEncodedArray =
  ## Builds a `+r` array from parallel run-end and value children.
  ##
  ## Run ends must be int16/int32/int64, non-null, strictly increasing and positive
  ## with the same count as `values`; `length` defaults to the last run end and may
  ## not exceed it (`ValueError`).
  if runEnds.kind notin {dtInt16, dtInt32, dtInt64}:
    raise newException(ValueError, "run ends must be int16, int32 or int64")
  if runEnds.nullCount != 0:
    raise newException(ValueError, "run ends must not contain nulls")
  if runEnds.len != values.len:
    raise newException(ValueError, "run ends and values must have the same length")
  var prev = 0'i64
  for i in 0 ..< runEnds.len:
    let v = valueAt(runEnds, i).intVal
    if v <= prev:
      raise newException(ValueError, "run ends must be strictly increasing and positive")
    prev = v
  let last = if runEnds.len == 0: 0 else: prev
  var n = if length < 0: int(last) else: length
  if int64(n) > last:
    raise newException(ValueError, "length exceeds the last run end")
  var re = runEnds
  var vals = values
  if re.name.len == 0:
    re.name = "run_ends"
  if vals.name.len == 0:
    vals.name = "values"
  result.base = newArrayFromBuffers(dataType(dtRunEndEncoded), n, @[],
                                    @[re, vals])
  result = withSchema(result, name, metadata, nullable)

proc runEnds*(a: RunEndEncodedArray): lent Array =
  ## The run-end child (one strictly increasing, non-null integer per run).
  a.base.children[0]
proc runValues*(a: RunEndEncodedArray): lent Array =
  ## The value child (one arbitrary-typed value per run).
  a.base.children[1]
proc numRuns*(a: RunEndEncodedArray): int =
  ## Number of stored runs, not the logical length.
  a.base.children[0].len

proc runIndex*(a: RunEndEncodedArray, i: int): int =
  ## Index of the run containing logical element `i`; raises `IndexDefect`
  ## when out of range.
  checkIndex(a.base, i)
  findRun(a.base, a.base.offset + i)

proc `[]`*(a: RunEndEncodedArray, i: int): Value =
  ## Value of the run containing element `i`; raises `IndexDefect` when out of
  ## range.
  runEndValueAt(a.base, i)

proc `[]`*(a: RunEndEncodedArray, i: BackwardsIndex): Value =
  ## Indexes from the end.
  a[a.base.len - int(i)]

iterator items*(a: RunEndEncodedArray): Value =
  ## Yields each logical element (runs are expanded on demand).
  for i in 0 ..< a.base.len:
    yield runEndValueAt(a.base, i)

iterator pairs*(a: RunEndEncodedArray): (int, Value) =
  ## Yields `(index, run value)` pairs.
  for i in 0 ..< a.base.len:
    yield (i, runEndValueAt(a.base, i))

proc runEndEncode*[R: int16 | int32 | int64](a: Array,
    _: typedesc[R]): RunEndEncodedArray =
  ## Run-length encodes `a`, merging adjacent equal values, using run-end type
  ## `R`. `ValueError` when a run end overflows `R`.
  var runEnds: seq[Value]
  var vals: seq[Value]
  for i in 0 ..< a.len:
    let v = valueAt(a, i)
    if vals.len > 0 and valueAt(a, i - 1) == v and
        (v.kind == dtNull or vals[^1] == v):
      runEnds[^1] = toValue(R(i + 1))
    else:
      vals.add v
      runEnds.add toValue(R(i + 1))
  var reArr = fromValues(newEmptyArray(dataType(arrowKind(R))), runEnds)
  reArr.name = "run_ends"
  var valArr = fromValues(a, vals)
  valArr.name = "values"
  result.base = newArrayFromBuffers(dataType(dtRunEndEncoded), a.len, @[],
                                    @[reArr, valArr])

proc `[]=`*(a: var RunEndEncodedArray, i: int, v: Value) =
  if i == a.base.len:
    let tmp = fromValues(a.base, [v])
    insertRange(a.base, a.base.len, tmp, 0, 1)
    return
  checkIndex(a.base, i)
  let tmp = fromValues(a.base, [v])
  deleteRange(a.base, i, 1)
  insertRange(a.base, i, tmp, 0, 1)

proc add*(a: var RunEndEncodedArray, v: Value) =
  ## Appends one logical element, extending or adding a run.
  a[a.base.len] = v

proc insert*(a: var RunEndEncodedArray, v: Value, i: int) =
  ## Appends one logical element, extending or adding a run.
  let tmp = fromValues(a.base, [v])
  insertRange(a.base, i, tmp, 0, 1)

proc delete*(a: var RunEndEncodedArray, i: int) =
  ## Removes logical element `i`, merging neighbouring runs.
  checkIndex(a.base, i)
  deleteRange(a.base, i, 1)

proc delete*(a: var RunEndEncodedArray, s: Slice[int]) =
  ## Removes the inclusive logical index range `s`.
  if s.b >= a.base.len or s.a < 0:
    raise newException(IndexDefect,
      "index " & $s.b & " not in 0 ..< " & $a.base.len)
  let count = s.b - s.a + 1
  if count > 0:
    deleteRange(a.base, s.a, count)

proc setLen*(a: var RunEndEncodedArray, n: int, fill = nullValue()) =
  ## Resizes the logical length, appending `fill` when growing.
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

proc `[]`*(a: RunEndEncodedArray, s: HSlice[int, int]): RunEndEncodedArray =
  result.base = a.base[s.a .. s.b]
  # Sliced REE keeps the run ends untouched but narrows the logical range; the
  # run search must account for the offset, so re-encode the window.
