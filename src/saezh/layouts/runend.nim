## `RunEndEncodedArray`.

{.push overflowChecks: off.}
  # Header arithmetic stays plain: offsets are validated at construction
  # and stored arithmetic on them must not cost a per-element `jo`.

# --- read header ------------------------------------------------------------

type RunEndReadHeader*[R: int16 | int32 | int64] = object
  ## Zero-copy snapshot of a run-end encoded array: the run ends, the logical
  ## window and the values' validity (one bit per run).
  runEnds*: ptr UncheckedArray[R]
  numRuns*: int
  start*: int
  length*: int
  valueValidity*: ValidityBits

template readHeader*[R: int16 | int32 | int64](a: RunEndEncodedArray,
                                               _: typedesc[
                                                   R]): RunEndReadHeader[R] =
  ## `ValueError` when the run ends are not `R` or the values' nullity is not
  ## their own bitmap.
  block:
    let re = addr a.base.children[0]
    let vals = addr a.base.children[1]
    if re[].kind != arrowKind(R):
      raise newException(ValueError,
        "cannot read " & format(re[].dtype) & " run ends as " & $R)
    if not ownBitmapNullity(vals[]):
      raise newException(ValueError,
        "cannot read " & format(vals[].dtype) & " run values through a header")
    RunEndReadHeader[R](
      runEnds: cast[ptr UncheckedArray[R]](
        offsetPtr(re[].buffers[1].dataPtr, re[].offset * sizeof(R))),
      numRuns: re[].len, start: a.base.offset, length: a.base.len,
      valueValidity: validityBitsAt(vals[], 0))

template unsafeRunIndex*[R: int16 | int32 | int64](h: RunEndReadHeader[R],
                                                  i: int): int =
  ## Unchecked twin of `runIndex`: no bounds check; `i` must be in
  ## `0 ..< h.length`.
  block:
    let logical = int64(cast[int](uint(h.start) + uint(i))) # LCOV_EXCL_LINE template body
    var lo = 0
    var hi = h.numRuns - 1
    while lo < hi:
      let mid = cast[int]((uint(lo) + uint(hi)) shr 1)
      if int64(h.runEnds[mid]) <= logical: lo = mid + 1
      else: hi = mid
    lo

template runIndex*[R: int16 | int32 | int64](h: RunEndReadHeader[R], i: int): int =
  ## Index of the run holding element `i` (Arrow's physical index).
  block:
    let index = i # LCOV_EXCL_LINE template body
    checkHeaderIndex(index, h.length)
    unsafeRunIndex(h, index)

template unsafeIsNull*[R: int16 | int32 | int64](h: RunEndReadHeader[R],
                                                i: int): bool =
  ## Unchecked twin of `isNull`: no bounds check; `i` must be in
  ## `0 ..< h.length`.
  h.valueValidity.bits != nil and
    isNullBit(h.valueValidity, unsafeRunIndex(h, i))

template isNull*[R: int16 | int32 | int64](h: RunEndReadHeader[R],
    i: int): bool =
  ## Logical nullity: the covering run's value is null. Skips the search when
  ## the values have no bitmap.
  block:
    let index = i
    checkHeaderIndex(index, h.length)
    unsafeIsNull(h, index)

