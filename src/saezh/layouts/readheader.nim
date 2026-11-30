## Cached read-only payload header shared by mutable and read-only wrappers.
## Included (not imported) so both wrapper families share one scope.

type
  PrimitiveReadHeader*[T: PrimitiveType] = object
    ## Payload pointer plus logical length. `data` already points at logical
    ## element 0 (a sliced array's offset is pre-applied). `bitOffset` is the
    ## sub-byte shift for bit-packed `bool` payloads.
    ##
    ## Trivially copyable, so binding it per element or per call is free —
    ## unlike binding a wrapper that owns an `Array`.
    data*: pointer
    length*: int
    when T is bool:
      bitOffset*: int

proc len*[T: PrimitiveType](h: PrimitiveReadHeader[T]): int {.inline.} =
  ## Logical element count of the header.
  h.length

template makeReadHeader*[T: PrimitiveType](a: Array): PrimitiveReadHeader[T] =
  ## A template: as a proc, `a` (a 184-byte value-semantic `Array`) is copied
  ## into the parameter on every call, which dominated per-element header
  ## construction. Expansion reads the caller's array in place.
  block:
    var h: PrimitiveReadHeader[T]
    h.length = a.len
    if a.len > 0:
      let data = a.buffers[1].dataPtr
      when T is bool:
        h.data = offsetPtr(data, a.offset shr 3)
        h.bitOffset = a.offset and 7
      else:
        h.data = cast[pointer](cast[uint](data) +
          uint(a.offset) * uint(sizeof(T)))
    h

template headerLen*[T: PrimitiveType](h: PrimitiveReadHeader[T]): int =
  ## Kept as an alias so existing call sites read clearly.
  h.length

template readRawAt[T: PrimitiveType](h: PrimitiveReadHeader[T],
                                     index: int): untyped =
  ## Unchecked raw slot read. Callers must have proven `index` is in range.
  when T is bool:
    T(getBit(h.data, cast[int](uint(h.bitOffset) + uint(index))))
  else:
    block:
      var v: T
      copyMem(addr v, cast[pointer](cast[uint](h.data) +
        uint(index) * uint(sizeof(T))), sizeof(T))
      v
