## Every `PrimitiveType` instantiation of `PrimitiveArray[T]`.

import std/[unittest, options, sequtils, assertions, random]
import saezh
import ./helpers

template primitiveSuite(T: typedesc) =
  suite "PrimitiveArray[" & $T & "]":
    let samples = sampleValues(T)
    ltest "constructors":
      var a = newPrimitiveArray[T](samples)
      check a.len == 5
      check a.nullCount == 0
      check a.dataType == dataType(arrowKind(T))
      check a.name == ""
      var named = newPrimitiveArray[T](samples, nullable = true, name = "x",
                                       metadata = [("k", "v")])
      check named.name == "x"
      check named.metadata == @[("k", "v")]
      var opts = newSeq[Option[T]](5)
      for i, v in samples:
        opts[i] = some(v)
      var b = newPrimitiveArray[T](opts)
      check b.len == 5
      check b.nullCount == 0
      # zero-copy constructor shares the passed buffer
      var data = toBuffer(samples)
      var raw = newPrimitiveArray[T](data, samples.len)
      when T is bool:
        # bool is bit-packed: zero-copy length is a bit count
        discard
      else:
        check raw.value(0) == samples[0]
        check raw.len == samples.len

    ltest "accessors and iteration":
      var a = newPrimitiveArray[T](samples)
      check a[0].get == samples[0]
      check a[^1].get == samples[^1]
      check a[4].get == samples[4]
      expect IndexDefect:
        discard a[5]
      check toSeq(a.items) == samples.mapIt(some(it))
      check toSeq(a.values) == samples
      check toSeq(a.validity) == @[true, true, true, true, true]
      var j = 0
      for i, v in a.pairs:
        check i == j
        check v.get == samples[j]
        inc j

    ltest "writes":
      var a = newPrimitiveArray[T](samples)
      a[0] = samples[1]
      check a[0].get == samples[1]
      a[1] = none(T)
      check a.nullCount == 1
      check a.isNull(1)
      a.setNull(2)
      check a.nullCount == 2
      check a[2].isNone
      a.add(samples[2])
      check a.len == 6
      a.add(none(T))
      check a.len == 7
      a.add(@[samples[0], samples[1]])
      check a.len == 9
      a.insert(samples[3], 0)
      check a[0].get == samples[3]
      a.insert(some(samples[4]), a.len)
      check a[^1].get == samples[4]
      a.insert(@[samples[0]], 2)
      check a.len == 12
      a.delete(0)
      check a.len == 11
      a.delete(0 .. 1)
      check a.len == 9
      a.setLen(12)
      check a.len == 12
      check a[11].isNone
      a.setLen(4, some(samples[0]))
      check a.len == 4
      a.setLen(6, some(samples[1]))
      check a[5].get == samples[1]
      check a.pop().get == samples[1]
      check a.len == 5
      a.zeroNullValues()
      check a.len == 5

    ltest "copy is deep, move keeps pointer":
      var a = newPrimitiveArray[T](samples)
      let p = a.asArray.buffers[1].dataPtr
      var b = a
      check b.asArray.buffers[1].dataPtr != p
      check b == a
      b[0] = samples[1]
      check b[0].get == samples[1]
      check a[0].get == samples[0]
      var c = a
      check c.toArray.buffers[1].dataPtr != p

    ltest "equality and slice":
      let a = newPrimitiveArray[T](samples)
      let b = newPrimitiveArray[T](samples)
      check a == b
      var named = newPrimitiveArray[T](samples, name = "other")
      check a == named
      var sliced = a[1 .. 3]
      check sliced.len == 3
      check sliced.offset == 1
      check sliced[0].get == samples[1]
      check sliced == newPrimitiveArray[T](samples[1 .. 3])
      var c = a
      c.sliceInPlace(1, 4)
      check c.len == 3
      check c[0].get == samples[1]
      # offset-aware mutation of a sliced array
      var d = a[1 .. 3]
      d[0] = samples[4]
      check d[0].get == samples[4]
      check a[1].get == samples[1]

    ltest "string form":
      var opts: array[3, Option[T]]
      opts[0] = some(samples[0])
      opts[1] = none(T)
      opts[2] = some(samples[2])
      var a = newPrimitiveArray[T](opts)
      when T is DaysTimeInterval or T is MonthDayNanoInterval:
        check $a == "[" & $toValue(samples[0]) & ", null, " &
          $toValue(samples[2]) & "]"
      elif samples[0] is bool:
        check $a == "[" & $samples[0] & ", null, " & $samples[2] & "]"
      elif T is Float16:
        check $a == "[" & $toValue(samples[0]) & ", null, " &
          $toValue(samples[2]) & "]"
      elif samples[0] is SomeFloat:
        check $a == "[" & text(float32(samples[0])) & ", null, " &
          text(float32(samples[2])) & "]"
      else:
        check $a == "[" & $samples[0] & ", null, " & $samples[2] & "]"

    ltest "append matches the range machinery":
      # `add` now writes slots in place; it must stay byte-identical to the
      # one-element `insertRange` path it replaced.
      var grown = newPrimitiveArray[T](newSeq[T](), nullable = false)
      for i in 0 ..< samples.len:
        grown.add(samples[i])
      check grown == newPrimitiveArray[T](samples, nullable = false)
      grown.add(none(T))
      var expected = newPrimitiveArray[T](samples, nullable = false)
      expected.setLen(samples.len + 1)
      check grown == expected
      check grown.nullCount == 1
      # a null in the middle must clear only its own bit
      var mixed = newPrimitiveArray[T](newSeq[T](), nullable = false)
      mixed.add(samples[0])
      mixed.add(none(T))
      mixed.add(samples[2])
      var mixedOpts = newSeq[Option[T]](3)
      mixedOpts[0] = some(samples[0])
      mixedOpts[2] = some(samples[2])
      check mixed == newPrimitiveArray[T](mixedOpts, nullable = false)
      # appending to a sliced array writes past the logical window only
      var src = newPrimitiveArray[T](samples, nullable = false)
      var sl = src
      sl.sliceInPlace(1, 3)
      sl.add(samples[4])
      check sl.len == 3
      check sl[2].get == samples[4]
      check src.len == samples.len
      check src == newPrimitiveArray[T](samples, nullable = false)
      # bool payloads are bit-packed, everything else uses sizeof(T) stride
      var bits = newPrimitiveArray[T](newSeq[T](), nullable = false)
      bits.add(samples[0])
      bits.add(none(T))
      when T is bool:
        check bits.value(0) == samples[0]
      else:
        check bits.asArray.buffers[1].len == 2 * sizeof(T)

    ltest "timezone":
      when T is TimestampSeconds or T is TimestampMilliseconds or
           T is TimestampMicroseconds or T is TimestampNanoseconds:
        var a = newPrimitiveArray[T](samples)
        check a.timezone == ""
        a.timezone = "UTC"
        check a.timezone == "UTC"
        check a.dataType.timezone == "UTC"
      else:
        var a = newPrimitiveArray[T](samples)
        expect ValueError:
          a.timezone = "UTC"

