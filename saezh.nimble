version = "0.1.0"
author = "saezh contributors"
description = "Apache Arrow columnar in-memory format for Nim"
license = "Apache-2.0"
srcDir = "src"
requires "nim >= 2.2.0"

import std/[os, strutils, algorithm, parseutils]

proc sanitizeFlags(prefix, ccflags, ldflags: string): string =
  ## Nim flags that must reach both the C compiler and the linker.
  prefix & " --passC:\"" & ccflags & "\" --passL:\"" & ldflags & "\""

proc nimc(file, outName, extra: string) =
  exec "nim c --hints:off --path:src --path:tests --nimcache:build/nimcache/" &
    outName & " -o:build/bin/" & outName & " " & extra & " " & file

proc testFiles(): seq[string] =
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
  for f in testFiles():
    let name = f.extractFilename.changeFileExt("")
    nimc(f, name, "-r")

task integrationLib, "Build the C Data integration shared library":
  let outPath = integrationLibPath()
  exec "mkdir -p " & outPath.parentDir
  exec "nim c --app:lib -d:release --hints:off --path:src" &
    " --nimcache:build/nimcache/c_data_integration" &
    " -o:" & outPath & " " & getEnv("SAEZH_LIB_FLAGS", "") &
    " src/saezh/integration/c_data_integration.nim"

task testIntegration, "Run the Arrow integration JSON tests":
  exec "nimble integrationLib"
  nimc("tests/integration/test_json_reader.nim", "test_json_reader", "-r")
  let lib = integrationLibPath().absolutePath
  exec "SAEZH_INTEGRATION_LIB=" & lib & " nim c -r --hints:off --path:src --path:tests" &
    " --nimcache:build/nimcache/test_c_data_integration" &
    " -o:build/bin/test_c_data_integration tests/integration/test_c_data_integration.nim"

proc unitTestFiles(): seq[string] =
  for kind, path in walkDir("tests"):
    if kind == pcFile and path.extractFilename.startsWith("test_") and
        path.endsWith(".nim"):
      result.add path
  result.sort()

task coverage, "Measure line coverage (gcc + lcov), fail below 99.9%":
  exec "mkdir -p build/coverage/bin build/coverage/nimcache"
  var files = unitTestFiles()
  files.add "tests/integration/test_json_reader.nim"
  for f in files:
    let name = f.extractFilename.changeFileExt("")
    exec "nim c -r --cc:gcc --debugger:native --lineDir:on --opt:none" &
      " --path:src --path:tests --passC:--coverage --passL:--coverage" &
      " --nimcache:build/coverage/nimcache/" & name &
      " -o:build/coverage/bin/" & name & " " & f
  exec "lcov --capture --directory build/coverage/nimcache" &
    " -o build/coverage/all.info" &
    " --ignore-errors mismatch,inconsistent,source,unused,empty,format,gcov"
  exec "lcov --extract build/coverage/all.info '*/src/saezh/*'" &
    " -o build/coverage/raw.info" &
    " --ignore-errors unused,mismatch,inconsistent,source,empty,format,gcov"
  # Exclude the `--app:lib` entry point (built and tested separately).
  exec "lcov --remove build/coverage/raw.info" &
    " '*/src/saezh/integration/c_data_integration.nim'" &
    " -o build/coverage/scoped.info" &
    " --ignore-errors unused,mismatch,inconsistent,source,empty,format,gcov"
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
    " --ignore-errors source,unmapped,mismatch,inconsistent,empty,format,gcov,range"
  let summary = gorgeEx("lcov --summary build/coverage/saezh.info" &
    " --ignore-errors unused,mismatch,inconsistent,source,empty,format,gcov")
  # lcov prints the rate as `  lines.......: NN.N% (a of b lines)`; take the last
  # such line so warning text cannot shadow it.
  var pct = -1.0
  for line in summary.output.splitLines:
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
  if pct < 99.9:
    echo "coverage ", pct, "% < 99.9% (remaining gaps: tools/unreachable.txt)"
    quit(QuitFailure)

task bench, "Run benchmarks in release mode (-- --quick for small sizes)":
  exec "mkdir -p build/bench/bin build/bench/nimcache"
  var args = ""
  for a in commandLineParams(): args.add " " & quoteShell(a)
  for f in ["bench_primitive", "bench_null_count", "bench_fixed_binary",
            "bench_string", "bench_nested", "bench_cdata", "bench_json",
            "bench_ops"]:
    exec "nim c -d:release --hints:off --path:src --path:benchmarks" &
      " --nimcache:build/bench/nimcache/" & f &
      " -o:build/bench/bin/" & f & " benchmarks/" & f & ".nim"
    exec "build/bench/bin/" & f & args

task benchCross, "Run the three-way read-only benchmark (needs Arrow + Sparrow Release builds)":
  ## Cross-implementation suite: saezh here, plus bench_arrow/bench_sparrow
  ## from benchmarks/cross. Override the C++ checkout paths with ARROW_CPP,
  ## SPARROW and SPARROW_LIB; see benchmarks/RESULTS-cross.md for the Arrow
  ## Release build command.
  # Forward only the suite's own flags: nimble also exposes its internal
  # command line through commandLineParams(), which the drivers would choke on.
  var args = ""
  for a in commandLineParams():
    if a == "--quick" or a.startsWith("--filter:") or a.startsWith("--out:"):
      args.add " " & quoteShell(a)
  exec "bash benchmarks/cross/run_all.sh" & args

task sanitize, "Run unit tests under ASan/UBSan (clang)":
  ## The integration shared library is loaded through `dlopen`, which cannot
  ## share one ASan runtime with the test executable reliably; the library's
  ## code paths are covered by the sanitized unit tests instead.
  exec "mkdir -p build/sanitize/bin build/sanitize/nimcache"
  const flags = "-fsanitize=address,undefined -fno-omit-frame-pointer " &
    "-fno-sanitize-recover=undefined"
  for f in unitTestFiles():
    let name = f.extractFilename.changeFileExt("")
    exec "ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 nim c -r --cc:clang" &
      " -d:useMalloc --debugger:native --path:src --path:tests" &
      " --passC:\"" & flags & "\" --passL:\"-fsanitize=address,undefined\"" &
      " --nimcache:build/sanitize/nimcache/" & name &
      " -o:build/sanitize/bin/" & name & " " & f

task archery, "Run the archery cross-implementation test in Docker":
  exec "bash ci/run_archery.sh"
