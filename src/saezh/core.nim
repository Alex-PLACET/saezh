## The Arrow array object: buffers, children, dictionary and validation.

import std/[options]
import ./types, ./buffer, ./bitmap, ./cabi

type
  Array* = object
    ## Value-semantic Arrow array: assigning or copying deep-copies buffers,
    ## children and dictionary. Fields mirror the Arrow columnar layout.
    dtype*: DataType
    name*: string
    metadata*: seq[(string, string)]
    flags*: set[ArrowFlag]
    length*: int
    offset*: int
    nullCount*: int
    buffers*: seq[Buffer]
    children*: seq[Array]
    dict*: seq[Array]

# --- accessors --------------------------------------------------------------

proc dataType*(a: Array): DataType {.inline.} =
  ## Arrow logical type of this array.
  a.dtype
proc kind*(a: Array): DataTypeKind {.inline.} =
  ## Shorthand for `dataType(a).kind`.
  a.dtype.kind
proc len*(a: Array): int {.inline.} =
  ## Number of logical elements.
  a.length
proc `len=`*(a: var Array, v: int) {.inline.} =
  ## Raw length setter; does not resize buffers.
  a.length = v
proc offset*(a: Array): int {.inline.} =
  ## Logical start offset into the buffers; slices share buffers this way.
  a.offset
proc nullCount*(a: Array): int {.inline.} =
  ## Number of null slots (always 0 for union and run-end-encoded arrays).
  a.nullCount
proc `nullCount=`*(a: var Array, v: int) {.inline.} =
  ## Raw null-count setter used by incremental edits.
  a.nullCount = v
proc name*(a: Array): string {.inline.} =
  ## Field name, used by struct/record-batch layouts.
  a.name
proc `name=`*(a: var Array, v: string) {.inline.} =
  ## Sets the field name.
  a.name = v
proc metadata*(a: Array): seq[(string, string)] {.inline.} =
  ## Key/value metadata; also stores extension type names.
  a.metadata
proc `metadata=`*(a: var Array, v: seq[(string, string)]) {.inline.} =
  ## Replaces the metadata; any previously set extension name is lost.
  a.metadata = v
proc flags*(a: Array): set[ArrowFlag] {.inline.} =
  ## Arrow C ABI flags attached at import time.
  a.flags
proc `flags=`*(a: var Array, v: set[ArrowFlag]) {.inline.} =
  ## Replaces the Arrow C ABI flags.
  a.flags = v
proc isDictionary*(a: Array): bool {.inline.} =
  ## Whether this array is dictionary-encoded.
  a.dict.len > 0
proc buffers*(a: Array): lent seq[Buffer] {.inline.} =
  ## Raw buffers as a borrowed view; index 0 is validity, the rest are
  ## kind-specific (offsets, payload, views…).
  a.buffers
proc children*(a: Array): lent seq[Array] {.inline.} =
  ## Borrowed nested arrays: list values, struct fields, union members, REE parts.
  a.children
proc dictionary*(a: Array): lent Array {.inline.} =
  ## Borrowed dictionary values. Raises `ValueError` when the array is not
  ## dictionary-encoded.
  if a.dict.len == 0:
    raise newException(ValueError, "array is not dictionary-encoded")
  a.dict[0]

proc extensionName*(a: Array): string =
  ## `ARROW:extension:name` metadata value, or `""` when unset.
  for (k, v) in a.metadata:
    if k == "ARROW:extension:name":
      return v
  ""

proc setExtension*(a: var Array, name: string, extMetadata = "") =
  ## Sets the extension name and metadata, replacing any previous ones.
  var m: seq[(string, string)]
  for pair in a.metadata:
    if pair[0] != "ARROW:extension:name" and pair[0] != "ARROW:extension:metadata":
      m.add pair
  m.add ("ARROW:extension:name", name)
  m.add ("ARROW:extension:metadata", extMetadata)
  a.metadata = m

# --- kind predicates --------------------------------------------------------

# --- null count -------------------------------------------------------------

proc computeNullCount(a: Array): int =
  case a.dtype.kind
  of dtNull:
    a.length
  of dtSparseUnion, dtDenseUnion, dtRunEndEncoded:
    0
  else:
    if a.buffers.len == 0 or a.buffers[0].len == 0:
      0
    else:
      countClearBits(a.buffers[0].dataPtr, a.offset, a.length)

