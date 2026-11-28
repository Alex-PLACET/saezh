## `VarBinaryArray[V, O]`: string / binary with 32- or 64-bit offsets.

proc newVarBinaryArray*[V: string | seq[byte]; O: int32 | int64](
    offsets: sink Buffer; data: sink Buffer; length: int;
    validity: sink Buffer = Buffer(); nullable = true; name = "";
    metadata: openArray[(string, string)] = []): VarBinaryArray[V, O] =
  ## Adopts existing offset and data buffers without copying; `offsets` must
  ## have `length + 1` entries pointing into `data`.
  var bufs = @[validity, offsets, data]
  result.base = newArrayFromBuffers(dataType(varBinaryKind(V, O)), length, bufs)
  result = withSchema(result, name, metadata, nullable)

proc buildVarBinary[V: string | seq[byte]; O: int32 | int64](
    values: openArray[Option[V]]; nullable: bool; name: string;
    metadata: openArray[(string, string)]): VarBinaryArray[V, O] =
  let k = varBinaryKind(V, O)
  let wide = O is int64
  var offsets = newBuffer((values.len + 1) * sizeof(O))
  var data = newBuffer(0)
  var validity = newBuffer(bytesForBits(values.len))
  var nulls = 0
  var off = 0'i64
  writeOffset(offsets, 0, 0, wide)
  for i, v in values:
    if v.isSome:
      setBit(validity.dataPtr, i, true)
      let s = v.get
      when V is string:
        if s.len > 0:
          data.add(s.toOpenArrayByte(0, s.len - 1))
      else:
        if s.len > 0:
          data.add(s)
      off = if wide: addOffsetChecked(off, s.len)
            else: int64(addOffsetChecked(int32(off), s.len))
    else:
      inc nulls
    writeOffset(offsets, i + 1, off, wide)
  var bufs = @[if nulls > 0: validity else: newBuffer(0), offsets, data]
  result.base = newArrayFromBuffers(dataType(k), values.len, bufs)
  result = withSchema(result, name, metadata, nullable)

proc newVarBinaryArray*[V: string | seq[byte]; O: int32 | int64](
    values: openArray[V]; validity: openArray[bool] = []; nullable = true;
    name = ""; metadata: openArray[(string, string)] = []): VarBinaryArray[V, O] =
  ## Builds from raw values; `validity[i] = false` marks a null.
  ##
  ## An empty `validity` means all valid; a length mismatch or a 32-bit offset
  ## overflow raises `ValueError`.
  checkValidity(validity, values.len)
  result = buildVarBinary[V, O](asOptions(values, validity), nullable, name,
                                metadata)

proc newVarBinaryArray*[V: string | seq[byte]; O: int32 | int64](
    values: openArray[Option[V]]; nullable = true; name = "";
    metadata: openArray[(string, string)] = []): VarBinaryArray[V, O] =
  ## Builds from optional values; `none(V)` becomes a null slot.
  result = buildVarBinary[V, O](values, nullable, name, metadata)

proc newStringArray*(values: openArray[string]; validity: openArray[bool] = [];
                     nullable = true; name = "";
                     metadata: openArray[(string, string)] = []): StringArray =
  ## Builds a 32-bit-offset UTF-8 string array (`dtString`).
  newVarBinaryArray[string, int32](values, validity, nullable, name, metadata)
proc newStringArray*(values: openArray[Option[string]]; nullable = true;
                     name = "";
                     metadata: openArray[(string, string)] = []): StringArray =
  ## Builds a 32-bit-offset string array from optional values.
  newVarBinaryArray[string, int32](values, nullable, name, metadata)
proc newLargeStringArray*(values: openArray[string];
                          validity: openArray[bool] = []; nullable = true;
                          name = "";
                          metadata: openArray[(string, string)] = []): LargeStringArray =
  ## Builds a 64-bit-offset string array (`dtLargeString`).
  newVarBinaryArray[string, int64](values, validity, nullable, name, metadata)
proc newLargeStringArray*(values: openArray[Option[string]]; nullable = true;
                          name = "";
                          metadata: openArray[(string, string)] = []): LargeStringArray =
  ## Builds a 64-bit-offset string array from optional values.
  newVarBinaryArray[string, int64](values, nullable, name, metadata)
