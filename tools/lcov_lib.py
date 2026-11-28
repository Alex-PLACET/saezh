"""Shared helpers for post-processing lcov tracefiles (see the tools using it)."""
import sys

def load_records(path):
    """Return (file order, {file: {line: hit_count}})."""
    order, hits, cur = [], {}, None
    for raw in open(path):
        line = raw.strip()
        if line.startswith('SF:'):
            cur = line[3:]
            order.append(cur)
            hits[cur] = {}
        elif line.startswith('DA:') and cur:
            n, h = line[3:].split(',')[:2]
            hits[cur][int(n)] = int(h)
    return order, hits

class Src:
    """Cached source lines per file."""
    def __init__(self):
        self._cache = {}

    def lines(self, path):
        if path not in self._cache:
            try:
                self._cache[path] = open(path).read().split('\n')
            except OSError:
                self._cache[path] = []
        return self._cache[path]

    def text(self, path, n):
        ls = self.lines(path)
        return ls[n - 1].strip() if 0 < n <= len(ls) else ''
