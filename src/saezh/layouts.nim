## Mutable typed wrappers are one-field objects over a type-erased `Array`.
## Read-only primitive views also cache a stable payload header.
## Layouts share this module so their private ownership fields stay reachable.

import std/[options, strutils]
import saezh/[types, buffer, bitmap, value, core, ops, array, cabi]
import saezh/[bigint, float16]

export core, options

type
  PrimitiveArray*[T: PrimitiveType] = object
    ## Fixed-width primitive values (numbers, booleans, temporal types).
    ##
    ## Bool values are bit-packed; everything else is stored at `sizeof(T)`
    ## stride in Arrow's data buffer.
    base: Array

  NullArray* = object
    ## All-null array (`dtNull`): every element is a null and no buffers exist.
    base: Array

  VarBinaryArray*[V: string | seq[byte]; O: int32 | int64] = object
    ## Variable-length string/binary values; `O` selects 32- or 64-bit offsets
    ## (i.e. `dtString`/`dtBinary` versus their `Large` variants).
    base: Array

  VarBinaryViewArray*[V: string | seq[byte]] = object
    ## String/binary "view" layout: inline short values plus references into
    ## one or more data buffers.
    base: Array

  FixedSizeBinaryArray* = object
    ## Binary values of one fixed width, stored contiguously.
    base: Array

  DecimalArray*[T: int32 | int64 | Int128 | Int256] = object
    ## Fixed-point decimals with 32-, 64-, 128- or 256-bit unscaled storage.
    ##
    ## Writes rescale the supplied `Decimal` to the array's scale.
    base: Array

  ListArray* = object
    ## All five list layouts (`dtList`, `dtLargeList`, `dtListView`,
    ## `dtLargeListView`, `dtFixedSizeList`) behind one wrapper over a single
    ## child array.
    base: Array

  StructArray* = object
    ## Struct layout: one child array per field, all of equal length.
    base: Array

  MapArray* = object
    ## Map layout: a list of entries, where the entries struct has the
    ## canonical `key` and `value` children.
    base: Array

  UnionArray* = object
    ## Dense or sparse union over typed children, selected by explicit type ids.
    base: Array

  DictionaryArray*[K: DictKey] = object
    ## Dictionary-encoded array: integer keys indexing into a dictionary array.
    base: Array

  RunEndEncodedArray* = object
    ## Run-end encoded layout: `run_ends` (strictly increasing, exclusive) and
    ## `values` children, one value per run.
    ##
    ## The logical length may be shorter than the last run end when the array is
    ## sliced.
    base: Array

  StringArray* = VarBinaryArray[string, int32]
  LargeStringArray* = VarBinaryArray[string, int64]
  BinaryArray* = VarBinaryArray[seq[byte], int32]
  LargeBinaryArray* = VarBinaryArray[seq[byte], int64]
  StringViewArray* = VarBinaryViewArray[string]
  BinaryViewArray* = VarBinaryViewArray[seq[byte]]

  TypedArray* = PrimitiveArray | NullArray | VarBinaryArray |
    VarBinaryViewArray | FixedSizeBinaryArray | DecimalArray | ListArray |
    StructArray | MapArray | UnionArray | DictionaryArray | RunEndEncodedArray

# --- common API -------------------------------------------------------------

proc asArray*[A: TypedArray](a: A): lent Array {.inline.} =
  ## Borrowed view of the underlying type-erased array; no copy is made.
  a.base

proc toArray*[A: TypedArray](a: sink A): Array =
  ## Consumes the wrapper and takes its `Array`; ownership moves, nothing is
  ## copied.
  result = move(a.base)

proc len*[A: TypedArray](a: A): int {.inline.} =
  ## Logical element count.
  a.base.len

proc nullCount*[A: TypedArray](a: A): int =
  ## Number of null elements.
  a.base.nullCount

proc offset*[A: TypedArray](a: A): int =
  ## Physical offset into the buffers (non-zero for sliced arrays).
  a.base.offset

proc dataType*[A: TypedArray](a: A): DataType =
  ## Arrow data type of the array.
  a.base.dataType

proc kind*[A: TypedArray](a: A): DataTypeKind =
  ## Shorthand for `dataType(a).kind`.
  a.base.kind