proc newBinaryArray*(values: openArray[seq[byte]]; validity: openArray[bool] = [];
                     nullable = true; name = "";
                     metadata: openArray[(string, string)] = []): BinaryArray =
  ## Builds a 32-bit-offset binary array (`dtBinary`).
  newVarBinaryArray[seq[byte], int32](values, validity, nullable, name, metadata)
proc newBinaryArray*(values: openArray[Option[seq[byte]]]; nullable = true;
                     name = "";
                     metadata: openArray[(string, string)] = []): BinaryArray =
  ## Builds a 32-bit-offset binary array from optional values.
  newVarBinaryArray[seq[byte], int32](values, nullable, name, metadata)
proc newLargeBinaryArray*(values: openArray[seq[byte]];
                          validity: openArray[bool] = []; nullable = true;
                          name = "";
                          metadata: openArray[(string, string)] = []): LargeBinaryArray =
  ## Builds a 64-bit-offset binary array (`dtLargeBinary`).
  newVarBinaryArray[seq[byte], int64](values, validity, nullable, name, metadata)
proc newLargeBinaryArray*(values: openArray[Option[seq[byte]]]; nullable = true;
                          name = "";
                          metadata: openArray[(string, string)] = []): LargeBinaryArray =
  ## Builds a 64-bit-offset binary array from optional values.
  newVarBinaryArray[seq[byte], int64](values, nullable, name, metadata)

proc readValue[V: string | seq[byte]; O: int32 | int64](
    a: VarBinaryArray[V, O]; i: int): V =
  let physical = a.base.offset + i
  let lo = readOffset(a.base, physical)
  let hi = readOffset(a.base, physical + 1)
  when V is string:
    result = newString(int(hi - lo))
    if hi > lo:
      copyMem(addr result[0], offsetPtr(a.base.buffers[2].dataPtr, int(lo)),
              int(hi - lo))
  else:
    result = newSeq[byte](int(hi - lo))
    if hi > lo:
      copyMem(addr result[0], offsetPtr(a.base.buffers[2].dataPtr, int(lo)),
              int(hi - lo))

proc `[]`*[V: string | seq[byte]; O: int32 | int64](
    a: VarBinaryArray[V, O]; i: int): Option[V] =
  ## Copies out element `i`; `none` for null.
  ##
  ## Raises `IndexDefect` when out of range.
  checkIndex(a.base, i)
  if isNullAt(a.base, i):
    none(V)
  else:
    some(readValue(a, i))

{.push overflowChecks: off.}
  # Header arithmetic stays plain: offsets are validated at construction
  # and stored arithmetic on them must not cost a per-element `jo`.

# --- read header ------------------------------------------------------------

type VarBinaryReadHeader*[O: int32 | int64] = object
  ## Zero-copy snapshot of a string/binary array: offset entry of logical
  ## element 0, the data buffer and the validity bits. Valid while `a` is
  ## unmodified.
  offsets*: ptr UncheckedArray[O]
  data*: pointer
  length*: int
  validity*: ValidityBits

template readHeader*[V: string | seq[byte]; O: int32 | int64](
    a: VarBinaryArray[V, O]): VarBinaryReadHeader[O] =
  ## Header for repeated `bytesAt` / `isNull`; hoist it out of hot loops.
  block:
    var h: VarBinaryReadHeader[O]
    h.length = a.base.len
    h.offsets = cast[ptr UncheckedArray[O]](
      offsetPtr(a.base.buffers[1].dataPtr, a.base.offset * sizeof(O)))
    h.data = a.base.buffers[2].dataPtr
    h.validity = validityBitsAt(a.base, 0)
    h

template unsafeIsNull*[O: int32 | int64](h: VarBinaryReadHeader[O];
                                        i: int): bool =
  ## Unchecked twin of `isNull`: no bounds check; `i` must be in
  ## `0 ..< h.length`.
  isNullBit(h.validity, i)

template isNull*[O: int32 | int64](h: VarBinaryReadHeader[O]; i: int): bool =
  ## True when element `i` is null; `IndexDefect` when out of range.
  block:
    let index = i
    checkHeaderIndex(index, h.length)
    unsafeIsNull(h, index)

