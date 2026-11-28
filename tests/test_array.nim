## The type-erased `Array` API: conversions, coercion, concatenation,
## slicing and the buffer validator.

import std/[unittest, options, sequtils, strutils]
import saezh
import ./helpers

suite "type-erased Array API":
  ltest "toArray / to round trip":
    var a = newPrimitiveArray[int32]([1'i32, 2, 3])
    let arr: Array = a.toArray
    check arr.len == 3
    check arr[0] == toValue(1'i32)
    var b = arr.to(PrimitiveArray[int32])
    check b == a
    expect ValueError:
      discard arr.to(PrimitiveArray[float64])
    expect ValueError:
      discard arr.to(StringArray)

  ltest "accessors and setters":
    var a = newPrimitiveArray[int32]([1'i32])
    var arr = a.toArray
    check arr.dataType == dataType(dtInt32)
    check arr.kind == dtInt32
    check not arr.isDictionary
    arr.name = "n"
    check arr.name == "n"
    arr.metadata = @[("a", "b")]
    check arr.metadata == @[("a", "b")]
    arr.flags = {afNullable}
    check arr.flags == {afNullable}
    check arr.nullCount == 0
    check arr.offset == 0

  ltest "extension helpers":
    var arr = newPrimitiveArray[int32]([1'i32]).toArray
    check arr.extensionName == ""
    arr.setExtension("my.ext", "meta")
    check arr.extensionName == "my.ext"
    check arr.metadata == @[("ARROW:extension:name", "my.ext"),
                            ("ARROW:extension:metadata", "meta")]
    arr.setExtension("other")
    check arr.extensionName == "other"
    check arr.metadata.len == 2

  ltest "value access and strings":
    var arr = newPrimitiveArray[int32]([1'i32, 2]).toArray
    check $arr == "[1, 2]"
    check toSeq(arr.items) == @[toValue(1'i32), toValue(2'i32)]
    check toSeq(arr.pairs).len == 2

  ltest "add coerces integer payloads with range checks":
    var arr = newPrimitiveArray[int8]([1'i8]).toArray
    arr.add(toValue(5'i64))
    check arr[1] == toValue(5'i8)
    expect ValueError:
      arr.add(toValue(300'i64))
    arr.add(toValue(1'u8))
    check arr.len == 3

  ltest "concat and insert arrays":
    var arr = newPrimitiveArray[int32]([1'i32, 2]).toArray
    let other = newPrimitiveArray[int32]([3'i32, 4]).toArray
    arr.add(other)
    check $arr == "[1, 2, 3, 4]"
    arr.insert(other, 1)
    check $arr == "[1, 3, 4, 2, 3, 4]"
    var wrong = newPrimitiveArray[float32]([1.0'f32]).toArray
    expect ValueError:
      arr.add(wrong)

  ltest "delete and []=":
    var arr = newPrimitiveArray[int32]([1'i32, 2, 3, 4]).toArray
    arr.delete(0)
    check $arr == "[2, 3, 4]"
    arr.delete(1 .. 2)
    check $arr == "[2]"
    arr[0] = toValue(9'i32)
    check $arr == "[9]"
    arr.insert(toValue(8'i32), 0)
    check $arr == "[8, 9]"

  ltest "setLen":
    var arr = newPrimitiveArray[int32]([1'i32]).toArray
    arr.setLen(3)
    check arr.len == 3
    check arr.isNull(2)
    arr.setLen(1)
    check arr.len == 1

  ltest "equality ignores names":
    var a = newPrimitiveArray[int32]([1'i32], name = "x").toArray
    var b = newPrimitiveArray[int32]([1'i32], name = "y").toArray
    check a == b
    var c = newPrimitiveArray[float32]([1.0'f32]).toArray
    check not (a == c)

  ltest "slice and emptyLike/sameType":
    var arr = newPrimitiveArray[int32]([1'i32, 2, 3, 4]).toArray
    var s = arr[1 .. 2]
    check s.len == 2
    check s.offset == 1
    check $s == "[2, 3]"
    var e = emptyLike(arr)
    check e.len == 0
    check sameType(e, arr)
    var n = newPrimitiveArray[int32]([9'i32]).toArray
    check sameType(n, arr)
    check not sameType(newPrimitiveArray[float32]([1.0'f32]).toArray, arr)

  ltest "default Array is an empty null array":
    var d: Array
    check d.len == 0
    check d.kind == dtNull
    d.add(nullValue())
    check d.len == 1

  ltest "newArrayFromBuffers validation":
    expect ValueError:
      discard newArrayFromBuffers(dataType(dtInt32), 2, @[newBuffer(0),
          newBuffer(7)])
    expect ValueError:
      discard newArrayFromBuffers(dataType(dtInt32), 2,
                                  @[newBuffer(0), newBuffer(4)])
    expect ValueError:
      discard newArrayFromBuffers(dataType(dtList), 1,
                                  @[newBuffer(0), toBuffer([0'i32, 1'i32])], @[])
    expect ValueError:
      discard newArrayFromBuffers(dataType(dtString), 1,
                                  @[newBuffer(0), newBuffer(8), newBuffer(0)],
                                  dictionary = some(newPrimitiveArray[float32]([
                                      1.0'f32]).toArray))
    # struct children must exist for a map
    expect ValueError:
      discard newArrayFromBuffers(dataType(dtMap), 1,
                                  @[newBuffer(0), toBuffer([0'i32, 0'i32])],
                                  @[newEmptyArray(dataType(dtInt32))])
