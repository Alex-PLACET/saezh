#!/usr/bin/env python3
"""Insert doc comments before exported declarations, safely.

For each (signature-prefix, doc) pair the script locates the declaration, works
out its indentation, and inserts `## `-prefixed lines at that exact indentation.
It refuses to touch a declaration that already has a doc comment.
"""
import re, sys

def insert(path, pairs, dry=False):
    src = open(path).read().split('\n')
    inserted = []
    for sig, doc in pairs:
        # find a line beginning (after indentation) with the signature
        pat = re.compile(r'^(\s*)' + re.escape(sig))
        idx = None
        for i, line in enumerate(src):
            m = pat.match(line)
            if m:
                idx = i
                indent = m.group(1)
                break
        if idx is None:
            print(f"  !! not found in {path}: {sig}")
            continue
        # already documented? the declaration's own line may carry `##`,
        # or the following lines while the signature continues
        if '##' in src[idx]:
            continue
        j = idx + 1
        already = False
        while j < len(src) and j < idx + 14:
            t = src[j].strip()
            if t.startswith('##'):
                already = True
                break
            # a signature continues until `=` or `:` terminates it
            if t.endswith('=') or re.search(r'\)\s*:\s*\S', t) or re.search(r'\)\s*$', t):
                j += 1
                continue
            break
        if already:
            continue
        doc_lines = [indent + '## ' + l if l else indent + '##' for l in doc.split('\n')]
        # place right before the declaration
        src[idx:idx] = doc_lines
        inserted.append(sig)
    if not dry:
        open(path, 'w').write('\n'.join(src))
    return inserted