template unsafeBytesLen*[O: int32 | int64](h: VarBinaryReadHeader[O];
                                          i: int): int =
  ## Unchecked byte length of element `i`: `unsafeBytesAt(i).len` without
  ## materializing the `openArray`, which keeps the loop vectorizable.
  #
  # Subtract in the offset width, then widen: widening first makes GCC emit a
  # 4-lane sign-extend chain (0.22 ns/element); subtracting in `O` keeps it a
  # single 16-byte vector op (0.11 ns/element). Unsigned difference first, so
  # valid nonnegative lengths beyond 4 GiB survive on 64-bit offsets; the
  # bitcast is exact because the difference fits `int`.
  # `i + 1` in unsigned arithmetic: this template expands in the caller, where
  # overflow checks may be on and would add a `jo` per element.
  when O is int32:
    int(cast[uint32](h.offsets[cast[int](uint(i) + 1'u)]) -
        cast[uint32](h.offsets[i]))
  else:
    headerOffsetSpan(h.offsets[i], h.offsets[cast[int](uint(i) + 1'u)])

iterator validIndices*[O: int32 | int64](h: VarBinaryReadHeader[O]): int =
  ## Valid element indices; skips nulls a validity byte at a time.
  for i in validIndices(h.validity.bits, h.validity.shift, h.length):
    yield i

template bytesLen*[O: int32 | int64](h: VarBinaryReadHeader[O]; i: int): int =
  ## Byte length of element `i`; `IndexDefect` when out of range.
  block:
    let index = i
    checkHeaderIndex(index, h.length)
    unsafeBytesLen(h, index)

template unsafeBytesAt*[O: int32 | int64](h: VarBinaryReadHeader[O];
                                         i: int): untyped =
  ## Unchecked twin of `bytesAt`: no bounds check; `i` must be in
  ## `0 ..< h.length`.
  block:
    let lo = int(h.offsets[i]) # LCOV_EXCL_LINE template body
    let hi = int(h.offsets[i + 1]) # LCOV_EXCL_LINE template body
    cast[ptr UncheckedArray[byte]](h.data).toOpenArray(lo, hi - 1) # LCOV_EXCL_LINE template body

template bytesAt*[O: int32 | int64](h: VarBinaryReadHeader[O]; # LCOV_EXCL_LINE template header
    i: int): untyped =
  ## Zero-copy bytes of element `i` (empty values yield an empty openArray).
  block:
    let index = i
    checkHeaderIndex(index, h.length)
    unsafeBytesAt(h, index)

template bytesAt*[V: string | seq[byte]; O: int32 | int64](
    a: VarBinaryArray[V, O]; i: int): untyped =
  ## Zero-copy `openArray[byte]` view of element `i`'s payload.
  ##
  ## Valid only while the array's data buffer is alive and unmodified.
  block:
    checkIndex(a.base, i)
    let physical = a.base.offset + i
    let lo = readOffset(a.base, physical)
    let hi = readOffset(a.base, physical + 1)
    cast[ptr UncheckedArray[byte]](a.base.buffers[2].dataPtr).toOpenArray(
      int(lo), max(int(hi) - 1, int(lo)))

iterator items*[V: string | seq[byte]; O: int32 | int64](
    a: VarBinaryArray[V, O]): Option[V] =
  ## Iterates elements as options; each item is a fresh copy.
  for i in 0 ..< a.base.len:
    yield a[i]

iterator pairs*[V: string | seq[byte]; O: int32 | int64](
    a: VarBinaryArray[V, O]): (int, Option[V]) =
  ## Iterates `(index, value)` pairs.
  for i in 0 ..< a.base.len:
    yield (i, a[i])

proc zeroNullValues*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O]) =
  ## Null slots become zero-length; data buffer shrinks accordingly.
  let wide = O is int64
  var newOffsets = newBuffer((a.base.len + 1) * sizeof(O))
  var data = newBuffer(0)
  writeOffset(newOffsets, 0, 0, wide)
  var off = 0'i64
  for i in 0 ..< a.base.len:
    if not isNullAt(a.base, i):
      let v = readValue(a, i)
      when V is string:
        if v.len > 0:
          data.add(v.toOpenArrayByte(0, v.len - 1))
      else:
        if v.len > 0:
          data.add(v)
      off += v.len
    writeOffset(newOffsets, i + 1, off, wide)
  a.base.buffers[1] = newOffsets
  a.base.buffers[2] = data

proc `[]=`*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O]; i: int; v: Option[V]) =
  ## Replaces element `i`; raises `IndexDefect` when out of range.
  checkIndex(a.base, i)
  var tmp = buildVarBinary[V, O]([v], nullable = false, name = "", metadata = [])
  deleteRange(a.base, i, 1)
  insertRange(a.base, i, tmp.base, 0, 1)

proc `[]=`*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O]; i: int; v: V) =
  ## Replaces element `i` with a non-null value.
  a[i] = some(v)

