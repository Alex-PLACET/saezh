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
    var re = newRunEndEncodedArray(runEndsArr[int32]([2'i32, 5]), valuesArr(@[
        toValue(1'i32), toValue(2'i32)]))
    check re.len == 5
    check re.numRuns == 2
    check re.nullCount == 0
    check $re == "[1, 1, 2, 2, 2]"
    expect ValueError:
      discard newRunEndEncodedArray(runEndsArr[int32]([5'i32, 2]), valuesArr(@[
          toValue(1'i32), toValue(2'i32)]))
    expect ValueError:
      discard newRunEndEncodedArray(runEndsArr[int32]([0'i32]), valuesArr(@[
          toValue(1'i32)]))
    expect ValueError:
      discard newRunEndEncodedArray(runEndsArr[int32]([5'i32]), valuesArr(@[
          toValue(1'i32)]), length = 6)
    expect ValueError:
      discard newRunEndEncodedArray(runEndsArr[int32]([5'i32]), valuesArr(@[
          toValue(1'i32), toValue(2'i32)]))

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
                                   fromValues(strs, @[toValue("x"), toValue(
                                       "y")]),
                                   length = 7)
    check re.len == 7
    for i in 0 ..< 7:
      check $re[i] == "x"

  ltest "run boundaries and runIndex":
    var re = newRunEndEncodedArray(runEndsArr[int32]([2'i32, 5]), valuesArr(@[
        toValue(1'i32), toValue(2'i32)]))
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
    var re = newRunEndEncodedArray(runEndsArr[int32]([2'i32, 4]), valuesArr(@[
        toValue(1'i32), toValue(2'i32)]))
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
    var re = newRunEndEncodedArray(runEndsArr[int32]([2'i32, 4]), valuesArr(@[
        toValue(1'i32), toValue(2'i32)]))
    var s = re[2 .. 3]
    check s.len == 2
    check $s == "[2, 2]"
    expect ValueError:
      s.add(toValue(1'i32))

  ltest "copy and equality":
    var re = newRunEndEncodedArray(runEndsArr[int32]([2'i32, 4]), valuesArr(@[
        toValue(1'i32), toValue(2'i32)]))
    var c = re
    check c == re
    c.add(toValue(5'i32))
    check re.len == 4
    check c.len == 5

  ltest "runs, validRuns and the wrapper iterators agree on every run width":
    proc checkOne[R: int16 | int32 | int64](re: RunEndEncodedArray) =
      let h = re.readHeader(R)
      var seen: seq[(int, int)]
      for pair in runs(h): seen.add pair
      check seen.len == re.len
      for i in 0 ..< re.len:
        check seen[i] == (i, re.runIndex(i))
      var optional: seq[(int, Option[int])]
      for pair in optionalRuns(h): optional.add pair
      check optional.len == re.len
      for i in 0 ..< re.len:
        check optional[i] == (i, if re.isNull(i): none(int) else: some(re.runIndex(i)))
      var valid: seq[int]
      for i, run in validRuns(h):
        check seen[i] == (i, run)
        check not re.isNull(i)
        valid.add i
      var expected: seq[int]
      for i in 0 ..< re.len:
        if not re.isNull(i): expected.add i
      check valid == expected
      var values: seq[Value]
      for v in items(re): values.add v
      var indexed: seq[(int, Value)]
      for p in pairs(re): indexed.add p
      check values.len == re.len
      check indexed.len == re.len
      for i in 0 ..< re.len:
        check indexed[i] == (i, re[i])
        check values[i] == re[i]

    let runEnds = runEndsArr[int32]([2'i32, 5, 6])
    let vals = valuesArr(@[toValue(10'i32), nullValue(), toValue(30'i32)])
    block:
      let re16 = newRunEndEncodedArray(runEndsArr[int16]([2'i16, 5, 6]),
                                       valuesArr(@[toValue(10'i32),
                                           nullValue(), toValue(30'i32)]))
      checkOne[int16](re16)
    block:
      let re32 = newRunEndEncodedArray(runEnds, vals, 6, nullable = true)
      checkOne[int32](re32)
      checkOne[int32](re32[0 .. 1]) # window inside the first run
      checkOne[int32](re32[1 .. 4]) # window starting mid-run
      checkOne[int32](re32[5 .. 5]) # single element in the last run
    block:
      let re64 = newRunEndEncodedArray(runEndsArr[int64]([2'i64, 5, 6]),
                                       valuesArr(@[toValue(10'i32),
                                           nullValue(), toValue(30'i32)]))
      checkOne[int64](re64)
      checkOne[int64](re64[3 .. 5]) # clipped window across two runs
    block: # validRuns takes the values-without-bitmap path
      let noNulls = newRunEndEncodedArray(runEndsArr[int32]([1'i32, 3]),
                                          valuesArr(@[toValue(4'i32),
                                              toValue(5'i32)]))
      checkOne[int32](noNulls)

  ltest "long runs, truncated lengths and mid-run slices":
    proc checkSweep[R: int16 | int32 | int64](re: RunEndEncodedArray) =
      let h = re.readHeader(R)
      var seen = 0
      var lastRun = -1
      for i, run in runs(h):
        check i == seen
        check run >= lastRun
        if run != lastRun:
          check re.runIndex(i) == run
          lastRun = run
        inc seen
      check seen == re.len
      var expected: seq[int]
      for i in 0 ..< re.len:
        if not re.isNull(i): expected.add i
      var valid: seq[int]
      for i, run in validRuns(h):
        check re.runIndex(i) == run
        check not re.isNull(i)
        valid.add i
      check valid == expected
      var opt: seq[(int, Option[int])]
      for pair in optionalRuns(h): opt.add pair
      check opt.len == re.len
      for i in 0 ..< re.len:
        check opt[i] == (i, if re.isNull(i): none(int) else: some(re.runIndex(i)))

    # A null span reuses validity while logical indices keep advancing.
    let re = newRunEndEncodedArray(runEndsArr[int32]([1'i32, 300, 350,
        400]), valuesArr(@[toValue(10'i32), nullValue(), toValue(30'i32),
        nullValue()]), length = 375, nullable = true)
    checkSweep[int32](re) # truncated inside the last run
    checkSweep[int32](re[0 .. 2]) # clipped window entering the long null run
    checkSweep[int32](re[150 .. 299]) # window wholly inside a null run
    checkSweep[int32](re[299 .. 374]) # starts on a run's last element
    checkSweep[int32](re[350 .. 350]) # single element in a null run
    checkSweep[int32](newRunEndEncodedArray(runEndsArr[int32]([2'i32, 4]),
      valuesArr(@[toValue(1'i32), nullValue()]), length = 0, nullable = true))

    # int16 widths at their ceiling and int64 run ends beyond int32.
    checkSweep[int16](newRunEndEncodedArray(runEndsArr[int16]([32760'i16,
        32767]), valuesArr(@[toValue(1'i32), nullValue()]), nullable = true))
    let wide = newRunEndEncodedArray(runEndsArr[int64]([5'i64, 4000000000'i64]),
      valuesArr(@[toValue(1'i32), nullValue()]), length = 10, nullable = true)
    checkSweep[int64](wide)
    checkSweep[int64](wide[3 .. 8])

    # An imported array whose last run end precedes its window is malformed;
    # the sweep must still make progress and stay on the last run.
    var bogusEnds = newPrimitiveArray[int32]([2'i32]).toArray
    bogusEnds.name = "run_ends"
    var bogusVals = valuesArr(@[toValue(1'i32)])
    bogusVals.name = "values"
    let bogus = newArrayFromBuffers(dataType(dtRunEndEncoded), 4, @[],
                                    @[bogusEnds, bogusVals]).to(
                                        RunEndEncodedArray)
    let wh = bogus.readHeader(int32)
    var bogusRuns: seq[(int, int)]
    for pair in runs(wh): bogusRuns.add pair
    check bogusRuns == @[(0, 0), (1, 0), (2, 0), (3, 0)]
    var bogusValid: seq[(int, int)]
    for pair in validRuns(wh): bogusValid.add pair
    check bogusValid == bogusRuns
    var bogusOpt: seq[(int, Option[int])]
    for pair in optionalRuns(wh): bogusOpt.add pair
    check bogusOpt.len == 4
    check bogusOpt[0] == (0, some(0))

  ltest "runs and the wrapper iterators on empty and nested run values":
    let empty = newRunEndEncodedArray(
      runEndsArr[int32](newSeq[int32]()), valuesArr(newSeq[Value]()))
    check empty.len == 0
    let eh = empty.readHeader(int32)
    check eh.length == 0
    var noneSeen = false
    for pair in runs(eh):
      discard pair
      noneSeen = true
    check not noneSeen
    var emptyValues = 0
    for v in items(empty):
      discard v
      inc emptyValues
    check emptyValues == 0

    let strs = newRunEndEncodedArray(runEndsArr[int32]([2'i32, 4]),
      newStringArray(@["a", "b"]).toArray, nullable = true)
    let sh = strs.readHeader(int32)
    var got: seq[string]
    for i, run in runs(sh):
      check run == strs.runIndex(i)
      got.add $strs[i]
    check got == @["a", "a", "b", "b"]
    var itemsSeen: seq[string]
    for v in items(strs): itemsSeen.add $v
    check itemsSeen == @["a", "a", "b", "b"]

    # Dictionary and union values are readable through the wrapper iterators
    # even though `readHeader` rejects them (their nullity is not their own).
    let dict = newDictionaryArray[int32]([0'i32, 1],
      newStringArray(@["x", "y"]).toArray, [true, false]).toArray
    let dictRe = newRunEndEncodedArray(runEndsArr[int32]([2'i32, 4]), dict,
                                       nullable = true)
    expect ValueError:
      discard dictRe.readHeader(int32)
    var dictVals: seq[string]
    for v in items(dictRe): dictVals.add $v
    check dictVals == @["x", "x", "null", "null"]

    let union = newSparseUnionArray(
      @[newPrimitiveArray[int32]([1'i32, 2]).toArray], [int8 0, 0]).toArray
    let unionRe = newRunEndEncodedArray(runEndsArr[int32]([2'i32, 4]), union,
                                        nullable = true)
    expect ValueError:
      discard unionRe.readHeader(int32)
    var unionVals: seq[string]
    for v in items(unionRe): unionVals.add $v
    check unionVals == @["1", "1", "2", "2"]
