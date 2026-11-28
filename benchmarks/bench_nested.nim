## Nested layouts: list, struct, map, dictionary, run-end encoded, unions.

import std/[options]
import saezh
import bench_common

proc main() =
  setup("Nested layouts")
  let sizeList = sizes()
  let full = sizeList[^1] * 2          # list/map child entries
  let keysVals = (block:
    var v = newSeq[string](full)
    for i in 0 ..< full:
      v[i] = "k" & $i
    v)
  let intVals = (block:
    var v = newSeq[int32](full)
    for i in 0 ..< full:
      v[i] = int32(i and 0x3f)
    v)
  var offsets: seq[int] = @[0]
  for i in 0 ..< sizeList[^1]:
    offsets.add (i + 1) * 2

  let child = newStringArray(keysVals)
  bench("ListArray.new", sizeList,
        proc(n: int): seq[int] = offsets[0 .. n],
        proc(off: seq[int]) =
          let a = newListArray(child.toArray, off)
          keep a.len)
  bench("ListArray.[]", sizeList,
        proc(n: int): ListArray =
          newListArray(newStringArray(keysVals[0 ..< n * 2]).toArray,
                       offsets[0 .. n]),
        proc(a: ListArray) =
          for i in 0 ..< a.len:
            keep ($a[i]).len)
  keep child.len

  let intChild = newPrimitiveArray[int32](intVals, nullable = false)
  bench("StructArray.new", sizeList,
        proc(n: int): StructArray =
          newStructArray(@[intChild[0 ..< n].toArray,
                           newStringArray(keysVals[0 ..< n]).toArray]),
        proc(a: StructArray) =
          keep a.len)
  bench("StructArray.[]", sizeList,
        proc(n: int): StructArray =
          newStructArray(@[intChild[0 ..< n].toArray,
                           newStringArray(keysVals[0 ..< n]).toArray]),
        proc(a: StructArray) =
          for i in 0 ..< a.len:
            keep ($a[i]).len)

  bench("MapArray.new", sizeList,
        proc(n: int): seq[int] = offsets[0 .. n],
        proc(off: seq[int]) =
          let a = newMapArray(newStringArray(keysVals[0 ..< (off.len - 1) * 2]).toArray,
                              intChild[0 ..< (off.len - 1) * 2].toArray, off)
          keep a.len)
  bench("MapArray.[]", sizeList,
        proc(n: int): MapArray =
          newMapArray(newStringArray(keysVals[0 ..< n * 2]).toArray,
                      intChild[0 ..< n * 2].toArray, offsets[0 .. n]),
        proc(a: MapArray) =
          for i in 0 ..< a.len:
            keep ($a[i]).len)

  let dictVals = newStringArray(@["a", "b", "c", "d"], nullable = false)
  bench("DictionaryArray.new", sizeList,
        proc(n: int): seq[int8] =
          var k = newSeq[int8](n)
          for i in 0 ..< n:
            k[i] = int8(i and 3)
          k,
        proc(keys: seq[int8]) =
          let a = newDictionaryArray[int8](keys, dictVals.toArray)
          keep a.len)
  bench("DictionaryArray.valueAt", sizeList,
        proc(n: int): DictionaryArray[int8] =
          var k = newSeq[int8](n)
          for i in 0 ..< n:
            k[i] = int8(i and 3)
          newDictionaryArray[int8](k, dictVals.toArray),
        proc(a: DictionaryArray[int8]) =
          for i in 0 ..< a.len:
            keep ($a[i]).len)

  var runEnds = newSeq[int32](16)
  for i in 0 ..< runEnds.len:
    runEnds[i] = int32((i + 1) * (sizeList[^1] div 16))
  var reRaw = newSeq[int32](runEnds.len)
  for i in 0 ..< reRaw.len:
    reRaw[i] = int32(i)
  let reValues = newPrimitiveArray[int32](reRaw, nullable = false)
  bench("RunEndEncodedArray.new", sizeList,
        proc(n: int): seq[int32] = runEnds,
        proc(re: seq[int32]) =
          let a = newRunEndEncodedArray(
            newPrimitiveArray[int32](re, nullable = false).toArray,
            reValues.toArray)
          keep a.len)
  bench("RunEndEncodedArray.valueAt", sizeList,
        proc(n: int): RunEndEncodedArray =
          newRunEndEncodedArray(
            newPrimitiveArray[int32](runEnds, nullable = false).toArray,
            reValues.toArray),
        proc(a: RunEndEncodedArray) =
          for i in 0 ..< a.len:
            keep ($a[i]).len)

  let ints = newPrimitiveArray[int32](intVals, nullable = false)
  let strs = newStringArray(keysVals)
  bench("SparseUnion.[]", sizeList,
        proc(n: int): UnionArray =
          var ids = newSeq[int8](n)
          for i in 0 ..< n:
            ids[i] = int8(i and 1)
          newSparseUnionArray(@[ints[0 ..< n].toArray,
                                strs[0 ..< n].toArray], ids),
        proc(a: UnionArray) =
          for i in 0 ..< a.len:
            keep ($a[i]).len)
  bench("DenseUnion.[]", sizeList,
        proc(n: int): UnionArray =
          var ids = newSeq[int8](n)
          var offs = newSeq[int32](n)
          for i in 0 ..< n:
            ids[i] = int8(i and 1)
            offs[i] = int32(i div 2)
          newDenseUnionArray(@[ints[0 ..< (n div 2) + 1].toArray,
                                strs[0 ..< (n div 2) + 1].toArray], ids, offs),
        proc(a: UnionArray) =
          for i in 0 ..< a.len:
            keep ($a[i]).len)
  keep sinkValue()
  finish()

when isMainModule:
  main()
