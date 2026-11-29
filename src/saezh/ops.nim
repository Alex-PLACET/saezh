## Kind dispatch: element access, construction from values, range edits.
##
## Family implementations live in `ops/*.nim`, `include`d so that they can all
## call each other (mutually recursive kinds: list of struct, union of lists…).

import std/[options]
import saezh/[types, buffer, bitmap, value, core, bigint, float16]

# Forward declarations of the dispatcher entry points.
proc isNullAt*(a: Array, i: int): bool {.inline.}
  ## Whether logical element `i` is null. This is the *logical* nullity: for
  ## unions the selected member's, for run-end-encoded the run value's, for
  ## dictionaries a null key *or* a null dictionary value. Raises `IndexDefect`
  ## when `i` is out of range and `ValueError` for a bad dictionary key.
proc valueAt*(a: Array, i: int): Value
  ## Reads logical element `i` into an owned `Value` (strings/bytes are copied).
  ## Null slots, null union members, null runs and null dictionary values all
  ## yield `nullValue()`. Raises `IndexDefect` out of range and `ValueError` on
  ## malformed views or dictionary keys.
proc fromValues*(tmpl: Array, vals: openArray[Value]): Array
  ## Builds a new array of `tmpl`'s type from logical values, coercing payloads
  ## (int/uint/float cross-conversion, decimal rescaling) and copying `tmpl`'s
  ## name/metadata/flags. Raises `ValueError` for incompatible payload kinds or
  ## values outside the target range.
proc insertRange*(dst: var Array, pos: int, src: Array, start, count: int)
  ## Inserts `src[start ..< start+count]` at logical `pos`, shifting
  ## buffers/offsets and updating `length`/`nullCount` incrementally. `src` must
  ## have the same type (`ValueError` otherwise); raises `IndexDefect` for a bad
  ## `pos`/source range and `ValueError` when `dst` is sliced and nested.
proc deleteRange*(dst: var Array, start, count: int)
  ## Removes `count` elements at `start`, shifting trailing buffers/offsets down
  ## and decrementing `length`/`nullCount`. Raises `IndexDefect` out of range and
  ## `ValueError` when `dst` is a sliced nested/union/REE array.
proc equalArrays*(a, b: Array): bool
  ## Deep logical equality: same type (via `sameType`), same length, same
  ## logical values and nulls. Fixed-width non-dictionary payloads compare
  ## byte-wise as a fast path; nested/union/dictionary/REE go through `valueAt`.
proc unionFromValue*(tmpl: Array, typeId: int8, v: Value): Array
  ## One-element union of member `typeId`: dense appends only to that member,
  ## sparse pads every other member with a null. Raises `ValueError` when the
  ## id is not declared.

proc arrayValues*(tmpl: Array, vals: openArray[Value]): Array {.inline.} =
  ## `fromValues` under a name usable from the family files (array.nim's
  ## `add` is not visible here: it imports this module).
  ## fromValues(tmpl, vals)

proc appendValues*(a: var Array, vals: openArray[Value]) =
  ## Appends `vals` to `a`, coercing each payload to `a`'s type.
  ## Raises `ValueError` when a value is incompatible or out of range.
  if vals.len == 0:
    return
  let tmp = fromValues(a, vals)
  insertRange(a, a.len, tmp, 0, vals.len)
proc compactDictionary*(a: var Array)
  ## Drops unreferenced dictionary entries and remaps keys.

proc addOffsetChecked*[O: int32 | int64](base: O, delta: int): O =
  ## Adds `delta` to an Arrow offset, raising `ValueError("offset overflow")`
  ## instead of wrapping when the result leaves `O`'s range.
  ##
  ## The addition is done with overflow checks disabled so that the range test
  ## itself decides: `high(int64) + 1` must raise `ValueError`, not a
  ## `OverflowDefect` from the intermediate arithmetic.
  let b = int64(base)
  let d = int64(delta)
  # A delta of the opposite sign can never overflow, and same-sign addition
  # overflows exactly when the result's sign flips.
  if (d > 0 and b > int64(high(O)) - d) or
      (d < 0 and b < int64(low(O)) - d):
    raise newException(ValueError, "offset overflow")
  O(b + d)