proc name*[A: TypedArray](a: A): string =
  ## Arrow field name of the array (empty when unset).
  a.base.name

proc `name=`*[A: TypedArray](a: var A; v: string) =
  ## Sets the Arrow field name.
  a.base.name = v

proc metadata*[A: TypedArray](a: A): seq[(string, string)] =
  ## Field metadata key/value pairs, copied out.
  a.base.metadata

proc `metadata=`*[A: TypedArray](a: var A; v: seq[(string, string)]) =
  ## Replaces the field metadata wholesale.
  a.base.metadata = v

proc isNull*[A: TypedArray](a: A; i: int): bool {.inline.} =
  ## True when element `i` is null; raises `IndexDefect` when out of range.
  ##
  when A is PrimitiveArray or A is FixedSizeBinaryArray:
    if i < 0 or i >= a.base.len:
      checkIndex(a.base, i)
      return
    if a.base.buffers[0].len == 0:
      false
    else:
      not getBit(a.base.buffers[0].dataPtr,
        cast[int](uint(a.base.offset) + uint(i)))
  else:
    isNullAt(a.base, i)

proc `$`*[A: TypedArray](a: A): string =
  ## Debug rendering of the underlying array.
  $a.base

proc `[]`*[A: TypedArray](a: A; s: HSlice[int, int]): A =
  ## Zero-copy slice; shares the buffers and raises `IndexDefect` when the
  ## range is out of bounds.
  result.base = a.base[s.a .. s.b]

proc sliceInPlace*[A: TypedArray](a: var A; start, stop: int) =
  ## Narrows `a` to `start ..< stop` without copying.
  sliceInPlace(a.base, start, stop)

# --- construction helpers ---------------------------------------------------

proc checkValidity(validity: openArray[bool]; n: int) =
  if validity.len != 0 and validity.len != n:
    raise newException(ValueError,
      "validity length " & $validity.len & " does not match value count " & $n)

template varBinaryKind(V, O: typedesc): DataTypeKind =
  ## Arrow kind of a `VarBinaryArray[V, O]` instantiation.
  when V is string:
    (if O is int64: dtLargeString else: dtString)
  else:
    (if O is int64: dtLargeBinary else: dtBinary)

template viewKind(V: typedesc): DataTypeKind =
  ## Arrow kind of a `VarBinaryViewArray[V]` instantiation.
  if V is string: dtStringView else: dtBinaryView

proc asOptions[T](values: openArray[T]): seq[Option[T]] =
  ## `values` as an all-present option sequence.
  result = newSeq[Option[T]](values.len)
  for i, v in values:
    result[i] = some(v)

proc asOptions[T](values: openArray[T]; validity: openArray[bool]): seq[Option[T]] =
  ## `values` as options, `none` where `validity` marks a null slot.
  result = newSeq[Option[T]](values.len)
  for i, v in values:
    if validity.len == 0 or validity[i]:
      result[i] = some(v)

template resizeWith(a: var TypedArray; n: int; fill: typed) =
  ## Shared `setLen` body of the option-valued families.
  if n < 0:
    raise newException(ValueError, "negative length")
  if n < a.base.len:
    deleteRange(a.base, n, a.base.len - n)
  elif n > a.base.len:
    var vals = newSeq[typeof(fill)](n - a.base.len)
    for i in 0 ..< vals.len:
      vals[i] = fill
    a.add(vals)

proc withSchema[T: TypedArray](a: sink T; name: string;
                               metadata: openArray[(string, string)];
                               nullable: bool): T =
  result = a
  result.base.name = name
  result.base.metadata = @metadata
  if nullable:
    result.base.flags = result.base.flags + {afNullable}
  else:
    result.base.flags = result.base.flags - {afNullable}

# --- accepts / to -----------------------------------------------------------

proc accepts*[T: PrimitiveType](_: typedesc[PrimitiveArray[T]];
    a: Array): bool =
  ## True when `a` holds non-dictionary values of type `T`.
  a.kind == arrowKind(T) and not a.isDictionary

proc accepts*(_: typedesc[NullArray]; a: Array): bool =
  ## True when `a` is a null array.
  a.kind == dtNull

