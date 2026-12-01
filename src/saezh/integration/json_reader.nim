## Arrow integration JSON reader (port of Sparrow's `json_reader`).

import std/[json, options, strutils, os]
import saezh/[types, buffer, bitmap, core, ops, array, layouts, bigint, float16,
             cabi]

proc readJsonFile*(path: string): JsonNode =
  ## Parse an Arrow integration JSON file.
  ##
  ## Raises `IOError` if `path` does not exist; parse errors propagate from
  ## `parseFile`.
  if not fileExists(path):
    raise newException(IOError, "cannot read JSON file '" & path & "'")
  result = parseFile(path)

proc batchCount*(j: JsonNode): int =
  ## Number of record batches recorded in a parsed integration JSON file.
  j["batches"].len

const defaultDecimalBitWidth = 128
  ## Arrow's decimal bit width when the field omits one.

proc metaPairs(node: JsonNode): seq[(string, string)] =
  if node == nil or node.kind != JObject or not node.hasKey("metadata"):
    return @[]
  for m in node["metadata"]:
    result.add (m["key"].getStr, m["value"].getStr)

proc intField(node: JsonNode, key: string): int =
  if node[key].kind == JString:
    parseInt(node[key].getStr)
  else:
    node[key].getInt

proc unitDataType(unit: string, kind: string): DataType =
  case kind
  of "timestamp":
    case unit
    of "SECOND": result.kind = dtTimestampSeconds
    of "MILLISECOND": result.kind = dtTimestampMilliseconds
    of "MICROSECOND": result.kind = dtTimestampMicroseconds
    of "NANOSECOND": result.kind = dtTimestampNanoseconds
    else: raise newException(ValueError, "unknown timestamp unit '" & unit & "'")
  of "time":
    case unit
    of "SECOND": result.kind = dtTimeSeconds
    of "MILLISECOND": result.kind = dtTimeMilliseconds
    of "MICROSECOND": result.kind = dtTimeMicroseconds
    of "NANOSECOND": result.kind = dtTimeNanoseconds
    else: raise newException(ValueError, "unknown time unit '" & unit & "'")
  of "duration":
    case unit
    of "SECOND": result.kind = dtDurationSeconds
    of "MILLISECOND": result.kind = dtDurationMilliseconds
    of "MICROSECOND": result.kind = dtDurationMicroseconds
    of "NANOSECOND": result.kind = dtDurationNanoseconds
    else: raise newException(ValueError, "unknown duration unit '" & unit & "'")
  else:
    raise newException(ValueError, "unknown temporal kind")

proc intType(bits: int, signed: bool, what: string): DataType =
  ## The integer kind of `bits` width, or `ValueError("invalid <what> bit
  ## width")` for an unsupported width.
  case bits
  of 8: dataType(if signed: dtInt8 else: dtUInt8)
  of 16: dataType(if signed: dtInt16 else: dtUInt16)
  of 32: dataType(if signed: dtInt32 else: dtUInt32)
  of 64: dataType(if signed: dtInt64 else: dtUInt64)
  else: raise newException(ValueError, "invalid " & what & " bit width")

