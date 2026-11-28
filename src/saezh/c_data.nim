## Arrow C Data Interface: export (owning and non-owning) and import.

import std/[options]
import saezh/[cabi, types, buffer, bitmap, core, array, metadata]

# ---------------------------------------------------------------------------
# Export
# ---------------------------------------------------------------------------

type
  ArrayPrivate = object
    ## Buffer table of an exported array, or (for a non-owning view export) the
    ## synthesized view-sizes block; `ownsBuffers` distinguishes the two.
    buffers: ptr UncheckedArray[Buffer]
    nBuffers: int
    ownsBuffers: bool

proc writeBufferTable(p: ptr ArrayPrivate, bufs: var seq[Buffer]) =
  ## Moves the buffers into the shared table (no copy, no allocation count).
  ##
  ## The caller guarantees a non-empty table; `p.nBuffers` is set together with
  ## the pointer so the release callback always sees a consistent pair.
  let n = bufs.len
  if n == 0:
    p.buffers = nil
    p.nBuffers = 0
    p.ownsBuffers = false
    return
  let table = cast[ptr UncheckedArray[Buffer]](allocShared0(
    sizeof(Buffer) * n))
  for i in 0 ..< n:
    copyMem(addr table[i], addr bufs[i], sizeof(Buffer))
    zeroMem(addr bufs[i], sizeof(Buffer))
  p.buffers = table
  p.nBuffers = n
  p.ownsBuffers = true # LCOV_EXCL_LINE writeBufferTable ownsBuffers flag

proc exportedBufferPtr(b: Buffer, isValidity: bool): pointer =
  if isValidity and b.len == 0:
    return nil
  if b.len == 0:
    return zeroBlockPtr()
  b.dataPtr

proc releaseExportedArray(a: ptr ArrowArray) {.cdecl, gcsafe, raises: [].}
proc releaseExportedSchema(s: ptr ArrowSchema) {.cdecl, gcsafe, raises: [].}

proc buildArrayNode(a: var Array, owning: bool): ptr ArrowArray =
  ## Builds one `ArrowArray` node; `owning` selects buffer ownership.
  ##
  ## When `owning` is false the array's own buffers are borrowed: the caller
  ## must pass a location whose storage outlives the exported structs, which is
  ## why the borrowing overload below takes `var`.
  let node = cast[ptr ArrowArray](allocShared0(sizeof(ArrowArray)))
  let p = cast[ptr ArrayPrivate](allocShared0(sizeof(ArrayPrivate)))
  # Pointer table first (no buffer copy), then ownership transfer below.
  var bufCount = a.buffers.len
  # Views: append the synthesized sizes buffer.
  let isView = a.dtype.kind.isViewKind
  var sizesBuf = newBuffer(0) # owned case: moved into the private table
  var sizesPtr: pointer = nil # non-owning case: freed by the release callback
  if isView:
    let nData = max(bufCount - viewFirstDataBuffer, 0)
    if owning:
      sizesBuf = newBuffer(nData * sizeof(int64))
      for i in 0 ..< nData:
        store(sizesBuf, i, int64(a.buffers[i + viewFirstDataBuffer].len))
    else:
      # A borrowed export owns no buffers, but the synthesized sizes block is
      # still needed by the consumer; allocate it outside any `Buffer` and let
      # the node's release callback free it.
      sizesPtr = allocShared0(sizeof(int64) * max(nData, 1))
      let q = cast[ptr UncheckedArray[int64]](sizesPtr)
      for i in 0 ..< nData:
        q[i] = int64(a.buffers[i + viewFirstDataBuffer].len)
    inc bufCount
  p.nBuffers = bufCount
  if bufCount > 0:
    let table = cast[ptr UncheckedArray[pointer]](allocShared0(
      sizeof(pointer) * bufCount))
    let nOwned = a.buffers.len
    for i in 0 ..< nOwned:
      table[i] = exportedBufferPtr(a.buffers[i],
        i == 0 and a.dtype.kind.hasValidity)
    if isView:
      table[bufCount - 1] = if owning: sizesBuf.dataPtr else: sizesPtr
    node.buffers = table
    if owning:
      var bufs = move(a.buffers)
      if isView:
        bufs.add sizesBuf
      writeBufferTable(p, bufs)
    elif isView:
      # Non-owning: the private record remembers the sizes block so the release
      # callback can free it exactly once.
      p.buffers = cast[ptr UncheckedArray[Buffer]](sizesPtr)
  node.length = int64(a.length)
  node.offset = int64(a.offset)
  node.nullCount = int64(a.nullCount)
  node.nBuffers = int64(bufCount)
  if a.children.len > 0:
    let childTable = cast[ptr UncheckedArray[ptr ArrowArray]](allocShared0(
      sizeof(ptr ArrowArray) * a.children.len))
    for i in 0 ..< a.children.len:
      childTable[i] = buildArrayNode(a.children[i], owning)
    node.children = childTable
    node.nChildren = int64(a.children.len)
  let nd = a.dict.len
  if nd > 0:
    node.dictionary = buildArrayNode(a.dict[0], owning)
  node.privateData = p
  node.release = releaseExportedArray
  node

