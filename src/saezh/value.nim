## Type-erased element values.

import std/[strutils, formatfloat]
import ./types, ./bigint, ./float16

type
  Value* = object
    ## Type-erased element: `kind` selects which field is meaningful; `dtNull`
    ## represents a null value (all payload fields unused).
    case kind*: DataTypeKind
    of unionKinds + {dtNull, dtRunEndEncoded}:
      discard
    of dtBool:
      boolVal*: bool
    of signedIntKinds + intTemporalKinds:
      intVal*: int64
    of unsignedIntKinds:
      uintVal*: uint64
    of floatKinds:
      floatVal*: float64
    of varBinaryKinds + viewKinds + {dtFixedSizeBinary}:
      bytesVal*: string
    of decimalKinds:
      decVal*: Int256
      decScale*: int
    of dtIntervalDaysTime:
      daysTimeVal*: DaysTimeInterval
    of dtIntervalMonthDayNanoseconds:
      mdnVal*: MonthDayNanoInterval
    of listKinds:
      listVal*: seq[Value]
    of dtStruct:
      fieldNames*: seq[string]
      fieldVals*: seq[Value]
    of dtMap:
      mapKeys*: seq[Value]
      mapVals*: seq[Value]

proc nullValue*(): Value =
  ## The canonical null value (`kind == dtNull`).
  Value(kind: dtNull)

proc isNull*(v: Value): bool =
  ## Whether `v` is null.
  v.kind == dtNull

proc toValue*[T: PrimitiveType](x: T): Value =
  ## Wraps a primitive; floats widen to `float64`, integers to `int64`/`uint64`,
  ## and `Float16` is widened losslessly to `float64`.
  when T is bool:
    Value(kind: dtBool, boolVal: x)
  elif T is uint8 or T is uint16 or T is uint32 or T is uint64:
    Value(kind: arrowKind(T), uintVal: uint64(x))
  elif T is DaysTimeInterval:
    Value(kind: dtIntervalDaysTime, daysTimeVal: x)
  elif T is MonthDayNanoInterval:
    Value(kind: dtIntervalMonthDayNanoseconds, mdnVal: x)
  elif T is Float16:
    Value(kind: dtFloat16, floatVal: float64(toFloat32(x)))
  elif T is SomeFloat:
    Value(kind: arrowKind(T), floatVal: float64(x))
  else:
    Value(kind: arrowKind(T), intVal: int64(x))

proc toValue*(s: string): Value =
  ## Wraps a string as `dtString`.
  Value(kind: dtString, bytesVal: s)
proc toValue*(b: seq[byte]): Value =
  ## Wraps bytes as `dtBinary` (copied into the Value's string).
  var s = newString(b.len)
  if b.len > 0:
    copyMem(addr s[0], unsafeAddr b[0], b.len)
  Value(kind: dtBinary, bytesVal: s)

proc toValue*[T](d: Decimal[T]): Value =
  ## Wraps a decimal; `T` selects the `dtDecimal32/64/128/256` kind and the
  ## unscaled value is stored in an `Int256`.
  when T is int32:
    result = Value(kind: dtDecimal32, decVal: toInt256(int64(d.value)),
        decScale: d.scale)
  elif T is int64:
    result = Value(kind: dtDecimal64, decVal: toInt256(int64(d.value)),
        decScale: d.scale)
  elif T is Int128:
    result = Value(kind: dtDecimal128, decVal: toInt256(d.value),
        decScale: d.scale)
  else:
    result = Value(kind: dtDecimal256, decVal: d.value, decScale: d.scale)

proc listValue*(items: seq[Value], kind = dtList): Value =
  ## Wraps a sequence as one of the list kinds; unknown `kind` falls back to `dtList`.
  case kind
  of listKinds: Value(kind: kind, listVal: items)
  else: Value(kind: dtList, listVal: items)

proc structValue*(names: seq[string], vals: seq[Value]): Value =
  ## Wraps parallel field names and values as `dtStruct`.
  Value(kind: dtStruct, fieldNames: names, fieldVals: vals)

proc mapValue*(keys, vals: seq[Value]): Value =
  ## Wraps parallel key and value sequences as `dtMap`.
  Value(kind: dtMap, mapKeys: keys, mapVals: vals)

