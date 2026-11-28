## C ABI struct sizes/offsets and schema flag bit packing.

import std/[unittest]
import saezh/[cabi]
import ./helpers

suite "cabi":
  ltest "struct sizes and offsets":
    when sizeof(pointer) == 8:
      check sizeof(ArrowSchema) == 72
      check sizeof(ArrowArray) == 80
      check sizeof(ArrowArrayStream) == 40
      check offsetOf(ArrowSchema, release) == 56
      check offsetOf(ArrowArray, release) == 64

  ltest "flag bits":
    check toFlagBits({}) == 0
    check toFlagBits({afDictionaryOrdered}) == 1
    check toFlagBits({afNullable}) == 2
    check toFlagBits({afMapKeysSorted}) == 4
    check toFlagBits({afDictionaryOrdered, afNullable, afMapKeysSorted}) == 7
    check toFlagSet(7) == {afDictionaryOrdered, afNullable, afMapKeysSorted}
    check toFlagSet(0) == {}
    check toFlagSet(5) == {afDictionaryOrdered, afMapKeysSorted}

  ltest "invalid flags":
    expect ValueError:
      discard toFlagSet(8)
    expect ValueError:
      discard toFlagSet(-1)
