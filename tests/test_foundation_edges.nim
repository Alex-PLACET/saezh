## Edge cases for float16, bigint, metadata and null arrays.

import std/[unittest, formatfloat]
import saezh
import ./helpers

suite "Float16 conversion edge cases":
  ltest "subnormal halves and their float32 normalization":
    # Smallest positive subnormal and a mid-range subnormal.
    check toFloat32(Float16(0x0001'u16)) == 5.9604645e-08'f32
    check toFloat32(Float16(0x0002'u16)) == 1.1920929e-07'f32
    check toFloat32(Float16(0x0200'u16)) == 3.0517578e-05'f32
    # Negative subnormal keeps its sign.
    let negSub = toFloat32(Float16(0x8001'u16))
    check negSub < 0.0'f32
    check abs(negSub) == 5.9604645e-08'f32

  ltest "float32 to subnormal half and underflow to zero":
    check toFloat16(6.1035156e-05'f32).bits == 0x0400'u16
    check toFloat16(3.0517578e-05'f32).bits == 0x0200'u16
    check toFloat16(5.9604645e-08'f32).bits == 0x0001'u16
    # Below half the smallest subnormal: rounds to (signed) zero.
    check toFloat16(1.0e-09'f32).bits == 0x0000'u16
    check toFloat16(-1.0e-09'f32).bits == 0x8000'u16

  ltest "rounding that carries into the exponent":
    # 65504 is the largest finite half; a value needing a carry to 2^16 -> inf.
    check toFloat16(65504.0'f32).bits == 0x7bff'u16
    check toFloat16(65520.0'f32).bits == 0x7c00'u16
    # A value just below the carry boundary rounds down.
    check toFloat16(65519.0'f32).bits == 0x7bff'u16

  ltest "NaN and infinity round trip":
    check toFloat32(Float16(0x7c00'u16)) == Inf.float32
    check toFloat32(Float16(0xfc00'u16)) == NegInf.float32
    let nan = toFloat32(Float16(0x7e00'u16))
    check nan != nan

  ltest "string form of special values":
    check $toFloat16(Inf.float32) == "inf"
    check $Float16(0x0001'u16) == "5.9604645e-8"

suite "Bigint edge cases":
  ltest "ordering across signs and equal magnitudes":
    check parseInt128("-5") < parseInt128("5")
    check not (parseInt128("5") < parseInt128("-5"))
    check parseInt128("-5") <= parseInt128("-5")
    check parseInt128("5") <= parseInt128("5")
    check parseInt128("-7") < parseInt128("-6")
    check parseInt256("-5") < parseInt256("5")
    check parseInt256("-5") <= parseInt256("-5")

  ltest "narrowing failures":
    expect ValueError:
      discard toInt64(parseInt256("170141183460469231731687303715884105727"))
    expect ValueError:
      discard toInt64(parseInt128("170141183460469231731687303715884105727"))
    check toInt64(parseInt256("42")) == 42
    check toInt64(parseInt128("-42")) == -42

  ltest "decimal string of values with interior zero limbs":
    # 2^64 has an all-zero low limb and a non-zero second limb.
    let v = parseInt256("18446744073709551616")
    check $v == "18446744073709551616"
    check $parseInt256("0") == "0"
    check $parseInt256("-18446744073709551616") == "-18446744073709551616"

  ltest "parse sign handling":
    expect ValueError:
      discard parseInt256("+5")
    expect ValueError:
      discard parseInt256("-")
    check $parseInt128("0") == "0"
    check parseInt128("-0").isNegative == false

  ltest "Int128 string form":
    check $toInt128(123) == "123"
    check $toInt128(-123) == "-123"

  ltest "division truncates toward zero for both signs":
    check $divPow10(parseInt128("19"), 1) == "1"
    check $divPow10(parseInt128("-19"), 1) == "-1"
    check $divPow10(parseInt256("-1999"), 3) == "-1"

suite "Metadata decoding errors":
  ltest "negative lengths raise":
    var bad: array[8, byte]
    var count: int32 = 1
    copyMem(addr bad[0], addr count, 4)
    var klen: int32 = -1
    copyMem(addr bad[4], addr klen, 4)
    expect ValueError:
      discard decodeMetadata(addr bad[0])

  ltest "multi-byte keys and values round trip":
    let pairs = @[("alpha", "one"), ("beta", "two"), ("γ", "τρία")]
    let enc = encodeMetadata(pairs)
    check decodeMetadata(unsafeAddr enc[0]) == pairs

  ltest "non-empty value with empty key":
    let pairs = @[("", "value")]
    let enc = encodeMetadata(pairs)
    check decodeMetadata(unsafeAddr enc[0]) == pairs