proc fieldType(t: JsonNode): DataType =
  let name = t["name"].getStr
  case name
  of "null": dataType(dtNull)
  of "bool": dataType(dtBool)
  of "int":
    intType(intField(t, "bitWidth"), t["isSigned"].getBool, "int")
  of "floatingpoint":
    case t["precision"].getStr
    of "HALF": dataType(dtFloat16)
    of "SINGLE": dataType(dtFloat32)
    of "DOUBLE": dataType(dtFloat64)
    else: raise newException(ValueError, "invalid floating point precision")
  of "utf8": dataType(dtString)
  of "largeutf8": dataType(dtLargeString)
  of "utf8view": dataType(dtStringView)
  of "binary": dataType(dtBinary)
  of "largebinary": dataType(dtLargeBinary)
  of "binaryview": dataType(dtBinaryView)
  of "fixedsizebinary":
    var dt = dataType(dtFixedSizeBinary)
    dt.byteWidth = intField(t, "byteWidth")
    dt
  of "decimal":
    var dt: DataType
    let bits = if t.hasKey("bitWidth"): intField(t, "bitWidth")
               else: defaultDecimalBitWidth
    dt.kind = case bits
      of 32: dtDecimal32
      of 64: dtDecimal64
      of 128: dtDecimal128
      of 256: dtDecimal256
      else: raise newException(ValueError, "invalid decimal bit width")
    dt.precision = intField(t, "precision")
    dt.scale = intField(t, "scale")
    dt
  of "date":
    case t["unit"].getStr
    of "DAY": dataType(dtDateDays)
    of "MILLISECOND": dataType(dtDateMilliseconds)
    else: raise newException(ValueError, "invalid date unit")
  of "time", "timestamp", "duration":
    let dt = unitDataType(t["unit"].getStr, name)
    if name == "timestamp" and t.hasKey("timezone"):
      result = dt
      result.timezone = t["timezone"].getStr # LCOV_EXCL_LINE timestamp timezone assignment
      return
    dt
  of "interval":
    case t["unit"].getStr
    of "YEAR_MONTH": dataType(dtIntervalMonths)
    of "DAY_TIME": dataType(dtIntervalDaysTime)
    of "MONTH_DAY_NANO": dataType(dtIntervalMonthDayNanoseconds)
    else: raise newException(ValueError, "invalid interval unit")
  of "list": dataType(dtList)
  of "largelist": dataType(dtLargeList)
  of "listview": dataType(dtListView)
  of "largelistview": dataType(dtLargeListView)
  of "fixedsizelist":
    var dt = dataType(dtFixedSizeList)
    dt.listSize = intField(t, "listSize")
    dt
  of "struct": dataType(dtStruct)
  of "map": dataType(dtMap)
  of "union":
    var dt: DataType
    dt.kind = case t["mode"].getStr
      of "SPARSE": dtSparseUnion
      of "DENSE": dtDenseUnion
      else: raise newException(ValueError, "invalid union mode")
    var ids: seq[int8]
    if t.hasKey("typeIds"):
      for id in t["typeIds"]:
        ids.add int8(id.getInt)
    dt.typeIds = ids
    dt
  of "runendencoded": dataType(dtRunEndEncoded)
  else:
    raise newException(ValueError, "unknown field type '" & name & "'")

proc dictionaryKeyType(field: JsonNode): DataType =
  let it = field["dictionary"]["indexType"]
  intType(intField(it, "bitWidth"), it["isSigned"].getBool,
          "dictionary index")

proc applyFieldMeta(a: var Array, field: JsonNode) =
  ## Copies a field's name, metadata and nullable flag onto `a`.
  a.name = field["name"].getStr
  a.metadata = metaPairs(field)
  if field.hasKey("nullable") and field["nullable"].getBool:
    a.flags = a.flags + {afNullable}

proc templateFromField(field: JsonNode): Array =
  ## Empty array template of `field`'s type (recursing into children).
  let dt = fieldType(field["type"])
  var children: seq[Array]
  if field.hasKey("children"):
    for c in field["children"]:
      children.add templateFromField(c)
  var dict = none(Array)
  if field.hasKey("dictionary"):
    # The value type comes from the dictionary data.
    var altered = copy(field)
    if altered.hasKey("metadata"):
      altered.delete("metadata")
    if altered.hasKey("dictionary"):
      altered.delete("dictionary")
    dict = some(templateFromField(altered))
    let keyDt = dictionaryKeyType(field)
    result = newEmptyArray(keyDt, @[], dict)
    applyFieldMeta(result, field)
    if field["dictionary"].hasKey("isOrdered") and
        field["dictionary"]["isOrdered"].getBool:
      result.flags = result.flags + {afDictionaryOrdered}
    return
  result = newEmptyArray(dt, children)
  applyFieldMeta(result, field)

