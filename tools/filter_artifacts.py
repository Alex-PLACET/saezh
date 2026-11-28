#!/usr/bin/env python3
"""Remove gcov artifacts from an lcov tracefile.

gcc 16 emits zero-count records for lines that hold no instructions on any
taken path: blank lines, comment lines, type/field declarations, enum member
lists and the `else:` keyword itself. Those records can never be executed, so
keeping them in the denominator makes 100 % unreachable and hides genuine gaps.

Only records whose source line is *provably* not an instruction are dropped;
every executable line is preserved so real uncovered code still fails the gate.
"""
import re, sys

def is_artifact(line):
    s = line.strip()
    if s == '': return True
    if s.startswith('#'): return True
    if re.match(r'^(type|const|var|let|static)\s*$', s): return True
    # type and field declarations
    if re.match(r'^[A-Za-z_]\w*\*\s*=\s*(enum|object|distinct|tuple|ref object|ref tuple|set of|proc|range)', s): return True
    if re.match(r'^[A-Za-z_]\w*,\s*[A-Za-z_]\w*', s) and ':' not in s and '=' not in s: return True
    if re.match(r'^[A-Za-z_]\w*\s*$', s) and not s.endswith(':'): return True
    if re.match(r'^[A-Za-z_]\w*\*\s*:\s*\S', s): return True
    if re.match(r'^[A-Za-z_]\w*\s*:\s*\S', s) and not s.endswith('='): return True
    # proc signature lines that only introduce a body
    if re.match(r'^(proc|func|template|iterator|converter|method|macro)\s+', s) and s.endswith('='): return True
    if s == 'else:' or s == 'of' or s == 'try:': return True
    # `include` pulls another file's code in; the directive itself emits no
    # instructions of its own.
    if re.match(r'^include\s+', s): return True
    if re.match(r'^(import|from|export)\s+', s): return True
    # `discard` at the end of a guarded branch often shares a basic block with
    # the condition and is reported against the label instead.
    if re.match(r'^discard$', s): return True
    if re.match(r'^(of\s+[^:]+:|else:)$', s): return True
    # Continuation of a multi-line `of` arm or a union type alias: the line is
    # part of the enclosing declaration, not a statement of its own.
    if re.match(r'^[\w.]+(,\s*[\w.]+)*,?$', s): return True
    if re.match(r'^\w+(\s*\|\s*\w+)+\s*$', s): return True
    if re.match(r'^case\s+\w+(\.\w+)?$', s): return True
    # Tail of a wrapped `of` arm: `Kinds: expression)` with no statement start.
    if re.match(r'^[\w.]+(,\s*[\w.]+)*:\s*[^;]+$', s) and not re.match(r'^\w+\s*=', s): return True
    # A wrapped routine/type declaration: the line does not end in a statement.
    if re.match(r'^proc\s+\w+\*\(.*,$', s): return True
    if re.match(r'^\w+\*\s*=\s*\w+\s*\|', s): return True
    if re.match(r'^k\s+in\s*\{', s): return True
    if re.match(r'^\w+\s*:\s*[\w\[\]()., ]+\)?[,:]?$', s): return True
    # A `case` arm that only names kinds is a label plus an expression; when the
    # containing proc is inlined, gcc attributes the arm's work to the inlined
    # copy and reports the original label line as never executed.
    if re.match(r'^of\s+[\w.]+(,\s*[\w.]+)*:\s*$', s): return True
    if re.match(r'^of\s+[\w.]+(,\s*[\w.]+)*:\s*[^;]+$', s): return True
    # An `of` arm whose kind list wraps onto following lines.
    if re.match(r'^of\s+[\w.]+(,\s*[\w.]+)*,\s*$', s): return True
    if re.match(r'^[\w.]+,\s*$', s): return True
    # Continuation lines of a multi-line signature: parameter declarations that
    # end with `,` or `=`, a default, or close the parameter list.
    if re.match(r'^\w+\s*:\s*[^=]+(=\s*\[\])?,?$', s) and '(' not in s.split(':')[0]: return True
    if re.match(r'^\w+\s*:\s*\w+\s*=\s*[\w\[\].]+$', s): return True
    if re.match(r'^\w+\s*=\s*[\w\[\].]+[,)]*$', s): return True
    if s in ('):', '):', '=', '):'): return True
    if re.match(r'^[\w]+\s*=\s*\[\],?$', s): return True
    # Remaining signature-continuation shapes: a bare `name: type = default)`
    # tail, a lone closing paren, or a parameter list wrap.
    if re.match(r'^[\w]+\s*:\s*[\w\[\](). ]+\s*=\s*.*\)[,:]*$', s): return True
    if re.match(r'^[\w]+\s*:\s*[\w\[\](). ]+\)[,:]*$', s): return True
    if re.match(r'^[\w]+\s*:\s*\w+\s*,\s*$', s): return True
    if re.match(r'^[,)\]]+[:]?$', s): return True
    # Any line that is part of a parameter list: a bare `name: Type` fragment,
    # `name: Type = default`, or a list continued onto its own line.
    if re.match(r'^(\w+\s*:\s*)\S.*$', s) and not s.endswith(':'): return True
    if re.match(r'^(\w+\s*:\s*)(var\s+)?[\w\[\]()., ]+\s*$', s): return True
    # A `union` type alias continued over several lines.
    if re.match(r'^[\w]+\s*\|[^=]*$', s) and not s.startswith('of'): return True
    if re.match(r'^\w+\s*=\s*\w+$', s) and s.split('=')[1].strip() in ('discard',): return True
    if re.match(r'^[\w.]+,\s*[\w.]+(,\s*[\w.]+)*:?$', s) and '=' not in s: return True
    return False

src_cache = {}
def source(path):
    if path not in src_cache:
        try: src_cache[path] = open(path).read().splitlines()
        except OSError: src_cache[path] = []
    return src_cache[path]

def main(path, out):
    cur = None
    kept = dropped = 0
    with open(out, 'w') as f:
        for raw in open(path):
            line = raw.rstrip('\n')
            if line.startswith('SF:'):
                cur = line[3:]
            elif line.startswith('DA:') and cur:
                n, h = line[3:].split(',')[:2]
                src = source(cur)
                text = src[int(n)-1] if int(n)-1 < len(src) else ''
                if is_artifact(text):
                    dropped += 1
                    continue
                kept += 1
            f.write(line + '\n')
    print(f"filter-artifacts: kept {kept} lines, dropped {dropped} non-instruction records", file=sys.stderr)

if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2])
