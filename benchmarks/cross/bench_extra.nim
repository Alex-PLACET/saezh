## Patterns beyond the sequential read sweep, matching bench_extra_arrow.cpp:
##
## - `append`: build an array one value at a time with `add` (a null is
##   `add(none(T))`), starting from an empty array.
## - `random raw` / `random checked`: read every row once in a fixed
##   pseudo-random order, `idx[i] = (i * 7919 + 13) mod n`.
## - `slice raw` / `slice checked`: scan the odd-offset slice `[3, n + 3)` of an
##   `n + 3`-row array, so neither payload nor validity is byte-aligned.
##
## Same null pattern, values, sizes and timing harness as the read benchmark.
## `--verify-cases` checks every appended array element by element and prints
## one checksum per access case, which run_extra.sh compares across drivers.

import std/[options]
import saezh
import ../bench_common

const sliceStart = 3

var verified = true

proc stringValues(n: int): seq[string] =
  ## Built before timing, like the C++ driver's prepared vector.
  result = newSeq[string](n)
  for i in 0 ..< n:
    result[i] = "v" & $i

proc randomOrder(n: int): seq[int] =
  ## A permutation of `0 ..< n`: 7919 is prime and divides no benchmark size.
  result = newSeq[int](n)
  for i in 0 ..< n:
    result[i] = (i * 7919 + 13) mod n

template i32(i: int, s: seq[string]): int32 = int32(i and valueMask)
template i64(i: int, s: seq[string]): int64 = int64(i and valueMask)
template f64(i: int, s: seq[string]): float64 = float64(i and valueMask)
template b(i: int, s: seq[string]): bool = i mod 2 == 0
template str(i: int, s: seq[string]): string = s[i]

# --- append ------------------------------------------------------------------

template appendCase(layout: string, empty, value: untyped) =
  ## `value(i, strings)` yields element `i`; `empty` builds the empty array.
  for d in densities:
    let density = d
    if config().verifyCases:
      let strings = stringValues(sizes()[0])
      var a = empty
      for i in 0 ..< strings.len:
        if isNullAt(i, density): a.add(none(typeof(value(0, strings))))
        else: a.add(value(i, strings))
      for i in 0 ..< strings.len:
        let expected = if isNullAt(i, density): none(typeof(value(0, strings)))
                       else: some(value(i, strings))
        if a[i] != expected:
          echo "verify failed: ", layout, " n=", strings.len, " d=", density
          verified = false
    else:
      bench(layout & " — append [" & $density & "%]", sizes(),
            proc(n: int): seq[string] = stringValues(n),
            proc(strings: seq[string]) =
        var a = empty
        for i in 0 ..< strings.len:
          if isNullAt(i, density): a.add(none(typeof(value(0, strings))))
          else: a.add(value(i, strings))
        keep a.len xor (a.nullCount shl 20))

# --- random access and odd-offset slices --------------------------------------

template payload(h, i: untyped): int =
  ## The consumed value of row `i`: the integer value, or a string's length.
  when h is VarBinaryReadHeader: h.unsafeBytesLen(i)
  else: int(h.unsafeReadAt(i))

template accessCase(layout: string, A: typedesc, build, value: untyped) =
  ## `build(values, validity)` makes the array from per-row values.
  for d in densities:
    let density = d
    template make(rows: int): A =
      # Null slots keep a zero payload, as Arrow's `AppendNull` writes, so
      # raw reads see the same bytes in both drivers.
      let strings = stringValues(rows)
      var vals = newSeq[typeof(value(0, strings))](rows)
      for i in 0 ..< rows:
        if not isNullAt(i, density): vals[i] = value(i, strings)
      build(vals, validityFor(rows, density))
    template one(mode: string, random, checked: static bool) =
      bench(layout & " — " & mode & " [" & $density & "%]", sizes(),
            proc(n: int): (A, seq[int]) =
              when random: (make(n), randomOrder(n))
              else: (make(n + sliceStart)[sliceStart ..< n + sliceStart],
                     newSeq[int]()),
            proc(data: (A, seq[int])) =
        let h = data[0].readHeader
        var acc = 0
        when random:
          for j in data[1]:
            when checked:
              if not h.unsafeIsNull(j): acc = acc xor payload(h, j)
            else:
              acc = acc xor payload(h, j)
        else:
          for i in 0 ..< h.length:
            when checked:
              if not h.unsafeIsNull(i): acc = acc xor payload(h, i)
            else:
              acc = acc xor payload(h, i)
        keep acc)
    one("random raw", true, false)
    one("random checked", true, true)
    one("slice raw", false, false)
    one("slice checked", false, true)

proc main() =
  setup("Append, random access and odd-offset slices (saezh)")
  appendCase("Int32Array", newPrimitiveArray[int32](newSeq[int32]()), i32)
  appendCase("Int64Array", newPrimitiveArray[int64](newSeq[int64]()), i64)
  appendCase("Float64Array", newPrimitiveArray[float64](newSeq[float64]()), f64)
  appendCase("BooleanArray", newPrimitiveArray[bool](newSeq[bool]()), b)
  appendCase("StringArray", newStringArray(newSeq[string]()), str)
  accessCase("Int32Array", PrimitiveArray[int32], newPrimitiveArray[int32], i32)
  accessCase("Int64Array", PrimitiveArray[int64], newPrimitiveArray[int64], i64)
  accessCase("Float64Array", PrimitiveArray[float64],
             newPrimitiveArray[float64], f64)
  accessCase("StringArray", StringArray, newStringArray, str)
  if config().verifyCases:
    echo(if verified: "append cases verified" else: "append verification FAILED")
    quit(if verified: 0 else: 1)
  finish()

when isMainModule:
  main()