proc readJsonSchema*(j: JsonNode): Array =
  ## Root struct template (empty), with schema metadata.
  var fields: seq[Array]
  for f in j["schema"]["fields"]:
    fields.add templateFromField(f)
  result = newEmptyArray(dataType(dtStruct), fields, name = "")
  result.nullCount = 0
  result.metadata = metaPairs(j["schema"])

proc hexToBytes(s: string): seq[byte] =
  ## Decodes a hex string; raises `ValueError` for odd length or a bad digit.
  let decoded = parseHexStr(s)
  result = @(decoded.toOpenArrayByte(0, decoded.high)) # LCOV_EXCL_LINE hex byte assembly

proc storeInts(buf: var Buffer, dt: DataType, vals: openArray[int64]) =
  ## Stores `vals` as the integer or temporal payload of `dt`.
  let k = dt.kind
  for i, v in vals:
    case k
    of dtInt8: store(buf, i, int8(v))
    of dtUInt8: store(buf, i, uint8(v))
    of dtInt16: store(buf, i, int16(v))
    of dtUInt16: store(buf, i, uint16(v))
    of dtInt32, dtDateDays, dtTimeSeconds, dtTimeMilliseconds,
       dtIntervalMonths:
      store(buf, i, int32(v))
    of dtUInt32: store(buf, i, uint32(v))
    of dtInt64, dtDateMilliseconds, dtTimeMicroseconds, dtTimeNanoseconds,
       dtDurationSeconds, dtDurationMilliseconds, dtDurationMicroseconds,
       dtDurationNanoseconds, dtTimestampSeconds, dtTimestampMilliseconds,
       dtTimestampMicroseconds, dtTimestampNanoseconds:
      store(buf, i, v)
    of dtUInt64: store(buf, i, uint64(v))
    else: discard

proc jsonInts(node: JsonNode): seq[int64] =
  for x in node:
    if x.kind == JString:
      result.add parseBiggestInt(x.getStr)
    else:
      result.add x.getBiggestInt

proc validityBuffer(node: JsonNode): Buffer =
  if not node.hasKey("VALIDITY"):
    return newBuffer(0)
  let v = node["VALIDITY"]
  if v.len == 0:
    return newBuffer(0)
  var bits = newSeq[bool](v.len)
  for i in 0 ..< v.len:
    let x = v[i]
    bits[i] = (if x.kind == JString: parseBool(x.getStr) else: x.getInt != 0)
  packValidity(bits)

proc childByName(node: JsonNode, name: string): JsonNode =
  if not node.hasKey("children"):
    return nil
  for c in node["children"]:
    if c["name"].getStr == name:
      return c
  nil

proc buildColumn(column: JsonNode, field: JsonNode, j: JsonNode,
                 isDictionary = true): Array

proc buildDictionary(column: JsonNode, field: JsonNode, j: JsonNode): Array =
  let dict = field["dictionary"] # LCOV_EXCL_LINE dictionary descriptor read
  let id = dict["id"].getInt
  var valueTemplate: Array
  var found = false
  var dictionaryColumn: JsonNode
  if j.hasKey("dictionaries"):
    for d in j["dictionaries"]:
      if d["id"].getInt == id:
        dictionaryColumn = d["data"]["columns"][0]
        found = true
        break
  if not found:
    raise newException(ValueError, "dictionary id " & $id & " not found")
  var altered = copy(field)
  if altered.hasKey("metadata"):
    altered.delete("metadata")
  if altered.hasKey("dictionary"):
    altered.delete("dictionary")
  let dictArr = buildColumn(dictionaryColumn, altered, j, false)
  let keyDt = dictionaryKeyType(field)
  let validBuf = validityBuffer(column)
  let keyVals = jsonInts(column["DATA"])
  var keyBuf = newBuffer(keyVals.len * byteWidth(keyDt))
  storeInts(keyBuf, keyDt, keyVals)
  result = newArrayFromBuffers(keyDt, column["count"].getInt,
                               @[validBuf, keyBuf], @[], some(dictArr))
  applyFieldMeta(result, field)
  if dict.hasKey("isOrdered") and dict["isOrdered"].getBool:
    result.flags = result.flags + {afDictionaryOrdered}

