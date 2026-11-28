## Cached read-only headers shared by mutable and read-only wrappers.
## Included (not imported) so both wrapper families share one scope.
##
## Rules every header template here follows, because they are what let a hot
## loop compile like Arrow's driver:
## R1. Never bind a `Buffer`/`Array` to a `let`/`var` — `=copy` deep-copies it;
##     use `addr` or an inline expression.
## R2. Per element, call no proc that can raise, except inside the failing
##     branch (`getBit`, the cold `raise*` helpers, `isNullAt` for members).
## R3. Per element, read through the header's `ptr UncheckedArray` fields.
## R4. Keep stored-offset arithmetic plain and signed (`hi - 1`); array-start
##     arithmetic uses the unsigned idiom `cast[int](uint(x) + uint(y))`.
## R5. Inside a `block:`, bind the index argument once with `let index = i`.

from std/bitops import countTrailingZeroBits

{.push overflowChecks: off.}
  # Header arithmetic stays plain: offsets are validated at construction
  # and stored arithmetic on them must not cost a per-element `jo`.

type
  FixedWidthType* = PrimitiveType | Int128 | Int256
    ## Element types a `PrimitiveReadHeader` reads: primitives plus the
    ## 128/256-bit decimal storage integers.
  ValidityBits* = object
    ## Validity of logical element 0 onward: `bits` points at the bitmap byte
    ## holding element 0's bit (nil when the array has no bitmap, i.e. no
    ## nulls); `shift` is that bit's position (0..7).
    bits*: pointer
    shift*: int
  PrimitiveReadHeader*[T: FixedWidthType] = object
    ## Payload pointer plus logical length, and the validity bits. `data`
    ## already points at logical element 0 (a sliced array's offset is
    ## pre-applied). `bitOffset` is the sub-byte shift for bit-packed `bool`
    ## payloads.
    ##
    ## Trivially copyable, so binding it per element or per call is free —
    ## unlike binding a wrapper that owns an `Array`.
    data*: pointer
    length*: int
    when T is bool:
      bitOffset*: int
    validity*: ValidityBits
  ValidityHeader* = object
    ## Length and validity only: the header of struct rows (values are read
    ## through `fieldHeader`).
    length*: int
    validity*: ValidityBits

proc raiseHeaderIndex(i, length: int) {.noinline, noreturn.} =
  raise newException(IndexDefect, "index " & $i & " not in 0 ..< " & $length)

template checkHeaderIndex(i, length: int) =
  if i < 0 or i >= length:
    raiseHeaderIndex(i, length)

template isNullBit(bits: pointer, shift: int, i: int): bool =
  ## Scalars, not the `ValidityBits` object: an address-taken struct field
  ## stays in memory inside the loop, which cost 0.27 -> 0.13 ns/element.
  bits != nil and not getBit(bits, cast[int](uint(shift) + uint(i)))

template isNullBit(v: ValidityBits, i: int): bool =
  isNullBit(v.bits, v.shift, i)

template validityBitsAt(a: Array, first: int): ValidityBits =
  ## `first` is relative to the array's logical start; the returned bits are
  ## indexed from logical element 0. An absent or empty bitmap stays nil.
  block:
    var v: ValidityBits
    if a.buffers.len > 0:
      let b = addr a.buffers[0]
      if b[].len > 0:
        let bit = cast[int](uint(a.offset) + uint(first))
        v.bits = offsetPtr(b[].dataPtr, bit shr byteIndexShift)
        v.shift = bit and bitIndexMask
    v

template ownBitmapNullity(a: Array): bool =
  ## Whether `a`'s logical nullity is exactly its own validity bitmap.
  not a.isDictionary and a.kind notin unionKinds + {dtNull, dtRunEndEncoded}

template headerIsNull(h: typed, i: int): bool =
  block:
    let index = i
    checkHeaderIndex(index, h.length)
    isNullBit(h.validity, index)

template makeReadHeaderRange[T: FixedWidthType](a: Array, first, count: int):
    PrimitiveReadHeader[T] =
  block:
    var h: PrimitiveReadHeader[T]
    h.length = count
    if count > 0:
      let data = a.buffers[1].dataPtr
      let physical = cast[int](uint(a.offset) + uint(first))
      when T is bool:
        h.data = offsetPtr(data, physical shr byteIndexShift)
        h.bitOffset = physical and bitIndexMask
      else:
        h.data = cast[pointer](cast[uint](data) + uint(physical) * uint(sizeof(T)))
      h.validity = validityBitsAt(a, first)
    h