proc setNull*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O]; i: int) =
  ## Marks element `i` null.
  a[i] = none(V)

# Append hot path: a var-binary array always has three buffers, and every new
# offset has passed `addOffsetChecked`, so index/overflow/range checks are
# redundant here.
{.push boundChecks: off, overflowChecks: off, rangeChecks: off.}
proc appendVarBinary[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O]; v: V; valid: bool) =
  ## Appends one slot in place: payload bytes, next offset, validity bit.
  ## `add` uses this so an append neither builds a temp array nor copies `v`.
  ## Buffer writes copy foreign storage first (`setLen`, `store`,
  ## `materializeValidity`); `prepareMutation` is only needed for the missing
  ## offsets entry of a length-0 import.
  if a.base.buffers[1].len == 0:
    prepareMutation(a.base)
  let physical = a.base.offset + a.base.len
  var off = load[O](a.base.buffers[1], physical) # LCOV_EXCL_LINE inlined offset load folded into the branch above
  # Payload first: an offset overflow must leave the array untouched.
  if valid and v.len > 0:
    let newOff = addOffsetChecked(off, v.len)
    a.base.buffers[2].setLen(max(int(off) + v.len, a.base.buffers[2].len))
    copyMem(offsetPtr(a.base.buffers[2].dataPtr, int(off)), unsafeAddr v[0],
            v.len)
    off = newOff
  appendValidity(a.base, valid)
  a.base.buffers[1].setLen(max((physical + 2) * sizeof(O),
                               a.base.buffers[1].len))
  store(a.base.buffers[1], physical + 1, off)
  inc a.base.length
{.pop.}

proc checkAppendFits[V: string | seq[byte]; O: int32 | int64](
    a: VarBinaryArray[V, O]; bytes: int) =
  ## Raises before a batch append whose payload would overflow the offsets, so
  ## a failed batch leaves the array untouched.
  let off = if a.base.buffers[1].len == 0: 0'i64
            else: readOffset(a.base, a.base.offset + a.base.len)
  when O is int64:
    discard addOffsetChecked(off, bytes)
  else:
    discard addOffsetChecked(int32(off), bytes)

proc add*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O]; v: Option[V]) =
  ## Appends one optional value (`none` appends a null).
  if v.isSome: a.appendVarBinary(v.get, true)
  else: a.appendVarBinary(default(V), false)

proc add*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O]; v: V) =
  ## Appends one non-null value.
  a.appendVarBinary(v, true)

proc add*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O]; vals: openArray[Option[V]]) =
  ## Appends several optional values; empty input is a no-op.
  var bytes = 0
  for v in vals:
    if v.isSome: bytes += v.get.len
  a.checkAppendFits(bytes)
  for v in vals:
    a.add(v)

proc add*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O]; vals: openArray[V]) =
  ## Appends several non-null values.
  var bytes = 0
  for v in vals:
    bytes += v.len
  a.checkAppendFits(bytes)
  for v in vals:
    a.appendVarBinary(v, true)

proc insert*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O]; v: Option[V]; i: int) =
  ## Inserts one optional value before index `i`.
  var tmp = buildVarBinary[V, O]([v], nullable = false, name = "", metadata = [])
  insertRange(a.base, i, tmp.base, 0, 1)

proc insert*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O]; v: V; i: int) =
  ## Inserts one non-null value before index `i`.
  a.insert(some(v), i)

proc insert*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O]; vals: openArray[Option[V]]; i: int) =
  ## Inserts several optional values before index `i`; empty input is a no-op.
  if vals.len == 0:
    return
  var tmp = buildVarBinary[V, O](vals, nullable = false, name = "", metadata = [])
  insertRange(a.base, i, tmp.base, 0, vals.len)

proc insert*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O]; vals: openArray[V]; i: int) =
  ## Inserts several non-null values before index `i`.
  a.insert(asOptions(vals), i)

proc setLen*[V: string | seq[byte]; O: int32 | int64](
    a: var VarBinaryArray[V, O]; n: int; fill: Option[V] = none(V)) =
  ## Resizes to `n`, growing with `fill` (null by default).
  ##
  ## Raises `ValueError` for a negative length.
  resizeWith(a, n, fill)

{.pop.}
