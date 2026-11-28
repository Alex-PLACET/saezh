## Arrow schema metadata encoding and decoding.

import std/[unittest]
import saezh/metadata
import ./helpers

suite "metadata":
  ltest "round trip":
    var allPairs: seq[seq[(string, string)]]
    allPairs.add @[]
    var p1 = @[("k", "v")]
    allPairs.add p1
    allPairs.add @[("a", ""), ("", "b")]
    allPairs.add @[("κλειδί", "αξία"), ("k2", "v2")]
    allPairs.add @[("", "")]
    for pairs in allPairs:
      let encoded = encodeMetadata(pairs)
      if pairs.len == 0:
        let decoded = decodeMetadata(if encoded.len ==
            0: nil else: unsafeAddr encoded[0])
        check decoded.len == 0
      else:
        check decodeMetadata(unsafeAddr encoded[0]) == pairs

  ltest "exact bytes":
    var kv: array[1, (string, string)] = [("k", "v")]
    let e = encodeMetadata(kv)
    check e == "\x01\x00\x00\x00\x01\x00\x00\x00k\x01\x00\x00\x00v"

  ltest "nil decodes to empty":
    let empty: seq[(string, string)] = @[]
    check decodeMetadata(nil) == empty