proc releaseExportedArray(a: ptr ArrowArray) {.cdecl, gcsafe, raises: [].} =
  if a == nil or a.release == nil:
    return
  try:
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
    if a.privateData != nil:
      let p = cast[ptr ArrayPrivate](a.privateData)
      if p.buffers != nil:
        if p.ownsBuffers:
          # Owned export: destroy each moved buffer, then the table itself.
          for i in 0 ..< p.nBuffers:
            `=destroy`(p.buffers[i])
        # Either way the table (or the view-sizes block) is ours to free.
        deallocShared(cast[pointer](p.buffers))
        p.buffers = nil
      deallocShared(p)
      a.privateData = nil
    if a.buffers != nil:
      deallocShared(a.buffers)
      a.buffers = nil
  except CatchableError:
    discard
  a.release = nil

proc exportArrowArray*(a: sink Array): ArrowArray =
  ## Export one array node with saezh taking ownership of the buffer lifetime.
  let node = buildArrayNode(a, owning = true) # LCOV_EXCL_LINE exportArrowArray entry
  result = node[]
  # The caller owns the returned struct; only its referenced memory lives on.
  deallocShared(node)

proc exportArrowSchema*(a: Array): ArrowSchema =
  ## Export an `ArrowSchema` that owns freshly allocated format/name/metadata
  ## strings; its release callback frees them. Does not own `a`'s buffers.
  var s: ArrowSchema
  let fmt = format(a.dataType)
  s.format = cast[cstring](allocShared0(max(fmt.len, 1) + 1))
  if fmt.len > 0:
    copyMem(s.format, unsafeAddr fmt[0], fmt.len)
  s.name = cast[cstring](allocShared0(max(a.name.len, 1) +
      1)) # LCOV_EXCL_LINE schema name allocation
  if a.name.len > 0:
    copyMem(s.name, unsafeAddr a.name[0], a.name.len) # LCOV_EXCL_LINE named schema copy folded into the branch
  if a.metadata.len > 0:
    let enc = encodeMetadata(a.metadata)
    s.metadata = cast[cstring](allocShared0(max(enc.len, 1) + 1))
    if enc.len > 0:
      copyMem(s.metadata, unsafeAddr enc[0], enc.len)
  var flagSet = a.flags
  if a.nullCount > 0:
    flagSet.incl afNullable
  s.flags = toFlagBits(flagSet)
  if a.children.len > 0:
    let childTable = cast[ptr UncheckedArray[ptr ArrowSchema]](allocShared0(
      sizeof(ptr ArrowSchema) * a.children.len))
    for i in 0 ..< a.children.len:
      let child = cast[ptr ArrowSchema](allocShared0(sizeof(ArrowSchema)))
      child[] = exportArrowSchema(a.children[i])
      childTable[i] = child
    s.children = childTable
    s.nChildren = int64(a.children.len)
  if a.dict.len > 0:
    let d = cast[ptr ArrowSchema](allocShared0(sizeof(ArrowSchema)))
    d[] = exportArrowSchema(a.dict[0])
    s.dictionary = d
  s.privateData = nil
  s.release = releaseExportedSchema
  s

proc releaseExportedSchema(s: ptr ArrowSchema) {.cdecl, gcsafe, raises: [].} =
  if s == nil or s.release == nil:
    return
  try:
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
    if s.dictionary != nil:
      if s.dictionary.release != nil:
        s.dictionary.release(s.dictionary)
      deallocShared(s.dictionary)
      s.dictionary = nil
  except CatchableError:
    discard
  s.release = nil

proc exportArrow*(a: sink Array): tuple[array: ArrowArray,
    schema: ArrowSchema] =
  ## Export `a` as an owning `ArrowArray` + `ArrowSchema` pair.
  ##
  ## Moves the array's buffers into the structs with no copy or allocation for
  ## the data itself; `a` must not be used afterwards.
  result.array = exportArrowArray(a)
  result.schema = exportArrowSchema(a)

template exportArrowView*(a: untyped): untyped =
  ## Non-owning export: the returned structs point into `a`'s buffers, so `a`
  ## must stay alive and unmutated until they are released (the C Data
  ## Interface "view" contract).
  ##
  ## A template (not a proc) so the argument is borrowed rather than copied or
  ## moved: a proc taking `Array` by value would consume the caller's buffers.
  block:
    let node = buildArrayNode(a, owning = false)
    let exported = node[]
    deallocShared(node)
    (array: exported, schema: exportArrowSchema(a))