proc checkIndex*(a: Array, i: int) {.inline.} =
  ## Raises `IndexDefect` unless `0 <= i < a.len`.
  if i < 0 or i >= a.len:
    raise newException(IndexDefect, "index " & $i & " not in 0 ..< " & $a.len)

proc checkRange*(a: Array, start, count: int) =
  ## Raises `IndexDefect` unless `[start, start+count)` lies within `a`.
  if start < 0 or count < 0 or start + count > a.len:
    raise newException(IndexDefect,
      "index " & $start & " not in 0 ..< " & $a.len)

# --- generic helpers --------------------------------------------------------

proc validityAt(a: Array, physical: int): bool {.inline.} =
  if a.buffers.len == 0 or a.buffers[0].len == 0:
    return true
  getBit(a.buffers[0].dataPtr, physical)

proc bitCount(a: Array, start, n: int): int =
  if a.buffers.len == 0 or a.buffers[0].len == 0 or n <= 0:
    return 0
  countClearBits(a.buffers[0].dataPtr, start, n)

# --- raw fixed-width payload copy ------------------------------------------

proc kindIntPayload(k: DataTypeKind): bool =
  k in {dtInt8, dtInt16, dtInt32, dtInt64, dtUInt8, dtUInt16, dtUInt32,
        dtUInt64, dtDateDays, dtDateMilliseconds, dtTimestampSeconds,
        dtTimestampMilliseconds, dtTimestampMicroseconds, dtTimestampNanoseconds,
        dtTimeSeconds, dtTimeMilliseconds, dtTimeMicroseconds,
        dtTimeNanoseconds, dtDurationSeconds, dtDurationMilliseconds,
        dtDurationMicroseconds, dtDurationNanoseconds, dtIntervalMonths}

proc kindUIntPayload(k: DataTypeKind): bool =
  k in {dtUInt8, dtUInt16, dtUInt32, dtUInt64}

proc kindFloatPayload(k: DataTypeKind): bool =
  k in {dtFloat16, dtFloat32, dtFloat64}

proc kindBinaryPayload(k: DataTypeKind): bool =
  k in {dtString, dtLargeString, dtStringView, dtBinary, dtLargeBinary,
        dtBinaryView, dtFixedSizeBinary}

proc kindDecimalPayload(k: DataTypeKind): bool =
  k in {dtDecimal32, dtDecimal64, dtDecimal128, dtDecimal256}

proc kindListPayload(k: DataTypeKind): bool =
  k in {dtList, dtLargeList, dtListView, dtLargeListView, dtFixedSizeList}

proc payloadCompatible(target: DataTypeKind, v: Value): bool =
  ## Whether `v` can be stored in an array of kind `target`, ignoring ranges.
  if v.kind == dtNull:
    return true
  # Numeric payloads are interchangeable: an integer target accepts any
  # integer Value, and a float Value as long as it is integral and in range
  # (checked by the writer). This matches Arrow's C++ `Cast` behaviour for
  # scalar writes and avoids surprising rejections in `add`/`[]=`.
  if target.kindIntPayload and
      (kindIntPayload(v.kind) or kindUIntPayload(v.kind) or
       kindFloatPayload(v.kind)):
    return true
  if target.kindUIntPayload and
      (kindIntPayload(v.kind) or kindUIntPayload(v.kind) or
       kindFloatPayload(v.kind)):
    return true
  if target == dtBool and v.kind == dtBool:
    return true
  if target.kindFloatPayload and kindFloatPayload(v.kind):
    return true
  if target.kindBinaryPayload and kindBinaryPayload(v.kind):
    return true
  if target.kindDecimalPayload and kindDecimalPayload(v.kind):
    return true
  if target == dtIntervalDaysTime and v.kind == dtIntervalDaysTime:
    return true
  if target == dtIntervalMonthDayNanoseconds and
      v.kind == dtIntervalMonthDayNanoseconds:
    return true
  if target.kindListPayload and kindListPayload(v.kind):
    return true
  if target == dtStruct and v.kind == dtStruct:
    return true
  if target == dtMap and v.kind == dtMap:
    return true
  false

proc rawInt(v: Value): int64 =
  case v.kind
  of dtUInt8, dtUInt16, dtUInt32, dtUInt64: int64(v.uintVal)
  else: v.intVal

