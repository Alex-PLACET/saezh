## Exercises every C Data Interface export/import branch: zero-buffer kinds,
## views, dictionaries, sliced arrays and the error paths.
import std/[unittest, options]
import saezh
import ./helpers

suite "Export branches by layout":
  ltest "null array has no buffers":
    var ex = exportArrow(newNullArray(3).toArray)
    check ex.array.nBuffers == 0
    check ex.array.buffers == nil
    let back = importArrow(ex.array, ex.schema)
    check back.len == 3
    check back.nullCount == 3

  ltest "run-end encoded has no buffers but two children":
    let re = runEndEncode(newPrimitiveArray[int32]([1'i32, 1, 2]).toArray, int16)
    var ex = exportArrow(re.toArray)
    check ex.array.nBuffers == 0
    check ex.array.nChildren == 2
    check $ex.schema.children[1].name == "values"
    let back = importArrow(ex.array, ex.schema)
    check $back == "[1, 1, 2]"

  ltest "views export a sizes buffer":
    let v = newStringViewArray(@["short", "a long value over twelve bytes"])
    var ex = exportArrow(v.toArray)
    check ex.array.nBuffers == 4
    let sizes = cast[ptr UncheckedArray[int64]](ex.array.buffers[3])
    check sizes[0] == int64("a long value over twelve bytes".len)
    let back = importArrow(ex.array, ex.schema)
    check back == v.toArray

  ltest "binary view with no long values":
    let v = newBinaryViewArray(@[@[byte 1], @[byte 2]])
    var ex = exportArrow(v.toArray)
    # validity + views + one data buffer + the synthesized sizes buffer
    check ex.array.nBuffers == 4
    let back = importArrow(ex.array, ex.schema)
    check back == v.toArray

  ltest "views import NULL sizes when there are no data buffers":
    let v = newBinaryViewArray(@[@[byte 1], @[byte 2]])
    var ex = exportArrow(v.toArray)
    # Arrow C++ shape: validity, views, NULL sizes.
    ex.array.buffers[2] = nil
    ex.array.nBuffers = 3
    check importArrow(ex.array, ex.schema) == v.toArray

  ltest "dictionary array exports a dictionary schema and array":
    var d = newDictionaryArray[int16]([0'i16, 1'i16],
                                      newStringArray(@["x", "y"]).toArray)
    var ex = exportArrow(d.toArray)
    check ex.schema.dictionary != nil
    check ex.array.dictionary != nil
    let back = importArrow(ex.array, ex.schema)
    check $back == "[x, y]"
    check back.isDictionary

  ltest "ordered dictionary keeps the flag":
    var d = newDictionaryArray[int16]([0'i16],
                                      newStringArray(@["x"]).toArray,
                                      ordered = true)
    var ex = exportArrow(d.toArray)
    check afDictionaryOrdered in toFlagSet(ex.schema.flags)
    let back = importArrow(ex.array, ex.schema)
    check afDictionaryOrdered in back.flags

  ltest "empty name stays an empty string":
    var a = newPrimitiveArray[int32]([1'i32])
    var ex = exportArrow(a.toArray)
    check ex.schema.name != nil
    check $ex.schema.name == ""
    let back = importArrow(ex.array, ex.schema)
    check back.name == ""

  ltest "metadata is exported only when present":
    var plain = newPrimitiveArray[int32]([1'i32])
    var ex = exportArrow(plain.toArray)
    check ex.schema.metadata == nil
    let back = importArrow(ex.array, ex.schema)
    check back.metadata.len == 0
    var withMeta = newPrimitiveArray[int32]([1'i32], metadata = [("k", "v")])
    var ex2 = exportArrow(withMeta.toArray)
    check ex2.schema.metadata != nil
    let back2 = importArrow(ex2.array, ex2.schema)
    check back2.metadata == @[("k", "v")]

  ltest "sliced arrays keep their offset and nullCount":
    var a = newPrimitiveArray[int32]([some(1'i32), none(int32), some(3'i32),
                                      some(4'i32)])
    var s = a[1 .. 2]
    var ex = exportArrow(s.toArray)
    check ex.array.offset == 1
    check ex.array.length == 2
    let back = importArrow(ex.array, ex.schema)
    check back.nullCount == 1
    check $back == "[null, 3]"

  ltest "all-valid arrays export a nil validity pointer":
    var a = newPrimitiveArray[int32]([1'i32, 2])
    var ex = exportArrow(a.toArray)
    check ex.array.buffers[0] == nil
    check ex.array.nullCount == 0
    releaseIfNeeded(ex.array)
    releaseIfNeeded(ex.schema)

  ltest "null slots force the nullable flag on export":
    var a = newPrimitiveArray[int32]([some(1'i32), none(int32)])
    var ex = exportArrow(a.toArray)
    check afNullable in toFlagSet(ex.schema.flags)
    releaseIfNeeded(ex.array)
    releaseIfNeeded(ex.schema)

suite "Import error paths":
  ltest "released structs are rejected":
    var arr: ArrowArray
    var sch: ArrowSchema
    expect ValueError:
      discard importArrow(arr, sch)

  ltest "unknown format raises":
    var ex = exportArrow(newPrimitiveArray[int32]([1'i32]).toArray)
    # corrupt the format to an unknown code
    cast[ptr UncheckedArray[char]](ex.schema.format)[0] = 'Q'
    expect ValueError:
      discard importArrow(ex.array, ex.schema)

  ltest "flag bits outside the known set raise":
    var ex = exportArrow(newPrimitiveArray[int32]([1'i32]).toArray)
    ex.schema.flags = 8
    expect ValueError:
      discard importArrow(ex.array, ex.schema)

  ltest "mismatched child counts raise":
    # Give the array one child but the schema none: the import must reject the
    # pair and release both, with the child table still walkable.
    var f = newPrimitiveArray[int32]([1'i32]).toArray
    f.name = "a"
    var s = newStructArray(@[f]).toArray
    var ex = exportArrow(s)
    var schOnly = exportArrowSchema(s)
    let savedChildren = schOnly.nChildren
    schOnly.nChildren = 0
    expect ValueError:
      discard importArrowArray(ex.array, schOnly)
    schOnly.nChildren = savedChildren
    releaseIfNeeded(schOnly)

  ltest "nil validity with nulls raises":
    var ex = exportArrow(
      newPrimitiveArray[int32]([some(1'i32), none(int32)]).toArray)
    ex.array.buffers[0] = nil
    expect ValueError:
      discard importArrowArray(ex.array, ex.schema)

  ltest "nil required payload buffer raises":
    var ex = exportArrow(newPrimitiveArray[int32]([1'i32, 2]).toArray)
    ex.array.buffers[1] = nil
    expect ValueError:
      discard importArrowArray(ex.array, ex.schema)

  ltest "view with a nil views buffer raises":
    let v = newStringViewArray(@["abc"])
    var ex = exportArrow(v.toArray)
    ex.array.buffers[1] = nil
    expect ValueError:
      discard importArrowArray(ex.array, ex.schema)

  ltest "importArrowArray leaves the schema alone":
    var a = newPrimitiveArray[int32]([1'i32])
    var ex = exportArrow(a.toArray)
    let back = importArrowArray(ex.array, ex.schema)
    check back.len == 1
    check ex.schema.release != nil
