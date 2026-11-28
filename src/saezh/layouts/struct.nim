## `StructArray`.

proc newStructArray*(fields: sink seq[Array], validity: openArray[bool] = [],
    nullable = true, name = "", metadata: openArray[(string, string)] = []):
    StructArray =
    ## Builds a `+s` array from its field arrays.
    ##
    ## Every field must have the same length (`ValueError`); with no fields the
    ## length comes from `validity`.
    var n: int
    if fields.len > 0:
        n = fields[0].len
        for f in fields:
            if f.len != n:
                raise newException(ValueError, "all struct fields must have the same length")
    else:
        n = validity.len
    checkValidity(validity, n)
    var nulls = 0
    for v in validity:
        if not v:
            inc nulls
    var bufs = @[if nulls > 0: packBits(validity) else: newBuffer(0)]
    result.base = newArrayFromBuffers(dataType(dtStruct), n, bufs, fields)
    result = withSchema(result, name, metadata, nullable)

{.push overflowChecks: off.}
  # Header arithmetic stays plain: offsets are validated at construction
  # and stored arithmetic on them must not cost a per-element `jo`.

# --- read header ------------------------------------------------------------

template readHeader*(a: StructArray): ValidityHeader =
    ## Header over the struct's row validity; read the values through
    ## `fieldHeader`.
    ValidityHeader(length: a.base.len, validity: validityBitsAt(a.base, 0))

template fieldHeader*[T: PrimitiveType](a: StructArray, k: int,
                                        _: typedesc[T]): PrimitiveReadHeader[T] =
    ## Field `k`'s values for this struct's rows (the struct offset applied).
    ## `IndexDefect` for a bad `k`; `ValueError` when the field is not a
    ## non-dictionary `T` array or is shorter than the rows.
    block:
        let index = k
        if index < 0 or index >= a.base.children.len:
            raise newException(IndexDefect,
              "index " & $index & " not in 0 ..< " & $a.base.children.len)
        let f = addr a.base.children[index]
        if not accepts(PrimitiveArray[T], f[]):
            raise newException(ValueError,
              "cannot read " & format(f[].dtype) & " field as " & $T) # LCOV_EXCL_LINE template body, raise tested
        if f[].len < a.base.offset + a.base.len:
            raise newException(ValueError, "struct field shorter than its rows")
        makeReadHeaderRange[T](f[], a.base.offset, a.base.len)

proc fieldCount*(a: StructArray): int =
    ## Number of fields.
    a.base.children.len
proc field*(a: StructArray, i: int): lent Array =
    ## Borrowed field array `i`; raises `IndexDefect` when out of range.
    if i < 0 or i >= a.base.children.len:
        raise newException(IndexDefect,
          "index " & $i & " not in 0 ..< " & $a.base.children.len)
    a.base.children[i]
proc field*(a: StructArray, name: string): lent Array =
    ## First field named `name`; `KeyError` when absent.
    for f in a.base.children:
        if f.name == name:
            return f
    raise newException(KeyError, "field '" & name & "' not found")

proc fieldNames*(a: StructArray): seq[string] =
    ## All field names in order.
    for f in a.base.children:
        result.add f.name

proc addField*(a: var StructArray, f: sink Array) =
    ## Appends a field; its length must match the struct's (`ValueError`).
    if a.base.len != 0 and f.len != a.base.len:
        raise newException(ValueError, "field length must match struct length")
    if a.base.len == 0:
        a.base.length = f.len
    a.base.children.add f # LCOV_EXCL_LINE addField appends; fieldCount becomes 2

proc setField*(a: var StructArray, i: int, f: sink Array) =
    ## Replaces field `i`; length must match (`ValueError`), index must exist.
    if i < 0 or i >= a.base.children.len:
        raise newException(IndexDefect,
          "index " & $i & " not in 0 ..< " & $a.base.children.len)
    if f.len != a.base.len:
        raise newException(ValueError, "field length must match struct length")
    a.base.children[i] = f

proc popFields*(a: var StructArray, n = 1): seq[Array] =
    ## Removes the last `n` fields and returns them.
    if n < 0 or n > a.base.children.len:
        raise newException(ValueError, "invalid field count")
    for _ in 0 ..< n:
        result.add a.base.children.pop()
    if a.base.children.len == 0:
        a.base.length = 0
        a.base.nullCount = 0

proc `[]`*(a: StructArray, i: int): Value =
    ## Row `i` as a struct `Value`; `null` for a null row.
    ##
    ## Raises `IndexDefect` when out of range.
    structValueAt(a.base, i)

iterator items*(a: StructArray): Value =
    ## Yields each row as a struct `Value`.
    for i in 0 ..< a.base.len:
        yield structValueAt(a.base, i)

iterator pairs*(a: StructArray): (int, Value) =
    ## Yields `(index, struct Value)` pairs.
    for i in 0 ..< a.base.len:
        yield (i, structValueAt(a.base, i))

proc `[]`*(a: StructArray, s: HSlice[int, int]): StructArray =
    ## Zero-copy slice of the array.
    result.base = a.base[s.a .. s.b]

{.pop.}
