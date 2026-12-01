## Arrow data types, format strings and temporal/decimal wrapper types.

import std/[strutils, times]
import ./float16, ./bigint

type
  DataTypeKind* = enum
    ## Physical Arrow type tag. Declaration order is part of the public contract
    ## (Sparrow parity); do not reorder.
    dtNull, dtBool, dtUInt8, dtInt8, dtUInt16, dtInt16, dtUInt32, dtInt32,
    dtUInt64, dtInt64, dtFloat16, dtFloat32, dtFloat64, dtString, dtLargeString,
    dtBinary, dtLargeBinary, dtList, dtLargeList, dtListView, dtLargeListView,
    dtFixedSizeList, dtStruct, dtMap, dtStringView, dtBinaryView, dtDenseUnion,
    dtSparseUnion, dtRunEndEncoded, dtDecimal32, dtDecimal64, dtDecimal128,
    dtDecimal256, dtFixedSizeBinary, dtDateDays, dtDateMilliseconds,
    dtTimestampSeconds, dtTimestampMilliseconds, dtTimestampMicroseconds,
    dtTimestampNanoseconds, dtTimeSeconds, dtTimeMilliseconds,
    dtTimeMicroseconds, dtTimeNanoseconds, dtDurationSeconds,
    dtDurationMilliseconds, dtDurationMicroseconds, dtDurationNanoseconds,
    dtIntervalMonths, dtIntervalDaysTime, dtIntervalMonthDayNanoseconds

  DataType* = object
    ## A kind plus the parameters relevant to it (`byteWidth`, `listSize`,
    ## `precision`/`scale`, `timezone`, `typeIds`); irrelevant fields are ignored
    ## by equality.
    kind*: DataTypeKind
    byteWidth*: int
    listSize*: int
    precision*: int
    scale*: int
    timezone*: string
    typeIds*: seq[int8]

  DateDays* = distinct int32
    ## Days since the Unix epoch.
  DateMilliseconds* = distinct int64
    ## Milliseconds since the Unix epoch.
  TimeSeconds* = distinct int32
    ## Time of day in seconds since midnight.
  TimeMilliseconds* = distinct int32
    ## Time of day in milliseconds since midnight.
  TimeMicroseconds* = distinct int64
    ## Time of day in microseconds since midnight.
  TimeNanoseconds* = distinct int64
    ## Time of day in nanoseconds since midnight.
  DurationSeconds* = distinct int64
    ## Duration in seconds.
  DurationMilliseconds* = distinct int64
    ## Duration in milliseconds.
  DurationMicroseconds* = distinct int64
    ## Duration in microseconds.
  DurationNanoseconds* = distinct int64
    ## Duration in nanoseconds.
  TimestampSeconds* = distinct int64
    ## Instant in seconds since the Unix epoch.
  TimestampMilliseconds* = distinct int64
    ## Instant in milliseconds since the Unix epoch.
  TimestampMicroseconds* = distinct int64
    ## Instant in microseconds since the Unix epoch.
  TimestampNanoseconds* = distinct int64
    ## Instant in nanoseconds since the Unix epoch.
  IntervalMonths* = distinct int32
    ## Calendar interval in months.

  DaysTimeInterval* = object
    ## Arrow DAY_TIME interval: whole days plus milliseconds.
    days*: int32
    milliseconds*: int32

  MonthDayNanoInterval* = object
    ## Arrow MONTH_DAY_NANO interval: months, days and nanoseconds kept separate.
    months*: int32
    days*: int32
    nanoseconds*: int64

  Decimal*[T: int32 | int64 | Int128 | Int256] = object
    value*: T
    scale*: int

  PrimitiveType* = bool | int8 | int16 | int32 | int64 | uint8 | uint16 |
    uint32 | uint64 | Float16 | float32 | float64 | DateDays |
    DateMilliseconds | TimeSeconds | TimeMilliseconds | TimeMicroseconds |
    TimeNanoseconds | DurationSeconds | DurationMilliseconds |
    DurationMicroseconds | DurationNanoseconds | TimestampSeconds |
    TimestampMilliseconds | TimestampMicroseconds | TimestampNanoseconds |
    IntervalMonths | DaysTimeInterval | MonthDayNanoInterval

  DictKey* = int8 | uint8 | int16 | uint16 | int32 | uint32 | int64 | uint64

