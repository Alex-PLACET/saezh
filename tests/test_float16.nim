## IEEE binary16 conversions: subnormals, rounding, overflow and NaN.

import std/[unittest, formatfloat]
import saezh/float16
import ./helpers

suite "float16":
  ltest "known values":
    check toFloat16(0.0'f32).bits == 0x0000'u16
    check toFloat16(-0.0'f32).bits == 0x8000'u16
    check toFloat16(1.0'f32).bits == 0x3c00'u16
    check toFloat16(-2.0'f32).bits == 0xc000'u16
    check toFloat16(65504.0'f32).bits == 0x7bff'u16
    check toFloat16(6.1035156e-05'f32).bits == 0x0400'u16
    check toFloat16(5.9604645e-08'f32).bits == 0x0001'u16
    check toFloat32(Float16(0x3c00)) == 1.0'f32

  ltest "infinities":
    check toFloat16(Inf.float32).bits == 0x7c00'u16
    check toFloat16(NegInf.float32).bits == 0xfc00'u16
    check toFloat32(Float16(0x7c00)) == Inf.float32
    check toFloat32(Float16(0xfc00)) == NegInf.float32

  ltest "NaN preserved as quiet NaN":
    let h = toFloat16(NaN.float32)
    check h.bits == 0x7e00'u16
    check toFloat32(h) != toFloat32(h)

  ltest "round to nearest even":
    check toFloat16(2049.0'f32).bits == 0x6800'u16
    check toFloat16(2051.0'f32).bits == 0x6802'u16
    check toFloat16(1.0'f32 + 1.0'f32 / 2048.0).bits == 0x3c00'u16
    check toFloat16(1.0'f32 + 3.0'f32 / 2048.0).bits == 0x3c02'u16

  ltest "overflow to inf":
    check toFloat16(65520.0'f32).bits == 0x7c00'u16
    check toFloat16(-65520.0'f32).bits == 0xfc00'u16

  ltest "round trip through float32":
    for x in [0.0'f32, 1.0, -1.0, 0.5, -0.25, 65504.0, 0.00006103515625]:
      check toFloat32(toFloat16(x)) == x

  ltest "equality": 
    check toFloat16(1.0) == toFloat16(1.0)
    check toFloat16(0.0) == toFloat16(-0.0)
    check not (toFloat16(NaN.float32) == toFloat16(NaN.float32))

  ltest "$":
    check $toFloat16(1.5) == "1.5"
    check $toFloat16(-2.0) == "-2.0"
    check $toFloat16(0.0) == "0.0"