proc `==`*(a, b: Value): bool =
  ## Structural equality; struct comparison ignores field names and only compares
  ## values in order. Decimals compare value and scale.
  if a.kind != b.kind:
    return false
  case a.kind
  of unionKinds + {dtNull, dtRunEndEncoded}: true
  of dtBool: a.boolVal == b.boolVal
  of signedIntKinds + intTemporalKinds:
    a.intVal == b.intVal
  of unsignedIntKinds: a.uintVal == b.uintVal
  of floatKinds: a.floatVal == b.floatVal
  of varBinaryKinds + viewKinds + {dtFixedSizeBinary}:
    a.bytesVal == b.bytesVal
  of decimalKinds: a.decVal == b.decVal and a.decScale == b.decScale
  of dtIntervalDaysTime:
    a.daysTimeVal.days == b.daysTimeVal.days and
      a.daysTimeVal.milliseconds == b.daysTimeVal.milliseconds
  of dtIntervalMonthDayNanoseconds:
    a.mdnVal.months == b.mdnVal.months and a.mdnVal.days == b.mdnVal.days and
      a.mdnVal.nanoseconds == b.mdnVal.nanoseconds
  of listKinds:
    if a.listVal.len != b.listVal.len:
      return false
    for i in 0 ..< a.listVal.len:
      if not (a.listVal[i] == b.listVal[i]):
        return false
    true
  of dtStruct:
    if a.fieldVals.len != b.fieldVals.len:
      return false
    for i in 0 ..< a.fieldVals.len:
      if not (a.fieldVals[i] == b.fieldVals[i]):
        return false
    true
  of dtMap:
    if a.mapKeys.len != b.mapKeys.len or a.mapVals.len != b.mapVals.len:
      return false
    for i in 0 ..< a.mapKeys.len:
      if not (a.mapKeys[i] == b.mapKeys[i]) or not (a.mapVals[i] == b.mapVals[i]):
        return false
    true

proc contains*(v: Value, key: Value): bool =
  ## Whether the map value `v` has `key`. Raises `ValueError` if `v` is not a map.
  if v.kind != dtMap:
    raise newException(ValueError, "contains is only defined for map values")
  for k in v.mapKeys:
    if k == key:
      return true
  false

proc `[]`*(v: Value, key: Value): Value =
  if v.kind != dtMap:
    raise newException(ValueError, "[] is only defined for map values")
  for i, k in v.mapKeys:
    if k == key:
      return v.mapVals[i]
  raise newException(KeyError, "key not found in map value")

proc hexOf(s: string): string =
  const digits = "0123456789abcdef"
  result = newString(s.len * 2)
  for i, c in s:
    result[2 * i] = digits[ord(c) shr 4]
    result[2 * i + 1] = digits[ord(c) and 15]

proc floatStr(x: float64, isHalfOrSingle: bool): string =
  var s: string
  if isHalfOrSingle:
    s.addFloat(float32(x))
  else:
    s.addFloat(x)
  s

proc `$`*(v: Value): string =
  case v.kind
  of unionKinds + {dtNull, dtRunEndEncoded}:
    result = "null"
  of dtBool:
    result = (if v.boolVal: "true" else: "false")
  of signedIntKinds + intTemporalKinds:
    result = $v.intVal
  of unsignedIntKinds:
    result = $v.uintVal
  of floatKinds:
    result = floatStr(v.floatVal, v.kind != dtFloat64)
  of varBinaryKinds + viewKinds + {dtFixedSizeBinary}:
    if v.kind in {dtString, dtLargeString, dtStringView}:
      result = v.bytesVal
    else:
      result = hexOf(v.bytesVal)
  of decimalKinds:
    result = $Decimal[Int256](value: v.decVal, scale: v.decScale)
  of dtIntervalDaysTime:
    result = $v.daysTimeVal.days & "d" & $v.daysTimeVal.milliseconds & "ms"
  of dtIntervalMonthDayNanoseconds:
    result = $v.mdnVal.months & "M" & $v.mdnVal.days & "d" &
      $v.mdnVal.nanoseconds & "ns" # LCOV_EXCL_LINE continuation line of the month-day-nano string
  of listKinds:
    var parts: seq[string]
    for item in v.listVal:
      parts.add $item
    result = "[" & parts.join(", ") & "]"
  of dtStruct:
    var parts: seq[string]
    for i, item in v.fieldVals:
      if i < v.fieldNames.len and v.fieldNames[i].len > 0:
        parts.add v.fieldNames[i] & ": " & $item
      else:
        parts.add $item
    result = "{" & parts.join(", ") & "}"
  of dtMap:
    var parts: seq[string]
    for i, k in v.mapKeys:
      parts.add $k & ": " & $v.mapVals[i]
    result = "{" & parts.join(", ") & "}"
