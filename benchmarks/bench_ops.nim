## Cross-array operations: equality, slicing, value conversion.

import saezh
import bench_common

proc intArray(n: int, last: int32 = 0): Array =
  var vals = newSeq[int32](n)
  for i in 0 ..< n:
    vals[i] = if i == n - 1: last else: int32(i and valueMask)
  newPrimitiveArray[int32](vals, nullable = false).toArray

proc main() =
  setup("Array operations")
  let sizeList = sizes()

  bench("equalArrays equal", sizeList,
        proc(n: int): (Array, Array) = (intArray(n), intArray(n)),
        proc(d: (Array, Array)) =
          keep equalArrays(d[0], d[1]))
  bench("equalArrays differs at the end", sizeList,
        proc(n: int): (Array, Array) = (intArray(n), intArray(n, last = 99)),
        proc(d: (Array, Array)) =
          keep equalArrays(d[0], d[1]))
  bench("sliceInPlace", sizeList,
        proc(n: int): Array = intArray(n),
        proc(a: Array) =
          var s = a
          s.sliceInPlace(1, max(2, a.len - 1))
          keep s.len)
  bench("fromValues", sizeList,
        proc(n: int): (Array, seq[Value]) =
          var vals = newSeq[Value](n)
          for i in 0 ..< n:
            vals[i] = toValue(int32(i and valueMask))
          (intArray(0), vals),
        proc(d: (Array, seq[Value])) =
          keep fromValues(d[0], d[1]).len)
  bench("valueAt", sizeList,
        proc(n: int): Array = intArray(n),
        proc(a: Array) =
          for i in 0 ..< a.len:
            keep valueAt(a, i).intVal)
  finish()

when isMainModule:
  main()
