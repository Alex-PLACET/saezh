## Synthetic Arrow integration JSON exercising type-name branches the golden
## files do not reach (temporal units, integer widths, intervals, variadic
## view buffers, dictionary lookup and the metadata-free path).
import std/[unittest, json, os, strutils]
import saezh
import saezh/integration/[json_reader, compare]
import ../helpers

proc field(name: string, t: JsonNode, children: JsonNode = newJArray()): JsonNode =
  result = %*{"name": name, "type": t, "nullable": true, "children": children}

proc doc(fields: seq[JsonNode], batches: seq[JsonNode],
         dictionaries: JsonNode = nil): JsonNode =
  result = %*{"schema": {"fields": fields, "metadata": []},
              "batches": batches}
  if dictionaries != nil:
    result["dictionaries"] = dictionaries

suite "JSON type-name branches":
  ltest "duration, time and interval units":
    let fields = @[
      field("dms", %*{"name": "duration", "unit": "MILLISECOND"}),
      field("dus", %*{"name": "duration", "unit": "MICROSECOND"}),
      field("dns", %*{"name": "duration", "unit": "NANOSECOND"}),
      field("tts", %*{"name": "time", "unit": "SECOND", "bitWidth": 32}),
      field("ttu", %*{"name": "time", "unit": "MICROSECOND", "bitWidth": 64}),
      field("ttn", %*{"name": "time", "unit": "NANOSECOND", "bitWidth": 64}),
      field("date", %*{"name": "date", "unit": "DAY"}),
      field("dtm", %*{"name": "date", "unit": "MILLISECOND"}),
      field("ivD", %*{"name": "interval", "unit": "DAY_TIME"}),
      field("ivM", %*{"name": "interval", "unit": "YEAR_MONTH"}),
    ]
    let batch = %*{"count": 1, "columns": [
      {"name": "dms", "count": 1, "VALIDITY": [1], "DATA": ["5"]},
      {"name": "dus", "count": 1, "VALIDITY": [1], "DATA": ["6"]},
      {"name": "dns", "count": 1, "VALIDITY": [1], "DATA": ["7"]},
      {"name": "tts", "count": 1, "VALIDITY": [1], "DATA": [8]},
      {"name": "ttu", "count": 1, "VALIDITY": [1], "DATA": ["9"]},
      {"name": "ttn", "count": 1, "VALIDITY": [1], "DATA": ["10"]},
      {"name": "date", "count": 1, "VALIDITY": [1], "DATA": [11]},
      {"name": "dtm", "count": 1, "VALIDITY": [1], "DATA": ["12"]},
      {"name": "ivD", "count": 1, "VALIDITY": [1],
       "DATA": [{"days": 1, "milliseconds": 2}]},
      {"name": "ivM", "count": 1, "VALIDITY": [1], "DATA": [13]},
    ]}
    let j = doc(fields, @[batch])
    let schema = readJsonSchema(j)
    check schema.children.len == 10
    check schema.children[0].kind == dtDurationMilliseconds
    check schema.children[1].kind == dtDurationMicroseconds
    check schema.children[2].kind == dtDurationNanoseconds
    check schema.children[3].kind == dtTimeSeconds
    check schema.children[4].kind == dtTimeMicroseconds
    check schema.children[5].kind == dtTimeNanoseconds
    check schema.children[6].kind == dtDateDays
    check schema.children[7].kind == dtDateMilliseconds
    check schema.children[8].kind == dtIntervalDaysTime
    check schema.children[9].kind == dtIntervalMonths
    let b = readJsonBatch(j, 0)
    check b.children[8][0].daysTimeVal.days == 1
    check b.children[9][0].intVal == 13

  ltest "integer widths and decimal bit widths":
    let fields = @[
      field("i64", %*{"name": "int", "isSigned": true, "bitWidth": 64}),
      field("u64", %*{"name": "int", "isSigned": false, "bitWidth": 64}),
      field("d32", %*{"name": "decimal", "precision": 5, "scale": 2,
                      "bitWidth": 32}),
      field("d64", %*{"name": "decimal", "precision": 9, "scale": 2,
                      "bitWidth": 64}),
      field("d128", %*{"name": "decimal", "precision": 20, "scale": 2,
                       "bitWidth": 128}),
    ]
    let batch = %*{"count": 1, "columns": [
      {"name": "i64", "count": 1, "VALIDITY": [1], "DATA": ["-5"]},
      {"name": "u64", "count": 1, "VALIDITY": [1], "DATA": ["6"]},
      {"name": "d32", "count": 1, "VALIDITY": [1], "DATA": ["1"]},
      {"name": "d64", "count": 1, "VALIDITY": [1], "DATA": ["2"]},
      {"name": "d128", "count": 1, "VALIDITY": [1], "DATA": ["3"]},
    ]}
    let j = doc(fields, @[batch])
    let schema = readJsonSchema(j)
    check schema.children[0].kind == dtInt64
    check schema.children[1].kind == dtUInt64
    check schema.children[2].kind == dtDecimal32
    check schema.children[3].kind == dtDecimal64
    check schema.children[4].kind == dtDecimal128
    let b = readJsonBatch(j, 0)
    check b.children[0][0].intVal == -5
    check b.children[1][0].uintVal == 6

  ltest "timestamp with and without a timezone":
    let fields = @[
      field("ts", %*{"name": "timestamp", "unit": "MICROSECOND"}),
      field("tsz", %*{"name": "timestamp", "unit": "NANOSECOND",
                      "timezone": "UTC"}),
    ]
    let batch = %*{"count": 1, "columns": [
      {"name": "ts", "count": 1, "VALIDITY": [1], "DATA": ["1"]},
      {"name": "tsz", "count": 1, "VALIDITY": [1], "DATA": ["2"]},
    ]}
    let j = doc(fields, @[batch])
    let schema = readJsonSchema(j)
    check schema.children[0].dataType.timezone == ""
    check schema.children[1].dataType.timezone == "UTC"
    check schema.children[1].kind == dtTimestampNanoseconds

  ltest "views with out-of-line variadic buffers":
    let fields = @[field("sv", %*{"name": "utf8view"})]
    let longVal = "a long string value well over twelve bytes"
    let batch = %*{"count": 2, "columns": [
      {"name": "sv", "count": 2, "VALIDITY": [1, 1],
       "VIEWS": [
         {"SIZE": longVal.len, "PREFIX_HEX": longVal[0 ..< 4].toHex,
          "BUFFER_INDEX": 0, "OFFSET": 0},
         {"SIZE": 3, "INLINED": "abc"}],
       "VARIADIC_DATA_BUFFERS": [longVal.toHex]}]
    }
    let j = doc(fields, @[batch])
    let b = readJsonBatch(j, 0)
    check b.children[0][0].bytesVal == longVal
    check b.children[0][1].bytesVal == "abc"

  ltest "fixed-size binary and binary payloads":
    let fields = @[
      field("fsb", %*{"name": "fixedsizebinary", "byteWidth": 3}),
      field("bin", %*{"name": "binary"}),
    ]
    let batch = %*{"count": 1, "columns": [
      {"name": "fsb", "count": 1, "VALIDITY": [1], "DATA": ["010203"]},
      {"name": "bin", "count": 1, "VALIDITY": [1], "OFFSET": [0, 2],
       "DATA": ["0a0b"]},
    ]}
    let j = doc(fields, @[batch])
    let b = readJsonBatch(j, 0)
    check b.children[0][0].bytesVal.len == 3
    check b.children[1][0].bytesVal == "\x0a\x0b"

  ltest "dictionary values are looked up by id":
    var dictField = field("d", %*{"name": "utf8"})
    dictField["dictionary"] = %*{"id": 7,
      "indexType": {"name": "int", "isSigned": true, "bitWidth": 8},
      "isOrdered": false}
    let fields = @[dictField]
    let dictionaries = %*[{"id": 7, "data": {"count": 2, "columns": [
      {"name": "v", "count": 2, "VALIDITY": [1, 1],
       "OFFSET": [0, 1, 2], "DATA": ["x", "y"]}]}}]
    let batch = %*{"count": 2, "columns": [
      {"name": "d", "count": 2, "VALIDITY": [1, 1], "DATA": [1, 0]}]}
    let j = doc(fields, @[batch], dictionaries)
    let b = readJsonBatch(j, 0)
    check $b.children[0] == "[y, x]"

  ltest "float and half payloads":
    let fields = @[
      field("f32", %*{"name": "floatingpoint", "precision": "SINGLE"}),
      field("f64", %*{"name": "floatingpoint", "precision": "DOUBLE"}),
      field("f16", %*{"name": "floatingpoint", "precision": "HALF"}),
    ]
    let batch = %*{"count": 1, "columns": [
      {"name": "f32", "count": 1, "VALIDITY": [1], "DATA": [1.5]},
      {"name": "f64", "count": 1, "VALIDITY": [1], "DATA": ["2.5"]},
      {"name": "f16", "count": 1, "VALIDITY": [1], "DATA": [1.5]},
    ]}
    let j = doc(fields, @[batch])
    let b = readJsonBatch(j, 0)
    check b.children[0][0].floatVal == 1.5
    check b.children[1][0].floatVal == 2.5
    check b.children[2][0].floatVal == 1.5