proc `==`*(a, b: DataType): bool =
  if a.kind != b.kind:
    return false
  case a.kind
  of dtFixedSizeBinary:
    a.byteWidth == b.byteWidth
  of dtFixedSizeList:
    a.listSize == b.listSize
  of dtDecimal32, dtDecimal64, dtDecimal128, dtDecimal256:
    a.precision == b.precision and a.scale == b.scale
  of dtTimestampSeconds, dtTimestampMilliseconds, dtTimestampMicroseconds,
     dtTimestampNanoseconds:
    a.timezone == b.timezone
  of dtDenseUnion, dtSparseUnion:
    a.typeIds == b.typeIds
  else:
    true

proc dataType*(kind: DataTypeKind): DataType =
  ## A `DataType` of `kind` with default parameters.
  result.kind = kind

proc format*(dt: DataType): string =
  ## Arrow C-interface format string for `dt`; round-trips through `parseFormat`.
  case dt.kind
  of dtNull: result = "n"
  of dtBool: result = "b"
  of dtUInt8: result = "C"
  of dtInt8: result = "c"
  of dtUInt16: result = "S"
  of dtInt16: result = "s"
  of dtUInt32: result = "I"
  of dtInt32: result = "i"
  of dtUInt64: result = "L"
  of dtInt64: result = "l"
  of dtFloat16: result = "e"
  of dtFloat32: result = "f"
  of dtFloat64: result = "g"
  of dtString: result = "u"
  of dtLargeString: result = "U"
  of dtBinary: result = "z"
  of dtLargeBinary: result = "Z"
  of dtStringView: result = "vu"
  of dtBinaryView: result = "vz"
  of dtDateDays: result = "tdD"
  of dtDateMilliseconds: result = "tdm"
  of dtTimestampSeconds: result = "tss:" & dt.timezone
  of dtTimestampMilliseconds: result = "tsm:" & dt.timezone
  of dtTimestampMicroseconds: result = "tsu:" & dt.timezone
  of dtTimestampNanoseconds: result = "tsn:" & dt.timezone
  of dtDurationSeconds: result = "tDs"
  of dtDurationMilliseconds: result = "tDm"
  of dtDurationMicroseconds: result = "tDu"
  of dtDurationNanoseconds: result = "tDn"
  of dtIntervalMonths: result = "tiM"
  of dtIntervalDaysTime: result = "tiD"
  of dtIntervalMonthDayNanoseconds: result = "tin"
  of dtTimeSeconds: result = "tts"
  of dtTimeMilliseconds: result = "ttm"
  of dtTimeMicroseconds: result = "ttu"
  of dtTimeNanoseconds: result = "ttn"
  of dtList: result = "+l"
  of dtLargeList: result = "+L"
  of dtListView: result = "+vl"
  of dtLargeListView: result = "+vL"
  of dtFixedSizeList: result = "+w:" & $dt.listSize
  of dtStruct: result = "+s"
  of dtMap: result = "+m"
  of dtRunEndEncoded: result = "+r"
  of dtFixedSizeBinary: result = "w:" & $dt.byteWidth
  of dtDenseUnion:
    var ids: seq[string]
    for id in dt.typeIds:
      ids.add $id
    result = "+ud:" & ids.join(",")
  of dtSparseUnion:
    var ids: seq[string]
    for id in dt.typeIds:
      ids.add $id
    result = "+us:" & ids.join(",")
  of dtDecimal32, dtDecimal64, dtDecimal128, dtDecimal256:
    result = "d:" & $dt.precision & "," & $dt.scale
    case dt.kind
    of dtDecimal32: result.add ",32"
    of dtDecimal64: result.add ",64"
    of dtDecimal128: discard
    of dtDecimal256: result.add ",256"
    else: discard

proc `$`*(dt: DataType): string = format(dt)

proc parseUInt(s: string): int =
  if s.len == 0:
    raise newException(ValueError, "")
  var x = 0
  for c in s:
    if c < '0' or c > '9':
      raise newException(ValueError, "")
    x = x * 10 + (ord(c) - ord('0'))
    if x < 0:
      raise newException(ValueError, "")
  x

