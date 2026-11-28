## Arrow integration JSON reader (port of Sparrow's `json_reader`).

import std/[json, options, strutils, os]
import saezh/[types, buffer, bitmap, value, core, ops, array, layouts, bigint,
             float16, metadata, cabi]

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

proc fieldType(t: JsonNode): DataType =
  let name = t["name"].getStr
  case name
  of "null": dataType(dtNull)
  of "bool": dataType(dtBool)
  of "int":
    let signed = t["isSigned"].getBool
    let bits = intField(t, "bitWidth")
    case bits
    of 8: dataType(if signed: dtInt8 else: dtUInt8)
    of 16: dataType(if signed: dtInt16 else: dtUInt16)
    of 32: dataType(if signed: dtInt32 else: dtUInt32)
    of 64: dataType(if signed: dtInt64 else: dtUInt64)
    else: raise newException(ValueError, "invalid int bit width")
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
    let bits = if t.hasKey("bitWidth"): intField(t, "bitWidth") else: 128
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
      result.timezone = t["timezone"].getStr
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
  let signed = it["isSigned"].getBool
  let bits = intField(it, "bitWidth")
  case bits
  of 8: dataType(if signed: dtInt8 else: dtUInt8)
  of 16: dataType(if signed: dtInt16 else: dtUInt16)
  of 32: dataType(if signed: dtInt32 else: dtUInt32)
  of 64: dataType(if signed: dtInt64 else: dtUInt64)
  else: raise newException(ValueError, "invalid dictionary index bit width")

proc templateFromField(field: JsonNode, j: JsonNode): Array =
  ## Empty array template of `field`'s type (recursing into children).
  let dt = fieldType(field["type"])
  var children: seq[Array]
  if field.hasKey("children"):
    for c in field["children"]:
      children.add templateFromField(c, j)
  var dict = none(Array)
  if field.hasKey("dictionary"):
    # The value type comes from the dictionary data.
    let id = field["dictionary"]["id"].getInt
    var valueTemplate: Array
    var altered = copy(field)
    if altered.hasKey("metadata"):
      altered.delete("metadata")
    if altered.hasKey("dictionary"):
      altered.delete("dictionary")
    valueTemplate = templateFromField(altered, j)
    dict = some(valueTemplate)
    var keyDt = dictionaryKeyType(field)
    result = newEmptyArray(keyDt, @[], dict)
    result.name = field["name"].getStr
    result.metadata = metaPairs(field)
    if field.hasKey("nullable") and field["nullable"].getBool:
      result.flags = result.flags + {afNullable}
    if field["dictionary"].hasKey("isOrdered") and
        field["dictionary"]["isOrdered"].getBool:
      result.flags = result.flags + {afDictionaryOrdered}
    return
  result = newEmptyArray(dt, children)
  result.name = field["name"].getStr
  result.metadata = metaPairs(field)
  if field.hasKey("nullable") and field["nullable"].getBool:
    result.flags = result.flags + {afNullable}

proc readJsonSchema*(j: JsonNode): Array =
  ## Root struct template (empty), with schema metadata.
  var fields: seq[Array]
  for f in j["schema"]["fields"]:
    fields.add templateFromField(f, j)
  result = newEmptyArray(dataType(dtStruct), fields, name = "")
  result.nullCount = 0
  result.metadata = metaPairs(j["schema"])

proc hexVal(c: char): int =
  case c
  of '0'..'9': ord(c) - ord('0')
  of 'a'..'f': ord(c) - ord('a') + 10
  of 'A'..'F': ord(c) - ord('A') + 10
  else: -1

proc hexToBytes(s: string): seq[byte] =
  if s.len mod 2 != 0:
    raise newException(ValueError, "invalid hex string length")
  result = newSeq[byte](s.len div 2)
  for i in 0 ..< result.len:
    let hi = hexVal(s[2 * i])
    let lo = hexVal(s[2 * i + 1])
    if hi < 0 or lo < 0:
      raise newException(ValueError, "invalid hex string")
    result[i] = byte(hi * 16 + lo)

proc jsonInts(node: JsonNode): seq[int64] =
  for x in node:
    if x.kind == JString:
      result.add parseBiggestInt(x.getStr)
    else:
      result.add x.getBiggestInt

