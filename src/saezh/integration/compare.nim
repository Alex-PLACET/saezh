## Schema / array comparison producing Sparrow-style diff messages.

import std/[strutils]
import saezh/[types, core, value, ops, array, cabi]

proc flagsStr(f: set[ArrowFlag]): string =
  var parts: seq[string]
  if afDictionaryOrdered in f: parts.add "DICTIONARY_ORDERED"
  if afNullable in f: parts.add "NULLABLE"
  if afMapKeysSorted in f: parts.add "MAP_KEYS_SORTED"
  "[" & parts.join(", ") & "]"

proc schemaDiffInner(prefix: string, actual, expected: Array, compareNames: bool,
                     isRoot: bool): string =
  var diffs: seq[string]
  let actualFmt = format(actual.dataType) &
    (if actual.isDictionary: " (dictionary)" else: "")
  let expectedFmt = format(expected.dataType) &
    (if expected.isDictionary: " (dictionary)" else: "")
  if actualFmt != expectedFmt:
    diffs.add "- format differs: actual=" & actualFmt & " expected=" & expectedFmt
  if compareNames and not isRoot and actual.name != expected.name:
    diffs.add "- name differs: actual=" & actual.name & " expected=" & expected.name
  if actual.metadata != expected.metadata:
    diffs.add "- metadata differs: actual=" & $actual.metadata &
      " expected=" & $expected.metadata
  if actual.flags != expected.flags:
    diffs.add "- flags differ: actual=" & flagsStr(actual.flags) &
      " expected=" & flagsStr(expected.flags)
  if actual.children.len != expected.children.len:
    diffs.add "- children count differs: actual=" & $actual.children.len &
      " expected=" & $expected.children.len
  for i in 0 ..< min(actual.children.len, expected.children.len):
    let childDiff = schemaDiffInner(prefix & " child [" & $i & "]",
                                    actual.children[i], expected.children[i],
                                    compareNames, false)
    if childDiff.len > 0:
      diffs.add childDiff
  if actual.isDictionary and expected.isDictionary:
    let d = schemaDiffInner(prefix & " dictionary", actual.dictionary,
                            expected.dictionary, false, false)
    if d.len > 0:
      diffs.add d
  if diffs.len == 0:
    return ""
  result = prefix & " [" & actual.name & "] differences:\n" & diffs.join("\n")

proc schemaDiff*(prefix: string, actual, expected: Array): string =
  ## Compare schemas (format, names, metadata, flags, children, dictionaries).
  ##
  ## Returns `""` when equal, otherwise a message prefixed with `prefix` that
  ## contains `"mismatch"`-style difference lines.
  schemaDiffInner(prefix, actual, expected, true, true)

proc arrayDiff*(prefix: string, actual, expected: Array): string =
  ## Compare arrays value by value, returning the first difference.
  ##
  ## Returns `""` when equal, otherwise a message prefixed with `prefix` whose
  ## text contains `"mismatch"`.
  if actual.nullCount != expected.nullCount:
    return prefix & ": null count mismatch: imported=" & $actual.nullCount &
      " json=" & $expected.nullCount
  if actual.len != expected.len:
    return prefix & ": length mismatch: imported=" & $actual.len &
      " json=" & $expected.len
  if not sameType(actual, expected):
    return prefix & ": type mismatch: imported=" & format(actual.dataType) &
      " json=" & format(expected.dataType)
  for i in 0 ..< actual.len:
    let a = valueAt(actual, i)
    let b = valueAt(expected, i)
    if not (a == b):
      return prefix & ": value mismatch at index " & $i & ": imported=" &
        $a & " json=" & $b
  ""