proc buildColumn(column: JsonNode, field: JsonNode, j: JsonNode,
                 isDictionary = true): Array =
  if isDictionary and field.hasKey("dictionary"):
    return buildDictionary(column, field, j)
  let dt = fieldType(field["type"])
  let count = column["count"].getInt
  let k = dt.kind
  let validBuf = validityBuffer(column)
  proc finish(bufs: seq[Buffer], children: seq[Array] = @[],
              dict = none(Array)): Array =
    result = newArrayFromBuffers(dt, count, bufs, children, dict)
    applyFieldMeta(result, field)
  case k
  of dtNull:
    result = finish(@[])
    result.nullCount = count
  of dtBool:
    var bits = newSeq[bool](0)
    if column.hasKey("DATA"):
      for x in column["DATA"]:
        bits.add (if x.kind == JString: parseBool(x.getStr) else: x.getBool)
    result = finish(@[validBuf, packBits(bits)])
  of signedIntKinds + unsignedIntKinds + intTemporalKinds:
    let vals = jsonInts(column["DATA"])
    var data = newBuffer(vals.len * byteWidth(dt))
    storeInts(data, dt, vals)
    result = finish(@[validBuf, data])
  of floatKinds:
    let vals = column["DATA"]
    var data = newBuffer(vals.len * byteWidth(dt))
    for i in 0 ..< vals.len:
      let x = vals[i]
      let f = if x.kind == JString: parseFloat(x.getStr) else: x.getFloat
      case k
      of dtFloat16: store(data, i, toFloat16(float32(f)))
      of dtFloat32: store(data, i, float32(f))
      else: store(data, i, f)
    result = finish(@[validBuf, data])
  of dtIntervalDaysTime:
    var data = newBuffer(count * 8)
    if column.hasKey("DATA"):
      let dn = column["DATA"]
      for i in 0 ..< dn.len:
        let x = dn[i]
        var v = DaysTimeInterval(days: int32(x["days"].getInt),
                                 milliseconds: int32(x["milliseconds"].getInt))
        store(data, i, v)
    result = finish(@[validBuf, data])
  of dtIntervalMonthDayNanoseconds:
    var data = newBuffer(count * 16)
    if column.hasKey("DATA"):
      let dn = column["DATA"]
      for i in 0 ..< dn.len:
        let x = dn[i]
        var v = MonthDayNanoInterval(months: int32(x["months"].getInt),
                                     days: int32(x["days"].getInt),
                                     nanoseconds: x[
                                         "nanoseconds"].getBiggestInt)
        store(data, i, v)
    result = finish(@[validBuf, data])
  of dtDecimal32, dtDecimal64, dtDecimal128, dtDecimal256:
    let vals = column["DATA"]
    let w = byteWidth(dt)
    var data = newBuffer(vals.len * w)
    for i in 0 ..< vals.len:
      let x = vals[i]
      let s = if x.kind == JString: x.getStr else: $x.getBiggestInt
      let v = parseInt256(s)
      case k
      of dtDecimal32: store(data, i, int32(toInt64(v)))
      of dtDecimal64: store(data, i, toInt64(v))
      of dtDecimal128: store(data, i, toInt128(v))
      else: store(data, i, v)
    result = finish(@[validBuf, data])
  of dtFixedSizeBinary:
    let vals = column["DATA"]
    var data = newBuffer(count * dt.byteWidth)
    for i in 0 ..< vals.len:
      let x = vals[i]
      let bytes = hexToBytes(x.getStr)
      if bytes.len != dt.byteWidth:
        raise newException(ValueError, "fixed-size binary width mismatch")
      if bytes.len > 0:
        copyMem(offsetPtr(data.dataPtr, i * dt.byteWidth), unsafeAddr bytes[0],
                bytes.len)
    result = finish(@[validBuf, data])
  of varBinaryKinds:
    let wide = k in {dtLargeString, dtLargeBinary}
    var offsets = newBuffer((count + 1) * offsetWidth(k))
    var data = newBuffer(0)
    var off = 0'i64
    let valsNode = column["DATA"]
    for i in 0 ..< count:
      if i < valsNode.len:
        let x = valsNode[i]
        var bytes: seq[byte]
        if k in {dtString, dtLargeString}:
          let s = x.getStr
          bytes = newSeq[byte](s.len)
          if s.len > 0:
            copyMem(addr bytes[0], unsafeAddr s[0], s.len)
        else:
          bytes = hexToBytes(x.getStr)
        if bytes.len > 0:
          data.add(bytes)
        off += bytes.len
      if wide:
        store(offsets, i + 1, off)
      else:
        store(offsets, i + 1, int32(off))
    result = finish(@[validBuf, offsets, data])
  of viewKinds:
    var views = newBuffer(count * viewSize)
    var dataBuffers: seq[Buffer]
    let viewsNode = column["VIEWS"]
    let variadic = column["VARIADIC_DATA_BUFFERS"]
    var buffers: seq[seq[byte]]
    for x in variadic:
      buffers.add hexToBytes(x.getStr)
    for i in 0 ..< count:
      if i < viewsNode.len:
        let v = viewsNode[i]
        var w: ViewWord
        w.len = int32(v["SIZE"].getInt)
        if v.hasKey("INLINED"):
          var inlineStr: seq[byte]
          if k == dtStringView:
            let s = v["INLINED"].getStr
            inlineStr = newSeq[byte](s.len)
            if s.len > 0:
              copyMem(addr inlineStr[0], unsafeAddr s[0], s.len)
          else:
            inlineStr = hexToBytes(v["INLINED"].getStr)
          if inlineStr.len != int(w.len) or int(w.len) > viewInlineSize:
            raise newException(ValueError, "inline view size mismatch")
          if inlineStr.len > 0:
            copyMem(addr w.prefix[0], unsafeAddr inlineStr[0], inlineStr.len)
        else:
          w.bufIdx = int32(v["BUFFER_INDEX"].getInt)
          w.offset = int32(v["OFFSET"].getInt)
          let prefix = hexToBytes(v["PREFIX_HEX"].getStr)
          if prefix.len > 0:
            copyMem(addr w.prefix[0], unsafeAddr prefix[0],
                    min(prefix.len, viewPrefixSize))
        copyMem(offsetPtr(views.dataPtr, i * viewSize), addr w, viewSize)
    for b in buffers:
      dataBuffers.add toBuffer(b)
    if dataBuffers.len == 0:
      dataBuffers.add newBuffer(0)
    var bufs: seq[Buffer] = @[validBuf, views]
    for b in dataBuffers:
      bufs.add b
    result = finish(bufs)
  of dtList, dtLargeList:
    var children: seq[Array]
    let childField = field["children"][0]
    let childColumn = childByName(column, childField["name"].getStr)
    children.add buildColumn(childColumn, childField, j)
    var offsets = newBuffer((count + 1) * offsetWidth(k))
    var offs = jsonInts(column["OFFSET"])
    if offs.len == 0:
      offs = @[0'i64]
    for i, v in offs:
      if k == dtLargeList:
        store(offsets, i, v)
      else:
        store(offsets, i, int32(v))
    result = finish(@[validBuf, offsets], children)
  of dtListView, dtLargeListView:
    var children: seq[Array]
    let childField = field["children"][0]
    let childColumn = childByName(column, childField["name"].getStr)
    children.add buildColumn(childColumn, childField, j)
    let w = offsetWidth(k)
    var offsets = newBuffer(count * w)
    var sizes = newBuffer(count * w)
    let offs = jsonInts(column["OFFSET"])
    let szs = jsonInts(column["SIZE"])
    for i in 0 ..< count:
      if w == 8:
        if i < offs.len:
          store(offsets, i, offs[i])
          store(sizes, i, szs[i])
      else:
        if i < offs.len:
          store(offsets, i, int32(offs[i]))
          store(sizes, i, int32(szs[i]))
    result = finish(@[validBuf, offsets, sizes], children)
  of dtFixedSizeList:
    var children: seq[Array]
    let childField = field["children"][0]
    let childColumn = childByName(column, childField["name"].getStr)
    children.add buildColumn(childColumn, childField, j)
    result = finish(@[validBuf], children)
  of dtStruct:
    var children: seq[Array]
    for childField in field["children"]:
      let childColumn = childByName(column, childField["name"].getStr)
      children.add buildColumn(childColumn, childField, j)
    result = finish(@[validBuf], children)
  of dtMap:
    var children: seq[Array]
    let entriesField = field["children"][0]
    let entriesColumn = childByName(column, entriesField["name"].getStr)
    children.add buildColumn(entriesColumn, entriesField, j)
    var offsets = newBuffer((count + 1) * 4)
    var offs = jsonInts(column["OFFSET"])
    if offs.len == 0:
      offs = @[0'i64]
    for i, v in offs:
      store(offsets, i, int32(v))
    result = finish(@[validBuf, offsets], children)
  of dtSparseUnion:
    var children: seq[Array]
    for childField in field["children"]:
      let childColumn = childByName(column, childField["name"].getStr)
      children.add buildColumn(childColumn, childField, j)
    var tids = newBuffer(count)
    if column.hasKey("TYPE_ID"):
      let tn = column["TYPE_ID"]
      for i in 0 ..< tn.len:
        store(tids, i, int8(tn[i].getInt))
    result = finish(@[tids], children)
  of dtDenseUnion:
    var children: seq[Array]
    for childField in field["children"]:
      let childColumn = childByName(column, childField["name"].getStr)
      children.add buildColumn(childColumn, childField, j)
    var tids = newBuffer(count)
    var offs = newBuffer(count * sizeof(int32))
    if column.hasKey("TYPE_ID"):
      let tn = column["TYPE_ID"]
      for i in 0 ..< tn.len:
        store(tids, i, int8(tn[i].getInt))
    if column.hasKey("OFFSET"):
      let ov = jsonInts(column["OFFSET"])
      for i in 0 ..< ov.len:
        store(offs, i, int32(ov[i]))
    result = finish(@[tids, offs], children)
  of dtRunEndEncoded:
    var children: seq[Array]
    for childField in field["children"]:
      let childColumn = childByName(column, childField["name"].getStr)
      children.add buildColumn(childColumn, childField, j)
    result = newArrayFromBuffers(dt, count, @[], children)
    result.nullCount = 0
    applyFieldMeta(result, field)

proc readJsonBatch*(j: JsonNode, i: int): Array =
  ## Materialize batch `i` of a parsed integration JSON file as a struct array.
  ##
  ## The schema template comes from `j["schema"]`; per-batch columns must match
  ## it in count. Raises `IndexDefect` when `i` is out of range and
  ## `ValueError` for a column/type mismatch or unsupported type.
  let batches = j["batches"]
  if i < 0 or i >= batches.len:
    raise newException(IndexDefect,
      "index " & $i & " not in 0 ..< " & $batches.len)
  let batch = batches[i]
  var columns: seq[Array]
  var fields: seq[Array]
  let schemaFields = j["schema"]["fields"]
  if batch["columns"].len != schemaFields.len:
    raise newException(ValueError, "column count does not match schema")
  for idx in 0 ..< batch["columns"].len:
    let column = batch["columns"][idx]
    let name = column["name"].getStr
    let fieldNode = schemaFields[idx]
    var arr = buildColumn(column, fieldNode, j)
    arr.name = name
    columns.add arr
    var f = emptyLike(arr)
    f.name = name
    f.metadata = metaPairs(fieldNode)
    if fieldNode["nullable"].getBool:
      f.flags = f.flags + {afNullable}
    fields.add f
  result = newArrayFromBuffers(dataType(dtStruct), batch["count"].getInt,
                               @[newBuffer(0)], columns)
  result.metadata = metaPairs(j["schema"])