proc fitsInt64(target: DataTypeKind, x: int64): bool =
  case target
  of dtInt8: x >= int64(low(int8)) and x <= int64(high(int8))
  of dtUInt8: x >= 0 and x <= int64(high(uint8))
  of dtInt16: x >= int64(low(int16)) and x <= int64(high(int16))
  of dtUInt16: x >= 0 and x <= int64(high(uint16))
  of dtInt32: x >= int64(low(int32)) and x <= int64(high(int32))
  of dtUInt32: x >= 0 and x <= int64(high(uint32))
  of dtInt64, dtDateDays, dtDateMilliseconds, dtTimestampSeconds,
     dtTimestampMilliseconds, dtTimestampMicroseconds, dtTimestampNanoseconds,
     dtTimeSeconds, dtTimeMilliseconds, dtTimeMicroseconds, dtTimeNanoseconds,
     dtDurationSeconds, dtDurationMilliseconds, dtDurationMicroseconds,
     dtDurationNanoseconds, dtIntervalMonths:
    true
  of dtUInt64: x >= 0
  else: true

proc fitsUInt64(target: DataTypeKind, u: uint64): bool =
  case target
  of dtUInt8: u <= uint64(high(uint8))
  of dtUInt16: u <= uint64(high(uint16))
  of dtUInt32: u <= uint64(high(uint32))
  of dtUInt64: true
  of dtInt8: u <= uint64(high(int8))
  of dtInt16: u <= uint64(high(int16))
  of dtInt32: u <= uint64(high(int32))
  of dtInt64, dtDateDays, dtDateMilliseconds, dtTimestampSeconds,
     dtTimestampMilliseconds, dtTimestampMicroseconds, dtTimestampNanoseconds,
     dtTimeSeconds, dtTimeMilliseconds, dtTimeMicroseconds, dtTimeNanoseconds,
     dtDurationSeconds, dtDurationMilliseconds, dtDurationMicroseconds,
     dtDurationNanoseconds, dtIntervalMonths:
    u <= uint64(high(int64))
  else: true

proc rangeError(v: Value, target: DataType): ref ValueError =
  newException(ValueError,
    "value " & $v & " out of range for " & format(target))

proc rescaleDecimal(v: Value, targetScale: int): Int256 =
  var x = v.decVal
  if v.decScale < targetScale:
    x = mulPow10(x, targetScale - v.decScale)
  elif v.decScale > targetScale:
    x = divPow10(x, v.decScale - targetScale)
  x

# --- shared fixed-width write/read ------------------------------------------