suite "bool packing":
  ltest "LSB-first bits":
    let a = newPrimitiveArray[bool]([true, false, true, true])
    check cast[ptr UncheckedArray[byte]](a.asArray.buffers[1].dataPtr)[0] == 0b1101

primitiveSuite bool
primitiveSuite int8
primitiveSuite int16
primitiveSuite int32
primitiveSuite int64
primitiveSuite uint8
primitiveSuite uint16
primitiveSuite uint32
primitiveSuite uint64
primitiveSuite Float16
primitiveSuite float32
primitiveSuite float64
primitiveSuite DateDays
primitiveSuite DateMilliseconds
primitiveSuite TimeSeconds
primitiveSuite TimeMilliseconds
primitiveSuite TimeMicroseconds
primitiveSuite TimeNanoseconds
primitiveSuite DurationSeconds
primitiveSuite DurationMilliseconds
primitiveSuite DurationMicroseconds
primitiveSuite DurationNanoseconds
primitiveSuite TimestampSeconds
primitiveSuite TimestampMilliseconds
primitiveSuite TimestampMicroseconds
primitiveSuite TimestampNanoseconds
primitiveSuite IntervalMonths
primitiveSuite DaysTimeInterval
primitiveSuite MonthDayNanoInterval

template checkReadBoundaries(T: typedesc) =
  block:
    let samples = sampleValues(T)
    var raw = newSeq[T](137)
    var validity = newSeq[bool](raw.len)
    for i in 0 ..< raw.len:
      raw[i] = samples[i mod samples.len]
      validity[i] = i mod 7 notin {0, 3}
    let source = newPrimitiveArray[T](raw, validity)
    for start in 0 .. 7:
      for length in [0, 1, 7, 8, 9, 63, 64, 65, 129]:
        var sliced = source
        sliced.sliceInPlace(start, start + length)
        var expected: seq[Option[T]]
        for i in start ..< start + length:
          expected.add(if validity[i]: some(raw[i]) else: none(T))
        doAssert toSeq(sliced.items) == expected
        doAssert toSeq(sliced.values) == raw[start ..< start + length]
        doAssert toSeq(sliced.validity) == validity[start ..< start + length]
        var expectedPairs: seq[(int, Option[T])]
        for i, v in expected:
          expectedPairs.add (i, v)
        doAssert toSeq(sliced.pairs) == expectedPairs
    when T isnot bool:
      var bytes = newSeq[byte](raw.len * sizeof(T) + 1)
      copyMem(addr bytes[1], addr raw[0], raw.len * sizeof(T))
      var data = borrowedBuffer(addr bytes[1], bytes.len - 1)
      var bitmap = packBits(validity)
      var unaligned = newPrimitiveArray[T](move(data), raw.len, move(bitmap))
      unaligned.sliceInPlace(5, raw.len)
      doAssert toSeq(unaligned.values) == raw[5 .. ^1]
      for i, v in unaligned.pairs:
        doAssert unaligned.value(i) == raw[i + 5]
        doAssert unaligned.isNull(i) == not validity[i + 5]
        doAssert v == (if validity[i + 5]: some(raw[i + 5]) else: none(T))
    let empty = default(PrimitiveArray[T])
    doAssert toSeq(empty.items) == newSeq[Option[T]]()
    doAssert toSeq(empty.values) == newSeq[T]()
    doAssert toSeq(empty.validity) == newSeq[bool]()
    doAssert toSeq(empty.pairs) == newSeq[(int, Option[T])]()

