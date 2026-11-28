## Arrow integration JSON files: schema parse and batch decode.

import std/[json, os, strutils, algorithm]
import saezh
import saezh/integration/json_reader
import bench_common

const jsonDir = currentSourcePath.parentDir / ".." / "tests" / "integration" / "jsons"

proc main() =
  setup("Integration JSON reader")
  if not dirExists(jsonDir):
    echo "skipped: ", jsonDir, " not found"
    return
  var paths: seq[string]
  for kind, path in walkDir(jsonDir):
    if kind == pcFile and path.endsWith(".json"):
      paths.add path
  paths.sort()
  # "Size" is the number of JSON files parsed, so the full mode walks all 31.
  let fileCount = paths.len
  let sizes = (if config().quick: @[1, 3, min(10, fileCount)]
               else: @[1, 5, min(10, fileCount), fileCount])

  proc load(n: int): seq[JsonNode] =
    for i in 0 ..< min(n, paths.len):
      result.add readJsonFile(paths[i])

  bench("readJsonFile + readJsonSchema", sizes,
        load,
        proc(nodes: seq[JsonNode]) =
          for j in nodes:
            keep readJsonSchema(j).len)
  bench("readJsonFile + readJsonBatch", sizes,
        load,
        proc(nodes: seq[JsonNode]) =
          for j in nodes:
            for b in 0 ..< batchCount(j):
              keep readJsonBatch(j, b).len)
  keep sinkValue()
  finish()

when isMainModule:
  main()
