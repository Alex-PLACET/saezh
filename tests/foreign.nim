## Hand-built ArrowArray / ArrowSchema producers with counting releases.
## Memory comes from `allocShared0`, so it is not tracked by `bytesAllocated`.

import saezh

const
  EIO_TEST* = cint(5)
    ## POSIX `EIO`, used by the failing-stream fixture.
  EINVAL_TEST* = cint(22)
    ## POSIX `EINVAL`, the code the stream callbacks return on bad arguments.

var foreignArrayReleases* = 0
var foreignSchemaReleases* = 0

proc resetForeignCounters*() =
  ## Zeroes both release counters before a test that asserts on them.
  foreignArrayReleases = 0
  foreignSchemaReleases = 0

proc countingArrayRelease(a: ptr ArrowArray) {.cdecl, gcsafe, raises: [].} =
  inc foreignArrayReleases
  # The producer owns all the backing memory: undo `makeForeign*`.
  if a.children != nil:
    for i in 0 ..< int(a.nChildren):
      let c = a.children[i]
      if c != nil:
        if c.release != nil:
          c.release(c)
        deallocShared(c)
    deallocShared(a.children)
    a.children = nil
  if a.dictionary != nil:
    if a.dictionary.release != nil:
      a.dictionary.release(a.dictionary)
    deallocShared(a.dictionary)
    a.dictionary = nil
  if a.buffers != nil:
    # `nBuffers` may have been corrupted by a negative test; the fixture always
    # allocates exactly four slots. `makeForeignInt32` records its own
    # allocations in slots 0..1, so free those regardless of the field.
    if a.privateData != nil:
      # Raw allocation record (set by `makeForeignInt32`), independent of any
      # negative test tampering with the public slots.
      let raw = cast[ptr UncheckedArray[pointer]](a.privateData)
      for i in 0 ..< 2:
        if raw[i] != nil:
          deallocShared(raw[i])
          raw[i] = nil
      deallocShared(a.privateData)
      a.privateData = nil
    else:
      for i in 0 ..< int(a.nBuffers):
        if a.buffers[i] != nil:
          deallocShared(a.buffers[i])
          a.buffers[i] = nil
    deallocShared(a.buffers)
    a.buffers = nil

proc countingSchemaRelease(s: ptr ArrowSchema) {.cdecl, gcsafe, raises: [].} =
  inc foreignSchemaReleases
  if s.format != nil:
    deallocShared(cast[pointer](s.format))
    s.format = nil
  if s.name != nil:
    deallocShared(cast[pointer](s.name))
    s.name = nil
  if s.metadata != nil:
    deallocShared(cast[pointer](s.metadata))
    s.metadata = nil
  if s.children != nil:
    for i in 0 ..< int(s.nChildren):
      let c = s.children[i]
      if c != nil:
        if c.release != nil:
          c.release(c)
        deallocShared(c)
    deallocShared(s.children)
    s.children = nil

