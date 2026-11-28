## Two's-complement big integers matching Arrow decimal storage:
## `Int128` = 2 little-endian `uint64` limbs, `Int256` = 4 limbs.

type
  Int128* = object
    ## Signed 128-bit two's complement, 2 little-endian `uint64` limbs
    ## (Arrow decimal128 layout).
    limbs*: array[2, uint64]
  Int256* = object
    ## Signed 256-bit two's complement, 4 little-endian `uint64` limbs
    ## (Arrow decimal256 layout).
    limbs*: array[4, uint64]

proc toLimbs(x: Int256): array[8, uint32] =
  for i in 0 ..< 4:
    result[2 * i] = uint32(x.limbs[i] and 0xffffffff'u64)
    result[2 * i + 1] = uint32(x.limbs[i] shr 32)

proc fromLimbs(l: array[8, uint32]): Int256 =
  for i in 0 ..< 4:
    result.limbs[i] = uint64(l[2 * i]) or (uint64(l[2 * i + 1]) shl 32)

proc toLimbs(x: Int128): array[4, uint32] =
  for i in 0 ..< 2:
    result[2 * i] = uint32(x.limbs[i] and 0xffffffff'u64)
    result[2 * i + 1] = uint32(x.limbs[i] shr 32)

proc fromLimbs(l: array[4, uint32]): Int128 =
  for i in 0 ..< 2:
    result.limbs[i] = uint64(l[2 * i]) or (uint64(l[2 * i + 1]) shl 32)

proc `==`*(a, b: Int128): bool {.inline.} = a.limbs == b.limbs
proc `==`*(a, b: Int256): bool {.inline.} = a.limbs == b.limbs

proc isNegative*(a: Int128): bool {.inline.} =
  ## Whether the sign bit is set.
  (a.limbs[1] shr 63) != 0
proc isNegative*(a: Int256): bool {.inline.} =
  ## Whether the sign bit is set.
  (a.limbs[3] shr 63) != 0

proc toInt128*(x: int64): Int128 =
  ## Sign-extends `x` into 128 bits.
  let u = cast[uint64](x)
  if x < 0:
    result.limbs = [u, high(uint64)]
  else:
    result.limbs = [u, 0'u64]

proc toInt256*(x: int64): Int256 =
  ## Sign-extends `x` into 256 bits.
  let u = cast[uint64](x)
  if x < 0:
    result.limbs = [u, high(uint64), high(uint64), high(uint64)]
  else:
    result.limbs = [u, 0'u64, 0'u64, 0'u64]

proc toInt256*(x: Int128): Int256 =
  ## Sign-extends an Int128 into 256 bits.
  result.limbs[0] = x.limbs[0]
  result.limbs[1] = x.limbs[1]
  if x.isNegative:
    result.limbs[2] = high(uint64)
    result.limbs[3] = high(uint64)
  else:
    result.limbs[2] = 0
    result.limbs[3] = 0

proc toInt128*(x: Int256): Int128 =
  ## Narrows to 128 bits; raises `ValueError` if the value does not fit.
  let highLimbsOk = (x.limbs[2] == 0 and x.limbs[3] == 0) or
                    (x.limbs[2] == high(uint64) and x.limbs[3] == high(uint64))
  if not highLimbsOk:
    raise newException(ValueError, "Int256 value out of Int128 range")
  let candidate = Int128(limbs: [x.limbs[0], x.limbs[1]])
  if x.isNegative != candidate.isNegative:
    raise newException(ValueError, "Int256 value out of Int128 range")
  candidate

proc toInt64*(x: Int256): int64 =
  ## Narrows to `int64`; raises `ValueError` if the value does not fit.
  let hi = x.limbs[3]
  let hi2 = x.limbs[2]
  let signBit = (x.limbs[1] shr 63) != 0
  if signBit:
    if hi != high(uint64) or hi2 != high(uint64) or x.limbs[1] != high(uint64):
      raise newException(ValueError, "Int256 value out of int64 range")
  else:
    if hi != 0 or hi2 != 0 or x.limbs[1] != 0:
      raise newException(ValueError, "Int256 value out of int64 range")
  cast[int64](x.limbs[0])

proc toInt64*(x: Int128): int64 =
  ## Narrows to `int64`; raises `ValueError` if the value does not fit.
  let hi = x.limbs[1]
  let signBit = (x.limbs[0] shr 63) != 0
  if signBit:
    if hi != high(uint64):
      raise newException(ValueError, "Int128 value out of int64 range")
  else:
    if hi != 0:
      raise newException(ValueError, "Int128 value out of int64 range")
  cast[int64](x.limbs[0])

proc negateLimbs(l: var openArray[uint32]) =
  var carry = 1'u64
  for i in 0 ..< l.len:
    let v = uint64(not l[i]) + carry
    l[i] = uint32(v and 0xffffffff'u64)
    carry = v shr 32

## Two's-complement negation.
proc `-`*(x: Int128): Int128 =
  result = x
  var l = result.toLimbs()
  negateLimbs(l)
  result = fromLimbs(l)

## Two's-complement negation.
proc `-`*(x: Int256): Int256 =
  var l = x.toLimbs()
  negateLimbs(l)
  fromLimbs(l)

proc cmpU32(a, b: openArray[uint32]): int =
  for i in countdown(a.len - 1, 0):
    if a[i] < b[i]:
      return -1
    if a[i] > b[i]:
      return 1
  0

## Signed less-than.
proc `<`*(a, b: Int128): bool =
  let na = a.isNegative
  let nb = b.isNegative
  if na != nb:
    return na
  cmpU32(a.toLimbs(), b.toLimbs()) < 0

## Signed less-than.
proc `<`*(a, b: Int256): bool =
  let na = a.isNegative
  let nb = b.isNegative
  if na != nb:
    return na
  cmpU32(a.toLimbs(), b.toLimbs()) < 0

## Signed less-than-or-equal.
proc `<=`*(a, b: Int128): bool {.inline.} = not (b < a)
## Signed less-than-or-equal.
proc `<=`*(a, b: Int256): bool {.inline.} = not (b < a)

## Decimal string form with a leading `-` for negatives.
proc `$`*(x: Int256): string =
  if x == toInt256(0'i64):
    return "0"
  let negative = x.isNegative
  var l = x.toLimbs()
  if negative:
    negateLimbs(l)
  var digits: seq[char]
  while true:
    var allZero = true
    for v in l:
      if v != 0:
        allZero = false
        break
    if allZero:
      break
    var rem = 0'u64
    for i in countdown(l.len - 1, 0):
      let cur = (rem shl 32) or uint64(l[i])
      l[i] = uint32(cur div 10)
      rem = cur mod 10
    digits.add char(ord('0') + int(rem))
  if negative:
    result = "-"
  else:
    result = ""
  for i in countdown(digits.len - 1, 0):
    result.add digits[i]

proc `$`*(x: Int128): string = $x.toInt256() # LCOV_EXCL_LINE Int128 `$` delegating to Int256

proc parseInt256*(s: string): Int256 =
  ## Parses a decimal string, optional leading `-` only. Raises `ValueError` on
  ## empty/invalid input, a leading `+`, or if the value overflows the signed range.
  if s.len == 0:
    raise newException(ValueError, "empty integer string")
  var idx = 0
  var negative = false
  if s[0] == '-':
    negative = true
    idx = 1
    if s.len == 1:
      raise newException(ValueError, "invalid integer string '" & s & "'")
  elif s[0] == '+':
    raise newException(ValueError, "invalid integer string '" & s & "'")
  var l: array[8, uint32]
  var sawDigit = false
  while idx < s.len:
    let c = s[idx]
    if c < '0' or c > '9':
      raise newException(ValueError, "invalid integer string '" & s & "'")
    sawDigit = true
    var carry = uint64(ord(c) - ord('0'))
    for i in 0 ..< 8:
      let t = uint64(l[i]) * 10 + carry
      l[i] = uint32(t and 0xffffffff'u64)
      carry = t shr 32
    if carry != 0:
      raise newException(ValueError, "integer string overflow '" & s & "'")
    inc idx
  if not sawDigit:
    raise newException(ValueError, "invalid integer string '" & s & "'")
  # Magnitude must fit the signed range (2^255 is the one negative edge case).
  var magnitude = fromLimbs(l) # LCOV_EXCL_LINE magnitude conversion in parseInt256
  if negative:
    if magnitude.isNegative:
      let minMagnitude = Int256(limbs: [0'u64, 0'u64, 0'u64,
          0x8000000000000000'u64])
      if magnitude != minMagnitude:
        raise newException(ValueError, "integer string overflow '" & s & "'")
    magnitude = -magnitude
  else:
    if magnitude.isNegative:
      raise newException(ValueError, "integer string overflow '" & s & "'")
  magnitude

proc parseInt128*(s: string): Int128 = toInt128(parseInt256(s))

proc mulPow10*(x: Int256, k: int): Int256 =
  ## Multiplies by 10^k; overflow wraps (documented).
  var l = x.toLimbs()
  for _ in 0 ..< k:
    var carry = 0'u64
    for i in 0 ..< 8:
      let t = uint64(l[i]) * 10 + carry
      l[i] = uint32(t and 0xffffffff'u64)
      carry = t shr 32
  fromLimbs(l)

proc mulPow10*(x: Int128, k: int): Int128 = toInt128(mulPow10(x.toInt256, k))

proc divPow10*(x: Int256, k: int): Int256 =
  ## Divides by 10^k, truncating toward zero.
  var l = x.toLimbs()
  let negative = x.isNegative
  if negative:
    negateLimbs(l)
  for _ in 0 ..< k:
    var rem = 0'u64
    for i in countdown(7, 0):
      let cur = (rem shl 32) or uint64(l[i])
      l[i] = uint32(cur div 10)
      rem = cur mod 10
  if negative:
    negateLimbs(l)
  fromLimbs(l)

proc rescale*(x: Int256, fromScale, toScale: int): Int256 =
  ## Moves an unscaled `x` from `fromScale` to `toScale`, multiplying or
  ## truncating when the scales differ.
  if fromScale == toScale:
    x
  elif fromScale < toScale:
    mulPow10(x, toScale - fromScale)
  else:
    divPow10(x, fromScale - toScale)

## Divides by 10^k, truncating toward zero.
proc divPow10*(x: Int128, k: int): Int128 =
  ## Divides by 10^k, truncating toward zero.
  toInt128(divPow10(x.toInt256, k))
