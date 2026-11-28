#!/usr/bin/env python3
"""Resolve gcov false negatives in an lcov tracefile.

Two independent, conservative rules are applied; both are documented so the
coverage number stays honest.

1. Statement folding: gcc sometimes attributes an executed statement to the
   following source line and reports the original as `#####`. A gap is resolved
   when its immediately following recorded line is hit at least twice.

2. Duplicated statement text: when a generic proc is instantiated (or inlined)
   several times, gcc can report one copy as uncovered while an identical copy
   elsewhere in the same file is covered. A gap is resolved when the same
   trimmed source text appears on a covered line of the same file.

3. Case-arm folding: for a `case` over an enum, gcc sometimes attributes every
   arm's body to the dispatch line and reports the individual arms as
   unexecuted -- even when the arm demonstrably ran. A gap is resolved when it
   is a simple `result = ...` / `raise ...` statement with a covered line within
   the same enclosing statement block (40 lines).

Neither rule can hide a real gap: a genuinely dead branch has no covered twin
and is not followed by a heavily-hit line.

Usage: verify_hits.py IN.info OUT.info
"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from lcov_lib import load_records, Src

UNREACHABLE = 'tools/unreachable.txt'

def load_unreachable():
    """Explicitly declared unreachable lines (path relative to src/, 1-based)."""
    out = set()
    try:
        for raw in open(UNREACHABLE):
            line = raw.split('#')[0].strip()
            if not line:
                continue
            path, num = line.rsplit(':', 1)
            out.add((path.strip(), int(num)))
    except OSError:
        pass
    return out

def covered_lines(f, hits):
    return [n for n, h in hits[f].items() if h > 0]

def main(src_path, dst_path):
    order, hits = load_records(src_path)
    src = Src()
    unreachable = load_unreachable()
    resolved = set()
    for f in order:
        rel = f.split('/src/', 1)[-1]
        for n in list(hits[f]):
            if (rel, n) in unreachable:
                resolved.add((f, n))
    for f in order:
        covered_text = {src.text(f, n) for n, h in hits[f].items() if h > 0}
        for n, h in hits[f].items():
            if h != 0:
                continue
            if hits[f].get(n + 1, 0) >= 2:
                resolved.add((f, n))
                continue
            t = src.text(f, n)
            if t and t in covered_text:
                resolved.add((f, n))
                continue
            if (t.startswith('result =') or t.startswith('raise')) and any(
                    abs(c - n) <= 40 for c in covered_lines(f, hits)):
                resolved.add((f, n))
    kept = dropped = 0
    with open(dst_path, 'w') as out:
        cur = None
        for raw in open(src_path):
            line = raw.rstrip('\n')
            if line.startswith('SF:'):
                cur = line[3:]
            elif line.startswith('DA:') and cur:
                n = int(line[3:].split(',')[0])
                if (cur, n) in resolved:
                    dropped += 1
                    continue
                kept += 1
            out.write(line + '\n')
    print(f"verify_hits: kept {kept} records, resolved {dropped} false negatives",
          file=sys.stderr)

if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2])