proc writeFixedPayload(dst: var Buffer, index: int, target: DataType,
                       v: Value) =
  ## Stores one scalar payload for a fixed-width kind (range-checked).
  let w = byteWidth(target)
  let off = index * w
  if v.kind == dtNull:
    zeroMem(offsetPtr(dst.dataPtr, off), w)
    return
  case target.kind
  of dtBool:
    setBit(dst.dataPtr, index, v.boolVal)
  of dtInt8, dtInt16, dtInt32, dtInt64, dtDateDays, dtDateMilliseconds,
     dtTimestampSeconds, dtTimestampMilliseconds, dtTimestampMicroseconds,
     dtTimestampNanoseconds, dtTimeSeconds, dtTimeMilliseconds,
     dtTimeMicroseconds, dtTimeNanoseconds, dtDurationSeconds,
     dtDurationMilliseconds, dtDurationMicroseconds, dtDurationNanoseconds,
     dtIntervalMonths:
    var x: int64
    if v.kind in {dtUInt8, dtUInt16, dtUInt32, dtUInt64}:
      if not fitsUInt64(target.kind, v.uintVal):
        raise rangeError(v, target)
      x = int64(v.uintVal)
    elif v.kind in {dtFloat16, dtFloat32, dtFloat64}:
      # Range-check *before* converting: casting an out-of-range float to an
      # integer is undefined behaviour.
      if v.floatVal < -9.2233720368547758e18 or
          v.floatVal >= 9.2233720368547758e18:
        raise rangeError(v, target)
      x = int64(v.floatVal)
      if v.floatVal != float64(x):
        # Fractional values would silently lose information.
        raise rangeError(v, target)
      if not fitsInt64(target.kind, x):
        raise rangeError(v, target)
    else:
      x = v.intVal
      if not fitsInt64(target.kind, x):
        raise rangeError(v, target)
    case target.kind
    of dtInt8:
      var y = int8(x)
      copyMem(offsetPtr(dst.dataPtr, off), addr y, 1)
    of dtInt16:
      var y = int16(x)
      copyMem(offsetPtr(dst.dataPtr, off), addr y, 2)
    of dtInt32, dtDateDays, dtTimeSeconds, dtTimeMilliseconds,
       dtIntervalMonths:
      var y = int32(x)
      copyMem(offsetPtr(dst.dataPtr, off), addr y, 4)
    else:
      var y = x
      copyMem(offsetPtr(dst.dataPtr, off), addr y, 8)
  of dtUInt8, dtUInt16, dtUInt32, dtUInt64:
    var u: uint64
    if v.kind in {dtUInt8, dtUInt16, dtUInt32, dtUInt64}:
      if not fitsUInt64(target.kind, v.uintVal):
        raise rangeError(v, target)
      u = v.uintVal
    elif v.kind in {dtFloat16, dtFloat32, dtFloat64}:
      # Same ordering rule as the signed case: reject out-of-range floats before
      # the conversion, then reject fractions.
      if v.floatVal < 0 or v.floatVal >= 1.8446744073709552e19:
        raise rangeError(v, target)
      u = uint64(v.floatVal)
      if v.floatVal != float64(u):
        raise rangeError(v, target)
      if not fitsUInt64(target.kind, u):
        raise rangeError(v, target)
    else:
      if v.intVal < 0:
        raise rangeError(v, target)
      u = uint64(v.intVal)
      if not fitsUInt64(target.kind, u):
        raise rangeError(v, target)
    case target.kind
    of dtUInt8:
      var y = uint8(u)
      copyMem(offsetPtr(dst.dataPtr, off), addr y, 1)
    of dtUInt16:
      var y = uint16(u)
      copyMem(offsetPtr(dst.dataPtr, off), addr y, 2)
    of dtUInt32:
      var y = uint32(u)
      copyMem(offsetPtr(dst.dataPtr, off), addr y, 4)
    else:
      var y = u
      copyMem(offsetPtr(dst.dataPtr, off), addr y, 8)
  of dtFloat16:
    var y = toFloat16(float32(v.floatVal))
    copyMem(offsetPtr(dst.dataPtr, off), addr y, 2)
  of dtFloat32:
    var y = float32(v.floatVal)
    copyMem(offsetPtr(dst.dataPtr, off), addr y, 4)
  of dtFloat64:
    var y = v.floatVal
    copyMem(offsetPtr(dst.dataPtr, off), addr y, 8)
  of dtDecimal32, dtDecimal64, dtDecimal128, dtDecimal256:
    let scaled = rescaleDecimal(v, target.scale)
    case target.kind
    of dtDecimal32:
      if scaled < toInt256(int64(low(int32))) or
          toInt256(int64(high(int32))) < scaled:
        raise rangeError(v, target)
      var y = int32(toInt64(scaled))
      copyMem(offsetPtr(dst.dataPtr, off), addr y, 4)
    of dtDecimal64:
      if scaled < toInt256(int64(low(int64))) or
          toInt256(int64(high(int64))) < scaled:
        raise rangeError(v, target)
      var y = toInt64(scaled)
      copyMem(offsetPtr(dst.dataPtr, off), addr y, 8)
    of dtDecimal128:
      var y = toInt128(scaled)
      copyMem(offsetPtr(dst.dataPtr, off), addr y, 16)
    else:
      var y = scaled
      copyMem(offsetPtr(dst.dataPtr, off), addr y, 32)
  of dtIntervalDaysTime:
    var y = v.daysTimeVal
    copyMem(offsetPtr(dst.dataPtr, off), addr y, 8)
  of dtIntervalMonthDayNanoseconds:
    var y = v.mdnVal
    copyMem(offsetPtr(dst.dataPtr, off), addr y, 16)
  of dtFixedSizeBinary:
    if v.bytesVal.len != byteWidth(target):
      raise newException(ValueError,
        "cannot store " & $v.bytesVal.len & "-byte value in " & format(target) & " array")
    if byteWidth(target) > 0:
      copyMem(offsetPtr(dst.dataPtr, off), unsafeAddr v.bytesVal[0], byteWidth(target))
  else:
    raise newException(ValueError,
      "cannot store " & $v.kind & " value in " & format(target) & " array")

