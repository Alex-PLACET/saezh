#!/usr/bin/env python3
"""Report exported symbols that lack a doc comment.

A symbol counts as documented when the first line of its body (for routines)
or the line right after the declaration (for types) starts with `##`.
"""
import re, sys, glob

ROUTINE = re.compile(r'^(\s*)(proc|func|template|iterator|converter|method|macro)\s+([`\w]+(\*))\s*[\[(]')
TYPE = re.compile(r'^(\s*)([A-Z]\w*)\*?\s*=\s*(object|enum|distinct|tuple|ref object|set of)')
TYPE2 = re.compile(r'^(\s*)([A-Z]\w*)\*?\s*=\s*$')

def has_doc(lines, i):
    """True when the routine's first body line is a doc comment.

    The signature may span several lines and its return type may start on its
    own line, so scan for the `=` that opens the body, then skip blank lines.
    """
    depth = 0
    j = i
    limit = min(len(lines), i + 20)
    while j < limit:
        t = lines[j]
        depth += t.count('(') - t.count(')')
        st = t.strip()
        if '##' in st:
            return True
        if depth <= 0 and st.endswith('='):
            k = j + 1
            while k < len(lines) and lines[k].strip() == '':
                k += 1
            return k < len(lines) and lines[k].lstrip().startswith('##')
        j += 1
    return False

def has_doc_type(lines, i):
    """True when the line(s) right after a type declaration are doc comments."""
    ind = len(lines[i]) - len(lines[i].lstrip())
    for k in range(i + 1, min(len(lines), i + 5)):
        st = lines[k].strip()
        if st == '':
            continue
        deeper = len(lines[k]) - len(lines[k].lstrip()) > ind
        return deeper and lines[k].lstrip().startswith('##')
    return False

def audit(path):
    lines = open(path).read().splitlines()
    missing = []
    for i, line in enumerate(lines):
        m = ROUTINE.match(line)
        if m:
            if not has_doc(lines, i):
                missing.append((i + 1, m.group(2) + ' ' + m.group(3).rstrip('*')))
            continue
        # a type declaration starts at a shallow indent; a return type that
        # wraps onto its own line is indented and must not be mistaken for one
        if line.startswith('    ') or line.startswith('\t'):
            continue
        t = TYPE.match(line) or TYPE2.match(line)
        if t and not line.strip().startswith('#'):
            if not has_doc_type(lines, i):
                missing.append((i + 1, 'type ' + t.group(2)))
    return missing

total = 0
for path in sorted(glob.glob('src/saezh/**/*.nim', recursive=True)):
    miss = audit(path)
    if miss:
        total += len(miss)
        print(f"{path} ({len(miss)})")
        for ln, name in miss:
            print(f"   {ln:4d} {name}")
print(f"TOTAL {total}")
