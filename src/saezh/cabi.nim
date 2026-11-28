## Arrow C data interface structures (Arrow C Data Interface, ABI-stable).

type
  ArrowSchema* {.bycopy.} = object
    ## C Data Interface schema node (ABI-stable; mirrors `struct ArrowSchema`).
    ##
    ## `format` is an Arrow format string, `metadata` the encoded key/value
    ## block, `release` the producer callback that frees this node and its
    ## children (and must be called exactly once).
    format*: cstring
    name*: cstring
    metadata*: cstring
    flags*: int64
    nChildren*: int64
    children*: ptr UncheckedArray[ptr ArrowSchema]
    dictionary*: ptr ArrowSchema
    release*: proc (s: ptr ArrowSchema) {.cdecl, gcsafe, raises: [].}
    privateData*: pointer

  ArrowArray* {.bycopy.} = object
    ## C Data Interface array node (ABI-stable; mirrors `struct ArrowArray`).
    ##
    ## `buffers` holds raw pointers in Arrow's per-layout order and `nullCount`
    ## may be `-1`, meaning "the consumer should compute it".
    length*: int64
    nullCount*: int64
    offset*: int64
    nBuffers*: int64
    nChildren*: int64
    buffers*: ptr UncheckedArray[pointer]
    children*: ptr UncheckedArray[ptr ArrowArray]
    dictionary*: ptr ArrowArray
    release*: proc (a: ptr ArrowArray) {.cdecl, gcsafe, raises: [].}
    privateData*: pointer

  ArrowArrayStream* {.bycopy.} = object
    ## C Stream Interface node: one schema plus a sequence of batch arrays.
    ##
    ## Callbacks return a POSIX error code (`0` on success); `getLastError`
    ## supplies the message for the most recent failure.
    getSchema*: proc (s: ptr ArrowArrayStream, o: ptr ArrowSchema): cint {.cdecl, gcsafe, raises: [].}
    getNext*: proc (s: ptr ArrowArrayStream, o: ptr ArrowArray): cint {.cdecl, gcsafe, raises: [].}
    getLastError*: proc (s: ptr ArrowArrayStream): cstring {.cdecl, gcsafe, raises: [].}
    release*: proc (s: ptr ArrowArrayStream) {.cdecl, gcsafe, raises: [].}
    privateData*: pointer

  ArrowFlag* = enum
    ## Schema flags as a bitmask: bit `1 shl ord(flag)` in `ArrowSchema.flags`.
    afDictionaryOrdered, afNullable, afMapKeysSorted

proc toFlagBits*(f: set[ArrowFlag]): int64 =
  ## Encodes a flag set as the Arrow schema flags bitmask.
  result = 0
  for flag in f:
    result = result or (1'i64 shl ord(flag))

proc toFlagSet*(bits: int64): set[ArrowFlag] =
  ## Decodes an Arrow schema flags bitmask. Raises `ValueError` for bits outside
  ## the known flag set.
  if bits < 0 or bits > 7:
    raise newException(ValueError, "invalid ArrowFlag bits " & $bits)
  result = {}
  if (bits and 1) != 0:
    result.incl afDictionaryOrdered
  if (bits and 2) != 0:
    result.incl afNullable
  if (bits and 4) != 0:
    result.incl afMapKeysSorted