proc accepts*[V: string | seq[byte]; O: int32 | int64](
    _: typedesc[VarBinaryArray[V, O]]; a: Array): bool =
  ## True when `a` is a non-dictionary string/binary array whose character type
  ## and offset width both match `VarBinaryArray[V, O]`.
  a.kind == varBinaryKind(V, O) and not a.isDictionary

proc accepts*[V: string | seq[byte]](_: typedesc[VarBinaryViewArray[V]];
                                     a: Array): bool =
  ## True when `a` is a non-dictionary view array of `V`.
  a.kind == arrowKind(V) and not a.isDictionary

proc accepts*(_: typedesc[FixedSizeBinaryArray]; a: Array): bool =
  ## True when `a` is a fixed-size binary array.
  a.kind == dtFixedSizeBinary and not a.isDictionary

proc accepts*[T: int32 | int64 | Int128 | Int256](_: typedesc[DecimalArray[T]];
                                                  a: Array): bool =
  ## True when `a` is a non-dictionary decimal stored in `T`.
  a.kind == arrowKind(T) and not a.isDictionary

proc accepts*(_: typedesc[ListArray]; a: Array): bool =
  ## True for any of the five list kinds.
  a.kind.isListKind

proc accepts*(_: typedesc[StructArray]; a: Array): bool =
  ## True when `a` is a struct array.
  a.kind == dtStruct

proc accepts*(_: typedesc[MapArray]; a: Array): bool =
  ## True when `a` is a map array.
  a.kind == dtMap

proc accepts*(_: typedesc[UnionArray]; a: Array): bool =
  ## True for dense or sparse unions.
  a.kind.isUnionKind

proc accepts*[K: DictKey](_: typedesc[DictionaryArray[K]]; a: Array): bool =
  ## True when `a` is dictionary-encoded with keys of type `K`.
  a.isDictionary and a.kind == arrowKind(K)

proc accepts*(_: typedesc[RunEndEncodedArray]; a: Array): bool =
  ## True when `a` is run-end encoded.
  a.kind == dtRunEndEncoded

proc to*(a: sink Array; T: typedesc): T =
  ## Reinterprets `a` as wrapper `T` without copying; the data type must match.
  ##
  ## Raises `ValueError` when `T.accepts(a)` is false.
  if not accepts(T, a):
    raise newException(ValueError,
      "cannot view " & format(a.dtype) & " array as " & $T)
  result.base = a

# --- includes ---------------------------------------------------------------

include saezh/layouts/readheader
include saezh/layouts/primitive
include saezh/layouts/readview
include saezh/layouts/null
include saezh/layouts/varbinary
include saezh/layouts/views
include saezh/layouts/fixedbinary
include saezh/layouts/decimal
include saezh/layouts/list
include saezh/layouts/struct
include saezh/layouts/map
include saezh/layouts/union
include saezh/layouts/dictionary
include saezh/layouts/runend


# `==` is per wrapper: a generic over `TypedArray` would be ambiguous with
# `system.==` for the tuple-or-object `==` in tests.

proc `==`*[T: PrimitiveType](a, b: PrimitiveArray[T]): bool =
  ## Structural equality: same type, length, null pattern and values.
  equalArrays(a.base, b.base)
proc `==`*[V, O](a, b: VarBinaryArray[V, O]): bool =
  ## Structural equality of two variable-length arrays.
  equalArrays(a.base, b.base)
proc `==`*[V](a, b: VarBinaryViewArray[V]): bool =
  ## Structural equality of two view arrays (layout is not compared).
  equalArrays(a.base, b.base)
proc `==`*[T](a, b: DecimalArray[T]): bool =
  ## Structural equality; scales must match for the type to be equal.
  equalArrays(a.base, b.base)
proc `==`*[K](a, b: DictionaryArray[K]): bool =
  ## Structural equality, comparing decoded values rather than raw keys.
  equalArrays(a.base, b.base)
proc `==`*(a, b: NullArray): bool =
  ## True when both arrays have the same length.
  equalArrays(a.base, b.base)
proc `==`*(a, b: FixedSizeBinaryArray): bool =
  ## Structural equality of two fixed-size binary arrays.
  equalArrays(a.base, b.base)
proc `==`*(a, b: ListArray): bool =
  ## Structural equality of two list arrays.
  equalArrays(a.base, b.base)
proc `==`*(a, b: StructArray): bool =
  ## Structural equality of two struct arrays.
  equalArrays(a.base, b.base)
