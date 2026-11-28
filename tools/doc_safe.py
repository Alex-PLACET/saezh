#!/usr/bin/env python3
"""Insert Nim doc comments inside routine bodies (or under type names).

stdin: JSON list of {"sig": "<prefix of the declaration line>", "doc": "..."}.

For routines the doc is placed as the first line(s) of the body, indented two
spaces past the declaration, which is where `nim doc` expects it. For `type`
declarations it goes right after the name line, indented under it.
"""
import json, re, sys

path = sys.argv[1]
pairs = json.load(sys.stdin)
lines = open(path).read().split('\n')

ROUTINE = re.compile(r'^(\s*)(proc|func|template|iterator|converter|method|macro)\s')
TYPE = re.compile(r'^(\s*)([A-Za-z_]\w*)\*?\s*=\s*(object|enum|distinct|tuple)\s*$')

def signature_end(start):
    """Index of the line that terminates a routine signature.

    A signature ends at a line ending in `=`, or (for declarations without a
    body) in `:`. A trailing `:` inside a return type annotation such as
    `... = []):` must be followed by the return type on the next line, so only
    treat `:` as a terminator when the next non-blank line does not continue
    the type.
    """
    j = start
    while j < len(lines):
        t = lines[j].strip()
        if t.endswith('='):
            return j
        if t.endswith(':'):
            k = j + 1
            while k < len(lines) and lines[k].strip() == '':
                k += 1
            if k < len(lines) and re.match(r'^[A-Za-z_\[\]()|,\s:]+$', lines[k].strip()) and not lines[k].lstrip().startswith('##'):
                j += 1
                continue
            return j
        j += 1
    return None

def already_documented(kind, start, end):
    if kind == 'routine':
        if '##' in lines[start]:
            return True
        k = end + 1
        while k < len(lines) and lines[k].strip() == '':
            k += 1
        return k < len(lines) and lines[k].lstrip().startswith('##')
    # type: doc goes on the following indented line
    k = start + 1
    while k < len(lines) and lines[k].strip() == '':
        k += 1
    return k < len(lines) and lines[k].lstrip().startswith('##')

inserted = skipped = missing = 0
for pair in pairs:
    sig = pair['sig']
    pat = re.compile(r'^(\s*)' + re.escape(sig))
    idx = None
    for i, line in enumerate(lines):
        if pat.match(line):
            idx = i
            break
    if idx is None:
        print(f"  !! not found: {sig}", file=sys.stderr)
        missing += 1
        continue
    is_routine = bool(ROUTINE.match(lines[idx]))
    if is_routine:
        end = signature_end(idx)
        if end is None:
            print(f"  !! no signature end: {sig}", file=sys.stderr)
            missing += 1
            continue
        if already_documented('routine', idx, end):
            skipped += 1
            continue
        indent = re.match(r'^(\s*)', lines[idx]).group(1) + '  '
        block = [(indent + '## ' + l) if l else (indent + '##') for l in pair['doc'].split('\n')]
        lines[end+1:end+1] = block
    else:
        if already_documented('type', idx, idx):
            skipped += 1
            continue
        indent = re.match(r'^(\s*)', lines[idx]).group(1) + '  '
        block = [(indent + '## ' + l) if l else (indent + '##') for l in pair['doc'].split('\n')]
        lines[idx+1:idx+1] = block
    inserted += 1

open(path, 'w').write('\n'.join(lines))
print(f"{path}: inserted {inserted}, skipped {skipped}, missing {missing}", file=sys.stderr)
