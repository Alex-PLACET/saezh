## `Int128`/`Int256` parsing, formatting, ordering, narrowing and decimal scaling.

import std/[unittest]
import saezh/bigint
import ./helpers

suite "bigint":
  ltest "parse and stringify round trip":
    for s in ["0", "1", "-1", "9223372036854775807", "-9223372036854775808",
              "10000000000000000000000000000000000000",
              "-10000000000000000000000000000000000000",
              "170141183460469231731687303715884105727",
              "-170141183460469231731687303715884105728",
              "57896044618658097711785492504343953926634992332820282019728792003956564819967",
              "-57896044618658097711785492504343953926634992332820282019728792003956564819968"]:
      check $parseInt256(s) == s
    check $parseInt128("-123456789012345678901234567890") == "-123456789012345678901234567890"

  ltest "invalid and overflow strings raise":
    for bad in ["", "-", "+1", "12a", "abc", " 1"]:
      expect ValueError:
        discard parseInt256(bad)
    expect ValueError:
      discard parseInt256("57896044618658097711785492504343953926634992332820282019728792003956564819968")
    expect ValueError:
      discard parseInt256("-57896044618658097711785492504343953926634992332820282019728792003956564819969")
    expect ValueError:
      discard parseInt128("170141183460469231731687303715884105728")

  ltest "sign extension and narrowing":
    check toInt128(-1).limbs == [high(uint64), high(uint64)]
    check toInt256(-1).limbs == [high(uint64), high(uint64), high(uint64), high(uint64)]
    check toInt256(toInt128(-5)).limbs == toInt256(-5'i64).limbs
    check toInt128(toInt256(-5'i64)) == toInt128(-5'i64)
    expect ValueError:
      discard toInt128(parseInt256("170141183460469231731687303715884105728"))
    check toInt128(toInt256(high(int64))) == parseInt128("9223372036854775807")
    check toInt64(parseInt128("9223372036854775807")) == high(int64)
    check toInt64(parseInt128("-9223372036854775808")) == low(int64)
    expect ValueError:
      discard toInt64(parseInt128("9223372036854775808"))

  ltest "ordering":
    check parseInt128("3") < parseInt128("4")
    check not (parseInt128("4") < parseInt128("3"))
    check parseInt128("-3") < parseInt128("-2")
    check parseInt128("-2") < parseInt128("3")
    check parseInt128("-1") <= parseInt128("-1")
    check parseInt128("5") <= parseInt128("5")

  ltest "unary minus":
    check $(-parseInt128("123")) == "-123"
    check $(-parseInt128("-123")) == "123"
    check (-parseInt256("0")) == parseInt256("0")

  ltest "isNegative":
    check parseInt128("-1").isNegative
    check not parseInt128("1").isNegative
    check not parseInt128("0").isNegative

  ltest "mulPow10/divPow10":
    check $mulPow10(parseInt128("123"), 3) == "123000"
    check $mulPow10(parseInt128("-5"), 2) == "-500"
    check $divPow10(parseInt128("123456"), 3) == "123"
    check $divPow10(parseInt128("-123456"), 3) == "-123"
    check $divPow10(parseInt128("999"), 4) == "0"
    check $divPow10(parseInt128("-999"), 4) == "0"
    check $mulPow10(parseInt256("123456789012345678901234567890"), 5) ==
      "12345678901234567890123456789000000"
    check $divPow10(parseInt256("123456789012345678901234567890"), 5) ==
      "1234567890123456789012345"

  ltest "Int256 extreme values":
    let mx = parseInt256("57896044618658097711785492504343953926634992332820282019728792003956564819967")
    let mn = parseInt256("-57896044618658097711785492504343953926634992332820282019728792003956564819968")
    check not mx.isNegative
    check mn.isNegative
    check $(-mx) == "-57896044618658097711785492504343953926634992332820282019728792003956564819967"
    expect ValueError:
      discard toInt128(mn)