suite "primitive read regressions":
  ltest "bitmap boundaries, slices and unaligned payloads":
    checkReadBoundaries(bool)
    checkReadBoundaries(int32)
    checkReadBoundaries(MonthDayNanoInterval)

  ltest "invalid indices still raise":
    let a = newPrimitiveArray[int32]([1'i32, 2])
    for i in [-1, a.len, high(int)]:
      expect IndexDefect:
        discard a[i]
      expect IndexDefect:
        discard a.value(i)
      expect IndexDefect:
        discard a.isNull(i)

suite "append paths":
  ltest "add(openArray) keeps values and validity, never touches the source":
    var a = newPrimitiveArray[int32]([1'i32, 2, 3], [true, false, true])
    a.add(@[4'i32, 5])
    check toSeq(a.items) == @[some(1'i32), none(int32), some(3'i32),
                              some(4'i32), some(5'i32)]
    check a.nullCount == 1
    # A slice shares its parent's storage; appending must copy first.
    let parent = newPrimitiveArray[int64]([10'i64, 20, 30, 40])
    var tail = parent[1 .. 2]
    tail.add(@[99'i64])
    tail.add(77'i64)
    check toSeq(tail.values) == @[20'i64, 30, 99, 77]
    check toSeq(parent.values) == @[10'i64, 20, 30, 40]

  ltest "appends grow past several capacities":
    var a = newPrimitiveArray[int32](newSeq[int32]())
    var expected: seq[int32]
    for i in 0 ..< 1000:
      if i mod 3 == 0:
        a.add(@[int32(i), int32(-i)])
        expected.add @[int32(i), int32(-i)]
      else:
        a.add(int32(i))
        expected.add int32(i)
    check toSeq(a.values) == expected

  ltest "insertRange from an array sharing the destination's storage":
    var a = newPrimitiveArray[int32]([1'i32, 2, 3]).toArray
    # Large enough that the insert must reallocate the destination.
    for _ in 0 ..< 5:
      a.insertRange(0, a, 0, a.len)
    var expected: seq[int32]
    for i in 0 ..< 96:
      expected.add int32(i mod 3 + 1)
    check a == newPrimitiveArray[int32](expected).toArray

suite "bool batch append":
  ltest "bits land after a non-byte-aligned length, keeping nulls":
    var a = newPrimitiveArray[bool]([true, false, true], [true, false, true])
    a.add(@[false, true, true, false, true, false, false, true, true])
    check toSeq(a.items) == @[some(true), none(bool), some(true),
      some(false), some(true), some(true), some(false), some(true),
      some(false), some(false), some(true), some(true)]
    check a.nullCount == 1

suite "in-place element writes":
  ltest "random []= and setNull match a seq model, on slices and imports":
    var r = initRand(11)
    proc check3[A, T](a: A, model: seq[Option[T]]) =
      check a.len == model.len
      check a.nullCount == model.countIt(it.isNone)
      for i, m in model: check a[i] == m

    # Primitive, through a slice: the parent must not change.
    let parent = newPrimitiveArray[int32]([1'i32, 2, 3, 4, 5, 6, 7, 8, 9, 10])
    var p = parent[2 .. 8]
    var pm = toSeq(p.items)
    for _ in 0 ..< 200:
      let i = r.rand(p.len - 1)
      let v = if r.rand(3) == 0: none(int32) else: some(int32(r.rand(1000)))
      p[i] = v
      pm[i] = v
    check3(p, pm)
    check toSeq(parent.values) == @[1'i32, 2, 3, 4, 5, 6, 7, 8, 9, 10]

    # Fixed-size binary, imported zero-copy: the producer's bytes stay intact.
    var src = newFixedSizeBinaryArray(@[@[byte 1, 1], @[byte 2, 2], @[byte 3, 3]], 2)
    let srcCopy = src
    var ex = exportArrow(src.toArray)
    var f = importArrow(ex.array, ex.schema).to(FixedSizeBinaryArray)
    var fm = toSeq(f.items)
    for _ in 0 ..< 100:
      let i = r.rand(f.len - 1)
      let v = if r.rand(2) == 0: none(seq[byte]) else: some(@[byte r.rand(255), byte r.rand(255)])
      f[i] = v
      fm[i] = v
    check3(f, fm)
    check srcCopy.len == 3
    expect ValueError:
      f[0] = @[byte 1]   # wrong width leaves the array unchanged
    check3(f, fm)

    # Views: inline and long values, nulls.
    var s = newStringViewArray(@["a", "a long string value here", "c"])
    var sm = toSeq(s.items)
    for _ in 0 ..< 100:
      let i = r.rand(s.len - 1)
      let v = case r.rand(2)
              of 0: none(string)
              of 1: some("s" & $r.rand(9))
              else: some("a much longer value number " & $r.rand(999))
      s[i] = v
      sm[i] = v
    check3(s, sm)
