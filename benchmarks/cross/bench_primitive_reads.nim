## Arrow-vs-saezh Int32 read benchmark: one fixed input, eight read modes.
##
## Data shape (identical to bench_arrow_reads.cpp; see there for the anti-elision
## note):
##   slots   = 16381 logical int32 elements (odd, so XOR does not cancel)
##   j       = physical buffer index, j = offset + i (offsets 0 and 5)
##   payload = int32((j * 37) mod 1009)  -- written for null slots too
##   null    = density > 0 and (j * density) mod 100 < density
##
## The offset-5 case is a slice of the same length-(slots+5) array, so it reads
## a bitmap shifted by 5 bits and a payload shifted by 20 bytes; nullness is
## keyed on the physical slot so both cases obey one rule.
##
## Modes: raw-indexed (`value`), checked-indexed (`isNull` + `value`),
## optional-indexed (`[]`, consumes `.get` when Some), raw-scan (`values`
## iterator), optional-scan (`items` iterator, consumes `.get` when Some),
## raw-view-indexed (`PrimitiveReadView.value` over an explicit n),
## raw-view-full (`PrimitiveReadView.value` over `0 ..< view.len`), and
## raw-indexed-checked (the existing mutable `rawIndexed`, whose bounds check is
## the saezh checked reference; the Arrow driver supplies a benchmark-local
## bounds-checked accessor for this mode, not an Arrow native API).
##
## The read view is constructed once per (offset, density) group, outside every
## checksum and timed region, from its own slice of the shared full array.
##
## Every case asserts its int32 XOR checksum against a constant before timing;
## construction and verification are outside the timed region. Bounds checks
## stay enabled (default release plus explicit `--checks:on` in run_reads.sh),
## so the indexed rows pay the public bounds check.
##
## Invocation: bash benchmarks/cross/run_reads.sh  (add --filter:<substr> to
## run a subset; the checksum pass always covers every case).

import std/[options, strutils]
import saezh
import bench_common

const
  Slots = 16381
  Offsets = [0, 5]
  # Modes whose expected checksum is the raw payload XOR (the others skip the
  # payload of null slots).
  CheckedModes = ["checked-indexed", "optional-indexed", "optional-scan"]
  PayloadMul = 37
    ## Payload stride; coprime with `PayloadMod` so the pattern does not repeat.
  PayloadMod = 1009
    ## Payload modulus: a prime, keeping the XOR from cancelling.
  Modes = ["raw-indexed", "checked-indexed", "optional-indexed",
           "raw-scan", "optional-scan", "raw-view-indexed",
           "raw-view-full", "raw-view-prefix", "raw-mutable-scan",
           "raw-indexed-bound", "raw-view-bound",
           "raw-indexed-checked"]
  # XOR of the read int32s; row 0 = offset 0, row 1 = offset 5. Raw paths
  # include the payload of null slots (it is always written); checked and
  # optional paths xor nothing for a null.
  RawSum = [0x000002ceu32, 0x0000015bu32]
  CheckedSum = [[0x000002ceu32, 0x000001dfu32, 0x000001a9u32, 0x00000377u32],
                [0x0000015bu32, 0x0000024au32, 0x00000314u32, 0x000001ebu32]]

var gArr: PrimitiveArray[int32]   ## The slice the mutable timed bodies read.
var gView: PrimitiveReadView[int32] ## Owning view over an identical slice.
var gPrefix: PrimitiveReadSlice[int32] ## Zero-copy window over gView.

# Anti-elision, same as the C++ driver: an empty asm block with a memory
# clobber after the loop. It keeps the loop optimisable/vectorisable but tells
# the compiler the buffers may have changed, so a repeated body cannot reuse a
# previous loop result; `keep` then makes the call itself observable.
template barrier: untyped =
  {.emit: """__asm__ __volatile__("" ::: "memory");""".}

# --- the five public read paths ---------------------------------------------
# Ordinary object parameters borrow storage; assigning them would deep-copy it.

proc rawIndexed(a: PrimitiveArray[int32], n: int): int32 {.noinline.} =
  var acc = 0'i32
  for i in 0 ..< n:
    acc = acc xor a.value(i)
  barrier()
  keep acc
  acc