proc `==`*(a, b: MapArray): bool =
  ## Structural equality of two map arrays.
  equalArrays(a.base, b.base)
proc `==`*(a, b: UnionArray): bool =
  ## Structural equality of two union arrays.
  equalArrays(a.base, b.base)
proc `==`*(a, b: RunEndEncodedArray): bool =
  ## Structural equality of two run-end encoded arrays.
  equalArrays(a.base, b.base)

# --- shared wrapper API -----------------------------------------------------

type ValueArray* = ListArray | StructArray | MapArray | UnionArray |
                   DictionaryArray | RunEndEncodedArray
  ## Wrappers whose elements are read and written as `Value`.

proc `[]`*[A: TypedArray](a: A; i: BackwardsIndex): typeof(a[0]) =
  ## Indexes from the end (`a[^1]` is the last element).
  a[a.base.len - int(i)]

proc delete*[A: TypedArray](a: var A; i: int) =
  ## Removes element `i`; raises `IndexDefect` when out of range.
  delete(a.base, i)

proc delete*[A: TypedArray](a: var A; s: Slice[int]) =
  ## Removes the inclusive slice `s`; raises `IndexDefect` when out of bounds.
  delete(a.base, s)

proc pop*[A: TypedArray](a: var A): typeof(a[0]) =
  ## Removes and returns the last element; raises `IndexDefect` when empty.
  if a.base.len == 0:
    raise newException(IndexDefect, "pop from empty array")
  result = a[a.base.len - 1]
  deleteRange(a.base, a.base.len - 1, 1)

proc `[]=`*[A: ValueArray](a: var A; i: int; v: Value) =
  ## Replaces element `i`; `i == len(a)` appends.
  if i == a.base.len:
    a.base.add(v)
  else:
    a.base[i] = v

proc add*[A: ValueArray](a: var A; v: Value) =
  ## Appends one `Value`, coercing it to `a`'s type (`ValueError` if impossible).
  a.base.add(v)

proc insert*[A: ValueArray](a: var A; v: Value; i: int) =
  ## Inserts one `Value` at logical `i`.
  a.base.insert(v, i)

proc setNull*[A: ValueArray](a: var A; i: int) =
  ## Marks element `i` null.
  a[i] = nullValue()

proc setLen*[A: ValueArray](a: var A; n: int; fill = nullValue()) =
  ## Resizes to `n`, growing with `fill` (null by default).
  a.base.setLen(n, fill)

# --- visit ------------------------------------------------------------------

template visitOne(a: Array; wrapper: typedesc; name, body: untyped) =
  block:
    let name {.cursor.} = cast[ptr wrapper](unsafeAddr a)[]
    body

template visitDictionary(a: Array; name, body: untyped) =
  case a.kind
  of dtInt8:
    visitOne(a, DictionaryArray[int8], name, body)
  of dtUInt8:
    visitOne(a, DictionaryArray[uint8], name, body)
  of dtInt16:
    visitOne(a, DictionaryArray[int16], name, body)
  of dtUInt16:
    visitOne(a, DictionaryArray[uint16], name, body)
  of dtInt32:
    visitOne(a, DictionaryArray[int32], name, body)
  of dtUInt32:
    visitOne(a, DictionaryArray[uint32], name, body)
  of dtInt64:
    visitOne(a, DictionaryArray[int64], name, body)
  of dtUInt64:
    visitOne(a, DictionaryArray[uint64], name, body)
  else:
    raise newException(ValueError, "invalid dictionary index type")

