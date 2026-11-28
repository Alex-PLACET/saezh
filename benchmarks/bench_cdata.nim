## C Data Interface: export, import round trip, zero-copy import, schema export.

import saezh
import bench_common

proc arrayFor(n: int): Array =
  var vals = newSeq[int32](n)
  for i in 0 ..< n:
    vals[i] = int32(i and 0x3f)
  newPrimitiveArray[int32](vals, nullable = false).toArray

proc stringArrayFor(n: int): Array =
  var vals = newSeq[string](n)
  for i in 0 ..< n:
    vals[i] = "value-" & $i
  newStringArray(vals).toArray

proc nestedArrayFor(n: int): Array =
  var keys = newSeq[string](n)
  var vals = newSeq[int32](n)
  for i in 0 ..< n:
    keys[i] = "k" & $i
    vals[i] = int32(i and 0x3f)
  var offsets = newSeq[int](n + 1)
  for i in 0 ..< n:
    offsets[i + 1] = i + 1
  newListArray(newStringArray(keys).toArray, offsets).toArray

proc main() =
  setup("C Data Interface")
  let sizeList = sizes()

  bench("exportArrow int32", sizeList,
        proc(n: int): Array = arrayFor(n),
        proc(a: Array) =
          var ex = exportArrow(a)
          keep ex.array.length
          ex.array.release(addr ex.array)
          ex.schema.release(addr ex.schema))
  bench("exportArrow string", sizeList,
        proc(n: int): Array = stringArrayFor(n),
        proc(a: Array) =
          var ex = exportArrow(a)
          keep ex.array.length
          ex.array.release(addr ex.array)
          ex.schema.release(addr ex.schema))
  bench("exportArrow nested", sizeList,
        proc(n: int): Array = nestedArrayFor(n),
        proc(a: Array) =
          var ex = exportArrow(a)
          keep ex.array.length
          ex.array.release(addr ex.array)
          ex.schema.release(addr ex.schema))
  bench("exportArrowSchema int32", sizeList,
        proc(n: int): Array = arrayFor(n),
        proc(a: Array) =
          var s = exportArrowSchema(a)
          keep $s.format
          s.release(addr s))

  # Round trip: export (consumes the array) then import back.
  bench("importArrow round trip int32", sizeList,
        proc(n: int): Array = arrayFor(n),
        proc(a: Array) =
          var ex = exportArrow(a)
          let back = importArrow(ex.array, ex.schema)
          keep back.len)
  bench("importArrow round trip string", sizeList,
        proc(n: int): Array = stringArrayFor(n),
        proc(a: Array) =
          var ex = exportArrow(a)
          let back = importArrow(ex.array, ex.schema)
          keep back.len)

  # Zero-copy view: the source array stays alive across the import.
  bench("importArrowView int32", sizeList,
        proc(n: int): Array = arrayFor(n),
        proc(src: Array) =
          var src = src
          var ex = exportArrowView(src)
          let view = importArrowView(addr ex.array, addr ex.schema)
          keep view.len)
  bench("importArrowView string", sizeList,
        proc(n: int): Array = stringArrayFor(n),
        proc(src: Array) =
          var src = src
          var ex = exportArrowView(src)
          let view = importArrowView(addr ex.array, addr ex.schema)
          keep view.len)
  bench("importArrowView nested", sizeList,
        proc(n: int): Array = nestedArrayFor(n),
        proc(src: Array) =
          var src = src
          var ex = exportArrowView(src)
          let view = importArrowView(addr ex.array, addr ex.schema)
          keep view.len)
  keep sinkValue()
  finish()

when isMainModule:
  main()
