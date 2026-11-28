## Targets the remaining branch paths: null writes into each payload family,
## offsets-based list operations on small (int32) offsets, view mutation with
## long values, dictionary compaction and validator size checks.
import std/[unittest, options]
import saezh
import saezh/ops
import ./helpers

proc arr[T](vals: openArray[T]): Array = newPrimitiveArray[T](@vals).toArray

suite "Fixed payload null writes":
  ltest "null into every width writes zeros and reads back null":
    for dt in [dataType(dtInt8), dataType(dtInt16), dataType(dtInt32),
               dataType(dtInt64), dataType(dtUInt8), dataType(dtUInt16),
               dataType(dtUInt32), dataType(dtUInt64), dataType(dtFloat16),
               dataType(dtFloat32), dataType(dtFloat64), dataType(dtBool),
               parseFormat("d:9,2,32"), parseFormat("d:18,2,64"),
               parseFormat("d:38,2"), parseFormat("d:76,2,256"),
               parseFormat("w:2"), dataType(dtIntervalDaysTime),
               dataType(dtIntervalMonthDayNanoseconds)]:
      let a = fromValues(newEmptyArray(dt), [nullValue()])
      check a.isNull(0)
      check a.nullCount == 1
      check valueAt(a, 0).kind == dtNull

suite "Fixed-size binary widths":
  ltest "every width copies the exact byte count":
    for w in [1, 2, 4, 8, 16, 32]:
      let payload = newSeq[byte](w)
      let a = fromValues(newEmptyArray(parseFormat("w:" & $w)),
                         [toValue(payload)])
      check a[0].bytesVal.len == w
      check valueAt(a, 0).bytesVal.len == w

suite "Small-offset (int32) list operations":
  ltest "list delete with int32 offsets shifts the offsets":
    var child = arr([1'i32, 2, 3, 4, 5, 6])
    var l = newListArray(child, [0, 2, 4, 6]).toArray
    l.deleteRange(1, 1)
    check l.len == 2
    check $l == "[[1, 2], [5, 6]]"
    check l.children[0].len == 4

  ltest "list view delete with int32 offsets":
    var child = arr([1'i32, 2, 3])
    var lv = newListViewArray(child, [0, 1, 2], [1, 1, 1]).toArray
    lv.deleteRange(1, 1)
    check lv.len == 2
    check $lv == "[[1], [3]]"

  ltest "list insert of a null source into a non-null destination":
    var child = arr([1'i32, 2])
    var dst = newListArray(child, [0, 1, 2]).toArray
    var src = newListArray(child, [0, 1], [false]).toArray
    dst.insertRange(1, src, 0, 1)
    check dst.isNull(1)
    check dst.nullCount == 1

suite "View mutation with long values":
  ltest "out-of-line insert and delete":
    var a = newStringViewArray(@["a long value over twelve bytes here"]).toArray
    var b = newStringViewArray(@["another long value exceeding twelve bytes"])
    a.insertRange(1, b.toArray, 0, 1)
    check a.len == 2
    check a[1].bytesVal.len > 12
    a.deleteRange(1, 1)
    check a.len == 1
    check a[0].bytesVal.len > 12

  ltest "fromValues with a null and a long value":
    var tmpl = newEmptyArray(dataType(dtStringView))
    let v = fromValues(tmpl, [nullValue(),
                               toValue("a long value over twelve bytes")])
    check v.isNull(0)
    check v[1].bytesVal.len > 12

  ltest "binary view insert and delete":
    var a = newBinaryViewArray(@[@[byte 1]]).toArray
    var b = newBinaryViewArray(@[@[byte 2], @[byte 3]])
    a.insertRange(1, b.toArray, 0, 2)
    check a.len == 3
    a.deleteRange(1, 2)
    check a.len == 1

suite "Dictionary compaction edge cases":
  ltest "compaction of an array with a null key keeps nulls":
    var a = newDictionaryArray[int16]([some(0'i16), none(int16), some(1'i16)],
      newStringArray(@["a", "b"]).toArray).toArray
    a.deleteRange(2, 1)
    check a.len == 2
    check a.isNull(1)
    check a.dictionary.len == 1

  ltest "inserting a value already in the dictionary does not grow it":
    var a = newDictionaryArray[int16]([0'i16],
      newStringArray(@["a", "b"]).toArray).toArray
    var b = newDictionaryArray[int16]([1'i16],
      newStringArray(@["a", "b"]).toArray).toArray
    a.insertRange(1, b, 0, 1)
    check a.len == 2
    check a.dictionary.len == 2
    check $a == "[a, b]"

suite "Validator size checks":
  ltest "too-small buffers for each width":
    expect ValueError:
      discard newArrayFromBuffers(dataType(dtInt16), 2,
                                  @[newBuffer(0), newBuffer(3)])
    expect ValueError:
      discard newArrayFromBuffers(dataType(dtInt32), 2,
                                  @[newBuffer(0), newBuffer(7)])
    expect ValueError:
      discard newArrayFromBuffers(dataType(dtInt64), 2,
                                  @[newBuffer(0), newBuffer(15)])
    expect ValueError:
      discard newArrayFromBuffers(parseFormat("d:38,2"), 2,
                                  @[newBuffer(0), newBuffer(31)])
    expect ValueError:
      discard newArrayFromBuffers(parseFormat("w:4"), 2,
                                  @[newBuffer(0), newBuffer(7)])

  ltest "map requires a struct child with two fields":
    var keys = newStringArray(@["k"]).toArray
    var vals = arr([1'i32])
    var entries = newArrayFromBuffers(dataType(dtStruct), 1, @[newBuffer(0)],
                                      @[keys, vals])
    let m = newArrayFromBuffers(dataType(dtMap), 1,
                                @[newBuffer(0), toBuffer([0'i32, 1'i32])],
                                @[entries])
    check m.children[0].children.len == 2

suite "Extension metadata replacement":
  ltest "setExtension replaces both keys without duplicating":
    var a = arr([1'i32])
    a.setExtension("one", "m1")
    a.setExtension("two", "m2")
    check a.metadata.len == 2
    check a.extensionName == "two"
    var names = 0
    for (k, v) in a.metadata:
      if k == "ARROW:extension:name":
        inc names
    check names == 1

suite "Empty nested arrays name their children":
  ltest "list, map and run-end children get canonical names":
    let l = newEmptyArray(dataType(dtList))
    check l.children[0].name == "item"
    let m = newEmptyArray(dataType(dtMap))
    check m.children[0].name == "entries"
    check m.children[0].children[0].name == "key"
    check m.children[0].children[1].name == "value"
    let r = newEmptyArray(dataType(dtRunEndEncoded))
    check r.children[0].name == "run_ends"
    check r.children[1].name == "values"