proc validityBuffer(node: JsonNode, count: int): Buffer =
  if not node.hasKey("VALIDITY"):
    return newBuffer(0)
  let v = node["VALIDITY"]
  if v.len == 0:
    return newBuffer(0)
  var bits = newSeq[bool](v.len)
  var nulls = 0
  for i in 0 ..< v.len:
    let x = v[i]
    bits[i] = (if x.kind == JString: parseBool(x.getStr) else: x.getInt != 0)
    if not bits[i]:
      inc nulls
  if nulls == 0:
    return newBuffer(0)
  packBits(bits)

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
  let dict = field["dictionary"]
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
  var keys: seq[Value]
  for k in jsonInts(column["DATA"]):
    keys.add toValue(k)
  let validBuf = validityBuffer(column, column["count"].getInt)
  let w = byteWidth(keyDt)
  var keyBuf = newBuffer(column["count"].getInt * w)
  for i, k in jsonInts(column["DATA"]):
    case keyDt.kind
    of dtInt8: store(keyBuf, i, int8(k))
    of dtUInt8: store(keyBuf, i, uint8(k))
    of dtInt16: store(keyBuf, i, int16(k))
    of dtUInt16: store(keyBuf, i, uint16(k))
    of dtInt32: store(keyBuf, i, int32(k))
    of dtUInt32: store(keyBuf, i, uint32(k))
    of dtInt64: store(keyBuf, i, k)
    of dtUInt64: store(keyBuf, i, uint64(k))
    else: discard
  result = newArrayFromBuffers(keyDt, column["count"].getInt,
                               @[validBuf, keyBuf], @[], some(dictArr))
  result.name = field["name"].getStr
  result.metadata = metaPairs(field)
  if dict.hasKey("isOrdered") and dict["isOrdered"].getBool:
    result.flags = result.flags + {afDictionaryOrdered}
  if field.hasKey("nullable") and field["nullable"].getBool:
    result.flags = result.flags + {afNullable}

