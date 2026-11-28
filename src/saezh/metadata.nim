## Arrow schema metadata encoding (`std::vector<std::pair<std::string,std::string>>` layout).

import ./buffer

proc addInt32(s: var string, v: int32) =
  var x = v
  var bytes: array[sizeof(int32), char]
  copyMem(addr bytes[0], addr x, 4)
  for c in bytes:
    s.add c

proc encodeMetadata*(pairs: openArray[(string, string)]): string =
  ## Native-endian: `int32 count`, then per pair `int32 klen, key, int32 vlen, value`.
  result = ""
  result.addInt32(int32(pairs.len))
  for (k, v) in pairs:
    result.addInt32(int32(k.len))
    result.add k
    result.addInt32(int32(v.len))
    result.add v

proc decodeMetadata*(p: pointer): seq[(string, string)] =
  ## Decodes a metadata block in the `int32 count` + length-prefixed pairs layout.
  ##
  ## `nil` decodes to an empty sequence. Negative counts or lengths raise
  ## `ValueError`; the block is length-prefixed, so payload bytes may contain
  ## NULs and no terminator scan is performed.
  if p == nil:
    return @[]
  let bytes = cast[ptr UncheckedArray[byte]](p)
  var off = 0
  template readInt32(): int32 =
    var x: int32
    copyMem(addr x, offsetPtr(cast[pointer](bytes), off), sizeof(int32))
    off += sizeof(int32)
    x
  let count = readInt32() # LCOV_EXCL_LINE executed; gcov credits it only with -g2 debug info
  if count < 0:
    raise newException(ValueError, "invalid metadata count")
  result = newSeq[(string, string)](count)
  for i in 0 ..< count:
    let klen = readInt32()
    if klen < 0:
      raise newException(ValueError, "invalid metadata key length")
    result[i][0] = newString(klen)
    if klen > 0:
      copyMem(addr result[i][0][0], offsetPtr(cast[pointer](bytes), off), klen)
    off += int(klen)
    let vlen = readInt32()
    if vlen < 0:
      raise newException(ValueError, "invalid metadata value length")
    result[i][1] = newString(vlen)
    if vlen > 0:
      copyMem(addr result[i][1][0], offsetPtr(cast[pointer](bytes), off), vlen)
    off += int(vlen)
