import std/[unittest, os, json, strutils, options, algorithm, sequtils]
import saezh
import saezh/integration/[json_reader, compare]
import ../helpers

const jsonDir = currentSourcePath.parentDir / "jsons"

proc jsonPaths(): seq[string] =
  for kind, path in walkDir(jsonDir):
    if kind == pcFile and path.endsWith(".json"):
      result.add path
  result.sort()

suite "integration JSON reader":
  ltest "every file parses, round-trips and diffs cleanly":
    let paths = jsonPaths()
    check paths.len == 31
    for path in paths:
      let j = readJsonFile(path)
      let schema = readJsonSchema(j)
      # Schema round trip through the C interface.
      var exportedSchema = exportArrowSchema(schema)
      var sch = exportedSchema
      let importedSchema = importArrowSchema(sch)
      check schemaDiff("Batch Schema", importedSchema, schema) == ""
      for i in 0 ..< batchCount(j):
        let batch = readJsonBatch(j, i)
        check arrayDiff("Batch " & $i, batch, batch) == ""
        var ex = exportArrow(batch)
        let imported = importArrow(ex.array, ex.schema)
        check arrayDiff("Batch " & $i, imported, batch) == ""

  ltest "primitive.json targeted values":
    let j = readJsonFile(jsonDir / "primitive.json")
    let batch = readJsonBatch(j, 0)
    let names = batch.children.mapIt(it.name)
    let int64Idx = names.find("int64_nullable")
    check int64Idx >= 0
    let col = batch.children[int64Idx]
    let jsonCol = j["batches"][0]["columns"][int64Idx]
    check col.len == jsonCol["count"].getInt
    for i in 0 ..< min(col.len, 3):
      if jsonCol["VALIDITY"][i].getInt != 0:
        let dataNode = jsonCol["DATA"][i]
        let expected = if dataNode.kind == JString:
          parseBiggestInt(dataNode.getStr)
        else:
          dataNode.getBiggestInt
        check col[i].intVal == expected
    let utf8Idx = names.find("utf8_nullable")
    check utf8Idx >= 0
    let ucol = batch.children[utf8Idx]
    let ujson = j["batches"][0]["columns"][utf8Idx]
    if ujson["VALIDITY"][3].getInt != 0:
      check ucol[3].bytesVal == ujson["DATA"][3].getStr

  ltest "decimal256 76-digit value":
    let j = readJsonFile(jsonDir / "decimal256.json")
    let batch = readJsonBatch(j, 0)
    var found = false
    for i in 0 ..< batch.children.len:
      let col = batch.children[i]
      if col.kind == dtDecimal256:
        for k in 0 ..< col.len:
          let v = col[k]
          if v.kind != dtNull and abs(int(v.decVal.limbs[3] shr 63)) == 1:
            discard
        found = true
        break
    check found

  ltest "views inline vs out-of-line":
    let j = readJsonFile(jsonDir / "binary_view.json")
    let batch = readJsonBatch(j, 1)
    let bv = batch.children[0]
    check bv.kind == dtBinaryView
    check bv[1].bytesVal == "\x73"
    check bv[6].bytesVal.len == 6
    let sv = batch.children[1]
    check sv.kind == dtStringView
    check sv[0].bytesVal == "gfill3b"

  ltest "run_end_encoded length shorter than run end":
    let j = readJsonFile(jsonDir / "run_end_encoded.json")
    let batch = readJsonBatch(j, 1)
    let ree = batch.children[0]
    check ree.kind == dtRunEndEncoded
    check ree.len == 7
    let first = ree[0]
    for i in 1 ..< 7:
      check ree[i] == first

  ltest "nested dictionaries":
    let j = readJsonFile(jsonDir / "dictionary-nested.json")
    let batch = readJsonBatch(j, 0)
    check batch.children.len == 2
    for c in batch.children:
      check c.isDictionary

  ltest "duplicate field names":
    let j = readJsonFile(jsonDir / "duplicate_fieldnames.json")
    let batch = readJsonBatch(j, 0)
    check batch.children.len == 3
    check batch.children[0].name == "ints"
    check batch.children[1].name == "ints"

  ltest "non-canonical map names preserved":
    let j = readJsonFile(jsonDir / "non_canonical_map.json")
    let schema = readJsonSchema(j)
    check schema.children[0].name == "map_other_names"
    check schema.children[0].children[0].name == "some_entries"
    check schema.children[0].children[0].children[0].name == "some_key"
    check schema.children[0].children[0].children[1].name == "some_value"

  ltest "no batches":
    let j = readJsonFile(jsonDir / "primitive_no_batches.json")
    check batchCount(j) == 0
    let schema = readJsonSchema(j)
    check schema.children.len == 30

  ltest "missing file raises IOError":
    expect IOError:
      discard readJsonFile(jsonDir / "does-not-exist.json")

  ltest "unknown type name raises ValueError":
    var j = parseJson("""{"schema": {"fields": [{"name": "x",
      "type": {"name": "nonsense"}, "nullable": true, "children": []}],
      "metadata": []}, "batches": []}""")
    expect ValueError:
      discard readJsonSchema(j)

  ltest "batch index out of range raises IndexDefect":
    let j = readJsonFile(jsonDir / "primitive.json")
    expect IndexDefect:
      discard readJsonBatch(j, 99)
