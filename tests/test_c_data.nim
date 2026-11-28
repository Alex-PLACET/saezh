## Arrow C Data Interface round trips for every layout, zero-copy export,
## foreign lifetime and error handling.

import std/[unittest, options, strutils, typedthreads]
import saezh
import ./helpers
import ./foreign

proc releaseIfNeeded(a: var ArrowArray) =
  if a.release != nil:
    a.release(addr a)

proc releaseIfNeeded(s: var ArrowSchema) =
  if s.release != nil:
    s.release(addr s)

suite "C data export/import round trip":
  ltest "primitive int32":
    var a = newPrimitiveArray[int32]([1'i32, 2, 3], name = "col",
                                     metadata = [("k", "v")])
    var ex = exportArrow(a.toArray)
    check $ex.schema.format == "i"
    check $ex.schema.name == "col"
    check ex.schema.nChildren == 0
    check ex.array.length == 3
    check ex.array.nBuffers == 2
    check ex.array.buffers[0] == nil
    let imported = importArrow(ex.array, ex.schema)
    check imported == a.toArray
    check imported.name == "col"
    check imported.metadata == @[("k", "v")]
    check ex.array.release == nil
    check ex.schema.release == nil

  ltest "nullability flag is ORed on export":
    var withNulls = newPrimitiveArray[int32]([some(1'i32), none(int32)])
    var ex = exportArrow(withNulls.toArray)
    check afNullable in toFlagSet(ex.schema.flags)
    var ex2 = exportArrow(newPrimitiveArray[int32]([1'i32], nullable = false).toArray)
    check afNullable notin toFlagSet(ex2.schema.flags)
    check ex.array.release != nil
    check ex.schema.release != nil
    releaseIfNeeded(ex.array)
    releaseIfNeeded(ex.schema)
    releaseIfNeeded(ex2.array)
    releaseIfNeeded(ex2.schema)

  ltest "every primitive kind round trips":
    block:
      var a = newPrimitiveArray[bool]([true, false])
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "b"
      check importArrow(ex.array, ex.schema) == a.toArray
    block:
      var a = newPrimitiveArray[uint64]([1'u64, 2])
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "L"
      check importArrow(ex.array, ex.schema) == a.toArray
    block:
      var a = newPrimitiveArray[float64]([1.5'f64, -2.5])
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "g"
      check importArrow(ex.array, ex.schema) == a.toArray
    block:
      var a = newPrimitiveArray[Float16]([toFloat16(1.5'f32), toFloat16(-2.0'f32)])
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "e"
      check importArrow(ex.array, ex.schema) == a.toArray
    block:
      var a = newPrimitiveArray[TimestampMilliseconds]([TimestampMilliseconds(1500)])
      a.timezone = "UTC"
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "tsm:UTC"
      let imported = importArrow(ex.array, ex.schema)
      check imported == a.toArray
      check imported.dataType.timezone == "UTC"
    block:
      var a = newPrimitiveArray[DaysTimeInterval]([DaysTimeInterval(days: 1, milliseconds: 2)])
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "tiD"
      check importArrow(ex.array, ex.schema) == a.toArray

  ltest "null array":
    var a = newNullArray(3)
    var ex = exportArrow(a.toArray)
    check $ex.schema.format == "n"
    check ex.array.nBuffers == 0
    check importArrow(ex.array, ex.schema) == a.toArray

  ltest "strings and binaries":
    block:
      var a = newStringArray(@["a", "", "ccc"])
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "u"
      check ex.array.nBuffers == 3
      check importArrow(ex.array, ex.schema) == a.toArray
    block:
      var a = newLargeStringArray(@["a", "bb"])
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "U"
      check importArrow(ex.array, ex.schema) == a.toArray
    block:
      var a = newBinaryArray(@[@[byte 1, 2], @[]])
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "z"
      check importArrow(ex.array, ex.schema) == a.toArray
    block:
      var a = newLargeBinaryArray(@[@[byte 3]])
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "Z"
      check importArrow(ex.array, ex.schema) == a.toArray

  ltest "views with long values":
    var a = newStringViewArray(@["short", "a very long string value here", ""])
    var ex = exportArrow(a.toArray)
    check $ex.schema.format == "vu"
    check ex.array.nBuffers == 4
    # last buffer holds int64 sizes of the data buffers
    let sizes = cast[ptr UncheckedArray[int64]](ex.array.buffers[3])
    check sizes[0] == int64("a very long string value here".len)
    let imported = importArrow(ex.array, ex.schema)
    check imported == a.toArray

  ltest "fixed-size binary":
    var a = newFixedSizeBinaryArray(@[@[byte 1, 2], @[byte 3, 4]], 2)
    var ex = exportArrow(a.toArray)
    check $ex.schema.format == "w:2"
    check importArrow(ex.array, ex.schema) == a.toArray

  ltest "decimals":
    block:
      var a = newDecimalArray[int32]([123'i32], 9, 2)
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "d:9,2,32"
      check importArrow(ex.array, ex.schema) == a.toArray
    block:
      var a = newDecimalArray[Int128]([toInt128(123)], 38, 2)
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "d:38,2"
      check importArrow(ex.array, ex.schema) == a.toArray
    block:
      var a = newDecimalArray[Int256]([toInt256(5)], 76, 3)
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "d:76,3,256"
      check importArrow(ex.array, ex.schema) == a.toArray

  ltest "list kinds":
    block:
      var child = newPrimitiveArray[int16]([1'i16, 2, 3]).toArray
      var a = newListArray(child, [0, 2, 3])
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "+l"
      check ex.array.nChildren == 1
      check importArrow(ex.array, ex.schema) == a.toArray
    block:
      var child = newPrimitiveArray[int16]([1'i16, 2]).toArray
      var a = newLargeListArray(child, [0, 1, 2])
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "+L"
      check importArrow(ex.array, ex.schema) == a.toArray
    block:
      var child = newPrimitiveArray[int16]([1'i16, 2, 3]).toArray
      var a = newListViewArray(child, [0, 1], [2, 1])
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "+vl"
      check importArrow(ex.array, ex.schema) == a.toArray
    block:
      var child = newPrimitiveArray[int16]([1'i16, 2]).toArray
      var a = newFixedSizeListArray(child, 2)
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "+w:2"
      check importArrow(ex.array, ex.schema) == a.toArray

  ltest "struct and map":
    block:
      var f1 = newPrimitiveArray[int32]([1'i32, 2]).toArray
      f1.name = "a"
      var f2 = newStringArray(@["x", "y"]).toArray
      f2.name = "b"
      var a = newStructArray(@[f1, f2])
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "+s"
      check ex.schema.nChildren == 2
      check $ex.schema.children[0].name == "a"
      let imported = importArrow(ex.array, ex.schema)
      check imported == a.toArray
      check imported.children[0].name == "a"
    block:
      var a = newMapArray(newStringArray(@["k"]).toArray,
                          newPrimitiveArray[int32]([1'i32]).toArray,
                          [0, 1], keysSorted = true)
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "+m"
      check ex.schema.children[0].nChildren == 2
      check $ex.schema.children[0].children[1].name == "value"
      let imported = importArrow(ex.array, ex.schema)
      check imported == a.toArray
      check afMapKeysSorted in imported.flags

  ltest "unions":
    block:
      var c1 = newPrimitiveArray[int32]([1'i32, 2]).toArray
      var c2 = newStringArray(@["a", "b"]).toArray
      var a = newSparseUnionArray(@[c1, c2], [int8 5, 7], [int8 5, 7])
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "+us:5,7"
      let imported = importArrow(ex.array, ex.schema)
      check imported == a.toArray
      check imported.dataType.typeIds == @[int8 5, 7]
    block:
      var c1 = newPrimitiveArray[int32]([1'i32, 2]).toArray
      var c2 = newStringArray(@["a", "b"]).toArray
      var a = newDenseUnionArray(@[c1, c2], [int8 0, 1], [int32 0, 1])
      var ex = exportArrow(a.toArray)
      check $ex.schema.format == "+ud:0,1"
      check importArrow(ex.array, ex.schema) == a.toArray

  ltest "dictionary":
    var a = newDictionaryArray[int32]([0'i32, 1, 0],
                                      newStringArray(@["x", "y"]).toArray)
    var ex = exportArrow(a.toArray)
    check $ex.schema.format == "i"
    check ex.schema.dictionary != nil
    check $ex.schema.dictionary.format == "u"
    let imported = importArrow(ex.array, ex.schema)
    check imported == a.toArray
    check imported.isDictionary
    check imported.dictionary.len == 2

  ltest "run-end encoded":
    var re = newRunEndEncodedArray(
      newPrimitiveArray[int16]([int16 2, 4]).toArray,
      newPrimitiveArray[int32]([7'i32, 8]).toArray)
    var ex = exportArrow(re.toArray)
    check $ex.schema.format == "+r"
    check ex.array.nBuffers == 0
    check ex.array.nChildren == 2
    let imported = importArrow(ex.array, ex.schema)
    check imported == re.toArray

  ltest "nested list of struct":
    var f1 = newPrimitiveArray[int32]([1'i32, 2]).toArray
    f1.name = "i"
    var f2 = newStringArray(@["a", "b"]).toArray
    f2.name = "s"
    var st = newStructArray(@[f1, f2]).toArray
    var a = newListArray(st, [0, 1, 2])
    var ex = exportArrow(a.toArray)
    let imported = importArrow(ex.array, ex.schema)
    check imported == a.toArray
    check imported.children[0].children.len == 2

  ltest "sliced array keeps offset":
    var a = newPrimitiveArray[int32]([1'i32, 2, 3, 4])
    var sliced = a[1 .. 2]
    var ex = exportArrow(sliced.toArray)
    check ex.array.offset == 1
    check ex.array.length == 2
    let imported = importArrow(ex.array, ex.schema)
    check $imported == "[2, 3]"

suite "C data import from foreign producers":
  ltest "offset and computed null count":
    foreignArrayReleases = 0
    foreignSchemaReleases = 0
    var arr = makeForeignInt32([1'i32, 2, 3], [1], offset = 1)
    var sch = makeSchema("i")
    let imported = importArrow(arr, sch)
    check imported.len == 3
    check imported.offset == 1
    check imported.nullCount == 1
    check $imported == "[1, null, 3]"
    check foreignArrayReleases == 0
    check foreignSchemaReleases == 1

  ltest "foreign memory stays alive until the last reference dies":
    foreignArrayReleases = 0
    var arr = makeForeignInt32([1'i32, 2])
    var sch = makeSchema("i")
    block:
      let imported = importArrow(arr, sch)
      check imported.len == 2
      let copy = imported
      check copy == imported
      check foreignArrayReleases == 0
      discard copy
    check foreignArrayReleases == 1

  ltest "copy is owned and outlives the import":
    foreignArrayReleases = 0
    var arr = makeForeignInt32([7'i32, 8])
    var sch = makeSchema("i")
    let imported = importArrow(arr, sch)
    var copy = imported
    check copy.buffers[1].kind == bkOwned
    check foreignArrayReleases == 0
    discard imported
    check $copy == "[7, 8]"

  ltest "mutation COW leaves foreign bytes unchanged":
    var arr = makeForeignInt32([1'i32, 2])
    # Keep an independent snapshot of the producer's bytes.
    let origData = cast[ptr UncheckedArray[int32]](arr.buffers[1])
    let snapshot = origData[0]
    var sch = makeSchema("i")
    var imported = importArrow(arr, sch)
    imported[0] = toValue(99'i32)
    check imported[0] == toValue(99'i32)
    check imported.buffers[1].kind == bkOwned
    check snapshot == 1'i32

  ltest "importArrowView never releases and COWs":
    foreignArrayReleases = 0
    foreignSchemaReleases = 0
    var arr = makeForeignInt32([5'i32, 6])
    var sch = makeSchema("i")
    var imported = importArrowView(addr arr, addr sch)
    check imported.len == 2
    check imported.buffers[1].kind == bkBorrowed
    check foreignArrayReleases == 0
    check foreignSchemaReleases == 0
    imported[0] = toValue(1'i32)
    check imported.buffers[1].kind == bkOwned

  ltest "importArrowArray leaves the schema alive":
    foreignSchemaReleases = 0
    var arr = makeForeignInt32([1'i32])
    var sch = makeSchema("i")
    let imported = importArrowArray(arr, sch)
    check imported.len == 1
    check foreignSchemaReleases == 0
    check sch.release != nil
    releaseIfNeeded(sch)
    check foreignSchemaReleases == 1

  ltest "importArrowSchema gives a same-type template":
    var a = newPrimitiveArray[int32]([1'i32, 2], name = "x",
                                     metadata = [("m", "n")])
    var sch = exportArrowSchema(a.toArray)
    let tmpl = importArrowSchema(sch)
    check sameType(tmpl, a.toArray)
    check tmpl.name == "x"
    check tmpl.metadata == @[("m", "n")]
    check sch.release == nil

  ltest "invalid inputs raise":
    block:
      var arr: ArrowArray
      var sch = makeSchema("i")
      expect ValueError:
        discard importArrow(arr, sch)
      releaseIfNeeded(sch)
    block:
      var arr = makeForeignInt32([1'i32])
      arr.nBuffers = 5
      var sch = makeSchema("i")
      expect ValueError:
        discard importArrow(arr, sch)
      check arr.release == nil
      check sch.release == nil
    block:
      var arr = makeForeignInt32([1'i32])
      arr.nChildren = 1
      var sch = makeSchema("i")
      expect ValueError:
        discard importArrow(arr, sch)
    block:
      var arr = makeForeignInt32([1'i32])
      var sch = makeSchema("x")
      expect ValueError:
        discard importArrow(arr, sch)
      check arr.release == nil
    block:
      var arr = makeForeignInt32([1'i32])
      var sch = makeSchema("i", flags = 8)
      expect ValueError:
        discard importArrow(arr, sch)
      # The array was consumed and released by the failing import.
      check arr.release == nil
    block:
      var arr = makeForeignInt32([1'i32])
      var sch = makeSchema("i")
      # Free the producer's real table before replacing the data pointer; the
      # import must fail and leave the structs released.
      arr.buffers[1] = nil
      expect ValueError:
        discard importArrow(arr, sch)
    block:
      var arr = makeForeignInt32([1'i32], [0])
      var sch = makeSchema("i")
      arr.buffers[0] = nil
      expect ValueError:
        discard importArrow(arr, sch)

  ltest "release frees exported memory and returns bytesAllocated":
    let before = bytesAllocated()
    block:
      var ex = exportArrow(newPrimitiveArray[int32]([1'i32, 2, 3]).toArray)
      check bytesAllocated() > before
      releaseIfNeeded(ex.array)
      check ex.array.release == nil
      releaseIfNeeded(ex.schema)
      check ex.schema.release == nil
    check bytesAllocated() == before

  ltest "release on another thread":
    var ex = exportArrow(newPrimitiveArray[int32]([1'i32, 2, 3]).toArray)
    type Work = object
      arr: ptr ArrowArray
    var arrCopy = ex.array
    let p = allocShared(sizeof(ArrowArray))
    copyMem(p, addr arrCopy, sizeof(ArrowArray))
    var thr: Thread[pointer]
    proc run(arg: pointer) {.thread.} =
      let a = cast[ptr ArrowArray](arg)
      if a.release != nil:
        a.release(a)
    createThread(thr, run, p)
    joinThread(thr)
    check cast[ptr ArrowArray](p).release == nil
    deallocShared(p)
    releaseIfNeeded(ex.schema)
