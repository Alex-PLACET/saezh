## String / binary arrays: construct, access, iterate, append, equality.

import std/[options]
import saezh
import bench_common

proc main() =
  setup("Strings and binary")
  let sizeList = sizes()
  let full = sizeList[^1]
  let allVals = (block:
    var v = newSeq[string](full)
    for i in 0 ..< full:
      v[i] = "value-" & $i
    v)
  let allValidity = validityFor(full, 10)

  bench("StringArray.new", sizeList,
        proc(n: int): seq[string] = allVals[0 ..< n],
        proc(vals: seq[string]) =
    let a = newStringArray(vals, nullable = false)
    keep a.len)
  bench("StringArray.new 10% null", sizeList,
        proc(n: int): seq[bool] = allValidity[0 ..< n],
        proc(validity: seq[bool]) =
    let a = newStringArray(allVals[0 ..< validity.len], validity)
    keep a.len)
  bench("StringArray.[]", sizeList,
        proc(n: int): StringArray = newStringArray(allVals[0 ..< n]),
        proc(a: StringArray) =
    for i in 0 ..< a.len:
      let v = a[i]
      if v.isSome:
        keep v.get.len)
  bench("StringArray.bytesAt", sizeList,
        proc(n: int): StringArray = newStringArray(allVals[0 ..< n]),
        proc(a: StringArray) =
    for i in 0 ..< a.len:
      keep a.bytesAt(i).len)
  bench("StringArray.items", sizeList,
        proc(n: int): StringArray = newStringArray(allVals[0 ..< n]),
        proc(a: StringArray) =
    for v in a.items:
      keep v.isSome)
  bench("StringArray.add", sizeList,
        proc(n: int): seq[string] = allVals[0 ..< n],
        proc(vals: seq[string]) =
    var a = newStringArray(newSeq[string](), nullable = false)
    for v in vals:
      a.add(v)
    keep a.len)
  bench("StringArray.add(openArray)", sizeList,
        proc(n: int): seq[string] = allVals[0 ..< n],
        proc(vals: seq[string]) =
    var a = newStringArray(newSeq[string](), nullable = false)
    a.add(vals)
    keep a.len)
  bench("StringViewArray.add", sizeList,
        proc(n: int): seq[string] = allVals[0 ..< n],
        proc(vals: seq[string]) =
    var a = newStringViewArray(newSeq[string](), nullable = false)
    for v in vals:
      a.add(v)
    keep a.len)
  bench("StringViewArray.add(openArray)", sizeList,
        proc(n: int): seq[string] = allVals[0 ..< n],
        proc(vals: seq[string]) =
    var a = newStringViewArray(newSeq[string](), nullable = false)
    a.add(vals)
    keep a.len)
  bench("StringArray.equalArrays", sizeList,
        proc(n: int): StringArray = newStringArray(allVals[0 ..< n]),
        proc(a: StringArray) =
    keep equalArrays(a.asArray, a.asArray))
  bench("LargeStringArray.new", sizeList,
        proc(n: int): seq[string] = allVals[0 ..< n],
        proc(vals: seq[string]) =
    let a = newLargeStringArray(vals, nullable = false)
    keep a.len)
  finish()

when isMainModule:
  main()
