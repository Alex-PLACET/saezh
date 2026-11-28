## Primitive arrays: construction, access, iteration, append, copy.

import std/[options]
import saezh
import bench_common

template primitiveBench(T: typedesc) =
  var allVals = newSeq[T](sizes()[^1])
  for i in 0 ..< allVals.len:
    when T is bool: allVals[i] = (i and 1) == 0
    elif T is SomeInteger or T is SomeFloat: allVals[i] = T(i and 0x3f)
  var allValidity = newSeq[bool](allVals.len)
  for i in 0 ..< allValidity.len:
    allValidity[i] = i mod 10 != 0

  let tag = "PrimitiveArray[" & $T & "]"
  bench(tag & ".newPrimitiveArray", sizes(),
        proc(n: int): seq[T] = allVals[0 ..< n],
        proc(vals: seq[T]) =
          let a = newPrimitiveArray[T](vals, nullable = false)
          keep a.len)
  bench(tag & ".newPrimitiveArray 10% null", sizes(),
        proc(n: int): seq[bool] = allValidity[0 ..< n],
        proc(validity: seq[bool]) =
          let a = newPrimitiveArray[T](allVals[0 ..< validity.len], validity)
          keep a.len)
  bench(tag & ".[]", sizes(),
        proc(n: int): PrimitiveArray[T] =
          newPrimitiveArray[T](allVals[0 ..< n], nullable = false),
        proc(a: PrimitiveArray[T]) =
          for i in 0 ..< a.len:
            let v = a[i]
            if v.isSome:
              keep v.get)
  bench(tag & ".values", sizes(),
        proc(n: int): PrimitiveArray[T] =
          newPrimitiveArray[T](allVals[0 ..< n], nullable = false),
        proc(a: PrimitiveArray[T]) =
          for v in a.values:
            keep v)
  bench(tag & ".pairs", sizes(),
        proc(n: int): PrimitiveArray[T] =
          newPrimitiveArray[T](allVals[0 ..< n]),
        proc(a: PrimitiveArray[T]) =
          for _, v in a.pairs:
            keep v.isSome)
  bench(tag & ".copy", sizes(),
        proc(n: int): PrimitiveArray[T] =
          newPrimitiveArray[T](allVals[0 ..< n]),
        proc(a: PrimitiveArray[T]) =
          var b = a
          keep b.len)
  bench(tag & ".add", sizes(),
        proc(n: int): seq[T] = allVals[0 ..< n],
        proc(vals: seq[T]) =
          var a = newPrimitiveArray[T](newSeq[T](), nullable = false)
          for v in vals:
            a.add(v)
          keep a.len)
  bench(tag & ".add(openArray)", sizes(),
        proc(n: int): seq[T] = allVals[0 ..< n],
        proc(vals: seq[T]) =
          var a = newPrimitiveArray[T](newSeq[T](), nullable = false)
          a.add(vals)
          keep a.len)

proc main() =
  setup("Primitive arrays")
  primitiveBench int8
  primitiveBench uint8
  primitiveBench int16
  primitiveBench uint16
  primitiveBench int32
  primitiveBench uint32
  primitiveBench int64
  primitiveBench uint64
  primitiveBench float32
  primitiveBench float64
  primitiveBench bool
  keep sinkValue()
  finish()

when isMainModule:
  main()