template visitImpl(a: Array; name, body: untyped) =
  case a.kind
  of dtNull:
    visitOne(a, NullArray, name, body)
  of dtBool:
    visitOne(a, PrimitiveArray[bool], name, body)
  of dtUInt8:
    visitOne(a, PrimitiveArray[uint8], name, body)
  of dtInt8:
    visitOne(a, PrimitiveArray[int8], name, body)
  of dtUInt16:
    visitOne(a, PrimitiveArray[uint16], name, body)
  of dtInt16:
    visitOne(a, PrimitiveArray[int16], name, body)
  of dtUInt32:
    visitOne(a, PrimitiveArray[uint32], name, body)
  of dtInt32:
    visitOne(a, PrimitiveArray[int32], name, body)
  of dtUInt64:
    visitOne(a, PrimitiveArray[uint64], name, body)
  of dtInt64:
    visitOne(a, PrimitiveArray[int64], name, body)
  of dtFloat16:
    visitOne(a, PrimitiveArray[Float16], name, body)
  of dtFloat32:
    visitOne(a, PrimitiveArray[float32], name, body)
  of dtFloat64:
    visitOne(a, PrimitiveArray[float64], name, body)
  of dtString:
    visitOne(a, VarBinaryArray[string, int32], name, body)
  of dtLargeString:
    visitOne(a, VarBinaryArray[string, int64], name, body)
  of dtBinary:
    visitOne(a, VarBinaryArray[seq[byte], int32], name, body)
  of dtLargeBinary:
    visitOne(a, VarBinaryArray[seq[byte], int64], name, body)
  of dtStringView:
    visitOne(a, VarBinaryViewArray[string], name, body)
  of dtBinaryView:
    visitOne(a, VarBinaryViewArray[seq[byte]], name, body)
  of dtFixedSizeBinary:
    visitOne(a, FixedSizeBinaryArray, name, body)
  of dtDecimal32:
    visitOne(a, DecimalArray[int32], name, body)
  of dtDecimal64:
    visitOne(a, DecimalArray[int64], name, body)
  of dtDecimal128:
    visitOne(a, DecimalArray[Int128], name, body)
  of dtDecimal256:
    visitOne(a, DecimalArray[Int256], name, body)
  of dtDateDays:
    visitOne(a, PrimitiveArray[DateDays], name, body)
  of dtDateMilliseconds:
    visitOne(a, PrimitiveArray[DateMilliseconds], name, body)
  of dtTimestampSeconds:
    visitOne(a, PrimitiveArray[TimestampSeconds], name, body)
  of dtTimestampMilliseconds:
    visitOne(a, PrimitiveArray[TimestampMilliseconds], name, body)
  of dtTimestampMicroseconds:
    visitOne(a, PrimitiveArray[TimestampMicroseconds], name, body)
  of dtTimestampNanoseconds:
    visitOne(a, PrimitiveArray[TimestampNanoseconds], name, body)
  of dtTimeSeconds:
    visitOne(a, PrimitiveArray[TimeSeconds], name, body)
  of dtTimeMilliseconds:
    visitOne(a, PrimitiveArray[TimeMilliseconds], name, body)
  of dtTimeMicroseconds:
    visitOne(a, PrimitiveArray[TimeMicroseconds], name, body)
  of dtTimeNanoseconds:
    visitOne(a, PrimitiveArray[TimeNanoseconds], name, body)
  of dtDurationSeconds:
    visitOne(a, PrimitiveArray[DurationSeconds], name, body)
  of dtDurationMilliseconds:
    visitOne(a, PrimitiveArray[DurationMilliseconds], name, body)
  of dtDurationMicroseconds:
    visitOne(a, PrimitiveArray[DurationMicroseconds], name, body)
  of dtDurationNanoseconds:
    visitOne(a, PrimitiveArray[DurationNanoseconds], name, body)
  of dtIntervalMonths:
    visitOne(a, PrimitiveArray[IntervalMonths], name, body)
  of dtIntervalDaysTime:
    visitOne(a, PrimitiveArray[DaysTimeInterval], name, body)
  of dtIntervalMonthDayNanoseconds:
    visitOne(a, PrimitiveArray[MonthDayNanoInterval], name, body)
  of dtList, dtLargeList, dtListView, dtLargeListView, dtFixedSizeList:
    visitOne(a, ListArray, name, body)
  of dtStruct:
    visitOne(a, StructArray, name, body)
  of dtMap:
    visitOne(a, MapArray, name, body)
  of dtSparseUnion, dtDenseUnion:
    visitOne(a, UnionArray, name, body)
  of dtRunEndEncoded:
    visitOne(a, RunEndEncodedArray, name, body)

template visit*(a: Array; name, body: untyped) =
  ## Binds `name` to the typed wrapper matching `a`'s kind, without copying.
  ## `a` must be an lvalue.
  if a.isDictionary:
    visitDictionary(a, name, body)
  else:
    visitImpl(a, name, body)
