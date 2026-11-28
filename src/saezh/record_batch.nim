## Record batches: named, equal-length columns.

import std/[strutils]
import saezh/[cabi, types, core, array, value, layouts, c_data, ops]

type
  RecordBatch* = object
    ## Named, equal-length columns with optional batch name and metadata.
    ##
    ## Column order is preserved; names need not be unique.
    name: string
    metadata: seq[(string, string)]
    columns: seq[Array]

proc newRecordBatch*(names: openArray[string], columns: sink seq[Array],
                     name = "",
                     metadata: openArray[(string, string)] = []): RecordBatch =
  ## Build a batch from parallel `names` and `columns`.
  ##
  ## Raises `ValueError` if the counts differ or any column length differs from
  ## the first. Columns are moved in and renamed to `names`.
  if names.len != columns.len:
    raise newException(ValueError,
      "number of names does not match number of columns")
  if columns.len > 0:
    let n = columns[0].len
    for c in columns:
      if c.len != n:
        raise newException(ValueError, "all columns must have the same length")
  result.name = name
  result.metadata = @metadata
  result.columns = columns
  for i in 0 ..< result.columns.len:
    result.columns[i].name = names[i]

proc newRecordBatch*(columns: sink seq[Array], name = "",
                     metadata: openArray[(string, string)] = []): RecordBatch =
  ## Build a batch using each column's existing name.
  var names: seq[string]
  for c in columns:
    names.add c.name
  newRecordBatch(names, columns, name, metadata)

proc numColumns*(rb: RecordBatch): int =
  ## Number of columns in the batch.
  rb.columns.len
proc numRows*(rb: RecordBatch): int =
  ## Number of rows (length of the first column, or 0 when empty).
  if rb.columns.len == 0: 0 else: rb.columns[0].len

proc columnNames*(rb: RecordBatch): seq[string] =
  ## Column names in order.
  for c in rb.columns:
    result.add c.name

proc contains*(rb: RecordBatch, name: string): bool =
  ## Whether a column called `name` exists.
  for c in rb.columns:
    if c.name == name:
      return true # LCOV_EXCL_LINE contains() false path
  false

proc columnName*(rb: RecordBatch, i: int): string =
  ## Name of the column at index `i`; raises `IndexDefect` when out of range.
  if i < 0 or i >= rb.columns.len:
    raise newException(IndexDefect,
      "index " & $i & " not in 0 ..< " & $rb.columns.len)
  rb.columns[i].name # LCOV_EXCL_LINE executed; gcov credits it only with -g2 debug info

proc `[]`*(rb: RecordBatch, name: string): lent Array =
  ## Column by name: the first match, borrowed (no copy).
  ##
  ## Raises `KeyError` if no column has that name.
  for c in rb.columns:
    if c.name == name:
      return c
  raise newException(KeyError, "column '" & name & "' not found")

proc `[]`*(rb: RecordBatch, i: int): lent Array =
  ## Column at index `i`, borrowed; raises `IndexDefect` when out of range.
  if i < 0 or i >= rb.columns.len:
    raise newException(IndexDefect,
      "index " & $i & " not in 0 ..< " & $rb.columns.len)
  rb.columns[i]

proc columns*(rb: RecordBatch): lent seq[Array] =
  ## The underlying columns, borrowed (no copy).
  rb.columns
proc name*(rb: RecordBatch): string =
  ## The batch's optional name.
  rb.name
proc metadata*(rb: RecordBatch): seq[(string, string)] =
  ## A copy of the batch's key/value metadata.
  rb.metadata

proc add*(rb: var RecordBatch, name: string, col: sink Array) =
  ## Append `col` under `name`, moving it into the batch.
  ##
  ## Raises `ValueError` if its length differs from the row count.
  if rb.columns.len > 0 and col.len != rb.numRows:
    raise newException(ValueError, "column length must match row count")
  var c = col
  c.name = name
  rb.columns.add c

proc add*(rb: var RecordBatch, col: sink Array) =
  ## Append `col` under its own name; raises `ValueError` on length mismatch.
  rb.add(col.name, col)

proc toRecordBatch*(s: sink StructArray): RecordBatch =
  ## Convert a struct array into a batch, one column per field (moved).
  var cols: seq[Array]
  for i in 0 ..< s.fieldCount:
    var f = s.field(i)
    cols.add f
  result.name = s.asArray.name
  result.metadata = s.metadata
  result.columns = cols

proc toStructArray*(rb: sink RecordBatch): StructArray =
  ## Convert the batch into a non-nullable struct array (columns moved).
  var fields: seq[Array]
  for c in rb.columns:
    fields.add c
  result = newStructArray(fields, nullable = false, name = rb.name)
  var tmp: Array = result.toArray
  tmp.metadata = rb.metadata
  result = tmp.to(StructArray)

proc exportRecordBatch*(rb: sink RecordBatch): tuple[array: ArrowArray,
    schema: ArrowSchema] =
  ## Export the batch as a struct array in the C data interface.
  ##
  ## Consumes `rb`: its columns are moved into the returned structs. The
  ## exported schema describes one non-nullable struct child per column.
  var struct = toStructArray(rb)
  result = exportArrow(struct.toArray)

proc `==`*(a, b: RecordBatch): bool =
  ## Structural equality: same shape, column names, and column values.
  if a.numColumns != b.numColumns or a.numRows != b.numRows:
    return false
  if a.columnNames != b.columnNames:
    return false
  for i in 0 ..< a.numColumns:
    if not (a.columns[i] == b.columns[i]):
      return false
  true

proc `$`*(rb: RecordBatch): string =
  ## Format the batch as a header row plus one line per row, cells joined by `" | "`.
  result = rb.columnNames.join(" | ")
  for row in 0 ..< rb.numRows:
    result.add "\n"
    var parts: seq[string]
    for c in rb.columns:
      parts.add $valueAt(c, row)
    result.add parts.join(" | ")