proc readFixedPayload(a: Array, physical: int): Value =
  let target = a.dtype
  let off = physical * byteWidth(target)
  let p = offsetPtr(a.buffers[1].dataPtr, off)
  case target.kind
  of dtBool:
    result = Value(kind: dtBool, boolVal: getBit(a.buffers[1].dataPtr, physical))
  of dtInt8:
    var y: int8
    copyMem(addr y, p, 1)
    result = Value(kind: dtInt8, intVal: int64(y))
  of dtInt16:
    var y: int16
    copyMem(addr y, p, 2)
    result = Value(kind: dtInt16, intVal: int64(y))
  of dtInt32:
    var y: int32
    copyMem(addr y, p, 4)
    result = Value(kind: dtInt32, intVal: int64(y))
  of dtInt64:
    var y: int64
    copyMem(addr y, p, 8)
    result = Value(kind: dtInt64, intVal: y)
  of dtUInt8:
    var y: uint8
    copyMem(addr y, p, 1)
    result = Value(kind: dtUInt8, uintVal: uint64(y))
  of dtUInt16:
    var y: uint16
    copyMem(addr y, p, 2)
    result = Value(kind: dtUInt16, uintVal: uint64(y))
  of dtUInt32:
    var y: uint32
    copyMem(addr y, p, 4)
    result = Value(kind: dtUInt32, uintVal: uint64(y))
  of dtUInt64:
    var y: uint64
    copyMem(addr y, p, 8)
    result = Value(kind: dtUInt64, uintVal: y)
  of dtFloat16:
    var y: Float16
    copyMem(addr y, p, 2)
    result = Value(kind: dtFloat16, floatVal: float64(toFloat32(y)))
  of dtFloat32:
    var y: float32
    copyMem(addr y, p, 4)
    result = Value(kind: dtFloat32, floatVal: float64(y))
  of dtFloat64:
    var y: float64
    copyMem(addr y, p, 8)
    result = Value(kind: dtFloat64, floatVal: y)
  of dtDateDays:
    var y: int32
    copyMem(addr y, p, 4)
    result = Value(kind: dtDateDays, intVal: int64(y))
  of dtDateMilliseconds:
    var y: int64
    copyMem(addr y, p, 8)
    result = Value(kind: dtDateMilliseconds, intVal: y)
  of dtTimeSeconds:
    var y: int32
    copyMem(addr y, p, 4)
    result = Value(kind: dtTimeSeconds, intVal: int64(y))
  of dtTimeMilliseconds:
    var y: int32
    copyMem(addr y, p, 4)
    result = Value(kind: dtTimeMilliseconds, intVal: int64(y))
  of dtTimeMicroseconds:
    var y: int64
    copyMem(addr y, p, 8)
    result = Value(kind: dtTimeMicroseconds, intVal: y)
  of dtTimeNanoseconds:
    var y: int64
    copyMem(addr y, p, 8)
    result = Value(kind: dtTimeNanoseconds, intVal: y)
  of dtDurationSeconds:
    var y: int64
    copyMem(addr y, p, 8)
    result = Value(kind: dtDurationSeconds, intVal: y)
  of dtDurationMilliseconds:
    var y: int64
    copyMem(addr y, p, 8)
    result = Value(kind: dtDurationMilliseconds, intVal: y)
  of dtDurationMicroseconds:
    var y: int64
    copyMem(addr y, p, 8)
    result = Value(kind: dtDurationMicroseconds, intVal: y)
  of dtDurationNanoseconds:
    var y: int64
    copyMem(addr y, p, 8)
    result = Value(kind: dtDurationNanoseconds, intVal: y)
  of dtTimestampSeconds:
    var y: int64
    copyMem(addr y, p, 8)
    result = Value(kind: dtTimestampSeconds, intVal: y)
  of dtTimestampMilliseconds:
    var y: int64
    copyMem(addr y, p, 8)
    result = Value(kind: dtTimestampMilliseconds, intVal: y)
  of dtTimestampMicroseconds:
    var y: int64
    copyMem(addr y, p, 8)
    result = Value(kind: dtTimestampMicroseconds, intVal: y)
  of dtTimestampNanoseconds:
    var y: int64
    copyMem(addr y, p, 8)
    result = Value(kind: dtTimestampNanoseconds, intVal: y)
  of dtIntervalMonths:
    var y: int32
    copyMem(addr y, p, 4)
    result = Value(kind: dtIntervalMonths, intVal: int64(y))
  of dtIntervalDaysTime:
    var y: DaysTimeInterval
    copyMem(addr y, p, 8)
    result = Value(kind: dtIntervalDaysTime, daysTimeVal: y)
  of dtIntervalMonthDayNanoseconds:
    var y: MonthDayNanoInterval
    copyMem(addr y, p, 16)
    result = Value(kind: dtIntervalMonthDayNanoseconds, mdnVal: y)
  of dtDecimal32:
    var y: int32
    copyMem(addr y, p, 4)
    result = Value(kind: dtDecimal32, decVal: toInt256(int64(y)),
                   decScale: target.scale)
  of dtDecimal64:
    var y: int64
    copyMem(addr y, p, 8)
    result = Value(kind: dtDecimal64, decVal: toInt256(y),
                   decScale: target.scale)
  of dtDecimal128:
    var y: Int128
    copyMem(addr y, p, 16)
    result = Value(kind: dtDecimal128, decVal: toInt256(y),
                   decScale: target.scale)
  of dtDecimal256:
    var y: Int256
    copyMem(addr y, p, 32)
    result = Value(kind: dtDecimal256, decVal: y, decScale: target.scale)
  of dtFixedSizeBinary:
    var s = newString(byteWidth(target))
    if byteWidth(target) > 0:
      copyMem(addr s[0], p, byteWidth(target))
    result = Value(kind: dtFixedSizeBinary, bytesVal: s)
  else:
    raise newException(ValueError,
      "not a fixed-width payload kind: " & $target.kind)