proc buildColumn(column: JsonNode, field: JsonNode, j: JsonNode,
                 isDictionary = true): Array =
  if isDictionary and field.hasKey("dictionary"):
    return buildDictionary(column, field, j)
  let dt = fieldType(field["type"])
  let count = column["count"].getInt
  let k = dt.kind
  let validBuf = validityBuffer(column, count)
  proc finish(bufs: seq[Buffer], children: seq[Array] = @[],
              dict = none(Array)): Array =
    result = newArrayFromBuffers(dt, count, bufs, children, dict)
    result.name = field["name"].getStr
    result.metadata = metaPairs(field)
    if field.hasKey("nullable") and field["nullable"].getBool:
      result.flags = result.flags + {afNullable}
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
  of dtUInt8, dtInt8, dtUInt16, dtInt16, dtUInt32, dtInt32, dtUInt64, dtInt64,
     dtDateDays, dtDateMilliseconds, dtTimeSeconds, dtTimeMilliseconds,
     dtTimeMicroseconds, dtTimeNanoseconds, dtDurationSeconds,
     dtDurationMilliseconds, dtDurationMicroseconds, dtDurationNanoseconds,
     dtTimestampSeconds, dtTimestampMilliseconds, dtTimestampMicroseconds,
     dtTimestampNanoseconds, dtIntervalMonths:
    let vals = jsonInts(column["DATA"])
    let w = byteWidth(dt)
    var data = newBuffer(vals.len * w)
    for i, v in vals:
      case k
      of dtInt8: store(data, i, int8(v))
      of dtUInt8: store(data, i, uint8(v))
      of dtInt16: store(data, i, int16(v))
      of dtUInt16: store(data, i, uint16(v))
      of dtInt32, dtDateDays, dtTimeSeconds, dtTimeMilliseconds,
         dtIntervalMonths:
        store(data, i, int32(v))
      of dtUInt32: store(data, i, uint32(v))
      of dtInt64, dtDateMilliseconds, dtTimeMicroseconds, dtTimeNanoseconds,
         dtDurationSeconds, dtDurationMilliseconds, dtDurationMicroseconds,
         dtDurationNanoseconds, dtTimestampSeconds, dtTimestampMilliseconds,
         dtTimestampMicroseconds, dtTimestampNanoseconds:
        store(data, i, v)
      of dtUInt64: store(data, i, uint64(v))
      else: discard
    result = finish(@[validBuf, data])
  of dtFloat16:
    let vals = column["DATA"]
    var data = newBuffer(vals.len * 2)
    for i in 0 ..< vals.len:
      let x = vals[i]
      let f = if x.kind == JString: parseFloat(x.getStr) else: x.getFloat
      store(data, i, toFloat16(float32(f)))
    result = finish(@[validBuf, data])
  of dtFloat32:
    let vals = column["DATA"]
    var data = newBuffer(vals.len * 4)
    for i in 0 ..< vals.len:
      let x = vals[i]
      let f = if x.kind == JString: parseFloat(x.getStr) else: x.getFloat
      store(data, i, float32(f))
    result = finish(@[validBuf, data])
  of dtFloat64:
    let vals = column["DATA"]
    var data = newBuffer(vals.len * 8)
    for i in 0 ..< vals.len:
      let x = vals[i]
      let f = if x.kind == JString: parseFloat(x.getStr) else: x.getFloat
      store(data, i, f)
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
                                     nanoseconds: x["nanoseconds"].getBiggestInt)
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
  of dtString, dtBinary, dtLargeString, dtLargeBinary:
    let wide = k in {dtLargeString, dtLargeBinary}
    var offsets = newBuffer((count + 1) * (if wide: 8 else: 4))
    var data = newBuffer(0)
    var off = 0'i64
    let valsNode = column["DATA"]
    for i in 0 ..< count:
      if i < valsNode.len:
        let x = valsNode[i]
        var bytes: seq[byte]
        when true:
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
  of dtStringView, dtBinaryView:
    var views = newBuffer(count * 16)
    var dataBuffers: seq[Buffer]
    let viewsNode = column["VIEWS"]
    let variadic = column["VARIADIC_DATA_BUFFERS"]
    var buffers: seq[seq[byte]]
    for x in variadic:
      buffers.add hexToBytes(x.getStr)
    for i in 0 ..< count:
      if i < viewsNode.len:
        let v = viewsNode[i]
        let size = v["SIZE"].getInt
        if v.hasKey("INLINED"):
          var inlineStr: seq[byte]
          if k == dtStringView:
            let s = v["INLINED"].getStr
            inlineStr = newSeq[byte](s.len)
            if s.len > 0:
              copyMem(addr inlineStr[0], unsafeAddr s[0], s.len)
          else:
            inlineStr = hexToBytes(v["INLINED"].getStr)
          if inlineStr.len != size:
            raise newException(ValueError, "inline view size mismatch")
          if size > 0:
            copyMem(offsetPtr(views.dataPtr, i * 16 + 4), unsafeAddr inlineStr[0],
                    size)
          store(views, i * 4, int32(size))
        else:
          let bufIdx = v["BUFFER_INDEX"].getInt
          let offset = v["OFFSET"].getInt
          store(views, i * 4, int32(size))
          let prefix = hexToBytes(v["PREFIX_HEX"].getStr)
          if prefix.len > 0:
            copyMem(offsetPtr(views.dataPtr, i * 16 + 4), unsafeAddr prefix[0],
                    prefix.len)
          store(views, i * 4 + 2, int32(bufIdx))
          store(views, i * 4 + 3, int32(offset))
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
    var offsets = newBuffer((count + 1) * (if k == dtLargeList: 8 else: 4))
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
    let w = if k == dtLargeListView: 8 else: 4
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
    var offs = newBuffer(count * 4)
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
    result.name = field["name"].getStr
    result.metadata = metaPairs(field)
    if field.hasKey("nullable") and field["nullable"].getBool:
      result.flags = result.flags + {afNullable}
  else:
    raise newException(ValueError, "unsupported type")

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
    if fieldNode.hasKey("nullable") and fieldNode["nullable"].getBool:
      f.flags = f.flags + {afNullable}
    fields.add f
  result = newArrayFromBuffers(dataType(dtStruct), batch["count"].getInt,
                               @[newBuffer(0)], columns)
  result.metadata = metaPairs(j["schema"])
