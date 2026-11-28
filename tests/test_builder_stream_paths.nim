## Builder paths for optional/nested containers and the stream error surface.
import std/[unittest, options, strutils]
import saezh
import saezh/c_stream
import ./foreign
import ./helpers

suite "Builder container paths":
  ltest "optional binary and fixed-size binary":
    let a = build(@[some(@[byte 1]), none(seq[byte])])
    check a is BinaryArray
    check a.len == 2
    check a.isNull(1)
    let b = build(@[[byte 1, 2], [byte 3, 4]])
    check b is FixedSizeBinaryArray
    check b.byteWidth == 2
    let c = build(@[some(@[byte 1, 2]), none(seq[byte])])
    check c is BinaryArray
    check c.isNull(1)

  ltest "nested seq of options and seq of seqs":
    let a = build(@[@[some(1'i32), none(int32)], @[]])
    check a is ListArray
    check a.len == 2
    check $a == "[[1, null], []]"
    let b = build(@[@[@[1'i32]], @[@[2'i32], @[3'i32]]])
    check b is ListArray
    check b.len == 2

  ltest "arrays of non-byte elements become fixed-size lists":
    let a = build(@[[1.5'f32, 2.5'f32], [3.5'f32, 4.5'f32]])
    check a is ListArray
    check a.listSize == 2
    check a.len == 2

  ltest "tuples with several fields and objects":
    type Row = object
      x: int32
      y: string
    let rows = @[Row(x: 1'i32, y: "a"), Row(x: 2'i32, y: "b")]
    let a = build(rows)
    check a is StructArray
    check a.fieldNames == @["x", "y"]
    check $a == "[{x: 1, y: a}, {x: 2, y: b}]"
    let t = build(@[(a: 1'i32, b: 2.0'f64), (a: 3'i32, b: 4.0'f64)])
    check t is StructArray
    check t.fieldNames == @["a", "b"]

  ltest "int/uint/float/string primitives and empty input":
    check build(@[1, 2]) is PrimitiveArray[int64]
    check build(@[1'u, 2'u]) is PrimitiveArray[uint64]
    check build(@[1.5'f32]) is PrimitiveArray[float32]
    check build(@["a"]) is StringArray
    check build(newSeq[int]()).len == 0
    check build(newSeq[string]()).len == 0

suite "Stream error surface":
  ltest "incompatible batch is rejected with a message":
    var schema = newPrimitiveArray[int32]([1'i32]).toArray
    var wrong = newStringArray(@["x"]).toArray
    try:
      discard exportArrowStream(schema, @[wrong])
      check false
    except ValueError as e:
      check "incompatible schema" in e.msg

  ltest "reader without callbacks reports IOError":
    var stream: ArrowArrayStream
    # A stream with private data but no callbacks would be malformed; the reader
    # guards on the callback pointers.
    type Fn = proc (s: ptr ArrowArrayStream, o: ptr ArrowSchema): cint
      {.cdecl, gcsafe, raises: [].}
    var s = exportArrowStream(newPrimitiveArray[int32]([1'i32]).toArray, @[])
    s.getSchema = nil
    s.getNext = nil
    var reader = importArrowStream(s)
    try:
      discard reader.schema()
      check false
    except IOError as e:
      check "get_schema" in e.msg
    try:
      discard reader.next()
      check false
    except IOError as e:
      check "get_next" in e.msg

  ltest "producer error without a message falls back to the code":
    var arr1 = exportArrowArray(newPrimitiveArray[int32]([1'i32]).toArray)
    var stream = makeForeignStream("i", @[arr1], failAt = 0, errMsg = "")
    var reader = importArrowStream(stream)
    try:
      discard reader.next()
      check false
    except IOError as e:
      check e.msg == "error code " & $EIO_TEST

  ltest "consumed stream release is idempotent":
    var s = exportArrowStream(newPrimitiveArray[int32]([1'i32]).toArray, @[])
    var reader = importArrowStream(s)
    check s.release == nil
