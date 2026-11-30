## Raw indexed access: bounds, argument evaluation, ownership, copies, callbacks.
import std/[unittest, assertions]
import saezh
import ./helpers

template checkBounds(T: typedesc) =
  block:
    let empty = default(PrimitiveArray[T])
    for i in [low(int), -1, 0, 1, high(int)]:
      var caught = false
      try: discard empty.value(i)
      except IndexDefect: caught = true
      doAssert caught
    let a = newPrimitiveArray[T]([default(T), default(T)])
    doAssert a.value(0) == default(T)
    doAssert a.value(1) == default(T)
    for i in [low(int), -1, a.len, high(int)]:
      var caught = false
      try: discard a.value(i)
      except IndexDefect: caught = true
      doAssert caught

suite "primitive raw indexing":
  ltest "logical bounds include empty and bit-packed arrays":
    checkBounds(bool)
    checkBounds(int32)
    checkBounds(MonthDayNanoInterval)

  ltest "temporary arrays and indices are evaluated once and released":
    var receivers = 0
    var indices = 0
    proc receiver(): PrimitiveArray[int32] =
      inc receivers
      newPrimitiveArray[int32]([11'i32, 22, 33])
    proc index(): int =
      inc indices
      1
    let before = bytesAllocated()
    block:
      let actual = receiver().value(index())
      check actual == 22'i32
    check receivers == 1
    check indices == 1
    check bytesAllocated() == before
    block:
      expect IndexDefect:
        discard receiver().value(3)
    check receivers == 2
    check bytesAllocated() == before

  ltest "index evaluation observes receiver replacement":
    var a = newPrimitiveArray[int32]([1'i32, 2, 3])
    let actual = a.value(block:
      a = newPrimitiveArray[int32]([9'i32, 8, 7, 6])
      3)
    check actual == 6'i32

  ltest "raw accessor remains usable as a first-class proc":
    let inferred = value[int32]
    let typed: proc(a: PrimitiveArray[int32], i: int): int32 {.inline.} = value[int32]
    let a = newPrimitiveArray[int32]([17'i32, 29])
    check inferred(a, 1) == 29'i32
    check typed(a, 0) == 17'i32
    expect IndexDefect:
      discard inferred(a, -1)

template checkReadView(T: typedesc) =
  block:
    let samples = sampleValues(T)
    var original = newPrimitiveArray[T](samples).readView()
    var duplicate = original
    doAssert original.value(2) == samples[2]
    var assigned = newPrimitiveArray[T]([samples[4]]).readView()
    assigned = original
    doAssert original.value(1) == samples[1]
    reset(original)
    for i, expected in samples:
      doAssert duplicate.value(i) == expected
      doAssert assigned.value(i) == expected
    doAssert duplicate == assigned
    let empty = default(PrimitiveReadView[T])
    for index in [low(int), -1, 0, high(int)]:
      var caught = false
      try: discard empty.value(index)
      except IndexDefect: caught = true
      doAssert caught
    for index in [low(int), -1, duplicate.len, high(int)]:
      var caught = false
      try: discard duplicate.value(index)
      except IndexDefect: caught = true
      doAssert caught

template checkSlicedReadView(T: typedesc) =
  block:
    let samples = sampleValues(T)
    var raw = newSeq[T](137)
    for i in 0 ..< raw.len:
      raw[i] = samples[i mod samples.len]
    for start in 0 .. 7:
      var source = newPrimitiveArray[T](raw)
      source.sliceInPlace(start, start + 129)
      let view = source.readView()
      for i in 0 ..< view.len:
        doAssert view.value(i) == raw[start + i]
    when T isnot bool:
      var bytes = newSeq[byte](raw.len * sizeof(T) + 1)
      copyMem(addr bytes[1], addr raw[0], raw.len * sizeof(T))
      var data = borrowedBuffer(addr bytes[1], bytes.len - 1)
      var source = newPrimitiveArray[T](move(data), raw.len)
      source.sliceInPlace(5, raw.len)
      let view = source.readView()
      for i in 0 ..< view.len:
        doAssert view.value(i) == raw[5 + i]

type ReadViewProducer = object
  payload: Buffer
  buffers: array[2, pointer]
  releases: ptr int

proc releaseReadViewProducer(a: ptr ArrowArray) {.cdecl.} =
  let producer = cast[ptr ReadViewProducer](a.privateData)
  inc producer.releases[]
  reset(producer.payload)
  deallocShared(producer)
  a.release = nil
  a.privateData = nil

suite "primitive owning read views":
  ltest "all primitive types retain bounds and independent copied payloads":
    checkReadView(bool)
    checkReadView(int8)
    checkReadView(int16)
    checkReadView(int32)
    checkReadView(int64)
    checkReadView(uint8)
    checkReadView(uint16)
    checkReadView(uint32)
    checkReadView(uint64)
    checkReadView(Float16)
    checkReadView(float32)
    checkReadView(float64)
    checkReadView(DateDays)
    checkReadView(DateMilliseconds)
    checkReadView(TimeSeconds)
    checkReadView(TimeMilliseconds)
    checkReadView(TimeMicroseconds)
    checkReadView(TimeNanoseconds)
    checkReadView(DurationSeconds)
    checkReadView(DurationMilliseconds)
    checkReadView(DurationMicroseconds)
    checkReadView(DurationNanoseconds)
    checkReadView(TimestampSeconds)
    checkReadView(TimestampMilliseconds)
    checkReadView(TimestampMicroseconds)
    checkReadView(TimestampNanoseconds)
    checkReadView(IntervalMonths)
    checkReadView(DaysTimeInterval)
    checkReadView(MonthDayNanoInterval)

  ltest "slices preserve bit offsets and unaligned payloads":
    checkSlicedReadView(bool)
    checkSlicedReadView(int32)
    checkSlicedReadView(MonthDayNanoInterval)

  ltest "source edits are independent and metadata survives ownership roundtrip":
    var source = newPrimitiveArray[int32](
      [some(3'i32), none(int32), some(7'i32)], name = "numbers",
      metadata = [("unit", "count")])
    var view = source.readView()
    source[0] = 99'i32
    check view.value(0) == 3'i32
    check view.value(2) == 7'i32
    check view.asArray.nullCount == 1
    var roundtrip = move(view).toArray.to(PrimitiveArray[int32])
    check roundtrip[0] == some(3'i32)
    check roundtrip[1] == none(int32)
    check roundtrip[2] == some(7'i32)
    check roundtrip.name == "numbers"
    check roundtrip.metadata == @[("unit", "count")]
    roundtrip[2] = 17'i32
    check source.value(2) == 7'i32

  ltest "prefix views bound the accessor and reject bad lengths":
    var a = newPrimitiveArray[int32]([10'i32, 20, 30, 40])
    let whole = a.readView()
    let half = whole.prefixTo(2)
    check half.len == 2
    check half.value(0) == 10'i32
    check half.value(1) == 20'i32
    expect IndexDefect:
      discard half.value(2)
    check whole.len == 4          # narrowing did not mutate the source view
    check whole.value(3) == 40'i32
    check whole.prefixTo(0).len == 0
    expect IndexDefect:
      discard whole.prefixTo(-1)
    expect IndexDefect:
      discard whole.prefixTo(5)
    # narrowing a narrowed view narrows further
    check half.prefixTo(1).len == 1
    expect IndexDefect:
      discard half.prefixTo(3)

  ltest "values(n) validates once and matches value(i)":
    var a = newPrimitiveArray[int32]([5'i32, 6, 7, 8])
    let view = a.readView()
    var got: seq[int32]
    for v in view.rawValues(3):
      got.add v
    check got == @[5'i32, 6, 7]
    # n == 0 yields nothing; n == len yields everything
    var none: seq[int32]
    for v in view.rawValues(0):
      none.add v
    check none.len == 0
    var all: seq[int32]
    for v in view.rawValues(view.len):
      all.add v
    check all == @[5'i32, 6, 7, 8]
    expect IndexDefect:
      for v in view.rawValues(-1):
        discard v
    expect IndexDefect:
      for v in view.rawValues(view.len + 1):
        discard v
    # works on a window too, and narrows further
    var win = view.prefixTo(3)
    var three: seq[int32]
    for v in win.rawValues(2):
      three.add v
    check three == @[5'i32, 6]
    expect IndexDefect:
      for v in win.rawValues(4):
        discard v

  ltest "value(i, bound) hoists the limit but still checks":
    var a = newPrimitiveArray[int32]([10'i32, 20, 30, 40])
    check a.value(0, 4) == 10'i32
    check a.value(3, 4) == 40'i32
    # the bound is a real check: out-of-range still raises
    for i in [-1, 4, 99]:
      var caught = false
      try: discard a.value(i, 4)
      except IndexDefect: caught = true
      check caught
    # a bound wider than the array is rejected outright
    var caughtWide = false
    try: discard a.value(0, 100)
    except IndexDefect: caughtWide = true
    check caughtWide
    for i in [4, 5, 99]:
      var caught = false
      try: discard a.value(i, 100)
      except IndexDefect: caught = true
      check caught
    # a tighter bound is honoured too
    var caught = false
    try: discard a.value(2, 2)
    except IndexDefect: caught = true
    check caught
    # the two-argument form is unchanged
    check a.value(1) == 20'i32
    # works for bit-packed bools and on slices
    var bits = newPrimitiveArray[bool]([true, false, true, true])
    check bits.value(2, 4) == true
    var s = a[1 .. 3]
    check s.value(0, s.len) == 20'i32
    check s.value(2, s.len) == 40'i32

  ltest "rawValues(n) validates once and tracks mutation":
    var a = newPrimitiveArray[int32]([5'i32, 6, 7, 8])
    var got: seq[int32]
    for v in a.rawValues(3):
      got.add v
    check got == @[5'i32, 6, 7]
    # appending then re-reading sees the new element: no stale header cache
    a.add(9'i32)
    var after: seq[int32]
    for v in a.rawValues(5):
      after.add v
    check after == @[5'i32, 6, 7, 8, 9]
    # zero and full are both fine
    var none: seq[int32]
    for v in a.rawValues(0):
      none.add v
    check none.len == 0
    var all: seq[int32]
    for v in a.rawValues(a.len):
      all.add v
    check all == @[5'i32, 6, 7, 8, 9]
    expect IndexDefect:
      for v in a.rawValues(-1):
        discard v
    expect IndexDefect:
      for v in a.rawValues(a.len + 1):
        discard v
    # works on slices and for bool (bit-packed) payloads too
    var s = a[1 .. 3]
    var sliced: seq[int32]
    for v in s.rawValues(2):
      sliced.add v
    check sliced == @[6'i32, 7]
    var bits = newPrimitiveArray[bool]([true, false, true, true])
    var flags: seq[bool]
    for v in bits.rawValues(3):
      flags.add v
    check flags == @[true, false, true]

  ltest "view value(i, bound) folds the bound but still checks":
    var a = newPrimitiveArray[int32]([10'i32, 20, 30, 40])
    let view = a.readView()
    check view.value(2, 4) == 30'i32
    for i in [-1, 4, 99]:
      var caught = false
      try: discard view.value(i, 4)
      except IndexDefect: caught = true
      check caught
    var wide = false
    try: discard view.value(0, 100)
    except IndexDefect: wide = true
    check wide
    # tighter than the view is honoured
    var tight = false
    try: discard view.value(2, 2)
    except IndexDefect: tight = true
    check tight
    # windows and bools
    var w = view.prefixTo(3)
    check w.value(1, 3) == 20'i32
    var wOver = false
    try: discard w.value(0, 4)
    except IndexDefect: wOver = true
    check wOver
    var bits = newPrimitiveArray[bool]([true, false, true, true]).readView()
    check bits.value(2, 4) == true
    check bits.value(0) == true

  ltest "prefixTo is zero copy and owns nothing":
    var a = newPrimitiveArray[int32](@[1'i32, 2, 3, 4, 5, 6, 7, 8])
    let view = a.readView()
    let before = bytesAllocated()
    let window = view.prefixTo(5)
    check bytesAllocated() == before      # no buffer copied
    check window.len == 5
    check window.value(4) == 5'i32
    # a copy of the window is trivially copyable: still no allocation
    let same = window
    check bytesAllocated() == before
    check same.len == 5
    check same.value(0) == 1'i32

  ltest "temporary receivers and replacing indices are evaluated once":
    var receivers = 0
    var indices = 0
    proc receiver(): PrimitiveReadView[int32] =
      inc receivers
      newPrimitiveArray[int32]([11'i32, 22, 33]).readView()
    proc index(): int =
      inc indices
      1
    let before = bytesAllocated()
    let once = receiver().value(index())
    check once == 22'i32
    check receivers == 1
    check indices == 1
    check bytesAllocated() == before
    expect IndexDefect:
      discard receiver().value(3)
    check receivers == 2
    check bytesAllocated() == before
    var view = newPrimitiveArray[int32]([1'i32, 2, 3]).readView()
    let actual = view.value(block:
      view = newPrimitiveArray[int32]([9'i32, 8, 7, 6]).readView()
      3)
    check actual == 6'i32

  ltest "foreign ownership lasts until the view dies and copies detach safely":
    var releases = 0
    let producer = cast[ptr ReadViewProducer](allocShared0(sizeof(ReadViewProducer)))
    producer.payload = toBuffer([19'i32, 23, 29])
    producer.buffers[1] = producer.payload.dataPtr
    producer.releases = addr releases
    var root = ArrowArray(length: 3, n_buffers: 2,
      buffers: cast[ptr UncheckedArray[pointer]](addr producer.buffers[0]),
      release: releaseReadViewProducer, privateData: producer)
    var owner = newForeignRef(root)
    var data = foreignBuffer(producer.payload.dataPtr, producer.payload.len, owner)
    var view = newPrimitiveArray[int32](move(data), 3).readView()
    reset(owner)
    check releases == 0
    var duplicate = view
    check view.value(1) == 23'i32
    reset(view)
    check releases == 1
    check duplicate.value(0) == 19'i32
    check duplicate.value(1) == 23'i32
    check duplicate.value(2) == 29'i32
