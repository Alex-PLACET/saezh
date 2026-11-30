## Arrow C Stream Interface export/import, schema caching, end-of-stream and
## producer error propagation.

import std/[unittest, options]
import saezh
import ./helpers
import ./foreign

suite "C stream interface":
  ltest "export/import round trip":
    var schema = newPrimitiveArray[int32]([1'i32]).toArray
    var b1 = newPrimitiveArray[int32]([1'i32, 2]).toArray
    var b2 = newPrimitiveArray[int32]([3'i32]).toArray
    var stream = exportArrowStream(schema, @[b1, b2])
    var reader = importArrowStream(stream)
    check stream.release == nil
    let s = reader.schema()
    check sameType(s, schema)
    let first = reader.next()
    check first.isSome
    check $first.get == "[1, 2]"
    let second = reader.next()
    check second.isSome
    check $second.get == "[3]"
    check reader.next().isNone

  ltest "repeated schema calls":
    var schema = newPrimitiveArray[int32]([1'i32]).toArray
    var stream = exportArrowStream(schema, @[])
    var reader = importArrowStream(stream)
    check sameType(reader.schema(), schema)
    check sameType(reader.schema(), schema)

  ltest "incompatible batch raises":
    var schema = newPrimitiveArray[int32]([1'i32]).toArray
    var wrong = newStringArray(@["x"]).toArray
    expect ValueError:
      discard exportArrowStream(schema, @[wrong])

  ltest "empty stream":
    var schema = newPrimitiveArray[int32]([1'i32]).toArray
    var stream = exportArrowStream(schema, newSeq[Array]())
    var reader = importArrowStream(stream)
    check reader.next().isNone

  ltest "items iterator":
    var schema = newPrimitiveArray[int32]([1'i32]).toArray
    var stream = exportArrowStream(schema,
      @[newPrimitiveArray[int32]([1'i32]).toArray,
        newPrimitiveArray[int32]([2'i32]).toArray])
    var reader = importArrowStream(stream)
    var seen: seq[Value]
    for batch in reader.items:
      seen.add batch[0]
    check seen == @[toValue(1'i32), toValue(2'i32)]

  ltest "reader destruction releases the stream":
    var schema = newPrimitiveArray[int32]([1'i32]).toArray
    var stream = exportArrowStream(schema, @[])
    # Copy the release pointer to observe it after the reader is consumed.
    let originalRelease = stream.release
    block:
      var reader = importArrowStream(stream)
      discard reader.schema()
    check stream.release == nil
    check originalRelease != nil

  ltest "foreign stream error surfaces as IOError":
    var schema = newPrimitiveArray[int32]([1'i32]).toArray
    var ex1 = exportArrowArray(newPrimitiveArray[int32]([1'i32]).toArray)
    var stream = makeForeignStream("i", @[ex1], failAt = 1, errMsg = "boom")
    var reader = importArrowStream(stream)
    check sameType(reader.schema(), schema)
    check reader.next().isSome
    expect IOError:
      discard reader.next()

  ltest "nil last error uses the error code":
    var ex2 = exportArrowArray(newPrimitiveArray[int32]([1'i32]).toArray)
    var stream = makeForeignStream("i", @[ex2], failAt = 0, errMsg = "")
    var reader = importArrowStream(stream)
    try:
      discard reader.next()
      check false
    except IOError as e:
      check e.msg == "error code " & $EIO_TEST

suite "C stream callback guards":
  ltest "nil arguments return EINVAL/nil":
    var s: ArrowArrayStream
    var schema: ArrowSchema
    var arr: ArrowArray
    check s.getSchema == nil
    # A live stream with nil out-params.
    var live = exportArrowStream(newPrimitiveArray[int32]([1'i32]).toArray, @[])
    check live.getSchema(addr live, nil) == EINVAL_TEST
    check live.getNext(addr live, nil) == EINVAL_TEST
    # Nil stream pointers must not crash (call the raw callbacks).
    let getSchemaRaw = live.getSchema
    let getNextRaw = live.getNext
    let getLastErrorRaw = live.getLastError
    let releaseRaw = live.release
    check getSchemaRaw(nil, addr schema) == EINVAL_TEST
    check getNextRaw(nil, addr arr) == EINVAL_TEST
    check getLastErrorRaw(nil) == nil
    releaseRaw(nil)
    var copy = live
    # The last-error accessor returns nil when no error was recorded.
    check live.getLastError(addr live) == nil
    live.release(addr live)
    check live.release == nil
    # A default stream has no callbacks at all.
    var empty: ArrowArrayStream
    check empty.release == nil
    check empty.getSchema == nil

  ltest "private data guards":
    var live = exportArrowStream(newPrimitiveArray[int32]([1'i32]).toArray, @[])
    var stripped = live
    stripped.privateData = nil
    var schema: ArrowSchema
    var arr: ArrowArray
    check stripped.getSchema(addr stripped, addr schema) == EINVAL_TEST
    check stripped.getNext(addr stripped, addr arr) == EINVAL_TEST
    check stripped.getLastError(addr stripped) == nil
    stripped.release(addr stripped)
    live.release(addr live)
