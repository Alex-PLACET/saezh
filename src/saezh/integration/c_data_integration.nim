## Arrow integration test shared library (`--app:lib`).

import std/[json]
import saezh
import saezh/integration/[json_reader, compare]

var lastError: string

proc errPtr(): cstring =
  if lastError.len == 0:
    return nil
  cast[cstring](cast[pointer](unsafeAddr lastError[0]))

proc setError(msg: string): cstring =
  lastError = msg
  errPtr()

proc external_CDataIntegration_ExportSchemaFromJson(jsonPath: cstring,
    o: ptr ArrowSchema): cstring {.exportc, dynlib, cdecl.} =
  if o == nil:
    return setError("Schema is null")
  try:
    let j = readJsonFile($jsonPath)
    let schema = readJsonSchema(j)
    o[] = exportArrowSchema(schema)
    lastError = ""
    nil
  except Exception as e:
    setError(e.msg)

proc external_CDataIntegration_ImportSchemaAndCompareToJson(jsonPath: cstring,
    schema: ptr ArrowSchema): cstring {.exportc, dynlib, cdecl.} =
  if schema == nil:
    return setError("Schema is null")
  try:
    let j = readJsonFile($jsonPath)
    let expected = readJsonSchema(j)
    let imported = importArrowSchemaView(schema)
    if schema.release != nil:
      schema.release(schema)
    schema[] = ArrowSchema()
    let diff = schemaDiff("Batch Schema", imported, expected)
    if diff.len == 0:
      lastError = ""
      nil
    else:
      setError(diff)
  except Exception as e:
    setError(e.msg)

proc external_CDataIntegration_ExportBatchFromJson(jsonPath: cstring,
    numBatch: cint, o: ptr ArrowArray): cstring {.exportc, dynlib, cdecl.} =
  if o == nil:
    return setError("Batch is null")
  try:
    let j = readJsonFile($jsonPath)
    let batch = readJsonBatch(j, int(numBatch))
    o[] = exportArrowArray(batch)
    lastError = ""
    nil
  except Exception as e:
    setError(e.msg)

proc external_CDataIntegration_ImportBatchAndCompareToJson(jsonPath: cstring,
    numBatch: cint, batch: ptr ArrowArray): cstring {.exportc, dynlib,
    cdecl.} =
  if batch == nil:
    return setError("Batch is null")
  try:
    let j = readJsonFile($jsonPath)
    let expected = readJsonBatch(j, int(numBatch))
    var arr = batch[]
    batch[] = ArrowArray()
    var tmpSchema = exportArrowSchema(expected)
    let imported = importArrowArray(arr, tmpSchema)
    if tmpSchema.release != nil:
      tmpSchema.release(addr tmpSchema)
    let diff = arrayDiff("Batch " & $numBatch, imported, expected)
    if diff.len == 0:
      lastError = ""
      nil
    else:
      setError(diff)
  except Exception as e:
    setError(e.msg)

proc external_BytesAllocated(): int64 {.exportc, dynlib, cdecl.} =
  bytesAllocated()