template runCursorHead(h: RunEndReadHeader, lastRun: int): int =
  ## Rows below the final physical run end. The tail clamps an overlong
  ## imported window to the last run without reading past the run ends.
  block:
    int(min(max(int64(h.runEnds[lastRun]) - int64(h.start), 0'i64),
            int64(h.length)))

iterator runs*[R: int16 | int32 | int64](h: RunEndReadHeader[R]): (int, int) =
  ## Every logical element as `(index, run)`, including elements whose run
  ## value is null: `index` is the logical index and `run` the covering run's
  ## physical index.
  ##
  ## A sliced cursor finds its first run once; full arrays start at run zero.
  ## It then walks forward in O(n + visited runs), not a search per element.
  ## The physical end bounds advancement without a per-row last-run test.
  if h.length > 0 and h.numRuns > 0:
    let lastRun = h.numRuns - 1
    let head = runCursorHead(h, lastRun)
    var run = if h.start == 0: 0 else: unsafeRunIndex(h, 0)
    var runEnd = int64(h.runEnds[run])
    var logical = int64(h.start)
    for i in 0 ..< head:
      # Strict integer run ends allow at most one advance per logical step.
      if runEnd <= logical:
        run = cast[int](uint(run) + 1'u)
        runEnd = int64(h.runEnds[run])
      yield (i, run)
      logical = cast[int64](uint64(logical) + 1'u64)
    for i in head ..< h.length:
      yield (i, lastRun)

iterator validRuns*[R: int16 | int32 | int64](h: RunEndReadHeader[R]): (int, int) =
  ## Valid element indices: only the runs whose *value* is valid. A run-end
  ## encoded array has no bitmap of its own, so the values' bitmap is the
  ## logical one, indexed by run.
  ##
  ## Yields `(index, run)` pairs: the caller already knows the run, so it never
  ## repeats the search. The values' bitmap is read once per run instead of
  ## once per logical row.
  let validity = h.valueValidity
  if validity.bits == nil:
    for pair in runs(h):
      yield pair
  elif h.length > 0 and h.numRuns > 0:
    let lastRun = h.numRuns - 1
    let head = runCursorHead(h, lastRun)
    var run = if h.start == 0: 0 else: unsafeRunIndex(h, 0)
    var runEnd = int64(h.runEnds[run])
    var logical = int64(h.start)
    var valid = not isNullBit(validity, run)
    for i in 0 ..< head:
      if runEnd <= logical:
        run = cast[int](uint(run) + 1'u)
        runEnd = int64(h.runEnds[run])
        valid = not isNullBit(validity, run)
      if valid: yield (i, run)
      logical = cast[int64](uint64(logical) + 1'u64)
    if head < h.length and not isNullBit(validity, lastRun):
      for i in head ..< h.length:
        yield (i, lastRun)

iterator optionalRuns*[R: int16 | int32 | int64](h: RunEndReadHeader[R]):
    (int, Option[int]) =
  ## Every logical element as `(index, run)` where `run` is the covering run's
  ## physical index, `none` when that run's value is null.
  ##
  ## Caches validity at run boundaries and yields a native Option value for
  ## every logical row.
  if h.length > 0 and h.numRuns > 0:
    let validity = h.valueValidity
    let lastRun = h.numRuns - 1
    let head = runCursorHead(h, lastRun)
    var run = if h.start == 0: 0 else: unsafeRunIndex(h, 0)
    var runEnd = int64(h.runEnds[run])
    var logical = int64(h.start)
    var opt =
      if isNullBit(validity, run): none(int)
      else: some(run)
    for i in 0 ..< head:
      if runEnd <= logical:
        run = cast[int](uint(run) + 1'u)
        runEnd = int64(h.runEnds[run])
        opt = if isNullBit(validity, run): none(int) else: some(run)
      yield (i, opt)
      logical = cast[int64](uint64(logical) + 1'u64)
    if head < h.length:
      let tail =
        if isNullBit(validity, lastRun): none(int)
        else: some(lastRun)
      for i in head ..< h.length:
        yield (i, tail)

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

iterator runCursor(a: RunEndEncodedArray): (int, int) =
  ## Logical `(index, run)` pairs via one binary search for the first element
  ## and a forward walk of the run ends afterwards, so a sweep is O(n + runs)
  ## instead of a search per element.
  let nRuns = a.base.children[0].len
  if a.base.len > 0:
    var run = if a.base.offset == 0: 0 else: findRun(a.base, a.base.offset)
    var runEnd = runEndAt(a.base, run)
    var logical = int64(a.base.offset) # LCOV_EXCL_LINE inline iterator body
    for i in 0 ..< a.base.len:
      while run < nRuns - 1 and runEnd <= logical:
        run = cast[int](uint(run) + 1'u)
        runEnd = runEndAt(a.base, run)
      yield (i, run)
      logical = cast[int64](uint64(logical) + 1'u64)

iterator items*(a: RunEndEncodedArray): Value =
  ## Yields each logical element (each run value is expanded over its span).
  let vals = addr a.base.children[1] # borrow: `Array` copies deep-copy
  for i, run in runCursor(a):
    yield valueAt(vals[], run)

iterator pairs*(a: RunEndEncodedArray): (int, Value) =
  ## Yields `(index, run value)` pairs.
  let vals = addr a.base.children[1]
  for i, run in runCursor(a):
    yield (i, valueAt(vals[], run))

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
      runEnds[^1] = toValue(R(i + 1)) # LCOV_EXCL_LINE single-run encode; numRuns is 1
    else:
      vals.add v
      runEnds.add toValue(R(i + 1))
  var reArr = fromValues(newEmptyArray(dataType(arrowKind(R))), runEnds)
  reArr.name = "run_ends"
  var valArr = fromValues(a, vals)
  valArr.name = "values"
  result.base = newArrayFromBuffers(dataType(dtRunEndEncoded), a.len, @[],
                                    @[reArr, valArr])

{.pop.}