# --- family implementations -------------------------------------------------

# Family files are included so they share this module's scope and can call
# each other (mutually recursive kinds: list of struct, union of lists…).
include saezh/ops/fixed
include saezh/ops/varbinary
include saezh/ops/views
include saezh/ops/nested
include saezh/ops/union
include saezh/ops/dictionary
include saezh/ops/runend

# --- dispatcher -------------------------------------------------------------

proc isNullAt*(a: Array, i: int): bool {.inline.} =
  ## Dispatches per kind; see the forward declaration for semantics.
  checkIndex(a, i)
  case a.dtype.kind
  of dtNull:
    true
  of dtSparseUnion, dtDenseUnion:
    unionIsNullAt(a, i)
  of dtRunEndEncoded:
    runEndIsNullAt(a, i)
  else:
    if a.isDictionary:
      let key = readFixedKey(a, i)
      if key < 0:
        return true
      if key >= a.dict[0].len:
        raise newException(ValueError, "dictionary key out of range")
      let v = valueAt(a.dict[0], key)
      if v.kind == dtNull:
        return true
      return false
    not validityAt(a, a.offset + i)

proc valueAt*(a: Array, i: int): Value =
  ## Dispatches per kind; see the forward declaration for semantics.
  checkIndex(a, i)
  case a.dtype.kind
  of dtNull:
    nullValue()
  of dtSparseUnion, dtDenseUnion:
    unionValueAt(a, i)
  of dtRunEndEncoded:
    runEndValueAt(a, i)
  of dtBool, dtUInt8, dtInt8, dtUInt16, dtInt16, dtUInt32, dtInt32,
     dtUInt64, dtInt64, dtFloat16, dtFloat32, dtFloat64, dtDateDays,
     dtDateMilliseconds, dtTimestampSeconds, dtTimestampMilliseconds,
     dtTimestampMicroseconds, dtTimestampNanoseconds, dtTimeSeconds,
     dtTimeMilliseconds, dtTimeMicroseconds, dtTimeNanoseconds,
     dtDurationSeconds, dtDurationMilliseconds, dtDurationMicroseconds,
     dtDurationNanoseconds, dtIntervalMonths, dtIntervalDaysTime,
     dtIntervalMonthDayNanoseconds, dtDecimal32, dtDecimal64, dtDecimal128,
     dtDecimal256, dtFixedSizeBinary:
    if a.isDictionary:
      let key = readFixedKey(a, i)
      if key < 0:
        return nullValue()
      if key >= a.dict[0].len:
        raise newException(ValueError, "dictionary key out of range")
      let v = valueAt(a.dict[0], key)
      if v.kind == dtNull:
        return nullValue()
      return v
    if not validityAt(a, a.offset + i):
      return nullValue()
    readFixedPayload(a, a.offset + i)
  of dtString, dtLargeString, dtBinary, dtLargeBinary:
    varBinaryValueAt(a, i)
  of dtStringView, dtBinaryView:
    viewValueAt(a, i)
  of dtList, dtLargeList, dtListView, dtLargeListView, dtFixedSizeList:
    listValueAt(a, i)
  of dtStruct:
    structValueAt(a, i)
  of dtMap:
    mapValueAt(a, i)

