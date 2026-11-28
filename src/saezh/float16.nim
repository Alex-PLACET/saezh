## IEEE 754 binary16 half-precision floats.

import std/formatfloat

type Float16* = distinct uint16

proc bits*(h: Float16): uint16 {.inline.} = uint16(h)

proc toFloat16*(x: float32): Float16 =
  ## Round-to-nearest-even conversion; overflow becomes +-inf; NaN stays quiet NaN.
  let b = cast[uint32](x)
  let sign = (b shr 16) and 0x8000'u32
  let exp = (b shr 23) and 0xff'u32
  let mant = b and 0x7fffff'u32
  if exp == 0xff'u32:
    if mant != 0:
      return Float16(uint16(sign or 0x7e00'u32))
    return Float16(uint16(sign or 0x7c00'u32))
  # Re-bias: float32 bias 127 -> float16 bias 15.
  var newExp = int(exp) - 127 + 15
  if newExp >= 0x1f:
    return Float16(uint16(sign or 0x7c00'u32))
  if newExp <= 0:
    # Subnormal half (or underflow to zero).
    if newExp < -10:
      return Float16(uint16(sign))
    var m = mant or 0x800000'u32
    let shift = uint32(14 - newExp)
    let half = 1'u32 shl (shift - 1)
    var res = m shr shift
    if (m and half) != 0 and ((m and (half - 1)) != 0 or (res and 1) != 0):
      inc res
    return Float16(uint16(sign or res))
  # Normal half: 13 mantissa bits kept, round-to-nearest-even.
  var m = mant
  let half = 1'u32 shl 12
  var res = m shr 13
  if (m and half) != 0 and ((m and (half - 1)) != 0 or (res and 1) != 0):
    inc res
    if res == 0x400'u32:
      res = 0
      inc newExp
      if newExp >= 0x1f:
        return Float16(uint16(sign or 0x7c00'u32))
  result = Float16(uint16(sign or (uint32(newExp) shl 10) or res))

proc toFloat32*(h: Float16): float32 =
  ## Widens to binary32; subnormals are normalized and NaN payloads may differ.
  let b = uint32(h.bits)
  let sign = (b and 0x8000'u32) shl 16
  let exp = (b shr 10) and 0x1f'u32
  let mant = b and 0x3ff'u32
  if exp == 0:
    if mant == 0:
      return cast[float32](sign)
    # Subnormal: normalize so bit 10 is set; then exp32 = 113 - shifts.
    var m = mant
    var shifts = 0
    while (m and 0x400'u32) == 0:
      m = m shl 1
      inc shifts
    m = m and 0x3ff'u32
    let newExp = uint32(113 - shifts)
    return cast[float32](sign or (newExp shl 23) or (m shl 13))
  if exp == 0x1f'u32:
    if mant == 0:
      return cast[float32](sign or 0x7f800000'u32)
    return cast[float32](sign or 0x7fc00000'u32)
  let newExp = exp + 127 - 15
  cast[float32](sign or (newExp shl 23) or (mant shl 13))

## String form via `float32`, e.g. `"1.5"`.
proc `$`*(h: Float16): string =
  var s: string
  s.addFloat(h.toFloat32)
  s

## Numeric equality: `+0 == -0`, and `NaN != NaN`.
proc `==`*(a, b: Float16): bool {.inline.} =
  a.toFloat32 == b.toFloat32