proc checkedIndexed(a: PrimitiveArray[int32], n: int): int32 {.noinline.} =
  var acc = 0'i32
  for i in 0 ..< n:
    if not a.isNull(i):
      acc = acc xor a.value(i)
  barrier()
  keep acc
  acc

proc optionalIndexed(a: PrimitiveArray[int32], n: int): int32 {.noinline.} =
  var acc = 0'i32
  for i in 0 ..< n:
    let v = a[i]
    if v.isSome:                 # consume the value, not just its presence
      acc = acc xor v.get
  barrier()
  keep acc
  acc

proc rawScan(a: PrimitiveArray[int32], n: int): int32 {.noinline.} =
  var acc = 0'i32
  for v in a.values:
    acc = acc xor v
  barrier()
  keep acc
  acc

proc optionalScan(a: PrimitiveArray[int32], n: int): int32 {.noinline.} =
  var acc = 0'i32
  for v in a.items:
    if v.isSome:
      acc = acc xor v.get
  barrier()
  keep acc
  acc

# --- read-view paths --------------------------------------------------------
# Ordinary object parameters borrow their input; only constructing/copying a
# read view transfers buffer ownership, outside timing.

proc rawIndexedBound(a: PrimitiveArray[int32], n: int): int32 {.noinline.} =
  ## Separate `n`, but the accessor is told the same bound, so its check folds
  ## into the loop count; it still raises for an out-of-range index.
  var acc = 0'i32
  if n >= 0 and n <= a.len:
    for i in 0 ..< n:
      acc = acc xor a.value(i, n)
  barrier()
  keep acc
  acc

proc rawViewIndexed(view: PrimitiveReadView[int32], n: int): int32 {.noinline.} =
  ## `n` validated once by `values(n)`, which then iterates a zero-copy window
  ## so the loop bound and the accessor's bound are the same value.
  var acc = 0'i32
  for v in view.rawValues(n):
    acc = acc xor v
  barrier()
  keep acc
  acc

proc rawViewFull(view: PrimitiveReadView[int32], n: int): int32 {.noinline.} =
  ## `n` is accepted only to share the timing signature; the loop bound is the
  ## view's own length, visible inside the scan.
  var acc = 0'i32
  for i in 0 ..< view.len:
    acc = acc xor view.value(i)
  barrier()
  keep acc
  acc

proc rawViewBound(view: PrimitiveReadView[int32], n: int): int32 {.noinline.} =
  ## Separate `n`, but the accessor is told the same bound, so its check folds
  ## into the loop count; it still raises for an out-of-range index.
  var acc = 0'i32
  if n >= 0 and n <= view.len:
    for i in 0 ..< n:
      acc = acc xor view.value(i, n)
  barrier()
  keep acc
  acc

proc rawViewPrefix(view: PrimitiveReadSlice[int32], n: int): int32 {.noinline.} =
  ## `view` is already narrowed to the timed range (`prefixTo`), so the
  ## accessor's own bound is the loop bound; `n` is accepted for the shared
  ## timing signature only.
  var acc = 0'i32
  for i in 0 ..< view.len:
    acc = acc xor view.value(i)
  barrier()
  keep acc
  acc

proc rawMutableScan(a: PrimitiveArray[int32], n: int): int32 {.noinline.} =
  ## Mutable array, separately given bound: `rawValues(n)` validates `n` once
  ## and then walks without a per-element check.
  var acc = 0'i32
  for v in a.rawValues(n):
    acc = acc xor v
  barrier()
  keep acc
  acc

proc runScan(mode: string, a: PrimitiveArray[int32],
             view: PrimitiveReadView[int32], n: int): int32 =
  ## Used by the verification pass only; timing calls the scans directly.
  case mode
  of "raw-indexed": rawIndexed(a, n)
  of "checked-indexed": checkedIndexed(a, n)
  of "optional-indexed": optionalIndexed(a, n)
  of "raw-scan": rawScan(a, n)
  of "optional-scan": optionalScan(a, n)
  of "raw-indexed-bound": rawIndexedBound(a, n)
  of "raw-view-indexed": rawViewIndexed(view, n)
  of "raw-view-full": rawViewFull(view, n)
  of "raw-view-bound": rawViewBound(view, n)
  of "raw-view-prefix": rawViewPrefix(view.prefixTo(n), n)
  of "raw-mutable-scan": rawMutableScan(a, n)
  of "raw-indexed-checked": rawIndexed(a, n)
  else: raise newException(ValueError, "unknown mode " & mode)

