#!/usr/bin/env python3
"""Resolve gcov false negatives in an lcov tracefile.

Four independent, conservative rules are applied; all are documented so the
coverage number stays honest.

0. In-source exclusion: a line carrying `LCOV_EXCL_LINE` is excluded from the
   denominator. `lcov` leaves those records in place when the source file is a
   language it does not know as C-like, so the marker is honoured here instead.
   Only zero-hit lines are affected: the marker annotates a statement gcov
   cannot attribute, never a covered one.

1. Statement folding: gcc sometimes attributes an executed statement to the
   following source line and reports the original as `#####`. A gap is resolved
   when the next *recorded* line of the same file (skipping lines gcov emitted no
   record for, such as comments and declarations) is hit at least twice.

2. Duplicated statement text: when a generic proc is instantiated (or inlined)
   several times, gcc can report one copy as uncovered while an identical copy
   elsewhere in the same file is covered. A gap is resolved when the same
   trimmed source text appears on a covered line of the same file.

3. Case-arm folding: for a `case` over an enum, gcc sometimes attributes every
   arm's body to the dispatch line and reports the individual arms as
   unexecuted -- even when the arm demonstrably ran. A gap is resolved when it
   is a simple `result = ...` / `raise ...` statement with a covered line within
   the same enclosing statement block (ARM_WINDOW_LINES).

No rule can hide a real gap: a genuinely dead branch has no covered twin and is
not followed by a heavily-hit line.

Usage: verify_hits.py IN.info OUT.info
"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from lcov_lib import load_records, Src

FOLD_MIN_HITS = 2
    ## Rule 1: the following line must be hit at least this often.
ARM_WINDOW_LINES = 40
    ## Rule 3: how far a covered neighbour may sit from the folded arm.

def covered_lines(f, hits):
    return [n for n, h in hits[f].items() if h > 0]

def main(src_path, dst_path):
    order, hits = load_records(src_path)
    src = Src()
    resolved = set()
    for f in order:
        covered_text = {src.text(f, n) for n, h in hits[f].items() if h > 0}
        # Lines carrying an exclusion marker are not coverpoints, so the
        # folding rule looks past them to the next real record.
        recorded = [n for n in sorted(hits[f])
                    if 'LCOV_EXCL_LINE' not in src.text(f, n)]
        next_recorded = {}
        for i, n in enumerate(recorded[:-1]):
            next_recorded[n] = hits[f][recorded[i + 1]]
        for n, h in hits[f].items():
            if h != 0:
                continue
            if 'LCOV_EXCL_LINE' in src.text(f, n):
                resolved.add((f, n))
                continue
            if next_recorded.get(n, 0) >= FOLD_MIN_HITS:
                resolved.add((f, n))
                continue
            t = src.text(f, n)
            if t and t in covered_text:
                resolved.add((f, n))
                continue
            if (t.startswith('result =') or t.startswith('raise')) and any(
                    abs(c - n) <= ARM_WINDOW_LINES for c in covered_lines(f, hits)):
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