template makeReadHeader*[T: FixedWidthType](a: Array): PrimitiveReadHeader[T] =
  makeReadHeaderRange[T](a, 0, a.len)

template unsafeIsNull*[T: FixedWidthType](h: PrimitiveReadHeader[T],
    i: int): bool =
  ## Unchecked twin of `isNull`: no bounds check; `i` must be in
  ## `0 ..< h.length`.
  isNullBit(h.validity.bits, h.validity.shift, i)

template isNull*[T: FixedWidthType](h: PrimitiveReadHeader[T], i: int): bool =
  ## True when element `i` is null; `IndexDefect` when out of range.
  block:
    let index = i
    checkHeaderIndex(index, h.length)
    unsafeIsNull(h, index)

template unsafeIsNull*(h: ValidityHeader, i: int): bool =
  ## Unchecked twin of `isNull`: no bounds check; `i` must be in
  ## `0 ..< h.length`.
  isNullBit(h.validity.bits, h.validity.shift, i)

template isNull*(h: ValidityHeader, i: int): bool =
  ## True when row `i` is null; `IndexDefect` when out of range.
  block:
    let index = i
    checkHeaderIndex(index, h.length)
    unsafeIsNull(h, index)

template headerOffsetSpan(lo, hi: untyped): int =
  ## `hi - lo` for two stored int64 offsets, as a nonnegative `int` length.
  ## Full-width unsigned difference, so spans beyond 4 GiB survive; the bitcast
  ## on 64-bit targets is exact for every valid length (`<= high(int)`), and a
  ## 32-bit target falls back to a range-checked conversion.
  block:
    let span = cast[uint64](hi) - cast[uint64](lo)
    when sizeof(int) == 8:
      cast[int](span)
    else:
      int(span)

template checkedLimit(bound: int, lenExpr: untyped): int =
  ## `bound` when it is inside `0 .. lenExpr`, `lenExpr` for the default -1,
  ## and `IndexDefect` when the caller's bound is wider than the data.
  if bound < 0: lenExpr
  elif bound <= lenExpr: bound
  else: raise newException(IndexDefect, "bound out of bounds")

template readRawAt[T: FixedWidthType](h: PrimitiveReadHeader[T],
                                     index: int): untyped =
  ## Unchecked raw slot read. Callers must have proven `index` is in range.
  when T is bool:
    T(getBit(h.data, cast[int](uint(h.bitOffset) + uint(index))))
  else:
    block:
      # `copyMem` overwrites every byte, so the zero-fill is dead work.
      var v {.noInit.}: T
      type Slot = array[sizeof(T), byte]
      let slots = cast[ptr UncheckedArray[Slot]](h.data)
      {.push boundChecks: false.}
      let selected = unsafeAddr slots[index]
      {.pop.}
      copyMem(addr v, selected, sizeof(T))
      v

template unsafeReadAt*[T: FixedWidthType](h: PrimitiveReadHeader[T], i: int): T =
  ## Unchecked twin of `readAt`: no bounds check; `i` must be in
  ## `0 ..< h.length`.
  readRawAt(h, i)

