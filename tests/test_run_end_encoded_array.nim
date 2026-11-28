## Run-end encoded arrays for every run-end type, including short lengths.

import std/[unittest, options, sequtils]
import saezh
import ./helpers

proc runEndsArr[R](vals: openArray[R]): Array =
  newPrimitiveArray[R](vals).toArray

proc valuesArr(vals: openArray[Value]): Array =
  fromValues(newPrimitiveArray[int32](newSeq[int32]()).toArray, vals)

suite "RunEndEncodedArray":
  ltest "construction and validation":
    var re = newRunEndEncodedArray(runEndsArr[int32]([2'i32, 5]), valuesArr(@[toValue(1'i32), toValue(2'i32)]))
    check re.len == 5
    check re.numRuns == 2
    check re.nullCount == 0
    check $re == "[1, 1, 2, 2, 2]"
    expect ValueError:
      discard newRunEndEncodedArray(runEndsArr[int32]([5'i32, 2]), valuesArr(@[toValue(1'i32), toValue(2'i32)]))
    expect ValueError:
      discard newRunEndEncodedArray(runEndsArr[int32]([0'i32]), valuesArr(@[toValue(1'i32)]))
    expect ValueError:
      discard newRunEndEncodedArray(runEndsArr[int32]([5'i32]), valuesArr(@[toValue(1'i32)]), length = 6)
    expect ValueError:
      discard newRunEndEncodedArray(runEndsArr[int32]([5'i32]), valuesArr(@[toValue(1'i32), toValue(2'i32)]))

  ltest "run-end types":
    var re16 = newRunEndEncodedArray(runEndsArr[int16]([int16 2, 4]),
                                     valuesArr(@[toValue(7'i32), toValue(8'i32)]))
    check $re16 == "[7, 7, 8, 8]"
    check re16.runEnds.kind == dtInt16
    var re32 = newRunEndEncodedArray(runEndsArr[int32]([2'i32, 4]),
                                     valuesArr(@[toValue(7'i32), toValue(8'i32)]))
    check $re32 == "[7, 7, 8, 8]"
    var re64 = newRunEndEncodedArray(runEndsArr[int64]([2'i64, 4]),
                                     valuesArr(@[toValue(7'i32), toValue(8'i32)]))
    check $re64 == "[7, 7, 8, 8]"

  ltest "length shorter than the last run end":
    var strs = newStringArray(@["x", "y"]).toArray
    var re = newRunEndEncodedArray(runEndsArr[int32]([12275'i32, 13467]),
                                   fromValues(strs, @[toValue("x"), toValue("y")]),
                                   length = 7)
    check re.len == 7
    for i in 0 ..< 7:
      check $re[i] == "x"

  ltest "run boundaries and runIndex":
    var re = newRunEndEncodedArray(runEndsArr[int32]([2'i32, 5]), valuesArr(@[toValue(1'i32), toValue(2'i32)]))
    check re.runIndex(0) == 0
    check re.runIndex(1) == 0
    check re.runIndex(2) == 1
    check re.runIndex(4) == 1
    check re.isNull(0) == false

  ltest "null values":
    var re = newRunEndEncodedArray(runEndsArr[int32]([2'i32, 4]),
                                   valuesArr(@[toValue(1'i32), nullValue()]))
    check re.len == 4
    check re.nullCount == 0
    check not re.isNull(0)
    check re.isNull(2)
    check $re == "[1, 1, null, null]"

  ltest "writes":
    var re = newRunEndEncodedArray(runEndsArr[int32]([2'i32, 4]), valuesArr(@[toValue(1'i32), toValue(2'i32)]))
    re.add(toValue(2'i32))
    check re.len == 5
    check re.numRuns == 2
    re.add(toValue(3'i32))
    check re.numRuns == 3
    re.insert(toValue(1'i32), 0)
    check re.len == 7
    check $re[0] == "1"
    re.insert(toValue(2'i32), 2)
    check re.len == 8
    check $re[2] == "2"
    re.delete(0)
    check re.len == 7
    re[0] = toValue(9'i32)
    check $re[0] == "9"
    re.setLen(10)
    check re.len == 10
    check re.isNull(9)

  ltest "runEndEncode":
    var a = runEndEncode(newPrimitiveArray[int32]([1'i32, 1, 2, 2, 2]).toArray, int16)
    check a.len == 5
    check a.numRuns == 2
    var re = a.runEnds
    check $re == "[2, 5]"
    check $a.runValues == "[1, 2]"
    var b = runEndEncode(newPrimitiveArray[int32]([1'i32, 1, 2, 2, 2]).toArray, int32)
    check $b.runEnds == "[2, 5]"

  ltest "sliced read and sliced mutation":
    var re = newRunEndEncodedArray(runEndsArr[int32]([2'i32, 4]), valuesArr(@[toValue(1'i32), toValue(2'i32)]))
    var s = re[2 .. 3]
    check s.len == 2
    check $s == "[2, 2]"
    expect ValueError:
      s.add(toValue(1'i32))

  ltest "copy and equality":
    var re = newRunEndEncodedArray(runEndsArr[int32]([2'i32, 4]), valuesArr(@[toValue(1'i32), toValue(2'i32)]))
    var c = re
    check c == re
    c.add(toValue(5'i32))
    check re.len == 4
    check c.len == 5