# --- construction -----------------------------------------------------------

proc validateBuffers(dtype: DataType, length, offset: int,
                     buffers: seq[Buffer], children: seq[Array],
                     hasDict: bool, dictKind: DataTypeKind) =
  let size = offset + length
  template fail(reason: string) =
    raise newException(ValueError,
      "invalid " & format(dtype) & " array: " & reason)
  template needBuffers(n: int) =
    if buffers.len != n:
      fail("expected " & $n & " buffers, got " & $buffers.len)
  template minBytes(idx, n: int) =
    if buffers[idx].len < n:
      fail("buffer " & $idx & " too small")
  template requireChildCount(n: int) =
    if children.len != n:
      fail("expected " & $n & " children, got " & $children.len)
  let k = dtype.kind
  if hasDict:
    if not isIntegerKind(k):
      fail("dictionary encoding requires an integer index type")
  case k
  of dtNull:
    needBuffers(0)
    requireChildCount(0)
  of dtBool:
    needBuffers(2)
    minBytes(1, (size + 7) shr 3)
    requireChildCount(0)
  of dtUInt8, dtInt8:
    needBuffers(2)
    minBytes(1, size)
    requireChildCount(0)
  of dtUInt16, dtInt16, dtFloat16:
    needBuffers(2)
    minBytes(1, size * 2)
    requireChildCount(0)
  of dtUInt32, dtInt32, dtFloat32, dtDateDays, dtTimeSeconds,
     dtTimeMilliseconds, dtIntervalMonths, dtDecimal32:
    needBuffers(2)
    minBytes(1, size * 4)
    requireChildCount(0)
  of dtUInt64, dtInt64, dtFloat64, dtDateMilliseconds, dtTimestampSeconds,
     dtTimestampMilliseconds, dtTimestampMicroseconds, dtTimestampNanoseconds,
     dtDurationSeconds, dtDurationMilliseconds, dtDurationMicroseconds,
     dtDurationNanoseconds, dtTimeMicroseconds, dtTimeNanoseconds,
     dtIntervalDaysTime, dtDecimal64:
    needBuffers(2)
    minBytes(1, size * 8)
    requireChildCount(0)
  of dtIntervalMonthDayNanoseconds, dtDecimal128:
    needBuffers(2)
    minBytes(1, size * 16)
    requireChildCount(0)
  of dtDecimal256:
    needBuffers(2)
    minBytes(1, size * 32)
    requireChildCount(0)
  of dtFixedSizeBinary:
    needBuffers(2)
    minBytes(1, size * byteWidth(dtype))
    requireChildCount(0)
  of dtString, dtBinary:
    needBuffers(3)
    minBytes(1, (size + 1) * 4)
    requireChildCount(0)
  of dtLargeString, dtLargeBinary:
    needBuffers(3)
    minBytes(1, (size + 1) * 8)
    requireChildCount(0)
  of dtStringView, dtBinaryView:
    if buffers.len < 3:
      fail("expected at least 3 buffers, got " & $buffers.len)
    minBytes(1, size * 16)
    requireChildCount(0)
  of dtList, dtMap, dtLargeList:
    needBuffers(2)
    let w = if k == dtLargeList: 8 else: 4
    minBytes(1, (size + 1) * w)
    requireChildCount(1)
    if k == dtMap:
      let entries = children[0]
      if entries.kind != dtStruct:
        fail("map entries must be a struct")
      if entries.children.len != 2:
        fail("map entries must have exactly 2 fields")
  of dtListView, dtLargeListView:
    needBuffers(3)
    let w = if k == dtLargeListView: 8 else: 4
    minBytes(1, size * w)
    minBytes(2, size * w)
    requireChildCount(1)
  of dtFixedSizeList:
    needBuffers(1)
    requireChildCount(1)
  of dtStruct:
    needBuffers(1)
  of dtSparseUnion:
    needBuffers(1)
    minBytes(0, size)
    if dtype.typeIds.len != children.len:
      fail("union type ids count does not match children count")
    for c in children:
      if c.length < size:
        fail("sparse union member shorter than offset + length")
  of dtDenseUnion:
    needBuffers(2)
    minBytes(0, size)
    minBytes(1, size * 4)
    if dtype.typeIds.len != children.len:
      fail("union type ids count does not match children count")
  of dtRunEndEncoded:
    needBuffers(0)
    requireChildCount(2)
    let re = children[0]
    if re.kind notin {dtInt16, dtInt32, dtInt64}:
      fail("run ends must be int16, int32 or int64")
    if re.nullCount != 0:
      fail("run ends must not contain nulls")
    if re.length != children[1].length:
      fail("run ends and values must have the same length")

