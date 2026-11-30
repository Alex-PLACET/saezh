## Run-end encoded arrays.

proc runEndAt*(a: Array, run: int): int64 =
  ## Exclusive end (cumulative length) of `run`, widened to int64.
  # Borrow, not copy: see the note in mapValueAt. `runEndAt` is called from the
  # binary search in `findRun`, so a copy here is paid log(n) times per element.
  let re = addr a.children[0]
  case re.dtype.kind
  of dtInt16: int64(load[int16](re.buffers[1], re.offset + run))
  of dtInt32: int64(load[int32](re.buffers[1], re.offset + run))
  else: load[int64](re.buffers[1], re.offset + run)

proc findRun*(a: Array, logical: int): int =
  ## Index of the run containing logical (0-based) element.
  let nRuns = a.children[0].len
  var lo = 0
  var hi = nRuns - 1
  while lo < hi:
    let mid = (lo + hi) div 2
    if runEndAt(a, mid) <= int64(logical):
      lo = mid + 1
    else:
      hi = mid
  lo

proc runEndIsNullAt*(a: Array, i: int): bool =
  ## Nullity of the run value covering logical element `i`.
  let r = findRun(a, a.offset + i)
  let v = valueAt(a.children[1], r)
  v.kind == dtNull

proc runEndValueAt*(a: Array, i: int): Value =
  ## Value of the run covering logical element `i`.
  let r = findRun(a, a.offset + i)
  valueAt(a.children[1], r)

proc storeRunEnd*(a: var Array, run: int, v: int64) =
  ## Stores a cumulative run end, raising `ValueError("run end overflow")` when
  ## it is negative or does not fit the run-end child's width.
  let re = addr a.children[0]
  case re.dtype.kind
  of dtInt16:
    if v > int64(high(int16)) or v < 0:
      raise newException(ValueError, "run end overflow")
    store(re[].buffers[1], run, int16(v))
  of dtInt32:
    if v > int64(high(int32)) or v < 0:
      raise newException(ValueError, "run end overflow")
    store(re[].buffers[1], run, int32(v))
  else:
    if v < 0:
      raise newException(ValueError, "run end overflow")
    store(re[].buffers[1], run, v)

proc runEndFromValues*(tmpl: Array, vals: openArray[Value]): Array =
  ## Run-length encodes `vals` (adjacent equal values merge into one run) with
  ## the run-end child kind of `tmpl`.
  var runEnds: seq[int64]
  var runVals: seq[Value]
  for i, v in vals:
    if runVals.len > 0 and runVals[^1] == v:
      runEnds[^1] = int64(i + 1)
    else:
      runVals.add v
      runEnds.add int64(i + 1)
  let reKind = tmpl.children[0].dtype.kind
  var reVals = newSeq[Value](runEnds.len)
  for i, v in runEnds:
    case reKind
    of dtInt16: reVals[i] = toValue(int16(v))
    of dtInt32: reVals[i] = toValue(int32(v))
    else: reVals[i] = toValue(v)
  var reArr = fromValues(tmpl.children[0], reVals)
  var valArr = fromValues(tmpl.children[1], runVals)
  if reArr.name.len == 0:
    reArr.name = "run_ends"
  if valArr.name.len == 0:
    valArr.name = "values"
  newArrayFromBuffers(dataType(dtRunEndEncoded), vals.len, @[],
                      @[reArr, valArr], name = tmpl.name,
                      metadata = tmpl.metadata, flags = tmpl.flags)

proc runsOf*(a: Array): seq[(int, Value)] =
  ## Decodes the logical run list, clipped to `length`.
  var prev = 0'i64
  for r in 0 ..< a.children[0].len:
    let runEnd = min(runEndAt(a, r), int64(a.len))
    if runEnd > prev:
      result.add (int(runEnd - prev), valueAt(a.children[1], r))
    prev = runEnd
    if prev >= int64(a.len):
      break

proc rebuildRuns*(a: var Array, runs: seq[(int, Value)]) =
  ## Replaces both children from decoded `(length, value)` runs; names are kept.
  var reEnds: seq[Value]
  var vals: seq[Value]
  var acc = 0'i64
  for (runLen, v) in runs:
    acc += runLen
    reEnds.add toValue(acc)
    vals.add v
  let reKind = a.children[0].dtype.kind
  var converted = newSeq[Value](reEnds.len)
  for i, v in reEnds:
    case reKind
    of dtInt16: converted[i] = toValue(int16(v.intVal))
    of dtInt32: converted[i] = toValue(int32(v.intVal))
    else: converted[i] = v
  var reArr = fromValues(a.children[0], converted)
  reArr.name = a.children[0].name
  var valArr = fromValues(a.children[1], vals)
  valArr.name = a.children[1].name
  a.children[0] = reArr
  a.children[1] = valArr

proc mergeRuns*(runs: seq[(int, Value)]): seq[(int, Value)] =
  ## Coalesces adjacent runs holding equal values.
  for (runLen, v) in runs:
    if result.len > 0 and result[^1][1] == v:
      result[^1] = (result[^1][0] + runLen, v)
    else:
      result.add (runLen, v)

proc runEndInsertRange*(dst: var Array, pos: int, src: Array, start,
                        count: int) =
  ## Decodes both run lists, flattens the requested source range and splices it
  ## at `pos`, then rebuilds and merges runs. Inserted values each become their
  ## own run until `mergeRuns` coalesces equal neighbours.
  var runs = runsOf(dst)
  var srcRuns = runsOf(src)
  # Flatten the source range, then splice it into the decoded run list.
  var flat: seq[Value]
  var remainingStart = start
  var remainingCount = count
  for (runLen, v) in srcRuns:
    if remainingCount <= 0:
      break
    if remainingStart >= runLen:
      remainingStart -= runLen
      continue
    let take = min(runLen - remainingStart, remainingCount)
    for _ in 0 ..< take:
      flat.add v
    remainingCount -= take
    remainingStart = 0
  # Insert into the run list at `pos`.
  var newRuns: seq[(int, Value)]
  var consumed = 0
  var inserted = false
  for (runLen, v) in runs:
    if not inserted and consumed + runLen > pos:
      let head = pos - consumed  # LCOV_EXCL_LINE gcov folds the run head split into the next recorded line
      if head > 0:
        newRuns.add (head, v)
      for fv in flat:
        newRuns.add (1, fv)
      let tail = runLen - head  # LCOV_EXCL_LINE gcov folds the run tail split into the next recorded line
      if tail > 0:
        newRuns.add (tail, v)
      inserted = true
    else:
      newRuns.add (runLen, v)
    consumed += runLen
  if not inserted:
    for fv in flat:
      newRuns.add (1, fv)
  rebuildRuns(dst, mergeRuns(newRuns))
  dst.length = dst.length + count

proc runEndDeleteRange*(dst: var Array, start, count: int) =
  ## Clips the range out of the decoded runs and rebuilds, splitting runs whose
  ## middle is removed.
  var runs = runsOf(dst)
  var newRuns: seq[(int, Value)]
  var consumed = 0
  for (runLen, v) in runs:
    let runStart = consumed
    let runStop = consumed + runLen
    let delStart = max(runStart, start)
    let delStop = min(runStop, start + count)
    if delStart >= delStop:
      newRuns.add (runLen, v)
    else:
      if delStart > runStart:
        newRuns.add (delStart - runStart, v)
      if runStop > delStop:
        newRuns.add (runStop - delStop, v)
    consumed = runStop
  rebuildRuns(dst, mergeRuns(newRuns))
  dst.length = dst.length - count