proc parseFormat*(fmt: string): DataType =
  ## Parses an Arrow C-interface format string. Raises `ValueError` for unknown
  ## formats, malformed parameters, or out-of-range values.
  template bad() =
    raise newException(ValueError, "invalid format string '" & fmt & "'")
  if fmt.len == 0:
    bad()
  elif fmt.len == 1:
    case fmt[0]
    of 'n': result = dataType(dtNull)
    of 'b': result = dataType(dtBool)
    of 'C': result = dataType(dtUInt8)
    of 'c': result = dataType(dtInt8)
    of 'S': result = dataType(dtUInt16)
    of 's': result = dataType(dtInt16)
    of 'I': result = dataType(dtUInt32)
    of 'i': result = dataType(dtInt32)
    of 'L': result = dataType(dtUInt64)
    of 'l': result = dataType(dtInt64)
    of 'e': result = dataType(dtFloat16)
    of 'f': result = dataType(dtFloat32)
    of 'g': result = dataType(dtFloat64)
    of 'u': result = dataType(dtString)
    of 'U': result = dataType(dtLargeString)
    of 'z': result = dataType(dtBinary)
    of 'Z': result = dataType(dtLargeBinary)
    else: bad()
  elif fmt == "vu":
    result = dataType(dtStringView)
  elif fmt == "vz":
    result = dataType(dtBinaryView)
  elif fmt == "+l":
    result = dataType(dtList)
  elif fmt == "+L":
    result = dataType(dtLargeList)
  elif fmt == "+s":
    result = dataType(dtStruct)
  elif fmt == "+m":
    result = dataType(dtMap)
  elif fmt == "+r":
    result = dataType(dtRunEndEncoded)
  elif fmt == "+vl":
    result = dataType(dtListView)
  elif fmt == "+vL":
    result = dataType(dtLargeListView)
  elif fmt == "tdD":
    result = dataType(dtDateDays)
  elif fmt == "tdm":
    result = dataType(dtDateMilliseconds)
  elif fmt == "tDs":
    result = dataType(dtDurationSeconds)
  elif fmt == "tDm":
    result = dataType(dtDurationMilliseconds)
  elif fmt == "tDu":
    result = dataType(dtDurationMicroseconds)
  elif fmt == "tDn":
    result = dataType(dtDurationNanoseconds)
  elif fmt == "tiM":
    result = dataType(dtIntervalMonths)
  elif fmt == "tiD":
    result = dataType(dtIntervalDaysTime)
  elif fmt == "tin":
    result = dataType(dtIntervalMonthDayNanoseconds)
  elif fmt == "tts":
    result = dataType(dtTimeSeconds)
  elif fmt == "ttm":
    result = dataType(dtTimeMilliseconds)
  elif fmt == "ttu":
    result = dataType(dtTimeMicroseconds)
  elif fmt == "ttn":
    result = dataType(dtTimeNanoseconds)
  elif fmt.startsWith("tss:"):
    result.kind = dtTimestampSeconds
    result.timezone = fmt[4 .. ^1]
  elif fmt.startsWith("tsm:"):
    result.kind = dtTimestampMilliseconds
    result.timezone = fmt[4 .. ^1]
  elif fmt.startsWith("tsu:"):
    result.kind = dtTimestampMicroseconds
    result.timezone = fmt[4 .. ^1]
  elif fmt.startsWith("tsn:"):
    result.kind = dtTimestampNanoseconds
    result.timezone = fmt[4 .. ^1]
  elif fmt.startsWith("+w:"):
    result.kind = dtFixedSizeList
    result.listSize = parseUInt(fmt[3 .. ^1])
    if result.listSize <= 0:
      bad()
  elif fmt.startsWith("+ud:") or fmt.startsWith("+us:"):
    let isDense = fmt.startsWith("+ud:")
    let idsStr = fmt[4 .. ^1]
    var ids: seq[int8]
    if idsStr.len > 0:
      for part in idsStr.split(','):
        if part.len == 0:
          bad()
        var neg = false
        var idx = 0
        if part[0] == '-':
          neg = true
          idx = 1
        if idx >= part.len:
          bad()
        var v = 0
        while idx < part.len:
          if part[idx] < '0' or part[idx] > '9':
            bad()
          v = v * 10 + (ord(part[idx]) - ord('0'))
          if v > 128:
            bad()
          inc idx
        if neg:
          v = -v
        if v < -128 or v > 127:
          bad()
        ids.add int8(v)
    result.kind = if isDense: dtDenseUnion else: dtSparseUnion
    result.typeIds = ids
  elif fmt.startsWith("w:"):
    result.kind = dtFixedSizeBinary
    result.byteWidth = parseUInt(fmt[2 .. ^1])
  elif fmt.startsWith("d:"):
    let rest = fmt[2 .. ^1]
    let parts = rest.split(',')
    if parts.len < 2 or parts.len > 3:
      bad()
    var precision, scale: int
    try:
      precision = parseUInt(parts[0])
      scale = parseUInt(parts[1])
    except ValueError:
      bad()
    var bits = 128
    if parts.len == 3:
      try:
        bits = parseUInt(parts[2])
      except ValueError:
        bad()
      if bits notin [32, 64, 128, 256]:
        bad()
    result.kind = case bits
      of 32: dtDecimal32
      of 64: dtDecimal64
      of 256: dtDecimal256
      else: dtDecimal128
    result.precision = precision
    result.scale = scale
  else:
    bad()