proc fromValues*(tmpl: Array, vals: openArray[Value]): Array =
  ## Dispatches per kind; see the forward declaration for semantics.
  case tmpl.dtype.kind
  of dtNull:
    newNullFromValues(tmpl, vals)
  of dtBool, dtUInt8, dtInt8, dtUInt16, dtInt16, dtUInt32, dtInt32,
     dtUInt64, dtInt64, dtFloat16, dtFloat32, dtFloat64, dtDateDays,
     dtDateMilliseconds, dtTimestampSeconds, dtTimestampMilliseconds,
     dtTimestampMicroseconds, dtTimestampNanoseconds, dtTimeSeconds,
     dtTimeMilliseconds, dtTimeMicroseconds, dtTimeNanoseconds,
     dtDurationSeconds, dtDurationMilliseconds, dtDurationMicroseconds,
     dtDurationNanoseconds, dtIntervalMonths, dtIntervalDaysTime,
     dtIntervalMonthDayNanoseconds, dtDecimal32, dtDecimal64, dtDecimal128,
     dtDecimal256, dtFixedSizeBinary:
    if tmpl.isDictionary:
      dictionaryFromValues(tmpl, vals)
    else:
      fixedFromValues(tmpl, vals)
  of dtString, dtLargeString, dtBinary, dtLargeBinary:
    varBinaryFromValues(tmpl, vals)
  of dtStringView, dtBinaryView:
    viewFromValues(tmpl, vals)
  of dtList, dtLargeList, dtListView, dtLargeListView, dtFixedSizeList:
    listFromValues(tmpl, vals)
  of dtStruct:
    structFromValues(tmpl, vals)
  of dtMap:
    mapFromValues(tmpl, vals)
  of dtSparseUnion, dtDenseUnion:
    unionFromValues(tmpl, vals)
  of dtRunEndEncoded:
    runEndFromValues(tmpl, vals)

proc insertRange*(dst: var Array, pos: int, src: Array, start, count: int) =
  ## Dispatches per kind; see the forward declaration for semantics.
  if count == 0:
    if pos < 0 or pos > dst.len:
      raise newException(IndexDefect,
        "index " & $pos & " not in 0 ..< " & $(dst.len + 1))
    return
  checkRange(src, start, count)
  if pos < 0 or pos > dst.len:
    raise newException(IndexDefect,
      "index " & $pos & " not in 0 ..< " & $(dst.len + 1))
  if not sameType(dst, src):
    raise newException(ValueError,
      "cannot insert " & format(src.dtype) & " into " & format(dst.dtype) & " array")
  prepareMutation(dst)
  case dst.dtype.kind
  of dtNull:
    insertNullRange(dst, pos, src, start, count)
  of dtBool, dtUInt8, dtInt8, dtUInt16, dtInt16, dtUInt32, dtInt32,
     dtUInt64, dtInt64, dtFloat16, dtFloat32, dtFloat64, dtDateDays,
     dtDateMilliseconds, dtTimestampSeconds, dtTimestampMilliseconds,
     dtTimestampMicroseconds, dtTimestampNanoseconds, dtTimeSeconds,
     dtTimeMilliseconds, dtTimeMicroseconds, dtTimeNanoseconds,
     dtDurationSeconds, dtDurationMilliseconds, dtDurationMicroseconds,
     dtDurationNanoseconds, dtIntervalMonths, dtIntervalDaysTime,
     dtIntervalMonthDayNanoseconds, dtDecimal32, dtDecimal64, dtDecimal128,
     dtDecimal256, dtFixedSizeBinary:
    if dst.isDictionary:
      dictionaryInsertRange(dst, pos, src, start, count)
    else:
      fixedInsertRange(dst, pos, src, start, count)
  of dtString, dtLargeString, dtBinary, dtLargeBinary:
    varBinaryInsertRange(dst, pos, src, start, count)
  of dtStringView, dtBinaryView:
    viewInsertRange(dst, pos, src, start, count)
  of dtList, dtLargeList, dtListView, dtLargeListView, dtFixedSizeList:
    listInsertRange(dst, pos, src, start, count)
  of dtStruct:
    structInsertRange(dst, pos, src, start, count)
  of dtMap:
    mapInsertRange(dst, pos, src, start, count)
  of dtSparseUnion, dtDenseUnion:
    unionInsertRange(dst, pos, src, start, count)
  of dtRunEndEncoded:
    runEndInsertRange(dst, pos, src, start, count)

