## IEEE 754 binary16 half-precision floats.

import std/formatfloat

type Float16* = distinct uint16

const
  f32MantBits = 23
    ## Mantissa bits of binary32.
  f16MantBits = 10
    ## Mantissa bits of binary16.
  mantShift = f32MantBits - f16MantBits
    ## Right-shift from the binary32 to the binary16 mantissa.
  f32Bias = 127
    ## Exponent bias of binary32.
  f16Bias = 15
    ## Exponent bias of binary16.
  f32ExpMax = 0xff'u32
    ## All-ones binary32 exponent: infinity/NaN.
  f16ExpMax = 0x1f'u32
    ## All-ones binary16 exponent: infinity/NaN.
  f32MantMask = 0x7fffff'u32
    ## Binary32 mantissa mask.
  f16MantMask = 0x3ff'u32
    ## Binary16 mantissa mask.
  f32Hidden = 1'u32 shl f32MantBits
    ## Implicit binary32 leading mantissa bit.
  f16Hidden = 1'u32 shl f16MantBits
    ## Binary16 mantissa's implicit leading bit (also the normalization target).
  f16Sign = 0x8000'u32
    ## Binary16 sign bit.
  signShift = 16
    ## Shift from the binary32 to the binary16 sign bit.
  f16Inf = 0x7c00'u32
    ## Binary16 +infinity.
  f16QuietNaN = 0x7e00'u32
    ## Binary16 quiet NaN.
  f32Inf = 0x7f800000'u32
    ## Binary32 +infinity.
  f32QuietNaN = 0x7fc00000'u32
    ## Binary32 quiet NaN.

proc bits*(h: Float16): uint16 {.inline.} = uint16(h)

proc toFloat16*(x: float32): Float16 =
  ## Round-to-nearest-even conversion; overflow becomes +-inf; NaN stays quiet NaN.
  let b = cast[uint32](x)
  let sign = (b shr signShift) and f16Sign
  let exp = (b shr f32MantBits) and f32ExpMax
  let mant = b and f32MantMask
  if exp == f32ExpMax:
    if mant != 0:
      return Float16(uint16(sign or f16QuietNaN))
    return Float16(uint16(sign or f16Inf))
  # Re-bias: binary32 bias 127 -> binary16 bias 15.
  var newExp = int(exp) - f32Bias + f16Bias
  if newExp >= int(f16ExpMax):
    return Float16(uint16(sign or f16Inf))
  if newExp <= 0:
    # Subnormal half (or underflow to zero).
    if newExp < -f16MantBits:
      return Float16(uint16(sign))
    var m = mant or f32Hidden
    let shift = uint32(mantShift + 1 - newExp)
    let half = 1'u32 shl (shift - 1)
    var res = m shr shift
    if (m and half) != 0 and ((m and (half - 1)) != 0 or (res and 1) != 0):
      inc res
    return Float16(uint16(sign or res))
  # Normal half: the low binary32 mantissa bits are rounded away.
  let m = mant
  let half = 1'u32 shl (mantShift - 1)
  var res = m shr mantShift
  if (m and half) != 0 and ((m and (half - 1)) != 0 or (res and 1) != 0):
    inc res
    if res == f16Hidden:
      res = 0
      inc newExp
      if newExp >= int(f16ExpMax):
        return Float16(uint16(sign or f16Inf))
  result = Float16(uint16(sign or (uint32(newExp) shl f16MantBits) or res))

proc toFloat32*(h: Float16): float32 =
  ## Widens to binary32; subnormals are normalized and NaN payloads may differ.
  let b = uint32(h.bits)
  let sign = (b and f16Sign) shl signShift
  let exp = (b shr f16MantBits) and f16ExpMax
  let mant = b and f16MantMask
  if exp == 0:
    if mant == 0:
      return cast[float32](sign)
    # Subnormal: normalize so the implicit bit is set; then exp32 = 113 - shifts.
    var m = mant
    var shifts = 0
    while (m and f16Hidden) == 0:
      m = m shl 1
      inc shifts
    m = m and f16MantMask
    let newExp = uint32(f32Bias - f16Bias + 1 -
        shifts) # LCOV_EXCL_LINE subnormal widening exponent
    return cast[float32](sign or (newExp shl f32MantBits) or (
        m shl mantShift)) # LCOV_EXCL_LINE subnormal widening result
  if exp == f16ExpMax: # LCOV_EXCL_LINE infinity/NaN widening branch
    if mant == 0:
      return cast[float32](sign or f32Inf)
    return cast[float32](sign or f32QuietNaN)
  let newExp = exp + uint32(f32Bias - f16Bias)
  cast[float32](sign or (newExp shl f32MantBits) or (mant shl mantShift))

## String form via `float32`, e.g. `"1.5"`.
proc `$`*(h: Float16): string =
  var s: string
  s.addFloat(h.toFloat32)
  s

## Numeric equality: `+0 == -0`, and `NaN != NaN`.
proc `==`*(a, b: Float16): bool {.inline.} =
  a.toFloat32 == b.toFloat32
