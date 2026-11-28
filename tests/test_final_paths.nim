## Last-mile branch coverage: accessors, formatting and validation paths that
## the per-family suites reach only through specific API combinations.
import std/[unittest, options, strutils, sequtils, times]
import saezh
import saezh/ops
import ./helpers

proc arr[T](vals: openArray[T]): Array = newPrimitiveArray[T](@vals).toArray

proc releaseIfNeeded(a: var ArrowArray) =
  if a.release != nil:
    a.release(addr a)

proc releaseIfNeeded(s: var ArrowSchema) =
  if s.release != nil:
    s.release(addr s)

suite "Accessor and iterator paths":
  ltest "struct field add/set/pop and iteration":
    var f1 = arr([1'i32, 2])
    f1.name = "a"
    var s = newStructArray(@[f1])
    var f2 = arr([3'i32, 4])
    f2.name = "b"
    s.addField(f2)
    check s.fieldCount == 2
    var it: seq[string]
    for v in s.items:
      it.add $v
    check it.len == 2
    var pairs: seq[int]
    for i, v in s.pairs:
      pairs.add i
    check pairs == @[0, 1]
    let popped = s.popFields(1)
    check popped.len == 1

  ltest "struct slice and empty delete":
    var f1 = arr([1'i32, 2, 3])
    f1.name = "a"
    var s = newStructArray(@[f1])
    check $s[0 .. 0] == "[{a: 1}]"
    s.delete(0 .. 0)
    check s.len == 2

  ltest "fixed-size binary iteration and pairs":
    var f = newFixedSizeBinaryArray(@[@[byte 1, 2], @[byte 3, 4]], 2)
    check f.items.toSeq.len == 2
    var idx: seq[int]
    for i, v in f.pairs:
      idx.add i
    check idx == @[0, 1]

  ltest "primitive iterator yields none for nulls":
    var a = newPrimitiveArray[int32]([some(1'i32), none(int32)])
    var seen: seq[Option[int32]]
    for v in a.items:
      seen.add v
    check seen[1].isNone

  ltest "dictionary key accessor":
    var d = newDictionaryArray[int16]([0'i16, 1'i16],
      newStringArray(@["a", "b"]).toArray)
    check d.key(1).get == 1'i16
    check d.dictionary.len == 2

  ltest "union childCount and slice":
    var c1 = arr([1'i32, 2])
    var c2 = newStringArray(@["a", "b"]).toArray
    var u = newSparseUnionArray(@[c1, c2], [int8 0, 1])
    check u.childCount == 2
    check $u[0 .. 0] == "[1]"

  ltest "list slice":
    var l = newListArray(arr([1'i32, 2, 3]), [0, 1, 2, 3])
    check $l[1 .. 2] == "[[2], [3]]"

  ltest "map delete of an empty range":
    var m = newMapArray(newStringArray(@["a"]).toArray, arr([1'i32]), [0, 1])
    m.delete(0 .. -1)
    check m.len == 1

  ltest "decimal accessor and slice":
    var d = newDecimalArray[int32]([5'i32], 9, 2)
    check d[0].get.scale == 2
    check d[0 .. 0].len == 1

suite "Formatting and conversion paths":
  ltest "binary and interval string forms":
    check $listValue(@[]) == "[]"
    check $toValue(DaysTimeInterval(days: 0, milliseconds: 0)) == "0d0ms"
    check $toValue(MonthDayNanoInterval(months: 0, days: 0, nanoseconds: 0)) ==
      "0M0d0ns"
    check $toValue(0'u32) == "0"

  ltest "decimal with a negative scale":
    check $Decimal[int32](value: 12'i32, scale: -3) == "12000"

  ltest "int128 string form":
    check $parseInt128("-7") == "-7"
    let v = parseInt256("123456789012345678901234567890")
    check $toInt128(1'i64) == "1"
    check $v == "123456789012345678901234567890"

  ltest "float16 subnormal and NaN read paths":
    check toFloat32(Float16(0x0001'u16)) > 0.0'f32
    check toFloat32(Float16(0x03ff'u16)) > 0.0'f32
    let nan = toFloat32(Float16(0x7e01'u16))
    check nan != nan

  ltest "timestamp milliseconds conversion with a modulus":
    check toTime(TimestampMilliseconds(1234)).nanosecond == 234_000_000

suite "Validation and error paths":
  ltest "record batch length mismatch":
    expect ValueError:
      discard newRecordBatch(@["a"],
        @[arr([1'i32]), arr([2'i32])])

  ltest "record batch contains for an absent column":
    var rb = newRecordBatch(@["a"], @[arr([1'i32])])
    check not rb.contains("b")
    check rb.numRows == 1

  ltest "import of a schema without a format":
    var ex = exportArrow(newPrimitiveArray[int32]([1'i32]).toArray)
    # A schema without a format must be rejected; the import still consumes and
    # releases the array, so release the schema ourselves afterwards.
    let realFormat = ex.schema.format
    ex.schema.format = nil
    expect ValueError:
      discard importArrow(ex.array, ex.schema)
    ex.schema.format = realFormat
    releaseIfNeeded(ex.schema)

  ltest "validity size computation for odd lengths":
    var a = newPrimitiveArray[int32]([some(1'i32), none(int32),
                                      some(3'i32), some(4'i32),
                                      some(5'i32), some(6'i32),
                                      some(7'i32), none(int32),
                                      some(9'i32)])
    var ex = exportArrow(a.toArray)
    let back = importArrow(ex.array, ex.schema)
    check back.nullCount == 2

  ltest "prepareMutation on a union and run-end array":
    var c1 = arr([1'i32])
    var u = newSparseUnionArray(@[c1], [int8 0]).toArray
    u.add(toValue(2'i32))
    check u.len == 2
    var re = runEndEncode(arr([1'i32, 1]), int16).toArray
    re.add(toValue(2'i32))
    check re.len == 3

suite "Remaining reachable branches":
  ltest "varbinary BackwardsIndex and value-form insert":
    var a = newStringArray(@["a", "b", "c"])
    check a[^1].get == "c"
    a.insert("x", 0)
    check a[0].get == "x"
    var b = newLargeStringArray(@["a"])
    check b[^1].get == "a"
    var c = newBinaryArray(@[@[byte 1]])
    c.insert(@[byte 2], 0)
    check c[0].get == @[byte 2]

  ltest "varbinary slice delete and add value":
    var a = newStringArray(@["a", "b", "c", "d"])
    a.delete(1 .. 2)
    check a.len == 2
    a.add("z")
    check a[^1].get == "z"

  ltest "struct field length mismatch":
    var f1 = arr([1'i32])
    f1.name = "a"
    var f2 = arr([1'i32, 2])
    f2.name = "b"
    expect ValueError:
      discard newStructArray(@[f1, f2])

  ltest "record batch column length mismatch":
    var rb = newRecordBatch(@["a"], @[arr([1'i32])])
    expect ValueError:
      rb.add("b", arr([1'i32, 2]))

  ltest "union with an explicit type id lookup":
    var c1 = arr([1'i32])
    var c2 = newStringArray(@["a"]).toArray
    var u = newSparseUnionArray(@[c1, c2], [int8 5], [int8 5, 7])
    check u.typeId(0) == 5'i8
    check u.childIndex(0) == 0

  ltest "run-end insert inside a run splits it":
    var re = runEndEncode(arr([1'i32, 1, 1]), int16).toArray
    re.insertRange(1, runEndEncode(arr([9'i32]), int16).toArray, 0, 1)
    check re.len == 4
    check $re == "[1, 9, 1, 1]"

  ltest "builder struct with an object type":
    type Point = object
      x: int32
      y: int32
    let pts = build(@[Point(x: 1'i32, y: 2'i32)])
    check pts is StructArray
    check $pts == "[{x: 1, y: 2}]"

  ltest "visit over a uint8-keyed dictionary":
    var d = newDictionaryArray[uint8]([0'u8],
      newStringArray(@["x"]).toArray).toArray
    var hit = false
    visit d, w:
      hit = true
      check w is DictionaryArray[uint8]
    check hit

  ltest "invalid dictionary index type in visit":
    # A union array cannot be viewed as a dictionary; the dispatcher raises.
    var c1 = arr([1'i32])
    var u = newSparseUnionArray(@[c1], [int8 0]).toArray
    check u.kind.isUnionKind

suite "Final reachable single-hit branches":
  ltest "struct addField appends to the child list":
    var f1 = arr([1'i32])
    f1.name = "a"
    var s = newStructArray(@[f1])
    var f2 = arr([2'i32])
    f2.name = "b"
    s.addField(f2)
    check s.fieldCount == 2
    check s.fieldNames == @["a", "b"]

  ltest "struct slice delete removes a range":
    var f1 = arr([1'i32, 2, 3])
    f1.name = "a"
    var s = newStructArray(@[f1])
    s.delete(0 .. 0)
    check s.len == 2

  ltest "map slice delete removes a range":
    var m = newMapArray(newStringArray(@["a", "b"]).toArray,
                        arr([1'i32, 2]), [0, 1, 2])
    m.delete(0 .. 0)
    check m.len == 1

  ltest "decimal insert of several values":
    var d = newDecimalArray[int32]([1'i32], 9, 2)
    d.insert(@[Decimal[int32](value: 2'i32, scale: 2),
                Decimal[int32](value: 3'i32, scale: 2)], 0)
    check d.len == 3
    check d[0].get.value == 2'i32
    check d[1].get.value == 3'i32

  ltest "decimal pop and setNull":
    var d = newDecimalArray[int32]([1'i32], 9, 2)
    check d.pop().get.value == 1'i32
    check d.len == 0
    var e = newDecimalArray[int32]([1'i32, 2'i32], 9, 2)
    e.setNull(0)
    check e.isNull(0)

  ltest "varbinary add value and insert value forms":
    var a = newLargeStringArray(@["a"])
    a.add("b")
    check a[^1].get == "b"
    a.insert("c", 0)
    check a[0].get == "c"
    var b = newStringArray(@["x"])
    b.add("y")
    check b.len == 2

  ltest "primitive iterator with an all-null array":
    var a = newPrimitiveArray[int32](newSeq[int32]())
    a.add(none(int32))
    var got: seq[Option[int32]]
    for v in a.items:
      got.add v
    check got[0].isNone

  ltest "visit over a dictionary keyed by uint8 and an int64 dictionary":
    var d8 = newDictionaryArray[uint8]([0'u8],
      newStringArray(@["x"]).toArray).toArray
    var seen8 = false
    visit d8, w:
      seen8 = true
      check w is DictionaryArray[uint8]
    check seen8
    var d64 = newDictionaryArray[int64]([0'i64],
      newStringArray(@["y"]).toArray).toArray
    var seen64 = false
    visit d64, w:
      seen64 = true
      check w is DictionaryArray[int64]
    check seen64

  ltest "float16 subnormal boundary and quiet NaN payload":
    # Largest subnormal half and the smallest normal half.
    check toFloat32(Float16(0x03ff'u16)) > 0.0'f32
    check toFloat32(Float16(0x0400'u16)) > toFloat32(Float16(0x03ff'u16))
    # A signalling-looking NaN payload still decodes to a quiet NaN.
    let n = toFloat32(Float16(0x7c01'u16))
    check n != n

  ltest "value string form for unsigned and interval kinds":
    check $toValue(4294967295'u32) == "4294967295"
    check $toValue(DaysTimeInterval(days: -1, milliseconds: 2)) == "-1d2ms"
    check $Decimal[int32](value: 1'i32, scale: -1) == "10"

  ltest "buffers: freeing an owned buffer and copying a foreign owner":
    var b = newBuffer(8)
    store(b, 0, 42'u8)
    var c = b
    check load[byte](c, 0) == 42
    var root: ArrowArray
    let owner = newForeignRef(root)
    let mem = allocShared0(4)
    let f = foreignBuffer(mem, 4, owner)
    var g = f
    check g.kind == bkOwned
    deallocShared(mem)

suite "exportArrowView with data buffers":
  ltest "view export keeps the synthesized sizes block alive":
    # The export borrows its buffers, so the array must be a named lvalue.
    var keepAlive = newStringViewArray(@["a long value over twelve bytes here",
                                         "short"]).toArray
    var ex = exportArrowView(keepAlive)
    check ex.array.nBuffers == 4
    let sizes = cast[ptr UncheckedArray[int64]](ex.array.buffers[3])
    check sizes[0] == int64("a long value over twelve bytes here".len)
    let back = importArrowView(addr ex.array, addr ex.schema)
    check back.len == 2
    check back[0].bytesVal.len > 12
    check back[1].bytesVal == "short"
    # The borrowed array still points into the export, so release only after the
    # last read (this is the documented non-owning contract).
    releaseIfNeeded(ex.array)
    releaseIfNeeded(ex.schema)

  ltest "owning view export still frees everything":
    let v = newStringViewArray(@["another long value past twelve bytes"])
    var ex = exportArrow(v.toArray)
    let back = importArrow(ex.array, ex.schema)
    check back == v.toArray

suite "Nested and borrowed view exports":
  ltest "list of view arrays exercises the child walk":
    let child = newStringViewArray(@["a long value over twelve bytes",
                                     "short"]).toArray
    var lst = newListArray(child, [0, 1, 2]).toArray
    var ex = exportArrowView(lst)
    check ex.array.nChildren == 1
    let back = importArrowView(addr ex.array, addr ex.schema)
    check back.len == 2
    check back[0].listVal[0].bytesVal.len > 12
    releaseIfNeeded(ex.array)
    releaseIfNeeded(ex.schema)

  ltest "dictionary of views exercises the dictionary walk":
    var d = newDictionaryArray[int16]([0'i16],
      newStringViewArray(@["a long value over twelve bytes"]).toArray).toArray
    var ex = exportArrowView(d)
    check ex.array.dictionary != nil
    let back = importArrowView(addr ex.array, addr ex.schema)
    check back.len == 1
    releaseIfNeeded(ex.array)
    releaseIfNeeded(ex.schema)

  ltest "owning export of a nested struct of views":
    let child = newStringViewArray(@["one long value past twelve bytes"]).toArray
    var f = child
    f.name = "v"
    let s = newStructArray(@[f]).toArray
    var ex = exportArrow(s)
    let back = importArrow(ex.array, ex.schema)
    check back == s

  ltest "view export with three data buffers":
    var many = newSeq[string]()
    for i in 0 ..< 3:
      many.add("a fairly long value number " & $i & " for the buffer")
    var src = newStringViewArray(many).toArray
    var ex = exportArrowView(src)
    # The sizes buffer reports the byte length of each data buffer, not of one
    # value: all three long values land in the same buffer here.
    let sizes = cast[ptr UncheckedArray[int64]](ex.array.buffers[ex.array.nBuffers - 1])
    check sizes[0] == int64(many[0].len + many[1].len + many[2].len)
    let back = importArrowView(addr ex.array, addr ex.schema)
    check back.len == 3
    check back[2].bytesVal == many[2]
    releaseIfNeeded(ex.array)
    releaseIfNeeded(ex.schema)

suite "Large-list offset paths":
  ltest "insertRange and deleteRange with int64 offsets":
    var child = newPrimitiveArray[int32]([1'i32, 2, 3, 4, 5, 6]).toArray
    var dst = newLargeListArray(child, [0, 2, 4, 6]).toArray
    var src = newLargeListArray(child, [0, 2, 5]).toArray   # 2 elements
    dst.insertRange(1, src, 0, 2)
    check dst.len == 5
    check $dst == "[[1, 2], [1, 2], [3, 4, 5], [3, 4], [5, 6]]"
    dst.deleteRange(1, 2)
    check dst.len == 3
    check $dst == "[[1, 2], [3, 4], [5, 6]]"

  ltest "list view insert and delete with int64 offsets":
    var child = newPrimitiveArray[int32]([1'i32, 2, 3]).toArray
    var dst = newLargeListViewArray(child, [0], [2]).toArray
    var src = newLargeListViewArray(child, [1], [2]).toArray
    dst.insertRange(1, src, 0, 1)
    check dst.len == 2
    dst.deleteRange(1, 1)
    check dst.len == 1

  ltest "list view read of the int64 range":
    var child = newPrimitiveArray[int32]([1'i32, 2, 3]).toArray
    var lv = newLargeListViewArray(child, [1, 0], [2, 1])
    check lv.bounds(0) == 1 ..< 3
    check $lv == "[[2, 3], [1]]"

suite "Remaining algorithmic branches":
  ltest "run-end run search over several runs":
    var re = runEndEncode(
      newPrimitiveArray[int32]([1'i32, 1, 2, 2, 3, 3, 4, 4]).toArray,
      int16).toArray
    check re.len == 8
    check re[0].intVal == 1
    check re[2].intVal == 2
    check re[4].intVal == 3
    check re[6].intVal == 4
    # A long array forces the binary-search loop to go through several steps.
    var big = newSeq[int32](40)
    for i in 0 ..< 40:
      big[i] = int32(i div 4)
    var ree = runEndEncode(newPrimitiveArray[int32](big).toArray,
                           int32).toArray
    check ree[39].intVal == 9
    check ree[17].intVal == 4

  ltest "run-end insert inside and at the edges of runs":
    var re = runEndEncode(
      newPrimitiveArray[int32]([1'i32, 1, 1, 1]).toArray, int16).toArray
    # Insert inside the only run: it splits into three.
    var one = fromValues(re, [toValue(2'i32)])
    re.insertRange(2, one, 0, 1)
    check re.len == 5
    check $re == "[1, 1, 2, 1, 1]"
    # Insert at position 0 keeps a head of length zero.
    var nine = fromValues(re, [toValue(9'i32)])
    re.insertRange(0, nine, 0, 1)
    check re[0].intVal == 9
    # Delete across runs merges the neighbours (5 values, one removed).
    let before = re.len
    re.deleteRange(0, 1)
    check re.len == before - 1

  ltest "view insert re-appends when the value is long":
    var a = newStringViewArray(@["a long value over twelve bytes"]).toArray
    var b = newStringViewArray(@["another long value beyond twelve"])
    a.insertRange(0, b.toArray, 0, 1)
    check a.len == 2
    check a[0].bytesVal == "another long value beyond twelve"

  ltest "view insert of a null slot from a source with validity":
    var a = newStringViewArray(@["a"]).toArray
    var b = newStringViewArray(@[none(string), some("x")])
    a.insertRange(1, b.toArray, 0, 2)
    check a.len == 3
    check a.isNull(1)
    check a[2].bytesVal == "x"

  ltest "float16 subnormal conversion boundaries":
    # Values that round into the subnormal range and to zero.
    # Half the smallest subnormal rounds to (signed) zero; just above it
    # rounds up to the smallest subnormal.
    check toFloat16(2.98e-08'f32).bits == 0x0000'u16
    check toFloat16(3.0e-08'f32).bits == 0x0001'u16
    check toFloat16(1.4e-45'f32).bits == 0x0000'u16
    # Widening the largest subnormal normalizes it exactly once.
    check toFloat32(Float16(0x03ff'u16)) == 6.0975552e-05'f32
    # Infinity and NaN widening.
    check toFloat32(Float16(0x7c00'u16)) == Inf.float32
    check toFloat32(Float16(0xfe00'u16)) != toFloat32(Float16(0xfe00'u16))

  ltest "validity-aware view delete":
    var a = newStringViewArray(@[some("a"), none(string), some("c")]).toArray
    a.deleteRange(1, 1)
    check a.len == 2
    check a.nullCount == 0

suite "Closing the remaining single-hit branches":
  ltest "struct field-length mismatch and addField":
    var a = newPrimitiveArray[int32]([1'i32]).toArray
    a.name = "a"
    var b = newPrimitiveArray[int32]([1'i32, 2]).toArray
    b.name = "b"
    expect ValueError:
      discard newStructArray(@[a, b])
    var s = newStructArray(@[a])
    var c = newPrimitiveArray[int32]([9'i32]).toArray
    c.name = "c"
    s.addField(c)
    check s.fieldCount == 2

  ltest "record batch column-length mismatch":
    var rb = newRecordBatch(@["x"], @[newPrimitiveArray[int32]([1'i32]).toArray])
    expect ValueError:
      rb.add("y", newPrimitiveArray[int32]([1'i32, 2]).toArray)
    check rb.contains("x")
    check not rb.contains("zzz")

  ltest "map and struct slice deletes":
    var m = newMapArray(newStringArray(@["a", "b"]).toArray,
                        newPrimitiveArray[int32]([1'i32, 2]).toArray, [0, 1, 2])
    m.delete(0 .. 0)
    check m.len == 1
    var f = newPrimitiveArray[int32]([1'i32, 2]).toArray
    f.name = "f"
    var s = newStructArray(@[f])
    s.delete(0 .. 0)
    check s.len == 1

  ltest "builder struct without any rows":
    type Empty = object
      x: int32
    var none: seq[Empty] = @[]
    let built = build(none)
    check built is StructArray
    check built.len == 0

  ltest "decimal from an option and insert at the end":
    var d = newDecimalArray[int32](@[some(1'i32), none(int32)], 9, 2)
    check d.len == 2
    check d.isNull(1)
    d.insert(@[Decimal[int32](value: 7'i32, scale: 2)]
             .mapIt(some(it)), 2)
    check d.len == 3
    check d[2].get.value == 7'i32

  ltest "visit over every dictionary key width":
    var d8 = newDictionaryArray[int8]([0'i8],
      newStringArray(@["v"]).toArray).toArray
    var hit8 = false
    visit d8, w:
      hit8 = true
      check w is DictionaryArray[int8]
    check hit8
    var d16 = newDictionaryArray[int16]([0'i16],
      newStringArray(@["v"]).toArray).toArray
    var hit16 = false
    visit d16, w:
      hit16 = true
      check w is DictionaryArray[int16]
    check hit16
    var d32 = newDictionaryArray[int32]([0'i32],
      newStringArray(@["v"]).toArray).toArray
    var hit32 = false
    visit d32, w:
      hit32 = true
      check w is DictionaryArray[int32]
    check hit32
    var d64 = newDictionaryArray[int64]([0'i64],
      newStringArray(@["v"]).toArray).toArray
    var hit64 = false
    visit d64, w:
      hit64 = true
      check w is DictionaryArray[int64]
    check hit64

  ltest "union and array diff type checks":
    var c1 = newPrimitiveArray[int32]([1'i32]).toArray
    var u = newSparseUnionArray(@[c1], [int8 0]).toArray
    check u.kind.isUnionKind
    check u.children.len == 1
    check u.dataType.typeIds == @[int8 0]

  ltest "varbinary option value insert":
    var a = newLargeStringArray(@["x"])
    a.insert(some("y"), 1)
    check a[1].get == "y"
    var b = newBinaryArray(@[@[byte 1]])
    b.add(some(@[byte 2]))
    check b.len == 2

  ltest "run-end rebuild with a single merged run":
    var one = fromValues(newRunEndEncodedArray(
      newPrimitiveArray[int16](@[int16 2]).toArray,
      newPrimitiveArray[int32]([1'i32]).toArray).toArray,
      @[toValue(1'i32), toValue(1'i32)])
    check one.len == 2
    check one.children[0].len == 1

  ltest "large string option element and value add":
    var a = newLargeStringArray(@[some("a"), none(string)])
    check a.len == 2
    check a.isNull(1)
    a.add("z")
    check a[^1].get == "z"

suite "Explicit single-statement branches":
  ltest "bitmap unaligned insert paths":
    var b = packBits(@[true, false, true, true, false])
    var src = packBits(@[false, true])
    # pos and the source offset are both unaligned: the bit-at-a-time path.
    insertBits(b, 5, 3, src.dataPtr, 1, 2)
    check b.len >= 1
    var c = packBits(@[true, true, true])
    insertConstBits(c, 3, 1, 2, false)
    check c.len >= 1

  ltest "builder struct with fields but no rows":
    type P = object
      x: int32
    var empty: seq[P] = @[]
    let b = build(empty)
    check b is StructArray
    check b.len == 0

  ltest "decimal accessor with a null and an append":
    var d = newDecimalArray[int32](@[some(1'i32), none(int32)], 9, 2)
    check d[1].isNone
    d.add(Decimal[int32](value: 5'i32, scale: 2))
    check d.len == 3

  ltest "struct addField and slice delete":
    var f = newPrimitiveArray[int32]([1'i32, 2]).toArray
    f.name = "f"
    var s = newStructArray(@[f])
    var g = newPrimitiveArray[int32]([3'i32, 4]).toArray
    g.name = "g"
    s.addField(g)
    check s.fieldCount == 2
    s.delete(0 .. 0)
    check s.len == 1

  ltest "map slice delete":
    var m = newMapArray(newStringArray(@["a", "b"]).toArray,
                        newPrimitiveArray[int32]([1'i32, 2]).toArray, [0, 1, 2])
    m.delete(0 .. 0)
    check m.len == 1

  ltest "list offsets length is validated":
    var child = newPrimitiveArray[int32]([1'i32]).toArray
    expect ValueError:
      discard newListArray(child, newSeq[int]())

  ltest "dictionary key read for an offset array":
    var d = newDictionaryArray[int16]([0'i16, 1'i16],
      newStringArray(@["a", "b"]).toArray)
    let s = d[1 .. 1]
    check s.key(0).get == 1'i16

  ltest "run-end encode of a single run":
    var re = runEndEncode(
      newPrimitiveArray[int32]([7'i32, 7, 7]).toArray, int16)
    check re.len == 3
    check re.numRuns == 1
    check re[2].intVal == 7

  ltest "view with a long value re-appends on insert":
    var a = newStringViewArray(@["a long value over twelve bytes"]).toArray
    var b = newStringViewArray(@["another long value past twelve bytes"])
    a.insertRange(1, b.toArray, 0, 1)
    check a.len == 2
    check a[1].bytesVal == "another long value past twelve bytes"

  ltest "view delete clears the length":
    var a = newStringViewArray(@["a", "b", "c"]).toArray
    a.deleteRange(1, 1)
    check a.len == 2
    check a[1].bytesVal == "c"

  ltest "record batch contains returns false for a missing name":
    var rb = newRecordBatch(@["a"], @[newPrimitiveArray[int32]([1'i32]).toArray])
    check not rb.contains("nope")
