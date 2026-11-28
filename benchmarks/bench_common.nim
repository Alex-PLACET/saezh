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
    ## Payload values repeat every 64 elements.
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

proc isNullAt*(i, density: int): bool {.inline.} =
  ## Deterministic interleaved null pattern shared by every driver. Inline,
  ## like the C++ `is_null_at`, so a timed body pays no call for it.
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
    verifyCases*: bool
    ## Execute each real body once and print its checksum instead of timing it.

const
  fullSizes* = [100, 1000, 10_000, 100_000]
  quickSizes* = [10, 100, 1000]

var
  gConfig: BenchConfig
  gTables: seq[string]

proc config*(): BenchConfig = gConfig

proc sizes*(c = gConfig): seq[int] =
  ## Sizes to run: a small set for `--quick`, Sparrow-like sizes otherwise.
  # 19 distinguishes bool payload parity from presence-only parity.
  if c.verifyCases: @[19]
  elif c.quick: @quickSizes
  else: @fullSizes

proc configure*() =
  ## Parses `--quick`, `--filter`, `--out` and untimed `--verify-cases`.
  var p = initOptParser()
  for kind, key, val in p.getopt():
    if kind != cmdLongOption:
      continue
    case key
    of "quick": gConfig.quick = true
    of "filter": gConfig.filter = val
    of "out": gConfig.outPath = val
    of "verify-cases": gConfig.verifyCases = true
    else: discard

proc rowLine*(size: int, minNs, medNs: float): string =
  ## One table row. Kept out of the `bench` template so its `strformat`
  ## interpolation expands against this proc's locals, not the caller's body.
  &"\n| {size} | {minNs:.1f} | {medNs:.1f} | {medNs / float(max(size, 1)):.2f} |"

proc runs*(name: string): bool =
  ## Whether `name` matches `--filter` (everything runs without a filter).
  gConfig.filter.len == 0 or
    name.toLowerAscii.contains(gConfig.filter.toLowerAscii)

proc nowNs(): int64 = getMonoTime().ticks

template bench*(name: string, sizes: openArray[int],
                prepare, body: untyped, resolve: untyped = nil) =
  ## Prepare the owner and optionally resolve borrowed accessors before timing.
  ## The untyped body expands into one small timing proc per case, like
  ## bench_common_cpp.hpp's `time_case<Body>`: expanded into a large caller,
  ## GCC's frequency estimate can leave the hot loop unaligned, costing up to
  ## ~15 % on identical code. Verify mode executes that same body once.
  if not runs(name):
    discard
  else:
    var table = "\n### " & name & "\n\n" & tableHeader
    for size in sizes:
      let data = prepare(size)
      when typeof(resolve) is typeof(nil):
        let access {.cursor.} = data
      else:
        # Keep `data` alive: resolved headers borrow its storage.
        let access = resolve(data)
      proc timeBody(source: typeof(access), iters: int) {.noinline, gensym.} =
        # A local copy: the sink's volatile store cannot alias it, so its
        # fields stay in registers across iterations.
        let arg {.cursor.} = source
        for _ in 0 ..< iters:
          body(arg)
      if gConfig.verifyCases:
        gSink = 0
        timeBody(access, 1)
        echo name, "\t", size, "\t", gSink
        continue
      timeBody(access, 1)                         # warmup, untimed
      let start = nowNs()
      timeBody(access, 1)
      let single = max(nowNs() - start, 1)
      let iters = max(1, targetNs div single)
      var samples = newSeq[float](repetitions)
      for r in 0 ..< samples.len:
        let t0 = nowNs()
        timeBody(access, iters)
        samples[r] = float(nowNs() - t0) / float(iters)
      samples.sort()
      let med = samples[repetitions div 2]
      table.add rowLine(size, samples[0], med)
    gTables.add table

proc finish*() =
  ## Emits every collected table and, with `--out:<path>`, writes it there too.
  if gConfig.verifyCases:
    return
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
