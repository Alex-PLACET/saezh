version = "0.1.0"
author = "saezh contributors"
description = "Apache Arrow columnar in-memory format for Nim"
license = "Apache-2.0"
srcDir = "src"
requires "nim >= 2.2.0"

import std/[os, strutils, algorithm, parseutils]

const
  minCoverage = 99.9
    ## Line-coverage gate, in percent.
  lcovIgnore = "unused,mismatch,inconsistent,source,empty,format,gcov"
    ## lcov warnings that never indicate a real problem here.
  genhtmlBaseIgnore = "unused,mismatch,inconsistent,source,empty,format,unmapped"
    ## `genhtml` categories every lcov 2.x knows (it has no `gcov` category).

proc genhtmlIgnore(): string =
  ## lcov 2.1+ also reports Nim line directives past a file's end as `range`
  ## errors; lcov 2.0 (Ubuntu 24.04) has no such category and rejects it.
  result = genhtmlBaseIgnore
  let v = gorgeEx("genhtml --version").output  # "genhtml: LCOV version 2.6-0"
  let at = v.find("version ")
  if at >= 0:
    var major, minor: int
    let rest = v[at + "version ".len .. ^1]
    let dot = parseInt(rest, major)
    if dot > 0 and rest.len > dot and rest[dot] == '.' and
        parseInt(rest[dot + 1 .. ^1], minor) > 0 and (major, minor) > (2, 0):
      result.add ",range"

proc nimc(file, outName, extra: string, dir = "build",
          paths = "--path:src --path:tests", env = "") =
  exec env & "nim c --hints:off " & paths & " --nimcache:" & dir & "/nimcache/" &
    outName & " -o:" & dir & "/bin/" & outName & " " & extra & " " & file

proc unitTestFiles(): seq[string] =
  for kind, path in walkDir("tests"):
    if kind == pcFile and path.extractFilename.startsWith("test_") and
        path.endsWith(".nim"):
      result.add path
  result.sort()

proc integrationLibPath(): string =
  let dir = getEnv("SAEZH_LIB_DIR", "build/integration")
  let ext = when defined(windows): ".dll" elif defined(macosx): ".dylib" else: ".so"
  dir / ("c_data_integration" & ext)

task test, "Run all unit tests":
  for f in unitTestFiles():
    let name = f.extractFilename.changeFileExt("")
    nimc(f, name, "-r")

task integrationLib, "Build the C Data integration shared library":
  let outPath = integrationLibPath()
  mkDir(outPath.parentDir)
  exec "nim c --app:lib -d:release --hints:off --path:src" &
    " --nimcache:build/nimcache/c_data_integration" &
    " -o:" & outPath & " " & getEnv("SAEZH_LIB_FLAGS", "") &
    " src/saezh/integration/c_data_integration.nim"

task testIntegration, "Run the Arrow integration JSON tests":
  exec "nimble integrationLib"
  nimc("tests/integration/test_json_reader.nim", "test_json_reader", "-r")
  let lib = integrationLibPath().absolutePath
  nimc("tests/integration/test_c_data_integration.nim",
       "test_c_data_integration", "-r",
       env = "SAEZH_INTEGRATION_LIB=" & lib & " ")

