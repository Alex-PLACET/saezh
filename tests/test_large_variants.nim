## int64 ("large") offset variants, validator rejections and decimal rescaling.

import std/[unittest, options]
import saezh
import saezh/[ops, core]
import ./helpers

proc arr[T](vals: openArray[T]): Array = newPrimitiveArray[T](@vals).toArray

suite "int64 (large) offset variants":
  ltest "large string insert/delete":
    var a = newLargeStringArray(@["a", "bb", "ccc"])
    var b = newLargeStringArray(@["zz"])
    var aa = a.toArray
    let bb = b.toArray
    aa.insertRange(1, bb, 0, bb.len)
    a = aa.to(LargeStringArray)
    check $a == "[a, zz, bb, ccc]"
    a = a[0 .. 0]
    check a.len == 1

  ltest "large binary insert/delete":
    var a = newLargeBinaryArray(@[@[byte 1], @[byte 2, 3]])
    var b = newLargeBinaryArray(@[@[byte 9]])
    var aa = a.toArray
    let bb = b.toArray
    aa.insertRange(1, bb, 0, bb.len)
    a = aa.to(LargeBinaryArray)
    check a.len == 3
    check a[1].get == @[byte 9]
    a = a[0 .. 1]
    check a.len == 2

  ltest "large list child ranges and offsets":
    var child = arr([1'i32, 2, 3, 4])
    var l = newLargeListArray(child, [0, 2, 4])
    check l.bounds(0) == 0 ..< 2
    check l.bounds(1) == 2 ..< 4
    check $l == "[[1, 2], [3, 4]]"
    var other = newLargeListArray(child, [0, 1])
    var la = l.toArray
    let lb = other.toArray
    la.insertRange(1, lb, 0, lb.len)
    l = la.to(ListArray)
    check $l == "[[1, 2], [1], [3, 4]]"

  ltest "large list view ranges":
    var child = arr([1'i32, 2, 3])
    var l = newLargeListViewArray(child, [0, 2], [2, 1])
    check l.bounds(0) == 0 ..< 2
    check l.bounds(1) == 2 ..< 3
    check $l == "[[1, 2], [3]]"
    var src = newLargeListViewArray(child, [1], [2])
    var la = l.toArray
    let lb = src.toArray
    la.insertRange(1, lb, 0, lb.len)
    l = la.to(ListArray)
    check l.len == 3

suite "Validator rejections":
  ltest "wrong buffer counts per kind":
    expect ValueError:
      discard newArrayFromBuffers(dataType(dtBool), 1, @[newBuffer(0)])
    expect ValueError:
      discard newArrayFromBuffers(dataType(dtString), 1,
                                  @[newBuffer(0), newBuffer(8)])
    expect ValueError:
      discard newArrayFromBuffers(dataType(dtStringView), 1,
                                  @[newBuffer(0), newBuffer(0)])
    expect ValueError:
      discard newArrayFromBuffers(dataType(dtFixedSizeList), 1, @[],
                                  @[arr([1'i32])])

  ltest "wrong child counts":
    # A zero-field struct is legal Arrow, so only list views and unions reject.
    var emptyStruct = newArrayFromBuffers(dataType(dtStruct), 1, @[newBuffer(0)])
    check emptyStruct.children.len == 0
    expect ValueError:
      discard newArrayFromBuffers(dataType(dtListView), 1,
                                  @[newBuffer(0), newBuffer(0), newBuffer(0)],
                                  @[])
    # A union with declared ids but no members is inconsistent.
    var unionDt = dataType(dtSparseUnion)
    unionDt.typeIds = @[int8 0]
    expect ValueError:
      discard newArrayFromBuffers(unionDt, 1, @[newBuffer(1)], @[])

  ltest "map children must be a two-field struct":
    var oneField = newStructArray(@[arr([1'i32])]).toArray
    expect ValueError:
      discard newArrayFromBuffers(dataType(dtMap), 1,
                                  @[newBuffer(0), toBuffer([0'i32, 0'i32])],
                                  @[oneField])

  ltest "run-end children must be integer, non-null and same length":
    var reFloat = arr([1.0'f32])
    expect ValueError:
      discard newArrayFromBuffers(dataType(dtRunEndEncoded), 1, @[],
                                  @[reFloat, arr([1'i32])])
    var reNulls = newPrimitiveArray[int32]([some(1'i32), none(int32)]).toArray
    expect ValueError:
      discard newArrayFromBuffers(dataType(dtRunEndEncoded), 2, @[],
                                  @[reNulls, arr([1'i32, 2])])
    expect ValueError:
      discard newArrayFromBuffers(dataType(dtRunEndEncoded), 1, @[],
                                  @[arr([1'i32]), arr([1'i32, 2])])

  ltest "union type ids must match the child count":
    var dt = dataType(dtSparseUnion)
    dt.typeIds = @[int8 0]
    expect ValueError:
      discard newArrayFromBuffers(dt, 1, @[newBuffer(1)],
                                  @[arr([1'i32]), arr([2'i32])])

  ltest "dictionary requires an integer index kind":
    var d = newStringArray(@["x"]).toArray
    expect ValueError:
      discard newArrayFromBuffers(dataType(dtString), 1,
                                  @[newBuffer(0), newBuffer(8), newBuffer(0)],
                                  @[], some(d))

  ltest "negative length or offset":
    expect ValueError:
      discard newArrayFromBuffers(dataType(dtInt32), -1,
                                  @[newBuffer(0), newBuffer(4)])
    expect ValueError:
      discard newArrayFromBuffers(dataType(dtInt32), 1,
                                  @[newBuffer(0), newBuffer(4)], offset = -1)

suite "Extension metadata":
  ltest "set adds both keys and replaces existing ones":
    var a = arr([1'i32])
    check a.extensionName == ""
    a.setExtension("ext.name", "payload")
    check a.extensionName == "ext.name"
    check a.metadata.len == 2
    a.setExtension("other")
    check a.extensionName == "other"
    check a.metadata.len == 2
    check a.metadata[1] == ("ARROW:extension:metadata", "")

suite "Decimal rescale branches":
  ltest "widen and narrow for every storage width":
    var a32 = newDecimalArray[int32]([0'i32], 9, 3)
    a32[0] = Decimal[int32](value: 5'i32, scale: 1)
    check a32[0].get.value == 500'i32
    var b32 = newDecimalArray[int32]([0'i32], 9, 1)
    b32[0] = Decimal[int32](value: 12345'i32, scale: 3)
    check b32[0].get.value == 123'i32
    var a64 = newDecimalArray[int64]([0'i64], 18, 3)
    a64[0] = Decimal[int64](value: 5'i64, scale: 1)
    check a64[0].get.value == 500'i64
    var b64 = newDecimalArray[int64]([0'i64], 18, 1)
    b64[0] = Decimal[int64](value: 12345'i64, scale: 3)
    check b64[0].get.value == 123'i64
    var a128 = newDecimalArray[Int128]([toInt128(0)], 38, 3)
    a128[0] = Decimal[Int128](value: toInt128(5), scale: 1)
    check a128[0].get.value == toInt128(500)
    var b128 = newDecimalArray[Int128]([toInt128(0)], 38, 1)
    b128[0] = Decimal[Int128](value: toInt128(12345), scale: 3)
    check b128[0].get.value == toInt128(123)
    var a256 = newDecimalArray[Int256]([toInt256(0)], 76, 3)
    a256[0] = Decimal[Int256](value: toInt256(5), scale: 1)
    check a256[0].get.value == toInt256(500)
    var b256 = newDecimalArray[Int256]([toInt256(0)], 76, 1)
    b256[0] = Decimal[Int256](value: toInt256(12345), scale: 3)
    check b256[0].get.value == toInt256(123)
    # same scale is a plain copy
    var same = newDecimalArray[int32]([0'i32], 9, 2)
    same[0] = Decimal[int32](value: 7'i32, scale: 2)
    check same[0].get.value == 7'i32