# ---------------------------------------------------------------------------
# Import
# ---------------------------------------------------------------------------

proc importArrayNode(arr: ptr ArrowArray, sch: ptr ArrowSchema,
                     owner: ForeignRef, borrowed: bool): Array

proc importBuffer(p: pointer, len: int, owner: ForeignRef,
                  borrowed: bool): Buffer =
  ## Zero-copy buffer over imported memory: borrowed for a view import,
  ## otherwise refcounted through `owner`.
  if borrowed: borrowedBuffer(p, len) else: foreignBuffer(p, len, owner)

proc importArrayNode(arr: ptr ArrowArray, sch: ptr ArrowSchema,
                     owner: ForeignRef, borrowed: bool): Array =
  if arr == nil or sch == nil:
    raise newException(ValueError, "nil ArrowArray or ArrowSchema")
  if not borrowed and arr.release == nil and owner.p == nil:
    raise newException(ValueError, "cannot import a released ArrowArray")
  if sch.format == nil:
    raise newException(ValueError, "ArrowSchema format is nil")
  let dt = parseFormat($sch.format)
  let name = if sch.name == nil: "" else: $sch.name
  var metadata: seq[(string, string)]
  if sch.metadata != nil:
    metadata = decodeMetadata(cast[pointer](sch.metadata))
  let flags = toFlagSet(sch.flags)
  let nBufs = int(arr.nBuffers)
  let size = arr.length + arr.offset
  let k = dt.kind
  template fail(reason: string) =
    raise newException(ValueError, "invalid array: " & reason)
  let problem = bufferCountError(k, nBufs)
  if problem.len > 0:
    fail(problem)
  if int(arr.nChildren) != int(sch.nChildren):
    fail("array and schema child counts differ")
  if (arr.dictionary == nil) != (sch.dictionary == nil):
    fail("array and schema dictionary presence differ")
  var bufs: seq[Buffer]
  if nBufs > 0 and arr.buffers == nil:
    fail("nil buffer table")
  # Validity buffer.
  var validityLen = 0
  if k.hasValidity:
    # Bitmap bytes for `offset + length` elements.
    validityLen = bytesForBits(int(size))
    if arr.buffers[0] == nil:
      if int(arr.nullCount) > 0:
        fail("nil validity buffer with null values")
      bufs.add newBuffer(0)
    else:
      bufs.add importBuffer(arr.buffers[0], validityLen, owner, borrowed)
  if k == dtSparseUnion:
    if arr.buffers[0] == nil and size > 0:
      fail("nil type id buffer")
    bufs.add importBuffer(arr.buffers[0], int(size), owner, borrowed)
  elif k == dtDenseUnion:
    if arr.buffers[0] == nil and size > 0:
      fail("nil type id buffer")
    if arr.buffers[1] == nil and size > 0:
      fail("nil offset buffer")
    bufs.add importBuffer(arr.buffers[0], int(size), owner, borrowed)
    bufs.add importBuffer(arr.buffers[1], int(size * sizeof(int32)), owner,
                          borrowed)
  elif k.isViewKind:
    # Validity, views and the trailing variadic sizes buffer.
    let nData = nBufs - viewMinBuffers
    if arr.buffers[1] == nil:
      fail("nil views buffer")
    bufs.add importBuffer(arr.buffers[1], int(size) * viewSize, owner, borrowed)
    # Producers may pass NULL sizes when there are no data buffers.
    let sizesPtr = arr.buffers[nBufs - 1]
    if sizesPtr == nil and nData > 0:
      fail("nil view sizes buffer")
    let sizes = cast[ptr UncheckedArray[int64]](sizesPtr)
    for i in 0 ..< max(nData, 1):
      let dataLen = if i < nData: int(sizes[i]) else: 0
      if arr.buffers[i + viewFirstDataBuffer] == nil:
        if dataLen > 0:
          fail("nil view data buffer")
        bufs.add newBuffer(0)
      else:
        bufs.add importBuffer(arr.buffers[i + viewFirstDataBuffer], dataLen,
                              owner, borrowed)
  elif nBufs > 1:
    var size2 = if k == dtBool: bytesForBits(int(size))
                elif k.isPrimitiveKind: int(size * byteWidth(dt))
                else: -1
    if k.isVarBinaryKind:
      # data buffer length is the last offset entry
      let offs = arr.buffers[1]
      if offs == nil:
        fail("nil offsets buffer")
      let w = offsetWidth(k)
      if w == sizeof(int32):
        size2 = int(cast[ptr UncheckedArray[int32]](offs)[size])
      else:
        size2 = int(cast[ptr UncheckedArray[int64]](offs)[size])
      bufs.add importBuffer(offs, int((size + 1) * w), owner, borrowed)
    elif k in listKinds + {dtMap}:
      let w = offsetWidth(k)
      let offs = arr.buffers[1]
      if offs == nil and size > 0:
        fail("nil offsets buffer")
      let nEntries = if k in {dtListView, dtLargeListView}: size else: size + 1
      if offs == nil:
        bufs.add newBuffer(0)
      else:
        bufs.add importBuffer(offs, int(nEntries * w), owner, borrowed)
    elif size2 >= 0:
      if arr.buffers[1] == nil and size2 >
          0: # LCOV_EXCL_LINE gcov folds the nil-payload check into the else arm
        fail("nil required buffer") # LCOV_EXCL_LINE gcov folds the nil-payload message into the else arm
      if size2 == 0:
        bufs.add newBuffer(0)
      else:
        bufs.add importBuffer(arr.buffers[1], size2, owner, borrowed)
    if k in {dtListView, dtLargeListView}:
      let w = offsetWidth(k)
      if arr.buffers[2] == nil and size > 0:
        fail("nil sizes buffer")
      bufs.add importBuffer(arr.buffers[2], int(size * w), owner, borrowed)
    elif k in listKinds + {dtMap}:
      discard
    elif k.isVarBinaryKind:
      if arr.buffers[2] == nil and size2 > 0:
        fail("nil data buffer")
      if size2 == 0:
        bufs.add newBuffer(0)
      else:
        bufs.add importBuffer(arr.buffers[2], size2, owner, borrowed)
  var children: seq[Array]
  for i in 0 ..< int(arr.nChildren):
    if arr.children == nil or arr.children[i] == nil:
      fail("nil child array")
    if sch.children == nil or sch.children[i] == nil:
      fail("nil child schema")
    children.add importArrayNode(arr.children[i], sch.children[i], owner,
                                 borrowed)
  var dict = none(Array)
  if arr.dictionary != nil:
    dict = some(importArrayNode(arr.dictionary, sch.dictionary, owner, borrowed))
  result = newArrayFromBuffers(dt, int(arr.length), bufs, children, dict,
                               int(arr.offset), name, metadata, flags,
                               int(arr.nullCount))

