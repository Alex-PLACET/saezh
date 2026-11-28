import std/[unittest, os, strutils, dynlib, algorithm]
import saezh/integration/json_reader
import saezh
import ../helpers

const jsonDir = currentSourcePath.parentDir / "jsons"

type
  ExportSchemaFn = proc (jsonPath: cstring, o: ptr ArrowSchema): cstring
    {.cdecl.}
  ImportSchemaFn = proc (jsonPath: cstring, schema: ptr ArrowSchema): cstring
    {.cdecl.}
  ExportBatchFn = proc (jsonPath: cstring, numBatch: cint,
                        o: ptr ArrowArray): cstring {.cdecl.}
  ImportBatchFn = proc (jsonPath: cstring, numBatch: cint,
                        batch: ptr ArrowArray): cstring {.cdecl.}
  BytesAllocatedFn = proc (): int64 {.cdecl.}

proc jsonPaths(): seq[string] =
  for kind, path in walkDir(jsonDir):
    if kind == pcFile and path.endsWith(".json"):
      result.add path
  result.sort()

suite "C data integration library":
  let libPath = getEnv("SAEZH_INTEGRATION_LIB")
  if libPath.len == 0 or not fileExists(libPath):
    test "library present":
      check false
  else:
    let lib = loadLib(libPath)
    let exportSchema = cast[ExportSchemaFn](lib.symAddr(
      "external_CDataIntegration_ExportSchemaFromJson"))
    let importSchema = cast[ImportSchemaFn](lib.symAddr(
      "external_CDataIntegration_ImportSchemaAndCompareToJson"))
    let exportBatch = cast[ExportBatchFn](lib.symAddr(
      "external_CDataIntegration_ExportBatchFromJson"))
    let importBatch = cast[ImportBatchFn](lib.symAddr(
      "external_CDataIntegration_ImportBatchAndCompareToJson"))
    let bytesAllocated = cast[BytesAllocatedFn](lib.symAddr(
      "external_BytesAllocated"))

    test "all symbols exported":
      check not exportSchema.isNil
      check not importSchema.isNil
      check not exportBatch.isNil
      check not importBatch.isNil
      check not bytesAllocated.isNil

    test "every JSON file through the four Sparrow test cases":
      for path in jsonPaths():
        let base = bytesAllocated()
        var schema: ArrowSchema
        let err1 = exportSchema(path.cstring, addr schema)
        check err1 == nil
        check schema.release != nil
        let err2 = importSchema(path.cstring, addr schema)
        if err2 != nil:
          checkpoint(path & ": " & $err2)
        check err2 == nil
        check schema.release == nil
        # Per batch.
        var j = readJsonFile(path)
        for i in 0 ..< batchCount(j):
          var batch: ArrowArray
          let err3 = exportBatch(path.cstring, cint(i), addr batch)
          if err3 != nil:
            checkpoint(path & " batch " & $i & ": " & $err3)
          check err3 == nil
          check batch.release != nil
          let err4 = importBatch(path.cstring, cint(i), addr batch)
          if err4 != nil:
            check $err4 == ""
          check err4 == nil
          check batch.release == nil
        check bytesAllocated() == base

    test "mismatched batch is reported":
      let path = jsonDir / "primitive.json"
      var batch: ArrowArray
      let err = exportBatch(path.cstring, cint(0), addr batch)
      check err == nil
      let err2 = importBatch(path.cstring, cint(1), addr batch)
      check err2 != nil
      check ("mismatch" in $err2)
      check batch.release == nil

    test "nonexistent path reports an error":
      var schema: ArrowSchema
      let err = exportSchema("/nonexistent/file.json".cstring, addr schema)
      check err != nil

    test "nil pointers report the documented messages":
      var schema: ArrowSchema
      check $exportSchema(jsonDir.cstring, nil) == "Schema is null"
      check $importSchema(jsonDir.cstring, nil) == "Schema is null"
      var batch: ArrowArray
      check $exportBatch(jsonDir.cstring, cint(0), nil) == "Batch is null"
      check $importBatch(jsonDir.cstring, cint(0), nil) == "Batch is null"
      check schema.release == nil
      check batch.release == nil