const
  signedIntKinds* = {dtInt8, dtInt16, dtInt32, dtInt64}
    ## Signed integer kinds, stored at their own width.
  unsignedIntKinds* = {dtUInt8, dtUInt16, dtUInt32, dtUInt64}
    ## Unsigned integer kinds, stored at their own width.
  intTemporalKinds* = {dtDateDays, dtDateMilliseconds, dtTimestampSeconds,
    dtTimestampMilliseconds, dtTimestampMicroseconds, dtTimestampNanoseconds,
    dtTimeSeconds, dtTimeMilliseconds, dtTimeMicroseconds, dtTimeNanoseconds,
    dtDurationSeconds, dtDurationMilliseconds, dtDurationMicroseconds,
    dtDurationNanoseconds, dtIntervalMonths}
    ## Temporal kinds stored as one integer (`Value.intVal`).
  floatKinds* = {dtFloat16, dtFloat32, dtFloat64}
    ## Floating-point kinds.
  decimalKinds* = {dtDecimal32, dtDecimal64, dtDecimal128, dtDecimal256}
    ## Fixed-point decimal kinds.
  varBinaryKinds* = {dtString, dtLargeString, dtBinary, dtLargeBinary}
    ## Variable-length string/binary kinds (offsets plus data buffer).
  viewKinds* = {dtStringView, dtBinaryView}
    ## Variable-length view string/binary kinds.
  listKinds* = {dtList, dtLargeList, dtListView, dtLargeListView, dtFixedSizeList}
    ## Every list variant, fixed-size lists included.
  unionKinds* = {dtDenseUnion, dtSparseUnion}
    ## Dense and sparse unions.
  primitiveKinds* = {dtBool, dtIntervalDaysTime, dtIntervalMonthDayNanoseconds,
    dtFixedSizeBinary} + signedIntKinds + unsignedIntKinds + floatKinds +
    intTemporalKinds + decimalKinds
    ## Kinds storing fixed-width values in one data buffer.
  nestedKinds* = listKinds + unionKinds + {dtStruct, dtMap, dtRunEndEncoded}
    ## Kinds whose payload lives in child arrays.

const
  viewSize* = 16
    ## Bytes per view: int32 length, 4-byte prefix, int32 buffer index, int32 offset.
  viewPrefixSize* = 4
    ## Inline prefix bytes stored in every view.
  viewInlineSize* = viewSize - sizeof(int32)
    ## Longest value stored entirely inside the view (12 bytes).
  viewFirstDataBuffer* = 2
    ## Buffer index of the first data buffer: [0] validity, [1] views.
  viewMinBuffers* = viewFirstDataBuffer + 1
    ## Smallest buffer count of a view array (at least one data buffer).

proc isPrimitiveKind*(k: DataTypeKind): bool =
  ## Whether arrays of `k` store fixed-width values in one data buffer.
  k in primitiveKinds

proc isVarBinaryKind*(k: DataTypeKind): bool =
  ## Whether `k` is variable-length string/binary (offsets + data buffers).
  k in varBinaryKinds

proc isViewKind*(k: DataTypeKind): bool =
  ## Whether `k` is a variable-length view string/binary.
  k in viewKinds

proc isListKind*(k: DataTypeKind): bool =
  ## Whether `k` is any list variant (including fixed-size lists).
  k in listKinds

proc isUnionKind*(k: DataTypeKind): bool =
  ## Whether `k` is a dense or sparse union.
  k in unionKinds

proc isIntegerKind*(k: DataTypeKind): bool =
  ## Whether `k` is a fixed-width signed or unsigned integer.
  k in signedIntKinds + unsignedIntKinds

