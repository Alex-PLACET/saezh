## Arrow C Stream Interface.

import std/[options]
import saezh/[cabi, core, array, c_data]

const EINVAL = cint(22)
  ## POSIX `EINVAL`, returned for a malformed call or a producer failure.

type
  StreamPrivate = object
    ## Stream state behind an exported `ArrowArrayStream`; freed on release.
    schema: Array
    batches: seq[Array]
    next: int
    lastError: string

proc recordError(s: ptr ArrowArrayStream, msg: string) =
  ## Records `msg` as the stream's last error, ignoring allocation failure.
  try:
    cast[ptr StreamPrivate](s.privateData).lastError = msg # LCOV_EXCL_LINE folded into its callbacks, whose calls are counted
  except CatchableError:
    discard

proc getSchemaCb(s: ptr ArrowArrayStream, o: ptr ArrowSchema): cint {.cdecl,
    gcsafe, raises: [].} =
  if s == nil or s.privateData == nil or o == nil:
    return EINVAL
  try:
    let p = cast[ptr StreamPrivate](s.privateData)
    o[] = exportArrowSchema(p.schema)
    0
  except CatchableError as e:
    recordError(s, e.msg)
    EINVAL

proc getNextCb(s: ptr ArrowArrayStream, o: ptr ArrowArray): cint {.cdecl,
    gcsafe, raises: [].} =
  if s == nil or s.privateData == nil or o == nil:
    return EINVAL
  try:
    let p = cast[ptr StreamPrivate](s.privateData)
    if p.next >= p.batches.len:
      o[] = ArrowArray()
      return 0
    o[] = exportArrowArray(p.batches[p.next])
    inc p.next
    0
  except CatchableError as e:
    recordError(s, e.msg)
    EINVAL

proc getLastErrorCb(s: ptr ArrowArrayStream): cstring {.cdecl, gcsafe, raises: [].} =
  if s == nil or s.privateData == nil:
    return nil
  let p = cast[ptr StreamPrivate](s.privateData)
  if p.lastError.len == 0:
    return nil
  cast[cstring](cast[pointer](unsafeAddr p.lastError[0]))

proc releaseStreamCb(s: ptr ArrowArrayStream) {.cdecl, gcsafe, raises: [].} =
  if s == nil or s.release == nil:
    return
  if s.privateData != nil:
    let p = cast[ptr StreamPrivate](s.privateData)
    try:
      reset(p.schema)
      reset(p.batches)
      reset(p.lastError)
    except CatchableError:
      discard
    deallocShared(p)
    s.privateData = nil
  s.getSchema = nil
  s.getNext = nil
  s.getLastError = nil
  s.release = nil

proc exportArrowStream*(schema: Array, batches: sink seq[
    Array]): ArrowArrayStream =
  ## Export a schema and its batches as an owning `ArrowArrayStream`.
  ##
  ## Raises `ValueError` if any batch does not `sameType` the schema. The
  ## returned struct owns `batches`, which are moved (not copied) into it.
  for b in batches:
    if not sameType(schema, b):
      raise newException(ValueError,
        "incompatible schema when adding array to ArrowArrayStream")
  let p = cast[ptr StreamPrivate](allocShared0(sizeof(StreamPrivate)))
  p.schema = schema
  p.batches = batches
  p.next = 0
  result.getSchema = getSchemaCb
  result.getNext = getNextCb
  result.getLastError = getLastErrorCb
  result.release = releaseStreamCb
  result.privateData = p

type
  ArrowStreamReader* = object
    ## Move-only reader over an imported `ArrowArrayStream`.
    ##
    ## Owns the stream and releases it on destruction; copying is a compile
    ## error. `schema` is fetched lazily and cached, `next` walks the batches.
    stream: ArrowArrayStream
    haveSchema: bool
    cachedSchema: ArrowSchema
    released: bool

proc `=destroy`(r: var ArrowStreamReader) =
  if not r.released:
    if r.haveSchema:
      if r.cachedSchema.release != nil:
        r.cachedSchema.release(addr r.cachedSchema)
      r.haveSchema = false
    if r.stream.release != nil:
      r.stream.release(addr r.stream)
    r.released = true

proc `=copy`(dst: var ArrowStreamReader, src: ArrowStreamReader) {.error.}
proc `=dup`(src: ArrowStreamReader): ArrowStreamReader {.error.}

proc importArrowStream*(s: var ArrowArrayStream): ArrowStreamReader =
  ## Take ownership of `s`, leaving it reset.
  ##
  ## Raises `ValueError` if `s` was already released. The returned reader
  ## releases the stream when it dies.
  if s.release == nil:
    raise newException(ValueError, "cannot import a released ArrowArrayStream")
  result.stream = s
  s = ArrowArrayStream()
  result.released = false
  result.haveSchema = false

proc lastErrorText(s: ptr ArrowArrayStream): string =
  if s.getLastError != nil:
    let msg = s.getLastError(s)
    if msg != nil:
      return $msg
  ""

proc raiseStreamError(s: ptr ArrowArrayStream, code: cint) {.noreturn.} =
  ## Surfaces a producer's error code as `IOError`, using its own message when
  ## it supplies one.
  let msg = lastErrorText(s)
  raise newException(IOError, if msg.len > 0: msg else: "error code " & $code)

proc schema*(r: var ArrowStreamReader): Array =
  ## Return the stream's schema as a borrowed (non-owning) template array.
  ##
  ## Fetched from the producer on first call and cached; later calls reuse it.
  ## Raises `IOError` if `get_schema` is missing or fails.
  if r.haveSchema:
    return importArrowSchemaView(addr r.cachedSchema)
  if r.stream.getSchema == nil:
    raise newException(IOError, "stream has no get_schema callback")
  var outSchema: ArrowSchema
  let code = r.stream.getSchema(addr r.stream, addr outSchema)
  if code != 0:
    raiseStreamError(addr r.stream, code)
  r.cachedSchema = outSchema
  r.haveSchema = true
  result = importArrowSchemaView(addr r.cachedSchema)

proc next*(r: var ArrowStreamReader): Option[Array] =
  ## Fetch the next batch, or `none` once the stream is exhausted.
  ##
  ## A non-zero producer code surfaces as `IOError` carrying the producer's
  ## last error, or `"error code <n>"` when it supplies none.
  if r.stream.getNext == nil:
    raise newException(IOError, "stream has no get_next callback")
  var outArray: ArrowArray
  let code = r.stream.getNext(addr r.stream, addr outArray)
  if code != 0:
    raiseStreamError(addr r.stream, code)
  if outArray.release == nil:
    return none(Array)
  var schemaArr = exportArrowSchema(r.schema)
  result = some(importArrowArray(outArray, schemaArr))
  if schemaArr.release != nil:
    schemaArr.release(addr schemaArr)

iterator items*(r: var ArrowStreamReader): Array =
  ## Yield every remaining batch, stopping at end of stream.
  while true:
    let n = r.next()
    if n.isNone:
      break
    yield n.get