# --- data -------------------------------------------------------------------

proc buildFull(density: int): PrimitiveArray[int32] =
  ## Length slots+5; payload present in every slot, validity per density.
  var vals = newSeq[int32](Slots + Offsets[1])
  var valid = newSeq[bool](vals.len)
  for j in 0 ..< vals.len:
    vals[j] = int32((j * PayloadMul) mod PayloadMod)
    valid[j] = not isNullAt(j, density)
  newPrimitiveArray[int32](vals, valid)   # payload kept for null slots too

proc expectedSum(mode: string, oi, di: int): uint32 =
  if mode in CheckedModes: CheckedSum[oi][di] else: RawSum[oi]

proc caseName(off, density: int, mode: string): string =
  "Int32Array offset=" & $off & " " & mode & " null=" & $density & "%"

template timeCase(off, density: int, modeName: string, scan, source: untyped) =
  ## Times one (offset, density, mode) case through the shared harness.
  block:
    let nm = caseName(off, density, modeName)
    if runs(nm):
      bench(nm, @[Slots], proc(n: int): int = n,
            proc(_: int) =
              let arg {.cursor.} = source
              discard scan(arg, Slots))

# --- driver -----------------------------------------------------------------

proc main() =
  configure()
  echo "## saezh Int32 reads: slots=", Slots,
       ", offsets=0,5, null densities=0,10,50,90"
  echo "CHECKSUMS (asserted before any timing)"

  var fulls: array[densities.len, PrimitiveArray[int32]]
  for di, d in densities:
    fulls[di] = buildFull(d)

  for oi, off in Offsets:
    for di, d in densities:
      let arr = fulls[di][off .. off + Slots - 1]
      # Untimed: one owning view per group, built from an ordinary slice that
      # `readView` moves into its own Array metadata/buffer owners.
      let view = readView(fulls[di][off .. off + Slots - 1])
      for mode in Modes:
        let got = cast[uint32](runScan(mode, arr, view, Slots))
        let exp = expectedSum(mode, oi, di)
        echo "CHECKSUM offset=", off, " null=", d, " mode=", mode,
             " got=0x", toHex(got, 8).toLowerAscii,
             " expected=0x", toHex(exp, 8).toLowerAscii
        if got != exp:
          echo "MISMATCH mode=", mode, " offset=", off, " null=", d
          quit(1)

  # Timed cases. `gArr`/`gView` are reset per (offset, density) group so no
  # copy, view construction, or allocation lands inside a measurement.
  for off in Offsets:
    for di, d in densities:
      gArr = fulls[di][off .. off + Slots - 1]
      gView = readView(fulls[di][off .. off + Slots - 1])
      gPrefix = gView.prefixTo(Slots)
      timeCase(off, d, "raw-indexed", rawIndexed, gArr)
      timeCase(off, d, "checked-indexed", checkedIndexed, gArr)
      timeCase(off, d, "optional-indexed", optionalIndexed, gArr)
      timeCase(off, d, "raw-scan", rawScan, gArr)
      timeCase(off, d, "optional-scan", optionalScan, gArr)
      timeCase(off, d, "raw-view-indexed", rawViewIndexed, gView)
      timeCase(off, d, "raw-view-full", rawViewFull, gView)
      timeCase(off, d, "raw-view-prefix", rawViewPrefix, gPrefix)
      timeCase(off, d, "raw-view-bound", rawViewBound, gView)
      timeCase(off, d, "raw-mutable-scan", rawMutableScan, gArr)
      timeCase(off, d, "raw-indexed-bound", rawIndexedBound, gArr)
      timeCase(off, d, "raw-indexed-checked", rawIndexed, gArr)

  finish()

when isMainModule:
  main()
