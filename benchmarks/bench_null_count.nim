## Validity bitmap scans: `countClearBits`, `nullCount`, `materializeValidity`.

import saezh
import bench_common

proc bitmap(density: int, n: int): Buffer =
  ## Bitmap with `density` percent of the bits clear (null).
  var bits = newSeq[bool](n)
  for i in 0 ..< n:
    bits[i] = (i * 100 div max(n, 1)) mod 100 >= density
  packBits(bits)

proc main() =
  setup("Validity bitmaps")
  let sizes = sizes()
  let full = sizes[^1]

  for density in [10, 50, 90, 100]:
    let bmp = bitmap(density, full)
    bench("countClearBits " & $density & "% clear", sizes,
          proc(n: int): (Buffer, int) = (bmp, n),
          proc(d: (Buffer, int)) =
            keep countClearBits(d[0].dataPtr, 0, d[1]))
  let zeros = newBuffer((full + 7) shr 3)
  bench("countClearBits all clear", sizes,
        proc(n: int): (Buffer, int) = (zeros, n),
        proc(d: (Buffer, int)) =
          keep countClearBits(d[0].dataPtr, 0, d[1]))
  let ones = bitmap(0, full)
  bench("countClearBits all set", sizes,
        proc(n: int): (Buffer, int) = (ones, n),
        proc(d: (Buffer, int)) =
          keep countClearBits(d[0].dataPtr, 0, d[1]))

  var vals = newSeq[int32](full)
  for i in 0 ..< full:
    vals[i] = int32(i and 0x3f)
  let bmp = bitmap(50, full)
  bench("nullCount on construction", sizes,
        proc(n: int): (seq[int32], seq[bool]) =
          var validity = newSeq[bool](n)
          for i in 0 ..< n:
            validity[i] = getBit(bmp.dataPtr, i)
          (vals[0 ..< n], validity),
        proc(d: (seq[int32], seq[bool])) =
          keep newPrimitiveArray[int32](d[0], d[1]).nullCount)
  bench("materializeValidity", sizes,
        proc(n: int): Array =
          newPrimitiveArray[int32](vals[0 ..< n], nullable = false).asArray,
        proc(a: Array) =
          var b = a
          materializeValidity(b)
          keep b.buffers[0].len)
  keep sinkValue()
  finish()

when isMainModule:
  main()
