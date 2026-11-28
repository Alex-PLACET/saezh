## Fixed-size binary arrays: construct, access, iterate, append, copy.

import std/[options]
import saezh
import bench_common

proc main() =
  setup("Fixed-size binary")
  const width = 8
  let allVals = (block:
    var v = newSeq[seq[byte]](sizes()[^1])
    for i in 0 ..< v.len:
      v[i] = newSeq[byte](width)
      for j in 0 ..< width:
        v[i][j] = byte((i + j) and 0xff)
    v)
  let allValidity = (block:
    var v = newSeq[bool](allVals.len)
    for i in 0 ..< v.len:
      v[i] = i mod 10 != 0
    v)
  let sizeList = sizes()

  bench("FixedSizeBinaryArray.new", sizeList,
        proc(n: int): seq[seq[byte]] = allVals[0 ..< n],
        proc(vals: seq[seq[byte]]) =
          let a = newFixedSizeBinaryArray(vals, width, nullable = false)
          keep a.len)
  bench("FixedSizeBinaryArray.[]", sizeList,
        proc(n: int): FixedSizeBinaryArray =
          newFixedSizeBinaryArray(allVals[0 ..< n], width, nullable = false),
        proc(a: FixedSizeBinaryArray) =
          for i in 0 ..< a.len:
            let v = a[i]
            if v.isSome:
              keep v.get.len)
  bench("FixedSizeBinaryArray.bytesAt", sizeList,
        proc(n: int): FixedSizeBinaryArray =
          newFixedSizeBinaryArray(allVals[0 ..< n], width, nullable = false),
        proc(a: FixedSizeBinaryArray) =
          for i in 0 ..< a.len:
            keep a.bytesAt(i)[0])
  bench("FixedSizeBinaryArray.items", sizeList,
        proc(n: int): FixedSizeBinaryArray =
          newFixedSizeBinaryArray(allVals[0 ..< n], width),
        proc(a: FixedSizeBinaryArray) =
          for v in a.items:
            keep v.isSome)
  bench("FixedSizeBinaryArray.add", sizeList,
        proc(n: int): seq[seq[byte]] = allVals[0 ..< n],
        proc(vals: seq[seq[byte]]) =
          var a = newFixedSizeBinaryArray(newSeq[seq[byte]](), width,
                                          nullable = false)
          for v in vals:
            a.add(v)
          keep a.len)
  bench("FixedSizeBinaryArray.add(openArray)", sizeList,
        proc(n: int): seq[seq[byte]] = allVals[0 ..< n],
        proc(vals: seq[seq[byte]]) =
          var a = newFixedSizeBinaryArray(newSeq[seq[byte]](), width,
                                          nullable = false)
          a.add(vals)
          keep a.len)
  bench("FixedSizeBinaryArray.copy", sizeList,
        proc(n: int): FixedSizeBinaryArray =
          newFixedSizeBinaryArray(allVals[0 ..< n], width),
        proc(a: FixedSizeBinaryArray) =
          var b = a
          keep b.len)
  bench("FixedSizeBinaryArray.zeroNullValues", sizeList,
        proc(n: int): FixedSizeBinaryArray =
          newFixedSizeBinaryArray(allVals[0 ..< n], width, allValidity[0 ..< n]),
        proc(a: FixedSizeBinaryArray) =
          var b = a
          b.zeroNullValues()
          keep b.len)
  keep sinkValue()
  finish()

when isMainModule:
  main()