iterator validIndices*(bits: pointer, shift, length: int): int {.inline.} =
  ## Yields the indices of valid elements, skipping nulls a validity *byte* at a
  ## time: an all-zero byte skips eight slots without touching the payload, an
  ## all-ones byte yields eight consecutive slots without a bit test.
  ##
  ## `bits` is nil when the array has no bitmap (all slots valid).
  if bits == nil:
    for i in 0 ..< length:
      yield i
  else:
    let bytes = cast[ptr UncheckedArray[byte]](bits)
    # Head: up to seven slots until the next byte boundary.
    var i = 0
    while i < length and (cast[int](uint(shift) + uint(i)) and bitIndexMask) != 0:
      if getBit(bits, cast[int](uint(shift) + uint(i))):
        yield i
      i = cast[int](uint(i) + 1'u)
    # Body: whole validity bytes. `length - i` cannot overflow.
    while length - i >= bitsPerByte:
      let base = i
      var byte = bytes[cast[int](uint(shift) + uint(base)) shr byteIndexShift]
      if byte == 0xff'u8:
        # Dense byte: eight valid slots, no bit test needed.
        for k in 0 ..< bitsPerByte:
          yield cast[int](uint(base) + uint(k))
      else:
        while byte != 0'u8:
          # `countTrailingZeroBits(0)` is undefined, hence the loop guard.
          let k = countTrailingZeroBits(byte)
          yield cast[int](uint(base) + uint(k))
          byte = byte and (byte - 1'u8)
      i = cast[int](uint(base) + uint(bitsPerByte))
    # Tail: fewer than eight slots left.
    while i < length:
      if getBit(bits, cast[int](uint(shift) + uint(i))):
        yield i
      i = cast[int](uint(i) + 1'u)

iterator validIndices*[T: FixedWidthType](h: PrimitiveReadHeader[T]): int =
  ## Valid indices of a primitive header; see the `(bits, shift, length)` form.
  for i in validIndices(h.validity.bits, h.validity.shift, h.length):
    yield i

iterator items*[T: PrimitiveType](h: PrimitiveReadHeader[T]): Option[T] =
  ## Streams options in logical order without allocating or copying buffers.
  ## The owner must remain alive and unchanged during iteration.
  ##
  ## Bool payload and validity bytes are cached independently, including
  ## misaligned windows. Only in-window validity counts: null-only windows
  ## never read the payload, so nil `data` is safe when every slot is null.
  let length = h.length
  if length > 0:
    when T is bool:
      let payload = cast[ptr UncheckedArray[byte]](h.data)
      let validity = cast[ptr UncheckedArray[byte]](h.validity.bits)
      var pbit = uint(h.bitOffset)
      var vbit = uint(h.validity.shift)
      var remaining = uint(length)
      # Align the payload; validity may retain a different bit phase.
      while remaining > 0 and (pbit and uint(bitIndexMask)) != 0:
        if validity == nil or getBit(validity, cast[int](vbit)):
          yield some(getBit(payload, cast[int](pbit)))
        else:
          yield none(bool)
        inc pbit
        inc vbit
        dec remaining
      var pidx = pbit shr byteIndexShift
      var vidx = vbit shr byteIndexShift
      let phase = vbit and uint(bitIndexMask)
      while remaining >= uint(bitsPerByte):
        var m = 0xff'u8
        if validity != nil:
          var window = uint16(validity[cast[int](vidx)])
          if phase != 0:
            window = window or
              (uint16(validity[cast[int](vidx + 1'u)]) shl bitsPerByte)
          m = uint8((window shr phase) and 0xff'u16)
        # A nonempty validity window proves this payload byte is loadable.
        let pb = if m == 0: 0'u8 else: payload[cast[int](pidx)] and m
        for bit in 0 ..< bitsPerByte:
          let mask = 1'u8 shl bit
          if (pb and mask) != 0:
            yield some(true)
          elif (m and mask) != 0:
            yield some(false)
          else:
            yield none(bool)
        inc pidx
        inc vidx
        remaining -= uint(bitsPerByte)
      # Consult only in-window bits in the final partial byte.
      for bit in 0'u ..< remaining:
        if validity == nil or getBit(validity,
            cast[int]((vidx shl byteIndexShift) + phase + bit)):
          yield some(getBit(payload,
            cast[int]((pidx shl byteIndexShift) + bit)))
        else:
          yield none(bool)
    else:
      if h.validity.bits == nil:
        for i in 0 ..< length:
          yield some(unsafeReadAt(h, i))
      else:
        var i = 0'u
        for valid in bitmapValidity(h.validity.bits, h.validity.shift, length):
          if valid:
            yield some(unsafeReadAt(h, cast[int](i)))
          else:
            yield none(T)
          inc i

template readHeader*[T: PrimitiveType](a: Array, _: typedesc[T]):
    PrimitiveReadHeader[T] =
  ## Zero-copy header over a non-dictionary `T` array (a union member, a list
  ## child…); `ValueError` when `a` is not one.
  block:
    if not accepts(PrimitiveArray[T], a):
      raise newException(ValueError,
        "cannot read " & format(a.dtype) & " array as " & $T)
    makeReadHeader[T](a)

{.pop.}