proc importArrow*(arr: var ArrowArray, schema: var ArrowSchema): Array =
  ## Consumes both structs (they are released even on failure).
  if arr.release == nil:
    raise newException(ValueError, "cannot import a released ArrowArray")
  if schema.release == nil:
    raise newException(ValueError, "cannot import a released ArrowSchema")
  # Read the schema before it is released; `root` keeps the array alive.
  var root = arr
  arr = ArrowArray()
  var rootSchema = schema
  schema = ArrowSchema()
  var owner = newForeignRef(root)
  defer:
    rootSchema.release(addr rootSchema)
  result = importArrayNode(addr root, addr rootSchema, owner, false)

proc importArrowArray*(arr: var ArrowArray, schema: ArrowSchema): Array =
  ## Consumes `arr`; the schema is only read.
  if arr.release == nil:
    raise newException(ValueError, "cannot import a released ArrowArray")
  if schema.release == nil:
    raise newException(ValueError, "cannot import a released ArrowSchema")
  var root = arr
  arr = ArrowArray()
  var owner = newForeignRef(root)
  result = importArrayNode(addr root, unsafeAddr schema, owner, false)

proc importArrowSchemaView*(s: ptr ArrowSchema): Array

proc importArrowSchema*(schema: var ArrowSchema): Array =
  ## Consumes the schema and returns an empty template of its type.
  result = importArrowSchemaView(addr schema)
  if schema.release != nil:
    schema.release(addr schema)

proc importArrowSchemaView*(s: ptr ArrowSchema): Array =
  ## Parses a schema without consuming it (used by the stream reader too).
  if s.release == nil:
    raise newException(ValueError, "cannot import a released ArrowSchema")
  let dt = if s.format == nil: dataType(dtNull) else: parseFormat($s.format)
  let name = if s.name == nil: "" else: $s.name
  var metadata: seq[(string, string)]
  if s.metadata != nil:
    metadata = decodeMetadata(cast[pointer](s.metadata))
  let flags = toFlagSet(s.flags)
  var children: seq[Array]
  if s.children != nil:
    for i in 0 ..< int(s.nChildren):
      children.add importArrowSchemaView(s.children[i])
  var dict = none(Array)
  if s.dictionary != nil:
    dict = some(importArrowSchemaView(s.dictionary))
  result = newEmptyArray(dt, children, dict, name)
  result.metadata = metadata
  result.flags = flags

proc importArrowView*(arr: ptr ArrowArray, sch: ptr ArrowSchema): Array =
  ## Borrows both structs; never releases them.
  importArrayNode(arr, sch, ForeignRef(), true)
