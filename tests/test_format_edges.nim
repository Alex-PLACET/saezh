## Every format-string branch plus value and metadata edge cases.

import std/[unittest, strutils, options, times]
import saezh
import ./helpers

suite "Format strings, every branch":
  ltest "temporal and interval formats parse and emit":
    for fmt in ["tDs", "tDm", "tDu", "tDn", "tiM", "tiD", "tin",
                "tts", "ttm", "ttu", "ttn", "tdD", "tdm",
                "tss:", "tsm:", "tsu:", "tsn:",
                "tss:UTC", "tsm:UTC", "tsu:UTC", "tsn:UTC"]:
      check format(parseFormat(fmt)) == fmt

  ltest "fixed-size list formats":
    check format(parseFormat("+w:1")) == "+w:1"
    check format(parseFormat("+w:16")) == "+w:16"
    check parseFormat("+w:16").listSize == 16
    check format(parseFormat("+w:4")) == "+w:4"

  ltest "union id lists, including negatives":
    check parseFormat("+ud:5,7").typeIds == @[int8 5, 7]
    check parseFormat("+us:0,-1").typeIds == @[int8 0, -1]
    check parseFormat("+ud:").typeIds.len == 0
    check parseFormat("+us:").typeIds.len == 0
    check format(parseFormat("+us:0,-1")) == "+us:0,-1"
    check parseFormat("+ud:-128,127").typeIds == @[int8(-128), 127]

  ltest "invalid decimal and union formats raise":
    for bad in ["d:", "d:1,", "d:,2", "d:1,2,", "d:1,2,16", "d:1,2,256,1",
                "+ud:999", "+ud:-129", "+ud:1,", "+ud:,", "+us:x",
                "w:x", "w:-2", "+w:x", "+w:0"]:
      expect ValueError:
        discard parseFormat(bad)

  ltest "decimal bit widths":
    check parseFormat("d:9,2,32").kind == dtDecimal32
    check parseFormat("d:18,2,64").kind == dtDecimal64
    check parseFormat("d:38,2,128").kind == dtDecimal128
    check parseFormat("d:76,2,256").kind == dtDecimal256
    check parseFormat("d:5,2").kind == dtDecimal128

  ltest "format of a data type ignores irrelevant parameters":
    var dt = dataType(dtDenseUnion)
    dt.typeIds = @[int8 3, 4]
    check format(dt) == "+ud:3,4"
    var sp = dataType(dtSparseUnion)
    sp.typeIds = @[int8 1]
    check format(sp) == "+us:1"

suite "Value edge branches":
  ltest "struct equality short-circuits on different field counts":
    let a = structValue(@["x"], @[toValue(1'i32)])
    let b = structValue(@["x", "y"], @[toValue(1'i32), toValue(2'i32)])
    check not (a == b)
    let c = listValue(@[toValue(1'i32)])
    let d = listValue(@[toValue(1'i32), toValue(2'i32)])
    check not (c == d)
    let m1 = mapValue(@[toValue("a")], @[toValue(1'i32)])
    let m2 = mapValue(@[toValue("a"), toValue("b")],
                      @[toValue(1'i32), toValue(2'i32)])
    check not (m1 == m2)

  ltest "struct string form with an unnamed field":
    let v = structValue(@["a", ""], @[toValue(1'i32), toValue(2'i32)])
    check $v == "{a: 1, 2}"

  ltest "map string form multi-entry":
    let v = mapValue(@[toValue("k1"), toValue("k2")],
                     @[toValue(1'i32), toValue(2'i32)])
    check $v == "{k1: 1, k2: 2}"

suite "Metadata encoding branches":
  ltest "empty key with non-empty value":
    var pairs: array[1, (string, string)] = [("", "v")]
    let enc = encodeMetadata(pairs)
    check decodeMetadata(unsafeAddr enc[0]) == @[("", "v")]

  ltest "non-empty key with empty value":
    var pairs: array[1, (string, string)] = [("k", "")]
    let enc = encodeMetadata(pairs)
    check decodeMetadata(unsafeAddr enc[0]) == @[("k", "")]

  ltest "several pairs with mixed empties":
    var pairs: array[3, (string, string)] = [("a", "1"), ("", ""), ("c", "")]
    let enc = encodeMetadata(pairs)
    check decodeMetadata(unsafeAddr enc[0]) == @[("a", "1"), ("", ""), ("c", "")]

suite "NullArray validation":
  ltest "negative length raises":
    expect ValueError:
      discard newNullArray(-1)
    expect ValueError:
      var a = newNullArray(1)
      a.setLen(-1)

suite "Temporal conversion and format coverage":
  ltest "every timestamp unit converts":
    check toTime(TimestampSeconds(2)).toUnix == 2
    check toTime(TimestampMilliseconds(1500)).toUnix == 1
    check toTime(TimestampMicroseconds(1_500_000)).toUnix == 1
    check toTime(TimestampNanoseconds(1_500_000_000)).toUnix == 1
    check toTime(TimestampMilliseconds(-1500)).toUnix <= 0
    check toTime(DateDays(1)).toUnix == 86400
    check toTime(DateMilliseconds(1500)).toUnix == 1

  ltest "every duration unit converts":
    check toDuration(DurationSeconds(2)).inSeconds == 2
    check toDuration(DurationMilliseconds(3)).inMilliseconds == 3
    check toDuration(DurationMicroseconds(4)).inMicroseconds == 4
    check toDuration(DurationNanoseconds(5)).inNanoseconds == 5

  ltest "run-end format and remaining formats":
    check format(dataType(dtRunEndEncoded)) == "+r"
    check format(parseFormat("+r")) == "+r"
    check format(parseFormat("tts")) == "tts"
    check format(parseFormat("tDs")) == "tDs"

  ltest "decimal string form of a big value":
    let d = Decimal[Int128](value: parseInt128("170141183460469231731687303715884105727"),
                            scale: 0)
    check $d == "170141183460469231731687303715884105727"
    let frac = Decimal[int64](value: -1'i64, scale: 3)
    check $frac == "-0.001"

  ltest "invalid one- and two-character formats":
    for bad in ["q", "X", "+x", "vw"]:
      expect ValueError:
        discard parseFormat(bad)

  ltest "union id edge values":
    check parseFormat("+ud:-128").typeIds == @[int8(-128)]
    check parseFormat("+ud:0,-0").typeIds == @[int8 0, 0]
    check format(parseFormat("+ud:0")) == "+ud:0"
