## Randomised operation sequences checked against a `seq[Option[T]]` model.

import std/[unittest, options, random, sequtils, strutils, formatfloat]
import saezh
import ./helpers

const
  seed = 7
    ## Every model-based stream uses the same seed, so failures reproduce.
  flatSteps = 2000
  listSteps = 500
  encodedSteps = 300

type
  Model[T] = seq[Option[T]]

proc nullCount[T](m: Model[T]): int =
  for v in m:
    if v.isNone:
      inc result

template checkAgainst[T](arr: untyped, model: Model[T], label: string) =
  var actual: seq[Option[T]]
  for v in arr.items:
    actual.add v
  if actual != model:
    checkpoint(label & " mismatch")
    checkpoint("actual: " & $actual)
    checkpoint("model:  " & $model)
  check actual == model
  check arr.nullCount == model.nullCount

template modelSuite(T: typedesc, ctor: untyped) =
  suite "model-based " & $T:
    ltest "random flat operations":
      var r = initRand(seed)
      var model: Model[T]
      var arr = ctor(newSeq[T]())
      for step in 0 ..< flatSteps:
        let op = r.rand(6)
        case op
        of 0:
          let v = T(r.rand(100))
          arr.add(v)
          model.add(some(v))
        of 1:
          arr.add(none(T))
          model.add(none(T))
        of 2:
          let i = if model.len == 0: 0 else: r.rand(model.len)
          let v = T(r.rand(100))
          if i == model.len:
            check model.len == arr.len
            arr.add(v)
            model.add(some(v))
          else:
            arr.insert(v, i)
            model.insert(some(v), i)
        of 3:
          if model.len > 0:
            let i = r.rand(model.len - 1)
            arr.delete(i)
            model.delete(i)
        of 4:
          if model.len > 0:
            let i = r.rand(model.len - 1)
            let v = T(r.rand(100))
            arr[i] = v
            model[i] = some(v)
        of 5:
          let n = r.rand(12)
          arr.setLen(n)
          if n < model.len:
            model.setLen(n)
          else:
            while model.len < n:
              model.add(none(T))
        else:
          discard
        checkAgainst(arr, model, "step " & $step)
      # final full comparison
      check $arr == "[" & (block:
        var parts: seq[string]
        for v in model:
          if v.isSome:
            when T is SomeFloat:
              parts.add text(v.get)
            else:
              parts.add $v.get
          else:
            parts.add "null"
        parts.join(", ")) & "]"

modelSuite(int32, newPrimitiveArray[int32])

suite "model-based StringArray":
  ltest "random string operations":
    var r = initRand(seed)
    var model: seq[Option[string]]
    var arr = newStringArray(newSeq[string]())
    for step in 0 ..< flatSteps:
      let op = r.rand(6)
      case op
      of 0:
        let v = "v" & $r.rand(100)
        arr.add(v)
        model.add(some(v))
      of 1:
        arr.add(none(string))
        model.add(none(string))
      of 2:
        let i = if model.len == 0: 0 else: r.rand(model.len - 1)
        let v = "i" & $r.rand(100)
        if i == model.len:
          arr.add(v)
          model.add(some(v))
        else:
          arr.insert(v, i)
          model.insert(some(v), i)
      of 3:
        if model.len > 0:
          let i = r.rand(model.len - 1)
          arr.delete(i)
          model.delete(i)
      of 4:
        if model.len > 0:
          let i = r.rand(model.len - 1)
          let v = "s" & $r.rand(100)
          arr[i] = v
          model[i] = some(v)
      of 5:
        let n = r.rand(12)
        arr.setLen(n)
        if n < model.len:
          model.setLen(n)
        else:
          while model.len < n:
            model.add(none(string))
      else:
        discard
      var actual: seq[Option[string]]
      for v in arr.items:
        actual.add v
      check actual == model
      check arr.nullCount == model.nullCount

suite "model-based ListArray":
  ltest "random list operations":
    var r = initRand(seed)
    var model: seq[Option[seq[Option[int32]]]]
    var child = newPrimitiveArray[int32](newSeq[int32]()).toArray
    var arr = newListArray(child, [0])
    for step in 0 ..< listSteps:
      let op = r.rand(4)
      case op
      of 0:
        let n = r.rand(3)
        var items: seq[Option[int32]]
        var vals: seq[int32]
        for _ in 0 ..< n:
          let v = int32(r.rand(50))
          items.add some(v)
          vals.add v
        var childArr = newPrimitiveArray[int32](vals)
        arr.addList(childArr.toArray)
        model.add(some(items))
      of 1:
        arr.add(nullValue())
        model.add(none(seq[Option[int32]]))
      of 2:
        if model.len > 0:
          let i = r.rand(model.len - 1)
          arr.delete(i)
          model.delete(i)
      of 3:
        let n = r.rand(6)
        arr.setLen(n)
        if n < model.len:
          model.setLen(n)
        else:
          while model.len < n:
            model.add(none(seq[Option[int32]]))
      else:
        discard
      check arr.len == model.len
      for i in 0 ..< model.len:
        if model[i].isNone:
          check arr.isNull(i)
        else:
          check $arr[i] == "[" & (block:
            var parts: seq[string]
            for v in model[i].get:
              if v.isSome: parts.add $v.get
              else: parts.add "null"
            parts.join(", ")) & "]"

suite "model-based DictionaryArray":
  ltest "random dictionary operations":
    var r = initRand(seed)
    var model: seq[Option[string]]
    var dict = newStringArray(@["a", "b"]).toArray
    var arr = newDictionaryArray[int16]([0'i16], dict)
    model.add some("a")
    for step in 0 ..< encodedSteps:
      let op = r.rand(4)
      case op
      of 0:
        let v = "v" & $r.rand(5)
        arr.add(toValue(v))
        model.add some(v)
      of 1:
        arr.add(nullValue())
        model.add none(string)
      of 2:
        if model.len > 0:
          let i = r.rand(model.len - 1)
          arr.delete(i)
          model.delete(i)
      of 3:
        if model.len > 0:
          let i = r.rand(model.len - 1)
          let v = "w" & $r.rand(4)
          arr[i] = toValue(v)
          model[i] = some(v)
      else:
        discard
      check arr.len == model.len
      for i in 0 ..< model.len:
        if model[i].isNone:
          check arr.isNull(i)
        else:
          check $arr[i] == model[i].get

suite "model-based RunEndEncodedArray":
  ltest "random run-end operations":
    var r = initRand(seed)
    var model: seq[Option[int32]]
    var reArr = newRunEndEncodedArray(
      newPrimitiveArray[int32](newSeq[int32]()).toArray,
      fromValues(newPrimitiveArray[int32](newSeq[int32]()).toArray, @[]))
    for step in 0 ..< encodedSteps:
      let op = r.rand(4)
      case op
      of 0:
        let v = int32(r.rand(3))
        reArr.add(toValue(v))
        model.add some(v)
      of 1:
        reArr.add(nullValue())
        model.add none(int32)
      of 2:
        if model.len > 0:
          let i = r.rand(model.len - 1)
          reArr.delete(i)
          model.delete(i)
      of 3:
        if model.len > 0:
          let i = r.rand(model.len - 1)
          let v = int32(r.rand(3))
          reArr[i] = toValue(v)
          model[i] = some(v)
      else:
        discard
      check reArr.len == model.len
      for i in 0 ..< model.len:
        if model[i].isNone:
          check reArr.isNull(i)
        else:
          check reArr[i].intVal == model[i].get
