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

const
  extensionNameKey = "ARROW:extension:name"
  extensionMetadataKey = "ARROW:extension:metadata"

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
    if k == extensionNameKey:
      return v
  ""

proc setExtension*(a: var Array, name: string, extMetadata = "") =
  ## Sets the extension name and metadata, replacing any previous ones.
  var m: seq[(string, string)]
  for pair in a.metadata:
    if pair[0] != extensionNameKey and pair[0] != extensionMetadataKey:
      m.add pair
  m.add (extensionNameKey, name)
  m.add (extensionMetadataKey, extMetadata)
  a.metadata = m

# --- kind predicates --------------------------------------------------------

# --- null count -------------------------------------------------------------

proc computeNullCount*(a: Array): int =
  ## Nulls in `a`'s current `offset`/`length` window.
  case a.dtype.kind
  of dtNull:
    a.length
  of unionKinds, dtRunEndEncoded:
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
      "invalid " & format(dtype) & " array: " &
          reason) # LCOV_EXCL_LINE validator error-message line
  template minBytes(idx, n: int) =
    if buffers[idx].len < n:
      fail("buffer " & $idx & " too small")
  template requireChildCount(n: int) =
    if children.len != n:
      fail("expected " & $n & " children, got " & $children.len)
  const fixedWidthKinds = primitiveKinds - {dtBool}
  let k = dtype.kind
  if hasDict:
    if not isIntegerKind(k):
      fail("dictionary encoding requires an integer index type")
  let problem = bufferCountError(k, buffers.len)
  if problem.len > 0:
    fail(problem)
  case k
  of dtNull:
    requireChildCount(0)
  of dtBool:
    minBytes(1, bytesForBits(size))
    requireChildCount(0)
  of fixedWidthKinds:
    minBytes(1, size * byteWidth(dtype))
    requireChildCount(0)
  of varBinaryKinds:
    minBytes(1, (size + 1) * offsetWidth(k))
    requireChildCount(0)
  of viewKinds:
    minBytes(1, size * viewSize)
    requireChildCount(0)
  of dtList, dtMap, dtLargeList:
    let w = offsetWidth(k)
    minBytes(1, (size + 1) * w)
    requireChildCount(1)
    if k == dtMap:
      let entries = children[0]
      if entries.kind != dtStruct:
        fail("map entries must be a struct")
      if entries.children.len != 2:
        fail("map entries must have exactly 2 fields")
  of dtListView, dtLargeListView:
    let w = offsetWidth(k)
    minBytes(1, size * w)
    minBytes(2, size * w)
    requireChildCount(1)
  of dtFixedSizeList:
    requireChildCount(1)
  of dtStruct:
    discard
  of dtSparseUnion:
    minBytes(0, size)
    if dtype.typeIds.len != children.len:
      fail("union type ids count does not match children count")
    for c in children:
      if c.length < size:
        fail("sparse union member shorter than offset + length")
  of dtDenseUnion:
    minBytes(0, size)
    minBytes(1, size * sizeof(int32))
    if dtype.typeIds.len != children.len:
      fail("union type ids count does not match children count")
  of dtRunEndEncoded:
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

const offsetKinds = varBinaryKinds + {dtList, dtLargeList, dtMap}
  ## Kinds whose buffer 1 is a cumulative offset vector.

proc zeroOffsets(k: DataTypeKind): Buffer =
  ## The single zero offset entry a length-0 offset-based array needs.
  if offsetWidth(k) == sizeof(int64): toBuffer([0'i64]) else: toBuffer([0'i32])

proc newEmptyArray*(dtype: DataType, children: sink seq[Array] = @[],
                    dictionary = none(Array), name = "",
                    metadata: openArray[(string, string)] = [],
                    flags: set[ArrowFlag] = {}): Array =
  ## Builds a length-0 array with the minimal valid buffers for `dtype`.
  ## Missing children are filled with null-typed defaults (and union type ids
  ## default to 0..n-1); pass `children`/`dictionary` to keep real types.
  var bufs = newSeq[Buffer](bufferCount(dtype.kind))
  if dtype.kind in offsetKinds:
    bufs[1] = zeroOffsets(dtype.kind)
  # Union arrays need one declared type id per member.
  var dt = dtype
  if dt.kind.isUnionKind and dt.typeIds.len == 0 and children.len > 0:
    for i in 0 ..< children.len:
      dt.typeIds.add int8(i)
  var kids = children
  if kids.len == 0:
    case dtype.kind
    of listKinds:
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
  let needed = bytesForBits(a.offset + a.length)
  if a.buffers.len == 0:
    return
  if a.buffers[0].len >= needed and a.buffers[0].len > 0:
    a.buffers[0].ensureOwned()
    return
  var bmp = newBuffer(needed)
  for i in 0 ..< needed * bitsPerByte:
    setBit(bmp.dataPtr, i, true)
  if a.buffers[0].len > 0:
    copyMem(bmp.dataPtr, a.buffers[0].dataPtr, min(a.buffers[0].len, needed))
  a.buffers[0] = bmp

proc prepareMutation*(a: var Array) =
  ## Prepares `a` for in-place range edits: copy-on-write every buffer and
  ## materialize a missing offset entry for length-0 imports. Raises
  ## `ValueError` for sliced (`offset != 0`) nested, dictionary, union and
  ## run-end-encoded arrays, whose children cannot be shifted safely.
  if a.offset != 0 and (a.dtype.kind in nestedKinds or a.isDictionary):
    raise newException(ValueError,
      "cannot mutate a sliced " & format(a.dtype) & " array")
  for b in a.buffers.mitems:
    b.ensureOwned()
  # Length-0 imports may carry nil offset buffers: materialize a zero entry.
  if a.dtype.kind in offsetKinds and a.buffers.len >= 2 and a.buffers[1].len == 0:
    a.buffers[1] = zeroOffsets(a.dtype.kind)
