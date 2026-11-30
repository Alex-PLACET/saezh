## Minimal benchmark harness: stdlib timing only, no framework.
##
## Each benchmark executable calls `bench` once per case. A case gives the
## harness a `prepare` closure (input construction, run once per size, untimed)
## and a `body` closure (the measured work). Numbers are medians of five
## repetitions, each sized to run for at least 50 ms, and the loop is kept alive
## by a volatile sink so the C compiler cannot elide it.

import std/[monotimes, strformat, strutils, parseopt, algorithm, os]

const
  repetitions* = 5
    ## Timed repetitions per size; the median is reported.
  targetNs* = 50_000_000
    ## Minimum duration of one repetition, in nanoseconds.
  densities* = [0, 10, 50, 90]
    ## Null densities (percent) every benchmark sweeps.
  densityModulus* = 100
    ## Null-density scale: element `i` is null when `(i * density) mod 100 < density`.
  valueMask* = 0x3f
    ## Payload values repeat every 64 elements, so XOR does not cancel.
  tableHeader* = "| Size | ns/op (min) | ns/op (median) | ns/elem (median) |\n" &
    "|---:|---:|---:|---:|"
    ## Column header every benchmark table shares.

var gSink {.volatile.}: int64

template keep*(x: untyped) =
  ## Consumes a value so the code producing it is not optimised away.
  when x is SomeFloat:
    gSink = gSink xor int64(x)
  elif x is string or x is seq:
    gSink = gSink xor int64(x.len)
  else:
    gSink = gSink xor int64(x)

proc isNullAt*(i, density: int): bool =
  ## Deterministic interleaved null pattern shared by every driver.
  if density <= 0: false
  else: (i * density) mod densityModulus < density

proc validityFor*(n, density: int): seq[bool] =
  ## One validity flag per element for `isNullAt` at `density`.
  result = newSeq[bool](n)
  for i in 0 ..< n:
    result[i] = not isNullAt(i, density)

type
  BenchConfig* = object
    quick*: bool
    filter*: string
    outPath*: string

const
  fullSizes* = [100, 1000, 10_000, 100_000]
  quickSizes* = [10, 100, 1000]

var
  gConfig: BenchConfig
  gTables: seq[string]

proc config*(): BenchConfig = gConfig

proc sizes*(c = gConfig): seq[int] =
  ## Sizes to run: a small set for `--quick`, Sparrow-like sizes otherwise.
  if c.quick: @quickSizes else:
    @fullSizes

proc configure*() =
  ## Parses `--quick`, `--filter:<substring>` and `--out:<path>`.
  var p = initOptParser()
  for kind, key, val in p.getopt():
    if kind != cmdLongOption:
      continue
    case key
    of "quick": gConfig.quick = true
    of "filter": gConfig.filter = val
    of "out": gConfig.outPath = val
    else: discard

proc runs*(name: string): bool =
  ## Whether `name` matches `--filter` (everything runs without a filter).
  gConfig.filter.len == 0 or
    name.toLowerAscii.contains(gConfig.filter.toLowerAscii)

proc nowNs(): int64 = getMonoTime().ticks

proc bench*[T](name: string, sizes: openArray[int],
               prepare: proc(n: int): T {.closure.},
               body: proc(data: T) {.closure.}) =
  ## Times `body(prepare(n))` for every `n` in `sizes`: one untimed warmup, an
  ## iteration count sized from the next run so each repetition lasts >= 50 ms,
  ## then 5 repetitions. Reports min and median ns/op and median ns/elem.
  if not runs(name):
    return
  var table = "\n### " & name & "\n\n" & tableHeader
  for n in sizes:
    let data = prepare(n)
    body(data)                                  # warmup, untimed
    let start = nowNs()
    body(data)
    let single = max(nowNs() - start, 1)
    let iters = max(1, targetNs div single)
    var samples = newSeq[float](repetitions)
    for r in 0 ..< samples.len:
      let t0 = nowNs()
      for _ in 0 ..< iters:
        body(data)
      samples[r] = float(nowNs() - t0) / float(iters)
    samples.sort()
    let med = samples[repetitions div 2]
    table.add &"\n| {n} | {samples[0]:.1f} | {med:.1f} | {med / float(max(n, 1)):.2f} |"
  gTables.add table

proc finish*() =
  ## Emits every collected table and, with `--out:<path>`, writes it there too.
  let text = gTables.join("\n") & "\n"
  echo text
  if gConfig.outPath.len > 0:
    gConfig.outPath.parentDir.createDir()
    writeFile(gConfig.outPath, text)

proc setup*(title: string) =
  ## First line of every benchmark's `main`: parse the CLI, print the title.
  configure()
  gTables.add "## " & title & "\n"
  gTables.add(if gConfig.quick: "Sizes: quick (`--quick`)"
              else: "Sizes: full (100..100 000)")