proc hasValidity*(k: DataTypeKind): bool =
  ## Whether arrays of `k` carry a validity bitmap (nested/union/null layouts do not).
  k notin unionKinds + {dtNull, dtRunEndEncoded}

proc offsetWidth*(k: DataTypeKind): int {.inline.} =
  ## Byte width of one offset entry: 8 for the Large variants, else 4.
  if k in {dtLargeString, dtLargeBinary, dtLargeList, dtLargeListView}:
    sizeof(int64)
  else:
    sizeof(int32)

proc bufferCount*(k: DataTypeKind): int =
  ## Buffers in the Arrow layout of `k`; the minimum for view kinds, whose
  ## data buffers are variadic.
  case k
  of dtNull, dtRunEndEncoded: 0
  of dtStruct, dtFixedSizeList, dtSparseUnion: 1
  of varBinaryKinds, dtListView, dtLargeListView: 3
  of viewKinds: viewMinBuffers
  else: 2

proc bufferCountError*(k: DataTypeKind, n: int): string =
  ## Why `n` buffers do not fit the layout of `k`, or "" when they do.
  let expected = bufferCount(k)
  if k.isViewKind:
    (if n < expected: "expected at least " & $expected & " buffers, got " & $n
      else: "")
  elif n != expected: "expected " & $expected & " buffers, got " & $n
  else: ""

proc byteWidth*(dt: DataType): int =
  ## Fixed element width in bytes, or 0 for variable-width/nested kinds.
  case dt.kind
  of dtBool, dtInt8, dtUInt8: 1
  of dtInt16, dtUInt16, dtFloat16: 2
  of dtInt32, dtUInt32, dtFloat32, dtDateDays, dtTimeSeconds,
     dtTimeMilliseconds, dtIntervalMonths, dtDecimal32: 4
  of dtInt64, dtUInt64, dtFloat64, dtDateMilliseconds, dtTimestampSeconds,
     dtTimestampMilliseconds, dtTimestampMicroseconds, dtTimestampNanoseconds,
     dtDurationSeconds, dtDurationMilliseconds, dtDurationMicroseconds,
     dtDurationNanoseconds, dtTimeMicroseconds, dtTimeNanoseconds,
     dtIntervalDaysTime, dtDecimal64: 8
  of dtIntervalMonthDayNanoseconds, dtDecimal128: 16
  of dtDecimal256: 32
  of dtFixedSizeBinary: dt.byteWidth
  else: 0

template arrowKind*(T: typedesc): DataTypeKind =
  ## Compile-time mapping from a `PrimitiveType` to its `DataTypeKind`; errors at
  ## compile time for unsupported types.
  when T is bool: dtBool
  elif T is uint8: dtUInt8
  elif T is int8: dtInt8
  elif T is uint16: dtUInt16
  elif T is int16: dtInt16
  elif T is uint32: dtUInt32
  elif T is int32: dtInt32
  elif T is uint64: dtUInt64
  elif T is int64: dtInt64
  elif T is Float16: dtFloat16
  elif T is float32: dtFloat32
  elif T is float64: dtFloat64
  elif T is string: dtString
  elif T is seq[byte]: dtBinary
  elif T is DateDays: dtDateDays
  elif T is DateMilliseconds: dtDateMilliseconds
  elif T is TimeSeconds: dtTimeSeconds
  elif T is TimeMilliseconds: dtTimeMilliseconds
  elif T is TimeMicroseconds: dtTimeMicroseconds
  elif T is TimeNanoseconds: dtTimeNanoseconds
  elif T is DurationSeconds: dtDurationSeconds
  elif T is DurationMilliseconds: dtDurationMilliseconds
  elif T is DurationMicroseconds: dtDurationMicroseconds
  elif T is DurationNanoseconds: dtDurationNanoseconds
  elif T is TimestampSeconds: dtTimestampSeconds
  elif T is TimestampMilliseconds: dtTimestampMilliseconds
  elif T is TimestampMicroseconds: dtTimestampMicroseconds
  elif T is TimestampNanoseconds: dtTimestampNanoseconds
  elif T is IntervalMonths: dtIntervalMonths
  elif T is DaysTimeInterval: dtIntervalDaysTime
  elif T is MonthDayNanoInterval: dtIntervalMonthDayNanoseconds
  else: {.error: "not a PrimitiveType: " & $T.}

# --- distinct temporal types -------------------------------------------------