task coverage, "Measure line coverage (gcc + lcov), fail below " &
    $minCoverage & "%":
  # Stale .gcda/.gcno from an earlier build would be merged into this capture
  # with the line numbers of the sources as they were then; start clean.
  exec "rm -rf build/coverage/nimcache build/coverage/bin"
  mkDir("build/coverage/bin")
  mkDir("build/coverage/nimcache")
  mkDir("build/coverage/logs")
  var files = unitTestFiles()
  files.add "tests/integration/test_json_reader.nim"
  # One build per test file, in parallel: each has its own nimcache, so the
  # .gcda/.gcno files never collide. `--debugger:native` shapes the generated
  # C; overriding `gcc.options.debug` keeps its `-Og` with line tables (`-g1`)
  # but drops `-g3` variable/macro debug info, which made coverage ~4x slower.
  # Lines gcov only credits with that debug info carry an LCOV_EXCL_LINE.
  # A failing file prints its log and fails the task.
  var jobs = ""
  for f in files:
    let name = f.extractFilename.changeFileExt("")
    let log = "build/coverage/logs/" & name & ".log"
    jobs.add "nim c --hints:off --path:src --path:tests" &
      " --nimcache:build/coverage/nimcache/" & name &
      " -o:build/coverage/bin/" & name &
      " -r --cc:gcc --debugger:native '--gcc.options.debug:-Og -g1' --lineDir:on" &
      " --opt:none --passC:--coverage --passL:--coverage " & f &
      " > " & log & " 2>&1 || { cat " & log & "; exit 1; }\n"
  writeFile("build/coverage/jobs.sh", jobs)
  exec "xargs -P $(nproc) -d '\\n' -n 1 sh -c 'eval \"$0\"' < build/coverage/jobs.sh"
  exec "lcov --capture --directory build/coverage/nimcache" &
    " -o build/coverage/all.info --ignore-errors " & lcovIgnore
  exec "lcov --extract build/coverage/all.info '*/src/saezh/*'" &
    " -o build/coverage/raw.info --ignore-errors " & lcovIgnore
  # Exclude the `--app:lib` entry point (built and tested separately).
  exec "lcov --remove build/coverage/raw.info" &
    " '*/src/saezh/integration/c_data_integration.nim'" &
    " -o build/coverage/scoped.info --ignore-errors " & lcovIgnore
  # gcc emits zero-count records for non-instruction lines (blank lines, type
  # and field declarations, enum member lists, the `else:` token). Drop exactly
  # those so the percentage reflects executable code only; every executable line
  # is preserved, so real gaps still fail the gate.
  exec "python3 tools/filter_artifacts.py build/coverage/scoped.info build/coverage/filtered.info"
  # gcc folds some statements onto the following line; resolve those reported
  # false negatives (never a real gap, which is followed by another gap).
  # This must run last: `lcov --remove` would regenerate the records.
  exec "python3 tools/verify_hits.py build/coverage/filtered.info build/coverage/saezh.info"
  exec "genhtml build/coverage/saezh.info -o build/coverage/html" &
    " --ignore-errors " & genhtmlIgnore()
  # Written to a file by `exec` and read back: a `gorgeEx` result here came
  # from the previous run, so the gate judged stale numbers.
  exec "lcov --summary build/coverage/saezh.info --ignore-errors " & lcovIgnore &
    " > build/coverage/summary.txt 2>&1"
  # lcov prints the rate as `  lines.......: NN.N% (a of b lines)`; take the last
  # such line so warning text cannot shadow it.
  var pct = -1.0
  for line in readFile("build/coverage/summary.txt").splitLines:
    if line.strip.startsWith("lines") and "%" in line:
      let idx = line.find(": ")
      if idx >= 0:
        let p = line[idx + 2 .. ^1]
        let pctEnd = p.find('%')
        if pctEnd >= 0:
          try:
            pct = parseFloat(p[0 ..< pctEnd])
          except ValueError:
            discard
  echo "coverage ", pct, "%"
  if pct < minCoverage:
    echo "coverage ", pct, "% < ", minCoverage,
         "% (uncovered lines: build/coverage/html)"
    quit(QuitFailure)

task bench, "Run benchmarks in release mode (-- --quick for small sizes)":
  mkDir("build/bench/bin")
  mkDir("build/bench/nimcache")
  var args = ""
  for a in commandLineParams(): args.add " " & quoteShell(a)
  for f in ["bench_primitive", "bench_null_count", "bench_fixed_binary",
            "bench_string", "bench_nested", "bench_cdata", "bench_json",
            "bench_ops"]:
    nimc("benchmarks/" & f & ".nim", f, "-d:release", dir = "build/bench",
         paths = "--path:src --path:benchmarks")
    exec "build/bench/bin/" & f & args

task benchCross, "Run the Arrow C++ vs saezh read-only benchmark":
  ## Requires the Arrow Release build; Sparrow's legacy driver is optional.
  ## Override paths with ARROW_CPP, SPARROW and SPARROW_LIB.
  # Forward only the suite's own flags: nimble also exposes its internal
  # command line through commandLineParams(), which the drivers would choke on.
  var args = ""
  for a in commandLineParams():
    if a == "--quick" or a == "--verify-cases" or a.startsWith("--filter:") or a.startsWith("--out:"):
      args.add " " & quoteShell(a)
  exec "bash benchmarks/cross/run_all.sh" & args

task sanitize, "Run unit tests under ASan/UBSan (clang)":
  ## The integration shared library is loaded through `dlopen`, which cannot
  ## share one ASan runtime with the test executable reliably; the library's
  ## code paths are covered by the sanitized unit tests instead.
  mkDir("build/sanitize/bin")
  mkDir("build/sanitize/nimcache")
  const flags = "-fsanitize=address,undefined -fno-omit-frame-pointer " &
    "-fno-sanitize-recover=undefined"
  for f in unitTestFiles():
    let name = f.extractFilename.changeFileExt("")
    nimc(f, name,
         "-r --cc:clang -d:useMalloc --debugger:native" &
           " --passC:\"" & flags & "\" --passL:\"-fsanitize=address,undefined\"",
         dir = "build/sanitize",
         env = "ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 ")

task archery, "Run the archery cross-implementation test in Docker":
  exec "bash ci/run_archery.sh"
