## Public type-erased Array API, built on the ops dispatcher.

import std/[strutils]
import saezh/[types, buffer, bitmap, value, core, ops]

export core

proc `[]`*(a: Array, i: int): Value =
  ## Logical element `i` as an owned `Value`; see `valueAt`.
  valueAt(a, i)
proc `[]`*(a: Array, i: BackwardsIndex): Value =
  ## Negative indexing: `a[^1]` is the last element.
  checkIndex(a, a.len - int(i))
  valueAt(a, a.len - int(i))

proc isNull*(a: Array, i: int): bool =
  ## Logical null check; see `isNullAt`.
  isNullAt(a, i)

iterator items*(a: Array): Value =
  ## Yields each logical element as an owned `Value`.
  for i in 0 ..< a.len:
    yield valueAt(a, i)

iterator pairs*(a: Array): (int, Value) =
  ## Yields `(index, value)` for each logical element.
  for i in 0 ..< a.len:
    yield (i, valueAt(a, i))

proc `[]=`*(a: var Array, i: int, v: Value) =
  ## Replaces element `i` by deleting then inserting, so it costs O(n) and
  ## works for every kind. Raises `IndexDefect`/`ValueError` as those do.
  checkIndex(a, i)
  let tmp = fromValues(a, [v])
  deleteRange(a, i, 1)
  insertRange(a, i, tmp, 0, 1)

proc add*(a: var Array, v: Value) =
  ## Appends one value, coercing it to `a`'s type (`ValueError` if impossible).
  let tmp = fromValues(a, [v])
  insertRange(a, a.len, tmp, 0, 1)

proc add*(a: var Array, vals: openArray[Value]) =
  ## Appends several values, coercing each to `a`'s type.
  if vals.len == 0:
    return
  let tmp = fromValues(a, vals)
  insertRange(a, a.len, tmp, 0, vals.len)

proc insert*(a: var Array, v: Value, i: int) =
  ## Inserts one value at logical `i`. Raises `IndexDefect` out of range and
  ## `ValueError` when the value cannot be represented in `a`'s type.
  let tmp = fromValues(a, [v])
  insertRange(a, i, tmp, 0, 1)

proc add*(a: var Array, src: Array) =
  ## Appends all of `src`; the types must match (`ValueError` otherwise).
  if src.len == 0:
    return
  insertRange(a, a.len, src, 0, src.len)

proc insert*(a: var Array, src: Array, i: int) =
  ## Inserts all of `src` at logical `i`; types must match.
  if src.len == 0:
    return
  insertRange(a, i, src, 0, src.len)

proc delete*(a: var Array, i: int) =
  ## Removes element `i`. Raises `IndexDefect` out of range.
  checkIndex(a, i)
  deleteRange(a, i, 1)

proc delete*(a: var Array, s: Slice[int]) =
  ## Removes the inclusive slice; an empty slice is a no-op. Raises
  ## `IndexDefect` when the slice extends past the end.
  if s.b > a.len - 1:
    raise newException(IndexDefect,
      "index " & $s.b & " not in 0 ..< " & $a.len)
  let start = s.a
  let count = s.b - s.a + 1
  if count <= 0:
    return
  deleteRange(a, start, count)

proc setLen*(a: var Array, n: int, fill = nullValue()) =
  ## Grows with `fill` or truncates to `n` elements. Raises `ValueError` for a
  ## negative length and `ValueError`/`IndexDefect` if `fill` is incompatible.
  if n < 0:
    raise newException(ValueError, "negative length")
  if n < a.len:
    deleteRange(a, n, a.len - n)
  elif n > a.len:
    var vals = newSeq[Value](n - a.len)
    for i in 0 ..< vals.len:
      vals[i] = fill
    add(a, vals)

proc `==`*(a, b: Array): bool =
  ## Deep logical equality; see `equalArrays`.
  equalArrays(a, b)

proc `$`*(a: Array): string =
  ## Renders logical elements as `[v1, v2, ...]` via each `Value`'s `$`.
  var parts: seq[string]
  for i in 0 ..< a.len:
    parts.add $valueAt(a, i)
  "[" & parts.join(", ") & "]"

proc `[]`*(a: Array, s: HSlice[int, int]): Array =
  ## Inclusive slice as a deep copy with adjusted offset/length/nullCount
  ## (Sparrow `slice`). Raises `IndexDefect` for an empty/negative start or an
  ## end past the last element.
  if s.b >= a.len or s.a < 0:
    raise newException(IndexDefect,
      "index " & $s.b & " not in 0 ..< " & $a.len)
  let start = s.a
  let count = max(0, s.b - s.a + 1)
  result = a
  result.offset = a.offset + start
  result.length = count
  result.nullCount = if a.dtype.kind in {dtNull}:
    count
  elif a.dtype.kind in {dtSparseUnion, dtDenseUnion, dtRunEndEncoded}:
    0
  else:
    if a.buffers.len > 0 and a.buffers[0].len > 0:
      countClearBits(a.buffers[0].dataPtr, a.offset + start, count)
    else:
      0

proc sliceInPlace*(a: var Array, start, stop: int) =
  ## Half-open in-place slice `[start, stop)`: adjusts offset/length/nullCount
  ## without copying, so it is also allowed on imported arrays. Raises
  ## `IndexDefect` for a negative or out-of-order/out-of-range bound.
  if start < 0 or stop < start or stop > a.len:
    raise newException(IndexDefect,
      "index " & $stop & " not in 0 ..< " & $(a.len + 1))
  let count = stop - start
  a.nullCount = if a.dtype.kind == dtNull:
    count
  elif a.dtype.kind in {dtSparseUnion, dtDenseUnion, dtRunEndEncoded}:
    0
  else:
    if a.buffers.len > 0 and a.buffers[0].len > 0:
      countClearBits(a.buffers[0].dataPtr, a.offset + start, count)
    else:
      0
  a.offset = a.offset + start
  a.length = count