template defineBorrowedOps(T: typedesc) =
  proc `==`*(a, b: T): bool {.borrow.}
  proc `<`*(a, b: T): bool {.borrow.}
  proc `<=`*(a, b: T): bool {.borrow.}
  proc `$`*(a: T): string {.borrow.}

defineBorrowedOps DateDays
defineBorrowedOps DateMilliseconds
defineBorrowedOps TimeSeconds
defineBorrowedOps TimeMilliseconds
defineBorrowedOps TimeMicroseconds
defineBorrowedOps TimeNanoseconds
defineBorrowedOps DurationSeconds
defineBorrowedOps DurationMilliseconds
defineBorrowedOps DurationMicroseconds
defineBorrowedOps DurationNanoseconds
defineBorrowedOps TimestampSeconds
defineBorrowedOps TimestampMilliseconds
defineBorrowedOps TimestampMicroseconds
defineBorrowedOps TimestampNanoseconds
defineBorrowedOps IntervalMonths

const
  secondsPerDay = 86_400
  millisPerSecond = 1_000
  microsPerSecond = 1_000_000
  nanosPerSecond = 1_000_000_000
  nanosecondsPerDay*: int64 = int64(secondsPerDay) * int64(nanosPerSecond)
    ## Nanoseconds in one day; the scale of Arrow's date32 values.

proc toTime*(t: TimestampSeconds): times.Time =
  ## Converts to `times.Time` (UTC-based); negative values use floor division.
  times.fromUnix(int64(t))
proc toTime*(t: TimestampMilliseconds): times.Time =
  ## Converts to `times.Time`, preserving sub-second milliseconds.
  times.fromUnix(int64(t) div millisPerSecond) +
    initDuration(milliseconds = int64(t) mod millisPerSecond)
proc toTime*(t: TimestampMicroseconds): times.Time =
  ## Converts to `times.Time`, preserving sub-second microseconds.
  times.fromUnix(int64(t) div microsPerSecond) +
    initDuration(microseconds = int64(t) mod microsPerSecond)
proc toTime*(t: TimestampNanoseconds): times.Time =
  ## Converts to `times.Time`, preserving sub-second nanoseconds.
  times.fromUnix(int64(t) div nanosPerSecond) +
    initDuration(nanoseconds = int64(t) mod nanosPerSecond)
proc toTime*(t: DateDays): times.Time =
  ## Days since the epoch converted to a `times.Time`.
  times.fromUnix(int64(t) * secondsPerDay)
proc toTime*(t: DateMilliseconds): times.Time =
  ## Milliseconds since the epoch converted to a `times.Time`.
  times.fromUnix(int64(t) div millisPerSecond) +
    initDuration(milliseconds = int64(t) mod millisPerSecond) # LCOV_EXCL_LINE timestamp-ms conversion arithmetic

proc toDuration*(d: DurationSeconds): times.Duration =
  ## Converts an Arrow duration to `times.Duration`.
  initDuration(seconds = int64(d))
proc toDuration*(d: DurationMilliseconds): times.Duration =
  ## Converts an Arrow duration to `times.Duration`.
  initDuration(milliseconds = int64(d))
proc toDuration*(d: DurationMicroseconds): times.Duration =
  ## Converts an Arrow duration to `times.Duration`.
  initDuration(microseconds = int64(d))
proc toDuration*(d: DurationNanoseconds): times.Duration =
  ## Converts an Arrow duration to `times.Duration`.
  initDuration(nanoseconds = int64(d))

# --- Decimal ----------------------------------------------------------------

proc `==`*[T](a, b: Decimal[T]): bool =
  ## Value-and-scale equality (unscaled values are not rescaled before comparing).
  a.value == b.value and a.scale == b.scale

proc `$`*[T](d: Decimal[T]): string =
  ## Decimal string with the scale applied; never uses exponent notation.
  let raw = $d.value
  var negative = false
  var digits = raw
  if digits.len > 0 and digits[0] == '-':
    negative = true
    digits = digits[1 .. ^1]
  if d.scale <= 0:
    result = raw & repeat('0', -d.scale)
    return
  if digits.len <= d.scale:
    digits = repeat('0', d.scale - digits.len + 1) & digits
  let intPart = digits[0 ..< digits.len - d.scale]
  let fracPart = digits[digits.len - d.scale .. ^1]
  result = (if negative: "-" else: "") & intPart & "." & fracPart