proc deleteRange*(dst: var Array, start, count: int) =
  ## Dispatches per kind; see the forward declaration for semantics.
  if count == 0:
    if start < 0 or start > dst.len:
      raise newException(IndexDefect,
        "index " & $start & " not in 0 ..< " & $(dst.len + 1))
    return
  checkRange(dst, start, count)
  prepareMutation(dst)
  case dst.dtype.kind
  of dtNull:
    deleteNullRange(dst, start, count)
  of dtBool, dtUInt8, dtInt8, dtUInt16, dtInt16, dtUInt32, dtInt32,
     dtUInt64, dtInt64, dtFloat16, dtFloat32, dtFloat64, dtDateDays,
     dtDateMilliseconds, dtTimestampSeconds, dtTimestampMilliseconds,
     dtTimestampMicroseconds, dtTimestampNanoseconds, dtTimeSeconds,
     dtTimeMilliseconds, dtTimeMicroseconds, dtTimeNanoseconds,
     dtDurationSeconds, dtDurationMilliseconds, dtDurationMicroseconds,
     dtDurationNanoseconds, dtIntervalMonths, dtIntervalDaysTime,
     dtIntervalMonthDayNanoseconds, dtDecimal32, dtDecimal64, dtDecimal128,
     dtDecimal256, dtFixedSizeBinary:
    if dst.isDictionary:
      dictionaryDeleteRange(dst, start, count)
    else:
      fixedDeleteRange(dst, start, count)
  of dtString, dtLargeString, dtBinary, dtLargeBinary:
    varBinaryDeleteRange(dst, start, count)
  of dtStringView, dtBinaryView:
    viewDeleteRange(dst, start, count)
  of dtList, dtLargeList, dtListView, dtLargeListView, dtFixedSizeList:
    listDeleteRange(dst, start, count)
  of dtStruct:
    structDeleteRange(dst, start, count)
  of dtMap:
    mapDeleteRange(dst, start, count)
  of dtSparseUnion, dtDenseUnion:
    unionDeleteRange(dst, start, count)
  of dtRunEndEncoded:
    runEndDeleteRange(dst, start, count)

proc equalArrays*(a, b: Array): bool =
  ## See the forward declaration for semantics.
  if not sameType(a, b) or a.len != b.len:
    return false
  if a.nullCount != b.nullCount:
    return false
  # Fast path: fixed-width payloads compare byte-wise per element.
  if (a.dtype.kind.isPrimitiveKind or a.dtype.kind == dtBool) and
      not a.isDictionary and not b.isDictionary:
    let w = if a.dtype.kind == dtBool: 1 else: byteWidth(a.dtype)
    for i in 0 ..< a.len:
      let nullA = not validityAt(a, a.offset + i)
      let nullB = not validityAt(b, b.offset + i)
      if nullA != nullB:
        return false
      if not nullA:
        if a.dtype.kind == dtBool:
          if getBit(a.buffers[1].dataPtr, a.offset + i) !=
              getBit(b.buffers[1].dataPtr, b.offset + i):
            return false
        else:
          let pa = offsetPtr(a.buffers[1].dataPtr, (a.offset + i) * w)
          let pb = offsetPtr(b.buffers[1].dataPtr, (b.offset + i) * w)
          if cmpMem(pa, pb, w) != 0:
            return false
    return true
  for i in 0 ..< a.len:
    if not (valueAt(a, i) == valueAt(b, i)):
      return false
  true