proc makeSchema*(fmt: string, nChildren = 0, flags = 0'i64): ArrowSchema =
  result.format = cast[cstring](allocShared0(fmt.len + 1))
  copyMem(result.format, unsafeAddr fmt[0], fmt.len)
  result.flags = flags
  if nChildren > 0:
    result.children = cast[ptr UncheckedArray[ptr ArrowSchema]](
      allocShared0(sizeof(ptr ArrowSchema) * nChildren))
    result.nChildren = nChildren
  result.release = countingSchemaRelease

proc makeForeignInt32*(values: openArray[int32], nulls: openArray[int] = [],
                       offset = 0, nullCount = -1): ArrowArray =
  ## Produces an int32 array with `offset` leading values before the logical ones.
  let total = offset + values.len
  let data = allocShared0(sizeof(int32) * max(total, 1))
  let p = cast[ptr UncheckedArray[int32]](data)
  for i in 0 ..< total:
    p[i] = if i < offset: int32(100 + i) else: values[i - offset]
  var bmp: pointer
  if nulls.len > 0:
    let bytes = (total + 7) shr 3
    bmp = allocShared0(bytes)
    for i in 0 ..< bytes * 8:
      setBit(bmp, i, true)
    for n in nulls:
      setBit(bmp, offset + n, false)
  # Four slots so a negative test may raise `nBuffers` without overrunning.
  let table = cast[ptr UncheckedArray[pointer]](allocShared0(
    sizeof(pointer) * 4))
  table[0] = bmp
  table[1] = data
  result.buffers = table
  result.nBuffers = 2
  # Remember the raw allocations so `release` can free them even if a negative
  # test nils a public slot.
  let raw = cast[ptr UncheckedArray[pointer]](allocShared0(sizeof(pointer) * 2))
  raw[0] = bmp
  raw[1] = data
  result.privateData = raw
  result.length = int64(values.len)
  result.offset = int64(offset)
  result.nullCount = if nullCount < 0:
    if nulls.len > 0: int64(nulls.len) else: 0'i64
  else:
    int64(nullCount)
  result.release = countingArrayRelease

proc makeForeignListInt16*(sizes: openArray[int]): ArrowArray =
  var acc = 0
  let childLen = block:
    for s in sizes:
      acc += s
    acc
  let childData = allocShared0(sizeof(int16) * max(childLen, 1))
  let cp = cast[ptr UncheckedArray[int16]](childData)
  for i in 0 ..< childLen:
    cp[i] = int16(i)
  let childTable = cast[ptr UncheckedArray[pointer]](allocShared0(
    sizeof(pointer) * 2))
  childTable[0] = nil
  childTable[1] = childData
  let child = cast[ptr ArrowArray](allocShared0(sizeof(ArrowArray)))
  child.buffers = childTable
  child.nBuffers = 2
  child.length = int64(childLen)
  child.release = countingArrayRelease
  let offs = allocShared0(sizeof(int32) * (sizes.len + 1))
  let op = cast[ptr UncheckedArray[int32]](offs)
  op[0] = 0
  for i, s in sizes:
    op[i + 1] = op[i] + int32(s)
  let table = cast[ptr UncheckedArray[pointer]](allocShared0(
    sizeof(pointer) * 2))
  table[0] = nil
  table[1] = offs
  let childSlot = cast[ptr UncheckedArray[ptr ArrowArray]](allocShared0(
    sizeof(ptr ArrowArray)))
  childSlot[0] = child
  result.buffers = table
  result.nBuffers = 2
  result.children = childSlot
  result.nChildren = 1
  result.length = int64(sizes.len)
  result.release = countingArrayRelease

proc makeForeignStream*(schemaFmt: string, batches: seq[ArrowArray],
                        failAt = -1,
                        errMsg = ""): ArrowArrayStream =
  ## A stream handing out `batches`; fails at index `failAt` with `errMsg`.
  type StreamState = object
    schemaFmt: string
    batches: seq[ArrowArray]
    next: int
    failAt: int
    errMsg: string
  var st = cast[ptr StreamState](allocShared0(sizeof(StreamState)))
  st.schemaFmt = schemaFmt
  st.batches = batches
  st.failAt = failAt
  st.errMsg = errMsg
  result.privateData = st
  result.getSchema = proc (s: ptr ArrowArrayStream, o: ptr ArrowSchema): cint
      {.cdecl, gcsafe, raises: [].} =
    let st = cast[ptr StreamState](s.privateData)
    o[] = makeSchema(st.schemaFmt)
    0
  result.getNext = proc (s: ptr ArrowArrayStream, o: ptr ArrowArray): cint
      {.cdecl, gcsafe, raises: [].} =
    let st = cast[ptr StreamState](s.privateData)
    if st.next == st.failAt:
      return EIO_TEST
    if st.next >= st.batches.len:
      o[] = ArrowArray()
      return 0
    o[] = st.batches[st.next]
    st.batches[st.next] = ArrowArray()
    inc st.next
    0
  result.getLastError = proc (s: ptr ArrowArrayStream): cstring
      {.cdecl, gcsafe, raises: [].} =
    let st = cast[ptr StreamState](s.privateData)
    if st.errMsg.len == 0:
      return nil
    cast[cstring](cast[pointer](unsafeAddr st.errMsg[0]))
  result.release = proc (s: ptr ArrowArrayStream)
      {.cdecl, gcsafe, raises: [].} =
    let st = cast[ptr StreamState](s.privateData)
    for b in st.batches:
      if b.release != nil:
        b.release(unsafeAddr b)
    st.batches = @[]
    st.errMsg = ""
    deallocShared(st)
    s.release = nil