proc newArrayFromBuffers*(dtype: DataType, length: int, buffers: sink seq[Buffer],
                          children: sink seq[Array] = @[],
                          dictionary = none(Array), offset = 0, name = "",
                          metadata: openArray[(string, string)] = [],
                          flags: set[ArrowFlag] = {},
                          nullCount = -1): Array =
  ## Wraps already-built buffers/children into an `Array`, validating buffer
  ## counts and minimum sizes against the Arrow layout. Sinks its arguments
  ## (no copy). Raises `ValueError("invalid <format> array: …")` on mismatch;
  ## `nullCount < 0` computes it from the validity bitmap.
  if length < 0 or offset < 0:
    raise newException(ValueError, "invalid array length or offset")
  let dictKind = if dictionary.isSome: dictionary.get.kind else: dtNull
  validateBuffers(dtype, length, offset, buffers, children,
                  dictionary.isSome, dictKind)
  result.dtype = dtype
  result.length = length
  result.offset = offset
  result.name = name
  result.metadata = @metadata
  result.flags = flags
  result.buffers = buffers
  result.children = children
  if dictionary.isSome:
    result.dict = @[dictionary.get]
  if nullCount >= 0:
    result.nullCount = nullCount
  else:
    result.nullCount = computeNullCount(result)

proc newEmptyArray*(dtype: DataType, children: sink seq[Array] = @[],
                    dictionary = none(Array), name = "",
                    metadata: openArray[(string, string)] = [],
                    flags: set[ArrowFlag] = {}): Array =
  ## Builds a length-0 array with the minimal valid buffers for `dtype`.
  ## Missing children are filled with null-typed defaults (and union type ids
  ## default to 0..n-1); pass `children`/`dictionary` to keep real types.
  var bufs: seq[Buffer]
  case dtype.kind
  of dtNull, dtRunEndEncoded:
    discard
  of dtStringView, dtBinaryView:
    bufs = @[newBuffer(0), newBuffer(0), newBuffer(0)]
  of dtString, dtBinary:
    bufs = @[newBuffer(0), toBuffer([0'i32]), newBuffer(0)]
  of dtLargeString, dtLargeBinary:
    bufs = @[newBuffer(0), toBuffer([0'i64]), newBuffer(0)]
  of dtList, dtMap:
    bufs = @[newBuffer(0), toBuffer([0'i32])]
  of dtLargeList:
    bufs = @[newBuffer(0), toBuffer([0'i64])]
  of dtListView:
    bufs = @[newBuffer(0), newBuffer(0), newBuffer(0)]
  of dtLargeListView:
    bufs = @[newBuffer(0), newBuffer(0), newBuffer(0)]
  of dtStruct, dtFixedSizeList:
    bufs = @[newBuffer(0)]
  of dtSparseUnion:
    bufs = @[newBuffer(0)]
  of dtDenseUnion:
    bufs = @[newBuffer(0), newBuffer(0)]
  else:
    bufs = @[newBuffer(0), newBuffer(0)]
  # Union arrays need one declared type id per member.
  var dt = dtype
  if dt.kind in {dtSparseUnion, dtDenseUnion} and dt.typeIds.len == 0 and
      children.len > 0:
    for i in 0 ..< children.len:
      dt.typeIds.add int8(i)
  var kids = children
  if dt.kind in {dtList, dtLargeList, dtListView, dtLargeListView,
                    dtFixedSizeList, dtStruct, dtMap, dtSparseUnion,
                    dtDenseUnion, dtRunEndEncoded} and kids.len == 0:
    case dtype.kind
    of dtList, dtLargeList, dtListView, dtLargeListView, dtFixedSizeList:
      kids = @[newEmptyArray(dataType(dtNull), name = "item")]
    of dtMap:
      kids = @[newEmptyArray(dataType(dtStruct),
        children = @[newEmptyArray(dataType(dtNull), name = "key"),
                     newEmptyArray(dataType(dtNull), name = "value")],
        name = "entries")]
    of dtRunEndEncoded:
      kids = @[newEmptyArray(dataType(dtInt32), name = "run_ends"),
               newEmptyArray(dataType(dtNull), name = "values")]
    else:
      discard
  result = newArrayFromBuffers(dt, 0, bufs, kids, dictionary, 0, name,
                               metadata, flags)

proc emptyLike*(a: Array): Array =
  ## Length-0 array with the same type tree, name, metadata and flags.
  var kids: seq[Array]
  for c in a.children:
    kids.add emptyLike(c)
  var dict = none(Array)
  if a.isDictionary:
    dict = some(emptyLike(a.dict[0]))
  result = newEmptyArray(a.dtype, kids, dict, a.name)
  result.metadata = a.metadata
  result.flags = a.flags

proc sameType*(a, b: Array): bool =
  ## Recursive type equality. Ignores names, metadata and flags, but compares
  ## the full `DataType` (including decimal scale and union type ids), child
  ## types and dictionary encoding, so different field names still match.
  if not (a.dtype == b.dtype):
    return false
  if a.isDictionary != b.isDictionary:
    return false
  if a.children.len != b.children.len:
    return false
  for i in 0 ..< a.children.len:
    if not sameType(a.children[i], b.children[i]):
      return false
  if a.isDictionary and not sameType(a.dict[0], b.dict[0]):
    return false
  true

proc materializeValidity*(a: var Array) =
  ## Ensures `buffers[0]` is a bitmap of `ceil((offset+length)/8)` bytes with all
  ## existing bits set to 1, when a null is about to be written.
  let needed = (a.offset + a.length + 7) shr 3
  if a.buffers.len == 0:
    return
  if a.buffers[0].len >= needed and a.buffers[0].len > 0:
    a.buffers[0].ensureOwned()
    return
  var bmp = newBuffer(needed)
  if needed > 0:
    for i in 0 ..< needed * 8:
      setBit(bmp.dataPtr, i, true)
  if a.buffers[0].len > 0:
    copyMem(bmp.dataPtr, a.buffers[0].dataPtr, min(a.buffers[0].len, needed))
  a.buffers[0] = bmp

proc prepareMutation*(a: var Array) =
  ## Prepares `a` for in-place range edits: copy-on-write every buffer and
  ## materialize a missing offset entry for length-0 imports. Raises
  ## `ValueError` for sliced (`offset != 0`) nested, dictionary, union and
  ## run-end-encoded arrays, whose children cannot be shifted safely.
  if a.dtype.kind in {dtList, dtLargeList, dtListView, dtLargeListView,
                      dtFixedSizeList, dtStruct, dtMap, dtDenseUnion,
                      dtSparseUnion, dtRunEndEncoded} and a.offset != 0:
    raise newException(ValueError,
      "cannot mutate a sliced " & format(a.dtype) & " array")
  if a.isDictionary and a.offset != 0:
    raise newException(ValueError,
      "cannot mutate a sliced " & format(a.dtype) & " array")
  for b in a.buffers.mitems:
    b.ensureOwned()
  # Length-0 imports may carry nil offset buffers: materialize a zero entry.
  case a.dtype.kind
  of dtString, dtBinary:
    if a.buffers.len >= 2 and a.buffers[1].len == 0:
      a.buffers[1] = toBuffer([0'i32])
  of dtLargeString, dtLargeBinary:
    if a.buffers.len >= 2 and a.buffers[1].len == 0:
      a.buffers[1] = toBuffer([0'i64])
  of dtList, dtMap:
    if a.buffers.len >= 2 and a.buffers[1].len == 0:
      a.buffers[1] = toBuffer([0'i32])
  of dtLargeList:
    if a.buffers.len >= 2 and a.buffers[1].len == 0:
      a.buffers[1] = toBuffer([0'i64])
  else:
    discard
  if a.dtype.kind in {dtDenseUnion, dtSparseUnion, dtRunEndEncoded}:
    discard
